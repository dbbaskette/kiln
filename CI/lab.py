"""Small, project-local diagnostics. Loaded only for a view, environment or approved tool call."""

import heapq
import json
import re
import statistics
import threading
import time
import uuid
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import kiln_ci as ci


def location(pid):
    return ci.ROOT / "lab" / (ci.identifier(pid) + ".json")


def config(pid):
    return ci.load(location(pid), dict(alias="", port=0, mocks=[], telemetry=False))


def save(pid, data):
    ci.keys(data, "alias port mocks telemetry")
    alias = data["alias"]
    ci.check(
        not alias or re.fullmatch("[a-z0-9]([a-z0-9-]{0,46}[a-z0-9])?", alias),
        "Use a lowercase DNS label.",
    )
    if data["port"] != 0:
        ci.number(data["port"], 1024, 65535)
    ci.check(
        type(data["port"]) is int and type(data["telemetry"]) is bool,
        "Check gateway settings.",
    )
    seen = set()
    ci.check(
        isinstance(data["mocks"], list) and len(data["mocks"]) <= 24,
        "Use up to 24 mock routes.",
    )
    for rule in data["mocks"]:
        ci.keys(rule, "method path status delay body")
        route = rule["method"], rule["path"]
        ci.check(
            route[0] in ("GET", "POST", "PUT", "PATCH", "DELETE")
            and re.fullmatch(r"/[A-Za-z0-9_./-]{0,160}", route[1])
            and route not in seen
            and route[1] != "/v1/traces",
            "Use unique method and path pairs. /v1/traces is reserved.",
        )
        seen.add(route)
        ci.number(rule["status"], 200, 599)
        ci.number(rule["delay"], 0, 5000)
        ci.check(
            isinstance(rule["body"], str) and len(rule["body"].encode()) <= 8192,
            "Use JSON up to 8 KB per route.",
        )
        try:
            json.dumps(json.loads(rule["body"]), allow_nan=False)
        except ValueError:
            raise ci.Issue("Use a valid JSON response body.")
    ci.write(location(pid), data)
    return dict(
        message="Saved. Routes update live. Restart the environment for address or tracing changes."
    )


class BoundedServer(ThreadingHTTPServer):
    def __init__(self, *args):
        self.slots = threading.BoundedSemaphore(16)
        super().__init__(*args)

    def process_request(self, request, address):
        if not self.slots.acquire(False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, *args):
        try:
            super().process_request_thread(*args)
        finally:
            self.slots.release()


def trace_id(header):
    match = re.fullmatch(r"00-([a-f0-9]{32})-[a-f0-9]{16}-[a-f0-9]{2}", header or "")
    return match[1] if match else ""


class Timeline:
    def __init__(self, job):
        self.path = job.dir / "events.json"
        self.rows = deque(maxlen=100)
        self.lock = threading.Lock()
        self.pending = None

    def append(self, source, method, status, ms, trace="", span="", parent=""):
        with self.lock:
            self.rows.appendleft(
                dict(
                    source=source,
                    method=method,
                    status=status,
                    ms=round(ms, 2),
                    at=time.time(),
                    trace=trace,
                    span=span,
                    parent=parent,
                )
            )
            if not self.pending:
                self.pending = threading.Timer(0.5, self.flush)
                self.pending.daemon = True
                self.pending.start()

    def flush(self):
        with self.lock:
            if self.pending:
                self.pending.cancel()
                self.pending = None
            ci.write(self.path, list(self.rows))


class Fixtures(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, code, data=b"{}"):
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def receive(self):
        self.connection.settimeout(4)
        if (
            self.headers.get("Transfer-Encoding")
            or len(self.headers.get_all("Content-Length", [])) > 1
        ):
            return self.reply(400)
        size = int(self.headers.get("Content-Length", "0"))
        if not 0 <= size <= 262144:
            return self.reply(413)
        payload = self.rfile.read(size)
        path = self.path.partition("?")[0]
        if path == "/v1/traces" and self.command == "POST" and self.server.telemetry:
            batch = json.loads(payload)
            remaining = 100
            for group in batch["resourceSpans"]:
                for scope in group["scopeSpans"]:
                    for span in scope["spans"]:
                        tid = span["traceId"]
                        sid = span["spanId"]
                        parent = span.get("parentSpanId", "")
                        if not (
                            re.fullmatch("[0-9a-fA-F]{32}", tid)
                            and re.fullmatch("[0-9a-fA-F]{16}", sid)
                            and (not parent or re.fullmatch("[0-9a-fA-F]{16}", parent))
                        ):
                            return self.reply(400)
                        elapsed = (
                            int(span["endTimeUnixNano"])
                            - int(span["startTimeUnixNano"])
                        ) / 1e6
                        if not 0 <= elapsed <= 86400000 or remaining <= 0:
                            return self.reply(400)
                        remaining -= 1
                        kind = {
                            1: "Internal",
                            2: "Server",
                            3: "Client",
                            4: "Producer",
                            5: "Consumer",
                        }.get(span.get("kind"), "Span")
                        self.server.timeline.append(
                            "OTLP",
                            kind,
                            500 if span.get("status", {}).get("code") == 2 else 200,
                            elapsed,
                            tid.lower(),
                            sid.lower(),
                            parent.lower(),
                        )
            return self.reply(200)
        start = time.monotonic()
        rule = next(
            (
                r
                for r in config(self.server.pid)["mocks"]
                if (r["method"], r["path"]) == (self.command, path)
            ),
            None,
        )
        status = rule["status"] if rule else 404
        if rule:
            time.sleep(rule["delay"] / 1000)
        self.server.timeline.append(
            "Mock",
            self.command,
            status,
            (time.monotonic() - start) * 1000,
            trace_id(self.headers.get("traceparent")),
        )
        self.reply(
            status,
            (rule["body"].encode() if rule else b'{"error":"No matching mock"}')
            if status != 204
            else b"",
        )

    def handle_one_request(self):
        self.connection.settimeout(4)
        try:
            super().handle_one_request()
        except (
            TypeError,
            ValueError,
            KeyError,
            AttributeError,
            OverflowError,
            RecursionError,
        ):
            self.reply(400)
        except OSError:
            pass

    do_GET = do_POST = do_DELETE = do_PUT = do_PATCH = receive


def fixture_server(job):
    server = BoundedServer(("127.0.0.1", 0), Fixtures)
    server.pid = job.record["project"]
    server.timeline = job.timeline
    server.telemetry = job.lab["telemetry"]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def runs(pid):
    for f in (ci.ROOT / "runs").glob("*/run.json"):
        try:
            r = ci.load(f, {})
            if (
                r.get("project") == pid
                and r.get("id") == f.parent.name
                and re.fullmatch("[a-f0-9]{32}", f.parent.name)
            ):
                yield r
        except (ValueError, OSError):
            continue


def observe(pid, logs=False, uid=None):
    # Live refreshes follow one run rather than parsing the entire history every tick.
    if uid:
        env = ci.load(ci.ROOT / "runs" / ci.identifier(uid) / "run.json", {})
        ci.check(env.get("project") == pid and env.get("mode") in ("environment","stack")
                 and env.get("id") == uid, "Environment unavailable. Refresh to reload.")
    else:
        env = max(
            (r for r in runs(pid) if r["mode"] == "environment" or (
                r["mode"] == "stack" and (r.get("endpoint") or (ci.ROOT / "runs" / r["id"] / "events.json").exists())
            )),
            key=lambda r: r["started"],
            default=None,
        )
    if not env:
        return dict(events=[], live=False, used=0, errors=0, median=0)
    path = ci.ROOT / "runs" / env["id"]
    events = ci.load(path / "events.json", [])[:100]
    live = not env.get("finished") and ci.leased(path)
    active = live and bool(env.get("endpoint"))
    values = [e["ms"] for e in events if e["source"] == "Gateway"]
    used = 0
    if live:
        for uid in env.get("owned", [])[:32]:
            folder = ci.STORE / "machines" / str(uuid.UUID(uid)).upper()
            if (folder / "ci-owner").is_file() and (
                folder / "ci-owner"
            ).read_text() == env["id"]:
                used += ci.load(folder / "status.json", {}).get("used") or 0
    out = dict(
        events=events,
        live=live,
        used=used,
        median=statistics.median(values) if values else 0,
        errors=sum(e["status"] >= 400 for e in events if e["source"] == "Gateway"),
        run=env["id"],
    )
    if active:
        out.update(route=env["route"], endpoint=env["endpoint"], mock=env.get("mock"))
    if logs:
        out["logs"] = ci.redact(ci.tail(path / "console.log", 8192))
    return out


def diagnose(pid, uid=None):
    failed = max(
        (
            r
            for r in runs(pid)
            if r["status"] == "Failed"
            and r["mode"] in ci.SLOTS
            and not r.get("reproducing")
            and not r.get("bisect")
            and (not uid or uid == r["id"])
        ),
        key=lambda r: r["started"],
        default=None,
    )
    if not failed:
        return dict(
            summary="No failed pipeline in this project.", changes=[], attempts=[]
        )
    base = max(
        (
            r
            for r in runs(pid)
            if r["status"] == "Passed"
            and r["mode"] == failed["mode"]
            and r["started"] < failed["started"]
            and not r.get("reproducing")
            and not r.get("bisect")
        ),
        key=lambda r: r["started"],
        default=None,
    )
    attempts = heapq.nlargest(
        8,
        (
            r
            for r in runs(pid)
            if r.get("reproducing") == failed["id"] and r.get("finished")
        ),
        key=lambda r: r["started"],
    )
    step = next((s for s in failed["steps"] if s["status"] == "Failed"), {})
    outcomes = [r["status"] for r in attempts]
    changes = []
    if base:
        if base.get("fingerprint") == failed.get("fingerprint"):
            changes.append(
                "Source fingerprints match. Check runtime, dependencies and timing."
            )
        before = {s["name"]: s for s in base["steps"]}
        for s in failed["steps"]:
            old = before.get(s["name"])
            if not old:
                changes.append("New check · " + s["name"])
            else:
                for key in ["image", "platform", "base", "cache"]:
                    if old.get(key) != s.get(key):
                        changes.append(s["name"] + " · " + key + " changed")
        for file in sorted(set(base.get("locks", {})) | set(failed.get("locks", {}))):
            if (
                base.get("locks", {}).get(file) != failed.get("locks", {}).get(file)
                and "locks" in base
                and "locks" in failed
            ):
                changes.append(file + " changed")
        if base.get("commit") != failed.get("commit"):
            changes.append("Revision changed since the passing run.")
    else:
        changes.append("No earlier passing run of the same type.")
    summary = (
        "Passed on replay. Investigate intermittent or external failures."
        if "Passed" in outcomes
        else (
            "A replay also failed. Check whether it failed at the same step."
            if "Failed" in outcomes
            else "Compare the failure with the previous passing check."
        )
    )
    return dict(
        summary=summary,
        investigation=ci.load(
            ci.ROOT / "runs" / failed["id"] / "investigation.json", {}
        ).get("summary"),
        run=failed["id"],
        step=step.get("name", "Setup or cleanup"),
        exit=step.get("exit"),
        commit=failed.get("commit", ""),
        base=(base or {}).get("commit", ""),
        changes=changes[:30],
        attempts=outcomes,
        replay=bool(failed.get("replay") and failed.get("cleaned")),
    )

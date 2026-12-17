"""Host-owned MCP catalog and per-launch, project-bound capabilities."""

import contextlib
import fcntl
import hashlib
import heapq
import json
import os
from pathlib import Path
import re
import select
import signal
import subprocess as sp
import tempfile
import time
import uuid

import kiln_ci as ci
import mcp_remote
from mcp_remote import VERSIONS

BUILTINS = {
    "studio_observe": "Read the latest environment's bounded metrics and trace timings.",
    "studio_detective": "Compare the most recent failed pipeline with a passing baseline and replays.",
    "studio_gateway": "Read local gateway availability and configured routes.",
    "studio_mock": "List configured mock methods, paths, status codes and latency without bodies.",
    "studio_buildpacks": "List builder names and recent Buildpacks outcomes for this project.",
    "studio_kubernetes": "Read Kubernetes CI outcomes and test versions for this project.",
    "studio_checks": "Show the latest pipeline outcomes for this project.",
}
EMPTY = {"revision": "", "profiles": [], "servers": []}
LIMIT = 262144


def read():
    return ci.load(ci.ROOT / "tools.json", EMPTY)


def digest(obj):
    return hashlib.sha256(
        json.dumps(obj, sort_keys=True, separators=(",", ":")).encode()
    ).hexdigest()


def validate_command(server):
    ci.check(
        re.fullmatch("[a-z][a-z0-9_]{0,19}", server["name"])
        and server["name"] != "studio"
        and "__" not in server["name"],
        "Choose a short lowercase server ID.",
    )
    ci.keys(server, "name path args tools auth clientID issuer credential")
    if server["path"].startswith("https://"):
        mcp_remote.validate(server)
        return None
    ci.check(not server.get("auth"), "Credentials require an HTTPS endpoint.")
    path = Path(server["path"])
    ci.check(
        path.is_absolute() and path.is_file() and os.access(path, os.X_OK),
        "Select a trusted executable by absolute path.",
    )
    args = server["args"]
    ci.check(
        isinstance(args, list)
        and len(args) <= 32
        and all(isinstance(a, str) and len(a) <= 1024 and "\0" not in a for a in args),
        "Use at most 32 arguments.",
    )
    return [str(path), *args]


class Local:
    """One bounded stdio session. No shell, inherited credentials or background server."""

    def __init__(self, proc):
        self.proc = proc
        self.until = time.monotonic() + 12
        self.buffer = b""
        self.seq = 0

    def send(self, method, params, notify=False):
        self.seq += 1
        request = dict(jsonrpc="2.0", method=method, params=params)
        if not notify:
            request["id"] = self.seq
        data = json.dumps(request).encode() + b"\n"
        ci.check(len(data) <= LIMIT, "Tool input too large.")
        while data:
            remaining = self.until - time.monotonic()
            ci.check(
                remaining > 0
                and select.select([], [self.proc.stdin], [], remaining)[1],
                "MCP write timed out.",
            )
            data = data[os.write(self.proc.stdin.fileno(), data[:4096]) :]
        if notify:
            return
        while True:
            remaining = self.until - time.monotonic()
            ci.check(remaining > 0, "MCP request timed out.")
            if b"\n" not in self.buffer:
                ci.check(
                    select.select([self.proc.stdout], [], [], remaining)[0],
                    "MCP server timed out.",
                )
                block = os.read(self.proc.stdout.fileno(), 16384)
                ci.check(
                    block and len(self.buffer) + len(block) <= LIMIT,
                    "Server closed or reply too large.",
                )
                self.buffer += block
                continue
            line, self.buffer = self.buffer.split(b"\n", 1)
            msg = json.loads(line)
            ci.check(
                isinstance(msg, dict) and msg.get("jsonrpc") == "2.0",
                "Invalid MCP message.",
            )
            if "id" not in msg:
                continue
            ci.check(
                msg["id"] == self.seq and "result" in msg and "method" not in msg,
                "Server rejected the request.",
            )
            return msg["result"]


def remote(server, name=None, args=None, token=None):
    command = validate_command(server)
    if command is None:
        try:
            with contextlib.closing(mcp_remote.Remote(server, token)) as rpc:
                result = discover(rpc, server, name, args)
                secret = rpc.headers.get("Authorization", "")[7:]
                ci.check(
                    not secret or secret not in json.dumps(result),
                    "Server echoed a protected credential.",
                )
                return result
        except ci.Issue:
            raise
        except Exception:
            raise ci.Issue(
                "Could not reach the HTTPS server or read its MCP response."
            ) from None
    env = {
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
        "LANG": "en_US.UTF-8",
    }
    with tempfile.TemporaryDirectory() as cwd:
        env["HOME"] = cwd
        with sp.Popen(
            command,
            cwd=cwd,
            env=env,
            start_new_session=True,
            stdin=sp.PIPE,
            stdout=sp.PIPE,
            stderr=sp.DEVNULL,
        ) as proc:
            try:
                rpc = Local(proc)
                return discover(rpc, server, name, args)
            finally:
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(proc.pid, signal.SIGKILL)


def discover(rpc, server, name, args):
    init = rpc.send(
        "initialize",
        dict(
            protocolVersion="2025-06-18",
            capabilities={},
            clientInfo=dict(name="Kiln", version="1"),
        ),
    )
    ci.check("tools" in init.get("capabilities", {}), "No MCP tools advertised.")
    rpc.send("notifications/initialized", {}, True)
    tools, cursor = [], None
    for _ in range(10):
        reply = rpc.send("tools/list", {"cursor": cursor} if cursor else {})
        page = reply["tools"]
        ci.check(
            isinstance(page, list) and len(tools) + len(page) <= 100,
            "Choose a server with up to 100 tools.",
        )
        tools.extend(page)
        cursor = reply.get("nextCursor")
        if not cursor:
            break
        ci.check(
            isinstance(cursor, str) and len(cursor) <= 4096, "Invalid tools cursor."
        )
    ci.check(tools and not cursor, "Expected tools within the first ten pages.")
    found = []
    for t in tools:
        ci.check(
            re.fullmatch("[A-Za-z0-9_.-]{1,80}", t["name"])
            and t["inputSchema"].get("type") == "object",
            "Invalid tool name or schema.",
        )
        found.append(
            dict(
                name=t["name"],
                description=str(t.get("description", ""))[:320],
                hash=digest(t),
                schema=json.dumps(t["inputSchema"]),
            )
        )
    ci.check(
        len({t["name"] for t in found}) == len(found),
        "Server returned duplicate names.",
    )
    if not name:
        return found
    ci.check(
        any(t["name"] == name and t in server["tools"] for t in found),
        "Tool changed. Review it again.",
    )
    reply = rpc.send("tools/call", dict(name=name, arguments=args))
    ci.check(
        isinstance(reply, dict) and isinstance(reply.get("content"), list),
        "Invalid MCP result.",
    )
    return dict(
        content=[
            dict(type="text", text=str(r["text"]))
            for r in reply["content"]
            if r.get("type") == "text"
        ],
        isError=bool(reply.get("isError")),
    )


def catalog(data):
    items = {
        name: dict(
            name=name,
            description=desc,
            inputSchema=dict(type="object", properties={}, additionalProperties=False),
        )
        for name, desc in BUILTINS.items()
    }
    for server in data["servers"]:
        for t in server["tools"]:
            key = server["name"] + "__" + t["name"]
            ci.check(key not in items, "Duplicate MCP tool ID.")
            items[key] = dict(
                name=key,
                description=t["description"],
                inputSchema=json.loads(t["schema"]),
            )
    return items


def publish(data):
    ci.keys(data, "servers profiles revision")
    ci.check(
        len(data["profiles"]) <= 48
        and len(data["servers"]) <= 12
        and len(json.dumps(data).encode()) <= 900000,
        "Use up to 48 profiles and 12 servers within 900 KB.",
    )
    previous = read()
    # Missing executables must never trap an existing grant. Only an unchanged
    # server with a strict subset (or the same set) of grants may skip probing.
    def grants(model, server):
        return {(p["id"], p["project"], target, tool, http)
                for p in model["profiles"] for tool in p["tools"]
                if tool.startswith(server["name"] + "__")
                for target in [None] + p["targets"]
                for http in ([False, True] if p.get("guestHTTP") else [False])}
    seen = set()
    for s in data["servers"]:
        if s not in previous["servers"] or not grants(data, s) <= grants(previous, s):
            validate_command(s)
        ci.check(s["name"] not in seen, "Choose a unique server ID.")
        seen.add(s["name"])
    items = catalog(data)
    recipients = set()
    ids = set()
    names = set()
    for p in data["profiles"]:
        ci.keys(p, "id name project targets tools guestHTTP")
        ci.check(type(p.get("guestHTTP", False)) is bool, "Invalid HTTP preference.")
        ci.identifier(p["id"])
        ci.check(p["id"] not in ids, "Duplicate profile ID.")
        ids.add(p["id"])
        ci.check(len(set(p["tools"])) == len(p["tools"]), "Duplicate profile tool.")
        ci.check(
            0 < len(p["name"].strip()) <= 60
            and p["name"].strip().casefold() not in names,
            "Use a unique profile name.",
        )
        names.add(p["name"].strip().casefold())
        ci.check(
            ci.project_file(p["project"]).is_file() or p in read()["profiles"],
            "Choose a registered project.",
        )
        ci.check(
            0 < len(p["tools"]) <= 48 and set(p["tools"]) <= items.keys(),
            "Select 1–48 available tools.",
        )
        for target in p["targets"]:
            ci.check(
                re.fullmatch(
                    r"agent:(codex|claude)|container:[A-F0-9-]{36}|vm:[a-f0-9]{64}|image:sha256:[a-f0-9]{64}",
                    target,
                ),
                "Invalid workload.",
            )
            key = (target, p["project"] if target.startswith("agent:") else "")
            ci.check(
                key not in recipients,
                "This workload already has a profile. Remove that assignment first.",
            )
            recipients.add(key)
    ci.ROOT.mkdir(parents=True, exist_ok=True)
    with (ci.ROOT / "tools.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        ci.check(
            read()["revision"] == previous["revision"] == data["revision"],
            "Profiles changed. Reload and retry.",
        )
        for s in data["servers"]:
            ci.check(
                all(
                    old == s for old in previous["servers"] if old["name"] == s["name"]
                ),
                "Remove the old server and its permissions before replacing it.",
            )
        data["revision"] = uuid.uuid4().hex
        ci.write(ci.ROOT / "tools.json", data)
    return data


def signature(p, data):
    return digest(
        [
            p,
            [
                s
                for s in data["servers"]
                if any(k.startswith(s["name"] + "__") for k in p["tools"])
            ],
        ]
    )


def scope(targets, project=None, data=None):
    if data is None:
        data = read()
    for target in targets:
        for p in data["profiles"]:
            if target in p["targets"] and (
                project == p["project"] if target.startswith("agent:") else True
            ):
                if not ci.project_file(p["project"]).exists():
                    return None
                return dict(
                    target=target,
                    project=p["project"],
                    stamp=signature(p, data),
                    id=p["id"],
                    name=p["name"],
                    tools=p["tools"],
                )
    return None


def resolve(grant, data=None):
    if not grant:
        return []
    if data is None:
        data = read()
    if not ci.project_file(grant["project"]).exists():
        return []
    for p in data["profiles"]:
        if (
            signature(p, data) == grant["stamp"]
            and grant["target"] in p["targets"]
            and p["project"] == grant["project"]
        ):
            items = catalog(data)
            return [items[k] for k in p["tools"] if k in items]
    return []


def builtin(pid, name):
    import lab

    if name == "studio_observe":
        return lab.observe(pid)
    if name == "studio_detective":
        return lab.diagnose(pid)
    if name == "studio_gateway":
        info = lab.observe(pid)
        return {k: info[k] for k in ("route", "endpoint", "live") if k in info}
    if name == "studio_mock":
        return [
            {k: r[k] for k in ("method", "path", "status", "delay")}
            for r in lab.config(pid)["mocks"]
        ]
    if name == "studio_buildpacks":
        import buildpacks
        return dict(builders=list(buildpacks.CATALOG), builds=heapq.nlargest(10,(
            {k:r.get(k) for k in ("started","status","architecture","manifest","sbomReports","imageFindings")}
            for r in ci.history() if r.get("project")==pid and r.get("method") in ("buildpacks","rebase")),key=lambda r:r["started"]))
    if name == "studio_kubernetes":
        return heapq.nlargest(10,(dict(started=r["started"],status=s["status"],cleaned=r.get("cleaned"),clusters=s.get("clusters",[]))
           for r in ci.history() if r.get("project")==pid for s in r.get("steps",[]) if s.get("platform")=="kubernetes"),key=lambda r:r["started"])
    if name == "studio_checks":
        return heapq.nlargest(
            10,
            ({k: r[k] for k in ("status", "mode", "started")} for r in lab.runs(pid)),
            key=lambda r: r["started"],
        )
    raise ci.Issue("Unavailable tool.")


def respond(grant, method, params):
    if method == "initialize":
        version = params.get("protocolVersion")
        return dict(
            protocolVersion=version if version in VERSIONS else "2025-06-18",
            capabilities={"tools": {}},
            serverInfo=dict(name="Kiln", version="1"),
        )
    if method == "ping":
        return {}
    tools = resolve(grant)
    if method == "tools/list":
        return dict(tools=tools)
    ci.check(method == "tools/call", "Unsupported method.")
    name = params.get("name")
    if name not in [t["name"] for t in tools]:
        return dict(
            isError=True,
            content=[
                dict(type="text", text="Tool unavailable. Check the active profile.")
            ],
        )
    start = time.monotonic()
    try:
        args = params.get("arguments", {})
        ci.check(isinstance(args, dict), "Invalid arguments.")
        if name in BUILTINS:
            ci.check(not args, "No arguments allowed.")
            out = builtin(grant["project"], name)
            result = dict(content=[dict(type="text", text=json.dumps(out))])
        else:
            data = read()
            server = next(
                s
                for s in data["servers"]
                if name.startswith(s["name"] + "__")
                and any(s["name"] + "__" + t["name"] == name for t in s["tools"])
            )
            ci.check(
                any(signature(p, data) == grant["stamp"] for p in data["profiles"]),
                "Profile changed.",
            )
            result = remote(server, name[len(server["name"]) + 2 :], args)
    except Exception:
        result = dict(
            isError=True,
            content=[
                dict(
                    type="text",
                    text="Tool failed. Check its server, schema and profile in Kiln.",
                )
            ],
        )
    try:
        with (ci.ROOT / "audit.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            file = ci.ROOT / "mcp-audit.json"
            row = dict(
                at=time.time(),
                target=grant["target"],
                profile=grant["name"],
                tool=name,
                ok=not result.get("isError"),
                ms=int((time.monotonic() - start) * 1000),
            )
            ci.write(file, [row] + ci.load(file, [])[:99])
    except OSError:
        pass
    return result


def dispatch(action, params):
    if action == "bisect":
        import investigate

        return investigate.run(params["project"], params["run"])
    if action == "read":
        return dict(data=read(), audit=ci.load(ci.ROOT / "mcp-audit.json", []))
    if action == "save":
        return publish(params)
    if action == "inspect":
        return remote(params)
    if action == "authorize":
        server = params["server"]
        ci.check(
            validate_command(server) is None
            and server.get("auth") in ("bearer", "oauth"),
            "Choose an authenticated remote server.",
        )
        data = read()
        ci.check(data["revision"] == params["revision"], "Reload the server list.")
        existing = next(
            (s for s in data["servers"] if s["name"] == server["name"]), None
        )
        ci.check(not existing or existing == server, "Choose a unique server ID.")
        try:
            token = mcp_remote.check_token(
                mcp_remote.oauth(server)
                if server["auth"] == "oauth"
                else params["token"]
            )
            tools = remote(server, token=token)
            if existing:
                ci.check(
                    all(t in tools for t in existing["tools"]),
                    "Tools changed. Detach affected tools and add the server again.",
                )
                with (ci.ROOT / "tools.lock").open("a") as lock:
                    fcntl.flock(lock, fcntl.LOCK_EX)
                    ci.check(
                        read()["revision"] == params["revision"],
                        "Reload the server list.",
                    )
                    mcp_remote.keychain(server, "update", token)
                return data
            server = dict(server, tools=tools, credential=uuid.uuid4().hex)
            data = dict(data, servers=[*data["servers"], server])
            mcp_remote.keychain(server, "put", token)
            try:
                return publish(data)
            except Exception:
                mcp_remote.keychain(server, "delete")
                raise
        except ci.Issue:
            raise
        except Exception:
            raise ci.Issue(
                "Sign-in failed. Check the issuer, client ID, and callback configuration."
            ) from None
    if action == "forget-credential":
        server = params["server"]
        ci.check(
            not any(
                s.get("credential") == server.get("credential")
                for s in read()["servers"]
            ),
            "Remove the server before deleting its credential.",
        )
        mcp_remote.keychain(server, "delete")
        return {}
    if action == "probe":
        catalog_data = read()
        profile = next(
            (p for p in catalog_data["profiles"] if p["id"] == params["profile"]), None
        )
        ci.check(
            profile and params["target"] in profile["targets"],
            "Save the assignment before testing.",
        )
        grant = scope([params["target"]], profile["project"], catalog_data)
        ci.check(
            grant and grant["id"] == profile["id"], "Check the project and assignment."
        )
        tools = resolve(grant, catalog_data)
        for server in catalog_data["servers"]:
            approved = {
                k for k in profile["tools"] if k.startswith(server["name"] + "__")
            }
            if approved:
                live = remote(server)
                current = {
                    server["name"] + "__" + t["name"]
                    for t in live
                    if t in server["tools"]
                }
                ci.check(
                    approved <= current,
                    "Server tools changed. Review the saved definitions.",
                )
        return [t["name"] for t in tools]
    import lab

    if action == "observe":
        return lab.observe(ci.identifier(params["project"]), True, params.get("run"))
    if action == "lab":
        pid = ci.identifier(params["project"])
        return dict(
            config=lab.config(pid),
            observe=lab.observe(pid, True),
            detective=lab.diagnose(pid, params.get("run")),
        )
    if action == "configure":
        return lab.save(params["project"], params["config"])
    raise ci.Issue("Unknown action.")

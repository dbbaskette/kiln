"""Derive a local triage list from retained runs. Never include console text."""
import hashlib
import json
import re
import time

import kiln_ci as ci

LONG_WAIT = 300
FAILED = {"Failed", "Cleanup failed", "Interrupted", "Runner error"}


def diagnose(run, step):
    if run["status"] == "Runner error":
        return "Runner", "Runner error"
    if run["status"] == "Interrupted":
        return "Runner", "Worker interrupted"
    if step.get("startingService"):
        return "Service", f"Could not start {step['startingService']} container"
    if run.get("scanningImages") or run["mode"] == "scan" or (
        step.get("trivy") or step.get("findings") is not None
    ):
        if step.get("blocked"):
            return "Scan", "Trivy policy blocked the run"
        return "Scan", "Scan did not complete successfully"
    # Only fixed descriptions from known signatures may leave the log.
    directory = ci.ROOT / "runs" / run["id"]
    if re.fullmatch("[a-f0-9]{32}", run["id"]) and not directory.is_symlink():
        tail = ci.tail(directory / "console.log", 65536).lower()
        for pattern, kind, title in (
            ("submodules and special files require", "Setup", "Source snapshot rejected a submodule or special file"),
            ("permission denied to create role", "Database", "PostgreSQL denied role creation"),
            ("gib free-space reserve", "Setup", "Free space below reserve"),
            ("pipeline timed out", "Timeout", "Pipeline timed out"),
            ("no space left on device", "Setup", "Guest or host ran out of space"),
            ("guest agent did not respond", "Runner", "Guest agent did not respond"),
        ):
            if pattern in tail:
                return kind, title
    if run["mode"] == "build":
        return "Build", "Image build failed"
    if step:
        code = step.get("exit")
        return "Check", "Step failed" + (f" (exit {code})" if isinstance(code, int) else "")
    if run.get("steps") and all(s.get("status") == "Skipped" for s in run["steps"]):
        return "Setup", "Failed before the first step"
    return "Run", run["status"]


def comparison_key(run, step):
    return (run.get("project"), run.get("mode"), run.get("fingerprint"), run.get("planDigest"),
            step.get("name"), step.get("platform"), step.get("image"), step.get("base"))


ADVICE = {
    "Service": "Inspect the service log, image architecture and readiness port before changing the test.",
    "Database": "Check database initialization privileges and run migrations against the disposable database.",
    "Scan": "Compare the current findings and policy with the previous scan.",
    "Setup": "Check snapshot inputs, guest capacity and the free-space reserve.",
    "Timeout": "Compare step timings and service readiness with a passing run.",
    "Cleanup": "Check owned resources in What’s Running before retrying cleanup.",
    "Runner": "Check runner availability and Golden Image readiness.",
}


def report(runs=None, now=None):
    now = time.time() if now is None else now
    buckets = {}
    runs = list(ci.history()) if runs is None else list(runs)
    passes = {}
    for run in runs:
        if (run.get("status") != "Passed" or not run.get("cleaned") or not run.get("fingerprint")
                or run.get("oneOff") or run.get("mode") not in (*ci.SLOTS, "affected")):
            continue
        for step in run.get("steps", []):
            if step.get("status") == "Passed":
                key = comparison_key(run, step)
                passes[key] = max(passes.get(key, (0, "")), (run["started"], run["id"]))
    for run in runs:
        if not all(run.get(k) for k in ("id", "mode", "status")) or not isinstance(run.get("started"), (float, int)):
            continue
        checkout = run.get("name") or run.get("project") or run["mode"]
        status = run["status"]
        steps = run.get("steps", [])
        failed = next((s for s in steps if s.get("status") == "Failed"), {})
        first = next((s for s in steps if s.get("started")), {})
        step = failed or first or (steps[0] if steps else {})
        job = step.get("name") or run["mode"]
        events = []
        if status == "Cleanup failed" or (run.get("finished") and run.get("cleaned") is False):
            events.append(("Cleanup", "Cleanup incomplete"))
        if status in FAILED and (status != "Cleanup failed" or failed):
            events.append(diagnose(run, failed))
        # Older records predate admission timestamps. First step start is an upper bound.
        start = run.get("admitted") or first.get("started")
        if status == "Queued":
            start = now
        wait = max(0, int(start - run["started"])) if start else None
        if (wait is not None and wait >= LONG_WAIT and status not in ("Cancelled", "Canceled")
                and run["mode"] in ("quick", "affected", "full", "release", "scan", "build", "verify")):
            events.append(("Delay", "At least 5 minutes before start"))
        for category, title in events:
            group = [run.get("sourceID") or run.get("project") or checkout, category, title]
            if category != "Delay":
                group.extend([run["mode"], job, step.get("platform")])
            key = hashlib.sha256(json.dumps(group).encode()).hexdigest()
            bucket = buckets.setdefault(key, dict(id=key, category=category, title=title, items=[]))
            if category in ADVICE:
                bucket["advice"] = ADVICE[category]
            match = None
            if category == "Check" and failed and run.get("fingerprint") and not run.get("oneOff"):
                match = passes.get(comparison_key(run, failed))
                if match:
                    bucket["mixedResults"] = bucket.get("mixedResults", 0) + 1
            bucket["items"].append(dict(
                passingRun=match[1] if match else None,
                id=run["id"], project=run.get("sourceName") or checkout, checkout=checkout, scopeID=group[0],
                job=job, status=status, started=run["started"], wait=wait,
                revision=(run.get("commit") or "")[:10], platform=step.get("platform") or "",
                guest=step.get("base") or step.get("image") or "",
            ))
    for bucket in buckets.values():
        bucket["items"].sort(key=lambda item: (item["started"], item["id"]), reverse=True)
    return sorted(buckets.values(), key=lambda group: group["items"][0]["started"], reverse=True)

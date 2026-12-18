"""Local run provenance, conservative change selection and history aggregates."""
import hashlib
import json
import os
from pathlib import Path
import subprocess as sp
import time

import kiln_ci as ci


def attribution(mode):
    """Display hints only. Never read prompts, command lines or client session files."""
    source = os.environ.get("KILN_INITIATOR", "")
    if source not in ("codex", "claude", "app", "cli"):
        if os.environ.get("CODEX_THREAD_ID") or os.environ.get("CODEX_SESSION_ID"):
            source = "codex"
        elif os.environ.get("CLAUDECODE") or os.environ.get("CLAUDE_CODE_SESSION_ID"):
            source = "claude"
        else:
            source = "cli"
    session = ""
    if source in ("codex", "claude"):
        keys = ("CODEX_THREAD_ID", "CODEX_SESSION_ID") if source == "codex" else ("CLAUDE_CODE_SESSION_ID",)
        raw = next((os.getenv(k) for k in (*keys, "T3CODE_THREAD_ID") if os.getenv(k)), "")
        if raw:
            session = hashlib.sha256((source + raw).encode()).hexdigest()[:10]
    return dict(initiator={"app": "Kiln", "cli": "CLI"}.get(source, source.capitalize()),
                sessionTag=session, trigger=mode)


def branch_base(repo):
    for name in ("main", "master"):
        try:
            return name, ci.git(repo, "rev-parse", "--verify", "refs/heads/" + name).decode().strip()
        except sp.CalledProcessError:
            continue
    return "", ""


def changed(repo):
    """Use both sides of renames, unstaged edits, deletes and new snapshot files."""
    branch = ci.checkout_labels(repo, False).get("branch")
    name, tip = branch_base(repo)
    if not name or not branch or branch == "Detached HEAD":
        return "", set()
    if name == branch:
        base = ci.git(repo, "rev-parse", "--verify", "HEAD^").decode().strip()
    else:
        base = ci.git(repo, "merge-base", tip, "HEAD").decode().strip()
    paths = ci.git(repo, "diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--name-only",
                   "-z", base, "--") + ci.git(repo, "ls-files", "--others", "--exclude-standard", "-z")
    return base, {p.decode() for p in paths.split(b"\0") if p}


def impact(project):
    repo = Path(project["path"])
    steps = [s for s in ci.plan(project["config"], "full") if not s.get("scan")]
    base, paths = "", set()
    try:
        base, paths = changed(repo)
    except (OSError, UnicodeError, sp.SubprocessError):
        pass
    matches = [[root for root in s.get("paths", []) if any(
        p == root or p.startswith(root + "/") for p in paths)] for s in steps]
    roots = {root for group in matches for root in group}
    reason = ""
    if not base:
        reason = "No reliable Git baseline."
    elif not paths:
        reason = "No changed files."
    elif not any("paths" in s for s in steps):
        reason = "Add paths to independent checks to enable selection."
    elif any(p in (".kiln-ci.yml", ".tart-ci.yml") or not any(
            p == root or p.startswith(root + "/") for root in roots) for p in paths):
        reason = "Pipeline or unmapped files changed."
    skipped = [i for i, s in enumerate(steps) if not reason and s.get("paths") and not matches[i]]
    return dict(base=base, changed=len(paths), reason=reason, skipped=skipped,
                omitted=[steps[i]["name"] for i in skipped],
                reasons=[", ".join(matches[i]) or "Always included" for i in range(len(steps)) if i not in skipped],
                pathsDigest=hashlib.sha256(json.dumps(sorted(paths)).encode()).hexdigest())


def selected(config, report):
    steps = [s for s in ci.plan(config, "full") if not s.get("scan")]
    return dict(config, steps=[s for i, s in enumerate(steps) if i not in report["skipped"]])


def summary(runs, days, now=None):
    now = time.time() if now is None else now
    projects, agents, daily = {}, {}, {}
    totals_template = dict(count=0, passed=0, failed=0, seconds=0, wait=0, timed=0, omitted=0)

    def add(table, key, label):
        return table.setdefault(key, dict(totals_template, id=key, name=label))

    totals = totals_template.copy()
    for r in runs:
        end = r.get("finished")
        if (not end or not now - days * 86400 <= end <= now or r.get("readiness")
                or r.get("mode") not in (*ci.SLOTS, "affected", "scan", "build", "verify", "workspace")
                or r.get("status") not in ("Passed", "Failed", "Cleanup failed", "Runner error", "Interrupted")):
            continue
        pid = r.get("sourceID") or r.get("project") or r["name"]
        agent = r.get("initiator") or (r.get("client") or "Unknown").capitalize()
        day = time.strftime("%Y-%m-%d", time.localtime(end))
        for row in (totals, add(projects, pid, r.get("sourceName") or r["name"]),
                    add(agents, agent, agent), add(daily, day, day)):
            row["count"] += 1
            row["passed" if r["status"] == "Passed" else "failed"] += 1
            row["seconds"] += max(0, round(end - r["started"]))
            if r.get("admitted"):
                row["timed"] += 1
                row["wait"] += max(0, round(r["admitted"] - r["started"]))
            row["omitted"] += len(r.get("impact", {}).get("omitted", []))
    return dict(totals=totals, projects=sorted(projects.values(), key=lambda x: (-x["failed"], -x["count"])),
                agents=sorted(agents.values(), key=lambda x: -x["count"]),
                daily=[daily[k] for k in sorted(daily)])


def report(days):
    import shared
    result = summary(ci.history(), days)
    stats = shared.state(ci.ROOT)["stats"].values()
    result.update(saved=sum(s["saved"] for s in stats), hits=sum(s["hits"] + s["host"] for s in stats),
                  downloads=sum(s["downloads"] for s in stats))
    return result

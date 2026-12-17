"""Bounded first-parent CI bisection. Checkout files only in disposable project storage."""

from pathlib import Path
import fcntl
import os
import re
import subprocess as sp
import uuid
import time

import kiln_ci as ci
import lab
import workspace


def materialize(repo, commit, destination):
    ci.check(re.fullmatch("[0-9a-f]{40,64}", commit), "Invalid commit.")
    destination.mkdir()
    # Extract blobs directly. No checkout, filters, attributes, hooks, submodules or links.
    tree = ci.git(repo, "ls-tree", "-rz", commit)
    ci.check(len(tree) < 16 * 1024 * 1024, "Repository tree is too large.")
    with sp.Popen(
        [*ci.GIT, "-C", repo, "cat-file", "--batch"],
        stdin=sp.PIPE,
        stdout=sp.PIPE,
        stderr=sp.DEVNULL,
    ) as reader:
        total = 0
        try:
            for row in tree.split(b"\0"):
                if not row:
                    continue
                info, name = row.split(b"\t", 1)
                mode, kind, oid = info.split()
                ci.check(
                    mode in [b"100644", b"100755"] and kind == b"blob",
                    "Bisect requires regular tracked files.",
                )
                path = destination / os.fsdecode(name)
                ci.check(
                    destination in path.parents
                    and ".." not in path.parts
                    and ".git" not in path.parts,
                    "Unsafe tree.",
                )
                path.parent.mkdir(exist_ok=True, parents=True)
                reader.stdin.write(oid + b"\n")
                reader.stdin.flush()
                key, kind, size = reader.stdout.readline(128).split()
                total += int(size)
                ci.check(
                    key == oid and kind == b"blob" and total <= 512 * 1024 * 1024,
                    "Unsupported revision size.",
                )
                with path.open("xb") as out:
                    remaining = int(size)
                    while remaining:
                        chunk = reader.stdout.read(min(remaining, 1048576))
                        ci.check(chunk, "Missing blob.")
                        out.write(chunk)
                        remaining -= len(chunk)
                ci.check(reader.stdout.read(1) == b"\n", "Incomplete snapshot.")
                if mode == b"100755":
                    path.chmod(0o755)
        finally:
            reader.kill()


class Probe(ci.Pipeline):
    def capture(self):
        self.record.update(commit=self.commit, bisect=self.failure)
        materialize(self.repo, self.commit, self.source)
        self.save()


def run(pid, uid):
    project = workspace.project_for(pid)
    repo = Path(project["path"])
    report = lab.diagnose(pid, ci.identifier(uid))
    ci.check(
        report.get("replay") and report.get("base") and report.get("commit"),
        "Need a retained failure and a previous pass.",
    )
    old, new = report["base"], report["commit"]
    ci.check(
        old != new and all(re.fullmatch("[0-9a-f]{40,64}", c) for c in [old, new]),
        "Choose two different commits.",
    )
    orig = ci.ROOT / "runs" / uid
    plan = ci.load(orig / "replay/plan.json")
    ci.check(
        plan["project"] == pid and plan["commit"] == new and plan["mode"] in ci.SLOTS,
        "Replay changed.",
    )
    config = ci.validate(plan["config"])
    ci.check(
        not config.get("services")
        and all(
            not s.get("secrets") and s.get("platform") != "macos"
            for s in config["steps"]
        ),
        "Bisect supports Linux pipelines without services or secrets.",
    )
    ci.check(
        config.get("security", "off") == "off" or plan["mode"] == "quick",
        "Use a pipeline without a scanner for bisection.",
    )
    commits = (
        ci.git(repo, "rev-list", "--first-parent", "--max-count=65", new)
        .decode()
        .splitlines()
    )
    ci.check(old in commits, "No common first-parent range within 64 commits.")
    commits = commits[: commits.index(old) + 1][::-1]
    attempts = []
    config = dict(
        config, cache=False, timeout=min(300, config.get("timeout", 300)), artifacts=[]
    )

    def probe(index):
        folder = ci.ROOT / "runs" / uuid.uuid4().hex
        folder.mkdir()
        with (folder / "lease").open("a") as lease:
            fcntl.flock(lease, fcntl.LOCK_EX)
            job = Probe(repo, config, plan["mode"], folder, pid)
            job.commit = commits[index]
            job.failure = uid
            result = job.run()
        step = next((s for s in result["steps"] if s["status"] == "Failed"), {})
        attempts.append(
            dict(commit=commits[index], status=result["status"], run=folder.name)
        )
        ci.check(result.get("cleaned"), "Probe needs cleanup. Inspect All runs.")
        if result["status"] == "Passed":
            return True
        ci.check(
            result["status"] == "Failed"
            and step.get("name") == report["step"]
            and step.get("exit")
            and step["exit"] == report.get("exit"),
            "Inconclusive. Another failure or cancellation interrupted the search.",
        )
        return False

    with (orig / "bisect.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        start, end = 0, len(commits) - 1
        outcome = "Inconclusive. Check probe runs."
        try:
            ci.check(
                probe(start) and not probe(end),
                "Committed endpoints did not reproduce a pass and matching failure.",
            )
            while end - start > 1:
                mid = (start + end) // 2
                if probe(mid):
                    start = mid
                else:
                    end = mid
            ci.check(
                not probe(end),
                "Inconsistent result on retry. Investigate intermittent failures.",
            )
            outcome = (
                "Candidate regression · "
                + commits[end][:12]
                + " · matching check and exit code on retry."
            )
        finally:
            ci.write(
                orig / "investigation.json",
                dict(at=time.time(), attempts=attempts, summary=outcome),
            )
    return dict(message=outcome)

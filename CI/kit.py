"""Disposable skill checks and provisioning a fresh Mac clone."""

import hashlib
import fcntl
import os
import shlex
import subprocess as sp
import time
import uuid

import discovery
import stacks
import studio
import kiln_ci as ci

FORMULAE = {
    "git": "git",
    "gh": "gh",
    "node": "node",
    "python": "python3",
    "maven": "mvn",
    "go": "go",
    "rust": "cargo",
    "gradle": "gradle",
}
CASKS = {"codex": "codex", "claude-code": "claude"}
TOOLS = {**FORMULAE, **CASKS}


class Trial(ci.Pipeline):
    def capture(self):
        self.record.update(
            name="Skill test · " + self.meta["name"],
            detail="Preparing isolated sample",
            skillPins={self.meta["name"]: self.meta["id"]},
        )

    def execute(self):
        self.pending = {}
        self.deadline = time.monotonic() + 180
        self.record["status"] = "Running"
        state = self.record["steps"][0]
        state.update(status="Running", started=time.time())
        self.save()
        files = discovery.cached(self.meta["id"])
        discovery.store_files(self.source, files)
        command = "test -s /skill/SKILL.md"
        if self.script:
            script = shlex.quote("/skill/" + self.script)
            command = (
                "python3 " if self.script.endswith(".py") else "/bin/sh "
            ) + script
        code = (
            """set -eu
mkdir /tmp/example
cd /tmp/example
echo sample > README.md
trap 'echo "Sample files after trial"; find . -maxdepth 3 -type f | head -60' EXIT
"""
            + command
        )
        spec = ci.recipe(
            self.config["steps"][0]["image"],
            network=False,
            mounts=[ci.mount(self.source, "/skill")],
            command=["/bin/sh", "-c", code],
        )
        try:
            self.run_container(spec, self.dir, state)
            state["status"] = "Passed"
        finally:
            if state["status"] == "Running":
                state["status"] = "Failed"
            state["finished"] = time.time()
            self.record["detail"] = "Offline skill test · " + state["status"]


def drive(meta, script):
    ci.check(
        not script or (script in meta["scripts"] and script.endswith((".py", ".sh"))),
        "Choose a reviewed shell or Python script.",
    )
    cfg = {
        "steps": [
            {
                "name": "Offline skill trial",
                "image": "python:3.13-bookworm"
                if script.endswith(".py")
                else "alpine:3.22",
                "memory": 512,
                "run": ":",
            }
        ],
        "cache": False,
    }
    discovery.root().mkdir(exist_ok=True, parents=True)
    job = studio.launch(
        Trial,
        {"id": "0" * 32, "path": str(discovery.root())},
        cfg,
        "quick",
        meta=meta,
        script=script,
    )
    result = ci.tail(ci.ROOT / "runs" / job["id"] / "console.log", 4096)
    return dict(
        message=f"{job['detail']} · {job['finished'] - job['started']:.1f}s · 512 MiB limit · cleaned {job['cleaned']}\n"
        + result
    )


def provisioning(tools, skills):
    ci.check(
        isinstance(tools, list) and all(t in TOOLS for t in tools),
        "Unrecognized developer tool.",
    )
    lines = [
        "set -eu",
        'test "$(uname -s)" = Darwin',
        "export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH",
        "sw_vers",
    ]
    if tools:
        lines += [
            'command -v brew || { echo "Choose a base with Homebrew installed."; exit 1; }',
            "export HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_AUTO_UPDATE=1",
        ]
    for t in tools:
        binary = TOOLS[t]
        lines += [
            f"command -v {binary} || brew install "
            + ("--cask " if t in CASKS else "")
            + t,
            "command -v " + binary,
        ]
    if skills:
        lines += [
            'src="/Volumes/My Shared Files/KilnSkills"',
            'test -d "$src"',
            'cd "$HOME"',
            "test ! -e .kiln-profile",
            "test ! -L .kiln-profile",
            'cp -R "$src" .kiln-profile',
            "for client in .agents .claude; do",
            '  test ! -L "$client" && test ! -L "$client/skills" || exit 1',
            '  mkdir -p "$client/skills"',
            '  for folder in "$HOME"/.kiln-profile/*; do',
            '    target="$client/skills/$(basename "$folder")"',
            '    test ! -e "$target" && test ! -L "$target" || exit 1',
            '    ln -s "$folder" "$target"',
            "  done",
            "done",
        ]
    return "\n".join(lines)


class BaseBuilder(stacks.Stack):
    def run(self):
        self.setup()
        n = self.stack["nodes"][0]
        goal = self.goal
        try:
            with (ci.ROOT / "environment.lock").open("a") as guard:
                fcntl.flock(guard, fcntl.LOCK_EX)
                studio.admit(self)
                self.record.update(
                    status="Running",
                    name="Build Mac · " + goal,
                    detail="Preparing disposable clone",
                )
                self.save()
            self.deadline = time.monotonic() + 1800
            ci.check(
                self.expected_base == base_identity(n["image"]),
                "Selected base changed. Review again.",
            )
            self.start_node(n)
            state = self.states["mac"]
            vm = state["vm"]
            self.record["detail"] = "Waiting for Tart Guest Agent"
            self.save()
            for _ in range(30):
                self.watch()
                try:
                    if (
                        stacks.tart(
                            "exec",
                            vm,
                            "/usr/bin/uname",
                            "-s",
                            timeout=5,
                            required=False,
                        )
                        == "Darwin"
                    ):
                        break
                except sp.TimeoutExpired:
                    pass
                time.sleep(2)
            else:
                raise ci.Issue(
                    "No logged-in macOS Guest Agent. Use a prepared clean Mac base."
                )
            self.record["detail"] = "Provisioning " + goal
            self.save()
            with (self.dir / "console.log").open("ab") as log:
                proc = sp.Popen(
                    ["tart", "exec", vm, "/bin/sh", "-c", self.script],
                    stdout=log,
                    stderr=log,
                    stdin=sp.DEVNULL,
                    env=ci.environment(),
                )
                try:
                    while proc.poll() is None:
                        self.watch()
                        time.sleep(0.5)
                    ci.check(
                        proc.returncode == 0,
                        "Provisioning failed. "
                        + ci.tail(self.dir / "console.log", 360),
                    )
                finally:
                    if proc.poll() is None:
                        proc.kill()
                        proc.wait(timeout=5)
            self.watch()
            stacks.tart("stop", vm, timeout=60)
            self.vms[vm].wait(timeout=35)
            self.watch()
            ci.check(
                stacks.identity(stacks.vm_root() / vm) == self.record["stackVMs"][vm],
                "Clone identity changed.",
            )
            ci.check(
                not os.path.lexists(stacks.vm_root() / goal),
                "Destination already exists.",
            )
            stacks.tart("rename", vm, goal)
            del self.record["stackVMs"][vm]
            state.pop("vm")
            state["status"] = "Passed"
            self.record.update(status="Passed", detail="Created stopped base " + goal)
        except Exception as exc:
            self.record.update(
                status="Cancelled" if isinstance(exc, ci.Cancelled) else "Failed",
                detail=ci.redact(str(exc))[:600],
            )
            self.log(self.record["detail"] + "\n")
        finally:
            self.cleanup()
            clean = not self.record["stackVMs"]
            if not clean:
                self.record.update(status="Cleanup failed")
            self.record.update(cleaned=clean, finished=time.time())
            self.save()
        return self.record


def base_identity(base):
    return hashlib.sha256(
        repr(stacks.identity(stacks.vm_root() / base)).encode()
    ).hexdigest()


def build(args):
    discovery.root().mkdir(exist_ok=True, parents=True)
    goal = stacks.compose.label(args["name"])
    base = stacks.compose.label(args["base"])
    ci.check(not os.path.lexists(stacks.vm_root() / goal), "Choose an unused VM name.")
    ci.check(
        args.get("identity") == base_identity(base),
        "Selected base changed. Review again.",
    )
    n = dict(
        name="mac",
        kind="vm",
        clone="disposable",
        image=base,
        memory=ci.number(args["memory"], 2048, 32768),
        cpus=ci.number(args["cpus"], 1, 16),
        ports=[],
        mounts=[],
        depends=[],
        environment={},
    )
    if args.get("profile"):
        p = discovery.profile(discovery.library(), args["profile"])
        ci.check(p["stamp"] == args.get("stamp"), "Profile changed. Review again.")
        n["skills"] = p
    script = provisioning(args["tools"], n.get("skills"))
    stack = dict(
        file="Mac base", branch=uuid.uuid4().hex, nodes=[n], memory=n["memory"]
    )
    result = studio.launch(
        BaseBuilder,
        dict(id="0" * 32, path=str(discovery.root())),
        {},
        "stack",
        scan=False,
        goal=goal,
        script=script,
        expected_base=args["identity"],
        stack=stack,
        root=discovery.root(),
    )
    return dict(message=result["detail"])


def prepare(args):
    base = stacks.compose.label(args["base"])
    return dict(
        identity=base_identity(base),
        script=provisioning(args["tools"], args.get("profile")),
    )

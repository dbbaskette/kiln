"""Machine and human interface to the same jobs and storage as Kiln.app."""

import argparse
import heapq
import json
import os
from pathlib import Path
import re
import shutil
import subprocess as sp
import sys
import time
import uuid

import kiln_ci as ci
import services

MODES = (*ci.SLOTS, "scan")
ACTIVE = ("Queued", "Running", "Cleaning")
EXIT = {
    0: "success or accepted",
    1: "unsuccessful job",
    2: "invalid or unavailable",
    3: "wait timed out",
    4: "cleanup required",
    130: "cancelled",
}
HERE = Path(__file__).resolve().parent


class Parser(argparse.ArgumentParser):
    def __init__(self, **kw):
        super().__init__(allow_abbrev=False, **kw)

    def error(self, message):
        raise ci.Issue(f"{self.prog}: {message}. Use {self.prog} --help.")


def commands():
    parser = Parser(
        prog="kiln",
        description="Kiln • local builds, disposable guests and agent workspaces",
        epilog="Start with kiln ci plan --mode full. Use kiln schema for the machine-readable command catalog.",
    )
    parser.add_argument("--json", action="store_true", help="One compact JSON result, including on error")
    parser.add_argument("--version", action="version", version="kiln CLI v1")
    groups = parser.add_subparsers(required=True)
    catalog = []

    def command(parent, name, description, **kw):
        p = parent.add_parser(name, help=description, description=description, **kw)
        p.set_defaults(operation=p.prog[5:])
        catalog.append(p)
        return p

    def group(name, description):
        return groups.add_parser(name, help=description).add_subparsers(required=True)

    def path(p):
        p.add_argument("--path", default=".", help="Trusted Git root, defaults to current directory")

    def run_id(p):
        p.add_argument("id", help="Exact local run ID")

    def confirm(p):
        p.add_argument("--yes", required=True, action="store_true", help="Confirm this state change")

    command(groups, "schema", "List commands, arguments and exit codes")
    command(groups, "doctor", "Check local runtime availability without starting guests")
    projects = group("project", "Saved local projects")
    command(projects, "list", "List projects without their environment or commands")
    path(command(projects, "add", "Register detected checks once, preserving existing settings"))
    path(command(projects, "show", "Show the saved or detected project and configuration digest"))
    jobs = group("ci", "Plan and run disposable checks")
    p = command(jobs, "generate", "Review a proposed .kiln-ci.yml without executing any checks")
    path(p)
    p.add_argument("--write", action="store_true", help="Write the reviewed draft and register this project")
    p.add_argument("--expect", help="Required digest from the generation preview when writing")
    for action, desc in (
        ("plan", "Preview platforms, services and memory without registration"),
        ("run", "Run the saved or detected plan and verify cleanup"),
    ):
        p = command(jobs, action, desc)
        path(p)
        p.add_argument("--mode", choices=(*MODES, "affected"), default="full", help="Default full")
        if action == "run":
            p.add_argument("--reason", choices=("edit", "retry", "pre-push", "pre-merge", "manual"),
                           help="Optional reason shown in run details")
            p.add_argument("--detach", action="store_true", help="Return an ID after startup")
            p.add_argument("--request-id", help="32 lowercase hex digits for safe retries")
            p.add_argument("--expect", help="Require this plan digest")
    p = command(jobs, "exec", "Run a script from stdin in one disposable guest without saving a pipeline")
    path(p)
    guest = p.add_mutually_exclusive_group(required=True)
    guest.add_argument("--image", help="Linux OCI reference")
    guest.add_argument("--base", help="Exact protected Tart VM name")
    p.add_argument("--arch", choices=("arm64", "amd64"), help="Linux image only")
    p.add_argument("--memory", type=int, help="Linux container memory in MiB")
    p.add_argument("--cpus", type=int, help="Linux container CPU count")
    p.add_argument("--service", action="append", choices=tuple(services.CI_PRESETS), default=[],
                   help="Start a disposable service container for this job. Repeat for additional services.")
    p.add_argument("--service-container", action="append", default=[], metavar="NAME=IMAGE,PORT",
                   help="Run an additional disposable TCP service, for example api=nginx:alpine,80.")
    p.add_argument("--postgres-db", help="Initial disposable database name (default is the PostgreSQL user)")
    p.add_argument("--postgres-user", help="Initial disposable PostgreSQL user (default postgres)")
    p.add_argument("--artifact", action="append", default=[], help="Relative output path")
    p.add_argument("--timeout", type=int, default=1800, help="Seconds after admission, 10 to 7200")
    p.add_argument("--name", default="One-off check")
    p.add_argument("--dry-run", action="store_true", help="Preview only")
    path(command(jobs, "latest", "Most recent local run for this project"))
    path(command(jobs, "artifacts", "Browse artifacts across this project's runs"))
    command(jobs, "runner", "Inspect the on-demand GitHub runner service")
    envs = group("environment", "Disposable branch environments for registered projects")
    path(command(envs, "list", "Show live branch environments and their local URLs"))
    path(command(envs, "up", "Run the checked-out branch with .kiln.yml until idle or merged"))
    runs = group("run", "Track runs, view evidence and manage cleanup")
    p = command(runs, "insights", "Summarize local CI history and shared download savings")
    p.add_argument("--days", type=int, choices=(7, 30, 90), default=30)
    command(runs, "failures", "Group failures and long waits across retained runs")
    p = command(runs, "list", "List recent local jobs, newest first")
    p.add_argument("--limit", type=int, default=20)
    p.add_argument("--path", help="Filter by project root")
    p.add_argument("--active", action="store_true")
    for name, desc in (
        ("status", "Read a single run"),
        ("wait", "Wait for completion and return its exit status"),
        ("logs", "Read the redacted console tail"),
        ("artifacts", "List retained output files"),
        ("evidence", "Export a local manifest and hashed artifacts"),
        ("cancel", "Request cancellation of one live job"),
        ("recover", "Retry cleanup of an interrupted job with no live lease"),
        ("replay", "Rerun the retained inputs of a failed job"),
    ):
        p = command(runs, name, desc)
        run_id(p)
        if name == "wait":
            p.add_argument("--timeout", type=int, default=600, help="Seconds. Timeout leaves the job running")
        if name == "logs":
            p.add_argument("--lines", type=int, default=100)
        if name in ("cancel", "recover"):
            confirm(p)
    scans = group("scan", "Trivy checks and reports")
    path(command(scans, "project", "Scan a checkout without running its tests or registering it"))
    command(scans, "cache", "Scan the local Package Library")
    run_id(command(scans, "report", "Read findings from a scan"))
    verify = group("verify", "Kiln Verify and review")
    path(command(verify, "policy", "Inspect project review settings"))
    for name in ("run", "review", "merge-check"):
        p = command(
            verify,
            name,
            {
                "run": "Run verification with optional review",
                "review": "Read-only provider review",
                "merge-check": "Check the saved before-merge policy. Never merges",
            }[name],
        )
        path(p)
        p.add_argument("--base", default="HEAD", required=name == "merge-check")
        p.add_argument("--author", choices=("human", "claude", "codex"), default="human")
        if name != "merge-check":
            p.add_argument(
                "--reviewer",
                choices=("none", "codex", "claude", "auto", "same"),
                default="none",
                required=name == "review",
                help="Default none for verify run",
            )
            p.add_argument("--depth", choices=("quick", "standard", "comprehensive"))
            p.add_argument("--focus", help="Comma-separated review areas, e.g. correctness,security")
        p.add_argument("--requirements-stdin", action="store_true")
    work = group("workspace", "Explicit Claude Code or Codex tasks")
    command(work, "clients", "Check client login availability")
    for name in ("plan", "run"):
        p = command(
            work,
            name,
            "Preview workspace access" if name == "plan" else "Start a worker with its task on stdin",
        )
        path(p)
        p.add_argument("--mode", choices=("hybrid", "local", "isolated"), default="hybrid")
        p.add_argument("--check", choices=MODES, help="Hybrid checks, default full")
        p.add_argument("--step", type=int, help="Isolated guest step, zero-based")
        p.add_argument("--client", required=name == "run", choices=("codex", "claude"))
        if name == "run":
            confirm(p)
    for name in ("patch", "apply", "discard"):
        p = command(work, name, name.capitalize() + " a pending patch")
        run_id(p)
        if name != "patch":
            p.add_argument("--digest", required=True, help="Reviewed patch SHA-256")
            confirm(p)
    vm = group("vm", "VM inventory and CI readiness")
    command(vm, "list", "List local Tart VMs")
    command(vm, "golden", "List protected versions and recorded readiness")
    command(vm, "check", "Test a disposable clone of a Golden Image").add_argument(
        "name"
    )
    k8s = group("k8s", "Operate an isolated Kiln cluster")
    p = command(k8s, "access", "Manage the Mac kubectl context for a local cluster")
    p.add_argument("name")
    p.add_argument("--id", required=True)
    p.add_argument(
        "--action",
        choices=("status", "ensure", "connect", "switch", "restore", "disconnect"),
        default="status",
    )
    p.add_argument("--config")
    p.add_argument("--expect", help="Configuration version returned by access")
    p.add_argument("--restore-previous", action="store_true")
    p = command(k8s, "containers", "Inspect pod containers across namespaces")
    p.add_argument("name")
    p.add_argument("--id")
    for verb in (
        "overview",
        "logs",
        "shell",
        "yaml",
        "scale",
        "restart",
        "rollback",
        "load",
        "deploy",
        "kubectl",
        "helm",
    ):
        p = command(k8s, verb, verb.title() + " in the selected managed guest")
        p.add_argument("name", help="Infrastructure name")
        p.add_argument("--namespace", "-n", default="default")
        if verb in ("shell", "logs"):
            p.add_argument("pod")
            p.add_argument("--container", "-c")
            p.add_argument("--pod-uid")
            p.add_argument("--id")
        if verb == "logs":
            p.add_argument("--previous", action="store_true")
        if verb in ("load", "deploy"):
            p.add_argument("--image", required=True)
            p.add_argument("--arch", choices=("arm64", "amd64"), default="arm64")
        if verb in ("scale", "restart", "rollback", "deploy"):
            p.add_argument("--workload", required=True)
            confirm(p)
        if verb == "deploy":
            p.add_argument("--port", type=int, default=8080)
        if verb == "scale":
            p.add_argument("--replicas", type=int, required=True)
        if verb == "yaml":
            p.add_argument(
                "kind",
                choices=(
                    "pods",
                    "deployments",
                    "services",
                    "ingresses",
                    "persistentvolumeclaims",
                    "jobs",
                    "statefulsets",
                    "daemonsets",
                    "replicasets",
                ),
            )
            p.add_argument("target")
        if verb in ("shell", "kubectl", "helm"):
            p.add_argument("args", nargs=argparse.REMAINDER)
    service_commands = group("service", "Private data services and managed volume recipes")
    command(service_commands, "list", "List data service presets")
    p = command(
        service_commands, "template", "Generate a private Compose service without credentials"
    )
    p.add_argument("name")
    p.add_argument("--persistent", action="store_true")
    p.add_argument("--secret", default="", help="Keychain reference only")
    infra = group("infra", "Manage private Linux infrastructure")
    command(infra, "list", "Show allocated resources and machine IDs")
    p = command(infra, "create", "Create and start an isolated infrastructure machine")
    p.add_argument("name")
    p.add_argument("--driver", choices=("k3s", "kind", "docker"), default="k3s")
    p.add_argument("--version", choices=("1.37", "1.36"), default="1.37")
    p.add_argument("--base", default="Docker Buildx")
    p.add_argument("--cpus", type=int, default=4)
    p.add_argument("--memory", type=int, default=6144)
    p.add_argument(
        "--idle",
        type=int,
        default=30,
        help="Stop after minutes without Kiln commands, zero disables",
    )
    p.add_argument("--intel", action="store_true")
    p.add_argument("--no-kubectl", action="store_true")
    p.add_argument("--kubeconfig")
    for verb in ("status", "start", "stop", "delete", "checkpoint", "restore"):
        p = command(infra, verb, verb.title() + " a managed machine")
        p.add_argument("name")
        if verb in ("delete", "restore", "checkpoint"):
            p.add_argument("--id", required=True)
            confirm(p)
    p = command(k8s, "forward", "Forward a service to loopback until interrupted")
    p.add_argument("name")
    p.add_argument("service")
    p.add_argument("--port", type=int, required=True)
    p.add_argument("--local", type=int, default=0)
    p.add_argument("--open", action="store_true", help="Open the forwarded HTTP service in the default browser")
    p.add_argument("--namespace", "-n", default="default")
    p = command(
        infra, "trust", "Allow a trusted project to create disposable namespaces"
    )
    p.add_argument("name")
    path(p)
    p.add_argument("--id", help="Require this exact machine identity")
    p.add_argument("--revoke", action="store_true")
    confirm(p)
    p = command(
        infra,
        "socket",
        "Serve the dedicated guest Docker API on a private Unix socket until interrupted",
    )
    p.add_argument("name")
    p.add_argument(
        "--testcontainers",
        action="store_true",
        help="Allow the Mac to reach published guest ports for this session",
    )
    confirm(p)
    images = group("image", "OCI container images")
    p = command(
        images, "platforms", "Check Linux architectures before pulling an image"
    )
    p.add_argument("reference")
    command(images, "builders", "List pinned Cloud Native Buildpacks builders")
    command(images, "list", "Browse local images")
    p = command(images, "pull", "Pull an OCI image into Kiln")
    p.add_argument("reference")
    p.add_argument("--arch", choices=("automatic", "arm64", "amd64"), default="automatic")
    p = command(images, "setup-builder", "Provision a new empty Ubuntu Docker Buildx Golden Image")
    p.add_argument("--name", default="Docker Buildx")
    confirm(p)
    path(command(images, "profiles", "Discover kiln.build.yaml and project defaults"))
    p = command(images, "save-profile", "Save one reviewed JSON profile from stdin")
    path(p)
    p.add_argument("name")
    p.add_argument(
        "--revision",
        default="",
        help="Current revision from image profiles for existing files",
    )
    p.add_argument("--default", action="store_true")
    confirm(p)
    p = command(
        images, "checkout", "Clone a public HTTPS Git repository to a new folder"
    )
    p.add_argument("url")
    p.add_argument("directory")
    confirm(p)
    p = command(images, "clear-cache", "Clear only this project's reusable build layers")
    path(p)
    confirm(p)
    p = command(images, "history", "List image builds, timings and local outputs")
    p.add_argument("--path")
    p.add_argument("--limit", type=int, default=100)
    p = command(
        images,
        "build",
        "Build a profile, Dockerfile or a piped Bash recipe in a disposable clone",
    )
    path(p)
    p.add_argument("--tag", help="Guest image:tag to export")
    p.add_argument("--arch", choices=("amd64", "arm64", "both"))
    p.add_argument("--base", help="Protected Linux builder")
    p.add_argument("--profile")
    p.add_argument(
        "--spec-stdin",
        action="store_true",
        help="Read an explicit JSON build specification",
    )
    p.add_argument(
        "--method", choices=("dockerfile", "compose", "script", "buildpacks", "rebase")
    )
    p.add_argument(
        "--builder", help="paketo, paketo-node, paketo-go or an OCI builder reference"
    )
    p.add_argument(
        "--buildpack",
        dest="buildpacks",
        action="append",
        help="Ordered buildpack OCI image",
    )
    p.add_argument(
        "--run-image",
        dest="runImage",
        help="Compatible runtime base for build or rebase",
    )
    p.add_argument("--previous", help="Existing local Kiln Buildpacks image to rebase")
    p.add_argument("--file", help="Tracked file relative to the project")
    p.add_argument("--service", help="Compose service")
    p.add_argument("--cpus", type=int)
    p.add_argument("--memory", type=int, help="MiB")
    p.add_argument("--disk", type=int, help="Grow the clone to this many decimal GB")
    p.add_argument("--cache", choices=("isolated", "fresh", "reuse"))
    p.add_argument("--build-arg", action="append", help="Public NAME=value")
    p.add_argument("--env", action="append", help="Public NAME=value")
    p.add_argument("--secret", action="append", help="NAME=Keychain/reference")
    p.add_argument(
        "--allow-private",
        action="store_true",
        help="Allow reviewed profile input paths and Keychain references",
    )
    p.add_argument(
        "--input", action="append", help="One ignored regular file relative to the root"
    )
    p.add_argument(
        "--oci", help="Also write a new private OCI archive outside the repository"
    )
    p.add_argument("--timeout", type=int)
    p.add_argument("--scan", action="store_true", default=None)
    p.add_argument("--push", help="Publish to an explicit registry/repository:tag")
    p.add_argument(
        "--test", choices=("quick", "full"), help="Gate this build on local CI"
    )
    p.add_argument(
        "--cluster", help="Load and deploy on this running local Kubernetes machine"
    )
    p.add_argument(
        "--stack-out", help="Create a new, reviewable Compose file in this checkout"
    )
    p.add_argument("--workload", default="app")
    p.add_argument("--port", type=int, default=8080)
    p.add_argument("--namespace", default="default")
    p.add_argument(
        "--yes",
        action="store_true",
        help="Confirm publishing or local cluster deployment",
    )
    p.add_argument("--dry-run", action="store_true")
    packages = group("package", "Packages and dependencies")
    command(packages, "storage", "Show managed cache usage, retention limits and cleanup preview")
    command(packages, "list", "Inspect the shared Package Library")
    command(packages, "dependencies", "Compare project dependencies")
    command(packages, "sbom", "Export a local CycloneDX inventory")
    command(groups, "storage", "Report disk use and interrupted jobs without deleting anything")
    d = command(groups, "discover", "Skill and image discovery. Supply a JSON object on stdin")
    d.add_argument(
        "action",
        nargs="?",
        default="list",
        choices="list docker browse inspect mount prepare drive build export import profile bind remove forget".split(),
    )
    st = group("stack", "Compose stacks and mixed VM workloads")
    for name in "list plan up status logs down restart pause resume extend snapshot restore".split():
        p = command(
            st, name, name.capitalize() + " stack" + (" volumes" if name in ("snapshot", "restore") else "")
        )
        if name in ("plan", "up", "snapshot", "restore"):
            path(p)
            p.add_argument("-f", "--file", default="")
            p.add_argument("--profile", dest="profiles", action="append", default=[])
            p.add_argument("--branch", default="")
            p.add_argument("--snapshot", default="", required=name == "restore")
            p.add_argument(
                "--lan", action="append", default=[], help="Expose service:guest-port on private LAN"
            )
            p.add_argument("--observe", default="")
            p.add_argument("--allow-skills", dest="allowSkills", action="store_true")
            p.add_argument("--scan", action="store_true")
            p.add_argument("--build", action="store_true")
        elif name != "list":
            p.add_argument("run")
            p.add_argument("--service", default="")
    return parser, catalog


def schema(catalog):
    rows = []
    for p in catalog:
        args = []
        for a in p._actions:
            if a.dest == "help":
                continue
            args.append(
                dict(
                    name=a.option_strings[-1] if a.option_strings else a.dest,
                    required=a.required,
                    choices=a.choices,
                    description=a.help,
                    default=a.default,
                    repeat=isinstance(a, argparse._AppendAction),
                    type="boolean" if a.nargs == 0 else "integer" if a.type is int else "string",
                )
            )
        rows.append(dict(command=p.prog[5:], description=p.description, arguments=args))
    return dict(
        version=1, commands=rows, exitCodes=EXIT, output="Use --json for a single JSON value on stdout"
    )


def summary(record, *, include_steps=False):
    fields = (
        "id",
        "name",
        "project",
        "mode",
        "status",
        "cleaned",
        "commit",
        "fingerprint",
        "started",
        "finished",
        "directory",
        "execution",
        "client",
        "patch",
        "verifyID",
        "verifyStatus",
        "initiator", "sessionTag", "trigger", "impact", "oneOff", "sourceName", "branch", "queueStage", "admitted",
        "scanRequested", "scanningImages", "imageFindings",
        "replay",
    )
    row = {k: record[k] for k in fields if k in record}
    if include_steps:
        allowed = ("name", "platform", "image", "base", "status", "vm", "container",
                   "driver", "cluster", "versions", "serviceNames", "serviceImages", "servicePorts", "startingService", "failedService",
                   "serviceContainers", "trivy", "findings", "imageFindings")
        row["steps"] = [{k: s[k] for k in allowed if k in s} for s in record.get("steps", [])]
    if record.get("oneOff") and record.get("steps"):
        row["jobName"] = record["steps"][0]["name"]
    return row


def outcome(record):
    if record.get("cleaned") is False:
        return 4
    if record.get("workflow", {}).get("blocked"):
        return 1
    if record.get("status") == "Cancelled":
        return 130
    return (
        0
        if record.get("status") == "Passed" and (record.get("cleaned") or record.get("required") is False)
        else 1
    )


def read_run(uid):
    directory = ci.ROOT / "runs" / ci.identifier(uid)
    path = directory / "run.json"
    ci.check(not directory.is_symlink() and not path.is_symlink(), "Invalid linked run.")
    r = ci.load(path)
    ci.check(r and r["id"] == uid, "No such local run.")
    if r["status"] in ACTIVE and not ci.leased(directory):
        r = ci.load(path)
        if r["status"] in ACTIVE:
            r["status"] = "Interrupted"
    if r.get("mode") == "workspace":
        r.pop("detail", None)
    r["directory"] = str(directory)
    return r


def history(args):
    import studio

    action = args.operation.split()[-1]
    if action == "insights":
        import insights
        return insights.report(args.days), 0
    if action == "failures":
        import failures
        return failures.report(), 0
    if action in ("list", "latest"):
        pid = ci.project_id(Path(args.path)) if args.path else None
        limit = ci.number(getattr(args, "limit", 1), 1, 500)
        rows = (
            summary(r, include_steps=getattr(args, "active", False))
            for r in ci.history()
            if re.fullmatch("[a-f0-9]{32}", r["id"])
            and (pid is None or r["project"] == pid)
            and (not getattr(args, "active", False) or r["status"] in ACTIVE)
        )
        result = heapq.nlargest(limit, rows, key=lambda r: r["started"])
        if action == "list":
            return result, 0
        ci.check(result, "No runs yet for this project.")
        return result[0], 0
    uid = args.id
    r = read_run(uid)
    directory = Path(r["directory"])
    if action == "status":
        return r, 0
    if action == "wait":
        deadline = time.monotonic() + ci.number(args.timeout, 0, 86400)
        while r["status"] in ACTIVE:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return dict(r, timedOut=True), 3
            time.sleep(min(0.5, remaining))
            r = read_run(uid)
        return r, outcome(r)
    if action == "logs":
        count = ci.number(args.lines, 1, 1000)
        tail = ci.dispatch("logs", uid, "quick")["log"]
        return dict(id=uid, log="\n".join(tail.splitlines()[-count:])), 0
    if action == "artifacts":
        return dict(id=uid, path=str(directory / "results"), items=studio.artifacts(r)), 0
    if action == "cancel":
        ci.dispatch("cancel", uid, "quick")
        return dict(id=uid, requested=True), 0
    if action == "recover":
        ci.check(not r.get("cleaned") and not ci.leased(directory), "Job active or already cleaned.")
        return summary(ci.recover(directory)), 0
    data = studio.dispatch(action, dict(project=r["project"], run=uid))
    return data, outcome(data) if action == "replay" else 0


def project(path, mode):
    import chat

    root = ci.project_root(path)
    if mode == "scan" and not ci.project_file(ci.project_id(root)).exists():
        config = ci.scan_config(root)
        return dict(
            id=ci.project_id(root), name=root.name, path=str(root), config=config, registration="none"
        )
    return chat.project_at(str(root), discover=True)


def plan_digest(p, mode):
    import hashlib

    inputs = [p["id"], p["config"], mode, ci.BASE]
    if mode == "affected":
        import insights
        p["impact"] = insights.impact(p)
        inputs.append(p["impact"])
    return hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()


def existing(uid, digest):
    deadline = time.monotonic() + 3
    folder = ci.ROOT / "runs" / uid
    while not (folder / "run.json").exists() and time.monotonic() < deadline:
        time.sleep(0.05)
    r = read_run(uid)
    ci.check(r.get("planDigest") == digest, "Request ID belongs to a different plan. Use a fresh ID.")
    return r


def start(p, args, digest):
    import chat

    mode = args.mode
    ci.check(args.expect is None or args.expect == digest, "Plan changed. Run kiln ci plan again.")
    uid = ci.identifier(args.request_id) if args.request_id is not None else uuid.uuid4().hex
    folder = ci.ROOT / "runs" / uid
    if folder.exists():
        result = existing(uid, digest)
    else:
        if p.get("registration") == "automatic":
            chat.register_new({k: v for k, v in p.items() if k != "impact"})
        if args.detach:
            # The child atomically claims the run directory. It owns the lease,
            # queue and cancellation lifecycle even if the harness disconnects.
            command = [
                sys.executable,
                "-I",
                "-B",
                str(HERE / "kiln"),
                "ci",
                "run",
                "--path",
                p["path"],
                "--mode",
                mode,
                "--request-id",
                uid,
                "--expect",
                digest,
            ]
            if args.reason:
                command.extend(["--reason", args.reason])
            child = sp.Popen(
                command, stdin=sp.DEVNULL, stdout=sp.DEVNULL, stderr=sp.DEVNULL, start_new_session=True
            )
            deadline = time.monotonic() + 15
            while not (folder / "run.json").exists():
                ci.check(
                    child.poll() is None and time.monotonic() < deadline,
                    f"Startup unconfirmed. Check run {uid} before retrying with the same --request-id.",
                )
                time.sleep(0.05)
            result = existing(uid, digest)
        else:
            try:
                result = ci.run_project(p, p["id"], mode, run_id=uid, plan_digest=digest, reason=args.reason)
            except FileExistsError:
                if not folder.exists():
                    raise
                result = existing(uid, digest)
    return observe(result, args.detach)


def observe(result, detach):
    uid = result["id"]
    if result["status"] in ACTIVE and detach:
        return dict(summary(result), accepted=True), 0
    # A foreground retry waits for its original job. It owns no guest and must
    # never cancel the running worker just because this observer disconnected.
    while result["status"] in ACTIVE:
        time.sleep(0.5)
        result = read_run(uid)
    return result, outcome(result)


def one_off(args):
    root = ci.project_root(args.path)
    ci.check(not os.environ.get("TART_WORKER"), "Nested jobs are disabled.")
    config = dict(cache=False, timeout=args.timeout, artifacts=args.artifact)
    if args.service or args.service_container or args.postgres_db is not None or args.postgres_user is not None:
        config["services"] = services.ci_services(args.service, args.postgres_db, args.postgres_user)
        for spec in args.service_container:
            match = re.fullmatch(r"([a-z][a-z0-9_]{0,30})=([a-zA-Z0-9][a-zA-Z0-9._:/@-]*),([0-9]{1,5})", spec)
            ci.check(match, "Use NAME=IMAGE,PORT for a service container.")
            name, image, port = match.groups()
            ci.check(name not in config["services"], "Choose unique service names.")
            config["services"][name] = dict(image=image, port=int(port))
    step = dict(name=args.name, run=stdin_text(65536))
    if args.base is not None:
        ci.check(args.arch is None and args.memory is None and args.cpus is None,
                 "Use --arch, --memory and --cpus only with --image.")
        base = next((row for row in golden() if row["name"] == args.base), None)
        ci.check(base and base["os"] in ("darwin", "linux"), "Select a protected base from kiln vm golden.")
        ci.check_golden(args.base)
        mac = base["os"] == "darwin"
        config["base" if mac else "linuxBase"] = args.base
        step["platform"] = "macos" if mac else "linux-vm"
    else:
        step.update(image=args.image, platform=args.arch or "arm64")
        if args.memory is not None:
            step["memory"] = args.memory
        if args.cpus is not None:
            step["cpus"] = args.cpus
    p = ci.project_for(root, dict(config, steps=[step]))
    if args.dry_run:
        return dict(ci.preview(p, "quick"), registration="none", artifacts=args.artifact), 0
    result = ci.run_project(p, p["id"], "quick", one_off=True)
    return result, outcome(result)


def pipeline(args):
    import chat
    import studio

    cmd = args.operation
    if cmd == "ci generate":
        import pipelines
        import hashlib
        draft = pipelines.draft(args.path, generate=True)
        config = json.loads(draft["text"])
        digest = hashlib.sha256((draft["revision"] + draft["text"]).encode()).hexdigest()
        if args.write:
            ci.check(args.expect == digest, "Review kiln ci generate first and supply its current --expect digest.")
            pipelines.save(args.path, draft["revision"], config)
        return dict(path=draft["path"], existing=draft["pipelineFile"], written=args.write,
                    digest=digest, notes=draft["notes"],
                    pipeline={k: v for k, v in config.items() if k not in pipelines.LOCAL}), 0
    if cmd == "ci exec":
        return one_off(args)
    if cmd == "project list":
        fields = ("id", "name", "path")
        return [
            {k: p[k] for k in fields}
            for p in (ci.load(file) for file in sorted((ci.ROOT / "projects").glob("*.json")))
        ], 0
    if cmd == "ci runner":
        return ci.agent_status(), 0
    if cmd == "ci artifacts":
        return studio.dispatch("artifacts", dict(project=ci.project_id(Path(args.path)))), 0
    mode = getattr(args, "mode", "full")
    # A retry is a lookup of the original request, even after a branch change.
    if cmd == "ci run" and args.request_id and args.expect:
        uid = ci.identifier(args.request_id)
        if (ci.ROOT / "runs" / uid / "run.json").is_file():
            run = existing(uid, args.expect)
            ci.check(run["project"] == ci.project_id(ci.project_root(args.path)) and run["mode"] == mode,
                     "Request ID belongs to another project or mode.")
            return observe(run, args.detach)
    p = project(args.path, mode)
    if cmd.startswith("project "):
        new = p.get("registration") == "automatic"
        if cmd == "project add" and new:
            chat.register_new(p)
        return dict(
            id=p["id"],
            path=p["path"],
            name=p["name"],
            registered=not new or cmd == "project add",
            steps=[s["name"] for s in p["config"]["steps"]],
            digest=chat.fingerprint(p),
        ), 0
    digest = plan_digest(p, mode)
    if cmd == "ci plan":
        return dict(
            ci.preview(p, mode),
            source=p.get("pipelineFile") or ("detected" if p.get("registration") else "local"),
            project=p["id"],
            path=p["path"],
            mode=mode,
            digest=digest,
            registration={"automatic": "on_start"}.get(p.get("registration"), p.get("registration", "saved")),
        ), 0
    ci.plan(p["config"], mode)
    return start(p, args, digest)


def stdin_text(maximum=12000):
    ci.check(not sys.stdin.isatty(), "Pipe the requested text on stdin.")
    text = sys.stdin.read(maximum + 1)
    ci.check(len(text) <= maximum, "Input too large.")
    return ci.string(text)


def workspace(args):
    import chat
    import workspace as work

    action = args.operation.split()[-1]
    if action == "clients":
        return work.dispatch("clients", ""), 0
    if action in ("patch", "apply", "discard"):
        read_run(args.id)
        return work.review(action, args.id, getattr(args, "digest", "")), 0
    ci.check(not os.environ.get("TART_WORKER"), "Nested workspace launches are disabled.")
    p = project(args.path, "full")
    options = {k: v for k, v in vars(args).items() if k in ("mode", "check", "step") and v is not None}
    preview = chat.preview(p, options)
    if action == "plan":
        if args.client:
            import hub

            grant = hub.scope(["agent:" + args.client], p["id"])
            if grant:
                preview["profile"] = dict(name=grant["name"], tools=grant["tools"])
            preview["skillProfile"] = work.skill_profile(args.client, p["id"], args.mode)
        return dict(preview, registration="on_start" if p.get("registration") else "saved"), 0
    options.update(prompt=stdin_text(), client=args.client)
    if p.get("registration"):
        chat.register_new(p)
    result = work.dispatch("workspace", p["id"], options=options)
    result.pop("detail", None)  # The worker stores the beginning of the user prompt here.
    return result, outcome(result)


def verification(args):
    import verify

    root = str(ci.project_root(args.path))
    action = args.operation.split()[-1]
    if action == "policy":
        return verify.dispatch("verify-policy", root), 0
    req = dict(base=args.base, author=args.author, reviewOnly=action == "review")
    if args.requirements_stdin:
        req["requirements"] = stdin_text()
    if action != "merge-check":
        ci.check(not req["reviewOnly"] or args.reviewer != "none", "Choose a reviewer for a review.")
        req["options"] = dict(reviewer=args.reviewer, fixes=False)
        if args.depth:
            req["options"]["depth"] = args.depth
        if args.focus is not None:
            areas = [area.strip() for area in args.focus.split(",")]
            ci.check(all(area in verify.FOCUS for area in areas), "Choose from " + ", ".join(verify.FOCUS))
            req["options"]["focus"] = areas
    result = verify.dispatch("merge-check" if action == "merge-check" else "verify", root, request=req)
    return result, outcome(result)


def golden():
    home = Path(os.environ.get("TART_HOME", ci.HOME / ".tart"))
    catalog = ci.load(home / "kiln-golden/catalog.json", {})
    rows = []
    for item in catalog.get("images", []):
        if item.get("pcID"):
            continue
        uid = str(uuid.UUID(item["id"])).upper()
        check = ci.load(ci.ROOT / "readiness" / (uid + ".json"), {})
        recorded = check.get("ready") if check.get("stamp") == item["stamp"] else None
        rows.append(
            dict(id=uid, name=item["name"], os=item["os"], version=item["version"], lastReadiness=recorded)
        )
    return rows


def execute(args, catalog):
    cmd = args.operation
    group, _, action = cmd.partition(" ")
    if group in ("infra", "k8s"):
        import infra

        return infra.dispatch(action, args), 0
    if group == "service":
        return (
            services.catalog()
            if action == "list"
            else services.template(args.name, args.persistent, args.secret)
        ), 0
    if cmd == "schema":
        return schema(catalog), 0
    if cmd == "doctor":
        import studio

        return dict(
            cli=1,
            home=str(ci.ROOT),
            tart=shutil.which("tart"),
            git=shutil.which("git"),
            containers=os.access(ci.ENGINE, os.X_OK),
            suite=ci.RUNNER.is_file(),
            macOSBase=ci.BASE,
            linuxBase=ci.vm_base({}, "linux-vm"),
            limits=studio.resources(),
        ), 0
    if group == "environment":
        import studio
        pid = ci.project_id(ci.project_root(args.path))
        if action == "list":
            return [dict(summary(r), endpoint=r.get("endpoint"), route=r.get("route"),
                         mergeTarget=r.get("mergeTarget")) for r in studio.active_environments()
                    if r.get("branch") and r["project"] == pid], 0
        result = studio.dispatch("environment", dict(project=pid, branch=True))
        return summary(result), outcome(result)
    if group == "run" or cmd == "ci latest":
        return history(args)
    if group in ("ci", "project"):
        return pipeline(args)
    if group == "workspace":
        return workspace(args)
    if group == "verify":
        return verification(args)
    if group == "scan":
        if action == "report":
            read_run(args.id)
            return ci.dispatch("security", args.id, "quick"), 0
        if action == "cache":
            result = ci.dispatch("scan-cache", "", "scan")
        else:
            p = project(args.path, "scan")
            result = ci.run_project(p, p["id"], "scan")
        return result, outcome(result)
    if cmd == "vm golden":
        return golden(), 0
    if cmd == "vm check":
        result = ci.check_readiness(args.name)
        record = read_run(result["run"])
        return dict(summary(record), ready=result["ready"]), outcome(record)
    if cmd == "vm list":
        return json.loads(
            sp.check_output(
                ["tart", "list", "--source", "local", "--format", "json"],
                timeout=30,
                stderr=sp.PIPE,
                env=dict(os.environ, TART_NO_AUTO_PRUNE="1"),
            )
        ), 0
    if cmd == "image builders":
        import buildpacks

        return [
            dict(name=k, builder=v[0], buildpacks=v[1])
            for k, v in buildpacks.CATALOG.items()
        ], 0
    if cmd == "image setup-builder":
        import builder_setup
        return builder_setup.install(args.name), 0
    if cmd in (
        "image build",
        "image history",
        "image clear-cache",
        "image profiles",
        "image save-profile",
        "image checkout",
    ):
        import build_profiles as profiles

        if action == "clear-cache":
            return profiles.clear_cache(args.path), 0
        if action == "history":
            return profiles.history(args.path, args.limit), 0
        if action == "checkout":
            return profiles.checkout(args.url, args.directory), 0
        if action == "profiles":
            return profiles.inspect(ci.project_root(args.path)), 0
        if action == "save-profile":
            return profiles.save(
                ci.project_root(args.path),
                args.name,
                json.loads(stdin_text(65536)),
                args.revision,
                args.default,
            ), 0
        import workflow

        text = "" if sys.stdin.isatty() else sys.stdin.read(65537)
        ci.check(len(text) <= 65536, "Recipe too large.")
        options = profiles.resolve(args, text)
        result = workflow.run(args, options)
        return result, 0 if args.dry_run else outcome(result)
    if cmd == "image platforms":
        import platforms

        return platforms.check(args.reference), 0
    if group == "image":
        command = [ci.ENGINE, action]
        if action == "pull":
            command += [args.reference, args.arch]
        return json.loads(sp.check_output(command, stderr=sp.PIPE, timeout=1800)), 0
    if group == "package":
        if action == "storage":
            return ci.dispatch("package-storage", "", "quick"), 0
        if action == "list":
            return ci.dispatch("packages", "", "quick"), 0
        import studio

        return studio.dispatch(action, {}), 0
    if group == "storage":
        import storage

        return storage.survey({}), 0
    if group == "discover":
        import discovery

        data = {} if sys.stdin.isatty() else json.loads(sys.stdin.buffer.read(262145) or b"{}")
        ci.check(isinstance(data, dict), "Expected a JSON object.")
        return discovery.dispatch(args.action, data), 0
    if group == "stack":
        import stacks

        options = {k: v for k, v in vars(args).items() if k not in ("operation", "json")}
        if action in ("up", "snapshot", "restore"):
            report = stacks.dispatch("plan", options)
            options["digest"] = report["digest"]
            if action == "up" and not args.json:
                print(json.dumps(report), flush=True)
        result = stacks.dispatch(action, options)
        return result, outcome(result) if action == "up" else 0
    raise ci.Issue("Unknown command.")


def main(argv):
    boundary = argv.index("--") if "--" in argv else len(argv)
    compact = "--json" in argv[:boundary]
    try:
        parser, catalog = commands()
        args = parser.parse_args(
            (["--json"] if compact else []) + [a for a in argv[:boundary] if a != "--json"]
            + argv[boundary:]
        )
        result, code = execute(args, catalog)
        print(json.dumps(result, indent=None if compact else 2, ensure_ascii=False))
        return code
    except KeyboardInterrupt:
        message, code = "Interrupted", 130
    except Exception as exc:
        message = exc.stderr if isinstance(exc, sp.CalledProcessError) and exc.stderr else str(exc)
        if isinstance(message, bytes):
            message = message.decode(errors="replace")
        message, code = ci.redact(message)[:1000], 2
    if compact:
        print(json.dumps(dict(error=message, code=code)))
    else:
        print(message, file=sys.stderr)
    return code

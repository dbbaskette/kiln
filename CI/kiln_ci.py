#!/usr/bin/python3 -I
"""Local CI and host CLI workspaces. Run saved pipeline steps in disposable guests."""
import argparse
import threading
import tempfile
import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import shutil
import signal
import socket
import stat
import subprocess as sp
import struct
import sys
import time
import uuid


def ci_setting(key, default=None):
    """Kiln owns these settings. Tart's own TART_HOME is independent."""
    return os.environ.get("KILN_CI_" + key) or os.environ.get("TART_CI_" + key) or default


HOME = Path.home()
ROOT = Path(ci_setting("HOME", HOME / "Library/Application Support/Tart Library/CI"))
ENGINE = Path(os.environ.get("KILN_CONTAINER_HELPER") or os.environ.get("TART_CONTAINER_HELPER") or
              Path(__file__).resolve().parents[2] / "MacOS/KilnContainers")
STORE = Path(os.environ.get("TART_CONTAINER_HOME", HOME / "Library/Application Support/Tart Library/Containers"))
RUNNER = Path(ci_setting("SUITE", Path(__file__).with_name("kiln-test-vm.sh")))
AGENT = HOME / ".local/share/local-ci-service"
LABEL = "com.dbbaskette.local-ci-service"
TARGET = f"gui/{os.getuid()}/{LABEL}"
PLIST = HOME / "Library/LaunchAgents" / (LABEL + ".plist")
GIT = ["/usr/bin/git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"]
SLOTS = ("quick", "full", "release")
def protected_default(name, os_name):
    home = Path(os.environ.get("TART_HOME", HOME / ".tart"))
    try:
        catalog = json.loads((home / "kiln-golden/catalog.json").read_bytes())
        return any(i["name"] == name and i["os"] == os_name and not i.get("pcID") for i in catalog["images"])
    except (OSError, KeyError, TypeError, ValueError):
        return False


BASE = ci_setting("BASE") or ("tanzu-brand-golden-gate-base" if
    (Path(os.environ.get("TART_HOME", HOME / ".tart")) / "vms/tanzu-brand-golden-gate-base/config.json").is_file()
    else "Golden Gate" if protected_default("Golden Gate", "darwin")
    else "macos-base")
VM_PLATFORMS = ("macos", "linux-vm")
MOUNTS = "/Volumes/My Shared Files"
LOCKS = ("package-lock.json", "pnpm-lock.yaml", "yarn.lock", "requirements.txt", "requirements-dev.txt",
         "uv.lock", "poetry.lock", "go.sum", "go.mod", "pom.xml", "gradle.lockfile", "Cargo.lock", "Package.resolved")
CACHE = {"npm_config_cache": "npm", "PIP_CACHE_DIR": "pip", "UV_CACHE_DIR": "uv", "GOMODCACHE": "go",
         "GRADLE_USER_HOME": "gradle", "YARN_CACHE_FOLDER": "yarn", "XDG_CACHE_HOME": "xdg"}


class Issue(Exception):
    pass


class Cancelled(Issue):
    pass


def check(value, message):
    if not value:
        raise Issue(message)


def load(path, default=None):
    try:
        return json.loads(path.read_bytes())
    except FileNotFoundError:
        return default


def write(path, obj):
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_name("." + uuid.uuid4().hex)
    temp.write_text(json.dumps(obj, indent=2) + "\n")
    temp.replace(path)
    if path.name == "run.json" and path.parent.parent == ROOT / "runs":
        (ROOT / ".activity-generation").touch()


def tail(file, size=32000):
    try:
        fd = os.open(file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, 'rb') as stream:
            info = os.fstat(fd)
            if stat.S_ISREG(info.st_mode):
                stream.seek(max(0, info.st_size - size))
                return stream.read(size).decode(errors="replace")
    except OSError:
        pass
    return ""


def git(repo, *args):
    return sp.check_output([*GIT, "-C", repo, *args], timeout=60, stderr=sp.PIPE)


def identifier(value):
    check(isinstance(value, str) and re.fullmatch("[a-f0-9]{32}", value), "Invalid identifier.")
    return value


def vm_suite(run_id):
    return "kiln-ci-" + run_id[:10]


def project_id(path):
    return hashlib.sha256(os.fsencode(path.resolve())).hexdigest()[:32]


def parse(text):
    check(len(text) <= 65536, "Pipeline exceeds 64 KiB.")
    try:
        return json.loads(text)
    except ValueError:
        # Plain YAML data only. No object tags, aliases or template evaluation.
        result = sp.run(["/usr/bin/ruby", "--disable=gems", "-ryaml", "-rjson", "-e",
                         "puts JSON.generate(YAML.safe_load(STDIN.read))"],
                        input=text, capture_output=True, text=True, timeout=5, env={"PATH": "/usr/bin:/bin"})
        check(result.returncode == 0, "Invalid pipeline. Use JSON or plain YAML without aliases.")
        return json.loads(result.stdout)


def keys(obj, allowed):
    check(isinstance(obj, dict), "Expected a mapping.")
    extra = set(obj) - set(allowed.split())
    check(not extra, "Unknown setting: " + ", ".join(map(str, extra)))


def number(n, lo, hi):
    check(type(n) is int and lo <= n <= hi, f"Expected an integer from {lo} to {hi}, got {n!r}.")
    return n


def string(s):
    check(isinstance(s, str) and s.strip() and "\0" not in s, "Expected nonempty text.")
    return s


def relative(path):
    check(re.fullmatch(r"[A-Za-z0-9_./+-]+", string(path)) and not path.startswith(("/", "-"))
          and not set(path.split("/")) & {"", ".", "..", ".git"}, "Use a relative project path.")
    return path


def secret_bindings(step):
    """A plan may request names only. The native helper checks the local grant at launch."""
    requested = step.get("secrets", {})
    check(isinstance(requested, dict) and len(requested) <= 16, "Use up to 16 secret references.")
    if not requested:
        return []
    check(step.get("platform") not in VM_PLATFORMS, "Secret delivery requires a Linux container.")
    result = []
    reserved = set(CACHE) | {"CI", "CI_SOURCE", "CI_RESULTS", "MAVEN_ARGS", "MAVEN_OPTS", "CARGO_HOME",
                             "PGPASSWORD", "PGUSER", "PGDATABASE", "PGHOST", "PGPORT", "REDIS_PASSWORD", "VALKEY_PASSWORD", "VALKEY_URL", "REDIS_URL"}
    for key, item in requested.items():
        check(isinstance(key, str) and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]{0,95}", key), "Invalid secret key.")
        # Short references support applications that expect the original variable.
        if isinstance(item, str):
            item = dict(ref=item, delivery="env")
        keys(item, "ref delivery")
        ref = item.get("ref")
        delivery = item.get("delivery", "file")
        check(isinstance(ref, str) and len(ref) <= 128 and
              all(re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", segment) for segment in ref.split("/")),
              "Use a Keychain reference such as shared/npm.")
        check(delivery in ("env", "file"), "Choose file or env delivery.")
        names = {key, key+"_FILE"} if delivery == "file" else {key}
        check(not names.intersection(reserved), "Reserved or conflicting secret destination.")
        reserved.update(names)
        result.append(dict(key=key, reference=ref, file=delivery=="file"))
    return result


def validate(config):
    keys(config, "project base linuxBase steps services artifacts cache timeout security")
    check(config.get("security", "off") in ("off", "report", "block", "block-new"), "Security must be off, report, block or block-new.")
    steps = config.get("steps")
    check(isinstance(steps, list) and 1 <= len(steps) <= 24, "Define 1–24 steps.")
    for name in (config.get("base", BASE), config.get("linuxBase", "Ubuntu Server")):
        check(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._ -]{0,90}", string(name))
              and not name.endswith((" ", ".")), "Invalid base name.")
    check(type(config.get("cache", True)) is bool, "Cache must be true or false.")
    number(config.get("timeout", 1800), 10, 7200)
    artifacts = config.get("artifacts", [])
    check(isinstance(artifacts, list), "List the artifact paths.")
    for path in artifacts:
        relative(string(path).rstrip("/"))
    if isinstance(config.get("services"), list):
        from services import ci_services
        config["services"] = ci_services(config["services"])
    services = config.get("services", {})
    check(isinstance(services, dict) and len(services) <= 4, "Define up to four services.")
    for name, service in services.items():
        check(re.fullmatch("[a-z][a-z0-9_]{0,30}", name), "Use lowercase service names.")
        keys(service, "image port memory env command")
        string(service.get("image"))
        number(service.get("port"), 1, 65535)
        number(service.get("memory", 512), 256, 4096)
        command = service.get("command", [])
        check(isinstance(command, list) and all(isinstance(v, str) for v in command), "Use an argument list for service commands.")
        env = service.get("env", {})
        check(isinstance(env, dict) and all(re.fullmatch("[A-Za-z_][A-Za-z0-9_]*", k)
              and isinstance(v, str) for k, v in env.items()), "Use string environment values.")
    for step in steps:
        check(isinstance(step, dict), "Each step needs a mapping.")
        if step.get("platform") in VM_PLATFORMS and step.get("services", True) and "kafka" in services and services["kafka"]["image"] == "apache/kafka:3.9.1":
            raise Issue("Use a Linux container for Kafka tests. The broker advertises a private container hostname.")
        if step.get("platform") == "kubernetes":
            import kube_check
            kube_check.validate(step)
            continue
        if step.get("platform") == "stack":
            keys(step, "name platform file when profiles bases")
            string(step.get("name"))
            check(step.get("when", "quick") in SLOTS, "Choose quick, full or release.")
            check(re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*\.ya?ml", string(step.get("file"))),
                  "Choose a root-level Compose file.")
            for key in ("profiles", "bases"):
                items = step.get(key, [])
                check(isinstance(items, list) and len(items) <= 24 and all(string(v) for v in items),
                      "Use a list of profiles or exact base names.")
            continue
        keys(step, "name run guest image platform when memory cpus services secrets paths")
        if "paths" in step:
            paths = step["paths"]
            check(isinstance(paths, list) and 1 <= len(paths) <= 64, "List 1–64 files or directories per check.")
            for root in paths:
                relative(root)
        secret_bindings(step)
        string(step.get("name"))
        check(step.get("when", "quick") in SLOTS, "Choose quick, full or release.")
        check(type(step.get("services", True)) is bool, "Use true or false for services.")
        platform = step.get("platform", "arm64")
        check(platform in ("arm64", "amd64", *VM_PLATFORMS), "Choose arm64, amd64, linux-vm or macos.")
        check(("run" in step) != ("guest" in step), "Each step needs either run or guest.")
        if "guest" in step:
            check(platform in VM_PLATFORMS, "Guest scripts require a VM.")
            relative(step["guest"])
        else:
            string(step["run"])
            check(step["run"].strip() and step["run"].strip() != "echo 'Set a test command' && exit 1",
                  "Enter a real test command before saving.")
        if platform not in VM_PLATFORMS:
            string(step.get("image"))
            number(step.get("cpus", 2), 1, 8)
            number(step.get("memory", 1024), 256, 8192)
        else:
            check(not {"cpus", "memory", "image"}.intersection(step), "VM resources come from the selected base.")
    return config


def standalone_tests(repo, steps):
    """Detect dependency-free test layouts without reading commands from prose."""
    # Match only files the guest will actually receive. Quote directory names
    # when building shell patterns, and never evaluate file names as code.
    tracked = git(repo, "ls-files", "-z", "--cached", "--others", "--exclude-standard",
                  "--", "tests", "*/tests/*")
    node_patterns, python_files = set(), []
    for raw in tracked.split(b"\0"):
        name = os.fsdecode(raw)
        if not re.fullmatch(r"(?:[a-zA-Z0-9_][a-zA-Z0-9_. -]*/)?tests/[^/]+", name):
            continue
        file = repo / name
        if not file.is_file() or file.is_symlink() or file.parent.resolve() != file.parent:
            continue
        if file.suffix in (".mjs", ".cjs", ".js") and file.name.endswith(".test" + file.suffix):
            node_patterns.add(shlex.quote(str(file.parent.relative_to(repo))) + "/*.test" + file.suffix)
        elif file.name.endswith(".test.py"):
            python_files.append(shlex.quote(name))
    if node_patterns:
        # Node CLI tests may exercise shell scripts that depend on jq.
        uses_jq = sp.run([*GIT, "-C", repo, "grep", "--no-textconv", "-q", "-w", "jq", "--",
                          "scripts/*.sh", "tests/*.sh"], stderr=sp.DEVNULL, timeout=10).returncode == 0
        setup = "apt-get update -qq && apt-get install -y -qq jq\n" if uses_jq else ""
        patterns = sorted(node_patterns, key=lambda x: (x.count("/"), x))
        steps.append(dict(name="Node tests", image="node:22-bookworm", platform="arm64",
                          run=setup + "node --test " + " ".join(patterns)))
    if python_files:
        steps.append(dict(name="Python test scripts", image="python:3.13-bookworm", platform="arm64",
                          run="\n".join("python3 " + name for name in sorted(python_files))))


def pipeline_file(repo):
    """Resolve an explicit pipeline before discovery. Never fall through a broken override."""
    for name in (".kiln-ci.yml", ".tart-ci.yml"):
        path = repo / name
        try:
            mode = path.lstat().st_mode
        except FileNotFoundError:
            continue
        check(stat.S_ISREG(mode), f"Use a regular {name} file.")
        return path
    return None


def read_pipeline(path):
    import pipelines
    try:
        return validate(parse(pipelines.contents(path).decode()))
    except (Issue, UnicodeError, TypeError, AttributeError, ValueError) as error:
        raise Issue(f"{path.name}: {error}") from error


def scan_config(repo):
    # A folder scan uses explicit policy only. Never infer or register test commands.
    path = pipeline_file(repo)
    return read_pipeline(path) if path else {}


def detect(repo):
    config = pipeline_file(repo)
    if config:
        return read_pipeline(config)
    return infer(repo)


def infer(repo):
    steps = []
    def add(name, image, run):
        steps.append(dict(name=name, image=image, run=run, platform="arm64"))
    def has(path):
        return (repo / path).exists()
    if has("scripts/ci/check-newcomer.cjs") and has("scripts/ci/check.sh"):
        add("Python, Node and package checks", "python:3.13-bookworm",
            "apt-get update -qq && apt-get install -y nodejs && pip install -r requirements-dev.txt && "
            "bash scripts/ci/check.sh \"$(command -v python3)\" /results/checks")
    else:
        import pipelines
        if has("package.json") and json.loads(pipelines.manifest(repo, "package.json") or "{}").get("scripts", {}).get("test"):
            add("Node tests", "node:22-bookworm", ("npm ci" if has("package-lock.json") else "npm install") + " && npm test")
        if any(has(p) for p in ("pyproject.toml", "requirements.txt", "setup.py")) or (repo / "tests").is_dir() and any((repo/"tests").glob("test*.py")):
            add("Python tests", "python:3.13-bookworm",
                "".join(f"pip install -r {f} && " for f in ("requirements.txt", "requirements-dev.txt") if has(f))
                + "pip install pytest && python -m pytest")
        if has("go.mod"):
            add("Go tests", "golang:1.25", "go test ./...")
        if has("pom.xml"):
            add("Maven tests", "maven:3.9-eclipse-temurin-21", "mvn -B verify")
        if has("gradlew"):
            add("Gradle tests", "eclipse-temurin:21-jdk", "./gradlew test")
        if has("Cargo.toml"):
            add("Rust tests", "rust:1", "cargo test --locked")
    guest = next((p for p in ("scripts/ci/macos-guest.sh", "scripts/ci/guest-test.sh") if has(p)), None)
    if guest or has("Package.swift"):
        steps.append(dict(name="Mac verification", platform="macos", when="full",
                          **({"guest": guest} if guest else {"run": "swift test"})))
    if not steps:
        standalone_tests(repo, steps)
    if not steps:
        raise Issue("No tests detected. Ask for a test command in chat or add .kiln-ci.yml.")
    return validate(dict(steps=steps, cache=True, base=BASE))


def plan(config, mode):
    if config or mode != "scan":
        validate(config)
    if mode == "scan":
        return [scan_step()]
    if mode == "affected":
        mode = "full"
    chosen = [step for level in SLOTS[:SLOTS.index(mode)+1] for step in config["steps"]
              if step.get("when", "quick") == level]
    check(chosen, "No checks for this mode. Choose Full CI or edit your pipeline.")
    if mode == "release":
        check(any(s.get("when") == "release" for s in chosen), "Add a release step first.")
    if mode != "quick" and config.get("security", "off") != "off":
        chosen.insert(0, scan_step())
    return chosen


def vm_base(config, platform):
    if platform == "linux-vm":
        return config.get("linuxBase", "Ubuntu Server")
    return config.get("base", BASE)


def reservation(steps, services, config=None):
    # Apple Containerization 0.60.0 reserves 128 MiB per VM above the workload limit.
    services = sum(128 + s.get("memory", 512) for s in services.values())
    # Service guests stay up from their first use until cleanup. Checks run serially.
    live = estimate = 0
    for step in steps:
        if step.get("platform") in ("kubernetes","stack"):
            continue  # Child stacks join the live budget at launch, using the edited snapshot.
        if step.get("services", True):
            live = services
        if step.get("platform") in VM_PLATFORMS:
            name = vm_base(config or {}, step["platform"])
            folder = Path(os.environ.get("TART_HOME", HOME / ".tart")) / "vms" / name
            size = load(folder / "config.json", {}).get("memorySize", 4096 << 20) >> 20
        else:
            size = 128 + step.get("memory", 1024)
        estimate = max(estimate, live + size)
    return estimate


def scan_step():
    return dict(name="Trivy security scan", image="aquasec/trivy:0.77.0", memory=2048,
                services=False, scan=True, run="trivy fs --cache-dir /cache/db --no-progress "
                "--scanners vuln,misconfig,secret --severity HIGH,CRITICAL --format json "
                "--output /results/trivy.json /source")


def security_tool():
    sys.dont_write_bytecode = True
    if str(Path(__file__).resolve().parent) not in sys.path:
        sys.path.insert(0, str(Path(__file__).resolve().parent))
    import security
    return security


def read_findings(path, bom=None, *, image=False):
    check(not path.is_symlink() and path.is_file() and path.stat().st_size < 64*1024*1024,
          "Trivy report missing or too large.")
    report = load(path)
    check(isinstance(report, dict) and report.get("ArtifactType") == ("container_image" if image else "cyclonedx" if bom else "filesystem"),
          "Unexpected Trivy report.")
    if bom:
        security_tool().verify_coverage(report, bom)
    findings = []
    for target in report.get("Results", []):
        for group, key in [("Vulnerabilities","VulnerabilityID"), ("Secrets","RuleID"), ("Misconfigurations","ID")]:
            for item in target.get(group, []):
                line = item.get("StartLine") if group == "Secrets" else None
                findings.append(dict(rule=item[key], severity=item["Severity"], target=target.get("Target",""),
                                     package=item.get("PkgName",""), installed=item.get("InstalledVersion",""),
                                     purl=(item.get("PkgIdentifier") or {}).get("PURL", ""),
                                     fixed=item.get("FixedVersion",""), **({"line": line} if line else {})))
    return findings


def snapshot(repo, dest):
    """Copy only Git-listed worktree files, never .git or ignored build trees."""
    commit = git(repo, "rev-parse", "HEAD").decode().strip()
    files = git(repo, "ls-files", "-z", "--cached", "--others", "--exclude-standard")
    digest = hashlib.sha256()
    dest.mkdir()
    for raw in sorted(set(files.split(b"\0")) - {b""}):
        name = os.fsdecode(raw)
        path = repo / name
        if not path.exists() and not path.is_symlink():
            continue
        check(path.parent.resolve() == path.parent and repo in path.parents, f"Unsafe parent for {name}.")
        target = dest / name
        target.parent.mkdir(exist_ok=True, parents=True)
        digest.update(raw + b"\0")
        if path.is_symlink():
            link = path.readlink()
            check(not link.is_absolute() and repo in path.resolve().parents, f"External link: {name}")
            target.symlink_to(link)
            digest.update(b"link" + os.fsencode(link))
            continue
        check(path.is_file(), "Submodules and special files require a separate checkout.")
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb") as source, target.open("xb") as out:
            while chunk := source.read(1024 * 1024):
                digest.update(chunk)
                out.write(chunk)
        mode = path.stat().st_mode & 0o777
        target.chmod(mode)
        digest.update(str(mode).encode())
    return commit, digest.hexdigest()


def cache_key(source, project, step):
    if step.get("scan"):
        return "trivy-" + hashlib.sha256(step["image"].encode()).hexdigest()[:16]
    # Reuse npm's content-addressed store across commands using the same image, architecture and lockfile.
    identity = step
    if (source/"package-lock.json").is_file() and re.fullmatch(r"(?:docker.io/library/)?node:[\w.-]+",step["image"]):
        identity = [step["image"],step.get("platform","arm64")]
    key = hashlib.sha256(json.dumps([project, identity], sort_keys=True).encode())
    for name in LOCKS:
        if (source / name).is_file():
            key.update(name.encode() + b"\0" + (source / name).read_bytes())
    return key.hexdigest()[:24]


def check_golden(name, *, cleanup=False):
    directory = str(Path(__file__).resolve().parent / "Runner")
    if directory not in sys.path:
        sys.path.insert(0, directory)
    import golden
    try:
        golden.check_image(os.environ.get("TART_HOME", HOME / ".tart"), name, cleanup=cleanup)
    except (ValueError, OSError, KeyError, TypeError) as exc:
        raise Issue(f"Check Golden Image {name}. {exc}") from exc


def environment():
    nodes = sorted((HOME / ".nvm/versions/node").glob("v*/bin"), reverse=True)
    return dict(os.environ, PATH=":".join(["/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                                         *map(str, nodes)]), TART_NO_AUTO_PRUNE="1")


def new_id():
    return str(uuid.uuid4()).upper()


def mount(host, guest, readonly=True):
    return dict(id=new_id(), host=str(host), guest=guest, readOnly=readonly)


def recipe(image, **changes):
    uid = new_id()
    return dict(dict(id=uid, name="ci-" + uid[:8].lower(), image=image, architecture="arm64",
                     command=[], environment=[], cpus=1, memory=512, network=True, ports=[], mounts=[]), **changes)


def redact(text):
    text = re.sub(r"(?i)(authorization[:=]\s*(?:bearer |basic )?|[a-z0-9_]*(?:password|secret|token|api_key)\s*[:=]\s*)\S+", r"\1[hidden]", text)
    return re.sub(r"(?:gh[pousr]_|github_pat_)[A-Za-z0-9_]+", "[hidden]", text)


def artifact_script(config, copy="cp -RP"):
    lines = []
    for name in config.get("artifacts", []):
        name = shlex.quote(name.rstrip("/"))
        lines.append(f'if [ -e {name} ]; then mkdir -p "$CI_RESULTS/artifacts/$(dirname {name})"; '
                     f'{copy} {name} "$CI_RESULTS/artifacts/{name}" || exit 1; fi')
    return "\n".join(lines)


def script(config, step, mac=False, exports=None):
    # Work in a disposable guest copy. Never evaluate the command on macOS host.
    preamble = "set -eu\n"

    if mac:
        mount_root = "/mnt/kiln" if step.get("platform") == "linux-vm" else MOUNTS
        preamble += (f'export CI_RESULTS="{mount_root}/results"\nexport CI_SOURCE="{mount_root}/source"\n'
                     'export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"\n')
    else:
        preamble += 'export CI_RESULTS=/results CI_SOURCE=/source\n'
    if exports:
        preamble += 'while [ ! -f "$CI_SOURCE/' + exports + '" ]; do sleep 1; done\n. "$CI_SOURCE/' + exports + '"\n'
    preamble += 'export CI=true\n'
    if step.get("scan"):
        return preamble + "cd /tmp\n" + step["run"]
    if "guest" in step:
        return preamble + 'exec /bin/bash "$CI_SOURCE/' + step["guest"] + '"\n'
    # macOS virtiofs can reject extended-attribute reads even on ordinary files.
    copy = "cp -RXP" if mac and step.get("platform") != "linux-vm" else "cp -RP"
    return (preamble + f'work=$(mktemp -d)\n{copy} "$CI_SOURCE/." "$work/"\ncd "$work"\n'
            + 'collect() {\n:\n' + artifact_script(config, copy) + '\n}\ntrap collect EXIT\n'
            + step["run"] + '\n' + ('printf "PASS\\n" > "$CI_RESULTS/result.txt"\n' if mac else ''))


def remove_owned(uid, owner):
    check(str(uuid.UUID(uid)).upper() == uid, "Invalid container identity.")
    folder = STORE / "machines" / uid
    if not folder.exists():
        return
    check(not folder.is_symlink() and (folder / "ci-owner").read_text() == owner
          and load(folder / "spec.json")["id"] == uid, "Refusing to remove an unrelated workload.")
    (folder / "stop").touch()
    for _ in range(100):
        with (folder / "runtime.lock").open("a") as f:
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                time.sleep(.2)
    sp.run([ENGINE, "remove", uid], check=True, timeout=120)
    check(not folder.exists(), "The engine did not remove " + uid)


def pool():
    package_library()
    import shared
    return shared


def package_library():
    sys.dont_write_bytecode = True
    directory = str(Path(__file__).resolve().parent)
    if sys.path[0:1] != [directory]:
        sys.path.insert(0, directory)
    import packages
    return packages


class Relay:
    """Only accept the current guest on its own Mac vmnet bridge. No LAN binds."""
    @staticmethod
    def bridge(peer):
        import ipaddress
        check(ipaddress.IPv4Address(peer).is_private, "Expected a private guest network.")
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.connect((peer, 1))
            host = probe.getsockname()[0]
        interfaces = sp.check_output(["/sbin/ifconfig"], text=True, timeout=5)
        check(any(block.startswith("bridge") and "\tinet " + host + " " in block
                  for block in re.split(r"\n(?=\S)", interfaces)), "Guest is not on a virtual bridge.")
        return host

    def __init__(self, peer, destination, *, service=False):
        self.host = self.bridge(peer)
        self.peer, self.destination = peer, destination
        self.service = service
        if service:
            self.bridge(destination[0])
        self.sock = socket.socket()
        self.sock.bind((self.host, 0))
        self.port = self.sock.getsockname()[1]
        self.sock.listen(16)
        self.sock.settimeout(.5)
        self.clients = set()
        self.lock = threading.Lock()
        self.thread = threading.Thread(target=self.accept, daemon=True)
        self.thread.start()

    def accept(self):
        while True:
            try:
                client, addr = self.sock.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            with self.lock:
                if addr[0] != self.peer or len(self.clients) >= 64:
                    client.close()
                    continue
                self.clients.add(client)
            threading.Thread(target=self.tunnel, args=(client,), daemon=True).start()

    def upstream(self):
        return self.connection(self.destination, self.service)

    @staticmethod
    @contextlib.contextmanager
    def connection(destination, service):
        if not service:
            with socket.create_connection(destination, timeout=5) as remote:
                yield remote
            return
        # Tart and the engine use different vmnet bridges. Use the system TCP
        # client for the service leg, with no listener or shell on the Mac.
        host, port = destination
        remote, transport = socket.socketpair()
        with remote, transport:
            child = sp.Popen(["/usr/bin/nc", "-4", "-n", "-G", "5", host, str(port)],
                             stdin=transport, stdout=transport, stderr=sp.DEVNULL)
            transport.close()
            try:
                yield remote
            finally:
                if child.poll() is None:
                    child.terminate()
                try:
                    child.wait(timeout=2)
                except sp.TimeoutExpired:
                    child.kill()
                    child.wait()

    def tunnel(self, client):
        import select
        try:
            with client, self.upstream() as remote:
                remote.settimeout(30)
                client.settimeout(30)
                sides = {client: remote, remote: client}
                while sides and self.sock.fileno() >= 0:
                    for incoming in select.select(list(sides), [], [], .5)[0]:
                        data = incoming.recv(65536)
                        if data:
                            sides[incoming].sendall(data)
                        else:
                            sides.pop(incoming).shutdown(socket.SHUT_WR)
        except OSError:
            pass
        finally:
            with self.lock:
                self.clients.discard(client)

    def close(self):
        self.sock.close()
        self.thread.join(timeout=1)
        with self.lock:
            for client in self.clients:
                with contextlib.suppress(OSError):
                    client.shutdown(socket.SHUT_RDWR)




def mac_guests(home):
    """Read Darwin Tart config locks. Do not start diskutil during guest startup."""
    running = set()
    for config in (home / "vms").glob("*/config.json"):
        try:
            with config.open("rb") as file:
                query = struct.pack("=qqihh", 0, 0, 0, fcntl.F_RDLCK, os.SEEK_SET)
                result = fcntl.fcntl(file, fcntl.F_GETLK, query)
                if struct.unpack("=qqihh", result)[3] != fcntl.F_UNLCK and json.load(file).get("os") == "darwin":
                    running.add(config.parent.name)
        except FileNotFoundError:
            continue  # A disposable guest was just removed.
    # Identity helpers may also belong to other virtualization clients.
    processes = sp.run(["/bin/ps", "-axo", "comm="], capture_output=True, text=True, errors="replace", timeout=5)
    external = sum(line.startswith("/System/Library/") and
                   line.endswith("/com.apple.Virtualization.AppleVirtualPlatformIdentity")
                   for line in processes.stdout.splitlines())
    return running, max(len(running), external)


def step_services(step, config):
    if step.get("platform") in ("stack", "kubernetes") or not step.get("services", True):
        return {}
    return config.get("services", {})


def service_images(services):
    return {name: service["image"] for name, service in services.items() if service.get("image")}


def service_ports(services):
    return {name: svc["port"] for name, svc in services.items() if "port" in svc}


def step_record(step, config):
    """Publish the ordered guest plan without commands, credentials or environment."""
    platform = step.get("platform", "arm64")
    row = dict(name=step["name"], platform=platform, status="Waiting")
    if platform in VM_PLATFORMS:
        row["base"] = vm_base(config, platform)
    elif platform == "kubernetes":
        row["driver"] = step.get("driver", "kind")
        for key in ("cluster", "versions"):
            if key in step:
                row[key] = step[key]
    elif platform in ("arm64", "amd64") and step.get("image"):
        row["image"] = step["image"]
    row["trivy"] = bool(step.get("scan"))
    services = step_services(step, config)
    if services:
        row["serviceNames"] = sorted(services)
        row["serviceImages"] = service_images(services)
        row["servicePorts"] = service_ports(services)
    return row


def checkout_labels(repo, one_off):
    """Only display hints. A clone must never inherit its origin's pipeline or grants."""
    labels = {}
    try:
        branch = git(repo, "rev-parse", "--abbrev-ref", "HEAD").decode().strip()
        if branch:
            labels["branch"] = "Detached HEAD" if branch == "HEAD" else branch
        if one_off:
            # Git records local clone origins as paths. Never publish a remote URL.
            origin = git(repo, "config", "--local", "--no-includes", "--get", "remote.origin.url").decode().strip()
            path = Path(origin)
            if path.is_absolute() and path.name and path != repo and not any(ord(c)<32 for c in origin):
                labels["sourceName"] = path.name.removesuffix(".git")
                labels["sourceID"] = hashlib.sha256(os.fsencode(path)).hexdigest()[:32]
    except (OSError, UnicodeError, sp.SubprocessError):
        pass
    return labels


class ContainerMember:
    """Process-like completion handle for a single service in a shared network."""

    def __init__(self, group, uid):
        self.group = group
        self.marker = STORE / "machines" / uid / "finished"

    def poll(self):
        if self.marker.exists():
            return int(self.marker.read_text())
        return self.group.poll()

    @property
    def returncode(self):
        return self.poll()

    def stop(self):
        deadline = time.monotonic() + 42
        while self.poll() is None:
            if time.monotonic() > deadline:
                raise Issue("The service did not stop. Closing the service network.")
            time.sleep(0.1)


class ContainerGroup:
    """One engine-owned private network for a run. Only its controller holds stdin."""
    def __init__(self, directory, names):
        with (directory / "engine.log").open("ab") as log:
            self.process = sp.Popen([ENGINE, "group", ",".join(names), directory.name],
                                    env=environment(), stdin=sp.PIPE, stdout=log, stderr=log)

    def start(self, name, uid):
        self.process.stdin.write(f"{name} {uid}\n".encode())
        self.process.stdin.flush()
        return ContainerMember(self.process, uid)

    def close(self):
        with contextlib.suppress(BrokenPipeError):
            self.process.stdin.close()
        try:
            self.process.wait(timeout=4)
        except sp.TimeoutExpired:
            self.process.kill()
            self.process.wait()


@contextlib.contextmanager
def queue_ticket():
    """Register before capture. A live flock, never a PID or a clock timeout, owns each slot."""
    folder = ROOT / "queue-tickets"
    folder.mkdir(exist_ok=True)
    with (folder / "register.lock").open("a") as guard:
        fcntl.flock(guard, fcntl.LOCK_EX)
        # Hold registration through flock so nobody can mistake a new file for an orphan.
        last = max((int(p.stem) for p in folder.glob("*.ticket") if p.stem.isdigit()), default=0)
        number = max(last + 1, time.time_ns())
        path = folder / f"{number}.ticket"
        owner = path.open("x")
        fcntl.flock(owner, fcntl.LOCK_EX)
    try:
        yield number
    finally:
        with owner:
            path.unlink(missing_ok=True)


def queue_head(number):
    folder = ROOT / "queue-tickets"
    with (folder / "register.lock").open("a") as guard:
        fcntl.flock(guard, fcntl.LOCK_EX)
        for path in folder.glob("*.ticket"):
            if not path.stem.isdigit() or int(path.stem) >= number:
                continue
            try:
                with path.open("rb") as earlier:
                    fcntl.flock(earlier, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    path.unlink(missing_ok=True)  # owner exited without unwinding
            except FileNotFoundError:
                continue
            except BlockingIOError:
                return False
    return True


def queue_positions(runs, now=None):
    """Annotate display copies only. Never promise an ETA for unknown or overdue work."""
    import statistics
    now = time.time() if now is None else now
    waiting = sorted((r for r in runs if r.get("status") == "Queued" and r.get("queueTicket")),
                     key=lambda r: r["queueTicket"])
    if not waiting:
        return
    active = [r for r in runs if r.get("queueTicket") and r.get("status") in ("Running", "Cleaning")]
    def duration(job):
        if job.get("oneOff"):
            return None
        history = sorted((r["finished"], r["finished"] - r["admitted"]) for r in runs
                         if r.get("project") == job.get("project") and r.get("mode") == job.get("mode")
                         and r.get("status") == "Passed" and not r.get("oneOff")
                         and r.get("finished") and r.get("admitted") and r["finished"] > r["admitted"])
        return statistics.median(d for _, d in history[-5:]) if len(history) >= 2 else None

    eta = None
    if len(active) == 1 and active[0].get("admitted"):
        remaining = duration(active[0])
        if remaining and active[0]["admitted"] + remaining > now:
            eta = active[0]["admitted"] + remaining
    for index, run in enumerate(waiting, 1):
        run["queuePosition"] = index
        run.pop("estimatedStart", None)
        if eta:
            run["estimatedStart"] = eta
            seconds = duration(run)
            eta = eta + seconds if seconds else None


class Pipeline:
    step_offset = 0
    guest_transport = False

    def __init__(self, repo, config, mode, run, project, *, plan_digest=None):
        self.repo, self.config, self.dir = repo, config, run
        self.source = run / "source"
        self.deadline = None
        self.services = {}
        self.next_service_log = 0
        self.service_log_sizes = {}
        self.service_network = None
        self.package_session = None
        self.package_dir = None
        self.children = {}
        self.cursors = {}
        self.secret = secrets.token_hex(16)
        self.mask = [self.secret] + [v for service in config.get("services", {}).values()
                                   for v in service.get("env", {}).values() if len(v) > 5]
        self.record = dict(id=run.name, project=project, path=str(repo), name=repo.name,
                           mode=mode, status="Queued", started=time.time(), owned=[], cleaned=False,
                           steps=[step_record(s, config)
                                  for s in ([] if mode == "stack" else plan(config, mode))])
        import insights
        self.record.update(insights.attribution(mode))
        if plan_digest:
            self.record['planDigest'] = plan_digest
        self.save()

    def save(self):
        write(self.dir / "run.json", self.record)

    def log(self, text):
        with (self.dir / "console.log").open("a") as f:
            for value in self.mask:
                text = text.replace(value, "[hidden]")
            f.write(redact(text))

    def watch(self):
        if (self.dir / "cancel").exists():
            raise Cancelled("Cancelled by user.")
        if self.deadline and time.monotonic() > self.deadline:
            raise Issue("Pipeline timed out.")
        snapshot = self.services and time.monotonic() >= self.next_service_log
        for name, uid in self.services.items():
            if snapshot:
                self.service_log(name, uid)
            if self.children[uid].poll() is not None:
                for step in self.record["steps"]:
                    if step.get("status") == "Running" and name in step.get("serviceNames", []):
                        step["failedService"] = name
                raise Issue(f"Service {name} exited early. See the service log.")
        if snapshot:
            self.next_service_log = time.monotonic() + 3

    def service_log(self, name, uid):
        # Separate namespace so a service named console cannot overwrite the run log.
        path = STORE / "machines" / uid / "output.log"
        try:
            size = path.lstat().st_size
            if self.service_log_sizes.get(uid) == size:
                return
            text = tail(path)
            if text:
                values = self.config.get("services", {}).get(name, {}).get("env", {})
                for value in self.mask + [v for v in values.values() if v]:
                    text = text.replace(value, "[hidden]")
                write(self.dir / ("service-" + name + ".json"), dict(log=redact(text)))
                self.service_log_sizes[uid] = size
        except OSError:
            # An optional log must never prevent removal of the service disk.
            return

    def stream(self, file):
        if not file.exists() or file.is_symlink():
            return
        with os.fdopen(os.open(file, os.O_NOFOLLOW | os.O_NONBLOCK | os.O_RDONLY), "rb") as f:
            meta = os.fstat(f.fileno())
            if not stat.S_ISREG(meta.st_mode):
                return
            key = (file, meta.st_ino)
            f.seek(self.cursors.get(key, 0))
            data = f.read(1024 * 1024)
            self.cursors[key] = f.tell()
            if data:
                self.log(data.decode(errors="replace"))

    def bind_secrets(self, spec, step):
        bindings = secret_bindings(step)
        if not bindings:
            return
        check(not step.get("scan"), "Scanners cannot receive Keychain secrets.")
        mode = self.record["mode"]
        purpose = ("environment" if mode in ("environment", "stack") else
                   "agent" if mode == "workspace" or self.record.get("agentReview") else "ci")
        spec.update(secretBindings=bindings,
                    secretContext=dict(run=self.dir.name, project=self.record["project"], purpose=purpose))

    def launch(self, spec, *, member=None):
        uid = spec["id"]
        self.record["owned"].append(uid)
        self.save()
        folder = STORE / "machines" / uid
        folder.mkdir(parents=True)
        (folder / "ci-owner").write_text(self.dir.name)
        write(folder / "spec.json", spec)
        self.children[uid] = self.service_network.start(member, uid) if member else self.spawn(uid)
        return uid

    def spawn(self, uid):
        with (self.dir / "engine.log").open("ab") as log:
            return sp.Popen([ENGINE, "run", uid], stdout=log, stderr=log, stdin=sp.DEVNULL,
                            env=environment())

    def stop_child(self, process):
        if isinstance(process, ContainerMember):
            return process.stop()
        try:
            process.wait(timeout=13)
        except sp.TimeoutExpired:
            process.terminate()
            try:
                process.wait(timeout=5)
            except sp.TimeoutExpired:
                process.kill()
                process.wait(timeout=10)

    def close(self, uid):
        folder = STORE / "machines" / uid
        process = self.children.get(uid)
        if process and process.poll() is None:
            (folder / "stop").touch()
            self.stop_child(process)
        for name, service in self.services.items():
            if service == uid:
                self.service_log(name, uid)
        remove_owned(uid, self.dir.name)
        self.record["owned"].remove(uid)
        self.save()

    def ready(self, name, service):
        import services
        password = services.preset_password(name, service)
        env = dict(service.get("env", {}))
        cache = name in ("redis", "valkey") and "command" not in service
        if cache:
            service = dict(service, command=[name + "-server", "--requirepass", self.secret])
        if password:
            for key, value in services.CATALOG[name]["environment"].items():
                env.setdefault(key, value)
            env.setdefault(password, self.secret)
        if name == "postgres":
            env.setdefault("POSTGRES_PASSWORD", self.secret)
        spec = recipe(service["image"], memory=service.get("memory", 512),
                      command=service.get("command", []),
                      environment=[key + "=" + value for key, value in env.items()])
        # Built-in database images can verify readiness inside the container.
        # Requiring TCP avoids PostgreSQL's temporary init-only Unix socket.
        probe = services.ci_probe(name, service, cache)
        if probe:
            if cache:
                spec["environment"].append(name.upper() + "CLI_AUTH=" + self.secret)
            spec.update(stackHealth=probe, stackInterval=2, stackTimeout=4)
        uid = self.launch(spec, member=name if self.service_network else None)
        self.services[name] = uid
        for step in self.record["steps"]:
            if step.get("startingService") == name:
                step["serviceContainers"] = dict(self.services)
                self.save()
        folder = STORE / "machines" / uid
        self.log(f"Starting disposable service {name} ({service['image']}, container {uid[:8]})…\n")
        probe_deadline = None
        while True:
            self.watch()
            status = load(folder / "status.json", {})
            ip = status.get("ip")
            if ip and status.get("phase") == "running":
                if probe:
                    if status.get("healthy"):
                        break
                    probe_deadline = probe_deadline or time.monotonic() + 90
                    check(time.monotonic() < probe_deadline, f"{name} readiness probe timed out. See the service log.")
                    time.sleep(.25)
                    continue
                # Match the VM relay's network path on macOS. No shell or port publishing.
                if self.service_network or self.guest_transport:
                    import ipaddress
                    address = str(ipaddress.IPv4Address(ip))
                    if sp.run(["/usr/bin/nc", "-4", "-n", "-z", "-G", "1", address,
                               str(service["port"])], stdout=sp.DEVNULL, stderr=sp.DEVNULL).returncode == 0:
                        break
                else:
                    try:
                        with socket.create_connection((ip, service["port"]), timeout=1):
                            break
                    except OSError:
                        pass
                probe_deadline = probe_deadline or time.monotonic() + 90
                check(time.monotonic() < probe_deadline, f"{name} TCP readiness timed out.")
            time.sleep(.25)
        self.log(f"{name} accepts TCP connections.\n")
        prefix = name.upper()
        result = {prefix + "_HOST": ip, prefix + "_PORT": str(service["port"])}
        if password:
            result[prefix + "_PASSWORD"] = env[password]
            user = {"mongodb": "MONGO_INITDB_ROOT_USERNAME", "rabbitmq": "RABBITMQ_DEFAULT_USER"}.get(name)
            result[prefix + "_USER"] = env.get(user, "root")
        if cache:
            result[prefix + "_PASSWORD"] = self.secret
        if name == "postgres":
            result.update(PGHOST=ip, PGPORT=str(service["port"]), PGUSER=env.get("POSTGRES_USER", "postgres"),
                          PGPASSWORD=env["POSTGRES_PASSWORD"], PGDATABASE=env.get("POSTGRES_DB", env.get("POSTGRES_USER", "postgres")))
        return result

    def service_environment(self, peer=None):
        values = dict(self.pending)
        for name in self.services:
            prefix = name.upper()
            host, port = values[prefix + "_HOST"], values[prefix + "_PORT"]
            if peer:
                relay = Relay(peer, (host, int(port)), service=self.service_network is not None or self.guest_transport)
                self.relays.append(relay)
                host, port = relay.host, str(relay.port)
                values.update({prefix + "_HOST": host, prefix + "_PORT": port})
            if name in ("valkey", "redis") and prefix + "_PASSWORD" in values:
                values[prefix + "_URL"] = f"redis://:{self.secret}@{host}:{port}"
                if name == "valkey" and "redis" not in self.services:
                    for key in ("_URL", "_HOST", "_PORT", "_PASSWORD"):
                        values["REDIS" + key] = values[prefix + key]
            if name == "postgres":
                values.update(PGHOST=host, PGPORT=port)
        return values

    def connect(self, peer):
        if not self.pending or self.relays or not peer:
            return
        values = self.service_environment(peer)
        if hasattr(self, "fixtures"):
            relay = Relay(peer, self.fixtures.server_address)
            self.relays.append(relay)
            values["STUDIO_MOCK_URL"] = f"http://{relay.host}:{relay.port}"
            if self.lab["telemetry"]:
                values["OTEL_EXPORTER_OTLP_TRACES_ENDPOINT"] = values["STUDIO_MOCK_URL"] + "/v1/traces"
                values["OTEL_EXPORTER_OTLP_TRACES_PROTOCOL"] = "http/json"
        temporary = self.bridge.with_suffix(".tmp")
        temporary.write_text("".join(f"export {k}={shlex.quote(v)}\n" for k, v in values.items()))
        temporary.replace(self.bridge)
        self.log("Private service connections ready.\n")

    def start_packages(self, peer):
        if self.package_dir and peer and self.package_session is None:
            self.package_session = pool().start(ROOT, peer, self.package_dir, self.package_kinds)
            self.mask.append(self.package_session.token)
            self.log("Mac package sharing • " + ", ".join(self.package_kinds) + "\n")

    def mac_peer(self, output):
        if (not self.pending or self.relays) and (not self.package_dir or self.package_session):
            return
        for vm in output.iterdir():
            if re.fullmatch(vm_suite(self.dir.name) + r"-test-[0-9]+-[0-9]+-[a-f0-9]+", vm.name):
                try:
                    ip = sp.check_output(["tart", "ip", vm.name, "--resolver", "agent"], timeout=4,
                                         env=environment(), stderr=sp.DEVNULL, text=True).strip()
                    self.connect(ip)
                    self.start_packages(ip)
                except (sp.CalledProcessError, sp.TimeoutExpired):
                    pass

    def guest_tick(self, output):
        """Workspace tasks can coordinate a host client with the guest."""

    def linux(self, step, output, env, state):
        link = env
        env = {}
        if link and self.service_network:
            # No relay or credential file in the source snapshot for sibling containers.
            env = self.service_environment()
            link = None
            self.pending = {}
        mounts = [mount(self.source, "/source"), mount(output, "/results", False)]
        protected = bool(step.get("secrets"))
        shared = (not self.package_dir and not protected and self.config.get("cache", True) and not step.get("scan")
                  and package_library().shared_step(step) and not (self.source / ".mvn/maven.config").exists())
        if (not protected and self.config.get("cache", True)) or step.get("scan"):
            key = cache_key(self.source, self.record["project"], step)
            directory = ROOT / "cache" / ("scanner" if step.get("scan") else self.record["project"]) / key
            if shared:
                self.log("Shared Maven Central cache • public releases only\n")
            else:
                state["cache"] = "Reused" if directory.exists() else "Cold"
                self.log(f"Dependency cache • {state['cache']} • {key}\n")
            directory.mkdir(parents=True, exist_ok=True)
            if not step.get("scan"):
                directory.touch()
            mounts.append(mount(directory, "/cache", False))
            env.update({k: "/cache/" + v for k, v in CACHE.items()})
            env["CARGO_HOME"] = "/cache/cargo"
            if self.package_dir:
                # Do not persist a second copy via the project mount. The
                # gateway sets up these clients in disposable guest storage.
                for kind, variable in {"Go": "GOMODCACHE", "npm": "npm_config_cache",
                                       "pip": "PIP_CACHE_DIR", "Cargo": "CARGO_HOME",
                                       "Gradle": "GRADLE_USER_HOME"}.items():
                    if kind in self.package_kinds:
                        env.pop(variable, None)
                state["cache"] = "Shared • " + ", ".join(self.package_kinds)
            if not shared and not (self.package_dir and "Maven" in self.package_kinds):
                env["MAVEN_OPTS"] = "-Dmaven.repo.local=/cache/maven"
        spec = recipe(step["image"], architecture=step.get("platform", "arm64"),
                      memory=step.get("memory", 1024), cpus=step.get("cpus", 2),
                      command=["/bin/sh", "-ec", script(self.config, step, exports=link)],
                      mounts=mounts, environment=[k+"="+v for k, v in env.items()])
        self.bind_secrets(spec, step)
        if self.package_dir:
            spec["mounts"].append(mount(self.package_dir, "/kiln-packages"))
            spec["command"][-1] = self.with_packages(spec["command"][-1], "/kiln-packages")
            self.run_container(spec, output, state, on_peer=self.start_packages)
            return
        if not step.get("scan"):
            if shared:
                package_library().run_maven(self, spec, output, state, ROOT, Relay.bridge, mount)
                return
            self.run_container(spec, output, state)
            return
        report = output / "trivy.json"
        try:
            self.run_container(spec, output, state)
            bom = load(self.source / "bom.json") if self.record.get("packageCount") else None
            findings = read_findings(report, bom)
        finally:
            report.unlink(missing_ok=True)
        write(output / "findings.json", findings)
        self.log(f"{len(findings)} high or critical findings.\n")
        for row in findings[:80]:
            self.log("{severity}  {rule}  {target}  {package}  {fixed}\n".format(**row))
        security_tool().record(self, findings, state)

    def run_container(self, spec, output, state, *, auxiliary=None, on_peer=None):
        member = "kiln-check" if self.service_network and state.get("serviceContainers") and not auxiliary else None
        uid = self.launch(spec, member=member)
        folder = STORE / "machines" / uid
        limit = time.monotonic() + 480
        try:
            state.update(container=uid, image=spec["image"], memory=spec["memory"])
            self.save()
            while self.children[uid].poll() is None:
                self.watch()
                peer = load(folder / "status.json", {}).get("ip")
                if auxiliary:
                    check(time.monotonic() < limit, "Package operation timed out.")
                    auxiliary(peer)
                else:
                    self.connect(peer)
                    if on_peer:
                        on_peer(peer)
                    self.guest_tick(output)
                self.stream(folder / "output.log")
                time.sleep(.25)
            self.stream(folder / "output.log")
            status = load(folder / "status.json", {})
            state["exit"] = status.get("exit")
            check(self.children[uid].returncode == 0 and status.get("phase") == "stopped"
                  and status.get("exit") == 0 and not (folder / "stop").exists(),
                  tail(folder / "output.log", 450) if auxiliary and (folder / "output.log").exists()
                  else status.get("message") or tail(self.dir / "engine.log", 600) or "Container failed.")
        finally:
            self.close(uid)

    @staticmethod
    def with_packages(command, folder):
        path = shlex.quote(folder+"/setup.sh")
        setup = (f"set -eu\nkiln_wait=0\nwhile [ ! -f {path} ]; do\n"
                 '  kiln_wait=$((kiln_wait+1))\n  if [ "$kiln_wait" -gt 90 ]; then echo "Package Library unavailable"; exit 1; fi\n'
                 f"  sleep 1\ndone\nunset kiln_wait\n. {path}\n")
        # Keep short-lived capability URLs out of the working copy and collected artifacts.
        if folder.startswith((MOUNTS, "/mnt/kiln/")):
            command = command.replace(
                'cd "$work"\n', 'cd "$work"\nrm -f "./' + Path(folder).name + '/setup.sh"\n', 1)
        return setup + command

    @contextlib.contextmanager
    def mac_admission(self, base):
        home = Path(os.environ.get("TART_HOME", HOME / ".tart"))
        if sys.platform != "darwin" or load(home / "vms" / base / "config.json", {}).get("os") == "linux":
            yield None
            return
        # Share the startup gate with the desktop, never hold it while waiting
        # for capacity. Release it once the guest is ready.
        home.mkdir(parents=True, exist_ok=True)
        path = home / "kiln-mac-start.lock"
        with os.fdopen(os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600), "r+b") as gate:
            previous = self.record.get("detail")
            waiting = False
            while True:
                self.watch()
                try:
                    fcntl.flock(gate, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    pass
                else:
                    if mac_guests(home)[1] < 2:
                        break
                    fcntl.flock(gate, fcntl.LOCK_UN)
                if not waiting:
                    waiting = True
                    self.record["detail"] = "Waiting for a macOS VM slot"
                    self.log(self.record["detail"] + "\n")
                    self.save()
                time.sleep(2)
            if waiting:
                if previous is None:
                    self.record.pop("detail", None)
                else:
                    self.record["detail"] = previous
                self.save()
                self.log("macOS VM slot available. Starting.\n")
            yield gate

    def vm_options(self):
        return dict(KILN_BUILD_ARCH="none")

    def mac(self, step, output, env, state, *, source=None):
        source = source or self.source
        while True:
            info = agent_status()
            if not (info["active"] or (info["loaded"] and not info["live"])):
                break
            self.watch()
            time.sleep(2)
        check(RUNNER.is_file(), f"Install the Kiln VM runner at {RUNNER}.")
        platform = step["platform"]
        base = vm_base(self.config, platform)
        if platform == "linux-vm" and not self.config.get("linuxBase"):
            check(protected_default(base, "linux"), "Choose a Linux base in Edit Pipeline or protect Ubuntu Server.")
        root = Path(os.environ.get("TART_HOME", HOME / ".tart")) / "vms"
        check((root/base/"config.json").is_file() and not (root/base).is_symlink(),
              f"Missing VM base {base}. Choose a stopped local base in Edit Pipeline.")
        check_golden(base)
        check(shutil.which("node", path=environment()["PATH"]), "Install Node.js for the VM runner.")
        if "guest" in step:
            check((source / step["guest"]).is_file(), "Missing VM guest script.")
        config = source / ("ci-" + uuid.uuid4().hex + ".sh")
        command = script(self.config, step, mac=True, exports=env)
        if self.package_dir:
            mount_root = "/mnt/kiln" if platform == "linux-vm" else MOUNTS
            command = self.with_packages(command, mount_root+"/source/"+self.package_dir.name)
        config.write_text(command)
        command = ["/bin/bash", RUNNER, "--auto", "--project", source, "--name",
                   vm_suite(self.dir.name), "--base", base, "--guest", config.name]
        state["base"] = base
        self.save()
        file = self.dir / f"{output.name}-runner.log"
        try:
            with self.mac_admission(base) as gate, file.open("wb") as log:
                check_golden(base)
                options = self.vm_options()
                proc = sp.Popen(command, env=dict(environment(), TART_TEST_RUNS_DIR=str(output), KILN_VM_PLATFORM=platform, **options),
                                stdin=sp.DEVNULL, stdout=log, stderr=log)
                try:
                    while proc.poll() is None:
                        self.watch()
                        if gate is not None and any(output.glob("*/guest-console.log")):
                            gate.close()
                            gate = None
                        self.mac_peer(output)
                        self.stream(file)
                        for guest in output.glob("*/guest-console.log"):
                            self.stream(guest)
                        self.guest_tick(output)
                        time.sleep(.35)
                finally:
                    if proc.poll() is None:
                        proc.terminate()
                        proc.wait(timeout=180)
                    self.stream(file)
                    for guest in output.glob("*/guest-console.log"):
                        self.stream(guest)
                    state["exit"] = proc.returncode
                    for result in output.glob("*/run.txt"):
                        state["vm"] = result.parent.name
                        if (Path(os.environ.get("TART_HOME", HOME / ".tart")) / "vms" / result.parent.name).exists():
                            self.record["remainingVM"] = result.parent.name
            check(proc.returncode == 0 and any(output.glob("*/success.txt")), "VM suite failed. Inspect runner and guest logs.")
        finally:
            config.unlink(missing_ok=True)

    def planned_steps(self):
        return plan(self.config, self.record["mode"])

    def execute(self):
        self.record["status"] = "Running"
        self.deadline = self.deadline or time.monotonic() + self.config.get("timeout", 1800)
        self.save()
        services = {}
        for i, step in enumerate(self.planned_steps(), start=self.step_offset):
            self.watch()
            state = self.record["steps"][i]
            state.update(status="Running", started=time.time())
            self.save()
            self.log(f"\n▶ {state['name']} • {state['platform']}\n")
            self.relays = []
            self.bridge = self.source / ("bridge-" + uuid.uuid4().hex)
            try:
                output = self.dir / "results" / f"{i+1:02}"
                output.mkdir(parents=True)
                if step.get("platform") == "kubernetes":
                    import kube_check
                    kube_check.run(self,step,state,output)
                    self.watch()
                    state.update(status="Passed")
                    continue
                if step.get("platform") == "stack":
                    import stacks
                    stacks.run_check(self,step,state)
                    self.watch()
                    state.update(status="Passed")
                    continue
                required = step_services(step, self.config)
                if required and not services:
                    if not self.service_network:
                        self.service_network = ContainerGroup(self.dir, [*required, "kiln-check"])
                    for name, service in required.items():
                        state["startingService"] = name
                        self.save()
                        services.update(self.ready(name, service))
                    state.pop("startingService", None)
                if required:
                    state["serviceContainers"] = dict(self.services)
                    self.save()
                self.pending = services if required else {}
                env = self.bridge.name if self.pending else None
                if (self.config.get("cache", True) and not step.get("scan") and not step.get("secrets")
                        and pool().prefs(ROOT)):
                    self.package_kinds = pool().selected(step, self.source)
                    if self.package_kinds:
                        self.package_dir = Path(tempfile.mkdtemp(prefix=".kiln-", dir=self.source))
                if state["platform"] in VM_PLATFORMS:
                    self.mac(step, output, env, state)
                else:
                    self.linux(step, output, env, state)
                self.watch()
                state.update(status="Passed")
            except Exception as exc:
                state.update(status="Cancelled" if isinstance(exc, Cancelled) else "Failed")
                raise
            finally:
                if self.package_session:
                    self.package_session.close()
                    self.package_session = None
                if self.package_dir:
                    shutil.rmtree(self.package_dir, ignore_errors=True)
                    self.package_dir = None
                for relay in self.relays:
                    relay.close()
                self.bridge.unlink(missing_ok=True)
                state["finished"] = time.time()
                self.save()

    def capture(self):
        commit, fingerprint = snapshot(self.repo, self.source)
        self.record.update(commit=commit, fingerprint=fingerprint)
        if self.record["mode"] == "affected":
            import insights
            check(insights.impact(self.original_project) == self.record["impact"],
                  "Changed paths moved during capture. Preview affected checks again.")
        if getattr(self, "build_gate", False):
            import builder
            self.record["buildSource"] = builder.stage(self.repo, None, [], source=self.source)
        if self.record.get("mode") in SLOTS and not self.record.get("oneOff"):
            sys.dont_write_bytecode = True
            sys.path.insert(0, str(Path(__file__).resolve().parent))
            import studio
            self.record["locks"] = {file:studio.digest(self.source/file) for file in LOCKS
                                    if (self.source/file).is_file() and not (self.source/file).is_symlink()}
            studio.prepare_replay(self)
        self.save()
        self.log(f"Source {commit} • worktree {fingerprint[:12]}\n")

    def check_storage(self):
        policy = load(ROOT / "storage-policy.json", {})
        minimum = policy.get("reserve", 0)
        check(type(minimum) is int and 0 <= minimum <= 10000, "Invalid storage reserve.")
        if minimum:
            for folder in (ROOT, STORE, Path(os.environ.get("TART_HOME", HOME / ".tart"))):
                if folder.exists():
                    check(shutil.disk_usage(folder).free >= minimum * 1024**3,
                          f"Below the {minimum} GiB free-space reserve. Review Storage in Kiln.")

    def run(self):
        outcome = "Failed"
        lock = (ROOT / "queue.lock").open("a")
        try:
            with queue_ticket() as ticket:
                self.record["queueTicket"] = ticket
                self.check_storage()
                if not self.record.get("readiness") and not self.record.get("cacheScan"):
                    self.record.update(checkout_labels(self.repo, self.record.get("oneOff")))
                self.record["queueStage"] = "Preparing source"
                self.save()
                self.capture()
                self.record["queueStage"] = "Waiting for the local runner"
                self.save()
                while True:
                    self.watch()
                    if not queue_head(ticket):
                        time.sleep(.4)
                        continue
                    try:
                        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        break
                    except BlockingIOError:
                        time.sleep(.4)
            self.record.update(queueStage="Checking guest capacity")
            self.save()
            for previous in (ROOT / "runs").glob("*/run.json"):
                if previous.parent != self.dir:
                    record = load(previous)
                    check(record.get("cleaned") or leased(previous.parent),
                          f"Recover interrupted run {previous.parent.name} before allocating another guest.")
            if self.record.get("mode") != "workspace" or self.record.get("execution") != "local":
                sys.dont_write_bytecode = True
                sys.path.insert(0, str(Path(__file__).resolve().parent))
                import studio
                with (ROOT/"environment.lock").open("a") as guard:
                    fcntl.flock(guard,fcntl.LOCK_EX)
                    studio.admit(self)
                    self.save()
            self.record.pop("queueStage", None)
            self.record["admitted"] = time.time()
            self.execute()
            outcome = "Passed"
        except Exception as exc:
            outcome = "Cancelled" if isinstance(exc, Cancelled) else "Failed"
            self.log(f"\n{outcome} • {exc}\n")
        finally:
            self.record.pop("queueStage", None)
            self.record["status"] = "Cleaning"
            self.save()
            for uid in reversed(self.record["owned"].copy()):
                try:
                    self.close(uid)
                except Exception as exc:
                    self.log(f"Cleanup failed for {uid}: {exc}\n")
            if self.service_network:
                self.service_network.close()
                self.service_network = None
            for step in self.record["steps"]:
                if step["status"] == "Waiting":
                    step["status"] = "Skipped"
            if self.source.exists():
                try:
                    shutil.rmtree(self.source)
                except OSError as exc:
                    self.log(f"Source cleanup failed: {exc}\n")
            clean = not (self.source.exists() or self.record["owned"] or self.record.get("remainingVM") or self.record.get("clusterLease"))
            if self.record.get("replay") and outcome != "Failed":
                shutil.rmtree(self.dir / "replay", ignore_errors=True)
                self.record.pop("replay", None)
            self.record.update(status=outcome if clean else "Cleanup failed", cleaned=clean, finished=time.time())
            self.log("\nCleanup verified.\n" if clean else "\nInspect remaining resources.\n")
            self.save()
            lock.close()
            if clean and self.record.get("admitted"):
                package_library()
                import cache_policy
                problem = cache_policy.maintain(ROOT)
                if problem:
                    self.log("Cache cleanup deferred • " + problem + "\n")
        return self.record


def agent_status():
    state = load(AGENT / "state/status.json", {})
    installed = PLIST.is_file()
    loaded = installed and sp.run(["/bin/launchctl", "print", TARGET], capture_output=True, timeout=5).returncode == 0
    config = load(AGENT / "app/config.json", {})
    fresh = 0 <= time.time() - state.get("updated_at", 0) < max(120, 3 * config.get("poll_seconds", 30))
    live = loaded and fresh and not state.get("stopping")
    return dict(installed=installed, loaded=loaded, live=live, updated=state.get("updated_at"),
                active=len(state.get("active", [])) if loaded else 0, capacity=config.get("max_vms", 1),
                error=redact(str(state.get("error") or "")) if live else "",
                projects=[dict(name=p["repository"], workflows=p["workflows"],
                               platforms=list(p["platforms"])) for p in config.get("projects", [])])


def configure_runner(request):
    sys.path.insert(0, str(Path(__file__).resolve().parent / "Runner"))
    import configuration
    keys(request, "repository workflow base label python platform")
    platform = request.get("platform", "macos")
    check(platform in ("macos", "linux"), "Choose macOS or Linux.")
    repo = string(request["repository"])
    check(configuration.REPOSITORY.fullmatch(repo), "Enter owner/repository.")
    folder = AGENT
    folder.mkdir(parents=True, exist_ok=True)
    target = folder / "config.json"
    check(not (folder / "app/config.json").exists(), "Edit your existing allowlist first.")
    project = dict(id="private-project", repository=repo, owner=repo.split("/")[0],
                   workflows=[request["workflow"]], events=["workflow_dispatch"],
                   platforms={platform:dict(base=request["base"], label=request["label"],
                                              python=request["python"], profile="basic")})
    spec = dict(version=1, max_vms=1, poll_seconds=30, idle_seconds=120, job_seconds=2100, projects=[project])
    with tempfile.TemporaryDirectory(dir=folder) as staging:
        file = Path(staging) / "config.json"
        write(file, spec)
        configuration.load(file)
        check(not target.exists(), "Edit your existing allowlist first.")
        os.link(file, target)
    return dict(saved=True)


def agent_control(action):
    info = agent_status()
    if action == "stop":
        check(info["live"] and not info["error"] and info["active"] == 0, "Wait for a healthy idle runner heartbeat.")
        sp.run(["/bin/launchctl", "disable", TARGET], check=True)
        sp.run(["/bin/launchctl", "bootout", TARGET], check=True)
    elif action == "start":
        check(info["installed"] and not info["loaded"], "Install the service or check its current state.")
        sp.run(["/bin/launchctl", "enable", TARGET], check=True)
        try:
            sp.run(["/bin/launchctl", "bootstrap", TARGET.split("/" + LABEL)[0], PLIST], check=True)
        except Exception:
            sp.run(["/bin/launchctl", "disable", TARGET], check=False)
            raise
    elif action == "install":
        check(not info["loaded"], "Stop the service first.")
        runner = Path(__file__).resolve().parent / "Runner"
        python = shutil.which("python3", path=environment()["PATH"])
        check(python and sp.run([python, "-I", "-c", "import sys;sys.exit(sys.version_info<(3,10))"]).returncode == 0,
              "Install Python 3.10 or later to install the GitHub runner service.")
        sp.run([python, "-E", "-s", "-B", runner / "manage.py", "install"], check=True, capture_output=True)
    return agent_status()


def external_history():
    for file in (AGENT / "state").glob("*/runs/*/record.json"):
        try:
            r = load(file)
            status = "Runner error" if r.get("failure") else "Recycled" if r["cleaned"] else "Allocated"
            yield dict(id="github-" + file.parent.name, project=file.parents[2].name, name=file.parents[2].name,
                       status=status, started=r["created_at"], finished=r.get("finished_at"),
                       mode="GitHub", cleaned=r["cleaned"], directory=str(file.parent),
                       steps=[dict(name=r["vm"], status=status, platform=r["platform"])],
                       detail=r.get("failure") or "Worker lifecycle only. Check GitHub for the workflow result.")
        except (OSError, ValueError, KeyError, TypeError):
            continue
    for file in (HOME / "Library/Logs/MacOS Test Suite").glob("*/*/run.txt"):
        try:
            root = file.parent
            code = tail(root / "exit-code.txt").strip()
            passed = code == "0" and tail(root / "success.txt").strip() == "PASS"
            status = "Passed" if passed else "Failed" if code else "Unconfirmed"
            yield dict(id="suite-" + root.name, project=root.parent.name, name=root.parent.name,
                       status=status, started=file.stat().st_mtime,
                       finished=(root/"exit-code.txt").stat().st_mtime if code else None,
                       mode="Mac suite", directory=str(root),
                       steps=[dict(name=root.name, status=status, platform="macos")])
        except OSError:
            continue


def project_file(pid):
    return ROOT / "projects" / (identifier(pid) + ".json")


def project_root(repo):
    repo = Path(repo).resolve()
    check(repo.is_dir() and repo != HOME and repo != Path("/") and
          Path(os.fsdecode(git(repo, "rev-parse", "--show-toplevel")).rstrip("\n")).resolve() == repo,
          "Select the root folder of a trusted Git repository.")
    check(ROOT != repo and not ROOT.is_relative_to(repo) and not repo.is_relative_to(ROOT),
          "Pick a project outside the CI storage tree.")
    return repo


def project_for(repo, config):
    repo = project_root(repo)
    return dict(id=project_id(repo), path=str(repo), name=repo.name, config=validate(config), text=json.dumps(config, indent=2, ensure_ascii=False))


def live_stack_stats(run):
    for step in run["steps"]:
        uid = step.get("container")
        if uid and uid in run.get("owned", []) and re.fullmatch(r"[A-F0-9-]{36}", uid):
            status = load(STORE / "machines" / uid / "status.json", {})
            for field in ("used", "cpuMicros", "networkBytes", "healthy", "manifest", "paused"):
                if field in status:
                    step[field] = status[field]


def history():
    for file in (ROOT / "runs").glob("*/run.json"):
        try:
            run = load(file)
            if run.get("id") != file.parent.name:
                continue
            run["directory"] = str(file.parent)
            # Standalone scan responses use "scan" for the report object.
            if isinstance(run.get("scan"), bool):
                run["scanRequested"] = run["scan"]
            if "finished" not in run and not leased(file.parent):
                run["status"] = "Interrupted"
            yield run
        except (ValueError, OSError, AttributeError):
            continue
    yield from external_history()


def leased(directory):
    with (directory / "lease").open("a") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return False
        except BlockingIOError:
            return True


def recover(directory):
    with (directory / "lease").open("a") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        record = load(directory / "run.json")
        check(record and record["id"] == directory.name and not record["cleaned"], "No interrupted run to recover.")
        if record.get("clusterLease"):
            import kube_check
            kube_check.recover(record)
        if record.get("stackVMs"):
            sys.path.insert(0, str(Path(__file__).resolve().parent))
            import stacks
            stacks.recover_vms(directory, record)
        for uid in record["owned"].copy():
            remove_owned(uid, directory.name)
            record["owned"].remove(uid)
            write(directory / "run.json", record)
        vms = Path(os.environ.get("TART_HOME", HOME / ".tart")) / "vms"
        # A pre-upgrade run may still have its original guest. Never infer safe
        # cleanup from the absence of a guest under the new prefix alone.
        for suite in (vm_suite(directory.name), "tart-ci-" + directory.name[:10]):
            for vm in vms.glob(suite + "-test-*"):
                raise Issue(f"Check the VM runner before recovering {vm.name}. No VMs were deleted.")
        if (directory / "source").exists():
            shutil.rmtree(directory / "source")
        (directory/"server.key").unlink(missing_ok=True)
        record.pop("sharedEndpoints",None)
        record.pop("endpoint",None)
        record.pop("route",None)
        record.update(cleaned=True, finished=time.time(), status="Interrupted")
        write(directory / "run.json", record)
        return record


def activity_page(limit=16):
    # Persist only the bounded summary between the menu's short-lived clients.
    # Rebuild after writes, interrupted worker leases or external runner changes.
    generation = ROOT / ".activity-generation"
    cache = ROOT / ".activity-page"
    def token():
        return [p.stat().st_mtime_ns if p.exists() else 0 for p in
                (generation, ROOT / "runs", AGENT / "state/status.json")]
    before = token()
    try:
        saved = load(cache)
        if (saved and saved["token"] == before and saved["limit"] == limit
                and 0 <= time.time() - saved["time"] < 60
                and all(leased(ROOT / "runs" / identifier(r["id"])) for r in saved["page"]["runs"]
                        if r["status"] in ("Running", "Queued", "Cleaning"))):
            return saved["page"]
    except (KeyError, ValueError, TypeError, OSError, Issue):
        pass
    runs, more = windowed_runs(limit, compact=True)
    page = dict(runs=runs, more=more)
    if before == token():
        write(cache, dict(limit=limit, token=before, time=time.time(), page=page))
    return page


def windowed_runs(limit, compact=False):
    """Keep all live runs, a page of history and the latest result for each saved project."""
    import heapq
    ongoing, recent, latest = [], [], {}
    projects = set() if compact else {p.stem for p in (ROOT / "projects").glob("*.json")}
    count = 0
    for run in history():
        if compact:
            title = run["steps"][0]["name"] if run.get("oneOff") and run.get("steps") else None
            run = {k:run[k] for k in ("id","project","name","mode","status","directory","started","finished",
                                       "oneOff","sourceName","branch","execution","client","readiness","initiator","sessionTag","trigger") if k in run}
            if title:
                run["jobName"] = title
            run["steps"] = []
        if run["status"] in ("Queued","Running","Cleaning","Allocated"):
            ongoing.append(run)
            continue
        count += 1
        key = (run["started"], run["id"], count, run)
        if len(recent) < limit:
            heapq.heappush(recent, key)
        elif key > recent[0]:
            heapq.heapreplace(recent, key)
        pid = run.get("project")
        if compact:
            continue
        # Older failures needing cleanup and latest reports must remain actionable.
        if run.get("patch"):
            latest[("patch", run["id"])] = run
        if run.get("cleaned") is False:
            latest[("cleanup", run["id"])] = run
        if pid in projects or pid == "0" * 32:
            slots = ["latest"]
            if run["mode"] in ("verify", "environment", "workspace"):
                slots.append(run["mode"])
            if any(s.get("serviceNames") for s in run.get("steps", [])):
                slots.append("services")
            if any(s.get("findings") is not None for s in run.get("steps", [])):
                slots.append("scan")
            for slot in slots:
                if (pid, slot) not in latest or latest[pid, slot]["started"] < run["started"]:
                    latest[pid, slot] = run
    selected = {item[3]["id"]: item[3] for item in recent}
    selected.update((item["id"], item) for item in latest.values())
    rows = sorted(ongoing + list(selected.values()), key=lambda r:-r["started"])
    if not compact:
        queue_positions(rows)
    return rows, count > len(selected)


class Readiness(Pipeline):
    def capture(self):
        # Do not include project files, host logins, caches or service grants.
        self.source.mkdir()
        (self.source / "probe.txt").write_text("original")
        self.log("Checking a disposable clone of " + self.repo.name + "\n")


def check_readiness(name):
    home = Path(os.environ.get("TART_HOME", HOME / ".tart"))
    item = next((i for i in load(home/"kiln-golden/catalog.json", {}).get("images", [])
                 if i["name"] == name and not i.get("pcID")), None)
    check(item and item["os"] in ("darwin", "linux"), "Choose a protected Tart VM.")
    check_golden(name)
    image = str(uuid.UUID(item["id"])).upper()
    target = ROOT/"readiness"/(image + ".json")
    mac = item["os"] == "darwin"
    platform = "macos" if mac else "linux-vm"
    tools = ("sw_vers; xcodebuild -version; swift --version; git --version; "
             "echo 'print(42)' > probe.swift; swiftc probe.swift -o probe; ./probe" if mac else
             "uname -mrs; git --version; python3 --version; python3 -c 'import unittest'; "
             "test -d /run/systemd/system")
    probe = ('echo "Testing guest account and workspace"; id; test "$(id -u)" != 0\ntest "$(cat probe.txt)" = original\n'
             'echo changed > probe.txt\ntest "$(cat "$CI_SOURCE/probe.txt")" = original\n'
             'echo "Checking read-only source mount"\n'
             'if (echo changed > "$CI_SOURCE/probe.txt") 2>/dev/null; then echo "Source is writable"; exit 1; fi\n'
             'test "$(cat "$CI_SOURCE/probe.txt")" = original\n' + tools)
    config = validate({"base" if mac else "linuxBase":name, "cache":False, "timeout":300,
                       "steps":[dict(platform=platform, name="CI readiness", run=probe)]})
    directory = ROOT/"runs"/uuid.uuid4().hex
    directory.mkdir(parents=True)
    with (directory/"lease").open("a") as lease:
        fcntl.flock(lease, fcntl.LOCK_EX)
        job = Readiness(home/"vms"/name, config, "quick", directory, "readiness-"+image)
        job.record.update(name=name + " · CI readiness", readiness=True)
        job.save()
        record = job.run()
    check_golden(name)
    check(item in load(home/"kiln-golden/catalog.json", {})["images"], "Golden version changed.")
    result = dict(ready=record["status"] == "Passed" and record["cleaned"], run=directory.name,
                  stamp=item["stamp"], date=time.time(), name=name, log=tail(directory/"console.log", 2800))
    write(target, result)
    return result


def review_command(script):
    """Only disclose familiar, literal build commands. Never interpolate shell input."""
    import re
    safe = r"(?:swift (?:test|build)|npm (?:ci|test|run (?:build|test))|(?:\./mvnw|mvn) (?:test|verify)|go test \./\.\.\.|cargo test|pytest)"
    return "\n".join(line.strip() if re.fullmatch(safe, line.strip()) else "Custom command · see pipeline"
                     for line in script.splitlines() if line.strip())


def preview(project, mode):
    if mode == "affected":
        import insights
        report = project["impact"]
        filtered = dict(project, config=insights.selected(project["config"], report))
        result = preview(filtered, "full")
        reasons = iter(report["reasons"])
        for item in result["checks"]:
            item["reason"] = "Scan policy" if item["trivy"] else next(reasons)
        return dict(result, impact=report)
    steps = plan(project["config"], mode)
    services = project["config"].get("services", {})
    extra = [s.get("memory",6144) for s in steps if s.get("platform")=="kubernetes" and s.get("driver")!="namespace"]
    if any(s.get("platform") == "stack" for s in steps):
        sys.dont_write_bytecode = True
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        import stacks
        for s in steps:
            if s.get("platform") == "stack":
                recipe_plan = stacks.check_plan(Path(project["path"]),s)
                extra.append(recipe_plan["memory"])
    return dict(memory=reservation(steps, services, project["config"])+max(extra,default=0), checks=[
        dict(name=s["name"], platform=s.get("platform","arm64"), trivy=bool(s.get("scan")), image=s.get("manifest") or s.get("chart") or s.get("file") or s.get("image",vm_base(project["config"], s.get("platform"))),
             services=sorted(step_services(s, project["config"])),
             serviceImages=service_images(step_services(s, project["config"])),
             servicePorts=service_ports(step_services(s, project["config"])), secrets=sorted(s.get("secrets", {})))
        for s in steps])


def run_project(project, value, mode, cache_scan=False, *, run_id=None, plan_digest=None, one_off=False, build_gate=False, reason=None):
    """Run the validated plan in memory. Exclusive creation owns the run ID."""
    check(mode in (*SLOTS, "scan", "affected"), "Choose quick, affected, full, release or scan.")
    config = project["config"]
    if mode == "affected":
        import insights
        config = insights.selected(config, project["impact"])
    plan(project["config"], mode)
    repo = Path(project["path"])
    check(cache_scan or (repo.resolve() == repo and project_id(repo) == value), "Project moved. Register it again.")
    directory = ROOT / "runs" / (identifier(run_id) if run_id is not None else uuid.uuid4().hex)
    directory.mkdir(parents=True)
    with (directory / "lease").open("a") as lease:
        fcntl.flock(lease, fcntl.LOCK_EX)
        if cache_scan:
            pipeline = security_tool().CacheScan(repo, {}, mode, directory, value)
            pipeline.record.update(name="Package Library", cacheScan=True)
            pipeline.save()
        else:
            pipeline = Pipeline(repo, config, mode, directory, value, plan_digest=plan_digest)
            if mode == "affected":
                pipeline.original_project = project
                pipeline.record.update(impact=project["impact"])
            pipeline.record.update(trigger=reason or ("One-off check" if one_off else "Pipeline · " + mode))
            pipeline.save()
        pipeline.build_gate = build_gate
        if one_off:
            pipeline.record.update(oneOff=True, detail="One-off guest check")
            pipeline.save()
        def stop(*_):
            (directory / "cancel").touch()
        if threading.current_thread() == threading.main_thread():
            signal.signal(signal.SIGINT, stop)
            signal.signal(signal.SIGTERM, stop)
        record = pipeline.run()
        result = dict(record, directory=str(directory))
        if mode == "scan" and "findings" in record["steps"][0]:
            report = directory / "results/01/findings.json"
            rows = load(report)
            result["scan"] = dict(report=str(report), changes=record["steps"][0]["changes"],
                                  blocked=record["steps"][0]["blocked"], policy=project["config"].get("security", "off"),
                                  totals={level: sum(r["severity"] == level for r in rows)
                                          for level in ("CRITICAL", "HIGH")},
                                  findings=sorted(rows, key=lambda r: r["severity"])[:50])
        return result


def dispatch(command, value, mode, expected=None):
    if command in ("edit-pipeline", "generate-pipeline", "diff-pipeline", "save-pipeline"):
        import pipelines
        if command in ("save-pipeline", "diff-pipeline"):
            request = json.load(sys.stdin)
            if command == "diff-pipeline":
                return pipelines.changes(value, request["revision"], request["config"])
            return pipelines.save(value, request["revision"], request["config"])
        return pipelines.draft(value, generate=command == "generate-pipeline")
    if command == "ci-ready":
        return check_readiness(value)
    if command in ("stack", "discover"):
        sys.dont_write_bytecode = True
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        if command == "discover":
            import discovery
            return discovery.dispatch(value, json.loads(sys.stdin.buffer.read(262145) or b"{}"))
        import stacks
        return stacks.dispatch(value, json.loads(sys.stdin.buffer.read(262145) or b"{}"))
    if command == "hub":
        sys.dont_write_bytecode = True
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        import hub
        return hub.dispatch(value, json.loads(sys.stdin.buffer.read(1048577) or b"{}"))
    if command in ("workspace", "patch", "apply", "discard", "clients", "connect", "connection"):
        sys.dont_write_bytecode = True  # Keep the signed resource directory immutable.
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        import workspace
        if command in ("connection", "connect"):
            import connect
            check(value in workspace.CLIENTS, "Select a client.")
            return connect.setup(value, command == "connect")
        if command == "workspace" and not re.fullmatch("[a-f0-9]{32}", value):
            check(value and Path(value).is_dir(), "Pass a registered project ID or directory.")
            value = project_id(Path(value))
        return workspace.dispatch(command, value)
    if command in ("verify", "verify-settings", "verify-policy", "merge-check", "studio"):
        sys.dont_write_bytecode = True
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        if command == "studio":
            import studio
            return studio.dispatch(value, json.load(sys.stdin))
        import verify
        return verify.dispatch(command, value)
    if command == "assist":
        import assist
        return assist.dispatch(value, json.loads(sys.stdin.buffer.read(262145)))
    if command == "security":
        return security_tool().review(value)
    if command == "risk":
        return security_tool().change(value, json.loads(sys.stdin.read(8192)))
    if command in ("package-storage", "package-policy", "package-clean"):
        package_library()
        import cache_policy
        if command == "package-policy":
            return cache_policy.settings(ROOT, json.load(sys.stdin))
        if command == "package-storage":
            return cache_policy.report(ROOT)
        try:
            return cache_policy.clean(ROOT, manual=True)
        except BlockingIOError:
            raise Issue("Wait for CI jobs and package sessions to finish before cleaning.")
    if command == "package-sharing":
        return pool().settings(ROOT, value)
    if command == "packages":
        return package_library().inventory(ROOT)
    if command == "clear-packages":
        library = package_library()
        check(value in pool().KINDS, "Unknown package source.")
        ROOT.mkdir(parents=True, exist_ok=True)
        with (ROOT / "queue.lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise Issue("Wait for the current run to finish before clearing packages.")
            check(all(load(p).get("cleaned") for p in (ROOT / "runs").glob("*/run.json")),
                  "Finish or recover active runs before clearing packages.")
            try:
                pool().clear(ROOT, value)
            except BlockingIOError:
                raise Issue("Stop guests using the Package Library before clearing downloads.")
            if value not in library.STORES:
                return dict(cleared=True)
            directory = library.store(ROOT, value)
            if directory.exists():
                shutil.rmtree(directory)
        return dict(cleared=True)
    if command == "service-log":
        uid, _, name = value.partition("/")
        directory = ROOT / "runs" / identifier(uid)
        check(re.fullmatch("[a-z][a-z0-9_]{0,30}", name) and not directory.is_symlink(),
              "Invalid service.")
        path = directory / ("service-" + name + ".json")
        check(not path.is_symlink() and not (directory / "run.json").is_symlink(), "Invalid log.")
        record = load(directory / "run.json", {})
        check(record.get("id") == uid and any(name in step.get("serviceNames", [])
                                               for step in record["steps"]), "Unknown service.")
        return load(path, dict(log="No service output recorded."))
    if command == "inspect":
        # The log tail refreshes every few seconds. Avoid rescanning unrelated runs.
        if re.fullmatch(r"[a-f0-9]{32}", value):
            directory = ROOT / "runs" / value
            record = directory / "run.json"
            check(not directory.is_symlink() and not record.is_symlink()
                  and load(record, {}).get("id") == value, "Run no longer available.")
            entries = (dict(id=value, directory=directory),)
        else:
            entries = external_history()
        for item in entries:
            if item["id"] == value:
                folder = Path(item["directory"])
                for filename in ("console.log", "runner.log", "guest-console.log", "bootstrap.log", "tart.log", "run.txt"):
                    if (folder / filename).is_symlink():
                        continue
                    log = tail(folder / filename)
                    if log:
                        return dict(log=redact(log))
                return dict(log="Waiting for output…")
        raise Issue("Run no longer available.")
    if command == "status":
        if value == "activity":
            return activity_page()
        import pipelines
        projects = [pipelines.status(load(p)) for p in (ROOT / "projects").glob("*.json")]
        if value.isdigit():
            runs, more = windowed_runs(max(1,int(value)))
            for run in runs:
                if run["mode"] == "stack" and run["status"] == "Running":
                    live_stack_stats(run)
        else:
            runs, more = sorted(history(), key=lambda r: r["started"], reverse=True), False
            queue_positions(runs)
        return dict(projects=sorted(projects, key=lambda p: p["name"].lower()),
                    runs=runs, more=more, agent=agent_status())
    if command == "agent":
        if value == "configure":
            return configure_runner(json.load(sys.stdin))
        check(value in ("status","start","stop","install"), "Choose status, install, start or stop.")
        return agent_control(value)
    if command == "detect":
        repo = project_root(value)
        try:
            config = detect(repo)
        except Issue as error:
            if pipeline_file(repo) or not str(error).startswith("No tests"):
                raise
            return dict(id=project_id(repo), name=repo.name, path=str(repo), text=json.dumps(dict(steps=[dict(name="Your first test", image="alpine:3.22", run="")])))
        return project_for(repo, config)
    if command == "add":
        import pipelines
        repo = project_root(value)
        if mode == "stdin":
            check(not pipeline_file(repo), "Edit the repository pipeline instead of saving a local override.")
            project = project_for(repo, parse(sys.stdin.read()))
        else:
            project = pipelines.discovered(repo)
        write(project_file(project["id"]), pipelines.registration(project))
        return project
    if command in ("logs", "cancel", "recover", "artifacts"):
        directory = ROOT / "runs" / identifier(value)
        check((directory / "run.json").is_file(), "Run not found.")
        if command == "recover":
            return recover(directory)
        if command == "cancel":
            check(leased(directory), "Run has already ended.")
            (directory / "cancel").touch()
            child = load(directory/"run.json",{}).get("verifyID")
            if child:
                (ROOT/"runs"/identifier(child)/"cancel").touch()
        if command == "logs":
            return dict(log=redact(tail(directory / "console.log")))
        return dict(path=str(directory / "results"))
    cache_scan = command == "scan-cache"
    if cache_scan:
        command, value, mode = "run", security_tool().CACHE_ID, "scan"
    root = None
    if not re.fullmatch("[a-f0-9]{32}", value):
        check(value and Path(value).is_dir(), "Pass a registered project ID or directory.")
        root = Path(value).resolve()
        value = project_id(root)
    project = dict(path=str(ROOT), config={}) if cache_scan else load(project_file(value))
    if project and not cache_scan and command in ("run", "plan", "preview"):
        import pipelines
        project = pipelines.effective(project)
    if command in ("run", "plan") and mode == "scan" and root is not None:
        project_root(root)
        if not project:
            # A standalone scan never saves a starter pipeline or executes project steps.
            config = scan_config(root)
            project = dict(path=str(root), config=config)
    check(project, "Register the project first.")
    if command == "forget":
        if (ROOT / "skills/library.json").is_file():
            with (ROOT / "skills/lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                db = load(ROOT / "skills/library.json")
                for client in ("claude", "codex"):
                    db["bindings"].pop("agent:" + client + ":" + identifier(value), None)
                db["revision"] = uuid.uuid4().hex
                write(ROOT / "skills/library.json", db)
                project_file(value).unlink()
        else:
            project_file(value).unlink()
        return dict(removed=True)
    if command == "clear-cache":
        with (ROOT / "queue.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            folder = ROOT / "cache" / identifier(value)
            for run in history():
                check(run["project"] != value or run.get("cleaned") is True,
                      "Finish or recover active runs before clearing their caches.")
            if folder.exists():
                shutil.rmtree(folder)
        return dict(cleared=True)
    if command == "latest":
        items = [r for r in history() if r["project"] == value]
        check(items, "No local runs for this project yet.")
        return max(items, key=lambda r: r["started"])
    if command == "plan":
        if mode == "affected":
            import insights
            return plan(insights.selected(project["config"], insights.impact(project)), mode)
        return plan(project["config"], mode)
    if command in ("preview", "run"):
        inputs = [value, mode, project["config"], BASE]
        config = project["config"]
        if mode == "affected":
            import insights
            project["impact"] = insights.impact(project)
            inputs.append(project["impact"])
            config = insights.selected(config, project["impact"])
        digest = hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()
        if command == "preview":
            # Local confirmation only. Keep scripts and environment values out of
            # the automation preview, history and agent APIs.
            result = preview(project, mode)
            for check_row, step in zip(result["checks"], plan(config, mode)):
                script = step.get("run", "")
                if script and not step.get("scan"):
                    check_row["command"] = review_command(script)
            return dict(result, digest=digest, security=project["config"].get("security", "off"),
                        **checkout_labels(Path(project["path"]), False))
        check(not expected or expected == digest, "Pipeline changed. Preview the run again.")
        return run_project(project, value, mode, cache_scan, plan_digest=digest)
    raise Issue("Unknown action.")


def main():
    sys.dont_write_bytecode=True
    sys.path.insert(0,str(Path(__file__).resolve().parent))
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices="assist edit-pipeline generate-pipeline diff-pipeline save-pipeline ci-ready status stack discover verify verify-settings verify-policy merge-check hub studio security risk scan-cache packages package-sharing package-storage package-policy package-clean clear-packages clear-cache latest inspect service-log detect add plan preview forget run logs cancel artifacts recover agent workspace patch apply discard clients connection connect".split())
    parser.add_argument("value", nargs="?", default="")
    parser.add_argument("mode", nargs="?", choices=(*SLOTS, "scan", "affected", "stdin"), default="quick")
    parser.add_argument("--expect")
    args = parser.parse_args()
    os.umask(0o077)
    try:
        check(args.mode != "stdin" or args.command == "add", "Use stdin only with add.")
        result = dispatch(args.command, args.value, args.mode, args.expect)
        print(json.dumps(result, ensure_ascii=False))
        return int(args.command in ("workspace", "run", "scan-cache", "verify", "merge-check") and result["status"] != "Passed")
    except Exception as exc:
        message = exc.stderr if isinstance(exc, sp.CalledProcessError) and exc.stderr else str(exc)
        print(redact(str(message))[:1000], file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.modules["kiln_ci"] = sys.modules[__name__]
    sys.exit(main())

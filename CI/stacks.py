"""Kiln Stacks. Every execution has a lease, disposable disks and bounded logs."""

import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess as sp
import tarfile
import tempfile
import time
import uuid

import compose
import discovery
import studio
import kiln_ci as ci


def vm_root():
    return Path(os.environ.get("TART_HOME", ci.HOME / ".tart")) / "vms"


def tart(*args, timeout=30, required=True):
    result = sp.run(
        ["tart", *args],
        env=ci.environment(),
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    ci.check(
        not required or result.returncode == 0,
        "Tart " + args[0] + " failed. " + ci.redact(result.stderr[-300:]),
    )
    return result.stdout.strip()


def identity(path):
    ci.check(path.is_dir() and not path.is_symlink(), "Invalid VM folder.")
    meta = path.stat()
    return [meta.st_dev, meta.st_ino, getattr(meta, "st_birthtime", 0)]


def remove_vm(record, name, process=None):
    uid = ci.identifier(record["id"])
    ci.check(
        re.fullmatch("kiln-" + uid + "-[a-f0-9]{8}", name), "Invalid clone identity."
    )
    path = vm_root() / name
    if not path.exists() and not path.is_symlink():
        return
    ci.check_golden(name, cleanup=True)
    token = record["stackVMs"][name]
    ci.check(
        token and identity(path) == token,
        "VM identity changed. Inspect " + name + " manually.",
    )
    if process and process.poll() is None:
        tart("stop", name, required=False, timeout=25)
        try:
            process.wait(timeout=12)
        except sp.TimeoutExpired:
            process.terminate()
            process.wait(timeout=10)
    elif not process:
        # Recovery cannot assume a manually restarted VM is still ours to stop.
        ci.check(
            not any(
                v["Name"] == name and v["Running"]
                for v in json.loads(
                    tart("list", "--source", "local", "--format", "json")
                )
            ),
            "Stop the orphaned stack VM before retrying cleanup.",
        )
    ci.check(identity(path) == token, "Clone changed before cleanup.")
    tart("delete", name, timeout=60)
    ci.check(not path.exists(), "Clone remains: " + name)


def recover_vms(directory, record):
    for name in list(record["stackVMs"]):
        remove_vm(record, name)
        del record["stackVMs"][name]
        ci.write(directory / "run.json", record)


def unpack_layout(archive, output):
    # Docker save also includes legacy metadata. Stream only OCI data files.
    output.mkdir()
    with tarfile.open(archive, "r|") as stream:
        for entry in stream:
            if not re.fullmatch(
                r"index\.json|oci-layout|blobs/sha256/[a-f0-9]{64}", entry.name
            ):
                continue
            ci.check(entry.isreg() and not entry.issparse(), "Invalid image archive.")
            destination = output / entry.name
            destination.parent.mkdir(exist_ok=True, parents=True)
            with stream.extractfile(entry) as src, destination.open("xb") as dst:
                shutil.copyfileobj(src, dst)
    ci.check(
        (output / "index.json").is_file() and (output / "oci-layout").is_file(),
        "Use a Docker version that saves OCI image layouts.",
    )


def scan_layout(job, layout, results):
    scanner = ci.scan_step()
    cache = ci.ROOT / "cache" / "scanner" / ci.cache_key(None, None, scanner)
    cache.mkdir(parents=True, exist_ok=True)
    spec = ci.recipe(
        scanner["image"],
        memory=scanner["memory"],
        mounts=[
            ci.mount(layout, "/image"),
            ci.mount(results, "/results", False),
            ci.mount(cache, "/cache", False),
        ],
        command=[
            "trivy",
            "image",
            "--input",
            "/image",
            "--cache-dir",
            "/cache/db",
            "--no-progress",
            "--scanners",
            "vuln",
            "--severity",
            "HIGH,CRITICAL",
            "--format",
            "json",
            "--output",
            "/results/report.json",
        ],
    )
    job.run_container(spec, results, {}, auxiliary=lambda peer: None)
    return ci.read_findings(results / "report.json", image=True)


def host_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def project_space(project, branch):
    key = hashlib.sha256(branch.encode()).hexdigest()[:24] if branch else "default"
    return ci.ROOT / "stacks" / ci.identifier(project) / key


@contextlib.contextmanager
def exclusive(space):
    space.mkdir(parents=True, exist_ok=True)
    with (space / "lease").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ci.Issue("Stop this stack instance first.")
        yield


@contextlib.contextmanager
def workspace(space):
    """Leave ownership recorded across controller crashes until recovery succeeds."""
    with exclusive(space):
        owner = ci.load(space / "owner.json", {}).get("run")
        if owner:
            record = ci.load(ci.ROOT / "runs" / ci.identifier(owner) / "run.json", {})
            ci.check(
                record.get("cleaned") is True,
                "Recover the previous stack before reusing its volumes.",
            )
        yield


def folder(parent, name):
    path = parent / compose.label(name)
    path.mkdir(parents=True, exist_ok=True)
    ci.check(path.resolve() == path and path.is_dir(), "Unsafe stack volume.")
    return path


def source_for(root, branch, stage):
    if not branch:
        return root
    import investigate

    ci.check(
        re.fullmatch("[a-zA-Z0-9][a-zA-Z0-9_./-]{0,120}", branch)
        and ".." not in branch,
        "Invalid local branch.",
    )
    sha = (
        ci.git(root, "rev-parse", "--verify", "refs/heads/" + branch + "^{commit}")
        .decode()
        .strip()
    )
    stage = stage.with_name(sha)
    investigate.materialize(root, sha, stage)
    return stage


def log_tail(job, name, uid):
    log = ci.STORE / "machines" / uid / "output.log"
    data = ci.tail(log, 16384)
    for value in job.mask:
        if value:
            data = data.replace(value, "[hidden]")
    return ci.redact(data)


class Member:
    """Process-like completion handle for a single service in a shared network."""

    def __init__(self, group, uid):
        self.group = group
        self.marker = ci.STORE / "machines" / uid / "finished"

    def poll(self):
        if self.marker.exists():
            return int(self.marker.read_text())
        return self.group.poll()

    def stop(self):
        deadline = time.monotonic() + 42
        while self.poll() is None:
            if time.monotonic() > deadline:
                raise ci.Issue("The service did not stop. Closing the stack safely.")
            time.sleep(0.1)


def check_plan(root, step):
    plan = compose.compile_plan(root, step["file"], step.get("profiles", []))
    ci.check(plan.get("exitFrom"), "CI stacks require x-kiln.lifecycle.exitFrom.")
    for node in plan["nodes"]:
        ci.check(
            not node.get("build")
            and not node.get("secrets")
            and not node.get("mcp")
            and not node.get("skills")
            and not node.get("packages"),
            "CI stacks require prebuilt images without interactive access grants.",
        )
        if node["kind"] == "vm":
            ci.check(
                node["image"] in step.get("bases", []),
                "Allow this clean VM base explicitly in the saved CI step.",
            )
        for binding in node["ports"]:
            binding["host"] = 0
    return plan


def run_check(parent, step, state):
    # The test sees a fresh copy of the proposed changes. Writable mounts never
    # modify the reviewed source or persist data across verification attempts.
    with tempfile.TemporaryDirectory(dir=parent.dir) as temp:
        source = Path(temp) / "checkout"
        shutil.copytree(parent.source, source, symlinks=True)
        plan = check_plan(source, step)
        project = dict(id=parent.record["project"], path=str(parent.repo))
        result = studio.launch(
            Stack,
            project,
            {},
            "stack",
            stack=plan,
            root=source,
            parent=parent,
            check_state=state,
            scan=False,
        )
        ci.check(
            result["status"] == "Passed" and result.get("cleaned"),
            "Stack check interrupted.",
        )


class Stack(ci.Pipeline):
    group = None
    parent = None
    publish = ()
    observe = ""
    fixtures = None
    gateway = None

    def stop_child(self, process):
        if isinstance(process, Member):
            process.stop()
        else:
            super().stop_child(process)

    def spawn(self, uid):
        if not self.group:
            return super().spawn(uid)
        self.group.stdin.write((self.launch_name + " " + uid + "\n").encode())
        self.group.stdin.flush()
        return Member(self.group, uid)

    def network(self):
        names = [n["name"] for n in self.stack["nodes"] if n["kind"] == "container"]
        if names:
            with (self.dir / "engine.log").open("ab") as log:
                self.group = sp.Popen(
                    [ci.ENGINE, "group", ",".join(names), self.dir.name],
                    env=ci.environment(),
                    stdin=sp.PIPE,
                    stdout=log,
                    stderr=log,
                )

    def watch(self):
        if self.parent:
            self.parent.watch()
        if (self.dir / "cancel").exists():
            raise ci.Cancelled("Stack stopped.")
        if self.deadline and time.monotonic() > self.deadline:
            raise ci.Issue("Stack startup timed out.")

    def setup(self):
        self.vms = {}
        self.links = {}
        self.scanned = {}
        self.addresses = {}
        self.running = {}
        self.last = {}
        self.completed = set()
        self.states = {}
        self.retries = {}
        self.instance = self.stack["branch"]
        self.space = project_space(self.record["project"], self.instance)
        if self.parent:
            self.space = self.root.parent / "data"
            self.record["parent"] = self.parent.dir.name
            self.check_state["stackRun"] = self.dir.name
            self.parent.log("Stack run " + self.dir.name + "\n")
            self.parent.save()
        self.record.update(
            mode="stack",
            scan=bool(self.scan),
            branch=self.instance,
            stackVMs={},
            steps=[],
            services={},
            stackFile=self.stack["file"],
            stackDigest=compose.public(self.stack)["digest"],
            detail="Preparing stack",
        )
        for n in self.stack["nodes"]:
            step = dict(
                name=n["name"],
                image=n["image"],
                memory=n["memory"],
                platform=n.get("platform", "Tart"),
                status="Waiting",
                ports=n["ports"],
                depends=n["depends"],
            )
            self.states[n["name"]] = step
            self.record["steps"].append(step)
            self.mask.extend(v for v in n["environment"].values() if len(v) >= 5)
        self.save()

    def clone(self, n):
        name = n["name"]
        base = n["image"]
        vm = "kiln-" + self.dir.name + "-" + uuid.uuid4().hex[:8]
        local = n["clone"] != "stacked"
        if local:
            ci.check_golden(base)
            items = json.loads(tart("list", "--source", "local", "--format", "json"))
            ci.check(
                any(
                    v["Name"] == base and v["State"].lower() == "stopped" for v in items
                ),
                "Choose a stopped local Tart base.",
            )
        path = vm_root() / vm
        ci.check(not path.exists() and not path.is_symlink(), "Clone name in use.")
        self.record["stackVMs"][vm] = None
        self.save()
        try:
            tart("clone", base, vm, *([] if local else ["--stacked"]), timeout=600)
        finally:
            if path.exists():
                self.record["stackVMs"][vm] = identity(path)
                self.save()
        if local:
            from golden import record_clone  # check_golden loads the trusted helpers
            record_clone(path, base)
        tart("set", vm, "--memory", str(n["memory"]), "--cpu", str(n["cpus"]))
        args = [
            "tart",
            "run",
            "--no-graphics",
            "--no-clipboard",
            "--no-audio",
            "--no-usb-accessories",
        ]
        for mount in n["mounts"]:
            host = compose.directory(self.root, mount["source"])
            ci.check(":" not in str(host), "Invalid share path.")
            args += [
                "--dir",
                mount["target"]
                + ":"
                + str(host)
                + (":ro" if mount["readOnly"] else ""),
            ]
        if n.get("skills"):
            args += ["--dir", "KilnSkills:" + str(self.skill_path(n)) + ":ro"]
        links = folder(self.dir / "connections", name)
        ci.write(links / "services.json", {})
        args += ["--dir", "KilnStack:" + str(links) + ":ro", vm]
        with self.mac_admission(vm):
            ci.check(identity(path) == self.record["stackVMs"][vm], "The queued VM changed.")
            self.boot_clone(name, vm, args)

    def boot_clone(self, name, vm, args):
        with (self.dir / (name + ".vm.log")).open("ab") as log:
            child = sp.Popen(
                args, env=ci.environment(), stdin=sp.DEVNULL, stdout=log, stderr=log
            )
        self.vms[vm] = child
        self.states[name]["vm"] = vm
        self.save()
        while True:
            self.watch()
            ci.check(
                child.poll() is None,
                "VM stopped during boot. Inspect " + name + ".vm.log.",
            )
            ip = tart("ip", vm, required=False, timeout=6)
            if re.fullmatch(r"\d+\.\d+\.\d+\.\d+", ip):
                self.addresses[name] = ip
                return
            time.sleep(1)

    def start_gateway(self):
        if not self.observe:
            return
        import lab
        import network

        name, port = self.observe.split(":")
        ci.check(name in self.addresses, "Select a running HTTP service to observe.")
        self.lab = dict(lab.config(self.record["project"]), port=0)
        self.timeline = lab.Timeline(self)
        self.gateway = network.Gateway(self, self.addresses[name], int(port), False)
        self.record.update(endpoint=self.gateway.endpoint, route=self.gateway.route)
        if self.lab["mocks"] or self.lab["telemetry"]:
            self.fixtures = lab.fixture_server(self)
            self.record["mock"] = f"http://127.0.0.1:{self.fixtures.server_port}"
            for service, ip in self.addresses.items():
                relay = ci.Relay(ip, self.fixtures.server_address)
                self.links[("mock", service)] = relay
                self.states[service]["mock"] = f"http://{relay.host}:{relay.port}"
        self.save()

    def connect_guests(self):
        for guest in self.stack["nodes"]:
            if guest["kind"] != "vm":
                continue
            name = guest["name"]
            services = {}
            for node in self.stack["nodes"]:
                service = node["name"]
                if node["kind"] != "container" or service not in self.addresses:
                    continue
                ports = set(node["expose"]) | {p["guest"] for p in node["ports"]}
                for port in sorted(ports):
                    key = (name, service, port)
                    if key not in self.links:
                        ci.check(len(self.links) < 64, "Too many VM service links.")
                        self.links[key] = ci.Relay(
                            self.addresses[name], (self.addresses[service], port)
                        )
                    relay = self.links[key]
                    services.setdefault(service, {})[str(port)] = (
                        f"{relay.host}:{relay.port}"
                    )
            if self.states[name].get("mock"):
                services["_kiln_mock"] = self.states[name]["mock"]
            ci.write(self.dir / "connections" / name / "services.json", services)

    def scan_images(self):
        # Export the exact local platform manifest. Trivy gets no project access.
        for node in self.stack["nodes"]:
            self.watch()
            key = (node["image"], node.get("platform"))
            if node["kind"] == "vm" or key in self.scanned:
                continue
            self.record["detail"] = "Scanning " + node["name"]
            self.save()
            with tempfile.TemporaryDirectory(dir=self.dir) as temp:
                layout = Path(temp) / "image"
                results = Path(temp) / "results"
                results.mkdir()
                digest = sp.check_output(
                    [ci.ENGINE, "scan-layout", *key, layout],
                    text=True,
                    env=ci.environment(),
                    timeout=300,
                ).strip()
                ci.check(
                    re.fullmatch(r"sha256:[a-f0-9]{64}", digest),
                    "Unexpected image digest.",
                )
                findings = scan_layout(self, layout, results)
                ci.write(self.dir / (node["name"] + ".findings.json"), findings)
                self.scanned[key] = (digest, len(findings))
                self.log(
                    f"{node['name']} · {len(findings)} high or critical findings · {digest}"
                    + "\n"
                )
        for node in self.stack["nodes"]:
            if node["kind"] == "container":
                self.states[node["name"]]["manifest"] = self.scanned[
                    (node["image"], node["platform"])
                ][0]
                self.states[node["name"]]["imageFindings"] = self.scanned[
                    (node["image"], node["platform"])
                ][1]
        self.save()

    def build(self, n):
        spec = n["build"]
        context = compose.directory(self.root, spec["context"])
        ci.check(
            hashlib.sha256(
                compose.text(context / spec["dockerfile"]).encode()
            ).hexdigest()
            == spec["checksum"],
            "Dockerfile changed after preview.",
        )
        import builder
        import build_profiles
        import shlex
        import argparse

        ci.check(
            not self.instance,
            "Build from a checked-out Git project or select a prebuilt image for a branch preview.",
        )
        ci.check(
            ci.project_root(self.root) == self.root,
            "Choose a trusted Git project for local builds.",
        )
        path = (context / spec["dockerfile"]).relative_to(self.root).as_posix()
        ci.check(
            os.fsencode(path)
            in ci.git(self.root, "ls-files", "--cached", "-z").split(b"\0"),
            "Track the Dockerfile before building.",
        )
        settings = build_profiles.settings(
            dict(
                tag="kiln-stack-" + uuid.uuid4().hex + ":dev",
                arch=n["platform"],
                method="dockerfile",
                file=path,
                arguments=spec["args"],
            )
        )
        options = argparse.Namespace(
            **settings,
            path=str(self.root),
            input=[],
            oci=None,
            push=None,
            profile="",
            dry_run=False,
        )
        flags = []
        for arg in spec["args"]:
            flags += ["--build-arg", arg]
        if spec["target"]:
            flags += ["--target", spec["target"]]
        recipe = (
            'docker buildx build --load --platform "$DOCKER_DEFAULT_PLATFORM" -t "$KILN_IMAGE" '
            + shlex.join(
                ["-f", path, *flags, "./" + context.relative_to(self.root).as_posix()]
            )
        )
        self.log("Building " + n["name"] + " in a disposable Linux guest…\n")
        result = builder.build(options, recipe)
        self.states[n["name"]]["buildRun"] = result["id"]
        self.save()
        ci.check(
            result["status"] == "Passed" and result["cleaned"],
            "Build failed. Inspect build " + result["id"] + " in Builds.",
        )
        n["image"] = result["image"]
        self.states[n["name"]]["image"] = result["image"]
        self.save()

    def skill_path(self, n):
        p = n["skills"]
        ci.check(p in discovery.library()["profiles"],"Skill profile changed. Review the plan again.")
        return discovery.materialize(p)

    def container(self, n):
        name = n["name"]
        mounts = []
        for m in n["mounts"]:
            host = (
                folder(self.space / "volumes", m["source"])
                if m["named"]
                else compose.directory(self.root, m["source"])
            )
            mounts.append(ci.mount(host, m["target"], m["readOnly"]))
        if n.get("skills"):
            ci.check(not any(m["guest"].split("/")[1] == "kiln-skills" for m in mounts),"Reserve /kiln-skills for skills.")
            mounts.append(ci.mount(self.skill_path(n),"/kiln-skills"))
        ports = []
        for p in n["ports"]:
            if not p["host"]:
                p["host"] = host_port()
            binding = dict(p, id=ci.new_id())
            if name + ":" + str(p["guest"]) in self.publish:
                binding["access"] = {"lan": {}}
                p["lan"] = True
            ports.append(binding)
        spec = ci.recipe(
            n["image"],
            memory=n["memory"],
            cpus=n["cpus"],
            architecture=n["platform"],
            mounts=mounts,
            ports=ports,
            environment=[k + "=" + v for k, v in n["environment"].items()],
            composeCommand=n["command"],
            composeEntrypoint=n["entrypoint"],
            composeWorkdir=n["workdir"],
            stackHosts=dict(self.addresses),
            sharedPackages=n["packages"],
            stackMCP=n["mcp"],
            stackManifest=self.scanned.get((n["image"], n["platform"]), (None,))[0],
        )
        self.bind_secrets(spec, n)
        health = n["health"]
        if health:
            spec.update(
                stackHealth=health["test"],
                stackInterval=health["interval"],
                stackTimeout=health["timeout"],
            )
        self.launch_name = name
        uid = self.launch(spec)
        self.running[name] = uid
        self.record["services"][name] = uid
        self.states[name]["container"] = uid
        self.save()
        completed = name == self.stack["exitFrom"] or any(
            other["needs"].get(name) == "service_completed_successfully"
            for other in self.stack["nodes"]
        )
        started = None
        while True:
            self.watch()
            status = self.status(uid)
            if self.children[uid].poll() is not None:
                status = self.status(uid)
                if status.get("exit") == 0:
                    ci.check(
                        not any(
                            o["needs"].get(name) == "service_healthy"
                            for o in self.stack["nodes"]
                        ),
                        name + " exited before becoming healthy.",
                    )
                    self.completed.add(name)
                    self.states[name]["status"] = "Passed"
                    return
                raise ci.Issue(name + " exited before it was ready. Inspect its logs.")
            if status.get("phase") == "running" and status.get("ip") and not completed:
                started = started or time.monotonic()
                if not health or status.get("healthy"):
                    self.states[name]["manifest"] = status.get("manifest")
                    self.addresses[name] = status["ip"]
                    return
                ci.check(
                    time.monotonic() - started
                    < health["grace"]
                    + health["retries"] * (health["interval"] + health["timeout"] + 1),
                    name + " healthcheck failed.",
                )
            time.sleep(0.25)

    @staticmethod
    def status(uid):
        return ci.load(ci.STORE / "machines" / uid / "status.json", {})

    def start_node(self, n):
        name = n["name"]
        self.watch()
        self.states[name].update(status="Starting", started=time.time())
        self.record["detail"] = "Starting " + name
        self.save()
        self.log("Starting " + name + "\n")
        if n["kind"] == "vm":
            self.clone(n)
        else:
            self.container(n)
        if name not in self.completed:
            self.states[name].update(status="Running", address=self.addresses[name])
        self.save()

    def close_node(self, name):
        uid = self.running.get(name)
        if uid:
            data = log_tail(self, name, uid)
            (self.dir / (name + ".service.log")).write_text(data)
            self.log("\n[" + name + "]\n" + data + "\n")
            self.close(uid)
            del self.running[name]
            self.record["services"].pop(name, None)
            self.completed.discard(name)
            self.children.pop(uid, None)
        elif self.states[name].get("vm"):
            vm = self.states[name]["vm"]
            remove_vm(self.record, vm, self.vms.get(vm))
            del self.record["stackVMs"][vm]
            self.vms.pop(vm, None)
            self.states[name].pop("vm")
        self.addresses.pop(name, None)
        self.save()

    def restart(self, name):
        ci.check(name in self.states, "Unknown service.")
        nodes = self.stack["nodes"]
        node = next(n for n in nodes if n["name"] == name)
        ci.check(
            node["kind"] == "container", "Restart the whole stack to replace a VM."
        )
        self.close_node(name)
        self.deadline = time.monotonic() + 900
        self.start_node(node)
        self.deadline = None
        self.record["detail"] = "Stack ready"
        self.save()

    def monitor(self):
        activity = self.dir / "activity"
        activity.touch()
        self.record["detail"] = "Stack ready"
        self.save()
        ci.write(
            self.space / "images.json",
            dict(
                digest=self.record["stackDigest"],
                images={
                    k: s.get("manifest")
                    for k, s in self.states.items()
                    if s.get("manifest")
                },
            ),
        )
        while True:
            self.watch()
            if time.time() - activity.stat().st_mtime >= self.stack["timeout"]:
                self.record["detail"] = "Idle timeout"
                return
            command = self.dir / "restart"
            if command.exists():
                name = ci.load(command)["name"]
                command.unlink()
                self.restart(name)
            for child in self.vms.values():
                ci.check(child.poll() is None, "A VM exited.")
            for n in self.stack["nodes"]:
                name = n["name"]
                if name not in self.running or name in self.completed:
                    continue
                uid = self.running[name]
                child = self.children[uid]
                status = self.status(uid)
                if child.poll() is not None:
                    status = self.status(uid)
                    if n["restart"] in ("always", "unless-stopped") or (
                        n["restart"] == "on-failure" and status.get("exit") != 0
                    ):
                        self.retries[name] = self.retries.get(name, 0) + 1
                        ci.check(
                            self.retries[name] <= 3, "Restart limit reached for " + name
                        )
                        self.restart(name)
                        break
                    if status.get("exit") == 0:
                        self.completed.add(name)
                        self.states[name]["status"] = "Passed"
                        self.save()
                        continue
                    raise ci.Issue(name + " stopped unexpectedly.")
                total = status.get("networkBytes")
                if total and total != self.last.get(name):
                    if name in self.last:
                        activity.touch()
                    self.last[name] = total
            if self.stack["exitFrom"] in self.completed:
                self.record["detail"] = self.stack["exitFrom"] + " passed"
                return
            if not self.vms and len(self.completed) == len(self.running):
                return
            time.sleep(1)

    def run(self):
        self.setup()
        try:
            with workspace(self.space):
                ci.write(self.space / "owner.json", dict(run=self.dir.name))
                try:
                    with (ci.ROOT / "environment.lock").open("a") as guard:
                        fcntl.flock(guard, fcntl.LOCK_EX)
                        studio.admit(self)
                        self.record["status"] = "Running"
                        self.save()
                    self.deadline = time.monotonic() + 900
                    for n in self.stack["nodes"]:
                        if n.get("automatic"):
                            import platforms

                            choice = platforms.check(n["image"])
                            if choice["selected"] != "unknown":
                                n["platform"] = choice["selected"]
                                self.states[n["name"]]["platform"] = n["platform"]
                        if n.get("build"):
                            self.build(n)
                    if self.scan:
                        self.record["scanningImages"] = True
                        self.save()
                        self.scan_images()
                        self.record.pop("scanningImages", None)
                        self.save()
                    self.network()
                    for n in self.stack["nodes"]:
                        self.start_node(n)
                    self.deadline = None
                    self.start_gateway()
                    self.connect_guests()
                    self.monitor()
                    self.record["status"] = "Passed"
                finally:
                    self.cleanup()
        except Exception as error:
            self.record.update(
                status="Cancelled" if isinstance(error, ci.Cancelled) else "Failed",
                detail=ci.redact(str(error))[:400],
            )
            self.log(self.record["detail"] + "\n")
        clean = not self.record["owned"] and not self.record["stackVMs"]
        if not clean:
            self.record["status"] = "Cleanup failed"
        for state in self.record["steps"]:
            if state["status"] != "Passed":
                state["status"] = self.record["status"]
        self.record.update(cleaned=clean, finished=time.time())
        self.save()
        if self.parent:
            self.parent.log(ci.tail(self.dir / "console.log", 4096))
            if not clean:
                self.parent.log(
                    "Recover child stack " + self.dir.name + " before retrying.\n"
                )
        return self.record

    def cleanup(self):
        if self.gateway:
            self.gateway.close()
            self.record.pop("endpoint", None)
            self.record.pop("route", None)
            with contextlib.suppress(OSError):
                self.timeline.flush()
        if self.fixtures:
            self.fixtures.shutdown()
            self.fixtures.server_close()
            self.record.pop("mock", None)
            for state in self.record["steps"]:
                state.pop("mock", None)
        for link in self.links.values():
            link.close()
        for name in reversed(list(self.states)):
            try:
                self.close_node(name)
            except Exception as exc:
                self.log("Cleanup needs attention: " + str(exc) + "\n")
        for vm in list(self.record["stackVMs"]):
            try:
                remove_vm(self.record, vm, self.vms.get(vm))
                del self.record["stackVMs"][vm]
            except Exception as exc:
                self.log("VM cleanup failed: " + str(exc) + "\n")
        for uid in self.record["owned"].copy():
            if isinstance(self.children.get(uid), Member):
                continue
            try:
                self.close(uid)
            except Exception as exc:
                self.log("Container cleanup failed: " + str(exc) + "\n")

        if self.group:
            with contextlib.suppress(BrokenPipeError):
                self.group.stdin.close()
            try:
                self.group.wait(timeout=4)
            except sp.TimeoutExpired:
                self.group.kill()
                self.group.wait()
            for uid in self.record["owned"].copy():
                try:
                    ci.remove_owned(uid, self.dir.name)
                    self.record["owned"].remove(uid)
                except Exception as exc:
                    self.log("Recovery required: " + str(exc) + "\n")


def state(uid):
    record = studio.run_record(uid)
    ci.check(
        record["mode"] in ("stack", "environment"), "Choose a stack or environment."
    )
    record["live"] = ci.leased(ci.ROOT / "runs" / uid)
    if record["live"]:
        ci.live_stack_stats(record)
    return record


def control(action, args):
    uid = ci.identifier(args["run"])
    record = state(uid)
    root = ci.ROOT / "runs" / uid
    name = args.get("service", "")
    if action == "status":
        return record
    if action == "logs":
        lines = []
        for s in record["steps"]:
            if name and s["name"] != name:
                continue
            key = s["name"]
            if not re.fullmatch(compose.NAME, key):
                continue
            path = root / (key + ".service.log")
            if s.get("vm") or s.get("platform") == "Tart":
                path = root / (key + ".vm.log")
            if s.get("container") in record["owned"]:
                path = ci.STORE / "machines" / s["container"] / "output.log"
            data = ci.tail(path, 8192)
            if path.name == "output.log":
                for entry in ci.load(path.parent / "spec.json", {}).get(
                    "environment", []
                ):
                    value = entry.partition("=")[2]
                    if len(value) >= 5:
                        data = data.replace(value, "[hidden]")
            if data:
                lines.append("[" + key + "]\n" + ci.redact(data))
        return dict(log="\n".join(lines)[-65536:] or ci.tail(root / "console.log"))
    ci.check(record["live"], "Stack already stopped.")
    if action == "down":
        (root / "cancel").touch()
    elif action == "restart":
        ci.check(
            record["mode"] == "stack"
            and record["detail"] == "Stack ready"
            and any(s["name"] == name and s.get("container") for s in record["steps"]),
            "Choose a stack workload.",
        )
        ci.check(not (root / "restart").exists(), "Another restart is pending.")
        ci.check(
            not any(s.get("paused") for s in record["steps"]), "Resume the stack first."
        )
        ci.write(root / "restart", dict(name=name))
    elif action in ("pause", "resume"):
        ci.check(
            not record.get("stackVMs")
            and record["mode"] == "stack"
            and record["detail"] == "Stack ready",
            "Pause is available for container-only stacks.",
        )
        for owned in record["owned"]:
            guest = ci.STORE / "machines" / owned
            ci.check((guest / "ci-owner").read_text() == uid, "Ownership changed.")
            flag = guest / "pause"
            if action == "pause":
                flag.touch()
            else:
                flag.unlink(missing_ok=True)
    if action != "down":
        (root / "activity").touch()
    return dict(message="Requested " + action)


def dispatch(action, args):
    if action == "list":
        return [
            dict(
                id=r["id"],
                path=r["path"],
                branch=r.get("branch", ""),
                detail=r.get("detail", ""),
            )
            for r in ci.history()
            if r["mode"] == "stack" and r["status"] in ("Queued", "Running", "Cleaning")
        ]
    if action in ("down", "status", "restart", "pause", "resume", "logs", "extend"):
        return control(action, args)
    root = Path(ci.string(args["path"])).resolve()
    ci.check(
        root.is_dir()
        and root not in (ci.HOME, Path("/"))
        and not root.is_relative_to(ci.ROOT)
        and not ci.ROOT.is_relative_to(root),
        "Select a trusted project folder.",
    )
    pid = ci.project_id(root)
    project = dict(id=pid, path=str(root))
    branch = args.get("branch", "")
    ci.ROOT.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=ci.ROOT) as tmp:
        location = source_for(root, branch, Path(tmp) / "source")
        plan = compose.compile_plan(
            location,
            args.get("file", ""),
            args.get("profiles", []),
            args.get("source"),
            branch,
        )
        if branch:
            plan["revision"] = location.name
        for node in plan["nodes"]:
            if (
                node.get("build")
                and node["image"] == "kiln-local/" + node["name"].lower() + ":build"
            ):
                node["image"] = (
                    "kiln-local/"
                    + pid[:12]
                    + "/"
                    + node["name"].lower()
                    + ":"
                    + project_space(pid, branch).name
                )
        report = compose.public(plan)
        if action == "plan":
            saved = project_space(pid, branch) / "snapshots"
            report["snapshots"] = [
                p.name
                for p in sorted(
                    saved.glob("*"), key=lambda p: p.stat().st_mtime, reverse=True
                )
                if re.fullmatch("[a-f0-9]{32}", p.name)
                and ci.load(p / "plan.json", {}).get("digest") == report["digest"]
            ]
            return report
        ci.check(
            args.get("digest") == report["digest"] and "source" not in args,
            "Plan changed. Preview the saved file again.",
        )
        if action == "snapshot":
            ci.check(not plan["legacy"], "Use Checkpoints for legacy environments.")
            space = project_space(pid, branch)
            with workspace(space):
                target = space / "snapshots" / uuid.uuid4().hex
                target.mkdir(parents=True)
                if (space / "volumes").is_dir():
                    shutil.copytree(
                        space / "volumes", target / "volumes", symlinks=True
                    )
                manifest = ci.load(space / "images.json", {})
                if manifest.get("digest") == report["digest"]:
                    ci.write(target / "images.json", manifest["images"])
                ci.write(target / "plan.json", report)
                return dict(snapshot=target.name, message=str(target))
        if action == "restore":
            ci.check(not plan["legacy"], "Use Checkpoints for legacy environments.")
            space = project_space(pid, branch)
            with workspace(space):
                target = space / "snapshots" / ci.identifier(args["snapshot"])
                ci.check(
                    ci.load(target / "plan.json", {}).get("digest") == report["digest"],
                    "Snapshot belongs to another plan.",
                )
                with tempfile.TemporaryDirectory(dir=space) as stage:
                    saved = target / "volumes"
                    if saved.exists():
                        shutil.copytree(saved, Path(stage) / "volumes", symlinks=True)
                    else:
                        (Path(stage) / "volumes").mkdir()
                    if (space / "volumes").exists():
                        (space / "volumes").rename(
                            space / ("previous-" + uuid.uuid4().hex)
                        )
                    (Path(stage) / "volumes").rename(space / "volumes")
                return dict(message="Volumes restored. Previous contents retained.")
        ci.check(action == "up", "Unknown stack command.")
        if plan["legacy"]:
            ci.check(
                not args.get("scan") and not args.get("build"),
                "Image scans and builds require a Compose project.",
            )
            ci.check(not branch, "Use a Compose stack for branch previews.")
            return studio.launch(
                studio.Environment,
                project,
                plan["config"],
                "quick",
                port=plan["port"],
                idle=plan["timeout"] // 60,
                tls=False,
                share_addresses=[],
            )
        ci.check(not any(n.get("skills") for n in plan["nodes"]) or args.get("allowSkills") is True,
                 "Review and allow this stack's read-only skill mounts first.")
        scan = args.get("scan") is True
        ci.check(
            not any(n.get("build") for n in plan["nodes"]) or args.get("build") is True,
            "Review and enable local builds first.",
        )
        if scan:
            ci.check(
                any(n["kind"] == "container" for n in plan["nodes"]),
                "No container images to scan.",
            )
        targets = {
            n["name"] + ":" + str(port["guest"])
            for n in plan["nodes"]
            for port in n["ports"]
        }
        publish = args.get("lan", [])
        observe = args.get("observe", "")
        ci.check(
            isinstance(publish, list)
            and set(publish) <= targets
            and (not observe or observe in targets),
            "Choose a published TCP port as service:guest-port.",
        )
        return studio.launch(
            Stack,
            project,
            {},
            "stack",
            scan=scan,
            publish=publish,
            observe=observe,
            stack=plan,
            root=location,
        )

"""Project operations. Only Kiln-owned guests have leases, lifecycle actions and recovery."""

import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import threading
import subprocess as sp
import tempfile
import time
import uuid
from xml.etree import ElementTree

import kiln_ci as ci
from network import Gateway, shared_addresses
import lab
import workspace as work

RESOURCES = dict(memory=0, reserve=2048, idle=30, battery=False, replay=True, retention=7)


def resources():
    return dict(RESOURCES, **ci.load(ci.ROOT / "resources.json", {}))


def machine():
    if os.uname().sysname == "Darwin":
        total = int(sp.check_output(["/usr/sbin/sysctl", "-n", "hw.memsize"], timeout=5)) // 1048576
        battery = "Battery Power" in sp.check_output(["/usr/bin/pmset", "-g", "batt"], text=True, timeout=5)
    else:
        total, battery = 8192, False
    return total, battery


def admit(job):
    ci.Pipeline.check_storage(job)
    options = resources()
    total, battery = machine()
    ceiling = min(options["memory"] or total, total - options["reserve"])
    if options["battery"] and battery:
        ceiling //= 2
    if job.record["mode"] == "stack":
        estimate = max(job.stack["memory"], ci.scan_step()["memory"] + 128 if job.scan else 0)
    else:
        estimate = ci.reservation(job.planned_steps(), job.config.get("services", {}), job.config)
    if job.record["mode"] == "build":
        estimate = max(job.record.get("memory", estimate), ci.scan_step()["memory"] + 128 if job.record.get("scan") else 0)
    if job.record.get("execution") == "hybrid":
        estimate = max(estimate, 1152)  # isolated npm resolution runs before checks
    import infra
    used = infra.reserved()
    for file in (ci.ROOT / "runs").glob("*/run.json"):
        if file.parent == job.dir or not ci.leased(file.parent):
            continue
        run = ci.load(file, {})
        if run.get("estimate") and not run.get("cleaned"):
            used += run["estimate"]
    job.record["estimate"] = estimate
    ci.check(
        used + estimate <= ceiling,
        f"Guest budget exceeded. Need {estimate} MiB, {max(0, ceiling - used)} MiB available.",
    )


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def inventory(folder):
    data = {}
    for p in sorted(folder.rglob("*")):
        if p.is_symlink():
            ci.check(
                p.resolve().is_relative_to(folder.resolve()) and not Path(os.readlink(p)).is_absolute(),
                "External links cannot be checkpointed.",
            )
            value = "link:" + os.readlink(p)
        elif p.is_dir():
            continue
        else:
            ci.check(p.is_file() and p.stat().st_nlink == 1, "Unexpected checkpoint entry.")
            value = str(p.stat().st_mode & 0o777) + ":" + digest(p)
        data[str(p.relative_to(folder))] = value
    return hashlib.sha256(json.dumps(data, sort_keys=True).encode()).hexdigest()


def preserve(folder, source, record, config):
    folder.mkdir(parents=True)
    shutil.copytree(source, folder / "files", symlinks=True)
    metadata = dict(
        project=record["project"],
        commit=record["commit"],
        fingerprint=record["fingerprint"],
        created=time.time(),
        mode=record["mode"],
        config=config,
        hash=inventory(folder / "files"),
    )
    ci.write(folder / "plan.json", metadata)


def prepare_replay(job):
    cleanup()
    if not resources()["replay"] or job.record.get("reproducing"):
        return
    # Explicitly private material is never retained by automatic failure capture.
    for path in job.source.rglob("*"):
        if path.is_dir() or path.is_symlink():
            continue
        try:
            work.safe_path(job.source, str(path.relative_to(job.source)))
        except ci.Issue:
            job.log("Automatic replay skipped because the snapshot contains private paths.\n")
            return
    folder = job.dir / "replay"
    try:
        preserve(folder, job.source, job.record, job.config)
        job.record["replay"] = True
    except (OSError, ci.Issue) as exc:
        shutil.rmtree(folder, ignore_errors=True)
        job.log("Replay unavailable • " + str(exc) + "\n")


def restore_source(folder, pid, target):
    data = ci.load(folder / "plan.json")
    ci.check(data and data["project"] == pid and not target.exists(), "Select an intact checkpoint.")
    files = folder / "files"
    ci.check(files.is_dir() and not files.is_symlink() and inventory(files) == data["hash"], "Snapshot changed.")
    shutil.copytree(files, target, symlinks=True)
    return data


class Replay(ci.Pipeline):
    def capture(self):
        data = restore_source(self.original, self.record["project"], self.source)
        self.record.update(
            commit=data["commit"], fingerprint=data["fingerprint"], reproducing=self.original.parent.name
        )
        self.save()


def run_record(uid):
    r = ci.load(ci.ROOT / "runs" / ci.identifier(uid) / "run.json")
    ci.check(r and r["id"] == uid, "Run is unavailable.")
    return r


def active_environments():
    for f in (ci.ROOT / "runs").glob("*/run.json"):
        if not ci.leased(f.parent):
            continue
        r = ci.load(f, {})
        if r.get("mode") == "environment" and not r.get("cleaned"):
            yield r


def env_config(project):
    path = Path(project["path"]) / ".kiln.yml"
    if not path.exists() and not path.is_symlink():
        path = path.with_name(".tart-studio.yml")
    if path.is_file():
        ci.check(not path.is_symlink() and path.stat().st_size < 65536, "Use a regular environment file.")
        return parse_environment(ci.parse(path.read_text()))
    raise ci.Issue("Add .kiln.yml at the Git root. See the environment template.")


def parse_environment(raw):
    spec = raw.get("environment", raw)
    ci.keys(spec, "name services application lifecycle")
    app = spec["application"]
    ci.keys(app, "runtime command port memory migrations secrets")
    port = ci.number(app["port"], 1, 65535)
    run = (ci.string(app["migrations"]) + "\n" if app.get("migrations") else "") + ci.string(app["command"])
    step = dict(name="Application", image=app["runtime"], memory=app.get("memory", 1024), run=run)
    if "secrets" in app:
        step["secrets"] = app["secrets"]
    items = spec.get("services", {})
    if isinstance(items, list):
        services = {}
        for image in items:
            name = ci.string(image).split("/")[-1].split(":")[0]
            ci.check(name in ("postgres", "redis", "valkey"), "Use a service mapping with explicit ports.")
            services[name] = dict(image=image, port=5432 if name == "postgres" else 6379)
    else:
        services = items
    idle = str(spec.get("lifecycle", {}).get("idleTimeout", str(resources()["idle"]) + "m"))
    ci.check(re.fullmatch(r"\d+m", idle), "Set idleTimeout in minutes, such as 30m.")
    return ci.validate(dict(steps=[step], services=services)), port, ci.number(int(idle[:-1]), 1, 1440)


class DependencyTrial(ci.Pipeline):
    """Create a reviewable diff only after every guest test succeeds."""

    def execute(self):
        import difflib
        super().execute()
        lines = []
        for index, step in enumerate(self.config["steps"], 1):
            name = step["name"].split(" · ")[-1]
            ci.check(name in ("pom.xml", "package-lock.json"), "Unexpected dependency file.")
            artifacts = self.dir / "results" / f"{index:02}" / "artifacts"
            if not artifacts.exists():  # No output from a dry-run fixture.
                continue
            before = work.read_text(work.safe_path(self.source, name), work.PATCH_LIMIT)
            after = work.read_text(work.safe_path(artifacts, name), work.PATCH_LIMIT)
            for line in difflib.unified_diff(before.splitlines(True), after.splitlines(True), "a/"+name, "b/"+name):
                lines.append(line if line.endswith("\n") else line + "\n\\ No newline at end of file\n")
        if lines:
            path = self.dir / "review.patch"
            path.write_text("".join(lines))
            patch = work.patch_bytes(path)
            self.record.update(patch=hashlib.sha256(patch).hexdigest(), detail="Dependency Doctor · Tests passed")
        else:
            self.record.update(detail="Dependency Doctor · No dependency changes returned")
        self.save()


def branch_identity(repo):
    from insights import branch_base
    branch = ci.checkout_labels(repo, False).get("branch")
    ci.check(branch and branch != "Detached HEAD", "Check out a named branch before launching a branch environment.")
    commit = ci.git(repo, "rev-parse", "HEAD").decode().strip()
    name, tip = branch_base(repo)
    target = ""
    if name and name != branch:
        # Only retire clean snapshots which were ahead of the target at launch.
        try:
            if (ci.git(repo, "merge-base", tip, commit).decode().strip() != commit
                    and not ci.git(repo, "status", "--porcelain", "--untracked-files=all")):
                target = name
        except sp.CalledProcessError:
            pass
    return dict(branch=branch, branchCommit=commit, mergeTarget=target)


def merged(repo, identity):
    if not identity["mergeTarget"]:
        return False
    commit = identity["branchCommit"]
    try:
        target = "refs/heads/" + identity["mergeTarget"]
        return ci.git(repo, "merge-base", commit, target).decode().strip() == commit
    except (OSError, sp.SubprocessError):
        return False


def branch_gateway(repo, branch, settings):
    key = hashlib.sha256(os.fsencode(repo) + b"/" + branch.encode()).hexdigest()[:8]
    slug = re.sub("[^a-z0-9]+", "-", branch.lower()).strip("-")[:38].rstrip("-") or "branch"
    return dict(settings, alias=slug + "-" + key, port=0)


class Environment(ci.Pipeline):
    """A long-running guest group with a separate lease so unrelated CI is never held behind it."""
    identity = None
    guest_transport = True

    def planned_steps(self):
        return self.config["steps"]

    def run(self):
        self.record.update(mode="environment", detail="Preparing environment", endpoint=None,
                           trigger="Branch environment" if self.identity else "Environment")
        if self.identity:
            self.record.update(self.identity)
        self.save()
        try:
            with (ci.ROOT / "environment.lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                ci.check(
                    not any(
                        r["project"] == self.record["project"] and r["id"] != self.dir.name and r.get("estimate")
                        and r.get("branch") == self.record.get("branch")
                        for r in active_environments()
                    ),
                    "Environment already running.",
                )
                admit(self)
                self.save()
            ci.Pipeline.capture(self)
            if self.identity:
                ci.check(self.identity == branch_identity(self.repo)
                         and self.record["commit"] == self.identity["branchCommit"],
                         "Checkout changed during launch. Try again.")
            self.record.update(status="Running")
            self.save()
            self.deadline = time.monotonic() + 600
            self.lab = lab.config(self.record["project"])
            if self.identity:
                self.lab = branch_gateway(self.repo, self.identity["branch"], self.lab)
            self.timeline = lab.Timeline(self)
            self.pending = {}
            self.relays = []
            if self.lab["mocks"] or self.lab["telemetry"]:
                self.fixtures = lab.fixture_server(self)
                self.record["mock"] = f"http://127.0.0.1:{self.fixtures.server_port}"
                self.pending["STUDIO_MOCK_URL"] = ""
            self.bridge = self.source / ("bridge-" + uuid.uuid4().hex)
            for name, service in self.config["services"].items():
                self.pending.update(self.ready(name, service))
                self.record.setdefault("services", {})[name] = self.services[name]
                self.save()
            step = self.config["steps"][0]
            script = ci.script({}, step, exports=self.bridge.name if self.pending else None)
            spec = ci.recipe(step["image"], memory=step.get("memory", 1024),
                             command=["/bin/sh", "-ec", script], mounts=[ci.mount(self.source, "/source")])
            self.bind_secrets(spec, step)
            uid = self.launch(spec)
            self.record.update(application=uid)
            folder = ci.STORE / "machines" / uid
            while True:
                self.watch()
                self.stream(folder / "output.log")
                ci.check(self.children[uid].poll() is None, "Application stopped. Inspect the environment log.")
                ip = ci.load(folder / "status.json", {}).get("ip")
                if ip:
                    self.connect(ip)
                    ci.Relay.bridge(ip)
                    if sp.run(["/usr/bin/nc", "-4", "-n", "-z", "-G", "1", ip, str(self.port)],
                              stdout=sp.DEVNULL, stderr=sp.DEVNULL).returncode == 0:
                        break
                time.sleep(0.3)
            self.gateway = Gateway(self, ip, self.port, self.tls)
            self.record.update(
                endpoint=self.gateway.endpoint,
                route=self.gateway.route,
                sharedEndpoints=self.gateway.shared,
                guestPort=self.port,
                detail="Environment ready",
                steps=[dict(name=step["name"], platform="arm64", status="Running")],
            )
            self.deadline = None
            self.save()
            self.log("Open " + self.record["endpoint"] + "\n")
            touch = self.dir / "activity"
            touch.touch()
            next_merge_check = time.monotonic() + 15
            while self.children[uid].poll() is None:
                if self.identity and time.monotonic() >= next_merge_check:
                    next_merge_check = time.monotonic() + 15
                    if merged(self.repo, self.identity):
                        self.log("Branch snapshot merged. Retiring environment.\n")
                        self.record["retiredAfterMerge"] = True
                        break
                self.watch()
                self.stream(folder / "output.log")
                if time.time() - touch.stat().st_mtime >= self.idle * 60:
                    self.log("Environment lease expired.\n")
                    break
                time.sleep(0.5)
            ci.check(
                self.children[uid].poll() is None, "Application exited unexpectedly. Inspect the environment log."
            )
            self.record.update(status="Passed", detail="Environment ended")
        except Exception as exc:
            self.record.update(
                status="Cancelled" if isinstance(exc, ci.Cancelled) else "Failed", detail=ci.redact(str(exc))[:300]
            )
            self.log(str(exc) + "\n")
        finally:
            outcome = self.record["status"]
            self.record["status"] = "Cleaning"
            self.record.pop("sharedEndpoints", None)
            self.record.pop("endpoint", None)
            self.record.pop("route", None)
            self.save()
            if hasattr(self, "gateway"):
                self.gateway.close()
            if hasattr(self, "fixtures"):
                self.fixtures.shutdown()
                self.fixtures.server_close()
                self.record.pop("mock",None)
            if hasattr(self,"timeline"):
                self.timeline.flush()
            (self.dir / "server.key").unlink(missing_ok=True)
            for relay in getattr(self, "relays", []):
                relay.close()
            for uid in reversed(self.record["owned"].copy()):
                try:
                    self.close(uid)
                except Exception as exc:
                    self.log("Cleanup failed • " + str(exc) + "\n")
            shutil.rmtree(self.source, ignore_errors=True)
            self.record.update(cleaned=not self.record["owned"] and not self.source.exists(), finished=time.time())
            self.record["status"] = outcome if self.record["cleaned"] else "Cleanup failed"
            for s in self.record["steps"]:
                s["status"] = self.record["status"]
            self.save()
        return self.record


def launch(cls, project, config, mode, **attrs):
    folder = ci.ROOT / "runs" / uuid.uuid4().hex
    folder.mkdir(parents=True)
    with (folder / "lease").open("a") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        job = cls(Path(project["path"]), config, mode, folder, project["id"])
        for key, value in attrs.items():
            setattr(job, key, value)
        old = {}
        if not attrs.get("parent") and threading.current_thread() == threading.main_thread():
            for sig in (signal.SIGINT, signal.SIGTERM):
                old[sig] = signal.signal(sig, lambda *_: (folder / "cancel").touch())
        try:
            result = job.run()
        finally:
            for sig, handler in old.items():
                signal.signal(sig, handler)
        ci.check(
            result["status"] in ("Passed", "Cancelled"),
            result.get("detail") or ci.tail(folder / "console.log", 400),
        )
        return result


def database(record, action, args):
    uid = record.get("services", {}).get("postgres")
    ci.check(
        uid and uid in record["owned"] and ci.leased(ci.ROOT / "runs" / record["id"]),
        "Start an environment with PostgreSQL.",
    )
    folder = ci.STORE / "machines" / uid
    ci.check((folder / "ci-owner").read_text() == record["id"], "Database ownership changed.")
    spec = ci.load(folder / "spec.json")
    env = dict(item.split("=", 1) for item in spec["environment"])
    host = ci.load(folder / "status.json")["ip"]
    user = env.get("POSTGRES_USER", "postgres")
    params = ["-h", host, "-p", "5432", "-U", user, "-d", env.get("POSTGRES_DB", user)]
    binary = "pg_dump" if action == "dump" else "psql"
    tool = shutil.which(
        binary, path="/opt/homebrew/opt/libpq/bin:/opt/homebrew/bin:/usr/local/opt/libpq/bin:/usr/local/bin"
    )
    ci.check(tool, "Install libpq for database tools.")
    out = ci.ROOT / "databases" / record["project"]
    out.mkdir(parents=True, exist_ok=True)
    sql = args.get("sql", "")
    if action == "dump":
        destination = out / (uuid.uuid4().hex + ".sql")
        params += ["--no-owner", "--no-privileges", "-f", str(destination)]
    else:
        params += ["-X", "--no-password", "-v", "ON_ERROR_STOP=1", "--csv"]
        if action == "restore-db":
            file = out / (ci.identifier(args["snapshot"]) + ".sql")
            ci.check(file.is_file() and not file.is_symlink(), "Choose a saved database.")
            # Send SQL via -c in separate transactions only for user queries. Dumps are trusted local pg_dump output.
            ci.check(digest(file) == ci.load(file.with_suffix(".json"))["digest"], "Dump changed.")
            params += ["--single-transaction", "-f", str(file)]
        else:
            ci.check(sql.strip() and not sql.lstrip().startswith("\\") and len(sql) < 32768, "Enter SQL only.")
            params += ["-c", sql]
    result = sp.run(
        [tool, *params],
        cwd=out,
        env=dict(
            PATH="/usr/bin:/bin",
            PGPASSWORD=env["POSTGRES_PASSWORD"],
            PGCONNECT_TIMEOUT="5",
            PGOPTIONS="-c statement_timeout=15000",
        ),
        capture_output=True,
        text=True,
        timeout=40,
    )
    ci.check(result.returncode == 0, ci.redact(result.stderr[:600]))
    if action == "dump":
        ci.write(destination.with_suffix(".json"), dict(digest=digest(destination), created=time.time()))
    (ci.ROOT / "runs" / record["id"] / "activity").touch()
    return dict(message=ci.redact(result.stdout[:50000]) or "Completed.")


def dependency_map(projects):
    found = {}
    for project in projects:
        repo = Path(project["path"])
        for filename in ("package-lock.json", "pom.xml"):
            path = repo / filename
            if not path.is_file() or path.is_symlink() or path.stat().st_size > 20 * 1024 * 1024:
                continue
            entries = []
            try:
                if filename == "package-lock.json":
                    for name, item in ci.load(path).get("packages", {}).items():
                        if "node_modules/" in name and item.get("version"):
                            entries.append(
                                (
                                    item.get("name") or name.split("node_modules/")[-1],
                                    item["version"],
                                    str(item.get("license", "")),
                                    "npm",
                                )
                            )
                else:
                    doc = ElementTree.fromstring(path.read_bytes())
                    for dep in doc.findall(".//{*}dependency"):
                        group, artifact, version = [
                            dep.findtext("{*}" + k, "") for k in ("groupId", "artifactId", "version")
                        ]
                        if group and artifact and version:
                            entries.append((group + ":" + artifact, version, "", "Maven"))
                for name, version, license, kind in entries:
                    key = (kind, name, version)
                    row = found.setdefault(
                        key, dict(name=name, version=version, license=license, kind=kind, projects=[])
                    )
                    if project["name"] not in row["projects"]:
                        row["projects"].append(project["name"])
            except (ValueError, OSError, TypeError, AttributeError, ElementTree.ParseError):
                continue
    import packages

    matches = packages.scan_matches(ci.ROOT.resolve())
    for key, row in found.items():
        row["matches"] = sorted(matches[packages.coordinate(*key)])
    return sorted(found.values(), key=lambda x: (not x["matches"], x["name"]))


def artifacts(record):
    folder = ci.ROOT / "runs" / ci.identifier(record["id"]) / "results"
    entries = []
    for path in folder.rglob("*"):
        if len(entries) >= 250:
            break
        if (
            path.resolve() == path
            and path.is_file()
            and (
                "artifacts" in path.relative_to(folder).parts
                or path.suffix in (".png", ".zip", ".dmg", ".pkg")
                or path.name == "findings.json"
            )
        ):
            entries.append(dict(name=path.name, path=str(path), size=path.stat().st_size))
    return entries


def cleanup():
    cutoff = time.time() - resources()["retention"] * 86400
    for path in (ci.ROOT / "runs").glob("*/replay"):
        record = ci.load(path.parent / "run.json", {})
        if (
            record.get("cleaned")
            and record.get("replay")
            and record.get("finished", time.time()) < cutoff
            and not path.is_symlink()
        ):
            shutil.rmtree(path)
            record.pop("replay", None)
            ci.write(path.parent / "run.json", record)


def dispatch(action, args):
    pid = args.get("project", "")
    if action == "overview":
        cleanup()
        total, battery = machine()
        snapshots = []
        for item in (ci.ROOT / "checkpoints").glob("*/plan.json"):
            saved = ci.load(item)
            if saved["project"] == pid:
                snapshots.append(dict(id=item.parent.name, created=saved["created"], commit=saved["commit"]))
        dumps = []
        if pid:
            for item in (ci.ROOT / "databases" / ci.identifier(pid)).glob("*.json"):
                dumps.append(dict(id=item.stem, created=ci.load(item)["created"], commit=""))
        import infra
        return dict(
            infrastructure=infra.reserved(), options=resources(),
            total=total,
            battery=battery,
            free=shutil.disk_usage(ci.ROOT.parent).free,
            checkpoints=sorted(snapshots, key=lambda x: -x["created"]),
            databases=sorted(dumps, key=lambda x: -x["created"]),
        )
    if action == "requests":
        r = run_record(args["run"])
        ci.check(r["project"] == pid and r["mode"] == "environment", "No such environment.")
        return dict(items=ci.load(ci.ROOT / "runs" / r["id"] / "requests.json", []))
    if action == "resources":
        v = args["options"]
        ci.keys(v, " ".join(RESOURCES))
        for key, lo, hi in [
            ("reserve", 0, 524288),
            ("memory", 0, 524288),
            ("idle", 1, 1440),
            ("retention", 1, 90),
        ]:
            ci.number(v[key], lo, hi)
        ci.check(type(v["battery"]) is bool and type(v["replay"]) is bool, "Use boolean settings.")
        ci.write(ci.ROOT / "resources.json", v)
        return dict(message="Resource limits saved.")
    if action in ("dependencies", "sbom"):
        projects = [ci.load(f) for f in (ci.ROOT / "projects").glob("*.json")]
        rows = dependency_map(projects)
        if action == "sbom":
            import security

            file = ci.ROOT / "exports" / (uuid.uuid4().hex + ".cdx.json")
            ci.write(file, security.inventory_bom(rows))
            return dict(message=str(file))
        return dict(items=rows)
    if action == "evidence":
        r = run_record(args["run"])
        ci.check(r["project"] == pid and r.get("cleaned"), "Choose a completed run.")
        folder = ci.ROOT / "exports" / uuid.uuid4().hex
        folder.mkdir(parents=True)
        files = []
        for i, entry in enumerate(artifacts(r)):
            target = folder / (str(i) + "-" + entry["name"])
            shutil.copyfile(entry["path"], target)
            files.append(dict(name=target.name, sha256=digest(target)))
        ci.write(
            folder / "manifest.json",
            dict(
                run=r["id"],
                commit=r.get("commit"),
                fingerprint=r.get("fingerprint"),
                client=r.get("client"),
                verification=r.get("verification"),
                steps=r["steps"],
                status=r["status"],
                files=files,
            ),
        )
        return dict(message=str(folder))
    if action == "artifacts":
        return dict(
            items=[
                dict(file, run=r["id"], project=r["name"], commit=r.get("commit", ""), status=r["status"],
                     started=r.get("started", 0), relative=str(Path(file["path"]).relative_to(ci.ROOT/"runs"/r["id"]/"results")))
                for r in ci.history()
                if r.get("project") == pid
                for file in artifacts(r)
            ]
        )
    if action in ("accept-baseline", "replay", "sql", "dump", "restore-db", "extend"):
        r = run_record(args["run"])
        ci.check(r["project"] == pid, "Project changed.")
        if action == "accept-baseline":
            ci.check(
                r.get("cleaned") and r.get("verification", {}).get("visual"), "Choose a completed visual report."
            )
            folder = ci.ROOT / "baselines" / ci.identifier(pid)
            folder.mkdir(parents=True, exist_ok=True)
            for entry in r["verification"]["visual"]:
                file = Path(entry["path"])
                ci.check(
                    file.resolve() == file
                    and file.is_relative_to(ci.ROOT / "runs" / r["id"] / "results")
                    and file.is_file(),
                    "Invalid screenshot.",
                )
                target = folder / ci.relative(file.name)
                with tempfile.NamedTemporaryFile(dir=folder, delete=False) as tmp:
                    tmp.write(file.read_bytes())
                Path(tmp.name).replace(target)
            return dict(message="Visual baseline saved.")
        if action == "extend":
            ci.check(r.get("endpoint") and ci.leased(ci.ROOT / "runs" / r["id"]), "Environment ended.")
            (ci.ROOT / "runs" / r["id"] / "activity").touch()
            return dict(message="Environment timer reset.")
        if action != "replay":
            return database(r, action, args)
    project = work.project_for(pid)
    repo = Path(project["path"])
    if action == "environment":
        identity = branch_identity(repo) if args.get("branch") is True else None
        config, port, idle = env_config(project)
        return launch(Environment, project, config, "quick", identity=identity,
                      port=port, idle=idle, tls=args.get("tls") is True,
                      share_addresses=shared_addresses(args.get("shareAddresses", [])))
    if action in ("warm", "trial"):
        caching = project["config"].get("cache", True)
        ci.check(caching or action != "warm", "Enable Cache dependencies in Edit Pipeline before warming this project.")
        steps = []
        for filename, image, warm, trial in [
            (
                "package-lock.json",
                "node:22-bookworm",
                "npm ci --ignore-scripts",
                "npm update --ignore-scripts && npm test",
            ),
            (
                "pom.xml",
                "maven:3.9-eclipse-temurin-21",
                "mvn -B dependency:go-offline",
                "mvn -B versions:use-latest-releases -DgenerateBackupPoms=false && mvn -B verify",
            ),
        ]:
            path = repo / filename
            if path.is_file() and not path.is_symlink():
                steps.append(
                    dict(
                        name=("Warm " if action == "warm" else "Trial upgrade · ") + filename,
                        image=image,
                        run=warm if action == "warm" else trial,
                        memory=2048,
                    )
                )
        ci.check(steps, "Add a root npm lockfile or Maven POM first.")
        config = ci.validate(dict(steps=steps, cache=caching, artifacts=["package-lock.json", "pom.xml"]))
        return launch(DependencyTrial if action == "trial" else ci.Pipeline, project, config, "quick")
    if action == "checkpoint":
        with tempfile.TemporaryDirectory(dir=ci.ROOT) as tmp:
            commit, fp = ci.snapshot(repo, Path(tmp) / "files")
            folder = ci.ROOT / "checkpoints" / uuid.uuid4().hex
            preserve(
                folder,
                Path(tmp) / "files",
                dict(project=pid, commit=commit, fingerprint=fp, mode="full"),
                project["config"],
            )
            return dict(message="Checkpoint saved.")
    if action == "restore":
        folder = ci.ROOT / "checkpoints" / ci.identifier(args["snapshot"])
        target = ci.ROOT / "exports" / uuid.uuid4().hex
        restore_source(folder, pid, target)
        return dict(message=str(target))
    if action in ("replay", "test-checkpoint"):
        if action == "replay":
            ci.check(r.get("replay") and r.get("cleaned"), "Run has no retained replay.")
            folder = ci.ROOT / "runs" / r["id"] / "replay"
        else:
            folder = ci.ROOT / "checkpoints" / ci.identifier(args["snapshot"])
        data = ci.load(folder / "plan.json")
        ci.check(data and data["project"] == pid, "Choose a saved snapshot.")
        return launch(Replay, project, ci.validate(data["config"]), data["mode"], original=folder)
    raise ci.Issue("Unknown Kiln action.")

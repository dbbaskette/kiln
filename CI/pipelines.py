"""Repository-backed pipelines. Discovery reads manifests, never runs project code."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess as sp
import tempfile

import kiln_ci as ci
import services

FILE = ".kiln-ci.yml"
LOCAL = ("base", "linuxBase")
LIMIT = 65536


def contents(path, limit=LIMIT):
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as stream:
        ci.check(stat.S_ISREG(os.fstat(stream.fileno()).st_mode), f"Use a regular {path.name} file.")
        data = stream.read(limit + 1)
        ci.check(len(data) <= limit, f"{path.name} exceeds {limit // 1024} KiB.")
        return data


def revision(path, saved):
    digest = hashlib.sha256(json.dumps(saved, sort_keys=True).encode())
    if path:
        digest.update(path.name.encode())
        digest.update(contents(path))
    return digest.hexdigest()


def effective(saved):
    """Resolve afresh for every consumer, including runs started outside the GUI."""
    repo = Path(saved["path"])
    ci.check(repo.resolve() == repo and repo.is_dir(), "Project moved. Register it again.")
    path = ci.pipeline_file(repo)
    if saved.get("pipelineFile") == FILE:
        ci.check(path and path.name == FILE, f"Restore {FILE} or generate a new pipeline.")
    if path:
        config = ci.read_pipeline(path)
        local = saved.get("machine", saved.get("config", {}))
        config.update({k: local[k] for k in LOCAL if k in local})
    else:
        ci.check(not saved.get("pipelineFile"), "Restore the pipeline file or generate a new pipeline.")
        config = saved["config"]
    return dict(saved, config=config, text=json.dumps(config, indent=2, ensure_ascii=False),
                pipelineFile=path.name if path else None)


def registration(project):
    if project.get("pipelineFile"):
        return {k: project[k] for k in ("id", "path", "name", "pipelineFile", "machine") if k in project}
    return {k: v for k, v in project.items() if k != "registration"}


def discovered(repo):
    path = ci.pipeline_file(repo)
    project = ci.project_for(repo, ci.read_pipeline(path) if path else ci.detect(repo))
    if path:
        project["pipelineFile"] = path.name
    return project


def status(saved):
    try:
        return effective(saved)
    except (ci.Issue, OSError, ValueError, TypeError, AttributeError, sp.SubprocessError) as exc:
        # Keep other repositories, run history and removal accessible.
        return dict(saved, config={}, text="{}", pipelineError=str(exc))


def draft(repo, generate=False):
    repo = ci.project_root(repo)
    saved = ci.load(ci.project_file(ci.project_id(repo)))
    path = ci.pipeline_file(repo)
    token = revision(path, saved)
    notes = []
    generated = generate or (not saved and not path)
    if generated:
        if path:
            ci.read_pipeline(path)  # Never replace an invalid override with inferred commands.
        config, notes = suggest(repo)
        if saved:
            local = saved.get("machine", saved.get("config", {}))
            config.update({k: local[k] for k in LOCAL if k in local})
    elif saved:
        config = effective(saved)["config"]
    else:
        config = ci.read_pipeline(path)
    ci.check(token == revision(ci.pipeline_file(repo), saved), "Pipeline changed. Reopen the editor.")
    return dict(id=ci.project_id(repo), path=str(repo), name=repo.name, text=json.dumps(config, indent=2),
                revision=token, pipelineFile=path.name if path else None, generated=generated, notes=notes,
                hasLocalPlan=bool(saved and "config" in saved), kafkaEnvironment=services.CATALOG["kafka"]["environment"],
                servicePresets=[dict(preset=preset, name=name, **services.ci_services([preset])[name])
                                for preset, (name, _) in services.CI_PRESETS.items()])


def yaml_bytes(config):
    result = sp.run(["/usr/bin/ruby", "--disable=gems", "-ryaml", "-rjson", "-e",
                     "print YAML.dump(JSON.parse(STDIN.read))"],
                    input=json.dumps(config), text=True, capture_output=True, timeout=5,
                    env={"PATH": "/usr/bin:/bin"})
    data = result.stdout.encode()
    ci.check(result.returncode == 0 and len(data) <= LIMIT and ci.parse(result.stdout) == config,
             "Cannot save as plain YAML within 64 KiB. Check the pipeline.")
    return data


def changes(repo, token, request):
    """Compare the exact local file with what save would write, without changing it."""
    import difflib
    repo = ci.project_root(repo)
    path = ci.pipeline_file(repo)
    saved = ci.load(ci.project_file(ci.project_id(repo)))
    ci.check(token == revision(path, saved), "Pipeline changed. Reopen the editor before saving.")
    config = {k: v for k, v in ci.validate(request).items() if k not in LOCAL}
    if path:
        before = contents(path).decode()
        if path.name == FILE and ci.read_pipeline(path) == config:
            return dict(diff="No repository changes. Machine settings stay on this Mac.")
    else:
        before = yaml_bytes({k: v for k, v in (saved or {}).get("config", {}).items() if k not in LOCAL}).decode()
    after = yaml_bytes(config).decode()
    lines = difflib.unified_diff(before.splitlines(), after.splitlines(), lineterm="",
                                 fromfile=path.name if path else "Local checks", tofile=FILE)
    return dict(diff="\n".join(lines) or "No changes to the checks.")


def save(repo, token, request):
    repo = ci.project_root(repo)
    config = dict(ci.validate(request))
    machine = {key: config.pop(key) for key in LOCAL if key in config}
    target = repo / FILE
    record = ci.project_file(ci.project_id(repo))
    record.parent.mkdir(parents=True, exist_ok=True)
    with (record.parent / (record.stem + ".lock")).open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        saved = ci.load(record)
        path = ci.pipeline_file(repo)
        ci.check(token == revision(path, saved), "Pipeline changed. Reopen the editor before saving.")
        current = ci.read_pipeline(path) if path else None
        if path != target or current != config:
            data = yaml_bytes(config)
            with tempfile.NamedTemporaryFile(dir=repo, delete=False) as output:
                temp = Path(output.name)
                try:
                    output.write(data)
                    output.flush()
                    os.fsync(output.fileno())
                    ci.check(token == revision(ci.pipeline_file(repo), ci.load(record)),
                             "Pipeline changed. Reopen the editor before saving.")
                    if path == target:
                        temp.chmod(target.lstat().st_mode & 0o777)
                        temp.replace(target)
                    else:
                        os.link(temp, target)
                finally:
                    temp.unlink(missing_ok=True)
        project = dict(ci.project_for(repo, dict(config, **machine)), pipelineFile=FILE, machine=machine)
        ci.write(record, registration(project))
        return project


def manifest(repo, name):
    file = repo / name
    if file.is_symlink() or file.parent.resolve() != file.parent or not file.is_file():
        return ""
    return contents(file, 1024 * 1024).decode(errors="replace")


DEPENDENCIES = {
    "pgvector": r"pgvector|vector.postgres",
    "postgres": r"postgres(?:ql)?|psycopg\w*|asyncpg|pg|pgx|lib/pq",
    "valkey": r"valkey(?:-py)?",
    "redis": r"redis|ioredis|jedis|lettuce-core",
    "kafka": r"kafka(?:js)?|kafkajs|rdkafka|sarama",
    "mysql": r"mysql2?|pymysql",
    "mariadb": r"mariadb",
    "mongodb": r"mongo(?:db)?|mongoose|pymongo",
    "rabbitmq": r"rabbitmq|amqplib|amqp|pika",
    "nats": r"nats",
    "memcached": r"memcached|pymemcache",
}


def suggest(repo):
    files = {n: manifest(repo, n) for n in (
        "pom.xml", "build.gradle", "build.gradle.kts", "requirements.txt", "requirements-dev.txt",
        "pyproject.toml", "setup.py", "go.mod", "Cargo.toml", "Package.swift", "compose.yaml",
        "compose.yml", "docker-compose.yml", "docker-compose.yaml", "src/test/resources/application.properties",
        "src/test/resources/application.yml", "src/test/resources/application.yaml")}
    package = json.loads(manifest(repo, "package.json") or "{}")
    npm = "npm ci" if (repo / "package-lock.json").is_file() else "npm install"
    scripts = package.get("scripts", {})
    deps = [*package.get("dependencies", {}), *package.get("devDependencies", {})]
    evidence = "\n".join([*files.values(), *deps]).lower()
    found = [name for name, pattern in DEPENDENCIES.items()
             if re.search(r"(?<![a-z0-9])(?:" + pattern + r")(?![a-z0-9])", evidence)]
    if "pgvector" in found and "postgres" in found:
        found.remove("postgres")
    notes = []
    if len(found) > 4:
        notes.append("Review the four-service limit. Also detected " + ", ".join(found[4:]) + ".")
    presets = found[:4]
    support = services.ci_services(presets)
    if presets:
        notes.append("Check service versions and connection variables for " + ", ".join(presets) + ".")
    try:
        steps = ci.infer(repo)["steps"]
    except ci.Issue as exc:
        if not str(exc).startswith("No tests"):
            raise
        steps = []
    if manifest(repo, "scripts/ci/linux-guest.sh"):
        steps.append(dict(name="Linux guest checks", platform="linux-vm",
                          guest="scripts/ci/linux-guest.sh", when="full"))
    if files["build.gradle"] or files["build.gradle.kts"]:
        if not (repo / "gradlew").is_file():
            steps.append(dict(name="Gradle tests", image="gradle:8-jdk21", run="gradle test"))
    quick, full, release = [], [], []
    def add(lane, name, image, command, platform="arm64"):
        step = dict(name=name, platform=platform, run=command, services=False)
        if image:
            step["image"] = image
        lane.append(step)

    if scripts.get("lint"):
        add(quick, "Node lint", "node:22-bookworm", npm + " && npm run lint")
    if scripts.get("build"):
        add(release, "Node build", "node:22-bookworm", npm + " && npm run build")
    for step in steps:
        name, image = step["name"], step.get("image")
        if name == "Maven tests":
            add(quick, "Maven compile", image, "mvn -B test-compile")
            add(release, "Maven package", image, "mvn -B -DskipTests package")
        elif name == "Gradle tests":
            add(quick, "Gradle compile", image, step["run"].replace(" test", " testClasses"))
            add(release, "Gradle assemble", image, step["run"].replace(" test", " assemble"))
        elif name == "Go tests":
            add(quick, "Go vet", image, "go vet ./...")
            add(release, "Go build", image, "go build ./...")
        elif name == "Rust tests":
            add(quick, "Cargo check", image, "cargo check --locked")
            add(release, "Rust release build", image, "cargo build --locked --release")
        elif name == "Mac verification" and not step.get("guest"):
            add(quick, "Swift build", None, "swift build", "macos")
            add(release, "Swift release build", None, "swift build -c release", "macos")
        elif name == "Python tests":
            add(quick, "Python syntax", image, "python -m compileall -q .")
            if files["pyproject.toml"] or files["setup.py"]:
                add(release, "Python wheel", image, "python -m pip wheel --no-deps -w dist .")
        elif name == "Node tests" and not scripts.get("lint") and (support or scripts.get("build")):
            add(quick, "Node dependencies", image, npm + " --ignore-scripts")
        if name in ("Gradle tests", "Maven tests") and "spring" in evidence:
            exports = []
            if "postgres" in support:
                exports += ['export SPRING_DATASOURCE_URL="jdbc:postgresql://$PGHOST:$PGPORT/$PGDATABASE"',
                            'export SPRING_DATASOURCE_USERNAME="$PGUSER" SPRING_DATASOURCE_PASSWORD="$PGPASSWORD"']
            if "redis" in support:
                exports.append('export SPRING_DATA_REDIS_HOST="$REDIS_HOST" SPRING_DATA_REDIS_PORT="$REDIS_PORT" SPRING_DATA_REDIS_PASSWORD="$REDIS_PASSWORD"')
            if "kafka" in support:
                exports.append('export SPRING_KAFKA_BOOTSTRAP_SERVERS="$KAFKA_HOST:$KAFKA_PORT"')
            step["run"] = "\n".join(exports + [step["run"]])
        if support or quick or step.get("when") == "full":
            full.append(step)
        else:
            quick.append(step)
    if "kafka" in support and any(s.get("platform") in ci.VM_PLATFORMS for s in full):
        notes.append("Kafka uses private container DNS. VM checks have services off. Review their requirements.")
        for step in full:
            if step.get("platform") in ci.VM_PLATFORMS:
                step["services"] = False
    if not quick and not full:
        if release:
            add(quick, "Node dependencies", "node:22-bookworm", npm + " --ignore-scripts")
        else:
            notes.append("No tests detected. Enter a test command to save.")
            quick.append(dict(name="Your first test", image="alpine:3.22", run=""))
    result = []
    for when, lane in zip(ci.SLOTS, (quick, full, release)):
        for step in lane:
            result.append(dict(step, when=when))
    return dict(steps=result, services=support, cache=True, security="report"), notes

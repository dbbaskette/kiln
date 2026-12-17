"""Compile Compose or a Kiln environment into a bounded, inspectable guest plan."""

import hashlib
import json
from pathlib import Path
import re
import shlex
import kiln_ci as ci

FILES = (
    "compose.yaml",
    "compose.yml",
    "docker-compose.yaml",
    "docker-compose.yml",
    "kiln-kit.yaml",
    ".kiln.yml",
    ".tart-studio.yml",
)
NAME = r"[a-zA-Z0-9][a-zA-Z0-9_.-]{0,62}"
VAR = r"[A-Za-z_][A-Za-z_0-9]*"


def label(value):
    ci.check(
        isinstance(value, str)
        and re.fullmatch(NAME, value)
        and value.lower() != "localhost",
        "Invalid service or volume name.",
    )
    return value


def text(path):
    ci.check(
        path.is_file() and path.resolve() == path and path.stat().st_size <= 65536,
        "Expected a local file up to 64 KiB.",
    )
    return path.read_text()


def directory(root, relative):
    ci.check(
        isinstance(relative, str)
        and not Path(relative).is_absolute()
        and ".." not in Path(relative).parts,
        "Use a project-relative directory, without parent traversal.",
    )
    path = root / relative
    ci.check(
        path.resolve() == path
        and path.is_dir()
        and ".git" not in path.parts
        and ":" not in relative,
        "Mount an existing, non-linked project directory.",
    )
    return path


def seconds(value):
    match = re.fullmatch(r"(\d+)([smh])", str(value))
    ci.check(match, "Use a duration like 5s, 30m or 1h.")
    return ci.number(int(match[1]) * {"s": 1, "m": 60, "h": 3600}[match[2]], 1, 86400)


def memory(value):
    match = re.fullmatch(r"(\d+)([mg])(?:ib|b)?", str(value).lower())
    ci.check(match, "Use a memory limit like 512m or 2g.")
    return ci.number(int(match[1]) * (1024 if match[2] == "g" else 1), 256, 32768)


def dotenv(path):
    result = {}
    for line in text(path).splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        key, sep, value = line.partition("=")
        ci.check(sep and re.fullmatch(VAR, key), "Use plain NAME=value lines.")
        if value[:1] in ("'", '"') and value.endswith(value[0]):
            value = value[1:-1]
        result[key] = value
    return result


def expand(value, env):
    if isinstance(value, list):
        return [expand(v, env) for v in value]
    if isinstance(value, dict):
        return {k: expand(v, env) for k, v in value.items()}
    if not isinstance(value, str):
        return value

    def replace(m):
        if m[0] == "$$":
            return "$"
        key = m[1] or m[4]
        if key in env and (env[key] or m[2] != ":-"):
            return env[key]
        if m[2]:
            return m[3]
        raise ci.Issue("Set " + key + " in the project .env file.")

    return re.sub(
        r"\$\$|\$\{(" + VAR + r")(?:(:-|-)([^{}]*))?\}|\$(" + VAR + ")", replace, value
    )


def string_list(value):
    ci.check(
        isinstance(value, list)
        and all(isinstance(x, str) and "\0" not in x for x in value),
        "Use a string list.",
    )
    return value


def command(value):
    if value is None:
        return None
    return string_list(shlex.split(value) if isinstance(value, str) else value)


def port(value):
    if isinstance(value, dict):
        ci.keys(value, "target published host_ip protocol")
        ci.check(
            value.get("host_ip", "127.0.0.1") == "127.0.0.1"
            and value.get("protocol", "tcp") == "tcp",
            "Only Mac loopback TCP is supported.",
        )
        value = str(value.get("published", 0)) + ":" + str(value["target"])
    m = re.fullmatch(r"(?:127\.0\.0\.1:)?(?:(\d+):)?(\d+)(?:/tcp)?", str(value))
    ci.check(m, "Use a TCP mapping like 127.0.0.1:8080:80.")
    host = ci.number(int(m[1] or 0), 0, 65535)
    ci.check(host != 5001, "Mac port 5001 is reserved by Kiln.")
    return dict(host=host, guest=ci.number(int(m[2]), 1, 65535))


def volume(root, raw, volumes, vm=False):
    if isinstance(raw, dict):
        ci.keys(raw, "type source target read_only")
        source, target = raw["source"], raw["target"]
        ro = raw.get("read_only", False)
        ci.check(
            type(ro) is bool and raw.get("type") in ("bind", "volume"), "Invalid mount."
        )
        ci.check(
            (source in volumes) == (raw["type"] == "volume"),
            "Declare the named volume or specify a relative bind.",
        )
    else:
        parts = ci.string(raw).split(":")
        ci.check(
            len(parts) in (2, 3) and (len(parts) == 2 or parts[2] in ("ro", "rw")),
            "Use source:target[:ro].",
        )
        source, target = parts[:2]
        ro = parts[-1] == "ro"
    named = source in volumes and not vm
    if not named:
        ci.check(
            source == "." or source.startswith("./"),
            "Declare the volume or use a ./relative bind.",
        )
        directory(root, source)
    if vm:
        label(target)
        ci.check(target.lower() not in ("kilnstack","kilnskills"), "KilnStack and KilnSkills are reserved shares.")
    else:
        ci.check(
            target.startswith("/")
            and target != "/"
            and ".." not in target.split("/")
            and target.split("/")[1] not in ("sys", "proc", "dev"),
            "Use an absolute Linux mount destination.",
        )
    return dict(source=source, target=target, readOnly=ro, named=named)


def dependencies(value):
    if isinstance(value, list):
        return {label(k): "service_started" for k in value}
    ci.check(isinstance(value, dict), "Invalid dependencies.")
    result = {}
    for name, item in value.items():
        ci.keys(item, "condition")
        ci.check(
            item.get("condition")
            in ("service_started", "service_healthy", "service_completed_successfully"),
            "Invalid dependency condition.",
        )
        result[label(name)] = item["condition"]
    return result


def health(raw):
    if not raw:
        return None
    ci.keys(raw, "test interval timeout retries start_period")
    test = raw["test"]
    if isinstance(test, str):
        test = ["CMD-SHELL", test]
    args = string_list(test)
    ci.check(
        len(args) > 1
        and (args[0] == "CMD" or (args[0] == "CMD-SHELL" and len(args) == 2)),
        "Specify CMD or CMD-SHELL healthcheck.",
    )
    return dict(
        test=args[1:] if args[0] == "CMD" else ["/bin/sh", "-c", args[1]],
        interval=seconds(raw.get("interval", "5s")),
        timeout=min(30, seconds(raw.get("timeout", "5s"))),
        retries=ci.number(raw.get("retries", 3), 1, 100),
        grace=seconds(raw["start_period"]) if "start_period" in raw else 0,
    )


def compile_plan(root, filename="", profiles=(), source=None, branch=""):
    filename = filename or next((f for f in FILES if (root / f).is_file()), "")
    ci.check(
        filename in FILES
        or re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*\.ya?ml", filename),
        "Choose a Compose YAML file in the project root.",
    )
    raw = source if source is not None else text(root / filename)
    doc = ci.parse(raw)
    if filename in FILES[-2:]:
        # Preserve the original app gateway, data tools and private relay semantics.
        import studio

        config, app_port, idle = studio.parse_environment(doc)
        steps = [
            dict(
                name=name,
                kind="container",
                image=s["image"],
                memory=s.get("memory", 512),
                depends=[],
                ports=[],
                mounts=[],
            )
            for name, s in config["services"].items()
        ]
        app = config["steps"][0]
        steps.append(
            dict(
                name="application",
                kind="container",
                image=app["image"],
                secrets=app.get("secrets", {}),
                memory=app["memory"],
                depends=list(config["services"]),
                ports=[dict(host=0, guest=app_port)],
                mounts=[],
            )
        )
        return dict(
            file=filename,
            legacy=True,
            nodes=steps,
            memory=sum(n["memory"] + 128 for n in steps),
            timeout=idle * 60,
            profiles=[],
            volumes=[],
            config=config,
            port=app_port,
            branch=branch,
        )
    ci.check(isinstance(doc, dict), "Expected a Compose mapping.")
    variables = dotenv(root / ".env") if (root / ".env").exists() else {}
    doc = expand(doc, variables)
    ci.keys(doc, "services volumes secrets version name networks x-kiln")
    ci.check(
        doc.get("networks", {}) in ({}, {"default": {}}, {"default": None}),
        "Only the default private network is supported.",
    )
    kiln = doc.get("x-kiln", {})
    ci.keys(kiln, "machines lifecycle")
    life = kiln.get("lifecycle", {})
    ci.keys(life, "idleTimeout cleanup exitFrom")
    ci.check(
        life.get("cleanup", "automatic") == "automatic",
        "Stack guest disks are always disposable.",
    )
    volumes = doc.get("volumes", {})
    ci.check(
        isinstance(volumes, dict)
        and all(label(k) and v in (None, {}) for k, v in volumes.items()),
        "Only local named volumes are supported.",
    )
    secrets = doc.get("secrets", {})
    for key, value in secrets.items():
        label(key)
        ci.keys(value, "external name")
        ci.check(
            value.get("external") is True,
            "Use external secrets backed by Kiln Keychain grants.",
        )
    services = doc.get("services", {})
    machines = kiln.get("machines", {})
    ci.check(
        isinstance(services, dict)
        and isinstance(machines, dict)
        and not services.keys() & machines.keys(),
        "Use unique VM and service names.",
    )
    nodes = {}
    available = set()
    ports = set()
    for name, spec in {**services, **machines}.items():
        label(name)
        ci.check(isinstance(spec, dict), "Expected service settings for " + name)
        groups = string_list(spec.get("profiles", []))
        available.update(label(g) for g in groups)
        if groups and not set(groups).intersection(profiles):
            continue
        vm = name in machines
        needs = dependencies(spec.get("depends_on", []))
        n = dict(
            name=name,
            kind="vm" if vm else "container",
            depends=list(needs),
            needs=needs,
            mounts=[],
            ports=[],
            image="",
            environment={},
            secrets={},
            restart="no",
            health=None,
        )
        nodes[name] = n
        extra = spec if vm else spec.get("x-kiln", {})
        if isinstance(extra, dict) and "skills" in extra:
            import discovery
            requested = extra["skills"]
            ci.check(isinstance(requested,dict), "Use a profile name and stamp for skills.")
            ci.keys(requested,"profile stamp")
            p = discovery.profile(discovery.library(), discovery.checked(requested.get("profile")))
            ci.check(requested.get("stamp")==p["stamp"],"Skill profile changed. Review and refresh its pin.")
            n["skills"] = p
        if vm:
            ci.keys(spec, "base memory clone depends_on shares profiles cpus skills")
            base = ci.string(spec["base"])
            mode = spec.get("clone", "disposable")
            ci.check(
                mode in ("stacked", "disposable", "standalone"),
                "Use a standalone or stacked clone.",
            )
            if mode == "stacked":
                ci.check(
                    re.fullmatch(
                        r"[a-zA-Z0-9._:-]+/[a-zA-Z0-9._/-]+@sha256:[0-9a-f]{64}", base
                    )
                    and not base.startswith("-"),
                    "Stacked clones need a pinned OCI base. Publish your local VM first or choose disposable.",
                )
            else:
                label(base)
            n.update(
                image=base,
                clone=mode,
                memory=ci.number(spec.get("memory", 4096), 1024, 65536),
                cpus=ci.number(spec.get("cpus", 2), 1, 16),
                mounts=[volume(root, v, {}, True) for v in spec.get("shares", [])],
            )
            continue
        ci.keys(
            spec,
            "networks image command entrypoint working_dir environment env_file ports expose volumes depends_on profiles healthcheck restart mem_limit cpus platform secrets x-kiln build",
        )
        ci.check(
            spec.get("networks", ["default"])
            in (["default"], {"default": None}, {"default": {}}),
            "Only the default network is supported.",
        )
        extra = spec.get("x-kiln", {})
        ci.keys(extra, "packages mcp secrets skills")
        build = spec.get("build")
        if build is not None:
            if isinstance(build, str):
                build = {"context": build}
            ci.keys(build, "context dockerfile args target")
            import build_profiles

            args = build.get("args", [])
            if isinstance(args, dict):
                ci.check(
                    all(v is not None for v in args.values()),
                    "Specify build arguments explicitly.",
                )
                args = [str(k) + "=" + str(v) for k, v in args.items()]
            build_profiles.pairs(args)
            if "target" in build:
                label(build["target"])
            ctx = directory(root, build.get("context", "."))
            dockerfile = build.get("dockerfile", "Dockerfile")
            label(dockerfile)
            text(ctx / dockerfile)
            build = dict(
                context=build.get("context", "."),
                dockerfile=dockerfile,
                args=args,
                target=build.get("target", ""),
                checksum=hashlib.sha256(text(ctx / dockerfile).encode()).hexdigest(),
            )
        image = ci.string(
            spec.get("image", "kiln-local/" + name.lower() + ":build" if build else "")
        )
        ci.check(
            re.fullmatch("[A-Za-z0-9][A-Za-z0-9:/@_.-]{0,253}", image)
            and not image.startswith("localhost/tart-internal/"),
            "Invalid image.",
        )
        env = {}
        files = spec.get("env_file", [])
        for f in [files] if isinstance(files, str) else string_list(files):
            ci.check(
                not Path(f).is_absolute() and ".." not in Path(f).parts,
                "Use project env files.",
            )
            env.update(dotenv(root / f))
        values = spec.get("environment", {})
        if isinstance(values, list):
            values = {
                v.partition("=")[0]: v.partition("=")[2] if "=" in v else None
                for v in string_list(values)
            }
        for key, v in values.items():
            ci.check(
                re.fullmatch(VAR, key) and (v is not None or key in variables),
                "Invalid environment field or missing .env value.",
            )
            env[key] = (
                variables[key]
                if v is None
                else str(v).lower()
                if isinstance(v, bool)
                else str(v)
            )
        bindings = dict(extra.get("secrets", {}))
        for secret in string_list(spec.get("secrets", [])):
            ci.check(secret in secrets, "Declare the external secret.")
            bindings[secret] = dict(
                ref=secrets[secret].get("name", secret), delivery="file"
            )
        for binding in ci.secret_bindings(dict(secrets=bindings)):
            key = binding["key"]
            ci.check(
                key not in env and key + "_FILE" not in env,
                "Secret conflicts with an environment field.",
            )
        arch = spec.get("platform", "linux/arm64")
        ci.check(
            arch in ("linux/arm64", "linux/amd64"), "Choose linux/arm64 or linux/amd64."
        )
        restart = spec.get("restart", "no")
        if restart is False:
            restart = "no"
        ci.check(
            restart in ("no", "on-failure", "always", "unless-stopped"),
            "Unsupported restart policy.",
        )
        for key in ("ports", "volumes", "expose"):
            ci.check(isinstance(spec.get(key, []), list), key + " must be a list.")
        folders = [volume(root, v, volumes) for v in spec.get("volumes", [])]
        bindings_ports = [port(p) for p in spec.get("ports", [])]
        ci.check(
            len(folders) == len({m["target"] for m in folders}),
            "Duplicate mount destination.",
        )
        ci.check(
            len(bindings_ports) <= 32 and len(spec.get("expose", [])) <= 32,
            "Too many ports.",
        )
        ci.check(
            len({p["guest"] for p in bindings_ports}) == len(bindings_ports),
            "Publish each guest port only once per service.",
        )
        for mapping in bindings_ports:
            if branch:
                mapping["host"] = 0
            number = mapping["host"]
            ci.check(not number or number not in ports, "Duplicate Mac port.")
            ports.add(number)
        cwd = spec.get("working_dir")
        ci.check(
            not cwd or (isinstance(cwd, str) and cwd.startswith("/")),
            "Use an absolute working directory.",
        )
        ci.check(
            all(type(extra.get(k, False)) is bool for k in ("packages", "mcp"))
            and not (bindings and extra.get("packages")),
            "Check package sharing and secret settings.",
        )
        n.update(
            image=image,
            platform=arch.split("/")[1],
            automatic="platform" not in spec and not build,
            memory=memory(spec.get("mem_limit", "512m")),
            cpus=ci.number(spec.get("cpus", 1), 1, 16),
            environment=env,
            mounts=folders,
            ports=bindings_ports,
            expose=[
                ci.number(int(str(port).removesuffix("/tcp")), 1, 65535)
                for port in spec.get("expose", [])
            ],
            restart=restart,
            health=health(spec.get("healthcheck")),
            command=command(spec.get("command")),
            entrypoint=command(spec.get("entrypoint")),
            workdir=cwd,
            build=build,
            secrets=bindings,
            packages=extra.get("packages", False),
            mcp=extra.get("mcp", False),
        )
    ci.check(
        set(profiles) <= available,
        "Unknown profile. Available: " + ", ".join(sorted(available)),
    )
    ci.check(
        0 < len(nodes) <= 24,
        "Select between one and 24 workloads. Available profiles: "
        + ", ".join(sorted(available)),
    )
    ci.check(
        len({k.lower() for k in nodes}) == len(nodes),
        "Names must be unique ignoring case.",
    )
    job = life.get("exitFrom")
    if job is not None:
        ci.check(
            job in nodes and nodes[job]["kind"] == "container",
            "Choose an enabled container for exitFrom.",
        )
    ordered = []
    while nodes:
        ready = [k for k, n in nodes.items() if not nodes.keys() & set(n["depends"])]
        ci.check(ready, "Circular stack dependencies.")
        for key in ready:
            n = nodes.pop(key)
            for dep, condition in n["needs"].items():
                other = next((o for o in ordered if o["name"] == dep), None)
                ci.check(other, "Missing or disabled dependency: " + dep)
                ci.check(
                    condition != "service_healthy" or other["health"],
                    "Define a healthcheck for " + dep,
                )
                ci.check(
                    condition != "service_completed_successfully"
                    or other["kind"] == "container",
                    "Jobs require a container.",
                )
            ordered.append(n)
    return dict(
        file=filename,
        legacy=False,
        exitFrom=job,
        nodes=ordered,
        profiles=sorted(available),
        volumes=sorted(volumes),
        branch=branch,
        memory=sum(
            n["memory"] + (128 if n["kind"] == "container" else 0) for n in ordered
        ),
        timeout=seconds(life.get("idleTimeout", "30m")),
    )


def public(plan):
    fields = (
        "name",
        "kind",
        "image",
        "memory",
        "depends",
        "ports",
        "expose",
        "mounts",
        "platform",
        "packages",
        "skills",
        "mcp",
        "clone",
        "restart",
        "cpus",
        "automatic",
    )
    nodes = [
        dict(
            {k: n[k] for k in fields if k in n},
            build=(
                {k: n["build"][k] for k in ("context", "dockerfile", "target")}
                if n.get("build")
                else None
            ),
            secretNames=[b["reference"] for b in ci.secret_bindings(n)],
            checks=bool(n.get("health")),
            buildRequired=bool(n.get("build")),
        )
        for n in plan["nodes"]
    ]
    return dict(
        {k: v for k, v in plan.items() if k not in ("nodes", "config")},
        nodes=nodes,
        digest=hashlib.sha256(json.dumps(plan, sort_keys=True).encode()).hexdigest(),
    )

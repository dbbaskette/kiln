"""Portable project build settings. No side effects are authorized by discovery."""

import argparse
import fcntl
import hashlib
import heapq
import json
import os
from pathlib import Path
import re
import shlex
import subprocess as sp
import tempfile
from urllib.parse import urlsplit

import kiln_ci as ci
import buildpacks as cnb

FILE = "kiln.build.yaml"
DEFAULT = dict(
    method="dockerfile",
    builder="paketo",
    buildpacks=[],
    runImage="",
    previous="",
    arch="arm64",
    base="Docker Buildx",
    file="Dockerfile",
    service="",
    recipe="",
    inputs=[],
    arguments=[],
    environment=[],
    secrets=[],
    cpus=4,
    memory=8192,
    disk=0,
    cache="isolated",
    scan=False,
    timeout=3600,
)
METHODS = ("buildpacks", "rebase", "dockerfile", "compose", "script", "bash")
CACHE = ("isolated", "fresh", "reuse")
NAME = r"[A-Za-z0-9][A-Za-z0-9_.-]{0,63}"
TAG = r"[a-z0-9]+(?:[._/-][a-z0-9]+)*:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}"
COMPOSE = ("compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml")
SENSITIVE = re.compile(
    "(?i)password|passwd|secret|token|api_?key|private_?key|credential|access_?key|database_url"
)


def entry(name):
    ci.check(
        re.fullmatch(NAME, ci.string(name)),
        "Use a short profile or service name without spaces.",
    )
    return name


def pairs(values):
    ci.check(
        isinstance(values, list) and len(values) <= 64,
        "Supply up to 64 NAME=value lines.",
    )
    result = {}
    for item in values:
        k, sep, v = ci.string(item).partition("=")
        ci.check(
            sep
            and re.fullmatch("[a-zA-Z_][a-zA-Z0-9_]{0,95}", k)
            and k not in result
            and "\n" not in v
            and "\r" not in v
            and len(v) <= 4096,
            "Use unique NAME=value lines.",
        )
        ci.check(
            not SENSITIVE.search(k), "Use Keychain references for sensitive values."
        )
        result[k] = v
    return result


def settings(data):
    ci.keys(data, "tag " + " ".join(DEFAULT))
    p = dict(DEFAULT, **data)
    tag = ci.string(p.get("tag"))
    ci.check(
        len(tag) <= 195 and re.fullmatch(TAG, tag), "Specify an explicit image:tag."
    )
    ci.check(
        p["arch"] in ("arm64", "amd64", "both") and p["method"] in METHODS,
        "Choose a supported platform and method.",
    )
    ci.check(
        p["cache"] in CACHE and type(p["scan"]) is bool,
        "Check cache and scan settings.",
    )
    ci.check(
        re.fullmatch("[a-zA-Z0-9][a-zA-Z0-9._ -]{0,90}", ci.string(p["base"]))
        and not p["base"].endswith((" ", ".")),
        "Invalid builder name.",
    )
    for key, lo, hi in [
        ("cpus", 1, 16),
        ("memory", 4096, 32768),
        ("disk", 0, 512),
        ("timeout", 10, 7200),
    ]:
        ci.number(p[key], lo, hi)
    for key in ("file", "recipe", "service"):
        ci.check(
            isinstance(p[key], str) and "\0" not in p[key],
            "Expected text in build settings.",
        )
    if p["method"] in ("buildpacks", "rebase"):
        ci.check(not p["recipe"], "Buildpacks do not use a recipe.")
        p["file"] = ""
    elif p["method"] == "bash":
        ci.string(p["recipe"])
    else:
        ci.relative(p["file"])
        ci.check(not p["recipe"], "Choose Bash recipe to include inline commands.")
    if p["method"] == "compose":
        entry(p["service"])
    ci.check(
        isinstance(p["inputs"], list) and len(p["inputs"]) <= 32,
        "Use a list of up to 32 ignored files.",
    )
    for name in p["inputs"]:
        ci.relative(name)
    ci.check(len(set(p["inputs"])) == len(p["inputs"]), "Duplicate private file.")
    args = pairs(p["arguments"])
    env = pairs(p["environment"])
    for key in env:
        ci.check(
            not key.startswith(
                ("KILN_", "DOCKER_", "COMPOSE_", "BASH_", "LD_", "BUILDKIT_")
            )
            and key not in ("PATH", "HOME", "SHELL", "ENV", "IFS", "SHELLOPTS"),
            "Reserved build environment name.",
        )
    ci.check(
        isinstance(p["secrets"], list) and len(p["secrets"]) <= 16,
        "Use a list of Keychain bindings.",
    )
    refs = {}
    for binding in p["secrets"]:
        ci.keys(binding, "key reference file")
        key = ci.string(binding.get("key"))
        ci.check(
            binding.get("file", True) is True
            and key not in refs
            and key not in args
            and key not in env,
            "Use unique file bindings for build secrets.",
        )
        refs[key] = dict(ref=binding.get("reference"), delivery="file")
    p["secrets"] = ci.secret_bindings(dict(secrets=refs))
    if p["arch"] == "both":
        ci.check(
            p["method"] in ("buildpacks", "dockerfile", "compose"),
            "Choose Dockerfile, Compose or Buildpacks for dual builds.",
        )
    if p["method"] in ("buildpacks", "rebase"):
        cnb.validate(p)
    else:
        ci.check(
            p["builder"] == "paketo"
            and not (p["buildpacks"] or p["runImage"] or p["previous"]),
            "Clear Buildpacks settings for this method.",
        )
    if p["method"] in ("bash", "script"):
        ci.check(
            not args and p["cache"] == "isolated",
            "Custom scripts manage their own build arguments and cache. Use environment variables.",
        )
    if p["cache"] == "reuse":
        ci.check(
            p["method"] in ("dockerfile", "buildpacks")
            and not p["secrets"]
            and not p["inputs"],
            "Persistent cache requires Dockerfile or Buildpacks mode without secrets or private files.",
        )
    return p


def read(root):
    file = root / FILE
    if not os.path.lexists(file):
        return {}, "", ""
    ci.check(
        not file.is_symlink() and file.is_file() and file.stat().st_size <= 65536,
        "Choose a regular kiln.build.yaml up to 64 KiB.",
    )
    raw = file.read_bytes()
    data = ci.parse(raw.decode())
    ci.keys(data, "version default profiles")
    profiles = data.get("profiles")
    ci.check(
        data.get("version") == 1
        and isinstance(profiles, dict)
        and 1 <= len(profiles) <= 64,
        "Expected version 1 and 1–64 named profiles.",
    )
    default = entry(data.get("default", next(iter(profiles))))
    ci.check(default in profiles, "Missing default profile.")
    return (
        {entry(k): settings(v) for k, v in profiles.items()},
        default,
        hashlib.sha256(raw).hexdigest(),
    )


def guess(root):
    name = (
        re.sub("[^a-z0-9]+", "-", root.name.lower()).strip("-")[:80].rstrip("-")
        or "app"
    )
    p = dict(DEFAULT, tag=name + ":dev")
    if not (root / "Dockerfile").is_file():
        for file in COMPOSE:
            path = root / file
            if (
                path.is_file()
                and not path.is_symlink()
                and path.stat().st_size <= 65536
            ):
                p.update(method="compose", file=file)
                try:
                    services = ci.parse(path.read_text())["services"]
                    p["service"] = next(
                        k
                        for k, v in services.items()
                        if isinstance(k, str) and isinstance(v, dict) and "build" in v
                    )
                except (
                    ValueError,
                    KeyError,
                    AttributeError,
                    TypeError,
                    ci.Issue,
                    StopIteration,
                ):
                    pass
                if p["service"]:
                    break
        if not p["service"] and cnb.detect(root):
            p.update(method="buildpacks", file="")
    return p


def inspect(root):
    profiles, default, revision = read(root)
    return dict(
        profiles=profiles,
        default=default,
        revision=revision,
        suggested=guess(root),
        detection=cnb.detect(root),
        project=ci.project_id(root),
        path=str(root),
    )


def save(root, name, data, revision, make_default):
    # Serialize writers outside Git. A stale editor must never clobber another profile.
    name = entry(name)
    folder = ci.ROOT / "build-locks"
    folder.mkdir(parents=True, exist_ok=True)
    with (folder / ci.project_id(root)).open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        profiles, default, current = read(root)
        ci.check(
            current == revision,
            "Profiles changed on disk. Reopen the project before saving.",
        )
        config = settings(data)
        profiles[name] = config
        ci.check(len(profiles) <= 64, "At most 64 build profiles.")
        doc = dict(
            version=1,
            default=name if make_default or not default else default,
            profiles={
                k: {a: b for a, b in v.items() if a == "tag" or DEFAULT[a] != b}
                for k, v in profiles.items()
            },
        )
        raw = (json.dumps(doc, indent=2, ensure_ascii=False) + "\n").encode()
        ci.check(len(raw) <= 65536, "Profile file exceeds 64 KiB.")
        with tempfile.NamedTemporaryFile(dir=root, delete=False) as f:
            tmp = Path(f.name)
            try:
                f.write(raw)
                f.flush()
                if current:
                    ci.check(read(root)[2] == current, "Profile file changed.")
                    tmp.replace(root / FILE)
                else:
                    os.link(tmp, root / FILE)
            finally:
                tmp.unlink(missing_ok=True)
    return inspect(root)


def checkout(url, destination):
    parsed = urlsplit(url)
    ci.check(
        parsed.scheme == "https"
        and parsed.hostname
        and not parsed.username
        and not parsed.password
        and not parsed.query
        and not parsed.fragment
        and not any(c.isspace() for c in url)
        and "@" not in parsed.netloc,
        "Use a public HTTPS Git URL without credentials.",
    )
    dest = Path(destination).absolute()
    ci.check(
        dest.parent.is_dir() and not os.path.lexists(dest),
        "Choose a new checkout directory.",
    )
    env = dict(
        PATH="/usr/bin:/bin",
        GIT_CONFIG_NOSYSTEM="1",
        GIT_CONFIG_GLOBAL="/dev/null",
        GIT_TERMINAL_PROMPT="0",
        GIT_ALLOW_PROTOCOL="https",
    )
    result = sp.run(
        [*ci.GIT, "-c", "credential.helper=", "clone", "--depth=1", "--", url, dest],
        env=env,
        stdout=sp.DEVNULL,
        stderr=sp.DEVNULL,
        timeout=300,
    )
    ci.check(
        result.returncode == 0,
        "Git clone failed. For private repositories, choose an existing checkout.",
    )
    return dict(path=str(dest.resolve()))


def resolve(args, text):
    root = ci.project_root(args.path)
    profile = ""
    if args.spec_stdin:
        if args.profile:
            profile = entry(args.profile)
        p = json.loads(text)
        ci.check(isinstance(p, dict), "Expected build settings.")
    elif text.strip():
        ci.check(not args.profile and args.tag, "Use --tag with a piped Bash recipe.")
        p = dict(method="bash", recipe=text, arch="amd64")
    else:
        profiles, default, _ = read(root)
        profile = args.profile or default
        ci.check(not profile or profile in profiles, "Unknown build profile.")
        p = dict(profiles[profile] if profile else guess(root))
    for key in (
        "tag",
        "base",
        "arch",
        "method",
        "builder",
        "buildpacks",
        "previous",
        "runImage",
        "file",
        "service",
        "cpus",
        "memory",
        "disk",
        "cache",
        "scan",
        "timeout",
    ):
        value = getattr(args, key, None)
        if value is not None:
            p[key] = value
    for src, dst in [
        ("input", "inputs"),
        ("build_arg", "arguments"),
        ("env", "environment"),
    ]:
        if getattr(args, src):
            p[dst] = getattr(args, src)
    if args.secret:
        p["secrets"] = [
            dict(key=k, reference=v)
            for k, _, v in (s.partition("=") for s in args.secret)
        ]
    if p.get("method", DEFAULT["method"]) == "dockerfile" and not p.get("file"):
        p["file"] = "Dockerfile"
    p = settings(p)
    if p["disk"]:
        ci.check(
            re.fullmatch("[a-zA-Z0-9][a-zA-Z0-9._ -]{0,90}", p["base"]),
            "Invalid builder name.",
        )
        disk = (
            Path(os.environ.get("TART_HOME", ci.HOME / ".tart"))
            / "vms"
            / p["base"]
            / "disk.img"
        )
        ci.check(
            disk.is_file() and p["disk"] * 10**9 > disk.stat().st_size,
            "Choose a larger disk than the selected base or inherit its size.",
        )
    if not args.dry_run:
        ci.check(
            args.spec_stdin
            or not profile
            or args.allow_private
            or ((not p["inputs"] or args.input) and (not p["secrets"] or args.secret)),
            "Review the profile with --dry-run, then allow its inputs with --allow-private.",
        )
        ci.check(
            not args.push or args.yes, "Confirm the registry destination with --yes."
        )
    if args.push:
        ci.check(
            p["arch"] != "both",
            "Export a multi-platform OCI archive for publishing. Single-platform pushes would overwrite one another.",
        )
        ci.check(
            len(args.push) <= 255
            and re.fullmatch(
                r"(?:localhost:5001|127\.0\.0\.1:5001|[a-z0-9-]+(?:\.[a-z0-9-]+)+(?::[0-9]{1,5})?)/"
                + TAG,
                args.push,
            ),
            "Specify a registry host and repository:tag.",
        )
    if p["method"] not in ("bash", "buildpacks", "rebase"):
        file = root / p["file"]
        ci.check(
            file.is_file()
            and not file.is_symlink()
            and file.resolve() == file
            and os.fsencode(p["file"])
            in ci.git(root, "ls-files", "-z", "--cached").split(b"\0"),
            "Select a tracked Dockerfile, Compose file or build script.",
        )
    return argparse.Namespace(
        **p,
        path=str(root),
        profile=profile,
        input=p["inputs"],
        oci=args.oci,
        push=args.push,
        dry_run=args.dry_run,
    )


def command(p):
    if p.method in ("buildpacks", "rebase"):
        return cnb.recipe(p)
    quote = shlex.quote
    lines = ["export " + k + "=" + quote(v) for k, v in pairs(p.environment).items()]
    if p.method == "dockerfile":
        lines.insert(0, "kiln_cache=()")
        if p.cache == "reuse":
            lines.insert(
                1,
                "kiln_cache=(--builder kiln-cache --cache-to type=local,dest=/tmp/new-cache,mode=max); if [[ -f /tmp/old-cache/index.json ]]; then kiln_cache+=(--cache-from type=local,src=/tmp/old-cache); fi",
            )
    if p.method == "bash":
        lines.append(p.recipe)
    elif p.method == "script":
        lines.append("bash -- " + quote(p.file))
    else:
        flags = ["--no-cache", "--pull"] if p.cache == "fresh" else []
        for arg in p.arguments:
            flags.extend(["--build-arg", arg])
        if p.method == "dockerfile":
            for b in p.secrets:
                key = b["key"]
                flags.extend(
                    ["--secret", "id=" + key + ",src=/dev/shm/kiln-secrets/" + key]
                )
            lines.append(
                'docker buildx build --load --platform "$DOCKER_DEFAULT_PLATFORM" -t "$KILN_IMAGE" -f '
                + quote(p.file)
                + " "
                + shlex.join(flags)
                + ' "${kiln_cache[@]}" .'
            )
        else:
            override = dict(
                services={p.service: dict(image=p.tag, platform="linux/" + p.arch)}
            )
            lines += [
                "override=$(mktemp)",
                "printf '%s' " + quote(json.dumps(override)) + ' > "$override"',
                "docker compose -f "
                + quote(p.file)
                + ' -f "$override" build '
                + shlex.join(flags + [p.service]),
            ]
    return "\n".join(lines)


def clear_cache(path):
    project = ci.project_id(ci.project_root(path))
    folder = ci.ROOT / "cache" / "buildx" / project
    ci.ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    count = size = 0
    with (ci.ROOT / "queue.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ci.Issue("Wait for the active job to finish before clearing layers.")
        ci.check(
            folder.resolve() == ci.ROOT.resolve() / "cache" / "buildx" / project,
            "Cannot clear a linked cache folder.",
        )
        for layer in folder.glob("*.tar"):
            if (
                re.fullmatch(r"[0-9a-f]{64}\.tar", layer.name)
                and not layer.is_symlink()
                and layer.is_file()
            ):
                size += layer.stat().st_size
                layer.unlink()
                count += 1
    return dict(cleared=count, bytes=size)


def history(path, limit):
    pid = ci.project_id(Path(path)) if path else None
    return heapq.nlargest(
        ci.number(limit, 1, 500),
        (
            r
            for r in ci.history()
            if r.get("mode") == "build" and (not pid or r["project"] == pid)
        ),
        key=lambda r: r["started"],
    )

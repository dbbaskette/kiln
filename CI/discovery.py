"""On-demand skill discovery, immutable snapshots and explicit recipient grants."""

import contextlib
import base64
import difflib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess as sp
import tempfile
import urllib.request
import uuid

import kiln_ci as ci

HASH = r"[0-9a-f]{64}"
NAME = r"[a-z0-9][a-z0-9_-]{0,63}"
TARGET = r"(?:agent:(?:claude|codex):[a-f0-9]{32}|container:[A-F0-9-]{36}|vm:[0-9a-f]{64}|image:sha256:[a-f0-9]{64})"
LIMIT = 4 * 1024 * 1024
RULES = {
    "Network or downloads": r"\b(curl|wget|requests\.|fetch\(|https?://)",
    "Shell or subprocess": r"\b(bash|zsh|sh|subprocess|exec|eval)\b",
    "Sensitive data references": r"\b(authorization|password|api[_-]?key|access_token|\.ssh|keychain)\b",
    "Elevated or destructive operations": r"\b(sudo|chmod|chown|rm\s+-|rmtree|os\.remove)\b",
    "Agent configuration": r"(?m)^(?:allowed-tools|hooks|context|agent|model|disable-model-invocation):",
}
SOURCES = {"OpenAI": "openai/plugins", "Anthropic": "anthropics/skills"}


def root():
    return ci.ROOT / "skills"


def library():
    return ci.load(
        root() / "library.json", dict(revision="", skills=[], profiles=[], bindings={})
    )


@contextlib.contextmanager
def edit(args):
    root().mkdir(parents=True, exist_ok=True)
    with (root() / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        data = library()
        ci.check(
            args.get("revision") == data["revision"],
            "The library changed. Refresh before saving.",
        )
        yield data
        data["revision"] = uuid.uuid4().hex
        ci.write(root() / "library.json", data)


def checked(value, pattern=NAME):
    ci.check(
        isinstance(value, str) and re.fullmatch(pattern, value),
        "Invalid skill, profile or recipient identifier.",
    )
    return value


def component(value):
    return checked(value, r"[a-zA-Z0-9_+-][a-zA-Z0-9_.+ -]{0,120}")


def snapshot(folder):
    folder = Path(folder)
    ci.check(
        folder.is_absolute() and folder.resolve() == folder and folder.is_dir(),
        "Choose a real skill folder without links.",
    )
    files = {}
    remaining = LIMIT
    count = 0

    def fail(error):
        raise error

    for base, dirs, names in os.walk(folder, onerror=fail):
        count += len(dirs) + len(names)
        ci.check(
            count <= 160 and len(Path(base).relative_to(folder).parts) <= 8,
            "Use a smaller skill folder (160 entries, 8 levels).",
        )
        for part in dirs + names:
            path = Path(base) / part
            ci.check(not path.is_symlink(), "Links cannot be included in skills.")
            if part == ".DS_Store":
                continue
            component(part)
            if part in dirs:
                continue
            ci.check(
                not re.search(
                    r"(?i)(^id_rsa|^credentials\.|\.pem$|\.key$|\.p12$|\.env$|^auth\.json$)",
                    part,
                ),
                "Remove credential files from this skill.",
            )
            with os.fdopen(
                os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb"
            ) as stream:
                info = os.fstat(stream.fileno())
                ci.check(
                    stat.S_ISREG(info.st_mode) and info.st_nlink == 1,
                    "Only regular unlinked files are supported.",
                )
                value = stream.read(min(remaining, 1048576) + 1)
            remaining -= len(value)
            ci.check(
                remaining >= 0 and len(value) <= 1048576,
                "Limit skills to 4 MiB and individual files to 1 MiB.",
            )
            key = path.relative_to(folder).as_posix()
            ci.check(
                key.casefold() not in {k.casefold() for k in files},
                "Duplicate file names.",
            )
            files[key] = value
    return files


def digest(files):
    manifest = {
        name: hashlib.sha256(value).hexdigest() for name, value in files.items()
    }
    return hashlib.sha256(json.dumps(manifest, sort_keys=True).encode()).hexdigest()


def report(files, source, verified=False):
    raw = files.get("SKILL.md", b"")
    ci.check(
        0 < len(raw) <= 65536, "Choose a skill containing SKILL.md (up to 64 KiB)."
    )
    text = raw.decode().replace("\r\n", "\n")
    match = re.match(r"\A---\n(.*?)\n---(?:\n|$)", text, re.S)
    ci.check(match, "Missing SKILL.md front matter.")
    meta = ci.parse(match[1])
    ci.check(isinstance(meta, dict), "Invalid skill metadata.")
    name = checked(meta.get("name"))
    description = ci.string(meta.get("description"))[:1024]
    flags = set()
    scripts = []
    for path, body in files.items():
        if (
            path.startswith("scripts/")
            or body.startswith(b"#!")
            or path.endswith((".py", ".sh", ".js", ".ts", ".rb", ".pl"))
        ):
            scripts.append(path)
        try:
            content = body.decode()
        except UnicodeError:
            flags.add("Binary files")
            continue
        for rule, pattern in RULES.items():
            if re.search(pattern, content, re.I):
                flags.add(rule)
    if scripts:
        flags.add("Bundled scripts")
    return dict(
        id=digest(files),
        name=name,
        description=description,
        source=source,
        verified=verified,
        size=sum(map(len, files.values())),
        flags=sorted(flags),
        scripts=sorted(scripts),
        files=sorted(files),
        license=str(meta.get("license", "See source"))[:240],
    )


def store_files(folder, files):
    folder.mkdir(parents=True)
    for path, value in files.items():
        dest = folder / path
        dest.parent.mkdir(parents=True, exist_ok=True)
        with dest.open("xb") as stream:
            stream.write(value)
        dest.chmod(0o600)


def cached(key):
    files = snapshot(root() / "objects" / checked(key, HASH))
    ci.check(digest(files) == key, "Cached skill changed. Reimport it before use.")
    return files


def item(data, key):
    result = next((s for s in data["skills"] if s["id"] == key), None)
    ci.check(result, "Skill unavailable. Refresh the library.")
    return result


def profile(data, name):
    p = next((p for p in data["profiles"] if p["name"] == name), None)
    ci.check(p, "Unknown skill profile. Create it in Agents → Skill Library.")
    return p


def bound(targets):
    data = library()
    for target in targets:
        if (
            target.startswith("agent:")
            and not ci.project_file(target.split(":")[-1]).exists()
        ):
            continue
        if target in data["bindings"]:
            return profile(data, data["bindings"][target])
    return None


def materialize(p):
    directory = root() / "profiles" / checked(p["stamp"], HASH)
    ci.check(
        hashlib.sha256(json.dumps(p["members"], sort_keys=True).encode()).hexdigest()
        == p["stamp"],
        "Profile manifest changed.",
    )
    ci.check(
        directory.resolve() == directory and directory.is_dir(),
        "Missing skill profile.",
    )
    ci.check(
        sorted(x.name for x in directory.iterdir()) == sorted(p["members"]),
        "Unexpected profile contents.",
    )
    for name, key in p["members"].items():
        ci.check(
            digest(snapshot(directory / checked(name))) == key,
            "Skill profile contents changed. Rebuild the profile.",
        )
    return directory


def save_profile(data, args):
    name = checked(args["name"])
    keys = args["skills"]
    ci.check(isinstance(keys, list) and 1 <= len(keys) <= 12, "Choose 1–12 skills.")
    members = {item(data, key)["name"]: checked(key, HASH) for key in keys}
    ci.check(len(members) == len(keys), "Choose only one revision of each skill.")
    stamp = hashlib.sha256(json.dumps(members, sort_keys=True).encode()).hexdigest()
    p = dict(name=name, stamp=stamp, members=members)
    destination = root() / "profiles" / stamp
    if not destination.exists():
        destination.parent.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=root()) as tmp:
            pending = Path(tmp) / "profile"
            for skill, key in members.items():
                store_files(pending / skill, cached(key))
            pending.rename(destination)
    materialize(p)
    previous = next((old for old in data["profiles"] if old["name"] == name), None)
    if previous and previous != p:
        data["bindings"] = {k: v for k, v in data["bindings"].items() if v != name}
    data["profiles"] = [old for old in data["profiles"] if old["name"] != name] + [p]


def export_profile(p, destination):
    """Create an explicitly requested, standalone skill tree. Never merge with existing client settings."""
    ci.check(
        destination.is_absolute()
        and destination.parent.resolve() == destination.parent
        and destination.parent.is_dir()
        and not destination.exists()
        and not destination.is_symlink()
        and not destination.is_relative_to(ci.ROOT),
        "Choose an unused folder outside Kiln storage.",
    )
    src = materialize(p)
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        stage = Path(tmp) / "bundle"
        shutil.copytree(src, stage)
        stage.rename(destination)


def get(url, limit):
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": "Kiln-Discover",
            "Accept": "application/json" if "api.github.com" in url else "*/*",
        },
    )
    with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(
        req, timeout=16
    ) as stream:
        body = stream.read(limit + 1)
        ci.check(
            len(body) <= limit, "Source too large. Select a smaller skill locally."
        )
        return body


def github(repo, ref="HEAD"):
    ci.check(
        re.fullmatch(r"[A-Za-z0-9_-][\w.-]*/[A-Za-z0-9_-][\w.-]*", repo),
        "Enter public GitHub owner/repository.",
    )
    checked(ref, r"HEAD|[0-9a-f]{40}")
    tree = json.loads(
        get(
            "https://api.github.com/repos/"
            + repo
            + "/git/trees/"
            + ref
            + "?recursive=1",
            8 * 1024 * 1024,
        )
    )
    ci.check(not tree.get("truncated"), "Repository too large. Import a local folder.")
    return tree["tree"]


def browse(args):
    provider = args["provider"]
    if provider == "Kiln":
        return [
            dict(name="kiln", source="builtin:kiln", provider="Kiln"),
            dict(name="kiln-scan", source="builtin:kiln-scan", provider="Kiln"),
        ]
    if provider == "Local":
        result = []
        for client in (".agents", ".codex", ".claude"):
            base = ci.HOME / client / "skills"
            if base.is_dir():
                for directory in sorted(base.iterdir()):
                    if (directory / "SKILL.md").is_file():
                        result.append(
                            dict(
                                name=directory.name,
                                source=str(directory.resolve()),
                                provider=client,
                            )
                        )
        return list({item["source"]: item for item in result}.values())[:1000]
    if provider == "Chainguard":
        output = chain(["list", "--group", "public", "--recursive"])
        refs = re.findall(r"github\.com/[\w./-]+", output)
        return [
            dict(
                name=v.split("/")[-1],
                source="skills.cgr.dev/public/" + v + ":latest",
                provider=provider,
            )
            for v in sorted(set(refs))[:500]
        ]
    repo = SOURCES.get(provider, args.get("repo", ""))
    hits = []
    for row in github(repo):
        path = row["path"]
        if (path == "SKILL.md" or path.endswith("/SKILL.md")) and row[
            "mode"
        ] == "100644":
            folder = path.rpartition("/")[0]
            hits.append(
                dict(
                    name=folder.split("/")[-1] or repo,
                    provider=provider,
                    source="github:" + repo + "/" + folder,
                )
            )
    return hits[:2500]


def chain(args):
    binary = shutil.which("chainctl", path=ci.environment()["PATH"])
    ci.check(
        binary,
        "Install chainctl and sign in using chainctl auth login before browsing Chainguard.",
    )
    result = sp.run(
        [binary, "skills", *args],
        stdin=sp.DEVNULL,
        capture_output=True,
        timeout=90,
        env=ci.environment(),
    )
    ci.check(
        result.returncode == 0,
        "Chainguard request failed. Check your account, the reference and signature with chainctl.",
    )
    return result.stdout.decode()


def fetch(source):
    if source in ("builtin:kiln", "builtin:kiln-scan"):
        here = Path(__file__).parent
        file = here / ("SKILL.md" if source == "builtin:kiln" else "scan.md")
        if not file.is_file():
            file = here.parent / "skills" / source.split(":")[1] / "SKILL.md"
        return {"SKILL.md": file.read_bytes()}, source, False
    if source.startswith("skills.cgr.dev/public/"):
        ci.check(
            re.fullmatch(
                r"skills\.cgr\.dev/public/[\w./-]+(:[\w.-]+|@sha256:[a-f0-9]{64})",
                source,
            )
            and ".." not in source,
            "Use a tagged public Chainguard reference.",
        )
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp).resolve() / "verified"
            chain(["pull", "--verify", source, str(directory)])
            return snapshot(directory), source, True
    if source.startswith("github:"):
        parts = source[7:].split("/")
        repo = "/".join(parts[:2])
        prefix = "/".join(parts[2:]).strip("/")
        for part in prefix.split("/") if prefix else []:
            component(part)
        prefix = prefix + "/" if prefix else ""
        rows = [
            x
            for x in github(repo)
            if x["path"].startswith(prefix) and x["type"] != "tree"
        ]
        ci.check(
            0 < len(rows) <= 100
            and sum(x.get("size", LIMIT + 1) for x in rows) <= LIMIT,
            "Choose a smaller GitHub skill directory.",
        )
        files = {}
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp).resolve()
            for row in rows:
                ci.check(
                    row["mode"] in ["100644", "100755"] and row["size"] <= 1048576,
                    "Unsupported link, submodule or large file.",
                )
                key = row["path"][len(prefix) :]
                for part in key.split("/"):
                    component(part)
                sha = checked(row["sha"], r"[a-f0-9]{40}")
                obj = json.loads(
                    get(
                        "https://api.github.com/repos/" + repo + "/git/blobs/" + sha,
                        1500000,
                    )
                )
                body = base64.b64decode(obj["content"])
                ci.check(
                    hashlib.sha1(
                        b"blob " + str(len(body)).encode() + b"\0" + body
                    ).hexdigest()
                    == sha,
                    "GitHub blob mismatch.",
                )
                files[key] = body
            store_files(folder / "source", files)
            return snapshot(folder / "source"), source, False
    path = Path(source)
    ci.check(
        path.name not in ("CI", "skills") or (path / "SKILL.md").is_file(),
        "Select a single skill folder.",
    )
    return snapshot(path), source, False


def inspect(args):
    data = library()
    if args.get("id"):
        meta = item(data, args["id"])
        files = cached(meta["id"])
    elif args.get("reviewed") and args.get("source", "").startswith("github:"):
        key = checked(args["reviewed"], HASH)
        files = snapshot(root() / "review" / key)
        ci.check(digest(files) == key, "Review expired. Reopen the skill.")
        meta = report(files, args["source"])
    else:
        files, source, verified = fetch(ci.string(args["source"]))
        meta = report(files, source, verified)
        if source.startswith("github:"):
            # Bound transient storage. A new save still checks the live source.
            stage = root() / "review"
            stage.mkdir(parents=True, exist_ok=True)
            with (root() / "lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                for path in stage.iterdir():
                    if re.fullmatch(HASH, path.name):
                        shutil.rmtree(path)
                store_files(stage / meta["id"], files)
    name = args.get("file", "SKILL.md")
    ci.check(name in files, "Unknown skill file.")
    old = next(
        (
            s
            for s in reversed(data["skills"])
            if s["name"] == meta["name"] and s["id"] != meta["id"]
        ),
        None,
    )
    delta = ""
    if old:
        before = cached(old["id"])
        changes = [
            k
            for k in sorted(before.keys() | files.keys())
            if before.get(k) != files.get(k)
        ]
        delta = (
            "Changed files: "
            + ", ".join(changes)
            + "\n"
            + "".join(
                difflib.unified_diff(
                    before["SKILL.md"].decode().splitlines(True),
                    files["SKILL.md"].decode().splitlines(True),
                    n=2,
                )
            )[:20000]
        )
    return dict(
        skill=meta,
        file=name,
        text=files[name][:65536].decode(errors="replace"),
        diff=delta,
    )


def dispatch(action, args):
    if action == "list":
        return library()
    if action == "docker":
        namespace = checked(args["namespace"], r"[a-z0-9][a-z0-9_.-]{0,99}")
        page = ci.number(args.get("page", 1), 1, 1000)
        url = "https://hub.docker.com/v2/namespaces/" + namespace + "/repositories"
        if args.get("repository"):
            repo = checked(args["repository"], r"[a-z0-9][a-z0-9_.-]{0,119}")
            url += "/" + repo + "/tags"
        response = json.loads(
            get(url + "?page_size=50&page=" + str(page), 3 * 1024 * 1024)
        )
        return dict(
            more=bool(response.get("next")),
            rows=[
                dict(
                    name=r["name"],
                    summary=(r.get("description") or "")[:240],
                    variants=[
                        dict(
                            arch=i["architecture"],
                            size=i.get("size") or 0,
                            digest=i.get("digest") or "",
                        )
                        for i in (r.get("images") or [])
                        if i.get("os") == "linux"
                        and i.get("architecture") in ("arm64", "amd64")
                    ],
                )
                for r in response["results"]
                if not r.get("is_private")
            ],
        )
    if action == "browse":
        return browse(args)
    if action == "inspect":
        return inspect(args)
    if action == "mount":
        p = bound(args["targets"])
        return dict(folder=str(materialize(p)) if p else "")
    if action == "prepare":
        import kit

        return kit.prepare(args)
    if action == "drive":
        import kit

        return kit.drive(item(library(), args["id"]), args.get("script", ""))
    if action == "build":
        import kit

        return kit.build(args)
    if action == "export":
        export_profile(profile(library(), args["name"]), Path(args["path"]))
        return {"message": "Saved skill bundle."}
    if action == "import":
        files, source, verified = fetch(ci.string(args["source"]))
        meta = report(files, source, verified)
        ci.check(
            meta["id"] == args.get("id"), "Content changed since review. Inspect again."
        )
    with edit(args) as data:
        if action == "import":
            path = root() / "objects" / meta["id"]
            if not path.exists():
                path.parent.mkdir(exist_ok=True)
                with tempfile.TemporaryDirectory(dir=root()) as tmp:
                    pending = Path(tmp) / "files"
                    store_files(pending, files)
                    pending.rename(path)
            cached(meta["id"])
            data["skills"] = [s for s in data["skills"] if s["id"] != meta["id"]] + [
                meta
            ]
        elif action == "profile":
            save_profile(data, args)
        elif action == "bind":
            target = checked(args["target"], TARGET)
            name = args["name"]
            if name:
                p = profile(data, name)
                materialize(p)
                if target.startswith("agent:"):
                    ci.check(
                        ci.project_file(target.split(":")[-1]).is_file(),
                        "Register this project first.",
                    )
                data["bindings"][target] = name
            else:
                data["bindings"].pop(target, None)
        elif action == "remove":
            name = profile(data, args["name"])["name"]
            data["bindings"] = {k: v for k, v in data["bindings"].items() if v != name}
            data["profiles"].remove(profile(data, name))
        elif action == "forget":
            key = item(data, args["id"])["id"]
            ci.check(
                not any(key in p["members"].values() for p in data["profiles"]),
                "Remove this revision from profiles first.",
            )
            data["skills"].remove(item(data, key))
        else:
            raise ci.Issue("Unknown skill operation.")
    return data

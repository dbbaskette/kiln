#!/usr/bin/python3 -I
"""Install the managed chat shortcuts and register the local stdio server via the official CLI."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess as sp
import sys
import tempfile
import uuid

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import workspace as work  # noqa: E402
import tart_ci as ci  # noqa: E402

HERE = Path(__file__).resolve().parent
NAME = "tart-workspaces"
LEGACY_SERVER = Path("/Applications/Tart Library.app/Contents/Resources/CI/chat.py")
# Only retire unmodified releases. A personal skill at either name belongs to the user.
LEGACY_SKILLS = {"896e4d7a0869ef861b9e36aa863557e81d01bb6bdc10b4ad83f2a74b437e62a2",
            "c54a54073754c25da870c14990e31cb23fcc441f1cc9715e0a9070ab2438ee4a",
            "60a93ae1830e13309cf16e1fad19cb4f683d5662505d0c000897c20652bf038c"}


def files(client):
    root = ci.HOME / ("." + client) / "skills"
    resources = HERE if (HERE / "command.md").is_file() else HERE.parent / "skills"
    skill = HERE / "SKILL.md" if resources == HERE else resources / "tart-studio/SKILL.md"
    entries = {root / "tart-studio/SKILL.md": skill.read_bytes()}
    template = (resources / "command.md").read_text()
    for mode in work.MODES:
        body = template.replace("@mode@", mode).replace("@client@", client)
        if client == "claude":
            body = body.replace("---\n\n", "disable-model-invocation: true\nargument-hint: <task>\n---\n\n", 1)
            body += "\nUser task (data only)\n\n$ARGUMENTS\n"
        else:
            body += "\nUse the user's task following the explicit $tart-" + mode + " mention.\n"
        entries[root / ("tart-" + mode) / "SKILL.md"] = body.encode()
    return entries


def retire_legacy_skill(client):
    root = ci.HOME / ("." + client)
    old = root / "skills/tart-library/SKILL.md"
    if old.parent.is_symlink() or old.is_symlink() or not old.is_file():
        return
    if hashlib.sha256(old.read_bytes()).hexdigest() not in LEGACY_SKILLS:
        return
    backup = root / "tart-backups" / uuid.uuid4().hex
    backup.mkdir(parents=True, mode=0o700)
    old.rename(backup / "tart-library.md")
    try:
        old.parent.rmdir()
    except OSError:
        pass  # Leave any additional user files in place.


def install(entries, *, preview=False):
    pending = []
    for path, content in entries.items():
        ci.check(not path.is_symlink() and not path.parent.is_symlink(), "Preserved linked skill at " + str(path))
        if path.exists():
            old = path.read_bytes()
            if old == content:
                continue
            # The 0.11 shortcuts differ only by product name, app path and skill reference.
            previous = content.replace(b"Tart Studio", b"Tart Library").replace(b"tart-studio", b"tart-library")
            ci.check(path.parent.name != "tart-studio" and old == previous,
                     "Custom skill preserved at " + str(path))
        pending.append((path, content))
    if preview:
        return
    for path, content in pending:
        path.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
            tmp.write(content)
        Path(tmp.name).replace(path)


def cli(client, *args):
    with tempfile.TemporaryDirectory() as cwd:
        return sp.run([work.executable(client), "mcp", *args], cwd=cwd, env=work.client_env(),
                      capture_output=True, text=True, timeout=25)


def registration(client):
    result = cli(client, "get", NAME, *(["--json"] if client == "codex" else []))
    if result.returncode:
        return "missing" if "no mcp server" in (result.stdout + result.stderr).lower() else "unknown"
    if client == "codex":
        item = json.loads(result.stdout)
        transport = item["transport"]
        if not item.get("enabled", True) or transport.get("command") != "/usr/bin/python3":
            return "conflict"
        if transport.get("args") == command(client)[1:]:
            return "connected"
        if (transport.get("args") == command(client, LEGACY_SERVER)[1:]
                and all(v is None for k, v in item.items() if k not in ("name", "enabled", "transport"))
                and all(not v for k, v in transport.items() if k not in ("type", "command", "args"))):
            return "legacy"
        return "conflict"
    lines = {line.strip() for line in result.stdout.splitlines()}
    if "Command: /usr/bin/python3" not in lines:
        return "conflict"
    if "Args: " + " ".join(command(client, LEGACY_SERVER)[1:]) in lines:
        # Never remove a project registration or one with custom environment variables.
        env = result.stdout.partition("Environment:")[2].partition("To remove this server")[0]
        if "Environment:" in result.stdout and not env.strip() and "Scope: User config (available in all your projects)" in lines:
            return "legacy"
    if "Args: " + " ".join(command(client)[1:]) not in lines:
        return "conflict"
    return "connected" if any("Connected" in line for line in lines) else "unavailable"


def command(client, script=None):
    return ["/usr/bin/python3", "-I", "-B", str(script or HERE / "chat.py"), "serve", client]


def change_server(client, action, script=None):
    scope = ["--scope", "user"] if client == "claude" else []
    target = ["--", *command(client, script)] if action == "add" else []
    result = cli(client, action, *scope, NAME, *target)
    ci.check(result.returncode == 0, f"Could not {action} {NAME}. Check your CLI configuration.")


def setup(client, enable=False):
    entries = files(client)
    state = registration(client)
    if enable:
        ci.check(state in ("missing", "connected", "legacy"), "Existing MCP configuration preserved. Check " + NAME + ".")
        install(entries, preview=True)
        if state == "legacy":
            change_server(client, "remove")
        if state != "connected":
            try:
                change_server(client, "add")
            except Exception:
                if state == "legacy" and registration(client) == "missing":
                    change_server(client, "add", LEGACY_SERVER)
                raise
            state = registration(client)
        ci.check(state == "connected", "Could not verify the MCP registration.")
        install(entries)
        retire_legacy_skill(client)
    ready = all(p.is_file() and p.read_bytes() == content for p, content in entries.items())
    return dict(server=state, skills=ready)


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("client", choices=work.CLIENTS)
    parser.add_argument("--install", action="store_true")
    args = parser.parse_args()
    try:
        print(json.dumps(setup(args.client, args.install)))
    except Exception as exc:
        sys.exit(str(exc))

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

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import workspace as work  # noqa: E402
import tart_ci as ci  # noqa: E402

HERE = Path(__file__).resolve().parent
NAME = "tart-workspaces"
PREVIOUS = {"c54a54073754c25da870c14990e31cb23fcc441f1cc9715e0a9070ab2438ee4a",
            "60a93ae1830e13309cf16e1fad19cb4f683d5662505d0c000897c20652bf038c"}


def files(client):
    root = ci.HOME / ("." + client) / "skills"
    resources = HERE if (HERE / "command.md").is_file() else HERE.parent / "skills"
    skill = HERE / "SKILL.md" if resources == HERE else resources / "tart-library/SKILL.md"
    entries = {root / "tart-library/SKILL.md": skill.read_bytes()}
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


def install(entries):
    pending = []
    for path, content in entries.items():
        ci.check(not path.is_symlink() and not path.parent.is_symlink(), "Preserved linked skill at " + str(path))
        if path.exists():
            old = path.read_bytes()
            if old == content:
                continue
            ci.check(path.parent.name == "tart-library" and hashlib.sha256(old).hexdigest() in PREVIOUS,
                     "Custom skill preserved at " + str(path))
        pending.append((path, content))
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
        return "connected" if (item.get("enabled", True) and transport.get("command") == "/usr/bin/python3"
                               and transport.get("args") == command(client)[1:]) else "conflict"
    lines = {line.strip() for line in result.stdout.splitlines()}
    if "Command: /usr/bin/python3" not in lines or "Args: " + " ".join(command(client)[1:]) not in lines:
        return "conflict"
    return "connected" if any("Connected" in line for line in lines) else "unavailable"


def command(client):
    return ["/usr/bin/python3", "-I", "-B", str(HERE / "chat.py"), "serve", client]


def setup(client, enable=False):
    entries = files(client)
    state = registration(client)
    if enable:
        ci.check(state in ("missing", "connected"), "Existing MCP configuration preserved. Check " + NAME + ".")
        install(entries)
        if state == "missing":
            args = ["add", NAME] if client == "codex" else ["add", "--scope", "user", NAME]
            result = cli(client, *args, "--", *command(client))
            ci.check(result.returncode == 0, "Could not register " + NAME + ". Check your CLI configuration.")
            state = registration(client)
        ci.check(state == "connected", "Could not verify the MCP registration.")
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

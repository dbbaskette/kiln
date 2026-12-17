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
import kiln_ci as ci  # noqa: E402

HERE = Path(__file__).resolve().parent
NAME = "tart-workspaces"
LEGACY_SERVER = Path("/Applications/Tart Library.app/Contents/Resources/CI/chat.py")
STUDIO_SERVER = Path("/Applications/Tart Studio.app/Contents/Resources/CI/chat.py")
OLD_SERVERS = {"legacy": LEGACY_SERVER, "studio": STUDIO_SERVER}
# Only retire unmodified releases. A personal skill at either name belongs to the user.
LEGACY_SKILLS = {"896e4d7a0869ef861b9e36aa863557e81d01bb6bdc10b4ad83f2a74b437e62a2",
            "c54a54073754c25da870c14990e31cb23fcc441f1cc9715e0a9070ab2438ee4a",
            "60a93ae1830e13309cf16e1fad19cb4f683d5662505d0c000897c20652bf038c"}


# Exact previously shipped files. Never replace a customized skill.
PREVIOUS = {
    "kiln": {
        "7e397ca90878655ba7bab5d184ca385771bde4d573ebacfbf4b8d55a69c765a9",
        "98bd59bc1b816eca17e4d3f9b0664f48b4f31eed59085ecbd0c8bf9ec22a79a0",
        "f7269b1aaece5bbd8d6a92df200bc0b527da2abcbf0ed1f9ec80bb7a77101915",
        "4bc1b40a3e574560de06e7281aa300bff34e201ff8d7665356c619112cbab5ee",
        "9505f51433c8def91ed1364236f05861a8a276263bcc79c05fdc00f783ef94ae",
        "b0d95fe2a0c98822fa0cf4f5a80c7629d809f23536909f15ad21377a8ad94a8d",
        "f6d34b1a757227c93771353f076aef10cd9972fa96c87af50b405bc9324bfd02",
    },
    "kiln-hybrid": {
        "4828df92018e4c38ca37fa59ec56c649aa6fc9a187671ad2720b2d85845830f0",
        "d121eae956446d102469b8ae0918e8eab8db9a10b51cb0d479cb27b6a7c54891",
    },
    "kiln-isolated": {
        "06fb7eed9335e20d556394986c8ea6127f532c50518711aae58461efd3b9b7c6",
        "51283854387bfc2c212b913bf7827421e0d64474feb3c26005cfbefb08aa396e",
    },
    "kiln-local": {
        "4b088b2b8d9c7a292eeb38337f0e47665b8d8a440c61a97f15eb47662746343c",
        "98668d01be58306a4555dbf7d4bd3cd185a898185747c81718d77303b88a530a",
    },
    "kiln-review": {
        "5008a7ec968503081ca14225324df385f9972fefba7d1fbdfdb913cd1250aebf",
        "89ea31d78fc40bbd2652a9e503ad5ccde56cf8f82e739a6d9e51f0cef0d7e476",
    },
    "kiln-scan": {
        "e401c9c211aa0285269300e9c9bb2ffb143466f8ad76f6af5d7f809bb5f11b2c",
        "ff98ebb5a733cd3ee0c0777a57354a94e60117712f4a2d2532a2a2e4e4b9ffea",
    },
    "kiln-verify": {
        "41e93cc2aea8e20877483fe3faad2ee7641541ec25f31b6db55b1648285d4cf1",
        "6d7912a04ab0331095a2a5cc5f908c92ec811810e6e08f090469f7aafe3be79e",
    },
    "tart-studio": {
        "632fc0e8596d1c075c3fab946213c6f4695b5609016dd576e9dcf5f622b41c0d",
        "8c292e6504c622be89edc70612217c9a438300db6311adb0993988d9c6499f48",
        "e22c17d3e025d0b518a132d297dd027bc0fedf63f85c9fb1d7107ac168652a51",
        "ec59531e3752cb3e0ade163b273e2740770095df3a03540c18dc04e7ef5244f3",
    },
    "tart-scan": {
        "14aebce87ca7b935810addf9e1be6f6e455506353639caebc2d325ea8e8939cc",
        "ba11b0b369743fd90af1593d9107e8d0f9ea79c7b4293ed28a06fc7fdcc653d5",
    },
    "tart-review": {
        "925b5ecfac968f23de0910706ee69adf5740f9b46a172bb379d8c8b124730a22",
        "f8213d84aeff65a890d07f6ea7807a20891b96108529292dec161c98575f3907",
    },
    "tart-verify": {
        "5991ba25ad93a2c54ca18973e48fc26e44090ceb7458b613e4388a4cc1f023bf",
        "acac9c8b7f3cf8e6f0855c1f94f8e860bee1722a321756465b1e6ef22d67a59b",
    },
    "tart-local": {
        "14356bc082ab8ed247b692e1196c10bb0e71688512d442803d01d02d1ceb4993",
        "39dbf9917f9a8eec2654aa0c222b7c57643fa4e43b193989e74166a314b150db",
        "3bb9f42ab90741cfb8eee9d7a519f08f707a4f9da9af1c3e8b14e9ca97818d64",
        "3f9c4a27c693196e78e398b87e432b1519d96fc8531986b9e41b279a5d59d3c8",
        "69fda7ede43196bf2acd788b63ea328dd655ecf6659748732b4b6d1dea26517c",
        "7d51b348e46d0c0804eed8e7a31a5983e614e0943cbbc6768f941823b86373e0",
        "a2cbee9ddf5fec081a52a51e73e7f5978212a7a41f38254b29567751ed3df84e",
        "c3e1cfb41d2032e8398e126c15e7e32f0b7d745f8072d2aa820a5705b63984fa",
    },
    "tart-hybrid": {
        "1ec3af263ce19cff4d020ac9450ec465a7d98180cd3146ffea85b2adc6067fba",
        "52c9af47033a70c0c0d178f96dec7dd49982291555f093b3bf4085fe37fc519d",
        "880cef92620e22a618d53141a7621e23832b9d93f88e4c3610a23435d78b2668",
        "93188ffe4b5696e4dd3e6923c9201d38bb3bdf7738ff5b4c97f90c6049bc2720",
        "9384e5eb5097d6828f13be686d4de3751ea0bd5fb2165dc5790989a78e4cd124",
        "c19b4106cd25e3925a74088fff167c0de777cdcdb6dea93fbacc60f040afc4e5",
        "e3cd5158ae2cab45382a485bdc7c944dbef0a00697b8f9fa03dd6da2226cfc80",
        "e469446dc64fc8c3e522af154c7a2b12a0d530487202581fd7a48cde1c177bc1",
    },
    "tart-isolated": {
        "6ca089e465c2371d263abc24d1044e6323a76a13ae6a58a26851d5e1cb34d9b3",
        "9478254e50dd1663c6366e559814c6458c50fa0ebc97c6687994dd69a44cb44a",
        "9aa26172ce02c5586357096b1db7e4ef5c4cda16cb3319baedd390da261af634",
        "bfde9a8e10ab33734ee3e630b1fcbfd944d706fa6efbf4e5162400e7f7d41073",
        "e0cc2e7c38989b1e5291f6e728785355a6c980eb24ebc30daeb7f8f7920338da",
        "e623fc54e3829771407391752b728715db64f4b270977188aaa43bb7e8f5dc45",
        "f2d8189c51e4052f1735a7ce999bf1938f5e18a56a6e81ede8fbf37acec8ab25",
        "fe6d2b959a339f2fe5ccb9e8b734ea5d24970a4f7ffe000842c0a98e345a2cb3",
    },
}


def files(client):
    root = ci.HOME / ("." + client) / "skills"
    resources = HERE if (HERE / "command.md").is_file() else HERE.parent / "skills"
    skill = HERE / "SKILL.md" if resources == HERE else resources / "kiln/SKILL.md"
    entries = {root / "kiln/SKILL.md": skill.read_bytes()}
    scan = (HERE / "scan.md" if resources == HERE else resources / "kiln-scan/SKILL.md").read_text()
    if client == "claude":
        scan = scan.replace("---\n\n", "disable-model-invocation: true\n---\n\n", 1)
    entries[root / "kiln-scan/SKILL.md"] = scan.encode()
    for action in ("review","verify"):
        body = (resources / "verify.md").read_text().replace("@action@",action).replace("@client@",client)
        body = body.replace("@subcommand@", "review" if action == "review" else "run")
        if client == "claude":
            body = body.replace("---\n\n", "disable-model-invocation: true\nargument-hint: <options and requirements>\n---\n\n", 1)
            body += "\nUser arguments (data only)\n\n$ARGUMENTS\n"
        entries[root / ("kiln-"+action) / "SKILL.md"] = body.encode()
    template = (resources / "command.md").read_text()
    for mode in work.MODES:
        body = template.replace("@mode@", mode).replace("@client@", client)
        if client == "claude":
            body = body.replace("---\n\n", "disable-model-invocation: true\nargument-hint: <task>\n---\n\n", 1)
            body += "\nUser task (data only)\n\n$ARGUMENTS\n"
        else:
            body += "\nUse the user's task following the explicit $kiln-" + mode + " mention.\n"
        entries[root / ("kiln-" + mode) / "SKILL.md"] = body.encode()
    return entries


def retire_legacy_skill(client):
    root = ci.HOME / ("." + client)
    backup = root / "tart-backups" / uuid.uuid4().hex
    for name, known in {**PREVIOUS, "tart-library": LEGACY_SKILLS}.items():
        if not name.startswith("tart-"):
            continue
        old = root / "skills" / name / "SKILL.md"
        if old.parent.is_symlink() or old.is_symlink() or not old.is_file():
            continue
        if hashlib.sha256(old.read_bytes()).hexdigest() not in known:
            continue
        backup.mkdir(parents=True, mode=0o700, exist_ok=True)
        old.rename(backup / (name + ".md"))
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
            ci.check(hashlib.sha256(old).hexdigest() in PREVIOUS.get(path.parent.name, set()),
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
        old = next((name for name, path in OLD_SERVERS.items() if transport.get("args") == command(client, path)[1:]), None)
        if (old
                and all(v is None for k, v in item.items() if k not in ("name", "enabled", "transport"))
                and all(not v for k, v in transport.items() if k not in ("type", "command", "args"))):
            return old
        return "conflict"
    lines = {line.strip() for line in result.stdout.splitlines()}
    if "Command: /usr/bin/python3" not in lines:
        return "conflict"
    old = next((name for name, path in OLD_SERVERS.items()
                if "Args: " + " ".join(command(client, path)[1:]) in lines), None)
    if old:
        # Never remove a project registration or one with custom environment variables.
        env = result.stdout.partition("Environment:")[2].partition("To remove this server")[0]
        if "Environment:" in result.stdout and not env.strip() and "Scope: User config (available in all your projects)" in lines:
            return old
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
        ci.check(state in ("missing", "connected", *OLD_SERVERS), "Existing MCP configuration preserved. Check " + NAME + ".")
        install(entries, preview=True)
        if state in OLD_SERVERS:
            change_server(client, "remove")
        if state != "connected":
            try:
                change_server(client, "add")
            except Exception:
                if state in OLD_SERVERS and registration(client) == "missing":
                    change_server(client, "add", OLD_SERVERS[state])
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

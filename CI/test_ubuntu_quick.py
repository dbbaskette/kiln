import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import ubuntu_quick as quick


def settings(desktop):
    return dict(name="Kiln Quick Test", user="kiln", password=secrets.token_hex(16),
                desktop=desktop, cpu=4, disk=100 if desktop else 64, memory=8 if desktop else 4,
                profile="clean" if desktop else "ci", packages="", script="", timezone="America/New_York",
                autologin=desktop, ssh=not desktop, updates=True, tart=shutil.which("tart"))


class QuickInstall(unittest.TestCase):
    def test_seed_and_profiles(self):
        for profile in ("clean", "developer", "ci", "ai", "custom"):
            c = settings(profile != "ci")
            c.update(profile=profile, packages="jq tmux", script="touch /opt/customized")
            quick.validate(c)
            spec = quick.seed_config(c, "$6$hashed")["autoinstall"]
            self.assertEqual(spec["storage"]["layout"]["match"], {"path": "/dev/vda"})
            self.assertNotIn(c["password"], json.dumps(spec))
            script = spec["user-data"]["runcmd"][0][2]
            subprocess.run(["bash", "-n"], input=script.encode(), check=True)
            self.assertEqual("codex --version" in script, profile == "ai")
            self.assertEqual("base64 -d" in script, profile == "custom")
            self.assertEqual("systemctl is-active display-manager" in script, c["desktop"])
            self.assertEqual("systemctl is-active ssh" in script, c["ssh"])

    def test_ci_agent_download_and_install(self):
        # Exercise the actual shell argv without network, sudo or a real install.
        for desktop in (False, True):
            profile = dict(settings(desktop), profile="ci", user="runner")
            script = quick.setup(profile)
            agent = script[script.index("agent_dir=$(mktemp -d)"):]
            self.assertIn("User=runner", agent)
            self.assertIn("runner ALL=(root) NOPASSWD: /usr/bin/mount -t virtiofs", agent)
            mock = """set -eu
curl() {
    [[ "$*" == *"https://github.com/openai/tart-guest-agent/releases/download/v0.16.0/tart-guest-agent-linux-arm64.tar.gz -o $agent_dir/agent.tar.gz" ]] || exit 1
    touch "$agent_dir/agent.tar.gz"
}
sha256sum() { grep -Eq '^[[:xdigit:]]{64}  .+/agent.tar.gz$'; }
tar() { test -f "$2"; touch "$agent_dir/tart-guest-agent"; }
install() { test -f "$2"; test "$3" = /usr/local/bin/tart-guest-agent; }
"""
            subprocess.run(["bash"], input=mock + agent.split("install -d", 1)[0], text=True, check=True)

    def test_invalid_options(self):
        for key, value in [("name", "../existing"), ("name", "-x"), ("packages", "curl;id"),
                           ("user", "root"), ("user", "x$(id)"), ("profile", "bad"), ("password", "a\nb12345")]:
            with self.assertRaises(quick.Problem):
                quick.validate(dict(settings(True), **{key: value}))

    @unittest.skipUnless(sys.platform == "darwin", "requires macOS renamex_np")
    def test_cannot_replace_existing_directory(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "new").mkdir()
            (root / "existing").mkdir()
            with self.assertRaises(quick.Problem):
                quick.publish(root / "new", root / "existing")
            self.assertTrue((root / "new").is_dir())

    def test_completed_live_session_is_closed(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(quick.subprocess, "Popen") as launch, \
                patch.object(quick.subprocess, "run") as stop, patch.object(quick.time, "sleep"), \
                patch.object(quick.time, "monotonic", side_effect=[0, 1, 2, 80, 81, 82]):
            root = Path(tmp)
            (root / "report").mkdir()
            (root / "report/installed").touch()
            launch.return_value.poll.side_effect = [None, None, 0, 0]
            quick.boot("tart", root, {"TART_HOME": tmp}, True, os.getppid())
            self.assertEqual(stop.call_args.args[0][:3], ["tart", "stop", "install"])
            self.assertEqual(stop.call_args.kwargs["env"]["TART_HOME"], tmp)

    def test_rejects_early_exit_and_symlink_marker(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(quick.subprocess, "Popen") as launch:
            root = Path(tmp)
            (root / "report").mkdir()
            (root / "report/ready").symlink_to(__file__)
            launch.return_value.poll.return_value = 0
            with self.assertRaises(quick.Problem):
                quick.boot("tart", root, {}, False, os.getppid())

    def test_cleanup_on_failure(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, TART_HOME=tmp):
            with patch.object(quick, "make_seed"), patch.object(quick, "prepare", side_effect=quick.Problem):
                with self.assertRaises(quick.Problem):
                    quick.install(dict(settings(False), iso="", checksum=""))
            self.assertEqual(list(Path(tmp).iterdir()), [Path(tmp) / "vms"])
            self.assertFalse(list((Path(tmp) / "vms").iterdir()))

    @unittest.skipUnless(os.environ.get("KILN_UBUNTU_ISO"), "requires verified ARM64 media and Tart")
    def test_disposable_vm(self):
        iso = Path(os.environ["KILN_UBUNTU_ISO"])
        c = settings("-desktop-" in iso.name)
        c.update(iso=str(iso), checksum=os.environ["KILN_UBUNTU_SHA256"])
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, TART_HOME=tmp, TART_NO_AUTO_PRUNE="1")
            subprocess.run([sys.executable, "-I", quick.__file__], env=env,
                           input=json.dumps(c).encode(), check=True, timeout=11500)
            self.assertEqual(list(Path(tmp).iterdir()), [Path(tmp) / "vms"])
            result = subprocess.check_output([c["tart"], "list", "--format", "json"], env=env)
            machines = json.loads(result)
            self.assertEqual([vm["Name"] for vm in machines], [c["name"]])
            self.assertEqual(machines[0]["State"].lower(), "stopped")
            subprocess.run([c["tart"], "delete", c["name"]], env=env, check=True)
            self.assertFalse((Path(tmp) / "vms" / c["name"]).exists())

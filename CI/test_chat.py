import json
import os
from pathlib import Path
import subprocess as sp
import sys
import unittest
from unittest.mock import patch

import chat
import connect
import kiln_ci as ci
import test_local


class ChatTests(unittest.TestCase):
    def setUp(self):
        test_local.LocalTests.setUp(self)
        self.project = ci.project_for(self.repo, self.config)
        ci.write(ci.project_file(self.id), self.project)
        self.client = chat.Chat("codex")

    def call(self, action, **args):
        return self.client.call("workspace_" + action, dict(project=str(self.repo), **args))

    def test_kubernetes_in_hybrid_preview_only(self):
        step = dict(name="Smoke", platform="kubernetes", chart="chart", job="smoke", versions=["1.36"])
        project = dict(self.project, config=dict(steps=[step]))
        preview = chat.preview(project, {})
        self.assertEqual(preview["checks"][0]["versions"], ["1.36"])
        self.assertEqual(preview["guestMiB"], 6144)
        with self.assertRaises(ci.Issue):
            chat.preview(project, dict(mode="isolated"))

    def test_hybrid_preview_has_no_effects_or_commands(self):
        result = self.call("plan")
        self.assertEqual((result["mode"], result["check"]), ("hybrid", "full"))
        self.assertEqual(result["checks"][0]["image"], self.step["image"])
        self.assertNotIn("run", result["checks"][0])
        self.assertFalse((ci.ROOT / "runs").exists())
        self.assertEqual(self.call("plan", mode="isolated")["step"], 0)
        self.assertEqual(self.call("plan", mode="local")["checks"], [])

    def test_reject_wrong_mode_or_arbitrary_paths(self):
        for args in [dict(mode="local", check="quick"), dict(step=0), dict(mode="isolated", step=10),
                     dict(mode="other"), dict(command="sh")]:
            with self.assertRaises(ci.Issue):
                self.call("plan", **args)
        with self.assertRaises(ci.Issue):
            self.client.call("workspace_plan", {"project": str(ci.ROOT)})
        with self.assertRaises(ci.Issue):
            self.call("status", run_id="../file")
        with self.assertRaises(ci.Issue):
            self.call("apply", run_id="0"*32)

    def test_preview_is_client_scoped_and_expires(self):
        uid = self.call("plan")["request_id"]
        other = chat.Chat("codex")
        with self.assertRaises(ci.Issue):
            other.call("workspace_start", dict(project=str(self.repo), request_id=uid, prompt="hello"))
        with patch.object(chat.time, "monotonic", return_value=10**12), self.assertRaises(ci.Issue):
            self.call("start", request_id=uid, prompt="hello")
        self.project["config"]["steps"][0]["run"] = "something else"
        ci.write(ci.project_file(self.id), self.project)
        with self.assertRaises(ci.Issue):
            self.call("start", request_id=uid, prompt="hello")

    def test_retry_start_status_scope_cancel_and_cleanup(self):
        uid = self.call("plan", mode="isolated")["request_id"]
        def launch(directory, payload):
            self.assertEqual(payload["options"]["mode"], "isolated")
            ci.write(directory / "run.json", dict(origin="chat", id=uid, status="Running",
                     project=self.id, client="codex", cleaned=False))
        with patch.object(chat.work, "verify_login"), patch.object(chat, "launch", side_effect=launch) as start, \
                patch.object(ci, "leased", return_value=True):
            for _ in range(2):
                self.assertEqual(self.call("start", request_id=uid, prompt="hello")["run_id"], uid)
            start.assert_called_once()
            with self.assertRaises(ci.Issue):
                self.call("start", request_id=uid, prompt="changed")
            self.client = chat.Chat("claude")
            with self.assertRaises(ci.Issue):
                self.call("cancel", run_id=uid)
            self.client = chat.Chat("codex")
            self.assertTrue(self.call("cancel", run_id=uid)["cancelRequested"])
            self.assertTrue((ci.ROOT / "runs" / uid / "cancel").exists())
        self.assertEqual(self.call("status", run_id=uid)["status"], "Interrupted")

    def test_reject_nested_and_non_chat_runs(self):
        with patch.dict(os.environ, TART_WORKER="1"), self.assertRaises(ci.Issue):
            self.call("plan")
        ci.write(self.directory / "run.json", dict(id=self.directory.name, project=self.id, client="codex"))
        with self.assertRaises(ci.Issue):
            self.call("cancel", run_id=self.directory.name)

    def test_stdio_and_missing_client(self):
        env = dict(os.environ, KILN_CI_HOME=str(ci.ROOT), HOME=str(ci.HOME))
        env.pop("TART_WORKER", None)
        requests = [dict(id=1, method="initialize"), dict(id=2, method="tools/list"),
                    dict(id=3, method="tools/call", params=dict(name="workspace_plan", arguments=dict(project=str(self.repo))))]
        result = sp.run([sys.executable, "-I", chat.SCRIPT, "serve", "claude"], text=True, timeout=10, check=True,
                        input="".join(json.dumps(item)+"\n" for item in requests), capture_output=True, env=env)
        first, second, third = [json.loads(line)["result"] for line in result.stdout.splitlines()]
        self.assertEqual(first["serverInfo"]["name"], "tart-workspaces")
        self.assertEqual(len(second["tools"]), 5)
        self.assertEqual(json.loads(third["content"][0]["text"])["client"], "claude")
        with patch.object(chat.work, "verify_login", side_effect=ci.Issue("not signed in")), \
                patch.object(chat, "launch") as launch, self.assertRaises(ci.Issue):
            self.call("start", request_id=self.call("plan")["request_id"], prompt="hello")
        launch.assert_not_called()

    def test_real_detached_local_controller_with_fixture_client(self):
        # Only use a private test executable. No provider or installed CLI is contacted.
        home = ci.HOME / "worker"
        folder = home / ".nvm/versions/node/v1/bin"
        folder.mkdir(parents=True)
        fixture = folder / "codex"
        fixture.write_text("#!/bin/sh\nif [ \"$1\" = login ]; then echo 'Logged in using ChatGPT'; exit; fi\n"
                           "test \"$TART_WORKER\" = 1 || exit 1\necho 'offline complete'\n")
        fixture.chmod(0o700)
        # Test a private copy with a fixed executable path, independent of host Homebrew.
        root = Path(__file__).resolve().parent
        for name in ("chat.py", "workspace.py", "discovery.py", "kiln_ci.py", "insights.py", "pipelines.py", "services.py", "packages.py", "security.py", "verify.py", "studio.py", "network.py", "lab.py", "hub.py", "mcp_remote.py", "shared.py"):
            source = (root / name).read_text()
            if name == "workspace.py":
                source = source.replace('path = shutil.which(client, path=client_env()["PATH"])', 'path = ' + repr(str(fixture)))
            (home / name).write_text(source)
        with patch.dict(os.environ, HOME=str(home), KILN_CI_HOME=str(ci.ROOT)), \
                patch.object(chat, "SCRIPT", home / "chat.py"), patch.object(chat.work, "verify_login"):
            uid = self.call("plan", mode="local")["request_id"]
            self.call("start", request_id=uid, prompt="test")
            self.client = chat.Chat("codex")
            result = self.call("status", run_id=uid, wait=8)
        self.assertEqual(result["status"], "Passed", result)
        self.assertTrue(result["cleaned"])
        self.assertIn("offline complete", result["assistant"])

    def test_installer_preserves_custom_skills(self):
        bundle = ci.ROOT / "resources"
        template_root = Path(__file__).resolve().parents[1] / "skills"
        bundle.mkdir()
        (bundle / "verify.md").write_bytes((template_root / "verify.md").read_bytes())
        (bundle / "scan.md").write_bytes((template_root / "kiln-scan/SKILL.md").read_bytes())
        (bundle / "command.md").write_bytes((template_root / "command.md").read_bytes())
        (bundle / "SKILL.md").write_bytes((template_root / "kiln/SKILL.md").read_bytes())
        with patch.object(connect, "HERE", bundle):
            for client in ("claude", "codex"):
                entries = connect.files(client)
                self.assertEqual(len(entries), 7)
                scan = entries[ci.HOME / ("." + client) / "skills/kiln-scan/SKILL.md"].decode()
                self.assertIn('scan project --path "$root"', scan)
                for skill, command in (("review", "review"), ("verify", "run")):
                    text = entries[ci.HOME / ("." + client) / f"skills/kiln-{skill}/SKILL.md"].decode()
                    self.assertIn(f"kiln --json verify {command} --author {client}", text)
                    self.assertNotIn("@subcommand@", text)
                skill_text = entries[ci.HOME / ("." + client) / "skills/kiln/SKILL.md"].decode()
                self.assertIn("ci run --mode full --expect", skill_text)
                self.assertIn(".kiln-ci.yml", skill_text)
                self.assertIn("/CI/kiln_ci.py", skill_text)
                self.assertNotIn('workspace_start', scan)
                self.assertEqual("disable-model-invocation" in scan, client == "claude")
                connect.install(entries)
                connect.install(entries)
                skill = ci.HOME / ("." + client) / "skills/kiln-hybrid/SKILL.md"
                self.assertEqual("$ARGUMENTS" in skill.read_text(), client == "claude")
                self.assertIn("workspace_start", skill.read_text())
                skill.write_text("custom")
                with self.assertRaises(ci.Issue):
                    connect.install(entries)
                self.assertEqual(skill.read_text(), "custom")

    def test_upgrade_only_managed_commands_and_archive_original(self):
        for client in ("claude", "codex"):
            entries = connect.files(client)
            root = ci.HOME / ("." + client)
            old = root / "skills/tart-library/SKILL.md"
            old.parent.mkdir(parents=True)
            old.write_bytes(b"old fixture")
            for path, content in entries.items():
                if path.parent.name != "kiln":
                    path.parent.mkdir(parents=True)
                    path.write_bytes(content.replace(b"Kiln", b"Tart Library")
                                     .replace(b"kiln", b"tart-library"))
            previous = {path.parent.name: {connect.hashlib.sha256(path.read_bytes()).hexdigest()}
                        for path in entries if path.is_file()}
            with patch.object(connect, "PREVIOUS", previous), \
                    patch.object(connect, "registration", side_effect=["legacy", "connected"]), \
                    patch.object(connect, "change_server") as change, \
                    patch.object(connect, "LEGACY_SKILLS", {connect.hashlib.sha256(old.read_bytes()).hexdigest()}):
                self.assertEqual(connect.setup(client, True), dict(server="connected", skills=True))
                self.assertEqual([c.args for c in change.call_args_list], [(client, "remove"), (client, "add")])
            self.assertFalse(old.exists())
            self.assertEqual(next((root/"tart-backups").glob("*/tart-library.md")).read_bytes(), b"old fixture")
            self.assertTrue(all(p.read_bytes() == value for p, value in entries.items()))
            old.parent.mkdir(exist_ok=True)
            old.write_text("my own skill")
            connect.retire_legacy_skill(client)
            self.assertEqual(old.read_text(), "my own skill")

    def test_upgrade_recognizes_exact_old_server_only(self):
        transport = dict(type="stdio", command="/usr/bin/python3", args=connect.command("codex", connect.LEGACY_SERVER)[1:])
        for extra, expected in [({}, "legacy"), ({"enabled": False}, "conflict"), ({"disabled_tools": ["x"]}, "conflict")]:
            result = sp.CompletedProcess([], 0, json.dumps(dict(transport=transport, **extra)))
            with patch.object(connect, "cli", return_value=result):
                self.assertEqual(connect.registration("codex"), expected)
        for scope, expected in [("User config (available in all your projects)", "legacy"), ("Project", "conflict")]:
            args = " ".join(connect.command("claude", connect.LEGACY_SERVER)[1:])
            result = sp.CompletedProcess([], 0, f"Scope: {scope}\nCommand: /usr/bin/python3\nArgs: {args}\nEnvironment:\n")
            with patch.object(connect, "cli", return_value=result):
                self.assertEqual(connect.registration("claude"), expected)

    def test_kiln_migrates_only_managed_studio_shortcuts(self):
        for client in ("codex", "claude"):
            root = ci.HOME / ("." + client)
            old = root / "skills/tart-review/SKILL.md"
            custom = root / "skills/tart-local/SKILL.md"
            for path in (old, custom):
                path.parent.mkdir(parents=True)
                path.write_text(path.parent.name)
            known = {"tart-review": {connect.hashlib.sha256(old.read_bytes()).hexdigest()}}
            args = connect.command(client, connect.STUDIO_SERVER)[1:]
            output = json.dumps(dict(transport=dict(command="/usr/bin/python3", args=args)))
            if client == "claude":
                output = ("Scope: User config (available in all your projects)\nCommand: /usr/bin/python3\n"
                          "Args: " + " ".join(args) + "\nEnvironment:\n")
            with patch.object(connect, "cli", return_value=sp.CompletedProcess([], 0, output)):
                self.assertEqual(connect.registration(client), "studio")
            with patch.object(connect, "PREVIOUS", known), \
                    patch.object(connect, "registration", side_effect=["studio", "connected"]), \
                    patch.object(connect, "change_server"):
                self.assertTrue(connect.setup(client, True)["skills"])
            self.assertEqual(custom.read_text(), "tart-local")
            self.assertFalse(old.exists())
            self.assertEqual(next((root/"tart-backups").glob("*/tart-review.md")).read_text(), "tart-review")
            for path, content in connect.files(client).items():
                self.assertIn("name: " + path.parent.name + "\n", content.decode())
                self.assertEqual(path.read_bytes(), content)

    def test_failed_registration_restores_studio_server(self):
        with patch.object(connect, "registration", side_effect=["studio", "missing"]), \
                patch.object(connect, "change_server", side_effect=[None, ci.Issue("failed"), None]) as change:
            with self.assertRaises(ci.Issue):
                connect.setup("claude", True)
            change.assert_called_with("claude", "add", connect.STUDIO_SERVER)

    def test_failed_registration_restores_legacy_server(self):
        with patch.object(connect, "registration", side_effect=["legacy", "missing"]), \
                patch.object(connect, "change_server", side_effect=[None, ci.Issue("failed"), None]) as change:
            with self.assertRaises(ci.Issue):
                connect.setup("codex", True)
            change.assert_called_with("codex", "add", connect.LEGACY_SERVER)
            self.assertFalse(any(p.exists() for p in connect.files("codex")))

    def test_first_task_detects_standalone_suites_and_registers_only_on_start(self):
        saved = ci.project_file(self.id)
        saved.unlink()
        for name in ["tests/cli.test.mjs", "console/tests/ui.test.mjs", "console/tests/security-extract.test.py"]:
            path = self.repo / name
            path.parent.mkdir(exist_ok=True, parents=True)
            path.touch()
        self.assertEqual([s["run"] for s in ci.detect(self.repo)["steps"]], [
            "node --test tests/*.test.mjs console/tests/*.test.mjs",
            "python3 console/tests/security-extract.test.py"])
        plan = self.call("plan")
        self.assertEqual(plan["registration"], "on_start")
        self.assertEqual([c["image"] for c in plan["checks"]], ["node:22-bookworm", "python:3.13-bookworm"])
        self.assertFalse(saved.exists())
        uid = plan["request_id"]
        with patch.object(chat.work, "verify_login", side_effect=ci.Issue("login")), self.assertRaises(ci.Issue):
            self.call("start", request_id=uid, prompt="test")
        self.assertFalse(saved.exists())

        def launch(directory, payload):
            self.assertEqual(chat.work.project_for(payload["project"])["config"], ci.detect(self.repo))
            ci.write(directory / "run.json", dict(origin="chat", id=uid, status="Passed",
                     project=self.id, client="codex", cleaned=True))

        with patch.object(chat.work, "verify_login"), patch.object(chat, "launch", side_effect=launch) as start:
            for _ in range(2):
                self.assertEqual(self.call("start", request_id=uid, prompt="test")["run_id"], uid)
                self.client = chat.Chat("codex")
            start.assert_called_once()
        self.assertEqual(self.call("plan")["registration"], "saved")
        self.assertEqual(self.call("status", run_id=uid)["status"], "Passed")

    def test_standalone_node_suite_installs_declared_shell_dependency(self):
        (self.repo / "tests").mkdir()
        (self.repo / "tests/cli.test.mjs").touch()
        (self.repo / "scripts").mkdir()
        (self.repo / "scripts/read.sh").write_text("jq . file")
        ci.git(self.repo, "add", "scripts/read.sh")
        run = ci.detect(self.repo)["steps"][0]["run"]
        self.assertIn("install -y -qq jq", run)
        self.assertTrue(run.endswith("node --test tests/*.test.mjs"))

    def test_new_project_never_saves_placeholder_or_stale_plan(self):
        saved = ci.project_file(self.id)
        saved.unlink()
        with self.assertRaisesRegex(ci.Issue, "No tests detected"):
            self.call("plan")
        ci.write(self.repo / ".kiln-ci.yml", self.config)
        uid = self.call("plan")["request_id"]
        ci.write(self.repo / ".kiln-ci.yml", dict(steps=[dict(self.step, run="changed")]))
        with self.assertRaisesRegex(ci.Issue, "Preview"):
            self.call("start", request_id=uid, prompt="hello")
        self.assertFalse(saved.exists())
        pending = chat.project_at(str(self.repo), discover=True)
        ci.write(saved, self.project)
        with self.assertRaisesRegex(ci.Issue, "Preview"):
            chat.register_new(pending)
        self.assertEqual(ci.load(saved), self.project)
        self.assertEqual(self.call("plan")["registration"], "saved")

    def test_automatic_registration_requires_real_git_root_and_commit(self):
        folder = self.repo / "nested"
        folder.mkdir()
        (folder / "go.mod").touch()
        with self.assertRaises(ci.Issue):
            chat.project_at(str(folder), discover=True)
        ci.git(folder, "init", "-q")
        with self.assertRaises(ci.Issue):
            chat.project_at(str(folder), discover=True)
        self.assertFalse(ci.project_file(ci.project_id(folder)).exists())

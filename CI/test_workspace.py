import json
import os
import subprocess as sp
import sys
import unittest
from unittest.mock import patch

import tart_ci as ci
import test_local
import workspace as w


class WorkspaceTests(unittest.TestCase):
    def setUp(self):
        test_local.LocalTests.setUp(self)
        self.project = ci.project_for(self.repo, self.config)
        ci.write(ci.project_file(self.id), self.project)
        self.session = dict(mode="hybrid", repo=str(self.repo), events=str(ci.ROOT / "events"))

    def job(self, **args):
        return w.Workspace(self.project, self.directory, dict(client="codex", prompt="Test task", **args))

    def test_cli_defaults_and_validation(self):
        job = self.job()
        self.assertEqual((job.mode, job.slot), ("hybrid", "full"))
        self.assertEqual(job.record["steps"][0]["platform"], "host")
        with self.assertRaises(ci.Issue):
            self.job(mode="other")
        with self.assertRaises(ci.Issue):
            self.job(mode="isolated", step=-1)
        with self.assertRaises(ci.Issue):
            self.job(mode="isolated", repo="/tmp")

    def test_clients_never_forward_api_keys(self):
        with patch.dict(os.environ, OPENAI_API_KEY="x", ANTHROPIC_API_KEY="y", SSH_AUTH_SOCK="z"):
            for name in ("ANTHROPIC_API_KEY", "OPENAI_API_KEY", "SSH_AUTH_SOCK"):
                self.assertNotIn(name, w.client_env())
        with patch.object(w, "executable", return_value="cli"):
            for mode in ["hybrid", "isolated"]:
                args = w.client_command("codex", mode, "session")
                for flag in ["--ignore-user-config", "read-only", "shell_tool", "unified_exec", "plugins"]:
                    self.assertIn(flag, args)
                args = w.client_command("claude", mode, "session")
                self.assertEqual(args[args.index("--tools")+1], "")
                self.assertIn("--strict-mcp-config", args)
                self.assertNotIn("--bare", args)
            self.assertNotIn("read-only", w.client_command("codex", "local", "session"))

    def test_unverified_authentication_stops_before_guest(self):
        job = self.job(mode="isolated")
        with patch.object(w, "verify_login", side_effect=ci.Issue("Sign in")), patch.object(job, "linux") as linux:
            result = job.run()
            linux.assert_not_called()
        self.assertEqual(result["status"], "Failed")
        self.assertTrue(result["cleaned"])

    def test_login_checks_require_subscription(self):
        with patch.object(w, "executable", return_value="cli"), patch.object(sp, "run") as command:
            command.return_value = sp.CompletedProcess([], 0, b"Logged in using ChatGPT", b"")
            w.verify_login("codex", self.repo)
            command.return_value = sp.CompletedProcess([], 0, b'{"loggedIn":true,"authMethod":"claude.ai"}', b"")
            w.verify_login("claude", self.repo)
            command.return_value = sp.CompletedProcess([], 0, b'{"loggedIn":true,"authMethod":"apiKey"}', b"")
            for client in w.CLIENTS:
                with self.assertRaises(ci.Issue):
                    w.verify_login(client, self.repo)

    def test_hybrid_confines_edits(self):
        (self.repo / "escape").symlink_to(ci.ROOT)
        (self.repo / ".gitignore").write_text("secret")
        (self.repo / "secret").write_text("dummy")
        for path in ("../file", ".git/config", ".env.local", ".claude/hooks", "/etc/passwd", "escape/events", "secret"):
            with self.assertRaises(ci.Issue, msg=path):
                w.hybrid(self.repo, "read", dict(path=path))
        w.hybrid(self.repo, "create", dict(path="sub/a file", text="works"))
        self.assertEqual(w.hybrid(self.repo, "read", dict(path="sub/a file")), "works")
        with self.assertRaises(FileExistsError):
            w.hybrid(self.repo, "create", dict(path="sub/a file", text="oops"))
        with self.assertRaises(ci.Issue):
            w.hybrid(self.repo, "edit", dict(path="file", before="stale", after="oops"))
        self.assertEqual((self.repo / "file").read_text(), "v1")

    def test_mcp_rejects_cross_mode_and_extra_parameters(self):
        for mode, name in [("isolated", "edit"), ("isolated", "guest"), ("hybrid", "guest"), ("hybrid", "edit")]:
            result = w.respond(dict(self.session, mode=mode), "tools/call", dict(name=name, arguments=dict(repo="/tmp")))
            self.assertTrue(result["isError"])
        result = w.respond(dict(mode="isolated"), "tools/list", {})
        self.assertEqual([t["name"] for t in result["tools"]], ["guest"])

    def test_real_stdio_transport_hybrid(self):
        session = ci.ROOT / "session"
        ci.write(session, self.session)
        requests = [dict(id=1, method="initialize", params={"protocolVersion": "2025-06-18"}),
                    dict(method="notifications/initialized"),
                    dict(id=2, method="tools/call", params=dict(name="edit", arguments=dict(path="file", before="v1", after="v2")))]
        result = sp.run([sys.executable, "-I", w.SCRIPT, "serve", session], text=True, timeout=10, check=True,
                        input="".join(json.dumps(item)+"\n" for item in requests), capture_output=True)
        first, second = [json.loads(line) for line in result.stdout.splitlines()]
        self.assertEqual(first["result"]["protocolVersion"], "2025-06-18")
        self.assertEqual(second["id"], 2)
        self.assertEqual((self.repo / "file").read_text(), "v2")

    def test_hybrid_snapshots_after_edits_and_runs_configured_step(self):
        job = self.job()
        def edit():
            (self.repo / "file").write_text("edited")
        def linux(step, folder, env, state):
            job.guest_tick(folder)
            self.assertEqual((job.source / "file").read_text(), "edited")
            self.assertEqual(step["run"], self.step["run"])
        with patch.object(w, "verify_login"), patch.object(job, "start_client", side_effect=edit), \
                patch.object(job, "completed", return_value=True), patch.object(job, "linux", side_effect=linux):
            result = job.run()
        self.assertTrue(result["cleaned"])
        self.assertEqual([s["status"] for s in result["steps"]], ["Passed", "Passed"])

    def test_isolated_excludes_secrets_and_does_not_run_saved_commands(self):
        (self.repo / ".env").write_text("dummy")
        job = self.job(mode="isolated")
        job.capture()
        self.assertFalse(job.config["cache"])
        self.assertFalse((job.source / ".env").exists())
        self.assertFalse((job.source / ".git").exists())
        self.assertNotIn("cat file", job.planned_steps()[0]["run"])
        self.assertIn("git diff", job.planned_steps()[0]["run"])

    def test_cancel_stops_client_and_removes_session(self):
        job = self.job(mode="local")
        def cancel():
            (job.dir / "cancel").touch()
            return False
        command = [sys.executable, "-c", "import time;time.sleep(30)"]
        with patch.object(w, "client_command", return_value=command), patch.object(w, "verify_login"), \
                patch.object(job, "completed", side_effect=cancel):
            result = job.run()
        self.assertIsNotNone(job.proc.poll())
        self.assertFalse((job.dir / "session.json").exists())
        self.assertEqual(result["status"], "Cancelled")
        self.assertTrue(result["cleaned"])

    def proposal(self):
        job = self.job(mode="isolated")
        job.capture()
        data = b"diff --git a/file b/file\n--- a/file\n+++ b/file\n@@ -1 +1 @@\n-v1\n\\ No newline at end of file\n+v2\n"
        (job.dir / "review.patch").write_bytes(data)
        job.record.update(cleaned=True, patch=w.hashlib.sha256(data).hexdigest())
        job.save()
        return job.dir.name, job.record["patch"]

    def test_patch_is_explicit_and_must_match_review(self):
        uid, digest = self.proposal()
        self.assertIn("+v2", w.review("patch", uid, None)["text"])
        with self.assertRaises(ci.Issue):
            w.review("apply", uid, "other")
        self.assertEqual((self.repo / "file").read_text(), "v1")
        w.review("apply", uid, digest)
        self.assertEqual((self.repo / "file").read_text(), "v2\n")
        with self.assertRaises(ci.Issue):
            w.review("apply", uid, digest)

    def test_patch_conflicts_can_be_discarded(self):
        uid, digest = self.proposal()
        (self.repo / "other").write_text("concurrent change")
        with self.assertRaises(ci.Issue):
            w.review("apply", uid, digest)
        w.review("discard", uid, digest)
        self.assertEqual((self.repo / "file").read_text(), "v1")
        self.assertFalse((self.directory / "review.patch").exists())

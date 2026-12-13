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
                self.assertIn("--ignore-user-config", args)
                self.assertEqual(args[args.index("--sandbox") + 1], "read-only")
                self.assertEqual([args[i-1] for i, arg in enumerate(args) if arg == "code_mode_host"],
                                 ["--enable"])
                for flag in ("shell_tool", "unified_exec", "plugins", "hooks", "computer_use"):
                    self.assertEqual(args[args.index(flag) - 1], "--disable")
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

    def test_npm_public_dependencies_only(self):
        job = self.job()
        manifest = self.repo / "package.json"
        with patch.object(job, "npm_guest") as guest:
            for bad in ["file:../other", "https://example.com/package", "git+ssh://example.com/repo"]:
                ci.write(manifest, dict(dependencies={"example": bad}))
                with self.assertRaises(ci.Issue):
                    job.npm("check", "package.json")
            ci.write(manifest, dict(dependencies={"@scope/name": "^1.0.0"}))
            for path in ("../package.json", "file", ".env/package.json"):
                with self.assertRaises(ci.Issue):
                    job.npm("lock", path)
            (self.repo / ".npmrc").touch()
            with self.assertRaises(ci.Issue):
                job.npm("check", "package.json")
            (self.repo / ".npmrc").unlink()
            ci.write(self.repo / "package-lock.json", dict(lockfileVersion=3, packages={
                "": {}, "node_modules/pkg": {"resolved": "https://private.example.test/pkg"}}))
            with self.assertRaises(ci.Issue):
                job.npm("check", "package.json")
            guest.assert_not_called()
        for mode, action in [("isolated", "check"), ("hybrid", "publish")]:
            result = w.respond(dict(self.session, mode=mode), "tools/call", dict(
                name="npm", arguments=dict(action=action, path="package.json")))
            self.assertTrue(result["isError"])

    def test_npm_check_and_verified_lock_with_concurrent_changes(self):
        job = self.job()
        directory = self.repo / "example folder"
        directory.mkdir()
        raw = "example folder/package.json"
        manifest = self.repo / raw
        lock = directory / "package-lock.json"
        deps = {"@scope/name": "1.0.0"}
        ci.write(manifest, dict(dependencies=deps))
        def guest(action, source, output):
            if action == "check":
                self.assertEqual([p.name for p in source.iterdir()], ["names.json"])
                ci.write(output / "versions.json", {"@scope/name": "2.0.0"})
            else:
                self.assertEqual(ci.load(source / "package.json"), {"dependencies": deps})
                ci.write(output / "package-lock.json", dict(lockfileVersion=3, packages={"": dict(dependencies=deps)}))
        with patch.object(job, "npm_guest", side_effect=guest):
            self.assertEqual(json.loads(job.npm("check", raw))["@scope/name"]["latest"], "2.0.0")
            self.assertFalse(lock.exists())
            self.assertIn("Changed: True", job.npm("lock", raw))
            self.assertIn("Changed: False", job.npm("lock", raw))
        def race(*args):
            guest(*args)
            lock.write_text("concurrent edit")
        with patch.object(job, "npm_guest", side_effect=race), self.assertRaisesRegex(ci.Issue, "Lockfile changed"):
            job.npm("lock", raw)
        self.assertEqual(lock.read_text(), "concurrent edit")

    def test_npm_request_failure_is_not_a_successful_task(self):
        job = self.job()
        args = dict(action="check", path="package.json")
        ci.write(job.dir / "fixture.npm", args)
        with patch.object(job, "npm", side_effect=ci.Issue("offline")):
            job.npm_requests()
        self.assertEqual(ci.load(job.dir / "fixture.reply"), dict(error="offline"))
        (job.dir / "tool-calls").write_text("read")
        job.proc = sp.CompletedProcess([], 0)
        with patch.object(job.proc, "poll", create=True, return_value=0):
            with self.assertRaisesRegex(ci.Issue, "Unresolved npm"):
                job.completed()
            ci.write(job.dir / "retry.npm", args)
            with patch.object(job, "npm", return_value="{}"):
                job.npm_requests()
            self.assertTrue(job.completed())

    def test_npm_cache_only_for_fixed_commands_and_respects_opt_out(self):
        job = self.job()
        with patch.object(job, "run_container") as runner:
            for enabled in (True, False):
                job.config["cache"] = enabled
                job.npm_guest("lock", job.source, job.dir)
                spec = runner.call_args.args[0]
                self.assertEqual("/cache/_cacache" in [m["guest"] for m in spec["mounts"]], enabled)
                self.assertTrue(spec["mounts"][0]["readOnly"])
                self.assertIn("npm ci --ignore-scripts", spec["command"][-1])
                self.assertNotIn(str(self.repo), json.dumps(spec))

    def test_npm_relay_uses_fixed_registry_and_closes_on_failure(self):
        job = self.job()
        job.source.mkdir()
        def fail(spec, output, state, auxiliary):
            auxiliary(None)
            auxiliary("192.168.64.2")
            auxiliary("192.168.64.2")
            self.assertEqual(ci.load(job.source / "registry"), dict(host="192.168.64.1", port=10443))
            self.assertEqual([m["guest"] for m in spec["mounts"]], ["/source", "/results"])
            raise ci.Cancelled("stopped")
        with patch.object(ci, "Relay") as relay, patch.object(job, "run_container", side_effect=fail):
            relay.return_value.host = "192.168.64.1"
            relay.return_value.port = 10443
            with self.assertRaises(ci.Cancelled):
                job.npm_guest("check", job.source, job.dir)
            relay.assert_called_once_with("192.168.64.2", ("registry.npmjs.org", 443))
            relay.return_value.close.assert_called_once_with()

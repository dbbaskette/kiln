import io
import json
import unittest
from unittest.mock import patch
import test_local
import kiln_ci as ci
import verify


class VerifyTests(unittest.TestCase):
    def setUp(self):
        test_local.LocalTests.setUp(self)
        self.project = ci.project_for(self.repo, self.config)
        ci.write(ci.project_file(self.id), self.project)
        (self.repo / "file").write_text("v2\n")
        for name, mock in [
            ("clients", patch.object(verify.work, "dispatch", return_value={"codex": "ready", "claude": "ready"})),
            ("ask", patch.object(verify, "ask", return_value=dict(verdict="pass", summary="OK", findings=[]))),
            ("linux", patch.object(ci.Pipeline, "linux")),
        ]:
            setattr(self, name, mock.start())
            self.addCleanup(mock.stop)

    def check_run(self, **kwargs):
        return verify.run(self.project, dict(author="codex", **kwargs))

    def test_after_task(self):
        verify.settings(self.id, dict(scope="project", settings=dict(trigger="after-task", reviewer="none")))
        job = verify.work.Workspace(
            self.project, self.directory, dict(client="codex", mode="local", prompt="fixture")
        )
        with patch.object(job, "execute"), patch.object(verify, "run", wraps=verify.run) as followup:
            result = job.run()
        followup.assert_called_once()
        self.assertEqual(result["verifyStatus"], "Passed")
        self.assertTrue((ci.ROOT / "runs" / result["verifyID"] / "verification.json").exists())
        self.ask.assert_not_called()

    def test_settings_reviewer_keeps_other_defaults_and_project_overrides(self):
        verify.settings(self.id, dict(scope="global", settings=dict(depth="quick", trigger="before-merge")))
        verify.settings(self.id, dict(scope="project", settings=dict(reviewer="none")))
        before = verify.dispatch("verify-policy", "global")["defaults"]
        with patch("sys.stdin", io.StringIO(json.dumps(dict(reviewer="claude")))):
            verify.dispatch("verify-settings", "global")
        after = verify.policies(self.id)
        self.assertEqual(after["defaults"], dict(before, reviewer="claude"))
        self.assertEqual(after["settings"]["reviewer"], "none")
        self.assertEqual(verify.policies("b"*32)["settings"]["reviewer"], "claude")
        with patch("sys.stdin", io.StringIO(json.dumps(dict(reviewer="other")))), self.assertRaises(ci.Issue):
            verify.dispatch("verify-settings", "global")
        self.assertEqual(verify.policies(self.id), after)

    def test_choice(self):
        self.assertEqual(verify.choose("auto", "codex", ["codex"]), "codex")
        self.assertEqual(verify.choose("auto", "claude", ["claude", "codex"]), "codex")
        self.assertEqual(verify.choose("same", "claude", ["claude", "codex"]), "claude")
        self.assertIsNone(verify.choose("auto", "human", []))
        with self.assertRaises(ci.Issue):
            verify.choose("claude", "codex", ["codex"])

    def test_review_and_checks_only(self):
        r = self.check_run(reviewOnly=True)
        self.assertEqual(r["verification"]["reviewer"], "claude")
        self.assertEqual(r["status"], "Passed")
        self.assertTrue(r["directory"].endswith(r["id"]))
        self.linux.assert_not_called()
        self.clients.reset_mock()
        r = self.check_run(options=dict(reviewer="none"))
        self.assertEqual([s["status"] for s in r["steps"]], ["Passed", "Passed"])
        self.assertEqual(r["verification"]["verdict"], "checks-only")
        self.assertTrue(r["cleaned"])
        self.clients.assert_not_called()
        self.ask.assert_called_once()

    def test_false_pass_blocked(self):
        self.linux.side_effect = ci.Issue("fixture failed")
        r = self.check_run()
        self.assertEqual(r["status"], "Failed")
        self.assertEqual(r["steps"][1]["status"], "Skipped")
        self.assertIn("fixture failed", r["verification"]["checks"])

    def test_private_and_binary_changes(self):
        (self.repo / ".env").write_text("not-a-real-password")
        (self.repo / "new").write_text("include this")
        (self.repo / "binary").write_bytes(b"\0")
        r = self.check_run(reviewOnly=True)
        self.assertEqual(r["status"], "Failed")
        self.assertEqual(sorted(r["verification"]["omitted"]), [".env", "binary"])
        prompt = self.ask.call_args[0][2]
        self.assertNotIn("not-a-real-password", prompt)
        self.assertIn("include this", prompt)

    def test_checkout_changes(self):
        def change(*args):
            (self.repo / "file").write_text("concurrent edit")
            return dict(verdict="pass", summary="OK", findings=[])

        self.ask.side_effect = change
        self.assertEqual(self.check_run()["status"], "Failed")

    def test_policy_override_and_merge(self):
        verify.settings(self.id, dict(scope="global", settings=dict(reviewer="none")))
        verify.settings(self.id, dict(scope="project", settings=dict(reviewer="same", trigger="before-merge")))
        with patch("sys.stdin", io.StringIO(json.dumps(dict(base="HEAD")))), self.assertRaises(ci.Issue):
            verify.dispatch("merge-check", self.id)
        policy = verify.settings(self.id, dict(scope="inherit"))
        self.assertEqual(policy["settings"]["reviewer"], "none")
        for settings in [dict(cycles=4), dict(focus=[]), dict(visual=True, browser="x", url="http://example.com")]:
            with self.assertRaises(ci.Issue):
                verify.validate(settings)

    def test_proposal_never_qualifies_checkout(self):
        self.ask.side_effect = [
            dict(verdict="revise", summary="revise", findings=["edit"]),
            dict(edits=[dict(path="file", before="v2", after="v3")]),
            dict(verdict="pass", summary="OK", findings=[]),
        ]
        r = self.check_run(options=dict(fixes=True, cycles=1))
        self.assertTrue(r["verification"]["proposal"])
        self.assertEqual(r["status"], "Failed")
        self.assertEqual(self.linux.call_count, 4)
        self.assertEqual((self.repo / "file").read_text(), "v2\n")
        self.assertIn("+v3", (ci.ROOT / "runs" / r["id"] / "proposal.patch").read_text())

    def test_cli_restrictions(self):
        with patch.object(verify.work, "executable", side_effect=lambda x: x):
            for provider, flag in [("codex", "--ephemeral"), ("claude", "--no-session-persistence")]:
                cmd = verify.command(provider, [])
                self.assertIn(flag, cmd)
                self.assertIn("read-only" if provider == "codex" else "dontAsk", cmd)

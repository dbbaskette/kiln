import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import assist
import kiln_ci as ci
import workspace


class AssistTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        root = patch.object(ci, "ROOT", self.root)
        root.start()
        self.addCleanup(root.stop)

    def record(self, digit, **values):
        uid = digit * 32
        record = dict(id=uid, project="demo", mode="full", started=10, status="Passed",
                      steps=[dict(name="test", status="Passed", platform="arm64")])
        record.update(values)
        ci.write(self.root / "runs" / uid / "run.json", record)
        return uid

    def test_failure_matches_history_and_log_opt_out(self):
        uid = self.record("1", status="Failed", steps=[
            dict(name="check", status="Failed", exit=3, run="private command", env={"key": "private value"})])
        self.record("2", finished=4, commit="baseline")
        self.record("3", finished=6, commit="bestMatch")
        self.record("4", finished=7, project="other", commit="wrongProject")
        self.record("5", finished=9, mode="quick", commit="wrongMode")
        self.record("6", finished=12, commit="wrongTime")
        self.record("7", finished=9, oneOff=True, commit="wrongJob")
        log = self.root / "runs" / uid / "console.log"
        log.write_text("password: private value\nconnection refused")
        request = dict(kind="failure", runID=uid, logs=True)
        prompt = assist.preview(request)["prompt"]
        self.assertIn("bestMatch", prompt)
        self.assertIn("exit: 3", prompt)
        self.assertIn("connection refused", prompt)
        self.assertNotRegex(prompt, "private|wrong|baseline")
        self.assertNotIn("connection refused", assist.preview(dict(request, logs=False))["prompt"])
        log.unlink()
        log.symlink_to(self.root / "runs" / uid / "run.json")
        self.assertIn("unavailable", assist.preview(request)["prompt"])
        with self.assertRaises(ci.Issue):
            assist.preview(dict(request, runID="../escape"))

    def test_previews_are_local_bounded_and_scrubbed(self):
        with patch.object(assist.verify, "request_text") as client:
            for kind in ("live", "pipeline", "pod", "finding"):
                evidence = ('\033[31mAuthorization: Bearer sensitive\nhttps://sensitive:pwd@example.test/log?sensitive\n'
                            'Cookie: key=sensitive; another=sensitive\n{"api_key":"sensitive"}\n'
                            '-----BEGIN PRIVATE KEY-----\nsensitive\n-----END PRIVATE KEY-----\n'
                            '/Users/sensitive/repo\nsafety\u202e\n' + "a" * 20000)
                prompt = assist.dispatch("preview", dict(kind=kind, question="token=sensitive", facts=evidence))["prompt"]
                self.assertNotRegex(prompt, "sensitive|\u202e|\033")
                self.assertIn("safety", prompt)
                self.assertIn("[truncated]", prompt)
                self.assertLessEqual(len(prompt), assist.LIMIT)
            client.assert_not_called()

    def test_unapproved_or_invalid_requests_never_start_clients(self):
        with patch.object(assist.verify, "request_text") as client:
            for payload in [dict(approved="true"), dict(approved=False), dict(approved=True, client="auto"),
                            dict(approved=True, prompt=""), dict(approved=True, prompt="a" * (assist.LIMIT + 1))]:
                request = dict(client="codex", prompt="hello")
                request.update(payload)
                with self.assertRaises(ci.Issue):
                    assist.dispatch("send", request)
            client.assert_not_called()

    def test_timeout_and_sign_in_errors_do_not_switch_clients(self):
        request = dict(client="claude", approved=True, prompt="hello")
        with patch.object(assist.verify.work, "verify_login", side_effect=subprocess.TimeoutExpired("auth", 15)) as login:
            with self.assertRaisesRegex(ci.Issue, "did not respond"):
                assist.dispatch("send", request)
            login.assert_called_once()
        job = assist.Request(self.root)
        job.deadline = 0
        with self.assertRaisesRegex(ci.Issue, "timed out"):
            job.watch()

    def test_selected_subscription_has_independent_missing_timeout_and_login_states(self):
        with patch.object(workspace, "verify_login", side_effect=subprocess.TimeoutExpired("probe", 15)) as probe:
            self.assertEqual(workspace.dispatch("clients", "claude"), {"claude": "timeout"})
            probe.assert_called_once()
            self.assertEqual(probe.call_args.args[0], "claude")
        with patch.object(workspace, "verify_login", side_effect=ci.Issue("sensitive account info")):
            with patch.object(workspace.shutil, "which", return_value=None):
                self.assertEqual(workspace.subscription_status("codex"), "missing")
            with patch.object(workspace.shutil, "which", return_value="/test"):
                self.assertEqual(workspace.subscription_status("claude"), "login")
        with self.assertRaises(ci.Issue):
            workspace.dispatch("clients", "other")

    def test_end_to_end_both_cli_protocols(self):
        # Run the production argument parser, login probe and request subprocess. Pin executable
        # discovery to a local fixture so a developer's actual subscriptions cannot be used.
        fixture = self.root / "client"
        fixture.write_text(f"#!{sys.executable}\n" + """
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
assert not any(k in os.environ for k in ('OPENAI_API_KEY', 'ANTHROPIC_API_KEY', 'SSH_AUTH_SOCK'))
assert not list(Path.cwd().iterdir())
if args == ['login', 'status']:
    print('Logged in using ChatGPT')
elif args == ['auth', 'status', '--json']:
    print(json.dumps(dict(loggedIn=True, authMethod='claude.ai')))
elif args[:2] == ['mcp', 'get']:
    print('No MCP server')
    sys.exit(1)
elif args[0] == 'exec':
    assert '--ephemeral' in args and 'read-only' in args and '--ignore-user-config' in args
    assert args[args.index('shell_tool') - 1] == '--disable'
    print('Codex:' + sys.stdin.read())
else:
    assert args[0] == '-p' and args[args.index('--tools')+1] == ''
    assert '--strict-mcp-config' in args and '--no-session-persistence' in args
    prompt = json.load(sys.stdin)['message']['content'][0]['text']
    print(json.dumps(dict(type='result', result='Claude:' + prompt)))
""")
        fixture.chmod(0o700)
        bootstrap = """
import sys
sys.path.insert(0, sys.argv.pop(1))
import kiln_ci, workspace
fixture = sys.argv.pop(1)
workspace.executable = lambda name: fixture
sys.exit(kiln_ci.main())
"""
        def run(action, payload, command="assist"):
            p = subprocess.run(
                [sys.executable, "-I", "-c", bootstrap, str(Path(ci.__file__).parent), str(fixture), command, action],
                input=json.dumps(payload), text=True, capture_output=True, timeout=15, cwd=self.root,
                env=dict(os.environ, HOME=str(self.root), KILN_CI_HOME=str(self.root),
                         OPENAI_API_KEY="fixture", ANTHROPIC_API_KEY="fixture", SSH_AUTH_SOCK="fixture"),
            )
            self.assertEqual(p.returncode, 0, p.stderr)
            return json.loads(p.stdout)

        uid = self.record("1", status="Failed")
        path = self.root / "runs" / uid / "console.log"
        path.write_text("database unavailable")
        preview = run("preview", dict(kind="failure", runID=uid, logs=True))
        self.assertIn("database unavailable", preview["prompt"])
        path.write_text("updated after review")
        for client, prefix in [("codex", "Codex:"), ("claude", "Claude:")]:
            self.assertEqual(run(client, {}, "clients"), {client: "ready"})
            self.assertEqual(run(client, {}, "connection"), {"server": "missing", "skills": False})
            self.assertFalse((self.root / ("." + client)).exists())
            result = run("send", dict(preview, client=client, approved=True))
            self.assertEqual(result["answer"], prefix + preview["prompt"])

import contextlib
import fcntl
import io
import json
import os
from pathlib import Path
import signal
import subprocess as sp
import sys
import unittest
from unittest.mock import patch

import automation
import kiln_ci as ci
import test_local
import verify
import workspace


class CommandTests(unittest.TestCase):
    pipeline = test_local.LocalTests.pipeline

    def setUp(self):
        test_local.LocalTests.setUp(self)
        self.config["cache"] = False
        self.file = self.repo / ".kiln-ci.yml"
        self.file.write_text(json.dumps(self.config))
        for sig in (signal.SIGINT, signal.SIGTERM):
            self.addCleanup(signal.signal, sig, signal.getsignal(sig))
        self.env = dict(
            os.environ,
            KILN_CI_HOME=str(ci.ROOT),
            HOME=str(ci.HOME),
            TART_HOME=str(ci.HOME / ".tart"),
            TART_CONTAINER_HOME=str(ci.STORE),
            KILN_CONTAINER_HELPER=str(ci.HOME / "missing-engine"),
        )

    def invoke(self, *args, code=0, stdin=""):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), patch.object(sys, "stdin", io.StringIO(stdin)):
            result = automation.main(["--json", *args])
        self.assertEqual(result, code, out.getvalue())
        self.assertEqual(len(out.getvalue().splitlines()), 1)
        return json.loads(out.getvalue())

    def cli(self, *args, code=0):
        result = sp.run(
            [sys.executable, "-I", "-B", Path(__file__).with_name("kiln").resolve(), *args, "--json"],
            cwd=self.repo,
            env=self.env,
            input="",
            text=True,
            capture_output=True,
            timeout=20,
        )
        self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        return json.loads(result.stdout)

    def test_schema_matches_commands_and_usage_errors(self):
        data = self.cli("schema")
        rows = {r["command"]: r for r in data["commands"]}
        self.assertIn("stack up", rows)
        self.assertIn("workspace run", rows)
        self.assertIn("--detach", [a["name"] for a in rows["ci run"]["arguments"]])
        self.assertIn("error", self.cli("ci", "run", "--mode", "oops", code=2))
        self.assertEqual(self.cli("doctor")["home"], str(ci.ROOT))
        self.assertFalse(ci.ROOT.exists())

    def test_preview_no_secrets_no_auto_save_and_no_placeholder(self):
        self.config.update(
            services=dict(db=dict(image="postgres", port=5432, env={"PASSWORD": "not-shared"}))
        )
        self.file.write_text(json.dumps(self.config))
        data = self.cli("ci", "plan")
        self.assertEqual(data["registration"], "on_start")
        self.assertNotIn("not-shared", str(data))
        self.assertNotIn("cat file", str(data))
        self.assertEqual(self.cli("workspace", "plan")["mode"], "hybrid")
        self.assertFalse(ci.project_file(self.id).exists())
        self.file.unlink()
        self.assertIn("No tests", self.cli("ci", "run", code=2)["error"])
        self.assertFalse(ci.project_file(self.id).exists())
        self.assertFalse(self.cli("ci", "plan", "--mode", "scan")["checks"][0]["services"])

    def test_pipeline_migration_preserves_saved_plans_and_scan_policy(self):
        old = self.file.with_name(".tart-ci.yml")
        self.file.rename(old)
        legacy = dict(self.config, security="block")
        old.write_text(json.dumps(legacy))
        checks = self.cli("ci", "plan")["checks"]
        self.assertEqual([c["name"] for c in checks], ["Trivy security scan", self.step["name"]])
        self.assertEqual(automation.project(self.repo, "scan")["config"]["security"], "block")
        self.assertFalse(ci.project_file(self.id).exists())
        current = dict(steps=[dict(self.step, name="Kiln only")], security="report")
        self.file.write_text(json.dumps(current))
        self.assertEqual(self.cli("ci", "plan", "--mode", "quick")["checks"][0]["name"], "Kiln only")
        self.assertEqual(automation.project(self.repo, "scan")["config"]["security"], "report")
        self.assertEqual(self.cli("workspace", "plan")["environments"][0]["name"], "Kiln only")
        self.assertEqual(ci.scan_config(self.repo), current)
        self.assertEqual(ci.dispatch("detect", str(self.repo), "quick")["config"], current)
        self.assertFalse(ci.project_file(self.id).exists())
        ci.dispatch("add", str(self.repo), "quick")
        self.file.unlink()
        self.assertEqual(self.cli("ci", "plan", "--mode", "quick")["checks"][0]["name"], "Kiln only")
        self.assertEqual(ci.detect(self.repo)["security"], "block")

    def test_invalid_new_pipeline_cannot_fall_back_to_old_or_inferred_checks(self):
        old = self.file.with_name(".tart-ci.yml")
        old.write_text(self.file.read_text())
        self.file.write_text("steps: []")
        for mode in ("quick", "scan"):
            with self.assertRaises(ci.Issue):
                automation.project(self.repo, mode)
        self.file.unlink()
        self.file.symlink_to(old)
        for mode in ("full", "scan"):
            self.assertIn(".kiln-ci.yml", self.cli("ci", "plan", "--mode", mode, code=2)["error"])
        old.unlink()
        with self.assertRaisesRegex(ci.Issue, "regular"):
            ci.detect(self.repo)
        self.assertFalse(ci.project_file(self.id).exists())

    def test_legacy_cli_alias_uses_same_home_and_module(self):
        import tart_ci
        self.assertIs(tart_ci, ci)
        home = self.env.pop("KILN_CI_HOME")
        self.env["TART_CI_HOME"] = home
        ci.dispatch("add", str(self.repo), "quick")
        self.file.unlink()
        self.assertEqual(self.cli("ci", "plan")["registration"], "saved")
        self.env["KILN_CI_HOME"] = home
        self.env["TART_CI_HOME"] = str(self.repo / "unused")
        for name in ("kiln_ci.py", "tart_ci.py"):
            data = sp.check_output([sys.executable, "-I", "-B", Path(__file__).with_name(name).resolve(),
                                    "plan", self.repo, "quick"], cwd=self.repo, env=self.env, timeout=10)
            self.assertEqual(json.loads(data)[0]["name"], self.step["name"])
        self.assertFalse((self.repo / "unused").exists())

    def test_recovery_refuses_live_looking_clones_across_rename(self):
        job = self.pipeline()
        root = ci.HOME / ".tart"
        self.assertEqual(ci.vm_suite(job.dir.name), "kiln-ci-" + job.dir.name[:10])
        with patch.dict(os.environ, TART_HOME=str(root)):
            for prefix in ("kiln-ci-", "tart-ci-"):
                guest = root / "vms" / (prefix + job.dir.name[:10] + "-test-20261216123000-42-1234abcd")
                guest.mkdir(parents=True)
                with self.assertRaisesRegex(ci.Issue, "No VMs were deleted"):
                    ci.recover(job.dir)
                self.assertTrue(guest.is_dir())
                guest.rmdir()
            self.assertTrue(ci.recover(job.dir)["cleaned"])

    def test_saved_configuration_and_retry_identity(self):
        args = ["--path", str(self.repo)]
        preview = self.invoke("ci", "plan", *args)
        uid = "b" * 32
        run = ["ci", "run", *args, "--expect", preview["digest"], "--request-id", uid]
        with patch.object(ci.Pipeline, "linux") as guest:
            result = self.invoke(*run)
            self.assertTrue(result["cleaned"])
            self.assertEqual(result["status"], "Passed")
            self.file.write_text("invalid incoming project settings")
            self.assertEqual(self.invoke(*run)["id"], uid)
            guest.assert_called_once()
            self.assertEqual(self.invoke("project", "add", *args)["steps"], ["Test"])
            self.assertEqual(self.invoke("ci", "latest", *args)["id"], uid)
            self.assertEqual(self.invoke("run", "wait", uid)["commit"], result["commit"])
            self.assertEqual(len(self.invoke("run", "list", *args)), 1)
            self.invoke("ci", "run", *args, "--request-id", uid, "--mode", "quick", code=2)
            self.invoke("ci", "run", *args, "--expect", "changed", code=2)
            self.assertEqual(guest.call_count, 1)

    def test_detached_job_can_be_observed_cancelled_and_retried(self):
        ci.ROOT.mkdir(exist_ok=True)
        uid = "c" * 32
        command = ["ci", "run", "--detach", "--request-id", uid]
        with (ci.ROOT / "queue.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            result = self.cli(*command)
            self.assertEqual(result["id"], uid)
            self.assertTrue(result["accepted"])
            self.assertEqual(self.cli(*command)["id"], uid)
            self.assertTrue(self.cli("run", "wait", uid, "--timeout", "0", code=3)["timedOut"])
            self.cli("run", "recover", uid, "--yes", code=2)
            self.cli("run", "cancel", uid, code=2)
            self.assertTrue(self.cli("run", "cancel", uid, "--yes")["requested"])
            result = self.cli("run", "wait", uid, "--timeout", "10", code=130)
        self.assertTrue(result["cleaned"])
        self.assertFalse((ci.ROOT / "runs" / uid / "source").exists())
        self.assertEqual(len(self.cli("run", "list")), 1)

    def test_cleanup_failed_takes_precedence_and_interruption_is_visible(self):
        job = self.pipeline()
        self.invoke("run", "wait", job.dir.name, code=4)
        self.assertEqual(self.invoke("run", "status", job.dir.name)["status"], "Interrupted")
        self.assertTrue(self.invoke("run", "recover", job.dir.name, "--yes")["cleaned"])
        self.invoke("run", "wait", job.dir.name, code=1)
        self.assertEqual(automation.outcome(dict(status="Passed", cleaned=False)), 4)
        self.invoke("run", "status", "../../", code=2)
        self.invoke("run", "logs", "1" * 32, "--lines", "0", code=2)
        alias = job.dir.parent / ("2" * 32)
        alias.symlink_to(job.dir)
        self.invoke("run", "recover", alias.name, "--yes", code=2)

    def test_failures_logs_and_artifacts(self):
        with patch.object(ci.Pipeline, "linux", side_effect=ci.Issue("token=private-test")):
            result = self.invoke("ci", "run", "--path", str(self.repo), code=1)
        uid = result["id"]
        self.assertTrue(result["cleaned"])
        self.invoke("run", "wait", uid, code=1)
        self.assertNotIn("private-test", self.invoke("run", "logs", uid)["log"])
        out = Path(result["directory"]) / "results/01/artifacts"
        out.mkdir()
        (out / "package.zip").write_text("fixture")
        (out / "link.zip").symlink_to(self.file)
        self.assertEqual([i["name"] for i in self.invoke("run", "artifacts", uid)["items"]], ["package.zip"])
        self.assertEqual(len(self.invoke("ci", "artifacts", "--path", str(self.repo))["items"]), 1)
        self.assertTrue((Path(self.invoke("run", "evidence", uid)["message"]) / "manifest.json").exists())

    def test_worker_and_review_are_explicit(self):
        args = ["--path", str(self.repo)]
        self.invoke("workspace", "run", *args, "--client", "codex", code=2)
        self.invoke("workspace", "plan", *args, "--mode", "local", "--check", "quick", code=2)
        self.invoke("workspace", "run", *args, "--client", "codex", "--yes", code=2)
        self.assertFalse(ci.project_file(self.id).exists())
        with patch.object(workspace, "dispatch", return_value=dict(status="Passed", cleaned=True)) as launch:
            self.invoke("workspace", "run", *args, "--client", "claude", "--yes", stdin="a $(task)")
            self.assertEqual(launch.call_args.kwargs["options"]["prompt"], "a $(task)")
        with patch.object(verify, "run", return_value=dict(status="Passed", cleaned=True)) as check:
            self.invoke("verify", "run", *args)
            self.assertEqual(check.call_args.args[1]["options"], dict(reviewer="none", fixes=False))
            self.invoke("verify", "review", *args, "--reviewer", "none", code=2)
            self.invoke("verify", "review", *args, "--reviewer", "codex", "--focus", "bad", code=2)
            self.invoke(
                "verify",
                "review",
                *args,
                "--reviewer",
                "codex",
                "--focus",
                "ui, security",
                "--requirements-stdin",
                stdin="Original task",
            )
            self.assertEqual(check.call_args.args[1]["options"]["focus"], ["ui", "security"])
            self.assertEqual(check.call_args.args[1]["requirements"], "Original task")
            self.assertTrue(check.call_args.args[1]["reviewOnly"])
            self.assertEqual(check.call_args.args[1]["options"]["reviewer"], "codex")

    def test_retry_waits_for_original_job_in_foreground(self):
        p = automation.project(self.repo, "full")
        digest = automation.plan_digest(p, "full")
        job = self.pipeline()
        job.record.update(status="Running", planDigest=digest)
        finished = dict(job.record, status="Failed", cleaned=True)
        with (
            patch.object(automation, "read_run", side_effect=[job.record, finished]),
            patch.object(automation.time, "sleep"),
            patch.object(ci, "run_project") as launch,
        ):
            self.invoke("ci", "run", "--path", str(self.repo), "--request-id", job.dir.name, code=1)
            launch.assert_not_called()

    def test_one_off_is_guest_only_without_grants_or_registration(self):
        args = ["ci", "exec", "--path", str(self.repo)]
        self.invoke(*args, code=2, stdin="test")
        self.invoke(*args, "--base", "private-guest", code=2, stdin="test")
        self.invoke(*args, "--image", "alpine", "--artifact", "../oops", code=2, stdin="test")
        data = self.invoke(*args, "--image", "alpine", "--dry-run", stdin="test")
        self.assertEqual(data["registration"], "none")
        with patch.object(ci.Pipeline, "linux", side_effect=ci.Issue("fixture")) as guest:
            result = self.invoke(*args, "--image", "alpine", stdin="echo hello", code=1)
            self.assertEqual(guest.call_args.args[0]["run"], "echo hello")
        self.assertTrue(result["oneOff"])
        self.assertFalse((Path(result["directory"]) / "replay").exists())
        self.assertFalse(ci.project_file(self.id).exists())

    def test_stack_and_discovery_compatibility(self):
        (self.repo / "compose.yaml").write_text(
            json.dumps(dict(services=dict(web=dict(image="nginx:alpine"))))
        )
        self.assertIn("digest", self.cli("stack", "plan", "--path", str(self.repo)))
        self.assertEqual(self.cli("stack", "list"), [])
        self.assertIsInstance(self.cli("discover", "list"), dict)
        self.assertEqual(self.cli("vm", "golden"), [])

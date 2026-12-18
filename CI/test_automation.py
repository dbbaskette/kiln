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

    def test_affected_end_to_end_selection_and_plan_guard(self):
        self.config.update(steps=[dict(self.step, name="Web", paths=["ui"]),
                                  dict(self.step, name="API", paths=["api"], when="full"),
                                  dict(self.step, name="Common")])
        self.file.write_text(json.dumps(self.config))
        ci.git(self.repo, "branch", "-M", "main")
        ci.git(self.repo, "add", ".")
        ci.git(self.repo, "-c", "user.name=CI", "-c", "user.email=ci@example.test", "commit", "-qm", "pipeline")
        ci.git(self.repo, "checkout", "-qb", "feature/test")
        (self.repo / "ui").mkdir()
        (self.repo / "ui/new").write_text("v2")
        plan = self.cli("ci", "plan", "--mode", "affected")
        self.assertEqual([s["name"] for s in plan["checks"]], ["Web", "Common"])
        self.assertEqual(plan["impact"]["omitted"], ["API"])
        self.assertEqual(plan["checks"][0]["reason"], "ui")
        (self.repo / "unknown").write_text("")
        self.assertEqual(len(self.cli("ci", "plan", "--mode", "affected")["checks"]), 3)
        self.cli("ci", "run", "--mode", "affected", "--expect", plan["digest"], code=2)
        (self.repo / "unknown").unlink()
        with patch.object(ci.Pipeline, "linux") as launch, patch.dict(os.environ, {
                "KILN_INITIATOR":"codex", "CODEX_THREAD_ID":"private-session"}):
            result = self.invoke("ci", "run", "--path", str(self.repo), "--mode", "affected",
                                 "--expect", plan["digest"], "--reason", "edit")
        self.assertEqual(result["trigger"], "edit")
        self.assertEqual(launch.call_count, 2)
        self.assertEqual(result["initiator"], "Codex")
        self.assertEqual(len(result["sessionTag"]), 10)
        self.assertNotIn("private-session", json.dumps(result))
        self.assertTrue(result["cleaned"])
        self.assertEqual(result["mode"], "affected")
        report = self.cli("run", "insights")
        self.assertEqual(report["totals"]["omitted"], 1)
        self.assertEqual(report["agents"][0]["name"], "Codex")
        self.assertEqual(len(self.cli("ci", "plan", "--mode", "full")["checks"]), 3)
        self.config["security"] = "block"
        self.file.write_text(json.dumps(self.config))
        self.assertTrue(self.cli("ci", "plan", "--mode", "affected")["checks"][0]["trivy"])
        self.config["steps"][0]["paths"] = ["../outside"]
        self.file.write_text(json.dumps(self.config))
        self.cli("ci", "plan", "--mode", "affected", code=2)

    def test_insights_and_mixed_results(self):
        import insights
        import failures
        step = dict(name="Integration", platform="arm64", status="Failed", image="maven:3")
        failed = dict(id="x", name="demo", project="p", mode="quick", started=100, admitted=103,
                      finished=110, status="Failed", fingerprint="same", cleaned=True, steps=[step])
        passed = dict(failed, id="y", status="Passed", steps=[dict(step, status="Passed")])
        group = failures.report([failed, passed])[0]
        self.assertEqual(group["mixedResults"], 1)
        self.assertEqual(group["items"][0]["passingRun"], "y")
        self.assertNotIn("mixedResults", failures.report([failed, dict(passed, fingerprint="other")])[0])
        report = insights.summary([failed, passed, dict(passed, status="Cancelled"),
                                   dict(passed, mode="environment")], 7, now=200)
        self.assertEqual(report["totals"]["wait"], 6)
        self.assertEqual(report["daily"][0]["failed"], 1)
        self.assertEqual(report["projects"][0]["count"], 2)
        self.assertEqual(insights.summary([failed], 7, now=800000)["projects"], [])
        with patch.dict(os.environ, {"CLAUDECODE":"1"}, clear=True):
            self.assertEqual(insights.attribution("quick")["initiator"], "Claude")

    def test_failure_history_includes_retained_runs_and_no_raw_logs(self):
        for index in range(103):
            uid = f"{index:032x}"
            directory = self.directory.parent / uid
            step = dict(name="Integration", platform="arm64", status="Failed", image="maven:3")
            ci.write(directory / "run.json", dict(id=uid, name="tmp", project="tmp", mode="quick",
                     sourceName="Video", sourceID="original", started=index, finished=index+10,
                     status="Failed", cleaned=True, steps=[step]))
            (directory / "console.log").write_text("private value: ERROR: permission denied to create role")
        report = self.invoke("run", "failures")
        self.assertEqual(len(report), 1)
        self.assertEqual(report[0]["category"], "Database")
        self.assertEqual(len(report[0]["items"]), 103)
        self.assertEqual(report[0]["items"][0]["started"], 102)
        self.assertEqual(report[0]["items"][-1]["project"], "Video")
        self.assertNotIn("private value", json.dumps(report))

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

    def test_generate_review_write_and_edit_end_to_end(self):
        import pipelines
        self.file.unlink()
        (self.repo / "pom.xml").write_text("<spring-boot>postgresql pgvector spring-kafka redis</spring-boot>")
        proposal = self.cli("ci", "generate")
        self.assertFalse(self.file.exists())
        self.assertFalse(ci.project_file(self.id).exists())
        expected = proposal["pipeline"]
        self.assertEqual(set(expected["services"]), {"postgres", "redis", "kafka"})
        self.assertEqual(expected["services"]["postgres"]["image"], "pgvector/pgvector:pg17")
        self.assertIn("SPRING_DATASOURCE_URL", expected["steps"][1]["run"])
        self.assertTrue(expected["cache"])
        self.assertEqual(expected["security"], "report")
        self.cli("ci", "generate", "--write", "--expect", "stale", code=2)
        self.assertFalse(self.file.exists())
        self.cli("ci", "generate", "--write", "--expect", proposal["digest"])
        self.assertEqual(ci.detect(self.repo), expected)
        self.assertNotIn("config", ci.load(ci.project_file(self.id)))
        quick = self.cli("ci", "plan", "--mode", "quick")
        self.assertEqual(quick["checks"][0]["services"], [])
        full = self.cli("ci", "plan")
        self.assertTrue(full["checks"][0]["trivy"])
        self.assertEqual(full["checks"][-1]["services"], ["kafka", "postgres", "redis"])
        self.assertEqual(self.cli("ci", "plan", "--mode", "release")["checks"][-1]["name"], "Maven package")
        draft = ci.dispatch("edit-pipeline", str(self.repo), "quick")
        change = dict(json.loads(draft["text"]), base="My Private Mac", linuxBase="Private Linux")
        change["steps"][0]["name"] = "Updated in editor"
        with patch.object(sys, "stdin", io.StringIO(json.dumps(dict(revision=draft["revision"], config=change)))):
            ci.dispatch("save-pipeline", str(self.repo), "quick")
        self.assertNotIn("Private", self.file.read_text())
        self.assertEqual(workspace.project_for(self.id)["config"], change)
        self.assertIn("Updated in editor", self.file.read_text())
        approved = ci.dispatch("preview", self.id, "quick")
        self.file.write_text(self.file.read_text().replace("Updated in editor", "New branch"))
        self.assertEqual(self.cli("ci", "plan", "--mode", "quick")["checks"][0]["name"], "New branch")
        self.assertEqual(self.cli("workspace", "plan")["environments"][0]["name"], "New branch")
        with self.assertRaisesRegex(ci.Issue, "changed"):
            ci.dispatch("run", self.id, "quick", approved["digest"])
        with self.assertRaisesRegex(ci.Issue, "changed"):
            pipelines.save(self.repo, draft["revision"], change)
        self.assertIn("New branch", self.file.read_text())

    def test_pipeline_draft_preserves_existing_files_and_local_settings(self):
        import pipelines
        self.file.unlink()
        ci.write(ci.project_file(self.id), ci.project_for(self.repo, dict(self.config, base="Local Mac")))
        before = ci.project_file(self.id).read_bytes()
        proposal = pipelines.draft(self.repo, generate=True)
        self.assertFalse(self.file.exists())
        self.assertEqual(ci.project_file(self.id).read_bytes(), before)
        with self.assertRaises(ci.Issue):
            pipelines.save(self.repo, proposal["revision"], json.loads(proposal["text"]))
        local = pipelines.draft(self.repo)
        self.assertEqual(json.loads(local["text"])["base"], "Local Mac")
        original = self.repo / "original"
        original.write_text(json.dumps(self.config))
        self.file.symlink_to(original)
        with self.assertRaisesRegex(ci.Issue, "regular"):
            pipelines.save(self.repo, local["revision"], self.config)
        self.assertEqual(original.read_text(), json.dumps(self.config))
        self.file.unlink()
        self.file.write_text("steps: []")
        with self.assertRaises(ci.Issue):
            pipelines.draft(self.repo, generate=True)
        self.assertTrue(pipelines.status(ci.load(ci.project_file(self.id)))["pipelineError"])
        self.file.write_text("# preserved comment\nsteps:\n- name: branch\n  image: alpine\n  run: echo ok\n")
        draft = pipelines.draft(self.repo)
        self.assertEqual(json.loads(draft["text"])["steps"][0]["name"], "branch")
        pipelines.save(self.repo, draft["revision"], json.loads(draft["text"]))
        self.assertIn("# preserved comment", self.file.read_text())

    def test_generate_node_and_vm_placement(self):
        self.file.unlink()
        ci.write(self.repo / "package.json", dict(scripts=dict(test="test", build="build"),
                                                 dependencies={"pg": "8", "ioredis": "1"}))
        (self.repo / "Package.swift").touch()
        checks = self.cli("ci", "generate")["pipeline"]
        self.assertEqual(set(checks["services"]), {"postgres", "redis"})
        self.assertEqual({step["when"] for step in checks["steps"]}, {"quick", "full", "release"})
        self.assertTrue(all(step["platform"] == ("macos" if "Swift" in step["name"] or "Mac" in step["name"]
                                                 else "arm64") for step in checks["steps"]))
        self.assertNotIn("publish", str(checks))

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
        self.assertIn("Restore .kiln-ci.yml", self.cli("ci", "plan", "--mode", "quick", code=2)["error"])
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
            self.assertIn(".kiln-ci.yml", self.invoke("project", "add", *args, code=2)["error"])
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

    def test_one_off_services_are_explicit_and_private(self):
        args = ["ci", "exec", "--path", str(self.repo), "--image", "alpine", "--dry-run"]
        self.config["services"] = {"db": dict(image="private", port=1234)}
        ci.write(ci.project_file(self.id), ci.project_for(self.repo, self.config))
        before = ci.project_file(self.id).read_bytes()
        self.assertEqual(self.invoke(*args, stdin="true")["checks"][0]["services"], [])
        plan = self.invoke(*args, "--service", "pgvector:16", "--postgres-db", "app_test",
                           "--postgres-user", "owner", "--service", "valkey", stdin="true")
        self.assertEqual(plan["checks"][0]["serviceImages"],
                         {"postgres": "pgvector/pgvector:pg16", "valkey": "valkey/valkey:9-alpine"})
        self.assertEqual(plan["checks"][0]["services"], ["postgres", "valkey"])
        self.assertEqual(plan["memory"], 1152 + 2 * 640)
        self.assertNotIn("owner", str(plan))
        self.assertNotIn("private", str(plan))
        self.assertEqual(ci.project_file(self.id).read_bytes(), before)
        for extra in (["--service", "other/image"], ["--service", "postgres", "--service", "pgvector"],
                      ["--postgres-db", "db"], ["--service", "redis", "--postgres-user", "test"],
                      ["--service", "postgres", "--postgres-user", "bad name"]):
            self.invoke(*args, *extra, stdin="true", code=2)

    def test_one_off_custom_api_and_broker(self):
        args = ["ci", "exec", "--path", str(self.repo), "--image", "alpine", "--dry-run", "--service", "nats"]
        check = self.invoke(*args, "--service-container", "api=nginx:alpine,80", stdin="true")["checks"][0]
        self.assertEqual(check["servicePorts"], {"nats":4222, "api":80})
        for bad in ("nats=x,80", "api=x,65536", "../foo=x,80", "foo=x,0", "foo=-x,80"):
            self.invoke(*args, "--service-container", bad, stdin="true", code=2)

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


class CloudTests(unittest.TestCase):
    def setUp(self):
        import infra

        test_local.LocalTests.setUp(self)
        self.r = dict(
            name="dev",
            id="a" * 32,
            intel=False,
            driver="kind",
            version="1.37",
            memory=4096,
            phase="ready",
        )
        d = infra.machine(self.r)
        d.mkdir(parents=True)
        self.r["inode"] = d.stat().st_ino
        for n in ("disk.img", "config.json", "nvram.bin", ".owner"):
            (d / n).write_text(self.r["id"])
        infra.save(self.r)
        self.step = dict(
            name="Smoke", platform="kubernetes", job="smoke", manifest="test.yaml"
        )

    def test_mac_access_collision_switch_restore_and_external_edit(self):
        from argparse import Namespace
        import infra
        import kube_access as access
        import kube_config as kc

        path = self.repo / "config"
        path.write_text(
            "kind: Config\napiVersion: v1\ncontexts:\n"
            "- name: kiln-dev\n  context: {}\n"
            "current-context: kiln-dev # keep this\n"
        )

        def action(op, version=None):
            return access.action(
                self.r,
                Namespace(
                    action=op,
                    id=self.r["id"],
                    expect=version,
                    config=str(path),
                    restore_previous=False,
                ),
            )

        with (
            patch.object(infra, "info", return_value={"Running": True}),
            patch.object(access, "prepare", return_value=(6443, "CA")),
            patch.object(
                access,
                "launch",
                lambda r, a, p: a.update(server="https://127.0.0.1:12345"),
            ),
            patch.object(access, "live", return_value=True),
        ):
            first = action("connect")
            self.assertEqual(first["context"], "kiln-dev-aaaaaaaa")
            self.assertEqual(first["current"], "kiln-dev")
            second = action("switch", first["version"])
            self.assertEqual(second["previous"], first["current"])
            with self.assertRaisesRegex(ci.Issue, "changed"):
                action("restore", first["version"])
            restored = action("restore", second["version"])
            self.assertEqual(restored["current"], first["current"])
            self.assertIn("# keep this", path.read_text())
            changed = path.read_text().replace("12345", "12346")
            path.write_text(changed)
            self.assertFalse(action("status")["connected"])
            with self.assertRaisesRegex(ci.Issue, "edited"):
                action("disconnect", kc.Config(path).version)
            self.assertEqual(path.read_text(), changed)
            path.write_text(changed.replace("12346", "12345"))
            action("disconnect", kc.Config(path).version)
            self.assertEqual(
                kc.Config(path).data["contexts"], [{"name": "kiln-dev", "context": {}}]
            )
            self.assertFalse(self.r["autoAccess"])

    def test_kubeconfig_safety_and_empty_default(self):
        import kube_config as kc
        import kube_access as access

        path = self.repo / "nested" / "config"
        cfg = kc.Config(path)
        a = dict(name="kiln-dev", server="https://127.0.0.1:12345", ca="public")
        a["records"] = access.records(self.r, a)
        cfg.change(a["name"], a["records"])
        cfg.commit()
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        cfg = kc.Config(path)
        self.assertEqual(cfg.current, "")
        self.assertTrue(access.owned(cfg, a))
        cfg.entries(a["name"])["users"]["user"]["exec"].update(env=None, installHint="")
        self.assertTrue(access.owned(cfg, a))
        cfg.next["current-context"] = "other"
        path.write_text("kind: Config\n")
        with self.assertRaisesRegex(ci.Issue, "changed"):
            cfg.commit()
        self.assertEqual(path.read_text(), "kind: Config\n")
        for invalid in (
            "kind: Config\nusers: []\nusers: []",
            "other: doc",
            "{broken",
            "kind: Pod",
        ):
            path.write_text(invalid)
            with self.assertRaises(ci.Issue):
                kc.Config(path)
        link = self.repo / "alias"
        link.symlink_to(path)
        with self.assertRaises(ci.Issue):
            kc.Config(link)
        with patch.dict(os.environ, KUBECONFIG=str(path) + ":" + str(link)):
            with self.assertRaisesRegex(ci.Issue, "multiple"):
                access.default_config()
        with patch.object(access, "connect") as connect:
            for values in (
                dict(run="test"),
                dict(driver="docker"),
                dict(autoAccess=False),
            ):
                access.automatic(dict(self.r, **values))
            connect.assert_not_called()

    def test_project_containers_by_name_and_uid(self):
        import kube_containers as pods
        import cluster

        meta = dict(
            uid="id",
            namespace="kube-system",
            name="web",
            creationTimestamp="2026-01-01",
        )
        spec = dict(
            containers=[
                dict(name="a", image="a", env=[dict(value="private")]),
                dict(name="b", image="b"),
            ],
            initContainers=[
                dict(name="init", image="i"),
                dict(name="proxy", image="p", restartPolicy="Always"),
            ],
            ephemeralContainers=[dict(name="debug", image="e")],
        )
        status = dict(
            containerStatuses=[
                dict(
                    name="b",
                    state=dict(waiting=dict(reason="CrashLoopBackOff")),
                    restartCount=3,
                    lastState=dict(terminated=dict(reason="Error", exitCode=17)),
                ),
                dict(name="a", ready=True, state=dict(running={})),
            ]
        )
        pod = dict(kind="Pod", metadata=meta, spec=spec, status=status)
        metrics = dict(
            metadata=meta,
            timestamp="2026-01-02",
            containers=[dict(name="a", usage=dict(cpu="1200000n", memory="10240Ki"))],
        )
        result = pods.project([pod], [metrics])
        self.assertNotIn("private", json.dumps(result))
        a, b, init, sidecar, debug = result["containers"]
        self.assertEqual((a["cpu"], a["memory"], a["ready"]), (1.2, 10, True))
        self.assertEqual((b["exitCode"], b["restarts"], b["memory"]), (17, 3, None))
        self.assertEqual(
            [c["role"] for c in [init, sidecar, debug]],
            ["Init", "Sidecar", "Ephemeral"],
        )
        with patch.object(
            cluster,
            "kube",
            side_effect=[json.dumps(dict(items=[pod])), ci.Issue("Forbidden")],
        ):
            self.assertIsNone(pods.snapshot(self.r)["containers"][0]["cpu"])

    def test_infrastructure_identity_and_ownership(self):
        import infra
        from argparse import Namespace

        with patch.object(infra, "stop") as stop:
            with self.assertRaises(ci.Issue):
                infra.dispatch("delete", Namespace(name="dev", id="b" * 32))
            d = infra.machine(self.r)
            (d.parent / "foreign").mkdir()
            with self.assertRaises(ci.Issue):
                infra.remove(self.r)
            stop.assert_not_called()
            (d / ".owner").write_text("x")
            with self.assertRaises(ci.Issue):
                infra.read("dev")
            (d / ".owner").write_text(self.r["id"])
            (d / "disk.img").unlink()
            (d / "disk.img").symlink_to(self.repo / "file")
            with self.assertRaises(ci.Issue):
                infra.read("dev")
            with self.assertRaises(ci.Issue):
                infra.read("../dev")

    def test_live_budget_and_occupied_workload(self):
        import infra
        import cluster

        with patch.object(
            infra, "info", side_effect=[{"Running": True}, {"Running": False}]
        ):
            self.assertEqual(infra.reserved(), 4096)
            self.assertEqual(infra.reserved(), 0)
        with (
            patch.object(cluster, "kube", return_value='{"metadata":{}}'),
            patch.object(cluster, "load_image") as load,
        ):
            with self.assertRaisesRegex(ci.Issue, "unrelated"):
                cluster.deploy(self.r, "default", "web", "image", 80, "arm64")
            load.assert_not_called()
        for arch in ("amd64", "arm64"):
            with self.assertRaises(ci.Issue):
                cluster.load_image(self.r, "untrusted/image", arch)

    def test_namespace_trust_and_recovery(self):
        import infra
        import kube_check
        import cluster
        from unittest.mock import Mock

        job = Mock(record={"project": self.id}, dir=self.directory)
        step = dict(self.step, driver="namespace", cluster="dev")
        with (
            patch.object(infra, "info", return_value={"Running": True}),
            patch.object(kube_check, "run_one") as run,
            patch.object(cluster, "kube", return_value=""),
        ):
            with self.assertRaisesRegex(ci.Issue, "Authorize"):
                kube_check.run(job, step, {}, ci.HOME)
            run.assert_not_called()
            kube_check.grant(self.r, self.repo, False)
            kube_check.run(job, step, {}, ci.HOME)
            run.assert_called_once()
            self.assertNotIn("clusterLease", job.record)
            kube_check.grant(self.r, self.repo, True)
            self.assertEqual(infra.read("dev")["trustedProjects"], [])
        with patch.object(cluster, "kube", return_value='{"metadata":{}}') as kube:
            with self.assertRaisesRegex(ci.Issue, "ownership"):
                kube_check.clear_namespace(self.r, "test", "id")
            kube.assert_called_once()

    def test_failed_disposable_job_preserves_lease_if_cleanup_fails(self):
        import infra
        import kube_check
        import cluster
        from unittest.mock import Mock

        job = Mock(
            record={"id": self.directory.name, "project": self.id}, dir=self.directory
        )
        with (
            patch.object(
                infra,
                "provision",
                side_effect=lambda name, **kw: dict(self.r, name=name),
            ),
            patch.object(infra, "save"),
            patch.object(kube_check, "run_one", side_effect=ci.Issue("failed")),
            patch.object(cluster, "kube", return_value=""),
            patch.object(
                infra, "remove", side_effect=[ci.Issue("cleanup"), None]
            ) as remove,
        ):
            with self.assertRaisesRegex(ci.Issue, "cleanup"):
                kube_check.run(job, self.step, {}, ci.HOME)
            r = remove.call_args.args[0]
            with patch.object(infra, "read", return_value=dict(r, run="foreign")):
                with self.assertRaisesRegex(ci.Issue, "another run"):
                    kube_check.recover(job.record)
            with patch.object(infra, "read", return_value=r):
                kube_check.recover(job.record)
            self.assertNotIn("clusterLease", job.record)
            self.assertEqual(remove.call_count, 2)

    def test_manifest_matrix_and_symlink_refusal(self):
        import kube_check

        kube_check.validate(dict(self.step, versions=["1.36", "1.37"]))
        for extra in [
            dict(versions=["1.36", "1.36"]),
            dict(versions=["latest"]),
            dict(chart="foo"),
            dict(manifest="../src"),
            dict(driver="namespace", cluster="dev", memory=6144),
            dict(job="--help"),
        ]:
            with self.assertRaises(ci.Issue):
                kube_check.validate(dict(self.step, **extra))
        (self.repo / "pointer").symlink_to(self.repo / "file")
        with self.assertRaises(ci.Issue):
            kube_check.stage(self.repo, ci.HOME / "out")

    def test_overview_scoped_topology(self):
        import cluster
        import infra

        svc = dict(
            metadata=dict(name="web", uid="1"),
            kind="Service",
            spec=dict(selector=dict(app="web")),
        )
        pod = dict(
            metadata=dict(name="p", uid="2", labels=dict(app="web")),
            kind="Pod",
            spec=dict(containers=[{}]),
            status=dict(
                containerStatuses=[
                    dict(
                        state=dict(waiting=dict(reason="ImagePullBackOff")),
                        restartCount=0,
                    )
                ]
            ),
        )
        with (
            patch.object(
                cluster,
                "kube",
                side_effect=[json.dumps(dict(items=x)) for x in ([], [], [svc, pod])],
            ),
            patch.object(infra, "guest", return_value="[]"),
        ):
            items = cluster.overview(self.r, "demo")["objects"]
        self.assertEqual(items[1]["parents"], ["1"])
        self.assertEqual(items[1]["state"], "ImagePullBackOff")
        self.assertNotIn("labels", items[1])

    def test_ingress_routes_and_endpoint_uid_not_just_selectors(self):
        import cluster
        import infra

        svc = dict(kind="Service",metadata=dict(name="web",uid="s"),
                   spec=dict(selector=dict(app="web"), ports=[dict(port=80,targetPort="http")]))
        pod = dict(kind="Pod", metadata=dict(name="pod",uid="p",labels=dict(app="web")),
                   spec=dict(containers=[dict(name="app",image="web:1",env=["do-not-display"])]),
                   status=dict(phase="Running",conditions=[dict(type="Ready",status="False")]))
        ingress = dict(kind="Ingress",metadata=dict(name="external",uid="i"),
                       spec=dict(defaultBackend=dict(service=dict(name="web",port=dict(number=80)))))
        endpoints = dict(kind="EndpointSlice",metadata=dict(labels={"kubernetes.io/service-name":"web"}),
                         endpoints=[dict(targetRef=dict(kind="Pod",uid=k),conditions=dict(ready=v))
                                    for k,v in (("p",False),("stale",True))])
        with patch.object(cluster, "kube", side_effect=[json.dumps(dict(items=x))
                          for x in ([], [], [svc, pod, ingress, endpoints])]), patch.object(infra, "guest", return_value="[]"):
            result = cluster.overview(self.r, "demos")["objects"]
        self.assertEqual(result[0]["endpoints"], {"p":False})
        self.assertEqual(result[0]["parents"], ["i"])
        self.assertEqual(result[0]["ports"][0]["target"], "http")
        self.assertFalse(result[1]["podReady"])
        self.assertEqual(result[2]["routes"][0]["port"], "80")
        self.assertNotIn("do-not-display", json.dumps(result))
        self.assertEqual(len(result), 3)

    def test_platform_selection_and_explicit_unsupported(self):
        import platforms

        with patch.object(
            sp, "run", return_value=sp.CompletedProcess([], 0, '["amd64","arm64"]')
        ):
            self.assertEqual(platforms.check("demo")["selected"], "arm64")
            self.assertEqual(platforms.check("demo", "amd64")["selected"], "amd64")
        with patch.object(
            sp, "run", return_value=sp.CompletedProcess([], 0, '["amd64"]')
        ):
            self.assertEqual(platforms.check("demo")["selected"], "amd64")
            with self.assertRaises(ci.Issue):
                platforms.check("demo", "arm64")

    def test_scan_blocks_draft_and_returns_nonzero(self):
        import workflow
        import builder
        from argparse import Namespace

        args = Namespace(
            test=None,
            stack_out="demo.yml",
            cluster=None,
            workload="app",
            port=80,
            dry_run=False,
        )
        options = Namespace(path=self.repo, push=None)
        result = dict(
            status="Passed",
            cleaned=True,
            imageFindings=1,
            image="app:local",
            architecture="arm64",
        )
        with patch.object(builder, "dispatch", return_value=result):
            self.assertEqual(automation.outcome(workflow.run(args, options)), 1)
            self.assertFalse((self.repo / "demo.yml").exists())
            result["imageFindings"] = 0
            self.assertEqual(automation.outcome(workflow.run(args, options)), 0)
            with self.assertRaises(ci.Issue):
                workflow.run(args, options)

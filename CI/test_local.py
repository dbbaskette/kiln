import fcntl
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import kiln_ci as ci


class LocalTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name).resolve()
        self.repo = root / "project with spaces"
        self.repo.mkdir()
        self.id = ci.project_id(self.repo)
        self.directory = root / "ci/runs" / ("1"*32)
        self.step = dict(name="Test", image="alpine:3.22", run="cat file")
        self.config = dict(steps=[self.step])
        mock = patch.multiple(ci, ROOT=root/"ci", HOME=root, STORE=root/"store", AGENT=root/"agent", PLIST=root/"plist")
        mock.start()
        self.addCleanup(mock.stop)
        ci.git(self.repo, "init", "-q")
        (self.repo / "file").write_text("v1")
        ci.git(self.repo, "add", "file")
        ci.git(self.repo, "-c", "user.name=CI", "-c", "user.email=ci@example.test", "commit", "-qm", "initial")

    def pipeline(self):
        return ci.Pipeline(self.repo, self.config, "full", self.directory, self.id)

    def test_review_regeneration_and_digest_guard(self):
        import pipelines
        path = self.repo / ".kiln-ci.yml"
        path.write_text("# keep this comment\nsteps:\n  - name: Original\n    image: alpine:3.22\n    run: npm test\n")
        ci.dispatch("add", str(self.repo), "auto")
        draft = pipelines.draft(self.repo)
        self.assertTrue(any(item["preset"] == "pgvector" for item in draft["servicePresets"]))
        preview = ci.dispatch("preview", self.id, "quick")
        self.assertEqual(preview["checks"][0]["command"], "npm test")
        self.assertTrue(preview["branch"])
        self.assertNotIn("private", ci.review_command("echo private"))
        self.assertNotIn("command", ci.preview({"config": self.config}, "quick")["checks"][0])
        diff = pipelines.changes(self.repo, draft["revision"], self.config)["diff"]
        self.assertIn("-# keep this comment", diff)
        self.assertIn("Original", diff)
        self.assertTrue(path.read_text().startswith("# keep"))
        pipelines.save(self.repo, draft["revision"], self.config)
        with self.assertRaisesRegex(ci.Issue, "Pipeline changed"):
            ci.dispatch("run", self.id, "quick", preview["digest"])
        with self.assertRaisesRegex(ci.Issue, "Pipeline changed"):
            pipelines.changes(self.repo, draft["revision"], self.config)

    def test_failure_types_and_waits_are_independent_of_outcome(self):
        import failures
        base = dict(project="project", name="app", mode="full", started=100, status="Passed")
        step = dict(name="Test", platform="arm64", started=400, status="Failed", exit=1)
        uid = self.directory.name
        self.directory.mkdir(parents=True)
        (self.directory / "console.log").write_text("Submodules and special files require a separate checkout.")
        runs = [
            dict(base, id=uid, status="Failed", steps=[dict(status="Skipped")]),
            dict(base, id="scan", status="Failed", steps=[dict(step, trivy=True, blocked=1)], admitted=110),
            dict(base, id="both", status="Cleanup failed", steps=[step], admitted=101),
            dict(base, id="slow", steps=[dict(step, status="Passed")]),
            dict(base, id="waiting", status="Queued"),
            dict(base, id="cancel", status="Cancelled", steps=[step]),
            dict(base, id="fast", admitted=399, steps=[dict(step, status="Passed")]),
        ]
        report = {g["category"]: g for g in failures.report(runs, now=480)}
        self.assertEqual(set(report), {"Scan", "Setup", "Check", "Cleanup", "Delay"})
        self.assertIn("submodule", report["Setup"]["title"])
        self.assertIn("blocked", report["Scan"]["title"])
        self.assertEqual(report["Check"]["items"][0]["id"], "both")
        self.assertEqual({r["id"]: r["wait"] for r in report["Delay"]["items"]},
                         {"slow": 300, "waiting": 380})

    def test_mac_admission_releases_gate_and_waits_for_capacity(self):
        job = self.pipeline()
        home = ci.HOME / ".tart"
        home.mkdir()
        gate = home / "kiln-mac-start.lock"
        def waiting(_):
            with gate.open("rb") as f:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with patch.dict("os.environ", TART_HOME=str(home)), patch.object(ci.sys, "platform", "darwin"), \
                patch.object(ci, "mac_guests", side_effect=[(set(),2),(set(),1)]) as probe, \
                patch.object(ci.time, "sleep", side_effect=waiting):
            with job.mac_admission("mac") as ticket:
                self.assertFalse(ticket.closed)
                self.assertEqual(probe.call_count, 2)
                with gate.open("rb") as f, self.assertRaises(BlockingIOError):
                    fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.assertTrue(ticket.closed)
            self.assertNotIn("detail", job.record)
            ci.write(home/"vms/linux/config.json", {"os":"linux"})
            with job.mac_admission("linux") as ticket:
                self.assertIsNone(ticket)
            (self.directory/"cancel").touch()
            with self.assertRaises(ci.Cancelled), job.mac_admission("mac"):
                self.fail("cancelled job started")

    def test_golden_base_checks_do_not_change_vm_or_allow_cleanup(self):
        home = ci.HOME / ".tart"
        name = "gold"
        vm = home / "vms" / name
        vm.mkdir(parents=True)
        files = ["config.json", "nvram.bin", "disk.img"]
        stamps = []
        for filename in files:
            path = vm / filename
            path.write_text("fixture")
            info = path.stat()
            stamps.append(f"{info.st_ino}:{info.st_size}:{info.st_mtime_ns // 10**9}:{info.st_mtime_ns % 10**9}")
        ci.write(home / "kiln-golden/catalog.json", dict(images=[dict(name=name, files=files, stamp=stamps)]))
        with patch.dict("os.environ", TART_HOME=str(home)):
            ci.check_golden(name)
            ci.check_golden("clone", cleanup=True)
            with self.assertRaises(ci.Issue):
                ci.check_golden("GOLD", cleanup=True)
            (vm / "disk.img").write_text("modified disk")
            with self.assertRaises(ci.Issue):
                ci.check_golden(name)
        self.assertTrue(vm.exists())

    def test_history_preserves_pending_patches_and_direct_log_access(self):
        ci.write(ci.project_file(self.id), ci.project_for(self.repo, self.config))
        for index in range(1, 5):
            item = dict(id=str(index)*32, project=self.id, mode="workspace", status="Passed",
                        cleaned=True, steps=[], started=index, finished=index+1)
            if index == 1:
                item["patch"] = "review"
            ci.write(ci.ROOT/"runs"/item["id"]/"run.json", item)
        selected, more = ci.windowed_runs(1)
        self.assertTrue(more)
        self.assertEqual([r["started"] for r in selected], [4, 1])
        self.assertEqual(len(ci.windowed_runs(1, compact=True)[0]), 1)
        (self.directory/"console.log").write_text("result token=example")
        with patch.object(ci, "history", side_effect=AssertionError):
            self.assertEqual(ci.dispatch("inspect", "1"*32, "quick")["log"], "result token=[hidden]")
            with self.assertRaises(ci.Issue):
                ci.dispatch("inspect", "9"*32, "quick")

    def test_activity_cache_invalidates_after_run_write(self):
        job = self.pipeline()
        job.record.update(status="Passed", finished=10, cleaned=True)
        job.save()
        result = ci.activity_page()
        with patch.object(ci, "history", side_effect=AssertionError):
            self.assertEqual(ci.activity_page(), result)
        job.record.update(status="Failed")
        job.save()
        self.assertEqual(ci.activity_page()["runs"][0]["status"], "Failed")

    def test_configuration_is_opt_in_and_exclusive(self):
        request = dict(repository="owner/project", workflow="test.yml", base="macos",
                       label="test-runner", python="/usr/bin/python3")
        self.assertTrue(ci.configure_runner(request)["saved"])
        with self.assertRaises(ci.Issue):
            ci.configure_runner(request)
        self.assertFalse(ci.PLIST.exists())

    def test_yaml_and_stored_plan_by_path(self):
        config = self.repo / ".kiln-ci.yml"
        config.write_text("steps:\n  - name: Verify\n    image: alpine:3.22\n    run: echo test\n")
        ci.dispatch("add", str(self.repo), "quick")
        config.write_text(config.read_text().replace("Verify", "Updated"))
        self.assertEqual(ci.dispatch("plan", str(self.repo), "quick")[0]["name"], "Updated")
        config.write_text("steps: []")
        with self.assertRaises(ci.Issue):
            ci.dispatch("plan", str(self.repo), "quick")
        with self.assertRaises(ci.Issue):
            ci.detect(self.repo)

    def test_only_legacy_settings_fall_back_and_kiln_overrides_win(self):
        for key in ("HOME", "BASE", "SUITE"):
            with patch.dict("os.environ", {"TART_CI_" + key: "legacy"}, clear=True):
                self.assertEqual(ci.ci_setting(key), "legacy")
                with patch.dict("os.environ", {"KILN_CI_" + key: "new"}):
                    self.assertEqual(ci.ci_setting(key), "new")

    def test_queued_steps_report_guest_order_without_commands_or_environment(self):
        self.config.update(base="Golden Gate", security="report")
        self.config["steps"].append(dict(name="Swift", when="full", platform="macos", run="swift test"))
        job = self.pipeline()
        scan, linux, mac = job.record["steps"]
        self.assertEqual([r["status"] for r in job.record["steps"]], ["Waiting"] * 3)
        self.assertTrue(scan["trivy"])
        checks = ci.preview({"config": self.config}, "full")["checks"]
        self.assertEqual([step["trivy"] for step in checks], [True, False, False])
        self.assertEqual(scan["image"], ci.scan_step()["image"])
        self.assertFalse(linux["trivy"])
        self.assertEqual(linux["image"], self.step["image"])
        self.assertEqual(mac["base"], "Golden Gate")
        self.assertFalse(any("run" in row for row in job.record["steps"]))
        import automation
        linux["env"] = {"key": "not-public"}
        summary = automation.summary(job.record, include_steps=True)
        self.assertEqual(summary["steps"][1]["image"], self.step["image"])
        self.assertNotIn("not-public", str(summary))
        config = dict(services={"db": dict(env=dict(password="not-public"))})
        row = ci.step_record(self.step, config)
        self.assertEqual(row["serviceNames"], ["db"])
        self.assertNotIn("not-public", str(row))
        self.assertNotIn("serviceNames", ci.step_record(ci.scan_step(), config))

    def test_clone_labels_never_reassign_pipeline_identity_or_publish_remote_urls(self):
        ci.git(self.repo, "checkout", "-qb", "feature/video")
        source = self.repo.parent / "Tanzu-Demos"
        ci.git(self.repo, "remote", "add", "origin", str(source) + "/.")
        labels = ci.checkout_labels(self.repo, True)
        self.assertEqual(labels, dict(branch="feature/video", sourceName="Tanzu-Demos",
                                      sourceID=ci.project_id(source)))
        self.assertEqual(ci.checkout_labels(self.repo, False), dict(branch="feature/video"))
        job = self.pipeline()
        job.record.update(labels, oneOff=True, finished=4, cleaned=True, status="Passed")
        job.save()
        item = ci.activity_page()["runs"][0]
        self.assertEqual(item["project"], self.id)
        self.assertEqual(item["jobName"], "Test")
        self.assertEqual(item["sourceName"], "Tanzu-Demos")
        self.assertEqual(item["steps"], [])
        ci.git(self.repo, "remote", "set-url", "origin", "https://example.invalid/private.git")
        self.assertEqual(ci.checkout_labels(self.repo, True), dict(branch="feature/video"))

    def test_plan_order_and_scan_gate(self):
        mac = dict(name="Install", when="full", platform="macos", guest="scripts/ci/guest-test.sh")
        config = dict(steps=[mac, self.step], security="block")
        self.assertEqual(ci.plan(config, "quick"), [self.step])
        self.assertEqual(ci.plan(config, "full"), [ci.scan_step(), self.step, mac])
        self.assertEqual(ci.plan(config, "scan"), [ci.scan_step()])
        with self.assertRaises(ci.Issue):
            ci.plan(config, "release")

    def test_rejects_unsafe_or_incomplete_inputs(self):
        for config in [dict(steps=[]), dict(steps=[dict(self.step, platform="host")]),
                       dict(self.config, artifacts=["../output"]), dict(self.config, cache="no"),
                       dict(self.config, services={"web": dict(image="nginx", port=0)}),
                       dict(self.config, security="warn"), dict(self.config, on_failure="keep"),
                       dict(self.config, base="--flag"), dict(steps=[dict(self.step, mounts=["/"])])]:
            with self.assertRaises(ci.Issue):
                ci.validate(config)
        with self.assertRaises(ci.Issue):
            ci.dispatch("cancel", "../", "quick")

    def test_external_service_defaults_and_safe_logs(self):
        self.config = ci.validate(dict(self.config, services=["rabbitmq", "mysql", "memcached", "nginx"]))
        job = self.pipeline()
        state = job.record["steps"][0]
        self.assertEqual(state["servicePorts"], {"rabbitmq":5672, "mysql":3306, "memcached":11211, "web":80})
        self.assertNotIn("RABBITMQ_DEFAULT_USER", json.dumps(state))
        folder = ci.STORE/"machines"/"example"
        folder.mkdir(parents=True)
        (folder/"output.log").write_text("starting " + job.secret + " token=unpublished")
        job.service_log("web","example")
        key = job.dir.name+"/web"
        self.assertEqual(ci.dispatch("service-log", key, "quick")["log"], "starting [hidden] token=[hidden]")
        for suffix in ("/unknown","/../web","/../../console.log"):
            with self.assertRaises(ci.Issue):
                ci.dispatch("service-log",job.dir.name+suffix,"quick")
        for invalid in (["invalid"], ["postgres", "pgvector"], [None]):
            with self.assertRaises(ci.Issue):
                ci.validate(dict(self.config, services=invalid))

    def test_disposable_database_shared_only_by_steps_that_request_it(self):
        import services
        self.config.update(services=services.ci_services(["pgvector:16"], "app", "owner"), cache=False)
        self.config["steps"] = [self.step, dict(self.step, services=False), self.step]
        job = self.pipeline()
        specs = []
        uid = ci.new_id()

        def ready(name, service):
            job.services[name] = uid
            job.children[uid] = unittest.mock.Mock()
            job.children[uid].poll.return_value = None
            return dict(POSTGRES_HOST="192.168.64.2", POSTGRES_PORT="5432", PGUSER="owner",
                        PGPASSWORD=job.secret, PGDATABASE="app")

        with patch.object(ci, "ContainerGroup") as group, patch.object(job, "ready", side_effect=ready) as start, \
             patch.object(job, "run_container", side_effect=lambda spec, *_: specs.append(spec)):
            result = job.run()
        self.assertEqual(result["status"], "Passed")
        start.assert_called_once()
        group.return_value.close.assert_called_once()
        for index in (0, 2):
            self.assertIn("PGHOST=192.168.64.2", specs[index]["environment"])
            self.assertIn("PGPASSWORD=" + job.secret, specs[index]["environment"])
            self.assertEqual(result["steps"][index]["serviceContainers"], {"postgres": uid})
        self.assertNotIn("serviceNames", result["steps"][1])
        self.assertFalse(specs[1]["environment"])
        self.assertNotIn(job.secret, json.dumps(result))
        self.assertNotIn(job.secret, (self.directory / "console.log").read_text())

    def test_vm_service_connections_are_scoped_to_the_guest(self):
        job = self.pipeline()
        job.services = {"postgres": "id"}
        job.service_network = object()
        job.relays = []
        job.pending = dict(POSTGRES_HOST="192.168.64.2", POSTGRES_PORT="5432",
                           PGUSER="owner", PGPASSWORD=job.secret)
        with patch.object(ci, "Relay") as relay:
            relay.return_value.host = "192.168.65.1"
            relay.return_value.port = 12345
            env = job.service_environment("192.168.65.3")
            relay.assert_called_once_with("192.168.65.3", ("192.168.64.2", 5432), service=True)
        self.assertEqual((env["PGHOST"], env["PGPORT"]), ("192.168.65.1", "12345"))
        self.assertEqual(job.pending["POSTGRES_HOST"], "192.168.64.2")
        self.assertEqual(job.relays, [relay.return_value])

    def test_service_start_failure_is_tracked_and_cleaned(self):
        import failures
        import services
        self.config["services"] = services.ci_services(["postgres"])
        job = self.pipeline()
        with patch.object(ci, "ContainerGroup") as group, patch.object(job, "linux") as guest, \
             patch.object(job, "ready", side_effect=ci.Issue("cannot boot")):
            result = job.run()
        guest.assert_not_called()
        group.return_value.close.assert_called_once()
        self.assertTrue(result["cleaned"])
        self.assertEqual(result["status"], "Failed")
        self.assertEqual(failures.report([result])[0]["category"], "Service")
        self.assertEqual(result["steps"][0]["startingService"], "postgres")

    def test_failure_skips_mac_and_cleans_owned_containers(self):
        self.config["steps"].append(dict(name="Mac", platform="macos", run="true"))
        pipeline = self.pipeline()
        uid = ci.new_id()
        def fail(*_):
            pipeline.record["owned"].append(uid)
            raise ci.Issue("test error")
        with patch.object(pipeline, "linux", side_effect=fail), patch.object(pipeline, "mac") as mac, \
                patch.object(ci, "remove_owned") as remove:
            result = pipeline.run()
            mac.assert_not_called()
            remove.assert_called_once_with(uid, self.directory.name)
        self.assertEqual(result["status"], "Failed")
        self.assertTrue(result["cleaned"])
        self.assertEqual(result["steps"][1]["status"], "Skipped")
        self.assertFalse(pipeline.source.exists())

    def test_interruption_and_recovery(self):
        pipeline = self.pipeline()
        (self.directory / "cancel").touch()
        result = pipeline.run()
        self.assertEqual(result["status"], "Cancelled")
        result.update(cleaned=False, owned=[ci.new_id()])
        pipeline.save()
        with (self.directory / "lease").open("a") as lease:
            fcntl.flock(lease, fcntl.LOCK_EX)
            with self.assertRaises(BlockingIOError):
                ci.recover(self.directory)
        with patch.object(ci, "remove_owned") as remove:
            self.assertTrue(ci.recover(self.directory)["cleaned"])
            remove.assert_called_once()

    def test_cleanup_failure_never_passes(self):
        pipeline = self.pipeline()
        with patch.object(pipeline, "execute", side_effect=lambda: pipeline.record["owned"].append(ci.new_id())), \
                patch.object(ci, "remove_owned", side_effect=ci.Issue("busy")):
            result = pipeline.run()
        self.assertEqual(result["status"], "Cleanup failed")
        self.assertFalse(result["cleaned"])

    def test_foreign_disks_protected(self):
        uid = ci.new_id()
        folder = ci.STORE / "machines" / uid
        folder.mkdir(parents=True)
        (folder/"ci-owner").write_text("another-run")
        with patch.object(subprocess, "run") as run:
            with self.assertRaises(ci.Issue):
                ci.remove_owned(uid, self.id)
            run.assert_not_called()
            self.assertFalse((folder/"stop").exists())

    def test_dirty_snapshot_excludes_ignored_and_preserves_worktree(self):
        (self.repo / ".gitignore").write_text("ignored\n")
        (self.repo / "ignored").write_text("secret")
        (self.repo / "other").write_text("untracked")
        dest = ci.ROOT.parent / "snapshot"
        commit, first = ci.snapshot(self.repo, dest)
        self.assertFalse((dest / "ignored").exists())
        self.assertFalse((dest / ".git").exists())
        self.assertTrue((dest / "other").is_file())
        (self.repo / "file").write_text("v2")
        commit2, second = ci.snapshot(self.repo, dest.parent / "snapshot2")
        self.assertEqual(commit, commit2)
        self.assertNotEqual(first, second)
        self.assertEqual((dest / "file").read_text(), "v1")
        (self.repo / "escape").symlink_to("../snapshot")
        with self.assertRaises(ci.Issue):
            ci.snapshot(self.repo, dest.parent / "snapshot3")

    def test_cache_isolated_by_project_arch_and_lockfile(self):
        old = ci.cache_key(self.repo, self.id, self.step)
        self.assertNotEqual(old, ci.cache_key(self.repo, "other", self.step))
        self.assertNotEqual(old, ci.cache_key(self.repo, self.id, dict(self.step, platform="amd64")))
        (self.repo / "package-lock.json").write_text("updated")
        self.assertNotEqual(old, ci.cache_key(self.repo, self.id, self.step))

    def test_trivy_summary_and_masking(self):
        path = self.repo / "scan"
        ci.write(path, dict(ArtifactType="filesystem", Results=[dict(Target="example", Secrets=[
            dict(Severity="HIGH", RuleID="sample", Match="sensitive")])]))
        rows = ci.read_findings(path)
        self.assertEqual(len(rows), 1)
        self.assertNotIn("sensitive", json.dumps(rows))
        self.assertNotIn("sensitive", ci.redact("TOKEN=sensitive"))
        ci.write(path, {})
        with self.assertRaises(ci.Issue):
            ci.read_findings(path)

    def test_external_worker_is_not_a_test_pass(self):
        ci.write(ci.AGENT / "state/demo/runs/worker/record.json",
                 dict(cleaned=True, platform="linux", vm="worker", created_at=1))
        run, = ci.external_history()
        self.assertEqual(run["status"], "Recycled")
        self.assertEqual(run["name"], "demo")

    def test_stale_agent_is_not_online(self):
        ci.PLIST.touch()
        ci.write(ci.AGENT / "state/status.json", dict(updated_at=1, active=["old"]))
        with patch.object(subprocess, "run") as run:
            run.return_value.returncode = 0
            status = ci.agent_status()
        self.assertFalse(status["live"])
        self.assertEqual(status["active"], 1)
        with patch.object(ci, "agent_status", return_value=status), self.assertRaises(ci.Issue):
            ci.agent_control("stop")

    def test_artifacts_and_exit_status_in_guest_script(self):
        config = dict(self.config, artifacts=["report/"])
        self.assertIn('cp -RP report', ci.script(config, self.step))
        self.assertNotIn("PASS", ci.script(config, self.step))
        self.assertIn("PASS", ci.script(config, self.step, mac=True))
        self.assertIn("exec /bin/bash", ci.script(config, dict(guest="guest.sh"), mac=True))

    def test_detect_known_project(self):
        (self.repo / "Package.swift").touch()
        ci.write(self.repo / "package.json", dict(scripts=dict(test="test")))
        config = ci.detect(self.repo)
        self.assertEqual([s["platform"] for s in ci.plan(config, "full")], ["arm64", "macos"])

    def test_standalone_scan_without_registration_and_saved_block(self):
        def run_container(job, spec, output, state):
            self.assertIn("trivy fs", spec["command"][-1])
            self.assertTrue(spec["mounts"][0]["readOnly"])
            ci.write(output / "trivy.json", dict(ArtifactType="filesystem", Results=[
                dict(Target="config", Secrets=[dict(Severity="HIGH", RuleID="rule", Match="sensitive")],
                     Vulnerabilities=[dict(Severity="CRITICAL", VulnerabilityID="test")])]))
        with patch.object(ci.Pipeline, "run_container", run_container), patch.object(ci.signal, "signal"):
            result = ci.dispatch("run", str(self.repo), "scan")
            self.assertFalse(ci.project_file(self.id).exists())
            self.assertEqual(result["status"], "Passed")
            self.assertEqual(result["scan"]["totals"], {"HIGH": 1, "CRITICAL": 1})
            self.assertTrue(result["cleaned"])
            self.assertNotIn("sensitive", json.dumps(result))
            self.assertFalse(Path(result["scan"]["report"]).with_name("trivy.json").exists())
            project = ci.project_for(self.repo, dict(self.config, security="block"))
            ci.write(ci.project_file(self.id), project)
            denied = ci.dispatch("run", str(self.repo), "scan")
            self.assertEqual(denied["status"], "Failed")
            self.assertEqual(denied["scan"]["policy"], "block")
            self.assertEqual(len(denied["steps"]), 1)
            self.assertEqual(ci.load(ci.project_file(self.id)), project)

class VMPlanTests(unittest.TestCase):
    def test_base_spacing_and_boundaries(self):
        steps = [dict(name="VM", platform="linux-vm", run="uname")]
        config = dict(base="Golden Gate CI", linuxBase="Ubuntu Server", steps=steps)
        ci.validate(config)
        self.assertEqual(ci.vm_base(config, "linux-vm"), "Ubuntu Server")
        self.assertEqual(ci.vm_base(config, "macos"), "Golden Gate CI")
        for name in ["--flag", "../x", ".hidden", "x/", "x ", " x", "x\n", "x.", "a;b", "a:1", "x$(echo)"]:
            for key in ["linuxBase", "base"]:
                with self.subTest(key=key, name=name), self.assertRaises(ci.Issue):
                    ci.validate(dict(config, **{key:name}))
        for extra in [dict(memory=2048), dict(image="alpine"), dict(cpus=2), dict(secrets={"KEY":"team/key"})]:
            with self.assertRaises(ci.Issue):
                ci.validate(dict(config, steps=[dict(steps[0], **extra)]))

    def test_mixed_guests_and_artifacts(self):
        with tempfile.TemporaryDirectory() as root, patch.dict("os.environ", TART_HOME=root):
            for name, memory in [("Linux Build", 6144), ("Mac Build", 8192)]:
                ci.write(Path(root)/"vms"/name/"config.json", {"memorySize":memory<<20})
            config = ci.validate(dict(base="Mac Build", linuxBase="Linux Build", artifacts=["out/report"],
                steps=[dict(name="container", image="alpine", run="true"),
                       dict(name="Ubuntu", platform="linux-vm", run="true"),
                       dict(name="Mac", platform="macos", run="true", when="full")]))
            self.assertEqual(ci.reservation(ci.plan(config, "quick"), {}, config), 6144)
            self.assertEqual(ci.reservation(ci.plan(config, "full"), {}, config), 8192)
            for step, path in zip(config["steps"][1:], ["/mnt/kiln", "/Volumes/My Shared Files"]):
                script = ci.script(config, step, mac=True)
                self.assertIn("cp -RXP " if step["platform"] == "macos" else "cp -RP ", script)
                self.assertIn(path + "/source", script)
                self.assertIn(path + "/results", script)
                self.assertIn("artifacts/out/report", script)
                subprocess.run(["bash", "-n"], input=script.encode(), check=True)

    def test_readiness_rejects_unprotected_and_stale_images(self):
        import os
        with tempfile.TemporaryDirectory() as root, patch.dict(os.environ, TART_HOME=root):
            with self.assertRaisesRegex(ci.Issue, "protected"):
                ci.check_readiness("Ubuntu Server")
            ci.write(Path(root)/"kiln-golden/catalog.json", {"images":[
                dict(name="Ubuntu Server", os="linux", files=[], stamp=[])]})
            with self.assertRaisesRegex(ci.Issue, "layout"):
                ci.check_readiness("Ubuntu Server")

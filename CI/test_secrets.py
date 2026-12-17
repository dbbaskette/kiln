import unittest
from unittest.mock import patch
import test_local
import chat
import studio
import kiln_ci as ci


class SecretPlanTests(unittest.TestCase):
    def setUp(self):
        test_local.LocalTests.setUp(self)
        self.step["secrets"] = {"API": "shared/api", "KEY": {"ref": "team/key"}}

    def test_invalid_requests_fail_closed(self):
        for mapping in [
            ["PATH"],
            {"bad/key": "db"},
            {"A": "../key"},
            {"X": {"value": "text"}},
            {"X": {"ref": "a", "delivery": "log"}},
            {"A": {"ref": "a"}, "A_FILE": "b"},
            {"CI": "ci"},
        ]:
            with self.assertRaises(ci.Issue):
                ci.validate(dict(steps=[dict(self.step, secrets=mapping)]))
        with self.assertRaises(ci.Issue):
            ci.validate(dict(steps=[dict(name="Mac", platform="macos", run=":", secrets=self.step["secrets"])]))

    def test_scopes(self):
        job = ci.Pipeline(self.repo, self.config, "full", self.directory, self.id)
        for mode, agent, scope in [
            ("quick", False, "ci"),
            ("workspace", False, "agent"),
            ("verify", True, "agent"),
            ("environment", False, "environment"),
        ]:
            job.record.update(mode=mode, agentReview=agent)
            spec = ci.recipe("alpine")
            job.bind_secrets(spec, self.step)
            self.assertEqual(spec["secretContext"], dict(purpose=scope, project=self.id, run=job.dir.name))
            self.assertEqual([x["file"] for x in spec["secretBindings"]], [False, True])
            self.assertFalse(spec["environment"])
        with self.assertRaises(ci.Issue):
            job.bind_secrets(spec, dict(self.step, scan=True))
        clean = ci.recipe("alpine")
        job.bind_secrets(clean, ci.scan_step())
        self.assertNotIn("secretBindings", clean)

    def test_agent_preview_and_cache(self):
        project = ci.project_for(self.repo, self.config)
        preview = chat.preview(project, {})
        self.assertEqual(preview["checks"][0]["secretKeys"], ["API", "KEY"])
        self.assertNotIn("shared/api", str(preview))
        job = ci.Pipeline(self.repo, self.config, "full", self.directory, self.id)
        with patch.object(job, "run_container") as run:
            job.linux(self.step, job.dir, None, {})
            spec = run.call_args.args[0]
        self.assertNotIn("/cache", [m["guest"] for m in spec["mounts"]])
        self.assertNotIn("shared/api", str(spec["command"]))
        self.assertEqual(spec["secretContext"]["purpose"], "ci")

    def test_environment(self):
        project = ci.project_for(self.repo, self.config)
        ci.write(
            self.repo / ".kiln.yml",
            dict(
                application=dict(runtime="node:22", port=3000, command="npm start", secrets=self.step["secrets"])
            ),
        )
        config, _, _ = studio.env_config(project)
        self.assertEqual(config["steps"][0]["secrets"], self.step["secrets"])

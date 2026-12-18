import http.client
import http.server
import os
import sys
from pathlib import Path
import ssl
import threading
import unittest
from unittest.mock import patch

import test_local
import studio
import kiln_ci as ci


class StudioTests(unittest.TestCase):
    def setUp(self):
        test_local.LocalTests.setUp(self)
        self.project = ci.project_for(self.repo, self.config)
        ci.write(ci.project_file(self.id), self.project)

    def action(self, action, **kwargs):
        return studio.dispatch(action, dict(project=self.id, **kwargs))

    def test_dependency_tools_respect_project_cache_opt_out(self):
        self.project["config"]["cache"] = False
        ci.write(ci.project_file(self.id), self.project)
        (self.repo/"pom.xml").write_text("<project/>")
        with patch.object(studio, "launch") as launch:
            self.assertRaises(ci.Issue, self.action, "warm")
            launch.assert_not_called()
            self.action("trial")
            self.assertFalse(launch.call_args.args[2]["cache"])

    def test_checkpoint(self):
        self.action("checkpoint")
        uid = self.action("overview")["checkpoints"][0]["id"]
        (self.repo / "file").write_text("v2")
        out = self.action("restore", snapshot=uid)
        self.assertEqual((Path(out["message"]) / "file").read_text(), "v1")
        (ci.ROOT / "checkpoints" / uid / "files" / "file").write_text("altered")
        with self.assertRaises(ci.Issue):
            self.action("restore", snapshot=uid)

    def test_replay(self):
        job = ci.Pipeline(self.repo, self.config, "quick", self.directory, self.id)
        with patch.object(ci.Pipeline, "linux", side_effect=ci.Issue("failed")):
            result = job.run()
        self.assertTrue(result["cleaned"] and result["replay"])
        (self.repo / "file").write_text("v2")
        seen = []
        with patch.object(ci.Pipeline, "linux", lambda job, *args: seen.append((job.source / "file").read_text())):
            r = self.action("replay", run=result["id"])
        self.assertTrue(r["cleaned"])
        self.assertEqual(seen, ["v1"])
        folder = Path(self.action("evidence", run=r["id"])["message"])
        self.assertEqual(ci.load(folder / "manifest.json")["fingerprint"], result["fingerprint"])

    def test_effective_peak(self):
        config = dict(steps=[dict(self.step, memory=512, services=False), dict(self.step, when="full", memory=8192)],
                      services={"db":dict(image="postgres", port=5432)})
        self.assertEqual(ci.reservation(ci.plan(config, "quick"), config["services"]), 640)
        self.assertEqual(ci.reservation(ci.plan(config, "scan"), config["services"]), 2176)
        self.assertEqual(ci.reservation(ci.plan(config, "full"), config["services"]), 8960)

    def test_doctor_patch_is_reviewed_before_apply(self):
        lock = self.repo/"package-lock.json"
        lock.write_text("old\n")
        def fake(step, output, env, state):
            (output/"artifacts").mkdir()
            (output/"artifacts/package-lock.json").write_text("new\n")
        with patch.object(ci.Pipeline,"linux",side_effect=fake):
            result = self.action("trial")
        self.assertEqual(lock.read_text(), "old\n")
        studio.work.review("apply", result["id"], result["patch"])
        self.assertEqual(lock.read_text(), "new\n")

    def test_budget(self):
        job = ci.Pipeline(self.repo, self.config, "quick", self.directory, self.id)
        with patch.object(studio, "machine", return_value=(8192, True)):
            self.action("resources", options=dict(studio.RESOURCES, memory=1536, battery=True))
            with self.assertRaises(ci.Issue):
                studio.admit(job)
        with self.assertRaises(ci.Issue):
            self.action("resources", options=dict(studio.RESOURCES, idle=-1))

    def test_dependency_inventory_and_upgrade(self):
        ci.write(
            self.repo / "package-lock.json",
            {"packages": {"node_modules/pkg": {"version": "1.0", "license": "MIT"}}},
        )
        (self.repo / "pom.xml").write_text(
            "<project><dependency><groupId>org</groupId><artifactId>a</artifactId><version>4</version></dependency></project>"
        )
        rows = self.action("dependencies")["items"]
        self.assertEqual({r["name"] for r in rows}, {"pkg", "org:a"})
        with patch.object(ci.Pipeline, "linux") as runner:
            r = self.action("trial")
            self.assertEqual(runner.call_count, 2)
            self.assertTrue(r["cleaned"])

    def test_branch_lifetime_and_gateway_isolation(self):
        ci.git(self.repo, "branch", "-M", "main")
        ci.git(self.repo, "checkout", "-qb", "feature/One")
        (self.repo / "file").write_text("next")
        self.assertFalse(studio.branch_identity(self.repo)["mergeTarget"])
        ci.git(self.repo, "-c", "user.name=CI", "-c", "user.email=ci@example.test", "commit", "-qam", "next")
        identity = studio.branch_identity(self.repo)
        self.assertEqual(identity["mergeTarget"], "main")
        self.assertFalse(studio.merged(self.repo, identity))
        a = studio.branch_gateway(self.repo, "feature/One", dict(port=8010))
        b = studio.branch_gateway(self.repo, "feature-one", dict(port=8010))
        self.assertNotEqual(a["alias"], b["alias"])
        self.assertEqual(a["port"], 0)
        ci.git(self.repo, "checkout", "-q", "main")
        ci.git(self.repo, "merge", "--ff-only", "feature/One")
        self.assertTrue(studio.merged(self.repo, identity))
        ci.git(self.repo, "checkout", "--detach", "-q")
        self.assertRaises(ci.Issue, studio.branch_identity, self.repo)

    def test_environment_file(self):
        file = self.repo / ".kiln.yml"
        file.write_text(
            "environment:\n  services: ['postgres:17', 'valkey/valkey:9-alpine']\n  application:\n    runtime: node:22\n    port: 3000\n    command: npm start\n  lifecycle:\n    idleTimeout: 6m\n"
        )
        config, port, timeout = studio.env_config(self.project)
        self.assertEqual((port, timeout), (3000, 6))
        self.assertEqual(config["services"]["postgres"]["port"], 5432)
        self.assertEqual(config["services"]["valkey"]["port"], 6379)
        legacy = file.with_name(".tart-studio.yml")
        file.rename(legacy)
        self.assertEqual(studio.env_config(self.project)[1], 3000)
        file.write_text(legacy.read_text().replace("3000", "70000"))
        with self.assertRaises(ci.Issue):
            studio.env_config(self.project)

    def test_gateway_rejects_unsafe_addresses(self):
        self.assertEqual(studio.shared_addresses(["192.168.1.9"]), ["192.168.1.9"])
        for value in ["0.0.0.0", "127.0.0.1", "224.0.0.1", "localhost", "10.0.0.1\\nDNS:bad", 42, "::1"]:
            with self.assertRaises(ci.Issue):
                studio.shared_addresses([value])
        with self.assertRaises(ci.Issue):
            studio.shared_addresses(["10.0.0.2"] * 2)

    def test_https_gateway(self):
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b"guest")

            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        job = ci.Pipeline(self.repo, self.config, "quick", self.directory, self.id)
        job.lab = {"shareAddresses": ["192.0.2.1"]}
        gateway = studio.Gateway(job, *server.server_address, True)
        self.assertEqual(gateway.shared, [])
        self.assertEqual(gateway.server_address[0], "127.0.0.1")
        self.addCleanup(gateway.close)
        context = ssl.create_default_context(cafile=str(job.dir / "localhost.crt"))
        conn = http.client.HTTPSConnection("127.0.0.1", gateway.server_port, context=context, timeout=4)
        self.addCleanup(conn.close)
        conn.request("GET", "/?key=private")
        self.assertEqual(conn.getresponse().read(), b"guest")
        self.assertFalse((job.dir / "server.key").exists())
        self.assertNotIn("private", (job.dir / "requests.json").read_text())

    @unittest.skipUnless(sys.platform == "linux" or os.getenv("KILN_TEST_ADDRESS"),
                         "Requires a secondary loopback address or explicit LAN fixture")
    def test_shared_gateway(self):
        address = os.environ.get("KILN_TEST_ADDRESS")
        if not address:
            # Linux routes 127/8 to loopback. Keep CI ports private.
            address = "127.0.0.2"
            override = patch("network.shared_addresses", return_value=[address])
            override.start()
            self.addCleanup(override.stop)

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(204)
                self.end_headers()

            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        job = ci.Pipeline(self.repo, self.config, "quick", self.directory, self.id)
        job.share_addresses = [address]
        gateway = studio.Gateway(job, *server.server_address, True)
        self.addCleanup(gateway.close)
        self.assertEqual(gateway.shared, [f"https://{address}:{gateway.server_port}"])
        context = ssl.create_default_context(cafile=str(job.dir / "localhost.crt"))
        for host in (address, "localhost", "example.org", address + ":bad"):
            conn = http.client.HTTPSConnection(address, gateway.server_port, context=context, timeout=4)
            self.addCleanup(conn.close)
            conn.request("GET", "/", headers={"Host": host})
            if host == address:
                self.assertEqual(conn.getresponse().status, 204)
            else:
                with self.assertRaises(http.client.RemoteDisconnected):
                    conn.getresponse()

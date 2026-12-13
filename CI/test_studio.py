import http.client
import http.server
from pathlib import Path
import ssl
import threading
import unittest
from unittest.mock import patch

import test_local
import studio
import tart_ci as ci


class StudioTests(unittest.TestCase):
    def setUp(self):
        test_local.LocalTests.setUp(self)
        self.project = ci.project_for(self.repo, self.config)
        ci.write(ci.project_file(self.id), self.project)

    def action(self, action, **kwargs):
        return studio.dispatch(action, dict(project=self.id, **kwargs))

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

    def test_environment_file(self):
        file = self.repo / ".kiln.yml"
        file.write_text(
            "environment:\n  services: ['postgres:17']\n  application:\n    runtime: node:22\n    port: 3000\n    command: npm start\n  lifecycle:\n    idleTimeout: 6m\n"
        )
        config, port, timeout = studio.env_config(self.project)
        self.assertEqual((port, timeout), (3000, 6))
        self.assertEqual(config["services"]["postgres"]["port"], 5432)
        legacy = file.with_name(".tart-studio.yml")
        file.rename(legacy)
        self.assertEqual(studio.env_config(self.project)[1], 3000)
        file.write_text(legacy.read_text().replace("3000", "70000"))
        with self.assertRaises(ci.Issue):
            studio.env_config(self.project)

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
        gateway = studio.Gateway(job, *server.server_address, True)
        self.addCleanup(gateway.close)
        context = ssl.create_default_context(cafile=str(job.dir / "localhost.crt"))
        conn = http.client.HTTPSConnection("127.0.0.1", gateway.server_port, context=context, timeout=4)
        self.addCleanup(conn.close)
        conn.request("GET", "/?key=private")
        self.assertEqual(conn.getresponse().read(), b"guest")
        self.assertFalse((job.dir / "server.key").exists())
        self.assertNotIn("private", (job.dir / "requests.json").read_text())

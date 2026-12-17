import base64
import fcntl
import hashlib
import http.client
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import packages
import kiln_ci as ci


class PackageTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        mock = patch.object(ci, "ROOT", self.root)
        mock.start()
        self.addCleanup(mock.stop)

    def serve(self):
        server = packages.Central("127.0.0.1", "127.0.0.1", packages.store(self.root, "Maven"), self.root)
        self.addCleanup(server.close)
        return server

    def get(self, server, path, method="GET"):
        conn = http.client.HTTPConnection(*server.server_address, timeout=3)
        try:
            conn.request(method, "/" + path)
            response = conn.getresponse()
            return response.status, response.read()
        finally:
            conn.close()

    @staticmethod
    def fetch(path, output):
        output.write(path.encode())
        return 200

    def test_central_reuses_releases_and_refreshes_mutable_files(self):
        server = self.serve()
        base = "org/example/demo/2.1/demo-2.1."
        with patch.object(packages, "download", side_effect=self.fetch) as fetch:
            for suffix in ("jar", "jar.sha1", "pom"):
                path = base + suffix
                self.assertEqual(self.get(server, path), (200, path.encode()))
                self.assertEqual(self.get(server, path, "HEAD"), (200, b""))
            for path in ["org/example/demo/maven-metadata.xml", "com/acme/a/1-SNAPSHOT/a-1-SNAPSHOT.jar"]:
                for _ in range(2):
                    self.assertEqual(self.get(server, path)[0], 200)
            self.assertEqual(fetch.call_count, 7)
        self.assertEqual(server.stats, {"hits": 3, "downloads": 3})
        data = ci.dispatch("packages", "", "quick")
        self.assertEqual(len(data["packages"]), 1)
        self.assertEqual(data["packages"][0]["name"], "org.example:demo")
        self.assertEqual(data["packages"][0]["bytes"], data["storage"]["Maven"])

    def test_only_read_only_paths_and_complete_responses(self):
        server = self.serve()
        with patch.object(packages, "download", return_value=502) as download:
            for path in ("../secret", "abc/%2e%2e/secret", "https://example.com", "org/id?a=b", "a/./b"):
                self.assertEqual(400, self.get(server, path)[0])
            self.assertEqual(501, self.get(server, "test", "PUT")[0])
            download.assert_not_called()
            self.assertEqual(502, self.get(server, "org/demo/1/demo-1.jar")[0])
            self.assertEqual(packages.inventory(self.root)["storage"]["Maven"], 0)
        with patch.object(server, "peer", "192.0.2.1"):
            with self.assertRaises(ConnectionError):
                self.get(server, "org/demo/1/demo-1.jar")

    def test_scoped_npm_package_exact_scan_version_latest_per_project(self):
        base = packages.store(self.root, "npm")
        digest = hashlib.sha512(b"fixture").digest()
        entry = {"integrity": "sha512-" + base64.b64encode(digest).decode(),
                 "metadata": {"url": "https://registry.npmjs.org/@org%2fdemo/-/demo-1.0.0.tgz"}}
        raw = json.dumps(entry).encode()
        index = base / "index-v5/test"
        index.parent.mkdir(parents=True)
        line = hashlib.sha1(raw).hexdigest().encode() + b"\t" + raw
        index.write_bytes(line + b"\n" + line + b"\nbroken\n")
        key = digest.hex()
        data = base / "content-v2/sha512" / key[:2] / key[2:4] / key[4:]
        data.parent.mkdir(parents=True)
        data.write_bytes(b"fixture")
        self.assertEqual(1, len(packages.inventory(self.root)["packages"]))
        for i, version in enumerate(("1.0.0", "1.2.3", "1.0.0")):
            folder = self.root / "runs" / str(i)
            ci.write(folder / "run.json", dict(project="app", steps=[dict(findings=1, finished=10+i)]))
            ci.write(folder / "results/01/findings.json",
                     [dict(package="@org/demo", purl="pkg:npm/%40org/demo@" + version, installed=version, severity="HIGH", rule="CVE-test")])
            row, = packages.inventory(self.root)["packages"]
            self.assertEqual(row["matches"], ["HIGH · CVE-test"] if i != 1 else [])
            self.assertEqual((row["name"], row["version"], row["bytes"]), ("@org/demo", "1.0.0", 7))
        data.unlink()
        self.assertFalse(packages.inventory(self.root)["packages"])

    def test_clear_respects_scope_running_jobs_and_links(self):
        for kind in packages.STORES:
            packages.store(self.root, kind).mkdir(parents=True)
        project = self.root / "cache/project/maven"
        project.mkdir(parents=True)
        with self.assertRaises(ci.Issue):
            ci.dispatch("clear-packages", "../project", "")
        with (self.root / "queue.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with self.assertRaises(ci.Issue):
                ci.dispatch("clear-packages", "npm", "")
        record = self.root / "runs/job/run.json"
        ci.write(record, dict(cleaned=False))
        with self.assertRaises(ci.Issue):
            ci.dispatch("clear-packages", "npm", "")
        ci.write(record, dict(cleaned=True))
        ci.dispatch("clear-packages", "npm", "")
        self.assertTrue(packages.store(self.root, "Maven").is_dir())
        npm = packages.store(self.root, "npm")
        self.assertFalse(npm.exists())
        npm.symlink_to(project)
        with self.assertRaises(ValueError):
            ci.dispatch("clear-packages", "npm", "")
        self.assertTrue(project.is_dir())

    def test_pipeline_opt_out_and_custom_settings(self):
        step = dict(name="Maven", image="maven:3.9-eclipse-temurin-21", run="mvn verify")
        for enabled, command, shared in ((True, "mvn verify", True), (False, "mvn verify", False),
                                         (True, "mvn -s settings.xml verify", False)):
            config = dict(steps=[step], cache=enabled)
            job = ci.Pipeline(self.root, config, "quick", self.root / "run", "sample")
            with patch.object(job, "run_container") as run:
                job.linux(dict(step, run=command), self.root / "output", None, {})
                spec = run.call_args.args[0]
                self.assertEqual(shared, "on_peer" in run.call_args.kwargs)
                self.assertEqual(shared, "MAVEN_ARGS=--settings /studio/settings.xml" in spec["environment"])
                self.assertEqual(enabled and not shared, "MAVEN_OPTS=-Dmaven.repo.local=/cache/maven" in spec["environment"])
                self.assertTrue(all("public-maven" not in m["host"] for m in spec["mounts"]))
                if shared:
                    self.assertTrue(next(m["readOnly"] for m in spec["mounts"] if m["guest"] == "/studio"))

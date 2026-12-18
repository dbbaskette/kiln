import fcntl
import os
import time
import base64
import gzip
import hashlib
import http.client
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import cache_policy
import packages
import security
import shared
import kiln_ci as ci
import workspace


class LibraryTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.home = self.root / "mac"
        self.home.mkdir()
        for obj, name, value in ((shared, "HOME", self.home), (ci, "ROOT", self.root)):
            mock = patch.object(obj, name, value)
            mock.start()
            self.addCleanup(mock.stop)
        self.base = "http://127.0.0.1:4000/abcdef"

    def write(self, file, data):
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(data)
        return file

    def test_scoped_npm_rechecks_mac_without_copy_or_repeated_lookup(self):
        content = b"tar"
        code = hashlib.sha512(content).hexdigest()
        local = self.write(self.home/".npm/_cacache/content-v2/sha512"/code[:2]/code[2:4]/code[4:], content)
        path = "@scope/name/-/name-1.0.tgz"
        release = {"dist": {"integrity": "sha512-" + base64.b64encode(bytes.fromhex(code)).decode(),
                            "tarball": "https://registry.npmjs.org/"+path}}
        index = dict(name="@scope/name", versions={"1.0": release})
        with patch.object(shared, "metadata", side_effect=[json.dumps(index), json.dumps(release)]), \
                patch.object(shared, "https") as network:
            pack = shared.npm(self.root, "@scope/name", self.base, False)
            self.assertEqual(pack["versions"]["1.0"]["dist"]["tarball"], self.base+"/npm/"+path)
            for _ in range(2):
                with shared.npm(self.root, path, self.base, False) as file:
                    self.assertEqual(file.read(), content)
            network.assert_not_called()
            report = packages.inventory(self.root)
            self.assertEqual(report["storage"]["npm"], 0)
            self.assertEqual(report["stats"]["npm"]["saved"], 6)
            local.write_bytes(b"bad")
            network.side_effect = lambda url, out: out.write(content)
            with shared.npm(self.root, path, self.base, False) as file:
                self.assertEqual(file.read(), content)
            self.assertEqual(network.call_count, 1)
        self.assertEqual(packages.inventory(self.root)["storage"]["npm"], 3)
        ci.dispatch("clear-packages", "npm", "")
        self.assertEqual(local.read_bytes(), b"bad")
        self.assertFalse(packages.inventory(self.root)["packages"])

    def test_java_reuses_gradle_then_one_shared_fallback_and_mutable_metadata(self):
        path = "org/tools/lib/1/lib-1.jar"
        data = b"jar"
        local = self.write(self.home/".gradle/caches/modules-2/files-2.1/org.tools/lib/1/hash/lib-1.jar", data)
        with patch.object(shared, "metadata", return_value=hashlib.sha256(data).hexdigest().encode()), \
                patch.object(shared, "https", side_effect=lambda url, out: out.write(data)) as fetch:
            with shared.central(self.root, "Maven", path, False) as stream:
                self.assertEqual(stream.read(), data)
            self.assertEqual(fetch.call_count, 0)
            local.unlink()
            for kind in ("Gradle", "Maven"):
                with shared.central(self.root, kind, path, False) as stream:
                    self.assertEqual(stream.read(), data)
            self.assertEqual(fetch.call_count, 1)
            self.assertEqual(len(packages.inventory(self.root)["packages"]), 1)
        with patch.object(shared, "metadata", side_effect=[b"one", b"two"]):
            for text in (b"one", b"two"):
                self.assertEqual(shared.central(self.root, "Gradle", "org/tools/lib/maven-metadata.xml", False), text)

    def test_legacy_maven_hit_is_counted_once(self):
        path = "org/lib/1/lib-1.jar"
        code = hashlib.sha256(path.encode()).hexdigest()
        data = b"legacy"
        self.write(packages.store(self.root, "Maven")/"org/lib/1"/code, data)
        with patch.object(shared, "metadata", return_value=hashlib.sha256(data).hexdigest().encode()):
            with shared.central(self.root, "Gradle", path, False) as stream:
                self.assertEqual(stream.read(), data)
        report = packages.inventory(self.root)
        self.assertEqual(len(report["packages"]), 1)
        self.assertEqual(report["stats"]["Gradle"]["hits"], 1)
        self.assertEqual(sum(report["storage"].values()), len(data))

    def test_rejects_symlinks_bad_digests_and_private_destinations(self):
        secret = self.write(self.home/"private", b"never")
        (self.home/"link").symlink_to(secret)
        (self.home/"linked").symlink_to(self.home)
        for path in [self.home/"link", self.home/"linked/private"]:
            with self.assertRaises(OSError):
                shared.safe_open(path)
        with patch.object(shared, "metadata", return_value=b"1"*64), \
                patch.object(shared, "https", side_effect=lambda url, out: out.write(b"wrong")):
            with self.assertRaises(shared.Invalid):
                shared.central(self.root, "Maven", "a/b/2/b-2.jar", False)
        self.assertEqual(shared.summary(self.root)["rows"], [])
        with self.assertRaises(shared.Invalid):
            shared.https("https://registry.npmjs.org@127.0.0.1/test", io.BytesIO())
        with patch.object(shared.socket, "getaddrinfo", return_value=[(0, 0, 0, "", ("10.0.0.1", 443))]):
            with self.assertRaises(OSError):
                shared.public_ip("registry.npmjs.org")

    def test_pip_wheel_and_cargo_crate_candidates(self):
        data = b"archive"
        digest = hashlib.sha256(data).hexdigest()
        file = "aa/bb/cc/demo-1-py3-none-any.whl"
        url = "https://files.pythonhosted.org/packages/"+file
        key = hashlib.sha224(url.encode()).hexdigest()
        self.write(self.home/"Library/Caches/pip/http-v2"/Path(*key[:5])/(key+".body"), data)
        info = dict(filename=file.split("/")[-1], digests=dict(sha256=digest), url=url)
        index = dict(releases={"1": [info, dict(info, yanked=True)]})
        with patch.object(shared, "metadata", return_value=json.dumps(index)):
            page = shared.python_package(self.root, "simple/demo", self.base, False)
            self.assertEqual(page.count(b"#sha256="), 1)
            with shared.python_package(self.root, "files/demo/"+file, self.base, False) as stream:
                self.assertEqual(stream.read(), data)
        self.write(self.home/".cargo/registry/cache/index.crates.io-hash/foo-1.crate", data)
        with patch.object(shared, "metadata", return_value=json.dumps(dict(vers="1", cksum=digest))) as meta:
            with shared.cargo(self.root, "crates/foo/foo-1.crate", self.base, False) as stream:
                self.assertEqual(stream.read(), data)
            meta.assert_called_once_with("https://index.crates.io/3/f/foo")
        self.assertEqual(sum(p["localBytes"] for p in shared.summary(self.root)["rows"]), len(data)*2)

    def test_go_zip_h1_and_module_case(self):
        path = "example.org/!demo/@v/v1.0.0.zip"
        item = "example.org/Demo@v1.0.0/README"
        line = hashlib.sha256(b"abc").hexdigest()+"  "+item+"\n"
        h1 = base64.b64encode(hashlib.sha256(line.encode()).digest())
        content = io.BytesIO()
        with zipfile.ZipFile(content, "w") as archive:
            archive.writestr(item, b"abc")
        self.write(self.home/"go/pkg/mod/cache/download"/path, content.getvalue())
        with patch.object(shared, "metadata", return_value=b"example.org/Demo v1.0.0 h1:"+h1):
            with shared.golang(self.root, path, False) as stream:
                self.assertEqual(stream.read(), content.getvalue())
        self.assertEqual(shared.summary(self.root)["rows"][0]["name"], "example.org/Demo")

    def test_gateway_requires_token_and_read_only_protocol_and_limits_git_gzip(self):
        server = shared.Gateway(self.root, "127.0.0.1", "127.0.0.1")
        def send(method, path, body=None, **headers):
            conn = http.client.HTTPConnection(*server.server_address, timeout=3)
            try:
                conn.request(method, "/"+path, body=body, headers=headers)
                res = conn.getresponse()
                return res.status, res.read()
            finally:
                conn.close()
        try:
            prefix = server.token+"/"
            with self.assertRaises(BlockingIOError):
                shared.clear(self.root, "Cargo")
            self.assertEqual(send("GET", "wrong/cargo/config.json")[0], 400)
            self.assertEqual(send("HEAD", prefix+"cargo/config.json"), (200, b""))
            self.assertEqual(send("POST", prefix+"cargo/config.json")[0], 405)
            self.assertEqual(send("GET", prefix+"cargo/%2e%2e/test")[0], 400)
            self.assertEqual(send("GET", prefix+"cargo/config.json", Authorization="test")[0], 400)
            route = prefix+"swift/a/b.git/git-upload-pack"
            with patch.object(shared, "swift", return_value=b"data") as git:
                for data, expected in [(b"request", 200), (b"."*(1024*1024+1), 400)]:
                    self.assertEqual(send("POST", route, gzip.compress(data), **{"Content-Encoding":"gzip"})[0], expected)
                git.assert_called_once_with(self.root, "a/b.git/git-upload-pack", b"request", False)
            with self.assertRaises(shared.Invalid):
                shared.swift(self.root, "org/a.git/git-receive-pack", b"push", False)
        finally:
            server.close()
        shared.clear(self.root, "Cargo")

    def test_selective_activation_and_config_overrides(self):
        self.assertFalse(shared.prefs(self.root))
        ci.dispatch("package-sharing", "enable", "")
        self.assertTrue(shared.prefs(self.root))
        command = "npm ci; mvn test; ./gradlew test; python -m pip install .; swift test; cargo test; go test"
        self.assertCountEqual(shared.selected(dict(run=command), self.root), shared.KINDS)
        (self.root/".npmrc").touch()
        self.assertEqual(shared.selected(dict(run="npm ci; mvn --settings my.xml; go build"), self.root), ["Go"])
        self.write(self.root/"guest.sh", b"swift build")
        self.assertEqual(shared.selected(dict(guest="guest.sh"), self.root), ["SwiftPM"])
        script = shared.activation(self.base, shared.KINDS)
        subprocess.run(["/bin/sh", "-n"], input=script, text=True, check=True)
        self.assertIn("npm_config_omit_lockfile_registry_resolved=true", script)
        self.assertNotIn("GOSUMDB=off", script)
        self.assertNotIn(str(self.home), script)
        ci.dispatch("package-sharing", "disable", "")
        self.assertFalse(shared.prefs(self.root))

    def test_pipeline_opt_in_secrets_and_cleanup(self):
        shared.settings(self.root, "enable")
        for n, (enabled, secrets, should_share) in enumerate([(True, {}, True), (False, {}, False),
                                                               (True, {"TOKEN": "team/token"}, False)]):
            config = dict(cache=enabled, steps=[dict(name="Example", run="npm ci", image="node:22", secrets=secrets)])
            job = ci.Pipeline(self.home, config, "quick", self.root/str(n), "example")
            job.source.mkdir()
            with patch.object(job, "run_container") as run:
                job.execute()
                spec = run.call_args.args[0]
                mounts = [m for m in spec["mounts"] if m["guest"] == "/kiln-packages"]
                self.assertEqual(bool(mounts), should_share)
                if should_share:
                    self.assertNotIn("npm_config_cache=/cache/npm", spec["environment"])
                    self.assertTrue(mounts[0]["readOnly"])
                    self.assertFalse(Path(mounts[0]["host"]).exists())
                    self.assertIn(". /kiln-packages/setup.sh", spec["command"][-1])
                self.assertIsNone(job.package_dir)

    def test_hybrid_lock_strips_ephemeral_urls(self):
        shared.settings(self.root, "enable")
        config = dict(steps=[dict(name="Example", run="npm ci", image="node:22")])
        job = ci.Pipeline(self.home, config, "quick", self.root/"run", "example")
        def run(spec, output, state, auxiliary):
            auxiliary("192.168.64.2")
            (output/"package-lock.json").write_text(json.dumps({"resolved": self.base+"/npm/foo/-/foo-1.tgz"}))
        with patch.object(shared, "start") as start, patch.object(job, "run_container", run):
            start.return_value.base = self.base
            start.return_value.token = "abcdef"
            workspace.Workspace.npm_guest(job, "lock", self.home, self.root)
            start.return_value.close.assert_called_once()
        self.assertEqual(json.loads((self.root/"package-lock.json").read_text())["resolved"],
                         "https://registry.npmjs.org/foo/-/foo-1.tgz")

    def test_bom_uses_ecosystem_identifiers(self):
        items = [dict(kind=kind, name="example", version="1") for kind in shared.KINDS]
        bom = security.inventory_bom(items)
        self.assertEqual({p["purl"].split("/")[0] for p in bom["components"]},
                         {"pkg:npm", "pkg:maven", "pkg:pypi", "pkg:swift", "pkg:cargo", "pkg:golang"})

    def test_gateway_switches_to_mac_then_recovers_when_mac_evicts(self):
        path = "org/tools/lib/1/lib-1.jar"
        data = b"verified"
        url = "https://repo.maven.apache.org/maven2/" + path
        target = self.root/"package-pool"/hashlib.sha256(url.encode()).hexdigest()
        server = shared.Gateway(self.root, "127.0.0.1", "127.0.0.1")
        self.addCleanup(server.close)

        def read():
            client = http.client.HTTPConnection(*server.server_address, timeout=5)
            try:
                client.request("GET", "/" + server.token + "/maven/" + path)
                response = client.getresponse()
                self.assertEqual(response.status, 200)
                self.assertEqual(response.read(), data)
            finally:
                client.close()

        with patch.object(shared, "metadata", return_value=hashlib.sha256(data).hexdigest().encode()) as metadata, \
                patch.object(shared, "https", side_effect=lambda url, out: out.write(data)) as fetch:
            read()
            self.assertEqual(target.read_bytes(), data)
            local = self.write(self.home/".m2/repository"/path, b"wrong")
            read()
            self.assertEqual(local.read_bytes(), b"wrong")
            self.assertEqual(target.read_bytes(), data)
            local.write_bytes(data)
            read()
            self.assertFalse(target.exists())
            self.assertEqual(local.read_bytes(), data)
            self.assertEqual(shared.summary(self.root)["stats"]["Maven"]["host"], 1)
            self.assertEqual(fetch.call_count, 1)
            local.unlink()
            read()
            self.assertEqual(fetch.call_count, 2)
            self.assertEqual(metadata.call_count, 1)

    def test_old_download_uses_mac_without_registry(self):
        path = "org/tools/lib/1/lib-1.jar"
        url = "https://repo.maven.apache.org/maven2/" + path
        target = self.write(self.root/"package-pool"/hashlib.sha256(url.encode()).hexdigest(), b"ok")
        self.write(self.home/".m2/repository"/path, b"ok")
        with patch.object(shared, "metadata", side_effect=AssertionError), \
                shared.central(self.root, "Gradle", path, False) as file:
            self.assertEqual(file.read(), b"ok")
        self.assertFalse(target.exists())

    def test_policy_preview_and_idle_cleanup_keep_user_data_and_scanner(self):
        project = self.root/"cache"/("1"*32)
        expired = self.write(project/("2"*24)/"npm/data", b"old")
        fresh = self.write(project/("3"*24)/"npm/data", b"new")
        scanner = self.write(self.root/"cache/scanner/trivy/db", b"scanner")
        secret = self.write(self.home/"private", b"user")
        (project/("4"*24)).symlink_to(self.home)
        (expired.parent/"link").symlink_to(self.home)
        os.utime(expired.parents[1], (1, 1))
        key = "9"*64
        blob = self.write(self.root/"package-pool"/key, b"stale")
        with patch.object(shared.time, "time", return_value=1):
            shared.record(self.root, key, "npm", "a", "1", 5, "downloads")
        preview = ci.dispatch("package-storage", "", "")
        expected = (expired.stat().st_blocks + blob.stat().st_blocks) * 512
        self.assertEqual(sum(x["eligible"] for x in preview["groups"]), expected)
        with shared.locked(self.root, "sessions.lock", False):
            self.assertRaises(ci.Issue, ci.dispatch, "package-clean", "", "")
        with (self.root/"queue.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            cache_policy.maintain(self.root)
            self.assertTrue(expired.exists())
        run = self.root/"runs/test/run.json"
        ci.write(run, dict(cleaned=False))
        cache_policy.maintain(self.root)
        self.assertTrue(blob.exists())
        ci.write(run, dict(cleaned=True))
        cache_policy.maintain(self.root)
        self.assertFalse(blob.exists() or expired.exists())
        self.assertFalse(shared.summary(self.root)["rows"])
        self.assertEqual(shared.summary(self.root)["stats"]["npm"]["downloads"], 1)
        for f in [fresh, scanner, secret]:
            self.assertTrue(f.exists())

    def test_budget_and_disabled_policy(self):
        old = ("a", "shared", 100, 2**20)
        fresh = ("b", "legacy", 200, 2**20)
        policy = cache_policy.settings(self.root, dict(days=0, limitMiB=1))
        self.assertEqual(cache_policy.settings(self.root), policy)
        self.assertEqual(list(cache_policy.plan([fresh, old], policy, time.time())), [old])
        self.assertFalse(list(cache_policy.plan([old], dict(days=0, limitMiB=0), time.time())))
        for value in [-1, False, 2.5, "1"]:
            self.assertRaises(ValueError, cache_policy.settings, self.root, dict(days=value, limitMiB=1))

    def test_manual_cleanup_rechecks_duplicate_npm_content_in_one_project(self):
        code = hashlib.sha512(b"abc").hexdigest()
        def put(project, step, data):
            return self.write(self.root/"cache"/(project*32)/(step*24)/"npm/_cacache/content-v2/sha512"
                              /code[:2]/code[2:4]/code[4:], data)
        first = put("a", "b", b"abc")
        second = put("a", "c", b"bad")
        separate = put("d", "e", b"abc")
        os.utime(self.root/"cache"/("a"*32)/("b"*24), (time.time()-60, time.time()-60))
        size = first.stat().st_blocks * 512
        self.assertEqual(cache_policy.report(self.root)["duplicateNpm"], size)
        self.assertEqual(ci.dispatch("package-clean", "", "")["freed"], 0)
        second.write_bytes(b"abc")
        cache_policy.maintain(self.root)
        self.assertTrue(first.exists())
        self.assertEqual(ci.dispatch("package-clean", "", "")["freed"], size)
        self.assertFalse(first.exists())
        self.assertTrue(second.exists() and separate.exists())
        self.assertEqual(cache_policy.report(self.root)["duplicateNpm"], 0)

    def test_storage_cli_and_gui_helper_end_to_end(self):
        env = dict(os.environ, KILN_CI_HOME=str(self.root))
        def invoke(name, *args, data=None):
            return json.loads(subprocess.check_output(
                [sys.executable, "-I", str(Path(__file__).with_name(name)), *args],
                input=data, env=env, text=True))
        content = self.write(self.root/"cache"/("a"*32)/("b"*24)/"data", b"fixture")
        os.utime(content.parent, (1, 1))
        policy = invoke("kiln_ci.py", "package-policy", data='{"days":7,"limitMiB":256}')
        preview = invoke("kiln", "--json", "package", "storage")
        self.assertTrue(content.is_file())
        self.assertEqual(preview["policy"], policy)
        self.assertGreater(preview["groups"][0]["eligible"], 0)
        result = invoke("kiln_ci.py", "package-clean")
        self.assertEqual(result["freed"], preview["groups"][0]["eligible"])
        self.assertFalse(content.exists())

    def test_gateway_queues_authorized_burst_with_bounded_workers(self):
        from concurrent.futures import ThreadPoolExecutor
        from threading import Event

        server = shared.Gateway(self.root, "127.0.0.1", "127.0.0.1")
        self.addCleanup(server.close)
        self.assertIn("npm_config_maxsockets=6", shared.activation(server.base, ["npm"]))
        client = http.client.HTTPConnection(*server.server_address, timeout=8)
        self.addCleanup(client.close)
        for _ in range(12):
            self.assertTrue(server.slots.acquire(blocking=False))
        self.assertFalse(server.slots.acquire(blocking=False))
        waiting = Event()
        acquire = server.slots.acquire

        def busy(*args, **kwargs):
            waiting.set()
            return acquire(*args, **kwargs)

        with patch.object(server.slots, "acquire", side_effect=busy), ThreadPoolExecutor(1) as executor:
            client.request("GET", "/" + server.token + "/cargo/config.json")
            response = executor.submit(client.getresponse)
            self.assertTrue(waiting.wait(3))
            server.slots.release()
            self.assertEqual(response.result(timeout=5).status, 200)
            for _ in range(11):
                server.slots.release()

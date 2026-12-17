import hashlib
import json
import os
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import builder
import builder_setup
import kiln_ci as ci
import test_local


class BuilderTests(unittest.TestCase):
    setUp = test_local.LocalTests.setUp

    def test_build_gate_only_accepts_the_tested_tracked_files(self):
        job = test_local.LocalTests.pipeline(self)
        job.dir.mkdir(parents=True, exist_ok=True)
        job.build_gate = True
        job.capture()
        expected = job.record["buildSource"]
        self.assertEqual(builder.stage(self.repo, ci.HOME / "ok", [], expected=expected), expected)
        (self.repo / "file").write_text("v2")
        with self.assertRaisesRegex(ci.Issue,"changed since testing"):
            builder.stage(self.repo, ci.HOME / "changed", [], expected=expected)

    def test_only_named_ignored_files_cross_the_boundary(self):
        (self.repo / ".gitignore").write_text("files/*\n.env\n")
        (self.repo / "files").mkdir()
        for path in ("files/private", "files/other", ".env", "untracked"):
            (self.repo / path).write_text("marker")
        (self.repo / "file").chmod(0o755)
        names = ["files/private"]
        builder.inputs(self.repo, names)
        dest = ci.HOME / "stage"
        before = builder.stage(self.repo, dest, names)
        self.assertEqual(
            sorted(str(p.relative_to(dest)) for p in dest.rglob("*") if p.is_file()),
            ["file", "files/private"],
        )
        self.assertEqual((dest / "file").stat().st_mode & 0o777, 0o755)
        self.assertEqual((dest / names[0]).stat().st_mode & 0o777, 0o600)
        (self.repo / names[0]).write_text("different")
        self.assertNotEqual(builder.stage(self.repo, ci.HOME / "new", names), before)
        (self.repo / "files/link").symlink_to(self.repo / ".env")
        for name in (
            "../file",
            "/etc/hosts",
            "file",
            "files",
            "files/*",
            "files/link",
            "files/missing",
            "untracked",
            ".git/config",
        ):
            with self.subTest(path=name), self.assertRaises(ci.Issue):
                builder.inputs(self.repo, [name])
        os.link(self.repo / ".env", self.repo / "files/hard")
        with self.assertRaises(ci.Issue):
            builder.inputs(self.repo, ["files/hard"])

    def test_failed_build_removes_everything_and_does_not_replay(self):
        from argparse import Namespace

        args = Namespace(
            path=str(self.repo),
            tag="local:test",
            base="Docker Buildx",
            input=[],
            dry_run=False,
            timeout=30,
            oci=None,
            arch="amd64",
        )

        def fail(job, step, output, env, state, *, source):
            self.assertEqual((source / "context/file").stat().st_mode & 0o777, 0o644)
            self.assertEqual(job.vm_options()["KILN_BUILD_ARCH"], "amd64")
            (output / "partial").write_text("private-marker")
            raise ci.Issue("fixture failed")

        with (
            patch.object(ci, "protected_default", return_value=True),
            patch.object(ci, "ENGINE", Path("/bin/sh")),
            patch.object(ci.Pipeline, "mac", fail),
            patch("studio.admit"),
        ):
            record = builder.build(args, "echo private-marker")
        self.assertEqual(record["status"], "Failed")
        self.assertTrue(record["cleaned"])
        self.assertEqual(record["mode"], "build")
        path = Path(record["directory"])
        self.assertFalse((path / "source").exists())
        self.assertFalse((path / "replay").exists())
        for file in path.rglob("*"):
            if file.is_file():
                self.assertNotIn(b"private-marker", file.read_bytes())

    def test_oci_verification_before_import(self):
        def fake_layout(archive, dest):
            blobs = dest / "blobs/sha256"
            blobs.mkdir(parents=True)

            def descriptor(value):
                data = json.dumps(value).encode()
                sha = hashlib.sha256(data).hexdigest()
                (blobs / sha).write_bytes(data)
                return {"size": len(data), "digest": "sha256:" + sha}

            layer = descriptor("test-layer")
            manifest = descriptor(
                {
                    "config": descriptor({"os": "linux", "architecture": "amd64"}),
                    "layers": [layer],
                }
            )
            ci.write(dest / "index.json", {"manifests": [manifest]})
            if dest.name == "bad":
                (blobs / layer["digest"][7:]).write_text("corrupt")

        archive = self.repo / "file"
        with patch("stacks.unpack_layout", fake_layout), patch("builder.sp.run") as run:
            for arch, name in (("arm64", "arch"), ("amd64", "bad")):
                with self.assertRaises(ci.Issue):
                    builder.import_image(archive, ci.HOME / name, "local:test", arch)
            run.assert_not_called()
            builder.import_image(archive, ci.HOME / "valid", "local:test", "amd64")
            self.assertEqual(
                run.call_args.args[0][1:4], ["import-layout", "local:test", "amd64"]
            )

    def test_setup_is_pinned_and_never_replaces_vm(self):
        with patch.dict(os.environ, TART_HOME=str(ci.HOME)):
            (ci.HOME / "vms/Docker Buildx").mkdir(parents=True)
            with self.assertRaises(ci.Issue):
                builder_setup.install("Docker Buildx")
        with (
            patch("builder_setup.sp.run") as run,
            patch("builder_setup.digest", return_value="mismatch"),
        ):
            with self.assertRaises(ci.Issue):
                builder_setup.build_appliance(ci.HOME, {})
            self.assertEqual(run.call_count, 1)
        for name in ("builder-guest.sh", "builder-setup.sh"):
            subprocess.run(["bash", "-n", Path(__file__).with_name(name)], check=True)


class ProfileTests(unittest.TestCase):
    setUp = test_local.LocalTests.setUp

    def args(self, *args):
        import automation

        return automation.commands()[0].parse_args(
            ["image", "build", "--path", str(self.repo), *args]
        )

    def test_cloud_native_detection_build_and_cache(self):
        import build_profiles as profiles
        import shlex

        (self.repo / "package.json").write_text("{}")
        self.assertIsNone(profiles.inspect(self.repo)["detection"])
        ci.git(self.repo, "add", "package.json")
        config = profiles.inspect(self.repo)
        self.assertEqual(config["detection"]["language"], "Node.js")
        self.assertEqual(config["suggested"]["method"], "buildpacks")
        value = "BP_NODE_VERSION=$(echo unexpected)"
        options = profiles.resolve(
            self.args("--cache", "reuse", "--builder", "paketo-node", "--env", value),
            "",
        )
        recipe = profiles.command(options)
        self.assertIn(value, shlex.split(recipe))
        self.assertIn("paketobuildpacks/nodejs@sha256:", recipe)
        self.assertIn("kiln-cnb-cache", recipe)
        self.assertNotIn("--publish", recipe)
        self.assertNotIn("--trust-builder", recipe)
        job = object.__new__(builder.Builder)
        job.record = {"project": self.id}
        job.args = options
        cache = job.cache_path()
        for attr, v in (("builder", "paketo"), ("arch", "amd64"), ("environment", [])):
            orig = getattr(options, attr)
            setattr(options, attr, v)
            self.assertNotEqual(job.cache_path(), cache)
            setattr(options, attr, orig)
        (self.repo / "Dockerfile").write_text("FROM scratch\n")
        self.assertEqual(profiles.guess(self.repo)["method"], "dockerfile")

    def test_buildpack_profiles_are_reviewable(self):
        import build_profiles as profiles

        spec = dict(
            tag="test:dev",
            method="buildpacks",
            builder="example.org/org/builder:4",
            arch="both",
            buildpacks=["paketobuildpacks/go"],
            environment=["BP_GO_VERSION=1.24.*"],
        )
        profiles.save(self.repo, "dual", spec, "", True)
        p = profiles.resolve(self.args("--dry-run"), "")
        self.assertEqual(p.arch, "both")
        with patch(
            "builder.build",
            side_effect=lambda opt, recipe: dict(arch=opt.arch, checks=[opt.arch]),
        ):
            self.assertEqual(builder.dispatch(p)["checks"], ["arm64", "amd64"])
        for extra in (
            dict(builder="--trust-builder"),
            dict(builder="evil\nimage"),
            dict(builder="repo@sha256:foo"),
            dict(buildpacks=["../go"]),
            dict(inputs=[".env"]),
            dict(secrets=[dict(key="X", reference="foo/bar")]),
            dict(arguments=["X=0"]),
            dict(runImage="http://localhost:444/x"),
        ):
            with self.subTest(extra=extra), self.assertRaises(ci.Issue):
                profiles.settings(dict(spec, **extra))
        with self.assertRaises(ci.Issue):
            profiles.resolve(self.args("--push", "example.org/demo:v2", "--yes"), "")

    def test_rebase_is_scoped_and_inventory_never_follows_links(self):
        import buildpacks
        import build_profiles as profiles
        from types import SimpleNamespace

        uid = "a" * 32
        ref = "localhost/kiln-build/" + uid + "/demo:v1"
        old = ci.ROOT / "runs" / uid
        old.mkdir(parents=True)
        ci.write(
            old / "run.json",
            dict(
                project="different",
                method="buildpacks",
                architecture="arm64",
                image=ref,
            ),
        )
        options = profiles.resolve(
            self.args("--method", "rebase", "--previous", ref), ""
        )
        self.assertIn("pack rebase", profiles.command(options))
        self.assertNotIn("--force", profiles.command(options))
        with self.assertRaises(ci.Issue), patch("buildpacks.sp.check_output") as fetch:
            buildpacks.prepare(
                SimpleNamespace(
                    payload=self.repo, args=options, record={"project": self.id}
                )
            )
        fetch.assert_not_called()
        root = self.repo / "sbom"
        root.mkdir()
        (root / "1.json").symlink_to(self.repo / "file")
        with self.assertRaises(ci.Issue):
            buildpacks.sbom(self.repo / "image.tar", self.repo / "out")

    def test_profile_round_trip_and_conflict(self):
        import build_profiles as profiles

        first = profiles.save(
            self.repo, "main", dict(tag="hello:v1", file="file"), "", True
        )
        self.assertEqual(first["project"], self.id)
        with self.assertRaises(ci.Issue):
            profiles.save(self.repo, "replace", dict(tag="demo:dev"), "", True)
        second = profiles.save(
            self.repo,
            "script",
            dict(tag="hello:v2", method="script", file="file"),
            first["revision"],
            True,
        )
        self.assertEqual(second["default"], "script")
        self.assertEqual(set(second["profiles"]), {"main", "script"})
        self.assertEqual(profiles.resolve(self.args(), "").method, "script")
        p = profiles.resolve(self.args("--profile", "main", "--cpus", "3"), "")
        self.assertEqual(p.cpus, 3)
        self.assertIn("docker buildx build", profiles.command(p))
        self.assertEqual(profiles.inspect(self.repo), second)
        with self.assertRaises(ci.Issue):
            profiles.resolve(self.args("--profile", "missing"), "")

    def test_discovery_compose_and_legacy(self):
        import build_profiles as profiles

        (self.repo / "compose.yaml").write_text("services:\n  app:\n    build: .\n")
        ci.git(self.repo, "add", "compose.yaml")
        p = profiles.resolve(self.args(), "")
        self.assertEqual((p.method, p.service), ("compose", "app"))
        self.assertIn("docker compose", profiles.command(p))
        (self.repo / "Dockerfile").write_text("FROM scratch\n")
        ci.git(self.repo, "add", "Dockerfile")
        self.assertEqual(profiles.resolve(self.args(), "").method, "dockerfile")
        legacy = profiles.resolve(self.args("--tag", "image:dev"), "echo hello")
        self.assertEqual((legacy.method, legacy.arch), ("bash", "amd64"))
        self.assertEqual(profiles.command(legacy), "echo hello")

    def test_private_inputs_require_explicit_access_and_stay_uncached(self):
        import build_profiles as profiles

        private = dict(
            tag="image:test",
            file="file",
            inputs=["files/test"],
            secrets=[dict(key="KEY", reference="fixture/token")],
        )
        profiles.save(self.repo, "default", private, "", True)
        with self.assertRaises(ci.Issue):
            profiles.resolve(self.args(), "")
        p = profiles.resolve(self.args("--dry-run"), "")
        self.assertIn("id=KEY,src=/dev/shm/kiln-secrets/KEY", profiles.command(p))
        self.assertNotIn("fixture/token", profiles.command(p))
        self.assertEqual(
            profiles.resolve(self.args("--allow-private"), "").input, ["files/test"]
        )
        with self.assertRaises(ci.Issue):
            profiles.resolve(self.args("--cache", "reuse", "--allow-private"), "")
        app = profiles.resolve(
            self.args("--profile", "default", "--spec-stdin"), json.dumps(private)
        )
        self.assertEqual(app.profile, "default")

    def test_profile_cannot_publish_run_or_redirect_exports(self):
        import build_profiles as profiles

        for extra in [
            dict(push="localhost:5001/x:v1"),
            dict(run=True),
            dict(oci="/tmp/a"),
            dict(arguments=["API_KEY=test"]),
            dict(environment=["PATH=other"]),
            dict(inputs=["../key"]),
            dict(cpus=0),
            dict(memory=1),
            dict(method="invalid"),
            dict(secrets=[dict(key="KEY", reference="../secret")]),
        ]:
            with self.subTest(extra=extra), self.assertRaises(ci.Issue):
                profiles.settings(dict(tag="a:dev", **extra))
        (self.repo / profiles.FILE).symlink_to(self.repo / "file")
        with self.assertRaises(ci.Issue):
            profiles.inspect(self.repo)
        with self.assertRaises(ci.Issue):
            profiles.resolve(
                self.args(
                    "--push", "localhost:5001/team/demo:dev", "--tag", "demo:dev"
                ),
                "true",
            )
        with self.assertRaises(ci.Issue):
            profiles.resolve(
                self.args(
                    "--push", "user:pass@remote/repo:x", "--yes", "--tag", "demo:dev"
                ),
                "true",
            )
        with self.assertRaises(ci.Issue):
            profiles.checkout(
                "https://user:pass@example.org/project", self.repo / "clone"
            )

    def test_untrusted_values_are_literal_and_files_must_be_tracked(self):
        import build_profiles as profiles
        import shlex

        value = "NAME=$(touch unexpected); echo 'danger'"
        p = profiles.resolve(
            self.args("--file", "file", "--build-arg", value, "--env", "A=x y"), ""
        )
        cmd = profiles.command(p)
        self.assertIn("export A='x y'", cmd)
        self.assertIn(value, shlex.split(cmd))
        (self.repo / "untracked").write_text("echo no\n")
        with self.assertRaises(ci.Issue):
            profiles.resolve(self.args("--method", "script", "--file", "untracked"), "")

    def test_clear_project_layers_is_scoped_and_requires_an_idle_queue(self):
        import build_profiles as profiles
        import fcntl

        folder = ci.ROOT / "cache" / "buildx" / self.id
        folder.mkdir(parents=True)
        layer = folder / ("a" * 64 + ".tar")
        layer.write_bytes(b"test")
        other = folder.parent / "other"
        other.mkdir()
        target = other / layer.name
        target.write_bytes(b"other")
        (folder / ("b" * 64 + ".tar")).symlink_to(target)
        (folder / "save.tar").touch()
        with (ci.ROOT / "queue.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with self.assertRaises(ci.Issue):
                profiles.clear_cache(self.repo)
        self.assertEqual(profiles.clear_cache(self.repo), dict(cleared=1, bytes=4))
        self.assertFalse(layer.exists())
        self.assertEqual(len(list(folder.iterdir())), 2)
        folder.rename(folder.parent / "old")
        folder.symlink_to(other)
        with self.assertRaises(ci.Issue):
            profiles.clear_cache(self.repo)
        self.assertEqual(target.read_bytes(), b"other")

    def test_history_filters_and_limits(self):
        import build_profiles as profiles

        for i in range(4):
            uid = str(i) * 32
            ci.write(
                ci.ROOT / "runs" / uid / "run.json",
                dict(
                    id=uid,
                    project=self.id if i != 3 else "other",
                    mode="build" if i else "quick",
                    started=i,
                    finished=i + 1,
                    steps=[],
                ),
            )
        self.assertEqual([r["started"] for r in profiles.history(self.repo, 1)], [2])
        self.assertEqual(len(profiles.history(None, 10)), 3)

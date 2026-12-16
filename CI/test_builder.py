import hashlib
import json
import os
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import builder
import builder_setup
import tart_ci as ci
import test_local


class BuilderTests(unittest.TestCase):
    setUp = test_local.LocalTests.setUp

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

import io
import json
import tarfile
import os
import unittest
from unittest.mock import patch

import compose
import stacks
import studio
import kiln_ci as ci
import test_local


class StackTests(unittest.TestCase):
    setUp = test_local.LocalTests.setUp

    def plan(self, services, **extras):
        return compose.compile_plan(
            self.repo,
            "compose.yaml",
            source=json.dumps(dict(services=services, **extras)),
        )

    def save(self, **extras):
        (self.repo / "compose.yaml").write_text(
            json.dumps(
                dict(
                    services={"web": {"image": "nginx:alpine", "ports": ["8099:80"]}},
                    **extras,
                )
            )
        )
        args = dict(path=str(self.repo))
        args["digest"] = stacks.dispatch("plan", args)["digest"]
        return args

    def test_private_service_library(self):
        import services

        self.assertIn("valkey", services.CATALOG)
        self.assertIn("redis", services.CATALOG)
        for entry in services.catalog():
            with self.subTest(service=entry["name"]):
                name = entry["name"]
                doc = services.template(name, persistent=bool(entry["storage"]))
                plan = self.plan(**doc)
                node = plan["nodes"][0]
                self.assertEqual(node["image"], entry["image"])
                self.assertTrue(node["automatic"])
                self.assertFalse(node["ports"])
                self.assertEqual(bool(plan["volumes"]), bool(entry["storage"]))
                if entry["secret"]:
                    self.assertEqual(node["secrets"][entry["secret"]], "dev/" + name)
        with self.assertRaises(ci.Issue):
            services.template("valkey", reference="dev/unsupported")

    def test_mixed_yaml(self):
        plan = compose.compile_plan(
            self.repo,
            "compose.yaml",
            source="""
services:
  web:
    depends_on:
      db:
        condition: service_healthy
    image: nginx:alpine
    expose: [80]
  db:
    image: redis:7
    mem_limit: 1g
    healthcheck:
      test: ["CMD", "redis-cli", "ping"]
x-kiln:
  machines:
    desktop:
      base: macos-base
      depends_on: [web]
      shares: [".:Repo:ro"]
  lifecycle:
    idleTimeout: 12m
""",
        )
        self.assertEqual([n["name"] for n in plan["nodes"]], ["db", "web", "desktop"])
        self.assertEqual(plan["memory"], 1024 + 512 + 256 + 4096)
        self.assertEqual(plan["timeout"], 720)
        self.assertEqual(plan["nodes"][1]["expose"], [80])
        self.assertTrue(plan["nodes"][-1]["mounts"][0]["readOnly"])

    def test_legacy(self):
        plan = compose.compile_plan(
            self.repo,
            ".kiln.yml",
            source=json.dumps(
                dict(application=dict(runtime="alpine", command="echo ok", port=8080))
            ),
        )
        self.assertTrue(plan["legacy"])
        self.assertEqual(compose.public(plan)["nodes"][0]["ports"][0]["guest"], 8080)

    def test_private_values_and_plan_invalidation(self):
        (self.repo / ".env").write_text("KEY=do-not-log\n")
        (self.repo / "app.env").write_text("TOKEN=hidden\n")
        plan = self.plan(
            dict(
                web=dict(
                    image="alpine",
                    env_file=["app.env"],
                    environment=["A=${KEY}", "B=${NOT_SET:-fallback}"],
                    command=["echo", "$$A"],
                    secrets=["API"],
                )
            ),
            secrets=dict(API=dict(external=True, name="shared/demo")),
        )
        node = plan["nodes"][0]
        self.assertEqual(
            node["environment"], dict(A="do-not-log", B="fallback", TOKEN="hidden")
        )
        self.assertEqual(node["command"], ["echo", "$A"])
        report = compose.public(plan)
        self.assertNotIn("do-not-log", json.dumps(report))
        self.assertNotIn("hidden", json.dumps(report))
        self.assertEqual(report["nodes"][0]["secretNames"], ["shared/demo"])
        args = self.save()
        (self.repo / "compose.yaml").write_text(
            '{"services":{"other":{"image":"alpine"}}}'
        )
        with self.assertRaisesRegex(ci.Issue, "Plan changed"):
            stacks.dispatch("up", args)

    def test_build_preview(self):
        (self.repo / "Dockerfile").write_text("FROM alpine\n")
        (self.repo / "compose.yaml").write_text('{"services":{"api":{"build":"."}}}')
        args = dict(path=str(self.repo))
        report = stacks.dispatch("plan", args)
        self.assertTrue(report["nodes"][0]["buildRequired"])
        with self.assertRaisesRegex(ci.Issue, "enable local builds"):
            stacks.dispatch("up", dict(args, digest=report["digest"]))
        (self.repo / "Dockerfile").write_text("FROM alpine:3.22\n")
        self.assertNotEqual(report["digest"], stacks.dispatch("plan", args)["digest"])

    def test_reject_unsafe(self):
        (self.repo / "link").symlink_to(self.repo.parent)
        for issue in (
            dict(network_mode="host"),
            dict(privileged=True),
            dict(ports=["0.0.0.0:8080:80"]),
            dict(volumes=["./link:/app"]),
            dict(volumes=["/etc:/etc"]),
            dict(ports=["53:53/udp"]),
            dict(volumes=[".:/proc/test"]),
            dict(env_file="../.env"),
            dict(depends_on=["bad"]),
            dict(build="../src"),
            dict(ports=["8080:80", "8080:81"]),
        ):
            with self.subTest(issue=issue), self.assertRaises(ci.Issue):
                self.plan(dict(bad=dict(image="alpine", **issue)))

    def test_dependencies_and_exit(self):
        for dep in (["missing"], {"a": {"condition": "service_healthy"}}):
            with self.assertRaises(ci.Issue):
                self.plan(
                    dict(a=dict(image="alpine"), b=dict(image="alpine", depends_on=dep))
                )
        with self.assertRaises(ci.Issue):
            self.plan(
                dict(
                    a=dict(image="alpine", depends_on=["b"]),
                    b=dict(image="alpine", depends_on=["a"]),
                )
            )
        plan = self.plan(
            dict(
                a=dict(
                    image="alpine",
                    depends_on={"b": {"condition": "service_completed_successfully"}},
                ),
                b=dict(image="alpine"),
            ),
            **{"x-kiln": {"lifecycle": {"exitFrom": "a"}}},
        )
        self.assertEqual(plan["exitFrom"], "a")
        self.assertEqual(plan["nodes"][0]["name"], "b")

    def test_profiles(self):
        source = json.dumps(
            dict(
                services=dict(
                    web=dict(image="alpine"), dev=dict(image="alpine", profiles=["dev"])
                )
            )
        )
        for profiles, num in [([], 1), (["dev"], 2)]:
            plan = compose.compile_plan(self.repo, "compose.yml", profiles, source)
            self.assertEqual(len(plan["nodes"]), num)
            self.assertEqual(plan["profiles"], ["dev"])

    def test_branches(self):
        args = self.save()
        ci.git(self.repo, "add", "compose.yaml")
        ci.git(
            self.repo,
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.com",
            "commit",
            "-qm",
            "web",
        )
        ci.git(self.repo, "branch", "topic/one")
        (self.repo / "compose.yaml").write_text("invalid")
        plan = stacks.dispatch("plan", dict(args, branch="topic/one"))
        self.assertEqual(plan["nodes"][0]["ports"], [dict(host=0, guest=80)])
        self.assertEqual((self.repo / "compose.yaml").read_text(), "invalid")
        self.assertNotEqual(
            stacks.project_space(self.id, "topic/one"),
            stacks.project_space(self.id, ""),
        )

    def test_snapshot_and_lock(self):
        args = self.save(volumes=dict(state={}))
        root = stacks.project_space(self.id, "")
        data = stacks.folder(root / "volumes", "state") / "value"
        data.write_text("before")
        with stacks.exclusive(root), self.assertRaises(ci.Issue):
            stacks.dispatch("snapshot", args)
        snapshot = stacks.dispatch("snapshot", args)["snapshot"]
        self.assertIn(snapshot, stacks.dispatch("plan", args)["snapshots"])
        data.write_text("after")
        stacks.dispatch("restore", dict(args, snapshot=snapshot))
        self.assertEqual(data.read_text(), "before")
        self.assertEqual(next(root.glob("previous-*/state/value")).read_text(), "after")
        with self.assertRaises(ci.Issue):
            stacks.dispatch("restore", dict(args, snapshot="../wrong"))

    def test_preflight_budget_and_cleanup(self):
        args = self.save()
        with (
            patch.object(studio, "machine", return_value=(1024, False)),
            patch.object(stacks.Stack, "network", side_effect=AssertionError),
        ):
            with self.assertRaisesRegex(ci.Issue, "budget"):
                stacks.dispatch("up", args)
        record = ci.load(next((ci.ROOT / "runs").glob("*/run.json")))
        self.assertTrue(record["cleaned"])
        self.assertEqual(record["estimate"], 640)

    def test_refuse_foreign_vm(self):
        with (
            patch.dict(os.environ, TART_HOME=str(self.repo.parent / "tart")),
            patch.object(stacks, "tart", side_effect=AssertionError),
        ):
            uid = "a" * 32
            name = "kiln-" + uid + "-abcdef10"
            (stacks.vm_root() / name).mkdir(parents=True)
            for candidate in [name, "base", "kiln-" + ("b" * 32) + "-abcdef10"]:
                with self.assertRaises(ci.Issue):
                    stacks.remove_vm(
                        dict(id=uid, stackVMs={name: [0, 0, 0]}), candidate
                    )

    def test_stacked_pin(self):
        def vm(base):
            return self.plan(
                {},
                **{"x-kiln": {"machines": {"mac": {"base": base, "clone": "stacked"}}}},
            )

        with self.assertRaises(ci.Issue):
            vm("local")
        self.assertEqual(
            vm("localhost:5001/mac@sha256:" + "1" * 64)["nodes"][0]["clone"], "stacked"
        )

    def test_scan_report_type(self):
        report = self.repo / "trivy.json"
        ci.write(report, dict(ArtifactType="container_image", Results=[]))
        self.assertEqual(ci.read_findings(report, image=True), [])
        with self.assertRaises(ci.Issue):
            ci.read_findings(report)

    def test_interrupted_volume_owner(self):
        args = self.save()
        root = stacks.project_space(self.id, "")
        ci.write(root / "owner.json", dict(run=self.directory.name))
        ci.write(self.directory / "run.json", dict(cleaned=False))
        with self.assertRaisesRegex(ci.Issue, "Recover"):
            stacks.dispatch("snapshot", args)
        ci.write(self.directory / "run.json", dict(cleaned=True))
        self.assertIn("snapshot", stacks.dispatch("snapshot", args))

    def test_live_metrics_only_for_owned_guests(self):
        uid = ci.new_id()
        ci.write(
            ci.STORE / "machines" / uid / "status.json",
            dict(used=512, healthy=True, other="hidden"),
        )
        data = dict(steps=[dict(container=uid)], owned=[])
        ci.live_stack_stats(data)
        self.assertNotIn("used", data["steps"][0])
        data["owned"].append(uid)
        ci.live_stack_stats(data)
        self.assertEqual(data["steps"][0], dict(container=uid, used=512, healthy=True))

    def test_import_only_regular_oci_files(self):
        archive = self.repo / "test.tar"
        with tarfile.open(archive, "w") as stream:
            for path in (
                "../outside",
                "manifest.json",
                "index.json",
                "oci-layout",
                "blobs/sha256/" + "a" * 64,
            ):
                entry = tarfile.TarInfo(path)
                entry.size = 2
                stream.addfile(entry, io.BytesIO(b"{}"))
        output = self.repo / "image"
        stacks.unpack_layout(archive, output)
        self.assertFalse((self.repo / "outside").exists())
        self.assertFalse((output / "manifest.json").exists())
        self.assertEqual((output / "index.json").read_bytes(), b"{}")

    def test_saved_stack_enforces_isolation(self):
        step = dict(name="Integration", platform="stack", file="compose.yaml")
        ci.validate(dict(steps=[step]))
        self.save()
        with self.assertRaisesRegex(ci.Issue, "exitFrom"):
            stacks.check_plan(self.repo, step)
        extra = {
            "x-kiln": {
                "machines": {"mac": {"base": "test-base"}},
                "lifecycle": {"exitFrom": "web"},
            }
        }
        self.save(**extra)
        with self.assertRaisesRegex(ci.Issue, "clean VM base"):
            stacks.check_plan(self.repo, step)
        plan = stacks.check_plan(self.repo, dict(step, bases=["test-base"]))
        self.assertEqual(plan["nodes"][0]["ports"][0]["host"], 0)
        self.assertEqual(ci.reservation([step], {}), 0)
        with self.assertRaises(ci.Issue):
            ci.validate(dict(steps=[dict(step, file="../outside.yaml")]))
        (self.repo / "compose.yaml").write_text(
            json.dumps(
                {
                    "services": {"web": {"image": "alpine", "x-kiln": {"mcp": True}}},
                    **extra,
                }
            )
        )
        with self.assertRaisesRegex(ci.Issue, "interactive access"):
            stacks.check_plan(self.repo, step)

    def test_ci_stack_uses_disposable_snapshot(self):
        step = dict(name="Integration", platform="stack", file="compose.yaml")
        self.save(**{"x-kiln": {"lifecycle": {"exitFrom": "web"}}})
        self.directory.mkdir(parents=True)
        parent = ci.Pipeline(
            self.repo, dict(steps=[step]), "full", self.directory, self.id
        )
        parent.source = self.repo
        paths = []

        def fake(*args, **kwargs):
            paths.append(kwargs["root"])
            (kwargs["root"] / "file").write_text("changed")
            return dict(status="Passed", cleaned=True)

        with patch.object(studio, "launch", side_effect=fake):
            stacks.run_check(parent, step, {})
        self.assertFalse(paths[0].exists())
        self.assertEqual((self.repo / "file").read_text(), "v1")

    def test_lan_cannot_be_requested_from_recipe(self):
        with self.assertRaises(ci.Issue):
            self.plan(
                dict(
                    server=dict(
                        image="alpine", ports=["80"], **{"x-kiln": {"lan": True}}
                    )
                )
            )
        args = self.save()
        with self.assertRaisesRegex(ci.Issue, "published TCP port"):
            stacks.dispatch("up", dict(args, lan=["web:9999"]))
        with patch.object(studio, "launch", return_value={}) as launch:
            stacks.dispatch("up", dict(args, lan=["web:80"], observe="web:80"))
        self.assertEqual(launch.call_args.kwargs["publish"], ["web:80"])
        self.assertEqual(launch.call_args.kwargs["observe"], "web:80")

    def test_reject_duplicate_publication(self):
        with self.assertRaisesRegex(ci.Issue, "only once"):
            self.plan(dict(web=dict(image="nginx", ports=["8090:80", "8091:80"])))

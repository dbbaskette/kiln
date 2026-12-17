import json
import unittest
from unittest.mock import patch

import chat
import discovery as d
import kit
import stacks
import kiln_ci as ci
import test_local
import workspace


class DiscoveryTests(unittest.TestCase):
    setUp = test_local.LocalTests.setUp

    def source(self, version="one"):
        folder = self.repo / "demo"
        folder.mkdir(exist_ok=True)
        (folder / "SKILL.md").write_text(
            f"---\nname: demo\ndescription: Demo skill\n---\n{version}\n"
        )
        return folder

    def op(self, action, **args):
        return d.dispatch(action, dict(revision=d.library()["revision"], **args))

    def save(self, version="one"):
        source = str(self.source(version))
        key = d.inspect(dict(source=source))["skill"]["id"]
        self.op("import", source=source, id=key)
        return key

    def profile(self):
        key = self.save()
        return self.op("profile", name="demo", skills=[key])["profiles"][0]

    def test_inspection_is_local_and_import_pins_contents(self):
        path = self.source()
        (path / "check.sh").write_text("#!/bin/sh\ncurl https://example.test\n")
        meta = d.inspect(dict(source=str(path)))["skill"]
        self.assertIn("Bundled scripts", meta["flags"])
        self.assertIn("Network or downloads", meta["flags"])
        self.assertFalse(d.library()["skills"])
        self.source("unexpected")
        with self.assertRaisesRegex(ci.Issue, "changed"):
            self.op("import", source=str(path), id=meta["id"])
        with self.assertRaises(ci.Issue):
            kit.drive(meta, "../check.sh")
        self.assertFalse(d.library()["skills"])

    def test_no_link_or_credential_import(self):
        path = self.source()
        link = path / "link"
        link.symlink_to(self.repo)
        with self.assertRaises(ci.Issue):
            d.snapshot(path)
        link.unlink()
        (path / "credentials.json").write_text("{}")
        with self.assertRaises(ci.Issue):
            d.snapshot(path)

    def test_revision_diff_and_optimistic_edits(self):
        old = self.save()
        delta = d.inspect(dict(source=str(self.source("two"))))["diff"]
        self.assertIn("+two", delta)
        with self.assertRaisesRegex(ci.Issue, "Refresh"):
            d.dispatch("forget", dict(id=old, revision=""))
        with self.assertRaisesRegex(ci.Issue, "one revision"):
            self.op("profile", name="demo", skills=[old, self.save("two")])

    def test_integrity_and_explicit_export(self):
        p = self.profile()
        out = self.repo / "export"
        self.op("export", name="demo", path=str(out))
        with self.assertRaises(ci.Issue):
            self.op("export", name="demo", path=str(out))
        self.assertTrue((out / "demo" / "SKILL.md").is_file())
        (d.materialize(p) / "demo" / "SKILL.md").write_text("tampered")
        with self.assertRaises(ci.Issue):
            d.materialize(p)
        key = p["members"]["demo"]
        (d.root() / "objects" / key / "SKILL.md").write_text("tampered")
        with self.assertRaises(ci.Issue):
            d.cached(key)

    def test_profile_pins_and_revocation(self):
        p = self.profile()
        vm = "vm:" + "a" * 64
        self.op("bind", target=vm, name=p["name"])
        self.assertEqual(
            self.op("mount", targets=[vm])["folder"], str(d.materialize(p))
        )
        with self.assertRaises(ci.Issue):
            self.op("forget", id=p["members"]["demo"])
        self.op("profile", name="demo", skills=[self.save("two")])
        self.assertIsNone(d.bound([vm]))
        self.assertEqual(self.op("mount", targets=[vm])["folder"], "")

    def test_chat_plan_detects_changed_grants_before_sign_in(self):
        ci.write(ci.project_file(self.id), ci.project_for(self.repo, self.config))
        p = self.profile()
        self.op("bind", name="demo", target="agent:codex:" + self.id)
        client = chat.Chat("codex")
        args = dict(project=str(self.repo))
        plan = client.call("workspace_plan", args)
        self.assertEqual(plan["skillProfile"], p)
        self.assertNotIn(
            "skillProfile", client.call("workspace_plan", dict(args, mode="local"))
        )
        self.op("remove", name="demo")
        with patch.object(workspace, "verify_login") as login:
            with self.assertRaisesRegex(ci.Issue, "Skill profile changed"):
                client.call(
                    "workspace_start",
                    dict(args, request_id=plan["request_id"], prompt="test"),
                )
            login.assert_not_called()

    def test_agent_respects_recipient_and_revocation(self):
        p = self.profile()
        t = "agent:codex:" + self.id
        with self.assertRaises(ci.Issue):
            self.op("bind", name="demo", target=t)
        ci.write(ci.project_file(self.id), ci.project_for(self.repo, self.config))
        self.op("bind", name="demo", target=t)
        self.assertIsNone(d.bound(["agent:claude:" + self.id]))

        def read(path="SKILL.md"):
            session = dict(
                mode="hybrid", events=str(ci.ROOT / "events"), skillTarget=t, skills=p
            )
            return workspace.respond(
                session,
                "tools/call",
                dict(name="kiln_skill", arguments=dict(name="demo", file=path)),
            )

        self.assertIn("Demo skill", read()["content"][0]["text"])
        self.assertTrue(read("../file")["isError"])
        self.op("remove", name="demo")
        self.assertTrue(read()["isError"])

    def test_kit_requires_pin_consent_and_interactive_launch(self):
        p = self.profile()
        pin = dict(profile="demo", stamp=p["stamp"])
        service = dict(
            image="alpine:3.22", command=["true"], **{"x-kiln": dict(skills=pin)}
        )
        source = {
            "services": {"work": service},
            "x-kiln": {"lifecycle": {"exitFrom": "work"}},
        }
        file = self.repo / "kiln-kit.yaml"
        file.write_text(json.dumps(source))
        args = dict(path=str(self.repo))
        plan = stacks.dispatch("plan", args)
        self.assertEqual(plan["nodes"][0]["skills"], p)
        with self.assertRaisesRegex(ci.Issue, "allow"):
            stacks.dispatch("up", dict(args, digest=plan["digest"]))
        with self.assertRaisesRegex(ci.Issue, "interactive"):
            stacks.check_plan(self.repo, dict(file=file.name))
        self.op("profile", name="demo", skills=[self.save("changed")])
        with self.assertRaisesRegex(ci.Issue, "pin"):
            stacks.dispatch("plan", args)

    def test_github_review_cache_is_pinned_and_save_rechecks(self):
        source = "github:example/repo/demo"
        folder = self.source()
        with patch.object(
            d, "fetch", return_value=(d.snapshot(folder), source, False)
        ) as fetch:
            meta = d.inspect(dict(source=source))["skill"]
            d.inspect(dict(source=source, reviewed=meta["id"], file="SKILL.md"))
            self.assertEqual(fetch.call_count, 1)
            self.op("import", source=source, id=meta["id"])
            self.assertEqual(fetch.call_count, 2)

    def test_chainguard_requires_verification(self):
        source = "skills.cgr.dev/public/github.com/example/demo:latest"

        def pull(args):
            self.assertEqual(args[:3], ["pull", "--verify", source])
            from pathlib import Path

            d.store_files(Path(args[-1]), d.snapshot(self.source()))

        with patch.object(d, "chain", side_effect=pull):
            self.assertTrue(d.inspect(dict(source=source))["skill"]["verified"])
        with patch.object(d, "chain", side_effect=ci.Issue("invalid")):
            with self.assertRaises(ci.Issue):
                d.inspect(dict(source=source))

    def test_docker_only_public_linux_variants(self):
        page = dict(
            next="next",
            results=[
                dict(
                    name="test",
                    images=[
                        dict(os="linux", architecture="arm64"),
                        dict(os="windows", architecture="amd64"),
                    ],
                ),
                dict(name="private", is_private=True),
            ],
        )
        with patch.object(d, "get", return_value=json.dumps(page)) as get:
            result = self.op("docker", namespace="library", repository="alpine")
            self.assertTrue(result["more"])
            self.assertEqual([r["name"] for r in result["rows"]], ["test"])
            self.assertEqual(len(result["rows"][0]["variants"]), 1)
            with self.assertRaises(ci.Issue):
                self.op("docker", namespace="../other")
            get.assert_called_once()

    def test_provisioning_is_allowlisted_and_opt_in(self):
        with self.assertRaises(ci.Issue):
            kit.provisioning(["node; echo unsupported"], False)
        self.assertNotIn(
            "brew", kit.provisioning([], False).replace("/opt/homebrew", "")
        )
        self.assertIn("brew install --cask codex", kit.provisioning(["codex"], False))
        self.assertIn("KilnSkills", kit.provisioning([], True))
        self.assertNotIn("KilnSkills", kit.provisioning([], False))

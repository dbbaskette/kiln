import contextlib
import http.client
import json
import os
import sys
import unittest
from unittest.mock import patch
import uuid

import chat
import hub
import guesthost
import investigate
import lab
import network
import studio
import tart_ci as ci
import test_local
import workspace


class LabTests(unittest.TestCase):
    def setUp(self):
        test_local.LocalTests.setUp(self)
        self.project = ci.project_for(self.repo, self.config)
        ci.write(ci.project_file(self.id), self.project)
        self.p = dict(
            id=uuid.uuid4().hex,
            name="Test",
            project=self.id,
            targets=["agent:codex"],
            tools=["studio_checks"],
        )
        self.data = dict(profiles=[self.p], revision="", servers=[])

    def test_profiles_do_not_cross_projects_clients_or_modes(self):
        hub.publish(self.data)
        grant = hub.scope(["agent:codex"], self.id)
        self.assertIsNone(hub.scope(["agent:claude"], self.id))
        self.assertIsNone(hub.scope(["agent:codex"], "b" * 32))
        for mode in workspace.MODES:
            s = dict(mode=mode, grant=grant)
            tools = workspace.respond(s, "tools/list", {})["tools"]
            self.assertIn("studio_checks", [t["name"] for t in tools])
            self.assertNotIn("studio_mock", [t["name"] for t in tools])
            self.assertTrue(
                workspace.respond(s, "tools/call", dict(name="studio_mock"))["isError"]
            )
            self.assertTrue(
                workspace.respond(
                    s,
                    "tools/call",
                    dict(name="studio_checks", arguments={"project": "other"}),
                )["isError"]
            )
        client = chat.Chat("codex")
        tools = client.respond("tools/list", {})["tools"]
        self.assertEqual(len(tools), 6)
        self.assertIn("studio_checks", tools[-1]["name"])
        self.assertEqual(len(chat.Chat("claude").respond("tools/list", {})["tools"]), 5)
        result = client.respond("tools/call", dict(name=tools[-1]["name"]))
        self.assertTrue(result["content"])
        plan = client.call("workspace_plan", dict(project=str(self.repo)))
        self.assertEqual(plan["profile"]["tools"], self.p["tools"])
        hub.publish(dict(self.data, profiles=[]))
        self.assertEqual(hub.resolve(grant), [])
        self.assertTrue(
            client.respond("tools/call", dict(name=tools[-1]["name"]))["isError"]
        )
        with self.assertRaises(ci.Issue):
            client.call(
                "workspace_start",
                dict(
                    project=str(self.repo), request_id=plan["request_id"], prompt="test"
                ),
            )

    def test_binding_precedence_and_guest_revocation(self):
        container = "container:" + str(uuid.uuid4()).upper()
        image = "image:sha256:" + "f" * 64
        self.p.update(targets=[image])
        self.data["profiles"].append(
            dict(
                self.p,
                name="Container",
                id=uuid.uuid4().hex,
                targets=[container],
                tools=["studio_gateway"],
            )
        )
        hub.publish(self.data)
        self.assertEqual(hub.scope([container, image])["tools"], ["studio_gateway"])
        envelope = dict(
            target=image,
            revision=self.data["revision"],
            request=dict(id=1, method="tools/list", target=container),
        )
        self.assertEqual(
            [t["name"] for t in guesthost.handle(envelope)["result"]["tools"]],
            ["studio_checks"],
        )
        envelope["revision"] = "stale"
        self.assertEqual(guesthost.handle(envelope)["result"]["tools"], [])
        with self.assertRaises(ci.Issue):
            hub.publish(dict(self.data, revision="stale"))

    def test_local_stdio_server_discovery_changes_and_redacted_audit(self):
        fixture = self.repo / "server.py"
        fixture.write_text("""
import sys,json,os
for line in sys.stdin:
    r=json.loads(line)
    if "id" not in r:continue
    result={"initialize":{"capabilities":{"tools":{}}},
            "tools/list":{"tools":[{"name":"echo","description":"demo","inputSchema":{"type":"object"}}]},
            "tools/call":{"content":[{"type":"text","text":os.getenv("PRIVATE_TEST","safe")}]}}[r["method"]]
    print(json.dumps(dict(id=r["id"],jsonrpc="2.0",result=result)),flush=True)
""")
        server = dict(name="demo", path=sys.executable, args=["-I", str(fixture)])
        server["tools"] = hub.remote(server)
        self.data.update(servers=[server])
        self.p.update(tools=["demo__echo"])
        hub.publish(self.data)
        grant = hub.scope(["agent:codex"], self.id)
        with patch.dict(os.environ, PRIVATE_TEST="fixture-secret"):
            out = hub.respond(
                grant,
                "tools/call",
                dict(name="demo__echo", arguments={"value": "fixture-secret"}),
            )
        self.assertEqual(out["content"][0]["text"], "safe")
        self.assertNotIn("fixture-secret", (ci.ROOT / "mcp-audit.json").read_text())
        fixture.write_text(
            fixture.read_text().replace(
                '"description":"demo"', '"description":"changed"'
            )
        )
        self.assertTrue(
            hub.respond(grant, "tools/call", dict(name="demo__echo"))["isError"]
        )

    def test_mock_trace_and_gateway(self):
        config = dict(
            alias="coffee",
            port=0,
            telemetry=True,
            mocks=[
                dict(method="GET", path="/api", body='{"price":3}', status=200, delay=0)
            ],
        )
        lab.save(self.id, config)
        job = ci.Pipeline(self.repo, self.config, "quick", self.directory, self.id)
        job.timeline = lab.Timeline(job)
        job.lab = config
        server = lab.fixture_server(job)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        gateway = network.Gateway(job, *server.server_address, False)
        self.addCleanup(gateway.close)

        def get():
            with contextlib.closing(
                http.client.HTTPConnection("127.0.0.1", gateway.server_port, timeout=5)
            ) as c:
                c.request(
                    "GET", "/api?private=data", headers={"Host": "coffee.localhost"}
                )
                r = c.getresponse()
                r.read()
                return r.status

        self.assertEqual(get(), 200)
        config["mocks"][0]["status"] = 429
        lab.save(self.id, config)
        self.assertEqual(get(), 429)
        with contextlib.closing(
            http.client.HTTPConnection(*server.server_address, timeout=5)
        ) as c:
            span = dict(
                traceId="a" * 32,
                spanId="b" * 16,
                kind=2,
                name="private-span",
                startTimeUnixNano="100",
                endTimeUnixNano="1000100",
            )
            payload = dict(resourceSpans=[dict(scopeSpans=[dict(spans=[span])])])
            c.request("POST", "/v1/traces", json.dumps(payload))
            self.assertEqual(c.getresponse().status, 200)
        job.timeline.flush()
        events = ci.load(job.dir / "events.json")
        self.assertEqual(len(events), 5)
        self.assertEqual(events[0]["ms"], 1)
        self.assertEqual(events[1]["trace"], events[2]["trace"])
        self.assertNotIn("private", json.dumps(events))
        with self.assertRaises(ci.Issue):
            lab.save(self.id, dict(config, alias="bad/host"))
        with self.assertRaises(ci.Issue):
            lab.save(self.id, dict(config, mocks=config["mocks"] * 2))
        for i in range(105):
            job.timeline.append("Gateway", "GET", 200, i)
        job.timeline.flush()
        self.assertEqual(len(ci.load(job.dir / "events.json")), 100)

    def test_bisect_and_diagnose(self):
        def check(job, step, output, env, state):
            if (job.source / "file").read_text() == "broken":
                state.update(exit=1)
                raise ci.Issue("Fixture")

        def run():
            return studio.launch(ci.Pipeline, self.project, self.config, "quick")

        def commit(name):
            ci.git(self.repo, "add", ".")
            ci.git(
                self.repo,
                "-c",
                "user.name=Test",
                "-c",
                "user.email=test@example.test",
                "commit",
                "-qm",
                name,
            )
            return ci.git(self.repo, "rev-parse", "HEAD").decode().strip()

        with patch.object(ci.Pipeline, "linux", check):
            run()
            (self.repo / "file").write_text("broken")
            (self.repo / "package-lock.json").write_text("{}")
            bad = commit("bad")
            (self.repo / "extra").write_text("edit")
            head = commit("newer")
            with self.assertRaises(ci.Issue):
                run()
            info = lab.diagnose(self.id)
            self.assertIn("package-lock.json changed", info["changes"])
            result = investigate.run(self.id, info["run"])
            self.assertIn(bad[:12], result["message"])
            self.assertEqual(
                ci.git(self.repo, "rev-parse", "HEAD").decode().strip(), head
            )
            self.assertEqual(lab.diagnose(self.id)["run"], info["run"])
            self.assertTrue(all(r["cleaned"] for r in lab.runs(self.id)))

    def test_live_refresh_is_project_scoped_and_does_not_rescan_history(self):
        uid = self.directory.name
        ci.write(self.directory / "run.json",
                 dict(id=uid, project=self.id, mode="environment", finished=123))
        with patch.object(lab, "runs", side_effect=AssertionError):
            params = dict(project=self.id, run=uid)
            self.assertEqual(hub.dispatch("observe", params)["run"], uid)
            with self.assertRaises(ci.Issue):
                hub.dispatch("observe", dict(params, project="e" * 32))

    def test_compact_history_preserves_old_active_jobs(self):
        for i in range(25):
            key = f"{i:032x}"
            ci.write(
                ci.ROOT / "runs" / key / "run.json",
                dict(
                    id=key,
                    started=i,
                    status="Running" if i == 0 else "Passed",
                    name="test",
                    mode="full",
                    project=self.id,
                    steps=[dict(private="ignored")],
                    finished=i + 1,
                ),
            )
        activity = ci.dispatch("status", "activity", "quick")
        self.assertEqual(len(activity["runs"]), 17)
        self.assertTrue(all(not r["steps"] for r in activity["runs"]))
        self.assertTrue(activity["more"])
        self.assertEqual(activity["runs"][-1]["status"], "Running")
        self.assertEqual(len(ci.dispatch("status", "5", "quick")["runs"]), 6)
        for i in [1, 2]:
            file = ci.ROOT / "runs" / f"{i:032x}" / "run.json"
            record = ci.load(file)
            record.update(cleaned=i != 1, mode="verify" if i == 2 else "quick")
            ci.write(file, record)
        self.assertEqual(len(ci.dispatch("status", "5", "quick")["runs"]), 8)

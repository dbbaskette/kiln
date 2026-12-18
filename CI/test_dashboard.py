import concurrent.futures
import contextlib
import http.client
import json
import os
from pathlib import Path
import ssl
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

import dashboard as dash
import kiln_ci as ci
import test_local


def fixture():
    return dict(name="Sample", sourceName="Catalog", project="abc", id="a"*32, queueTicket=42,
                started=100, admitted=110, mode="full", status="Running",
                path="/private/data", detail="confidential", branch="hidden", owned=["private-id"],
                steps=[dict(name="Integration", platform="arm64", status="Running", serviceNames=["postgres"],
                            env=dict(KEY="private"), command="confidential", container="private-id"),
                       dict(name="Security", platform="arm64", status="Waiting", trivy=True)])


class FifoTests(unittest.TestCase):
    def setUp(self):
        test_local.LocalTests.setUp(self)

    def test_orphan_skipped_and_clock_rollback_does_not_reorder(self):
        ci.ROOT.mkdir()
        folder = ci.ROOT / "queue-tickets"
        folder.mkdir()
        (folder / "1.ticket").touch()
        with patch.object(ci.time, "time_ns", side_effect=[100, 50]):
            with ci.queue_ticket() as first:
                with ci.queue_ticket() as second:
                    self.assertLess(first, second)
                    self.assertFalse(ci.queue_head(second))
                    self.assertTrue(ci.queue_head(first))
        self.assertEqual(list(folder.glob("*.ticket")), [])

    def test_slow_capture_cannot_be_overtaken_and_cancel_does_not_wedge_queue(self):
        import studio
        import cache_policy
        release = threading.Event()
        ready = [threading.Event() for _ in range(3)]
        ids = [str(i) * 32 for i in (1, 2, 3)]
        order = []

        def capture(job):
            index = ids.index(job.dir.name)
            ready[index].set()
            if not index:
                release.wait(8)

        def execute(job):
            order.append(job.dir.name)
            job.record["status"] = "Running"
            job.save()

        project = dict(path=str(self.repo), config=self.config)
        with contextlib.ExitStack() as stack:
            stack.enter_context(patch.object(ci.Pipeline, "capture", capture))
            stack.enter_context(patch.object(ci.Pipeline, "execute", execute))
            stack.enter_context(patch.object(studio, "admit"))
            stack.enter_context(patch.object(cache_policy, "maintain", return_value=None))
            pool = stack.enter_context(concurrent.futures.ThreadPoolExecutor(max_workers=3))
            jobs = []
            try:
                for i, uid in enumerate(ids):
                    jobs.append(pool.submit(ci.run_project, project, self.id, "full", run_id=uid))
                    self.assertTrue(ready[i].wait(4))
                rows, _ = ci.windowed_runs(10)
                self.assertEqual([r["id"] for r in sorted(rows, key=lambda r: r["queuePosition"])], ids)
                (ci.ROOT / "runs" / ids[1] / "cancel").touch()
                self.assertEqual(jobs[1].result(timeout=4)["status"], "Cancelled")
                self.assertEqual(order, [])
            finally:
                release.set()
            self.assertTrue(all(f.result(timeout=5)["cleaned"] for f in jobs))
        self.assertEqual(order, [ids[0], ids[2]])
        self.assertFalse(list((ci.ROOT / "queue-tickets").glob("*.ticket")))

    def test_positions_and_estimates_use_admitted_time_and_matching_history(self):
        active = fixture()
        waiting = [dict(active, status="Queued", queueTicket=i, admitted=None) for i in (2, 1)]
        history = [dict(active, status="Passed", admitted=10, finished=end) for end in (70, 90)]
        records = waiting + [active, *history, dict(history[0], project="other", finished=1900)]
        ci.queue_positions(records, 120)
        self.assertEqual([r["queuePosition"] for r in waiting], [2, 1])
        self.assertEqual([r["estimatedStart"] for r in waiting], [250, 180])
        ci.queue_positions(records, 181)
        self.assertNotIn("estimatedStart", waiting[0])


class DashboardTests(unittest.TestCase):
    def test_interfaces_exclude_public_tunnels_and_disabled_networks(self):
        raw = """lo0: flags=1<UP>
    inet 127.0.0.1 netmask 0xff000000
en0: flags=1<UP,RUNNING>
    inet 192.168.2.35 netmask 0xffffff00 broadcast 192.168.2.255
    status: active
utun4: flags=1<UP>
    inet 10.11.0.2 netmask 0xffffff00
en1: flags=1<UP>
    inet 8.8.8.8 netmask 0xffffff00
en2: flags=1<UP>
    inet 10.20.1.1 netmask 0xffffff00
    status: inactive
"""
        with patch.object(dash, "command", return_value=raw):
            self.assertEqual(dash.interfaces(), [dict(name="en0", ip="192.168.2.35", subnet="192.168.2.0/24")])

    def test_projection_never_returns_raw_record(self):
        payload = dash.overview([fixture()], {}, 140)
        self.assertNotRegex(json.dumps(payload), "private|hidden|confidential|command|env|branch|path|queueTicket")
        self.assertEqual(payload["active"][0]["project"], "Catalog")
        self.assertEqual(payload["active"][0]["steps"][0]["services"], ["postgres"])
        self.assertTrue(payload["active"][0]["steps"][1]["scan"])
        self.assertEqual(payload["health"]["guests"], 1)
        self.assertNotIn("private", dash.label("/private/path"))

    def test_expiry_rotation_and_attempt_limit(self):
        session = dash.Sessions()
        session.deadline = 0
        self.assertIsNone(session.pair(session.code))
        session.renew()
        code = session.code
        wrong = f"{(int(code)+1)%100000000:08d}"
        for _ in range(6):
            self.assertIsNone(session.pair(wrong))
        self.assertIsNone(session.pair(code))
        session.renew()
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            tokens = list(filter(None, pool.map(session.pair, [session.code]*4)))
        self.assertEqual(len(tokens), 1)
        session.devices[tokens[0]] = 0
        self.assertFalse(session.authorized(tokens[0]))

    def test_https_pair_read_replay_foreign_origin_and_stop(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            tls, fingerprint = dash.identity(folder, "127.0.0.1", "kiln.local")
            self.assertEqual(fingerprint, dash.identity(folder, "127.0.0.1", "kiln.local")[1])
            pem = next(folder.glob("*.pem"))
            self.assertEqual(pem.stat().st_mode & 0o077, 0)
            context = ssl.create_default_context(cafile=str(pem))
            with dash.Server("127.0.0.1", "127.0.0.0/8", "kiln.local", tls, 0) as server:
                self.assertFalse(server.verify_request(None, ("10.1.2.3", 5000)))
                origin = "https://" + server.hosts[0]
                def request(path="/api/status", body=None, **headers):
                    conn = http.client.HTTPSConnection("127.0.0.1", server.server_port, context=context, timeout=5)
                    with contextlib.closing(conn):
                        conn.request("GET" if body is None else "POST", path, body, headers)
                        reply = conn.getresponse()
                        return reply.status, reply.read(), reply.headers

                thread = threading.Thread(target=server.serve_forever, daemon=True)
                thread.start()
                try:
                    self.assertEqual(request("/")[0], 200)
                    self.assertEqual(request("/app.js")[0], 200)
                    self.assertEqual(request()[0], 401)
                    code = server.sessions.code
                    self.assertEqual(request("/pair", code, Origin="https://evil.invalid")[0], 403)
                    status, _, headers = request("/pair", code, Origin=origin)
                    self.assertEqual(status, 204)
                    value = headers["Set-Cookie"]
                    self.assertIn("Secure; HttpOnly; SameSite=Strict", value)
                    cookie = value.split(";")[0]
                    self.assertEqual(request("/pair", code, Origin=origin)[0], 403)
                    self.assertEqual(request(Host="wrong.local", Cookie=cookie)[0], 403)
                    self.assertEqual(request(Cookie=cookie, Origin="https://evil.invalid")[0], 403)
                    self.assertEqual(request("/api/cancel", code, Cookie=cookie, Origin=origin)[0], 403)
                    self.assertEqual(request("/../run.json", Cookie=cookie)[0], 404)
                    with patch.object(ci, "windowed_runs", return_value=([fixture()], False)):
                        status, data, headers = request(Cookie=cookie)
                    self.assertEqual(status, 200)
                    self.assertEqual(headers["Cache-Control"], "no-store")
                    self.assertEqual(json.loads(data)["active"][0]["project"], "Catalog")
                finally:
                    server.shutdown()
                    thread.join(5)
            self.assertFalse(dash.Sessions().authorized(cookie.split("=")[1]))
            with self.assertRaises(OSError):
                request(Cookie=cookie)

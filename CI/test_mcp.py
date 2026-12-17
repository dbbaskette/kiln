import base64
import hashlib
import http.client
import io
import json
import threading
import time
import unittest
from unittest.mock import Mock, patch
from urllib.parse import parse_qs, urlencode, urlsplit
import uuid

import guesthost
import hub
import mcp_remote as remote
import kiln_ci as ci
import test_local


class AccessTests(unittest.TestCase):
    def test_cloud_tools_only_expose_scoped_metadata(self):
        a = dict(project="a", started=1, method="buildpacks", status="Passed", private="sensitive",
                 steps=[dict(platform="kubernetes", status="Passed", clusters=[dict(version="1.37")])])
        with patch.object(ci, "history", return_value=[a,dict(a,project="b",started=2)]):
            builds = hub.builtin("a", "studio_buildpacks")["builds"]
            checks = hub.builtin("a", "studio_kubernetes")
        for rows in (builds, checks):
            self.assertEqual([r["started"] for r in rows], [1])
            self.assertNotIn("sensitive", json.dumps(rows))
        self.assertEqual(checks[0]["clusters"][0]["version"], "1.37")

    def setUp(self):
        test_local.LocalTests.setUp(self)
        ci.write(ci.project_file(self.id), ci.project_for(self.repo, self.config))
        self.target = "image:sha256:" + "a" * 64
        self.container = "container:" + str(uuid.uuid4()).upper()
        self.profile = dict(
            id=uuid.uuid4().hex,
            project=self.id,
            name="Guest",
            targets=[self.target],
            guestHTTP=True,
            tools=["studio_checks"],
        )
        self.params = dict(
            profile=self.profile["id"],
            target=self.target,
            candidates=[self.container, self.target],
            project=self.id,
        )
        self.data = hub.publish(dict(revision="", profiles=[self.profile], servers=[]))
        self.server = dict(
            path="https://example.org/mcp",
            name="demo",
            args=[],
            auth="bearer",
            credential=uuid.uuid4().hex,
            tools=[],
        )

    def test_image_grant_yields_to_explicit_assignment(self):
        self.assertEqual(hub.dispatch("probe", self.params), ["studio_checks"])
        self.assertIsNone(guesthost.grant_for(dict(self.params, project="b" * 32)))
        self.data["profiles"].append(
            dict(
                self.profile,
                id=uuid.uuid4().hex,
                name="Override",
                targets=[self.container],
            )
        )
        hub.publish(self.data)
        self.assertIsNone(guesthost.grant_for(self.params))
        with self.assertRaises(ci.Issue):
            hub.dispatch("probe", dict(self.params, target="agent:claude"))

    def test_missing_server_does_not_block_revocation(self):
        path = self.repo/"tool"
        path.write_text("fixture")
        path.chmod(0o700)
        server = dict(name="tool", path=str(path), args=[],
                      tools=[dict(name="check", description="", schema="{}")])
        self.profile["tools"] = ["tool__check"]
        data = hub.publish(dict(self.data, servers=[server]))
        path.unlink()
        data["profiles"][0]["targets"] = []
        hub.publish(data)
        data["profiles"][0]["targets"] = [self.target]
        with self.assertRaises(ci.Issue):
            hub.publish(data)

    def test_guest_transport(self):
        server = guesthost.Gateway("127.0.0.1", "127.0.0.1", self.params)
        self.addCleanup(server.close)
        self.assertFalse(server.verify_request(Mock(), ("127.0.0.2", 1)))

        def send(
            expected,
            method="tools/list",
            verb="POST",
            notify=False,
            headers=None,
            params=None,
        ):
            conn = http.client.HTTPConnection(server.authority, timeout=4)
            message = dict(jsonrpc="2.0", method=method, params=params or {})
            if not notify:
                message["id"] = 123
            try:
                conn.request(
                    verb,
                    "/mcp",
                    json.dumps(message),
                    {
                        "Authorization": "Bearer " + server.token,
                        "Content-Type": "application/json",
                        **(headers or {}),
                    },
                )
                response = conn.getresponse()
                self.assertEqual(response.status, expected)
                body = response.read()
                if expected == 200:
                    return json.loads(body)["result"]
            finally:
                conn.close()

        send(403, headers={"Origin": "https://example.org"})
        send(403, headers={"Host": "example.org"})
        send(401, headers={"Authorization": "Bearer wrong"})
        send(400, headers={"MCP-Protocol-Version": "future"})
        send(405, verb="GET")
        self.assertEqual(
            send(200, "initialize", params={"protocolVersion": "2025-11-25"})[
                "protocolVersion"
            ],
            "2025-11-25",
        )
        send(202, "notifications/initialized", notify=True)
        self.assertEqual(send(200)["tools"][0]["name"], "studio_checks")
        self.assertTrue(
            send(200, "tools/call", params={"name": "studio_mock"})["isError"]
        )
        self.profile["tools"] = ["studio_mock"]
        hub.publish(self.data)
        self.assertEqual(send(200)["tools"][0]["name"], "studio_mock")
        self.profile["guestHTTP"] = False
        hub.publish(self.data)
        send(403)
        self.assertTrue(guesthost.grant_for(self.params))
        hub.publish(dict(self.data, profiles=[]))
        send(403)

    def test_https_session_pages_pinning_and_credential_lifecycle(self):
        secret = "fixture-sensitive-value"
        schema = {"type": "object"}

        def exchange(url, method, headers, body, deadline, event_id=None):
            self.assertEqual(headers["Authorization"], "Bearer " + secret)
            if method == "DELETE":
                return {}, {}
            msg = json.loads(body)
            if msg["method"] == "initialize":
                result = dict(capabilities={"tools": {}}, protocolVersion="2025-06-18")
            elif msg["method"] == "notifications/initialized":
                return {}, {}
            elif msg["method"] == "tools/list":
                self.assertEqual(headers["Mcp-Session-Id"], "temporary")
                if msg["params"].get("cursor"):
                    result = dict(tools=[dict(name="checks", inputSchema=schema)])
                else:
                    result = dict(
                        nextCursor="page",
                        tools=[dict(name="other", inputSchema={"type": "object"})],
                    )
            else:
                result = dict(content=[dict(type="text", text="success")])
            return dict(jsonrpc="2.0", id=event_id, result=result), {
                "Mcp-Session-Id": "temporary"
            }

        with (
            patch.object(remote, "exchange", side_effect=exchange),
            patch.object(remote, "keychain", return_value=secret) as key,
        ):
            args = dict(
                server=self.server, token=secret, revision=self.data["revision"]
            )
            data = hub.dispatch("authorize", args)
            self.assertNotIn(secret, json.dumps(data))
            saved = data["servers"][0]
            key.assert_called_once_with(saved, "put", secret)
            self.assertEqual(len(saved["tools"]), 2)
            self.assertEqual(
                hub.dispatch(
                    "authorize", dict(args, server=saved, revision=data["revision"])
                ),
                data,
            )
            key.assert_called_with(saved, "update", secret)
            self.assertEqual(
                hub.remote(saved, "checks", {})["content"][0]["text"], "success"
            )
            data["profiles"][0]["tools"] = ["demo__checks"]
            hub.publish(data)
            self.assertEqual(hub.dispatch("probe", self.params), ["demo__checks"])
            schema["description"] = "changed"
            with self.assertRaises(ci.Issue):
                hub.dispatch("probe", self.params)
            with self.assertRaises(ci.Issue):
                hub.remote(saved, "checks", {})
            with self.assertRaises(ci.Issue):
                hub.dispatch("forget-credential", dict(server=saved))
            hub.publish(dict(data, profiles=[], servers=[]))
            hub.dispatch("forget-credential", dict(server=saved))
            key.assert_called_with(saved, "delete")

    def test_bad_endpoints_and_credentials(self):
        for path in (
            "http://example.org",
            "https://user@example.org",
            "https://localhost",
            "https://127.0.0.1",
            "https://example.org:8888/",
            "https://example.org?secret=data",
        ):
            with self.assertRaises(ci.Issue):
                remote.validate(dict(self.server, path=path))
        for value in ("", "newline\r\n", "a b"):
            with self.assertRaises(ci.Issue):
                remote.check_token(value)
        with (
            patch.object(remote.shared, "public_ip", side_effect=OSError()),
            patch.object(remote.http.client, "HTTPSConnection") as conn,
        ):
            with self.assertRaises(ci.Issue):
                hub.remote(self.server, token="fixture")
            conn.assert_not_called()
        with (
            patch.object(remote, "keychain") as key,
            patch.object(hub, "remote", return_value=[]),
            patch.object(hub, "publish", side_effect=ci.Issue()),
        ):
            with self.assertRaises(ci.Issue):
                hub.dispatch(
                    "authorize",
                    dict(
                        server=self.server, revision=self.data["revision"], token="test"
                    ),
                )
            self.assertEqual([c.args[1] for c in key.call_args_list], ["put", "delete"])

    def test_sse_ignores_unrelated_events_and_refuses_redirects(self):
        response = Mock(status=200)
        response.headers.get_content_type.return_value = "text/event-stream"
        response.readline = io.BytesIO(b'data: {"id":2}\n\ndata: {"id":1}\n\n').readline
        with (
            patch.object(remote.shared, "public_ip", return_value="192.0.2.1"),
            patch.object(remote.http.client, "HTTPSConnection") as conn,
        ):
            conn.return_value.getresponse.return_value = response
            args = (self.server["path"], "POST", {}, b"", time.monotonic() + 4)
            self.assertEqual(remote.exchange(*args, event_id=1)[0], {"id": 1})
            response.status = 302
            with self.assertRaises(ci.Issue):
                remote.exchange(*args)

    def test_oauth_callback_and_pkce(self):
        issuer = "https://example.org"
        server = dict(self.server, auth="oauth", clientID="client")
        replies = []

        def callback(url):
            redirect = urlsplit(self.params["redirect_uri"][0])
            for state in ["mismatch", self.params["state"][0]]:
                conn = http.client.HTTPConnection(redirect.netloc, timeout=3)
                conn.request(
                    "GET",
                    redirect.path + "?" + urlencode(dict(code="abc", state=state)),
                )
                replies.append(conn.getresponse().status)
                conn.close()

        def browser(argv, **kwargs):
            self.params = parse_qs(urlsplit(argv[1]).query)
            self.thread = threading.Thread(target=callback, args=(argv[1],))
            self.thread.start()

        def exchange(url, method, headers, body, deadline):
            if method == "GET":
                return dict(
                    issuer=issuer,
                    code_challenge_methods_supported=["S256"],
                    authorization_endpoint=issuer + "/auth",
                    token_endpoint=issuer + "/token",
                ), {}
            params = parse_qs(body.decode())
            challenge = (
                base64.urlsafe_b64encode(
                    hashlib.sha256(params["code_verifier"][0].encode()).digest()
                )
                .decode()
                .rstrip("=")
            )
            self.assertEqual(self.params["code_challenge"], [challenge])
            self.assertEqual(params["resource"], [server["path"]])
            return dict(token_type="Bearer", access_token="temporary"), {}

        with (
            patch.object(remote.subprocess, "run", side_effect=browser),
            patch.object(remote, "exchange", side_effect=exchange),
        ):
            self.assertEqual(remote.oauth(server), "temporary")
        self.thread.join(4)
        self.assertEqual(replies, [400, 200])

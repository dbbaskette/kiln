"""Host-side, short-lived HTTPS MCP client. No ambient proxy, cookies or redirects."""

import base64
import contextlib
import hashlib
import http.client
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
from pathlib import Path
import re
import secrets
import socket
import ssl
import subprocess
import time
from urllib.parse import parse_qs, urlencode, urlsplit

import shared
import tart_ci as ci

LIMIT = 262144
VERSIONS = ("2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25")


def endpoint(url):
    ci.check(
        isinstance(url, str)
        and len(url) <= 2048
        and url.isascii()
        and not re.search(r"[\s\\?#\x00-\x1f\x7f]", url),
        "Use a public HTTPS URL without a query or fragment.",
    )
    p = urlsplit(url)
    ci.check(
        p.scheme == "https"
        and p.hostname
        and p.netloc == p.hostname
        and re.fullmatch(r"[a-z0-9][a-z0-9.-]+\.[a-z]{2,63}", p.hostname)
        and ".." not in p.hostname,
        "Use a public HTTPS hostname on port 443 without credentials.",
    )
    return p


def validate(server):
    endpoint(server["path"])
    auth = server.get("auth", "none")
    ci.check(
        auth in ("none", "bearer", "oauth") and server["args"] == [],
        "Invalid remote server configuration.",
    )
    ci.check(
        auth != "oauth" or re.fullmatch(r"[!-~]{1,512}", server.get("clientID", "")),
        "Enter the registered public OAuth client ID.",
    )
    if server.get("issuer"):
        endpoint(server["issuer"])
    if auth != "none":
        ci.identifier(server["credential"])


def account(server):
    validate(server)
    identity = [
        server.get(k)
        for k in ("name", "path", "auth", "clientID", "issuer", "credential")
    ]
    return hashlib.sha256(json.dumps(identity).encode()).hexdigest()


def keychain(server, action, value=None):
    binary = Path(__file__).resolve().parents[2] / "MacOS/KilnMCPKey"
    request = dict(action=action, account=account(server), value=value)
    result = subprocess.run(
        [binary], input=json.dumps(request).encode(), capture_output=True, timeout=12
    )
    ci.check(
        result.returncode == 0,
        "Keychain access failed. Unlock your Mac or reconnect the server.",
    )
    return result.stdout.decode()


def exchange(url, method, headers, body, deadline, *, event_id=None):
    p = endpoint(url)
    address = shared.public_ip(p.hostname)
    left = deadline - time.monotonic()
    ci.check(left > 0, "MCP connection timed out.")
    conn = http.client.HTTPSConnection(
        p.hostname, context=ssl.create_default_context(), timeout=min(10, left)
    )
    conn._create_connection = lambda *a, **kw: socket.create_connection(
        (address, 443), min(10, left)
    )
    try:
        conn.request(method, p.path or "/", body, headers)
        response = conn.getresponse()
        if response.status in (401, 403):
            raise ci.Issue(
                "Authorization rejected. Check the server and reconnect its credential."
            )
        ci.check(
            200 <= response.status < 300,
            f"Remote server returned HTTP {response.status}.",
        )
        if response.status in (202, 204) or method == "DELETE":
            return {}, response.headers
        if (
            response.headers.get_content_type() == "text/event-stream"
            and event_id is not None
        ):
            remaining, lines = LIMIT, []
            while remaining > 0 and time.monotonic() < deadline:
                line = response.readline(remaining + 1)
                remaining -= len(line)
                ci.check(line and remaining >= 0, "Incomplete MCP event.")
                if line.startswith(b"data:"):
                    lines.append(line[5:].strip())
                elif not line.strip() and lines:
                    msg = json.loads(b"\n".join(lines))
                    if msg.get("id") == event_id:
                        return msg, response.headers
                    lines = []
            raise ci.Issue("MCP event limit reached.")
        data = response.read(LIMIT + 1)
        ci.check(len(data) <= LIMIT, "Remote response too large.")
        return json.loads(data), response.headers
    finally:
        conn.close()


def oauth(server):
    """Authorization code + PKCE for pre-registered public clients with loopback redirects."""
    resource = server["path"]
    issuer = server.get("issuer") or "https://" + endpoint(resource).netloc
    authority = endpoint(issuer)
    metadata_url = (
        "https://"
        + authority.netloc
        + "/.well-known/oauth-authorization-server"
        + authority.path.rstrip("/")
    )
    config, _ = exchange(
        metadata_url, "GET", {"Accept": "application/json"}, None, time.monotonic() + 12
    )
    ci.check(
        config.get("issuer") == issuer
        and "S256" in config.get("code_challenge_methods_supported", []),
        "Check the OAuth issuer and its S256 support.",
    )
    auth, token = config["authorization_endpoint"], config["token_endpoint"]
    ci.check(
        endpoint(auth).netloc == endpoint(token).netloc == authority.netloc,
        "OAuth endpoints must share the issuer origin.",
    )
    verifier, state = secrets.token_urlsafe(48), secrets.token_urlsafe(32)
    challenge = (
        base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest())
        .decode()
        .rstrip("=")
    )
    code = []

    class Callback(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            url = urlsplit(self.path)
            q = parse_qs(url.query)
            if (
                self.headers.get("Host") != host
                or url.path != "/callback"
                or url.netloc
                or q.get("state") != [state]
                or q.get("iss", [issuer]) != [issuer]
            ):
                return self.send_error(400)
            code.append(q.get("code", [""])[0])
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            self.wfile.write(b"Return to Kiln to finish connecting.")

    with HTTPServer(("127.0.0.1", 0), Callback) as listener:
        host = f"127.0.0.1:{listener.server_port}"
        redirect = f"http://{host}/callback"
        common = dict(
            resource=resource, client_id=server["clientID"], redirect_uri=redirect
        )
        params = dict(
            common,
            response_type="code",
            state=state,
            code_challenge=challenge,
            code_challenge_method="S256",
        )
        subprocess.run(
            ["/usr/bin/open", auth + "?" + urlencode(params)],
            check=True,
            timeout=8,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        listener.timeout = 1
        Callback.timeout = 3
        until = time.monotonic() + 120
        while not code and time.monotonic() < until:
            listener.handle_request()
    ci.check(code and code[0], "Sign-in was cancelled or timed out.")
    body = urlencode(
        dict(
            common,
            code=code[0],
            grant_type="authorization_code",
            code_verifier=verifier,
        )
    )
    reply, _ = exchange(
        token,
        "POST",
        {"Content-Type": "application/x-www-form-urlencoded"},
        body.encode(),
        time.monotonic() + 12,
    )
    ci.check(
        reply.get("token_type", "").lower() == "bearer",
        "Expected an OAuth bearer token.",
    )
    return reply["access_token"]


def check_token(token):
    ci.check(
        isinstance(token, str) and re.fullmatch(r"[!-~]{1,8192}", token),
        "Invalid bearer token.",
    )
    return token


class Remote:
    def __init__(self, server, token=None):
        validate(server)
        self.url = server["path"]
        self.seq = 0
        self.until = time.monotonic() + 18
        self.headers = {
            "Accept": "application/json, text/event-stream",
            "Content-Type": "application/json",
        }
        if server.get("auth", "none") != "none":
            self.headers["Authorization"] = "Bearer " + check_token(
                token or keychain(server, "get")
            )

    def send(self, method, params, notify=False):
        self.seq += 1
        message = dict(jsonrpc="2.0", method=method, params=params)
        if not notify:
            message["id"] = self.seq
        body = json.dumps(message).encode()
        ci.check(len(body) <= LIMIT, "MCP request too large.")
        reply, headers = exchange(
            self.url, "POST", self.headers, body, self.until, event_id=self.seq
        )
        if notify:
            return
        ci.check(
            reply.get("id") == self.seq
            and reply.get("jsonrpc") == "2.0"
            and "result" in reply
            and "method" not in reply,
            "Unexpected MCP response.",
        )
        if method == "initialize":
            version = reply["result"].get("protocolVersion")
            ci.check(version in VERSIONS, "Incompatible MCP version.")
            self.headers["MCP-Protocol-Version"] = version
            session = headers.get("Mcp-Session-Id")
            if session:
                ci.check(
                    re.fullmatch(r"[!-~]{1,1024}", session), "Invalid MCP session."
                )
                self.headers["Mcp-Session-Id"] = session
        return reply["result"]

    def close(self):
        if "Mcp-Session-Id" in self.headers:
            with contextlib.suppress(Exception):
                exchange(
                    self.url,
                    "DELETE",
                    self.headers,
                    None,
                    min(self.until, time.monotonic() + 2),
                )

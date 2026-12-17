"""Guest MCP. The trusted launcher supplies the binding, never the guest."""

import hmac
import json
import os
from pathlib import Path
import secrets
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import hub  # noqa: E402
import packages  # noqa: E402
import kiln_ci as ci  # noqa: E402


def grant_for(data):
    catalog = hub.read()
    grant = hub.scope(data.get("candidates", [data["target"]]), data=catalog)
    if "profile" not in data:
        return grant if catalog["revision"] == data["revision"] else None
    if (
        not grant
        or grant["target"] != data["target"]
        or grant["id"] != data["profile"]
        or grant["project"] != data["project"]
    ):
        return None
    if data.get("http") and not any(
        p["id"] == grant["id"] and p.get("guestHTTP") is True
        for p in catalog["profiles"]
    ):
        return None
    return grant


def handle(data):
    message = data["request"]
    try:
        result = hub.respond(
            grant_for(data), message["method"], message.get("params", {})
        )
        return dict(id=message["id"], jsonrpc="2.0", result=result)
    except Exception:
        return dict(
            id=message.get("id"),
            jsonrpc="2.0",
            error=dict(code=-32600, message="Request unavailable."),
        )


class Request(packages.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def valid(self):
        if (
            self.headers.get_all("Host") != [self.server.authority]
            or "Origin" in self.headers
        ):
            self.send_error(403)
        elif self.path != "/mcp":
            self.send_error(404)
        elif not hmac.compare_digest(
            self.headers.get("Authorization", "").encode(),
            b"Bearer " + self.server.token.encode(),
        ):
            self.send_error(401)
        elif not grant_for(self.server.binding):
            self.send_error(403)
        else:
            return True
        return False

    def do_GET(self):
        if self.valid():
            self.send_response(405)
            self.send_header("Allow", "POST")
            self.end_headers()

    def do_POST(self):
        if not self.valid():
            return
        if self.headers.get_content_type() != "application/json":
            return self.send_error(415)
        if (
            "Transfer-Encoding" in self.headers
            or len(self.headers.get_all("Content-Length", [])) != 1
        ):
            return self.send_error(400)
        try:
            n = int(self.headers["Content-Length"])
            if not 0 < n <= 65536:
                return self.send_error(413)
            version = self.headers.get("MCP-Protocol-Version")
            if version and version not in hub.VERSIONS:
                return self.send_error(400)
            message = json.loads(self.rfile.read(n))
            if not isinstance(message, dict) or message.get("jsonrpc") != "2.0":
                return self.send_error(400)
            if "id" not in message or "method" not in message:
                if not (
                    str(message.get("method", "")).startswith("notifications/")
                    or "id" in message
                    and ("result" in message or "error" in message)
                ):
                    return self.send_error(400)
                self.send_response(202)
                self.end_headers()
                return
            result = handle(dict(self.server.binding, request=message))
            payload = json.dumps(result).encode()
            if len(payload) > 1048576:
                return self.send_error(502)
        except (ValueError, TypeError, RecursionError):
            return self.send_error(400)
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


class Gateway(packages.Central):
    def __init__(self, host, peer, binding):
        self.binding = dict(binding, http=True)
        self.token = secrets.token_hex(32)
        super().__init__(host, peer, None, None, handler=Request)
        self.authority = f"{host}:{self.server_port}"


def serve(data):
    peer = data.pop("peer")
    server = Gateway(ci.Relay.bridge(peer), peer, data)
    try:
        print(
            json.dumps(
                dict(endpoint="http://" + server.authority + "/mcp", token=server.token)
            ),
            flush=True,
        )
        sys.stdin.read(1)
    finally:
        server.close()


if __name__ == "__main__":
    os.umask(0o077)
    if sys.argv[1:] == ["serve"]:
        serve(json.loads(sys.stdin.readline()))
    else:
        print(json.dumps(handle(json.load(sys.stdin))))

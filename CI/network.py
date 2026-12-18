"""One gateway per app. Additional IPv4 listeners require explicit launch-time consent."""

import ipaddress

from collections import deque
from http.server import BaseHTTPRequestHandler
import lab
import uuid
import re
import select
import socket
import ssl
import subprocess as sp
import threading
import time

import kiln_ci as ci


class Route(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def handle(self):
        self.connection.settimeout(15)
        try:
            self.forward()
        except (OSError, ValueError):
            return

    def forward(self):
        # Inspect only the method, never store query strings, cookies, credentials or bodies.
        header = b""
        while b"\r\n\r\n" not in header:
            block = self.connection.recv(8192)
            if not block or len(header) > 65536:
                return
            header += block
        head, body = header.split(b"\r\n\r\n", 1)
        lines = head.split(b"\r\n")
        method, path, version = lines[0].split(b" ")
        if not re.fullmatch(rb"[A-Z]{3,12}", method) or not path.startswith(b"/"):
            return
        hosts = [
            line.split(b":", 1)[1].strip().decode().lower()
            for line in lines[1:]
            if line.lower().startswith(b"host:")
        ]
        address = self.connection.getsockname()[0]
        names = self.server.names if address == "127.0.0.1" else [address]
        if len(hosts) != 1 or not any(
            hosts[0] in (name, f"{name}:{self.server.server_port}") for name in names
        ):
            return
        trace = uuid.uuid4().hex
        parent = uuid.uuid4().hex[:16]
        lines = [line for line in lines if not line.lower().startswith(b"traceparent:")]
        lines.append(f"traceparent: 00-{trace}-{parent}-01".encode())
        if not any(line.lower().startswith(b"upgrade:") for line in lines):
            lines = [
                line for line in lines if not line.lower().startswith(b"connection:")
            ]
            lines.append(b"Connection: close")
        head = b"\r\n".join(lines)
        started = time.monotonic()
        first = True
        with ci.Relay.connection(self.server.destination, self.server.guest_transport) as remote:
            remote.settimeout(60)
            remote.sendall(head + b"\r\n\r\n" + body)
            self.server.hit(method.decode())
            while not self.server.stopped.is_set():
                reads, _, _ = select.select([self.connection, remote], [], [], 1)
                for sock in reads:
                    data = sock.recv(65536)
                    if not data:
                        return
                    if first and sock is remote:
                        first = False
                        match = re.match(rb"HTTP/\d\.\d (\d{3})", data)
                        if hasattr(self.server.job, "timeline"):
                            self.server.job.timeline.append(
                                "Gateway",
                                method.decode(),
                                int(match[1]) if match else 0,
                                (time.monotonic() - started) * 1000,
                                trace,
                                parent,
                            )
                    (self.connection if sock is remote else remote).sendall(data)
                    self.server.touch()


def shared_addresses(values):
    """Never accept wildcards, DNS names, loopback aliases or config-sourced bind settings."""
    ci.check(isinstance(values, list) and len(values) <= 32, "Invalid gateway interfaces.")
    result = []
    for value in values:
        try:
            addr = ipaddress.IPv4Address(value)
        except (ValueError, TypeError) as exc:
            raise ci.Issue("Choose a Mac IPv4 address.") from exc
        ci.check(isinstance(value, str) and str(addr) == value and not (
            addr.is_loopback or addr.is_unspecified or addr.is_multicast or addr.is_reserved
            or value.startswith("0.") or value in result
        ), "Choose distinct, non-loopback Mac IPv4 addresses.")
        result.append(value)
    return result


class Gateway(lab.BoundedServer):
    def __init__(self, job, ip, port, tls):
        self.job = job
        self.destination = (ip, port)
        self.guest_transport = getattr(job, "guest_transport", False)
        if self.guest_transport:
            ci.Relay.bridge(ip)
        name = (
            re.sub("[^a-z0-9]+", "-", job.repo.name.lower()).strip("-")[:48].strip("-")
            or "app"
        )
        settings = getattr(job, "lab", {})
        name = settings.get("alias") or name
        self.names = [name + ".localhost", "localhost", "127.0.0.1"]
        addresses = shared_addresses(getattr(job, "share_addresses", []))
        self.activity = job.dir / "activity"
        self.activity.touch()
        self.events = deque(maxlen=20)
        self.guard = threading.Lock()
        self.stopped = threading.Event()
        self.context = None
        if tls:
            key, cert = job.dir / "server.key", job.dir / "localhost.crt"
            config = job.dir / "tls.cnf"
            config.write_text(
                "[req]\ndistinguished_name=dn\nprompt=no\nx509_extensions=ext\n[dn]\nCN="
                + self.names[0]
                + "\n[ext]\nsubjectAltName=DNS:"
                + self.names[0]
                + ",DNS:localhost,IP:127.0.0.1"
                + "".join(",IP:" + address for address in addresses) + "\n"
            )
            sp.run(
                [
                    "/usr/bin/openssl",
                    "req",
                    "-x509",
                    "-newkey",
                    "rsa:2048",
                    "-nodes",
                    "-keyout",
                    key,
                    "-out",
                    cert,
                    "-days",
                    "2",
                    "-config",
                    config,
                ],
                capture_output=True,
                check=True,
                timeout=20,
            )
            self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            self.context.load_cert_chain(cert, key)
            key.unlink()
        self.listeners = []
        try:
            super().__init__(("127.0.0.1", settings.get("port", 0)), Route)
            self.listeners.append(self)
            for address in addresses:
                listener = lab.BoundedServer((address, self.server_port), Route)
                # All interfaces share this gateway's connection limit, TLS, activity and traces.
                listener.process_request = self.process_request
                self.listeners.append(listener)
        except OSError as error:
            for listener in self.listeners:
                listener.server_close()
            raise ci.Issue(
                "Gateway port or address unavailable. Check the network or choose another port in Gateway."
            ) from error
        self.route = (
            "https" if tls else "http"
        ) + f"://{self.names[0]}:{self.server_port}"
        self.endpoint = self.route.replace(self.names[0], "127.0.0.1")
        self.shared = [self.route.replace(self.names[0], address) for address in addresses]
        for listener in self.listeners:
            threading.Thread(target=listener.serve_forever, args=(0.1,), daemon=True).start()

    def finish_request(self, request, client_address):
        if self.context:
            request.settimeout(8)
            try:
                with self.context.wrap_socket(request, server_side=True) as tls:
                    super().finish_request(tls, client_address)
            except OSError:
                return
        else:
            super().finish_request(request, client_address)

    def hit(self, method):
        with self.guard:
            self.events.appendleft(dict(method=method, at=time.time()))
            ci.write(self.job.dir / "requests.json", list(self.events))
        self.touch()

    def touch(self):
        if time.time() - self.activity.stat().st_mtime > 1:
            self.activity.touch()

    def close(self):
        self.stopped.set()
        for listener in self.listeners:
            listener.shutdown()
            listener.server_close()

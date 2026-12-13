"""One loopback gateway per app. Forward traffic only to the designated guest."""

from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import re
import select
import socket
import ssl
import subprocess as sp
import threading
import time

import tart_ci as ci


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
        if len(hosts) != 1 or hosts[0].split(":")[0] not in self.server.names:
            return
        with socket.create_connection(self.server.destination, timeout=5) as remote:
            remote.sendall(head + b"\r\n\r\n" + body)
            self.server.hit(method.decode())
            while not self.server.stopped.is_set():
                reads, _, _ = select.select([self.connection, remote], [], [], 1)
                for sock in reads:
                    data = sock.recv(65536)
                    if not data:
                        return
                    (self.connection if sock is remote else remote).sendall(data)
                    self.server.touch()


class Gateway(ThreadingHTTPServer):
    def __init__(self, job, ip, port, tls):
        self.job = job
        self.destination = (ip, port)
        name = re.sub("[^a-z0-9]+", "-", job.repo.name.lower()).strip("-")[:48].strip("-") or "app"
        self.names = [name + ".localhost", "localhost", "127.0.0.1"]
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
                + ",DNS:localhost,IP:127.0.0.1\n"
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
        super().__init__(("127.0.0.1", 0), Route)
        self.route = ("https" if tls else "http") + f"://{self.names[0]}:{self.server_port}"
        self.endpoint = self.route.replace(self.names[0], "127.0.0.1")
        self.thread = threading.Thread(target=self.serve_forever, daemon=True)
        self.thread.start()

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
        self.shutdown()
        self.server_close()

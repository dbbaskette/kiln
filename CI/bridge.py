"""Explicit foreground connections to the dedicated guest. Nothing binds on the LAN."""

import contextlib
import json
import os
import signal
import socketserver
import subprocess as sp
import tempfile
import threading
import time
from pathlib import Path

import infra
import kiln_ci as ci

RELAY = """
import socket, os, threading, sys
p=socket.create_connection(("127.0.0.1",int(sys.argv[1])),10)
p.settimeout(None)
def send():
    while b:=os.read(0,65536):p.sendall(b)
    p.shutdown(socket.SHUT_WR)
threading.Thread(target=send,daemon=True).start()
while b:=p.recv(65536):sys.stdout.buffer.write(b);sys.stdout.buffer.flush()
"""


class Connection(socketserver.BaseRequestHandler):
    def handle(self):
        if not self.server.capacity.acquire(blocking=False):
            return
        try:
            self.tunnel()
        except (OSError, ci.Issue, sp.TimeoutExpired):
            pass
        finally:
            self.server.capacity.release()

    def tunnel(self):
        server = self.server
        r = server.machine
        infra.identity(r)
        p = sp.Popen(
            ["tart", "exec", "-i", "node", *server.command],
            stdin=sp.PIPE,
            stdout=sp.PIPE,
            stderr=sp.DEVNULL,
            env=infra.env(r),
            bufsize=65536,
        )

        def send():
            with contextlib.suppress(OSError, ValueError):
                while data := self.request.recv(65536):
                    p.stdin.write(data)
                    p.stdin.flush()
                p.stdin.close()

        server.children.add(p)
        try:
            threading.Thread(target=send, daemon=True).start()
            while data := p.stdout.read1(65536):
                self.request.sendall(data)
        finally:
            close(p)
            server.children.discard(p)


def close(p):
    if p and p.poll() is None:
        p.terminate()
        try:
            p.wait(4)
        except sp.TimeoutExpired:
            p.kill()
            p.wait()


def serve(r, args):
    import cluster

    ci.check(not r.get("run"), "CI machines are private.")
    docker = args.operation == "infra socket"
    ci.check(
        infra.info(r)["Running"] and r["phase"] == "ready", "Start the machine first."
    )
    ci.check(
        docker == (r["driver"] == "docker"), "Choose the appropriate machine type."
    )
    with infra.lock("machine-" + r["name"]):
        current = infra.read(r["name"])
        ci.check(current["id"] == r["id"], "Machine changed.")
        infra.touch(current)
    forward = None
    rule = None
    with tempfile.TemporaryDirectory(prefix="kiln-", dir="/tmp") as tmp:
        if docker:
            address = str(Path(tmp) / "docker.sock")
            command = ["docker", "system", "dial-stdio"]
            server = socketserver.ThreadingUnixStreamServer(address, Connection)
            os.chmod(address, 0o600)
            result = dict(
                DOCKER_HOST="unix://" + address,
                TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE="/var/run/docker.sock",
            )
        else:
            ns = cluster.namespace(args.namespace)
            service = cluster.resource(args.service)
            command = ["python3", "-c", RELAY]
            server = socketserver.ThreadingTCPServer(
                ("127.0.0.1", ci.number(args.local, 0, 65535)), Connection
            )
            result = dict(url="http://127.0.0.1:" + str(server.server_address[1]))
        with server:
            server.capacity = threading.BoundedSemaphore(32)
            server.children = set()
            server.daemon_threads = True
            server.machine = r
            server.timeout = 1

            def stop(*_):
                raise KeyboardInterrupt

            old = signal.signal(signal.SIGTERM, stop)
            try:
                if docker and args.testcontainers:
                    import ipaddress

                    ip = ipaddress.ip_address(
                        infra.call(r, "ip", "node", "--resolver", "agent").strip()
                    )
                    router = ipaddress.ip_address(
                        infra.guest(
                            r,
                            "sh",
                            "-ec",
                            "ip -4 route show default | head -1 | cut -d' ' -f3",
                        ).strip()
                    )
                    ci.check(
                        ip.is_private
                        and router.is_private
                        and ip.version == router.version == 4,
                        "Expected a private guest network.",
                    )
                    # Only DNAT-published guest ports, only from the Mac's gateway address.
                    rule = [
                        "FORWARD",
                        "-s",
                        str(router),
                        "-m",
                        "conntrack",
                        "--ctstate",
                        "DNAT",
                        "-m",
                        "comment",
                        "--comment",
                        Path(tmp).name,
                        "-j",
                        "ACCEPT",
                    ]
                    infra.guest(r, "sudo", "-n", "iptables", "-I", *rule)
                    result["TESTCONTAINERS_HOST_OVERRIDE"] = str(ip)
                if not docker:
                    import select
                    import re

                    forward = sp.Popen(
                        [
                            "tart",
                            "exec",
                            "node",
                            "kubectl",
                            "-n",
                            ns,
                            "port-forward",
                            "service/" + service,
                            ":" + str(ci.number(args.port, 1, 65535)),
                        ],
                        env=infra.env(r),
                        stdin=sp.DEVNULL,
                        stdout=sp.PIPE,
                        stderr=sp.DEVNULL,
                    )
                    ci.check(
                        select.select([forward.stdout], [], [], 25)[0],
                        "Timed out opening the guest port.",
                    )
                    m = re.match(
                        rb"Forwarding from 127\.0\.0\.1:(\d+) ",
                        forward.stdout.readline(),
                    )
                    ci.check(m, "Check the service and port.")
                    command.append(m[1].decode())

                    def drain():
                        while forward.stdout.read(65536):
                            pass

                    threading.Thread(target=drain, daemon=True).start()
                server.command = command
                print(json.dumps(result), flush=True)
                if not docker and args.open:
                    sp.run(["/usr/bin/open", result["url"]], check=True, timeout=10)
                since = time.monotonic()
                while forward is None or forward.poll() is None:
                    server.handle_request()
                    if time.monotonic() - since >= 20:
                        if not infra.info(r)["Running"]:
                            break
                        if server.children:
                            with infra.lock("machine-" + r["name"]):
                                current = infra.read(r["name"])
                                ci.check(current["id"] == r["id"], "Machine changed.")
                                infra.touch(current)
                        since = time.monotonic()
            except KeyboardInterrupt:
                pass
            finally:
                signal.signal(signal.SIGTERM, old)
                close(forward)
                for p in list(server.children):
                    close(p)
                if docker:
                    Path(address).unlink(missing_ok=True)
                    if rule and infra.info(r)["Running"]:
                        infra.guest(r, "sudo", "-n", "iptables", "-D", *rule)
    return dict(closed=True)

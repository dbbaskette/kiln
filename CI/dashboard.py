"""Opt-in LAN viewer. The app owns stdin. Only a paired browser can read CI summaries."""
import hashlib
from http.cookies import CookieError, SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import ssl
import subprocess as sp
import sys
import tempfile
import threading
import time

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import kiln_ci as ci

PORT = 8484
COOKIE = "__Host-kiln"
PRIVATE = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
HERE = Path(__file__).resolve().parent


def command(*args):
    return sp.check_output(args, text=True, stderr=sp.DEVNULL, timeout=4, env={"LC_ALL": "C", "PATH": "/usr/bin:/bin"})


def interfaces():
    """Offer only physical Mac LAN adapters. Never bind a wildcard or a tunnel."""
    result = []
    for block in re.split(r"(?m)(?=^en\d+:)", command("/sbin/ifconfig", "-a")):
        name = re.match(r"^(en\d+):", block)
        if not name:
            continue
        body = re.split(r"\n\S", block, maxsplit=1)[0]
        if "status: inactive" in body or "UP" not in body.splitlines()[0]:
            continue
        for ip, mask in re.findall(r"\binet ([0-9.]+) netmask (0x[0-9a-f]+)", body):
            address = ipaddress.ip_interface(ip + "/" + str(ipaddress.IPv4Address(int(mask, 16))))
            if any(address.network.subnet_of(n) for n in PRIVATE):
                result.append(dict(name=name[1], ip=ip, subnet=str(address.network)))
    return result


def hostname():
    try:
        label = command("/usr/sbin/scutil", "--get", "LocalHostName").strip().lower()
        if re.fullmatch("[a-z0-9][a-z0-9-]{0,62}", label):
            return label + ".local"
    except (OSError, sp.SubprocessError):
        pass
    return ""


def identity(folder, ip, host):
    """Keep the local certificate stable for the same address, without installing a CA."""
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    name = hashlib.sha256(f"{ip}/{host}".encode()).hexdigest()
    pem = folder / (name + ".pem")
    openssl = "/usr/bin/openssl"
    if not pem.exists() or sp.run([openssl, "x509", "-in", pem, "-checkend", "86400", "-noout"],
                                  capture_output=True, timeout=5).returncode:
        with tempfile.TemporaryDirectory(dir=folder) as temp:
            key, cert, config = (Path(temp) / item for item in ("key", "cert", "openssl.cnf"))
            names = "IP:" + ip + (",DNS:" + host if host else "")
            config.write_text("[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=server\n"
                              "[dn]\nCN=" + (host or ip) + "\n[server]\nbasicConstraints=critical,CA:FALSE\n"
                              "extendedKeyUsage=serverAuth\nsubjectAltName=" + names + "\n")
            sp.run([openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "365",
                    "-config", config, "-keyout", key, "-out", cert], capture_output=True, check=True, timeout=15)
            cert.chmod(0o600)
            with cert.open("ab") as out:
                out.write(key.read_bytes())
            cert.replace(pem)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(pem)
    fingerprint = command(openssl, "x509", "-in", pem, "-noout", "-fingerprint", "-sha256")
    return ctx, fingerprint.strip().split("=")[-1]


def health():
    disk = shutil.disk_usage(ci.HOME)
    stats = dict(freeGiB=round(disk.free / (1 << 30)), totalGiB=round(disk.total / (1 << 30)))
    try:
        cpu = command("/bin/ps", "-A", "-o", "%cpu=")
        stats["cpu"] = min(100, round(sum(float(n) for n in cpu.split()) / (os.cpu_count() or 1)))
        stats["memoryMiB"] = int(command("/usr/sbin/sysctl", "-n", "hw.memsize")) // 1048576
        pages = command("/usr/bin/vm_stat")
        size = int(re.search(r"page size of (\d+)", pages)[1])
        counts = dict(re.findall(r"(?m)^([^:\n]+):\s*(\d+)\.", pages))
        stats["activeMiB"] = sum(int(counts[k]) for k in ("Pages active", "Pages wired down",
                                                         "Pages occupied by compressor")) * size // 1048576
    except (OSError, sp.SubprocessError, ValueError, KeyError, TypeError):
        pass
    return stats


def label(value):
    value = ci.redact(str(value or "")[:512])
    value = re.sub(r"\S*://\S+|(?:^|\s)(?:/|~/)\S+", "[hidden]", value)
    return " ".join(value.split())[:96]


def overview(records, stats, now):
    # Construct new objects from a positive list. Never serialize the underlying run or step.
    rows = [r for r in records if r.get("queueTicket") or r.get("mode") in (*ci.SLOTS, "verify", "scan", "build", "workspace")]
    ci.queue_positions(rows, now)
    active = [r for r in rows if r["status"] in ("Running", "Cleaning")]
    waiting = sorted((r for r in rows if r["status"] == "Queued"), key=lambda r: r.get("queuePosition", sys.maxsize))
    recent = sorted((r for r in rows if r.get("finished")), key=lambda r: -r["finished"])[:10]

    def summary(run, details=True):
        out = dict(project=label(run.get("sourceName") or run["name"]), mode=label(run["mode"]),
                   status=label(run["status"]), started=run["started"], admitted=run.get("admitted"),
                   finished=run.get("finished"), position=run.get("queuePosition"), eta=run.get("estimatedStart"),
                   stage=label(run.get("queueStage")))
        if details:
            out["steps"] = [dict(name=label(s.get("name")), platform=label(s.get("platform")),
                                 status=label(s.get("status")), scan=bool(s.get("trivy")),
                                 services=[label(x) for x in (s.get("serviceNames") or [])[:8]],
                                 findings=s.get("findings") if type(s.get("findings")) is int else None)
                            for s in run.get("steps", [])[:64]]
        return out

    guests = set()
    for run in active:
        guests.update(run.get("owned") or [])
        for step in run.get("steps", []):
            if step.get("status") == "Running":
                guests.update(x for x in (step.get("vm"), step.get("container")) if x)
    return dict(now=now, active=[summary(r) for r in active], queue=[summary(r) for r in waiting],
                recent=[summary(r, False) for r in recent], health=dict(stats, guests=len(guests)))


class Sessions:
    def __init__(self):
        self.lock = threading.RLock()
        self.devices = {}
        self.renew()

    def renew(self):
        with self.lock:
            self.code = f"{secrets.randbelow(10**8):08d}"
            self.deadline = time.monotonic() + 300
            self.tries = 6

    def expire(self):
        with self.lock:
            if time.monotonic() >= self.deadline:
                self.code = ""
            self.devices = {k: t for k, t in self.devices.items() if t > time.monotonic()}

    def pair(self, code):
        with self.lock:
            self.expire()
            if not self.code or not re.fullmatch("[0-9]{8}", code):
                return None
            self.tries -= 1
            if not secrets.compare_digest(self.code, code):
                if self.tries <= 0:
                    self.code = ""
                return None
            self.code = ""
            token = secrets.token_urlsafe(32)
            self.devices[token] = time.monotonic() + 43200
            return token

    def authorized(self, token):
        with self.lock:
            self.expire()
            return token in self.devices


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, ip, subnet, host, tls, port=PORT):
        self.network = ipaddress.ip_network(subnet)
        self.tls = tls
        self.sessions = Sessions()
        self.slots = threading.BoundedSemaphore(12)
        self.cache_lock = threading.Lock()
        self.snapshot = None
        self.refresh = 0
        super().__init__((ip, port), Handler)
        self.hosts = [f"{n}:{self.server_port}" for n in (ip, host) if n]

    def verify_request(self, request, address):
        return ipaddress.ip_address(address[0]) in self.network and self.slots.acquire(blocking=False)

    def process_request_thread(self, sock, address):
        try:
            sock.settimeout(5)
            with self.tls.wrap_socket(sock, server_side=True) as conn:
                self.finish_request(conn, address)
        except OSError:
            pass
        finally:
            sock.close()
            self.slots.release()

    def data(self):
        with self.cache_lock:
            if time.monotonic() >= self.refresh:
                records, _ = ci.windowed_runs(80)
                self.snapshot = overview(records, health(), time.time())
                self.refresh = time.monotonic() + 3
            return self.snapshot


class Handler(BaseHTTPRequestHandler):
    server_version = "Kiln"
    sys_version = ""

    def log_message(self, *args):
        pass

    def respond(self, status, body=b"", kind="application/json", cookie=None):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; "
                         "connect-src 'self'; img-src 'self'; manifest-src 'self'; frame-ancestors 'none'; "
                         "base-uri 'none'; form-action 'none'")
        if cookie:
            self.send_header("Set-Cookie", f"{COOKIE}={cookie}; Secure; HttpOnly; SameSite=Strict; Path=/; Max-Age=43200")
        self.end_headers()
        self.wfile.write(body)

    def valid(self):
        hosts = self.headers.get_all("Host", [])
        origins = self.headers.get_all("Origin", [])
        return (len(hosts) == 1 and hosts[0].lower() in self.server.hosts
                and (not origins or origins == ["https://" + hosts[0].lower()])
                and self.headers.get("Sec-Fetch-Site") != "cross-site")

    def do_GET(self):
        if not self.valid():
            return self.respond(403)
        assets = {"/": ("index.html", "text/html; charset=utf-8"), "/style.css": ("style.css", "text/css"),
                  "/app.js": ("app.js", "text/javascript"), "/kiln.svg": ("kiln.svg", "image/svg+xml"),
                  "/app.webmanifest": ("app.webmanifest", "application/manifest+json")}
        if self.path in assets:
            file, kind = assets[self.path]
            return self.respond(200, (HERE / "Dashboard" / file).read_bytes(), kind)
        if self.path != "/api/status":
            return self.respond(404)
        try:
            token = SimpleCookie(self.headers.get("Cookie", ""))[COOKIE].value
        except (CookieError, KeyError, ValueError, TypeError):
            return self.respond(401)
        if not self.server.sessions.authorized(token):
            return self.respond(401)
        try:
            data = json.dumps(self.server.data(), allow_nan=False).encode()
        except Exception:
            return self.respond(503)
        self.respond(200, data)

    def do_POST(self):
        if self.headers.get_all("Content-Length") != ["8"] or self.headers.get("Transfer-Encoding"):
            return self.respond(403)
        # Consume only the fixed-size body before rejecting a foreign origin. Closing
        # with unread TLS records can reset the connection and lose the response.
        body = self.rfile.read(8)
        if (not self.valid() or not self.headers.get("Origin") or self.path != "/pair"
                or self.headers.get_content_type() != "text/plain"):
            return self.respond(403)
        token = self.server.sessions.pair(body.decode("ascii", errors="replace"))
        self.respond(204 if token else 403, cookie=token)


def serve(interface):
    ip = interface["ip"]
    host = hostname()
    tls, fingerprint = identity(ci.ROOT / "dashboard", ip, host)
    with Server(ip, interface["subnet"], host, tls) as server:
        sessions = server.sessions
        done = threading.Event()

        def control():
            try:
                for line in sys.stdin:
                    if line.strip() != "renew":
                        break
                    sessions.renew()
            finally:
                done.set()

        threading.Thread(target=control, daemon=True).start()
        threading.Thread(target=server.serve_forever, daemon=True).start()
        last = None
        check_at = time.monotonic() + 5
        try:
            while not done.is_set():
                if time.monotonic() >= check_at:
                    ci.check(interface in interfaces(), "Network address changed. Start sharing again.")
                    check_at = time.monotonic() + 5
                with sessions.lock:
                    sessions.expire()
                    state = dict(address="https://" + server.hosts[0], local="https://" + server.hosts[-1],
                                 fingerprint=fingerprint, code=sessions.code, devices=len(sessions.devices))
                    if state != last:
                        print(json.dumps(state), flush=True)
                        last = state
                done.wait(0.5)
        finally:
            server.shutdown()


if __name__ == "__main__":
    os.umask(0o077)
    try:
        if sys.argv[1:] == ["interfaces"]:
            print(json.dumps(interfaces()))
        else:
            chosen = next((item for item in interfaces() if item["ip"] == sys.argv[1]), None)
            ci.check(chosen, "Choose a private LAN address on this Mac.")
            serve(chosen)
    except Exception as exc:
        print(json.dumps(dict(error=str(exc) if isinstance(exc, ci.Issue)
                              else "Could not share on this network. Check port 8484 and local network access.")), flush=True)
        sys.exit(1)

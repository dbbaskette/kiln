"""Inventory for Kiln-owned public downloads and a guest-scoped Maven Central mirror."""
import base64
from collections import defaultdict
import hashlib
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import shutil
import stat
import tempfile
import threading
from urllib.parse import unquote

STORES = {"npm": "public-npm/node22", "Maven": "public-maven/central"}


def store(root, kind):
    path = root / "cache" / STORES[kind]
    if path.resolve() != root.resolve() / "cache" / STORES[kind]:
        raise ValueError("Unexpected link in package cache.")
    return path


def release(parts):
    if len(parts) < 4:
        return None
    artifact, version, filename = parts[-3:]
    if ("SNAPSHOT" in version.upper() or filename.startswith("maven-metadata")
            or not filename.startswith((artifact + "-" + version + ".", artifact + "-" + version + "-"))):
        return None
    return ".".join(parts[:-3]) + ":" + artifact, version


def download(path, output):
    # Fixed HTTPS origin. Never forward guest headers, follow redirects, or use host credentials.
    connection = http.client.HTTPSConnection("repo.maven.apache.org", timeout=25)
    try:
        connection.request("GET", "/maven2/" + path)
        response = connection.getresponse()
        if response.status != 200:
            return response.status if response.status in (403, 404, 429) else 502
        size = response.length
        while block := response.read(256 * 1024):
            output.write(block)
            if output.tell() > 512 * 1024 * 1024:
                return 413
        return 200 if output.tell() and size in (None, output.tell()) else 502
    finally:
        connection.close()


class CentralRequest(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_HEAD(self):
        self.do_GET(head=True)

    def do_GET(self, head=False):
        path = self.path[1:]
        parts = path.split("/")
        if (not self.path.startswith("/") or len(path) > 1024 or len(parts) > 48
                or not all(re.fullmatch(r"[A-Za-z0-9_+.-]{1,180}", p) and p not in (".", "..") for p in parts)):
            return self.send_error(400)
        # Include the full case-sensitive key even on case-insensitive APFS.
        key = hashlib.sha256(path.encode()).hexdigest()
        target = self.server.cache.joinpath(*parts[:-1], key)
        transient = not release(parts)
        try:
            with tempfile.TemporaryDirectory(dir=self.server.scratch) as work:
                with self.server.locks[int(key[0], 16)]:
                    if not transient and target.is_file():
                        self.server.count("hits")
                    else:
                        tmp = Path(work) / "payload"
                        with tmp.open("wb") as output:
                            status = download(path, output)
                        if status != 200:
                            return self.send_error(status)
                        if transient:
                            target = tmp
                        else:
                            target.parent.mkdir(parents=True, exist_ok=True)
                            tmp.replace(target)
                            self.server.count("downloads")
                with target.open("rb") as data:
                    self.send_response(200)
                    self.send_header("Content-Length", str(os.fstat(data.fileno()).st_size))
                    self.end_headers()
                    if not head:
                        shutil.copyfileobj(data, self.wfile)
        except (OSError, http.client.HTTPException):
            self.send_error(502)


class Central(ThreadingHTTPServer):
    """Only the current guest can read. No shared writable mount, no daemon between runs."""
    daemon_threads = False
    slot_timeout = 0

    def __init__(self, host, peer, cache, scratch, handler=CentralRequest):
        self.peer, self.cache, self.scratch = peer, cache, scratch
        self.stats = dict(hits=0, downloads=0)
        self.guard = threading.Lock()
        self.locks = [threading.Lock() for _ in range(16)]
        self.slots = threading.BoundedSemaphore(12)
        super().__init__((host, 0), handler)
        self.thread = threading.Thread(target=self.serve_forever, args=(0.1,), daemon=True)
        self.thread.start()

    def verify_request(self, request, address):
        request.settimeout(25)
        return address[0] == self.peer and self.slots.acquire(timeout=self.slot_timeout)

    def process_request_thread(self, *args):
        try:
            super().process_request_thread(*args)
        finally:
            self.slots.release()

    def count(self, key):
        with self.guard:
            self.stats[key] += 1

    def close(self):
        self.shutdown()
        self.server_close()
        self.thread.join()


def shared_step(step):
    # Leave custom images and explicitly configured settings in control of their own repositories.
    image = step.get("image", "")
    return (re.fullmatch(r"(?:(?:docker.io/)?library/|docker.io/)?maven:3\.9(?:[.-].*)?", image)
            and not re.search(r"(?:^|\s)(?:-s|--settings|-gs|--global-settings)(?:\s|=)|MAVEN_ARGS", step["run"]))


def run_maven(job, spec, output, state, root, bridge, mount):
    server = None
    with tempfile.TemporaryDirectory(dir=job.dir) as tmp:
        scratch = Path(tmp)
        settings = scratch / "config"
        settings.mkdir()
        spec["mounts"].append(mount(settings, "/studio"))
        spec["environment"].append("MAVEN_ARGS=--settings /studio/settings.xml")
        spec["command"][-1] = "while [ ! -f /studio/settings.xml ]; do sleep 0.2; done\n" + spec["command"][-1]

        def start(peer):
            nonlocal server
            if not peer or server:
                return
            host = bridge(peer)
            server = Central(host, peer, store(root, "Maven"), scratch)
            xml = scratch / "settings.xml"
            xml.write_text("<settings><mirrors><mirror><id>studio-central</id><mirrorOf>central</mirrorOf>"
                           f"<url>http://{host}:{server.server_port}/</url></mirror></mirrors></settings>")
            xml.replace(settings / "settings.xml")

        try:
            job.run_container(spec, output, state, on_peer=start)
        finally:
            if server:
                server.close()
                if server.cache.is_dir():
                    server.cache.touch()
                hits, downloads = server.stats["hits"], server.stats["downloads"]
                state["cache"] = f"{hits} shared hits · {downloads} downloads"
                job.log(f"Maven Central • {state['cache']}\n")


def npm_entry(cache, line):
    # npm's index is append-only. Only attribute real, present content files to public tarballs.
    checksum, _, raw = line.partition(b"\t")
    if checksum != hashlib.sha1(raw).hexdigest().encode():
        return
    item = json.loads(raw)
    url = unquote(item["metadata"]["url"])
    match = re.fullmatch(r"https://registry\.npmjs\.org/((?:@[\w.-]+/)?[\w.-]+)/-/([^/]+)\.tgz", url)
    if not match:
        return
    name, filename = match.groups()
    prefix = name.split("/")[-1] + "-"
    version = filename[len(prefix):]
    if not filename.startswith(prefix) or not re.fullmatch(r"[\w.+-]+", version):
        return
    algo, digest = item["integrity"].split("-", 1)
    if algo not in ("sha512", "sha384", "sha256", "sha1"):
        return
    key = base64.b64decode(digest, validate=True).hex()
    if len(key) == hashlib.new(algo).digest_size * 2:
        return cache / "content-v2" / algo / key[:2] / key[2:4] / key[4:], (name, version)


def files(base):
    for directory, _, names in os.walk(base):
        for name in names:
            path = Path(directory) / name
            try:
                info = path.lstat()
                if stat.S_ISREG(info.st_mode):
                    yield path, info
            except FileNotFoundError:
                continue


def npm_index(base):
    entries = {}
    for path, info in files(base / "index-v5"):
        if info.st_size > 8 * 1024 * 1024:
            continue
        try:
            for line in reversed(path.read_bytes().splitlines()):
                try:
                    pair = npm_entry(base, line)
                    if pair:
                        entries[pair[0]] = pair[1]
                        break
                except (ValueError, KeyError, TypeError, AttributeError):
                    continue
        except FileNotFoundError:
            continue
    return entries


def scan_matches(root):
    reports = {}
    for file in (root / "runs").glob("*/run.json"):
        try:
            run = json.loads(file.read_bytes())
            for index, step in enumerate(run["steps"], 1):
                if "findings" not in step or not step.get("finished"):
                    continue
                key = run["project"]
                if key not in reports or step["finished"] > reports[key][0]:
                    reports[key] = (step["finished"], file.parent / "results" / f"{index:02}" / "findings.json")
        except (ValueError, KeyError, OSError, TypeError):
            continue
    matches = defaultdict(set)
    for _, path in reports.values():
        try:
            if path.resolve() != path or not path.is_file() or path.stat().st_size > 64 * 1024 * 1024:
                continue
            for row in json.loads(path.read_bytes()):
                if isinstance(row.get("purl"), str) and row["purl"].startswith("pkg:"):
                    matches[row["purl"]].add(row["severity"] + " · " + row["rule"])
        except (ValueError, KeyError, OSError, TypeError, AttributeError):
            continue
    return matches


def coordinate(kind, name, version):
    import security
    return security.inventory_bom([dict(kind=kind, name=name, version=version)])["components"][0]["purl"]


def inventory(root):
    root = root.resolve()
    findings = scan_matches(root)
    totals, rows = {}, {}
    for kind in STORES:
        base = store(root, kind)
        index = npm_index(base) if kind == "npm" and not (base / "index-v5").is_symlink() else {}
        totals[kind] = 0
        for path, info in files(base):
            totals[kind] += info.st_size
            if kind == "npm":
                package = index.get(path)
            else:
                parts = path.relative_to(base).parts
                if len(parts) < 4 or not re.fullmatch("[a-f0-9]{64}", parts[-1]):
                    continue
                package = (".".join(parts[:-3]) + ":" + parts[-3], parts[-2])
            if package:
                name, version = package
                row = rows.setdefault((kind, name, version), dict(kind=kind, name=name, version=version,
                    bytes=0, added=0, matches=sorted(findings[coordinate(kind, name, version)])))
                row["bytes"] += info.st_size
                row["added"] = max(row["added"], info.st_mtime)
    import shared
    pool = shared.summary(root)
    for item in pool.pop("rows"):
        kind, name, version = item["kind"], item["name"], item["version"]
        totals[kind] = totals.get(kind, 0) + item["bytes"] - item["localBytes"]
        key = kind, name, version
        if key in rows:
            item["bytes"] += rows[key]["bytes"]
        item["matches"] = sorted(findings[coordinate(item["kind"], name, version)])
        rows[key] = item
    return dict(storage=totals, packages=list(rows.values()), **pool)

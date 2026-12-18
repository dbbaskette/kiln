"""Read-only, per-guest package gateway. No user config, credentials or client headers upstream."""
import contextlib
import fcntl
import hashlib
import http.client
import ipaddress
import json
import os
from pathlib import Path
import re
import shutil
import socket
import ssl
import stat
import subprocess
import tempfile
import zlib
import zipfile
import time
from urllib.parse import unquote, urlsplit

import sys

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
import packages

KINDS = ("npm", "Maven", "pip", "Gradle", "SwiftPM", "Cargo", "Go")
LIMIT = 512 * 1024 * 1024
ORIGINS = {"registry.npmjs.org", "repo.maven.apache.org", "pypi.org", "files.pythonhosted.org",
           "index.crates.io", "static.crates.io", "proxy.golang.org", "storage.googleapis.com"}
HOME = Path.home()


class Invalid(ValueError):
    pass


def require(ok):
    if not ok:
        raise Invalid("Unsupported public artifact.")


def prefs(root):
    try:
        return json.loads((root/"package-settings.json").read_text())["enabled"] is True
    except (OSError, KeyError, ValueError, TypeError):
        return False


def folder(root):
    result = root/"package-pool"
    result.mkdir(mode=0o700, parents=True, exist_ok=True)
    require(result.resolve() == root.resolve()/"package-pool")
    return result


@contextlib.contextmanager
def locked(root, name, exclusive=True, wait=True):
    with os.fdopen(os.open(folder(root)/name, os.O_RDWR | os.O_NOFOLLOW | os.O_CREAT, 0o600), "r+") as f:
        fcntl.flock(f, (fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH) | (0 if wait else fcntl.LOCK_NB))
        yield


def atomic(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        tmp.write(json.dumps(data).encode())
    os.replace(tmp.name, path)


def settings(root, action):
    require(action in ("enable", "disable"))
    folder(root)
    atomic(root/"package-settings.json", {"enabled": action == "enable"})
    return {"enabled": prefs(root)}


def state(root):
    path = folder(root)/"index.json"
    if path.exists() and not path.is_symlink():
        return json.loads(path.read_text())
    return {"items": {}, "stats": {}}


def summary(root):
    with locked(root, "index.lock", False):
        data = state(root)
    rows = {}
    for item in data["items"].values():
        key = item["kind"], item["name"], item["version"]
        row = rows.setdefault(key, dict(kind=key[0], name=key[1], version=key[2],
                                        added=0, bytes=0, localBytes=0, matches=[]))
        row["added"] = max(row["added"], item["added"])
        row["bytes"] += item["size"]
        if item["host"]:
            row["localBytes"] += item["size"]
    return {"enabled": prefs(root), "stats": data["stats"], "kinds": KINDS, "rows": list(rows.values())}


def clear(root, kind):
    require(kind in KINDS)
    with locked(root, "sessions.lock", wait=False), locked(root, "index.lock"):
        data = state(root)
        for key, item in list(data["items"].items()):
            if item["kind"] != kind:
                continue
            require(re.fullmatch("[a-f0-9]{64}", key))
            target = folder(root)/key
            if target.is_dir():
                shutil.rmtree(target)
            else:
                target.unlink(missing_ok=True)
            del data["items"][key]
        data["stats"].pop(kind, None)
        atomic(folder(root)/"index.json", data)


def record(root, key, kind, name, version, size, origin, count=True, proof=None):
    with locked(root, "index.lock"):
        data = state(root)
        stats = data["stats"].setdefault(kind, dict(host=0, hits=0, downloads=0, saved=0))
        if count:
            stats["hits" if origin == "legacy" else origin] += 1
            if origin != "downloads":
                stats["saved"] += size
        if origin == "legacy":
            data["items"].pop(key, None)
            atomic(folder(root)/"index.json", data)
            return
        # Keep ownership stable when Gradle and Maven hit the same Central file.
        owner = data["items"].get(key, {}).get("kind", kind)
        data["items"][key] = dict(kind=owner, name=name, version=version, size=size,
                                  added=time.time(), host=origin == "host", proof=proof)
        atomic(folder(root)/"index.json", data)


def public_ip(host):
    for item in socket.getaddrinfo(host, 443, family=socket.AF_INET, type=socket.SOCK_STREAM):
        addr = ipaddress.ip_address(item[4][0])
        if addr.is_global and not addr.is_multicast:
            return str(addr)
    raise OSError("Public registry unavailable")


def https(url, out, limit=LIMIT, redirects=2):
    parsed = urlsplit(url)
    require(parsed.scheme == "https" and parsed.netloc in ORIGINS and not parsed.fragment)
    # Resolve once, then pin the connection to the checked IP, retaining TLS name validation.
    host = parsed.netloc
    address = public_ip(host)
    conn = http.client.HTTPSConnection(host, timeout=25, context=ssl.create_default_context())
    conn._create_connection = lambda addr, *args, **kw: socket.create_connection((address, 443), 25)
    try:
        conn.request("GET", parsed.path + ("?" + parsed.query if parsed.query else ""),
                     headers={"User-Agent": "Kiln/1.7", "Accept-Encoding": "identity"})
        response = conn.getresponse()
        if response.status in (302, 307) and host == "proxy.golang.org" and redirects:
            target = response.getheader("Location", "")
            require(target.startswith("https://storage.googleapis.com/proxy-golang-org-prod/"))
            return https(target, out, limit, redirects-1)
        if response.status != 200:
            raise FileNotFoundError if response.status in (404, 410) else OSError("Registry unavailable")
        length = response.length
        require(length is None or length <= limit)
        while block := response.read(262144):
            require(out.tell()+len(block) <= limit)
            out.write(block)
        require(out.tell() and length in (None, out.tell()))
    finally:
        conn.close()


def metadata(url):
    import io
    out = io.BytesIO()
    https(url, out, 32 * 1024 * 1024)
    return out.getvalue()


def digest(file, algo):
    if algo.startswith("go-"):
        return go_hash(file, algo == "go-mod")
    file.seek(0)
    h = hashlib.new(algo)
    while block := file.read(262144):
        h.update(block)
    file.seek(0)
    return h.hexdigest()


def safe_open(path):
    # No symlink traversal, even when another process swaps a cache directory.
    require(path.is_absolute() and ".." not in path.parts)
    fd = os.open("/", os.O_RDONLY)
    try:
        for part in path.parts[1:-1]:
            sub = os.open(part, os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = sub
        stream = os.fdopen(os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd), "rb")
    finally:
        os.close(fd)
    info = os.fstat(stream.fileno())
    if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= LIMIT:
        stream.close()
        raise Invalid()
    return stream


def candidates(kind, path, algo, code, url):
    if kind == "npm":
        yield HOME/".npm/_cacache"/"content-v2"/algo/code[:2]/code[2:4]/code[4:]
    elif kind in ("Maven", "Gradle"):
        yield HOME/".m2/repository"/path
        *group, lib, version, file = path.split("/")
        base = HOME/".gradle/caches/modules-2/files-2.1"/".".join(group)/lib/version
        if base.resolve() == base:
            for sub in list(base.glob("*"))[:32]:
                yield sub/file
    elif kind == "pip":
        key = hashlib.sha224(url.encode()).hexdigest()
        for base in (HOME/"Library/Caches/pip", HOME/".cache/pip"):
            yield base/"http-v2"/Path(*key[:5])/(key+".body")
    elif kind == "Cargo":
        base = HOME/".cargo/registry/cache"
        if base.resolve() == base:
            for sub in list(base.glob("index.crates.io-*"))[:16]:
                yield sub/path.split("/")[-1]
    elif kind == "Go":
        yield HOME/"go/pkg/mod/cache/download"/path


def legacy(root, kind, path, algo, code):
    if kind == "npm":
        yield packages.store(root, "npm")/"content-v2"/algo/code[:2]/code[2:4]/code[4:]
    if kind in ("Maven", "Gradle"):
        yield packages.store(root, "Maven")/Path(path).parent/hashlib.sha256(path.encode()).hexdigest()


def match_host(root, kind, path, algo, code, url, *, include_legacy=True):
    for source, paths in [("host", candidates(kind, path, algo, code, url)),
                          ("legacy", legacy(root, kind, path, algo, code))]:
        if source == "legacy" and not include_legacy:
            continue
        for candidate in paths:
            try:
                handle = safe_open(candidate)
            except (OSError, Invalid):
                continue
            try:
                if digest(handle, algo) == code:
                    if source == "legacy":
                        packages.store(root, "npm" if kind == "npm" else "Maven").touch()
                    return handle, source
            except (OSError, Invalid, zipfile.BadZipFile, RuntimeError, zlib.error):
                pass
            handle.close()
    return None, None


def obtain(root, kind, path, name, version, url, proof, head=False):
    # Key by upstream and path, so Gradle and Maven share the same Central payload.
    key = hashlib.sha256(url.encode()).hexdigest()
    target = folder(root)/key
    with locked(root, "blob-"+key[:2]+".lock"):
        with locked(root, "index.lock", False):
            saved = state(root)["items"].get(key, {}).get("proof")
        present = target.is_file() and not target.is_symlink()
        # Older downloads didn't save the upstream digest. Compare by content
        # without needing the registry online, even for Central checksum files.
        if present and not saved:
            with safe_open(target) as existing:
                algo = "sha512" if kind == "npm" else "sha256"
                code = digest(existing, algo)
        else:
            algo, code = saved or proof()
        stream, origin, verified = None, None, None
        if algo:
            require(algo in ("go-zip", "go-mod") or algo in ("sha256", "sha512", "sha1") and re.fullmatch("[0-9a-f]+", code)
                    and len(code) == hashlib.new(algo).digest_size*2)
            if saved or not present:
                verified = algo, code
            stream, origin = match_host(root, kind, path, algo, code, url, include_legacy=not present)
        if stream and present:
            # The Mac now has this payload. Drop only Kiln's identical copy.
            try:
                with safe_open(target) as existing:
                    identical = digest(existing, "sha256") == digest(stream, "sha256")
                if identical:
                    target.unlink()
                else:
                    stream.close()
                    stream = None
            except BaseException:
                stream.close()
                raise
        if not stream and present:
            stream, origin = safe_open(target), "hits"
        if not stream:
            with tempfile.TemporaryDirectory(dir=target.parent) as stage:
                temp = Path(stage)/"payload"
                with temp.open("w+b") as out:
                    https(url, out)
                    require(not algo or digest(out, algo) == code)
                temp.replace(target)
            origin = "downloads"
            stream = safe_open(target)
        size = os.fstat(stream.fileno()).st_size
        try:
            record(root, key, kind, name, version, size, origin, not head, verified)
        except BaseException:
            stream.close()
            raise
        return stream


def sane(path):
    require(len(path) <= 1024 and all(re.fullmatch(r"[A-Za-z0-9_+!@~.-]{1,190}", s)
                                      and s not in (".", "..") for s in path.split("/")))


def central(root, kind, path, head):
    parts = path.split("/")
    info = packages.release(parts)
    url = "https://repo.maven.apache.org/maven2/"+path
    if not info:
        return metadata(url)
    def proof():
        if path.endswith((".sha1", ".md5", ".sha256", ".sha512", ".asc")):
            return None, None
        try:
            return "sha256", metadata(url+".sha256").decode().strip().lower()
        except FileNotFoundError:
            # Legacy releases only publish SHA-1 over authenticated HTTPS.
            try:
                return "sha1", metadata(url+".sha1").decode().strip().split()[0].lower()
            except FileNotFoundError:
                return None, None
    return obtain(root, kind, path, *info, url, proof, head)


def npm(root, path, base, head):
    import base64
    match = re.fullmatch(r"((?:@[\w.-]+/)?[\w.-]+)(?:/-/([\w.+-]+)\.tgz)?", path)
    require(match)
    name, filename = match.groups()
    canonical = "https://registry.npmjs.org/"+name
    if not filename:
        data = json.loads(metadata("https://registry.npmjs.org/"+name.replace("/", "%2f")))
        require(data["name"] == name)
        for release in data["versions"].values():
            dist = release.get("dist", {})
            if dist.get("tarball", "").startswith(canonical+"/-/"):
                dist["tarball"] = base+"/npm/"+dist["tarball"].split(".org/", 1)[1]
        return data
    prefix = name.split("/")[-1]+"-"
    require(filename.startswith(prefix))
    version = filename[len(prefix):]
    def proof():
        data = json.loads(metadata("https://registry.npmjs.org/"+name.replace("/", "%2f")+"/"+version))
        dist = data["dist"]
        require(dist["tarball"] == canonical+"/-/"+filename+".tgz")
        alg, encoded = dist["integrity"].split("-", 1)
        return alg, base64.b64decode(encoded, validate=True).hex()
    return obtain(root, "npm", path, name, version, "https://registry.npmjs.org/"+path, proof, head)


def python_package(root, path, base, head):
    if path.startswith("simple/"):
        name = path[7:]
        require(re.fullmatch(r"[\w.-]+", name))
        import html
        data = json.loads(metadata(f"https://pypi.org/pypi/{name}/json"))
        links = []
        for files in data["releases"].values():
            for item in files:
                if item.get("yanked"):
                    continue
                url = item["url"]
                if url.startswith("https://files.pythonhosted.org/packages/"):
                    link = base+"/pip/files/"+name+"/"+url.split("/packages/")[1]+"#sha256="+item["digests"]["sha256"]
                    links.append('<a href="'+html.escape(link)+'">'+html.escape(item["filename"])+'</a>')
        return ("<!DOCTYPE html><html><body>"+"\n".join(links)+"</body></html>").encode()
    parts = path.split("/")
    require(len(parts) == 6 and parts[0] == "files")
    name = parts[1]
    url = "https://files.pythonhosted.org/packages/"+"/".join(parts[2:])
    data = json.loads(metadata(f"https://pypi.org/pypi/{name}/json"))
    for version, files in data["releases"].items():
        for item in files:
            if item["url"] == url:
                return obtain(root, "pip", path, name, version, url,
                              lambda: ("sha256", item["digests"]["sha256"]), head)
    raise FileNotFoundError


def cargo(root, path, base, head):
    if path == "config.json":
        return {"dl": base+"/cargo/crates/{crate}/{crate}-{version}.crate"}
    if not path.startswith("crates/"):
        return metadata("https://index.crates.io/"+path)
    _, name, file = path.split("/")
    require(file.startswith(name+"-") and file.endswith(".crate"))
    version = file[len(name)+1:-6]
    def proof():
        n = name.lower()
        prefix = str(len(n)) if len(n) < 3 else "3/"+n[0] if len(n) == 3 else n[:2]+"/"+n[2:4]
        for line in metadata("https://index.crates.io/"+prefix+"/"+n).splitlines():
            item = json.loads(line)
            if item["vers"] == version:
                return "sha256", item["cksum"]
        raise FileNotFoundError
    return obtain(root, "Cargo", path, name, version, "https://static.crates.io/"+path, proof, head)


def go_hash(file, mod):
    import base64
    if mod:
        lines = digest(file, "sha256")+"  go.mod\n"
    else:
        with zipfile.ZipFile(file) as z:
            require(sum(i.file_size for i in z.infolist()) <= LIMIT and len(z.infolist()) <= 100000)
            names = sorted(z.namelist())
            require(len(set(names)) == len(names) and all("\n" not in n for n in names))
            lines = []
            for n in names:
                h = hashlib.sha256()
                with z.open(n) as member:
                    while chunk := member.read(262144):
                        h.update(chunk)
                lines.append(h.hexdigest()+"  "+n+"\n")
            lines = "".join(lines)
    file.seek(0)
    return "h1:"+base64.b64encode(hashlib.sha256(lines.encode()).digest()).decode()


def golang(root, path, head):
    if path.startswith("sumdb/"):
        raise FileNotFoundError  # Let Go authenticate directly with its configured checksum database.
    url = "https://proxy.golang.org/"+path
    match = re.fullmatch(r"(.+)/@v/(v[\w.+!~-]+)\.(mod|zip|info)", path)
    if not match or match[3] == "info":
        return metadata(url)
    module, version, ext = match.groups()
    name = re.sub("!([a-z])", lambda m: m[1].upper(), module)
    def proof():
        try:
            data = metadata("https://proxy.golang.org/sumdb/sum.golang.org/lookup/"+module+"@"+version)
            prefix = name+" "+version+("/go.mod " if ext == "mod" else " ")
            expected = next(line[len(prefix):] for line in data.decode().splitlines() if line.startswith(prefix))
            return "go-"+ext, expected
        except (FileNotFoundError, StopIteration):
            return None, None
    return obtain(root, "Go", path, name, version, url, proof, head)


def git(args, cwd, body=None):
    # Never inherit URL rewrites, credential helpers or hooks from the user's Git environment.
    env = {"PATH": "/usr/bin:/bin", "GIT_TERMINAL_PROMPT": "0", "HOME": "/var/empty",
           "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ALLOW_PROTOCOL": "https"}
    with tempfile.TemporaryFile() as out:
        result = subprocess.run(["/usr/bin/git", "-c", "core.hooksPath=/dev/null",
                                 "-c", "http.followRedirects=false", *args], cwd=cwd,
                                env=env, input=body, stdout=out, stderr=subprocess.DEVNULL, timeout=90)
        require(not result.returncode and out.tell() <= LIMIT)
        out.seek(0)
        return out.read()


def swift(root, path, body, head):
    match = re.fullmatch(r"([\w.-]+)/([\w.-]+)/(info/refs|git-upload-pack)", path)
    require(match and (body is None) == (match[3] == "info/refs"))
    owner, repo = match[1], match[2].removesuffix(".git")
    require(re.fullmatch(r"[\w][\w.-]*", repo) and re.fullmatch(r"[\w][\w.-]*", owner))
    name = owner+"/"+repo
    url = "https://github.com/"+name+".git"
    key = hashlib.sha256(url.encode()).hexdigest()
    pool = folder(root)
    target = pool/key
    with locked(root, "blob-"+key[:2]+".lock"):
        require(not target.is_symlink())
        existing = target.exists()
        if not existing or (body is None and time.time()-target.stat().st_mtime > 1800):
            address = public_ip("github.com")
            opts = ["-c", "http.curloptResolve=github.com:443:"+address]
            if not existing:
                # Reuse local objects, but GitHub alone advertises reachable branches and tags.
                ref = []
                hosts = HOME/"Library/Caches/org.swift.swiftpm/repositories"
                for base in hosts.glob(repo.lower()+"-????????"):
                    if base.resolve() == base and (base/"objects").is_dir():
                        with contextlib.suppress(OSError, Invalid):
                            remote = git(["config", "--local", "--get", "remote.origin.url"], base).decode().strip()
                            if remote.removesuffix(".git").lower() == url[:-4].lower():
                                # Break alternates before serving so private refs and later local
                                # cache changes can never enter the public mirror.
                                ref = ["--reference-if-able", str(base), "--dissociate"]
                                break
                with tempfile.TemporaryDirectory(dir=pool) as tmp:
                    git(opts+["clone", "--bare", *ref, url, "mirror"], Path(tmp))
                    (Path(tmp)/"mirror").rename(target)
            else:
                git(opts+["fetch", "--prune", "origin", "+refs/heads/*:refs/heads/*", "--tags"], target)
                os.utime(target, None)
        rev = git(["rev-parse", "HEAD"], target).decode().strip()
        size = sum(info.st_size for _, info in packages.files(target))
        record(root, key, "SwiftPM", name, rev, size, "hits" if existing else "downloads", not head and body is None)
        if body is None:
            return b"001e# service=git-upload-pack\n0000"+git(["upload-pack", "--stateless-rpc", "--advertise-refs", "."], target)
        return git(["upload-pack", "--stateless-rpc", "."], target, body)


class Handler(packages.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.serve(False)

    def do_HEAD(self):
        self.serve(True)

    def do_POST(self):
        self.serve(False, True)

    def serve(self, head, post=False):
        try:
            url = urlsplit(self.path)
            require(not url.scheme and not url.netloc and not url.fragment and len(self.path) <= 2048)
            token, route, tail = url.path[1:].split("/", 2)
            require(token == self.server.token and not self.headers.get("Authorization"))
            require(not url.query or (route == "swift" and url.query == "service=git-upload-pack")
                    or route in ("npm", "cargo", "pip"))
            path = unquote(tail.removesuffix("/"))
            sane(path)
            root, base = self.server.root, self.server.base
            mime = "application/octet-stream"
            if route == "swift":
                body = None
                if post:
                    length = int(self.headers.get("Content-Length", "-1"))
                    require(0 < length <= 1024*1024 and not self.headers.get("Transfer-Encoding"))
                    body = self.rfile.read(length)
                    require(len(body) == length)
                    encoding = self.headers.get("Content-Encoding", "identity")
                    if encoding == "gzip":
                        decoder = zlib.decompressobj(16 + zlib.MAX_WBITS)
                        body = decoder.decompress(body, 1024*1024+1)
                        require(decoder.eof and not decoder.unused_data and len(body) <= 1024*1024)
                    else:
                        require(encoding == "identity")
                response = swift(root, path, body, head)
                mime = "application/x-git-upload-pack-"+("result" if post else "advertisement")
            elif post:
                return self.send_error(405)
            elif route in ("maven", "gradle"):
                response = central(root, route.title(), path, head)
            elif route == "npm":
                response = npm(root, path, base, head)
            elif route == "pip":
                response = python_package(root, path, base, head)
                if path.startswith("simple/"):
                    mime = "text/html"
            elif route == "go":
                response = golang(root, path, head)
            elif route == "cargo":
                response = cargo(root, path, base, head)
            else:
                return self.send_error(404)
            if isinstance(response, dict):
                response, mime = json.dumps(response).encode(), "application/json"
        except FileNotFoundError:
            return self.send_error(404)
        except (ValueError, IndexError, KeyError, TypeError, AttributeError, zlib.error, zipfile.BadZipFile):
            return self.send_error(400)
        except (OSError, subprocess.SubprocessError, http.client.HTTPException):
            return self.send_error(502)
        import io
        if isinstance(response, bytes):
            length = len(response)
            response = io.BytesIO(response)
        else:
            length = os.fstat(response.fileno()).st_size
        with response:
            self.send_response(200)
            self.send_header("Content-Type", mime)
            self.send_header("Content-Length", str(length))
            self.end_headers()
            if not head:
                with contextlib.suppress(BrokenPipeError, ConnectionResetError):
                    shutil.copyfileobj(response, self.wfile)


class Gateway(packages.Central):
    # Backpressure belongs on the accept loop, before spawning worker threads.
    # Keep the peer check and 12-worker limit while allowing short fetch bursts.
    request_queue_size = 32
    slot_timeout = 5

    def __init__(self, root, host, peer):
        import secrets
        self.token = secrets.token_hex(24)
        self.root = root
        self.lease = locked(root, "sessions.lock", False)
        self.lease.__enter__()
        try:
            super().__init__(host, peer, None, None, handler=Handler)
            self.base = f"http://{host}:{self.server_port}/{self.token}"
        except BaseException:
            self.lease.__exit__(None, None, None)
            raise

    def close(self):
        try:
            super().close()
        finally:
            self.lease.__exit__(None, None, None)


def selected(step, source):
    command = step.get("run", "")
    if "guest" in step:
        path = source / step["guest"]
        if path.resolve() == path and path.is_file() and path.stat().st_size <= 65536:
            command = path.read_text(errors="replace")
    rules = {
        "npm": (r"\bnpm\b", (".npmrc",)),
        "Maven": (r"\b(?:mvn|mvnw)\b", (".mvn/maven.config",)),
        "Gradle": (r"\bgradlew?\b", ()),
        "pip": (r"\bpip[0-9.]*\b", ("pip.conf",)),
        "SwiftPM": (r"\bswift\b", (".swiftpm/configuration/mirrors.json",)),
        "Go": (r"\bgo\b", ()),
        "Cargo": (r"\bcargo\b", (".cargo/config.toml", ".cargo/config")),
    }
    return [k for k, (pattern, skip) in rules.items() if re.search(pattern, command)
            and not any((source/x).exists() for x in skip)
            and not (k == "Maven" and re.search(r"(?:^|\s)(?:-s|--settings|-gs|--global-settings)(?:\s|=)|MAVEN_ARGS", command))]


def activation(base, kinds):
    require(re.fullmatch(r"http://[0-9.]+:[0-9]+/[0-9a-f]+", base))
    host = urlsplit(base).hostname
    parts = ['# Kiln session. Source in the guest only.', 'export KILN_PACKAGES="'+base+'"',
             'kiln_tmp=$(mktemp -d) || return 1']
    if "npm" in kinds:
        parts += ['export npm_config_registry="$KILN_PACKAGES/npm/" npm_config_audit=false npm_config_omit_lockfile_registry_resolved=true npm_config_update_notifier=false npm_config_maxsockets=6',
                  'export npm_config_cache="$kiln_tmp/npm"']
    if "pip" in kinds:
        parts += ['export PIP_INDEX_URL="$KILN_PACKAGES/pip/simple/" PIP_TRUSTED_HOST="'+host+'"',
                  'export PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_NO_CACHE_DIR=1']
    if "Go" in kinds:
        parts += ['export GOPROXY="$KILN_PACKAGES/go,https://proxy.golang.org,direct"']
    if "SwiftPM" in kinds:
        parts += ['export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$KILN_PACKAGES/swift/.insteadOf"',
                  'export GIT_CONFIG_VALUE_0=https://github.com/']
    if "Maven" in kinds:
        parts += ['printf "%s\\n" "<settings><mirrors><mirror><id>kiln</id><mirrorOf>central</mirrorOf><url>$KILN_PACKAGES/maven/</url></mirror></mirrors></settings>" > "$kiln_tmp/settings.xml"',
                  'export MAVEN_ARGS="--settings $kiln_tmp/settings.xml"']
    if "Cargo" in kinds:
        parts += ['export CARGO_HOME="$kiln_tmp/cargo"', 'mkdir -p "$CARGO_HOME"',
                  'printf \'[source.crates-io]\\nreplace-with = "kiln"\\n[source.kiln]\\nregistry = "sparse+%s/cargo/"\\n\' "$KILN_PACKAGES" > "$CARGO_HOME/config.toml"']
    if "Gradle" in kinds:
        parts += ['export GRADLE_USER_HOME="$kiln_tmp/gradle"', 'mkdir -p "$GRADLE_USER_HOME/init.d"',
                  """cat > "$GRADLE_USER_HOME/init.d/kiln.gradle" <<'KILN_GRADLE'
def configure = { repositories ->
    repositories.withType(org.gradle.api.artifacts.repositories.MavenArtifactRepository).all { repo ->
        if (repo.url?.host in ['repo.maven.apache.org', 'repo1.maven.org']) {
            repo.url = System.getenv('KILN_PACKAGES') + '/gradle/'
            repo.allowInsecureProtocol = true
        }
    }
}
settingsEvaluated { settings -> configure(settings.dependencyResolutionManagement.repositories) }
allprojects { configure(repositories) }
KILN_GRADLE"""]
    parts += ["unset kiln_tmp"]
    return "\n".join(parts)+"\n"


def start(root, peer, directory, kinds):
    import kiln_ci as ci
    gateway = Gateway(root, ci.Relay.bridge(peer), peer)
    try:
        tmp = directory/"setup.tmp"
        tmp.write_text(activation(gateway.base, kinds))
        tmp.replace(directory/"setup.sh")
        return gateway
    except BaseException:
        gateway.close()
        raise



def run():
    os.umask(0o077)
    root = HOME/"Library/Application Support/Tart Library/CI"
    directory = Path(sys.argv[1])
    peer = sys.stdin.readline().strip()
    gateway = start(root, peer, directory, KINDS)
    try:
        print("ready", flush=True)
        sys.stdin.read(1)  # Parent exit closes the pipe, even after a crash.
    finally:
        gateway.close()
        import cache_policy
        cache_policy.maintain(root)


if __name__ == "__main__":
    run()

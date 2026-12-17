"""Offline disk maintenance. A separate process owns Tart's POSIX lock throughout."""
import contextlib
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time

HOME = Path.home()
TART = Path(os.environ.get("TART_HOME", HOME / ".tart"))
SUPPORT = HOME / "Library/Application Support/Tart Library"
PCS = (TART if "TART_HOME" in os.environ else SUPPORT) / "Emulated"
CI = Path(os.environ.get("KILN_CI_HOME") or os.environ.get("TART_CI_HOME") or SUPPORT / "CI")
CONTAINERS = Path(os.environ.get("TART_CONTAINER_HOME", SUPPORT / "Containers"))
REGISTRY = CONTAINERS / "registry" if "TART_CONTAINER_HOME" in os.environ else HOME / "TartRegistry"
GIB = 1024 ** 3


def require(condition, message):
    if not condition:
        raise ValueError(message)


def regular(path):
    s = path.lstat()
    require(stat.S_ISREG(s.st_mode) and s.st_nlink == 1, "Unexpected link or device: " + path.name)
    return s


def stamp(path):
    s = regular(path)
    return (s.st_dev, s.st_ino, s.st_mtime_ns, s.st_size)


def private_bytes(path):
    # Darwin getattrlist: ATTR_CMNEXT_PRIVATESIZE, FSOPT_ATTR_CMN_EXTENDED.
    attrs = struct.pack("HHIIIII", 5, 0, 0, 0, 0, 0, 8)
    data = ctypes.create_string_buffer(12)
    rc = ctypes.CDLL(None).getattrlist(os.fsencode(path), attrs, data, 12, 32)
    length, size = struct.unpack("=Iq", data.raw)
    require(rc == 0 and length == 12 and 0 <= size <= path.stat().st_blocks * 512,
            "Cannot measure exclusive allocation on this volume.")
    return size


def run(*args, timeout=7200):
    result = subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout)
    if result.returncode:
        raise ValueError(result.stderr.decode(errors="replace")[-600:] or
                         result.stdout.decode(errors="replace")[-600:] or
                         f"{Path(args[0]).name} verification failed.")
    return result.stdout


def stage(label):
    print(json.dumps(dict(stage=label)), flush=True)


def compare(a, b):
    with a.open("rb") as left, b.open("rb") as right:
        while True:
            chunk = left.read(4*1024**2)
            require(chunk == right.read(4*1024**2), "Guest data differs. Original kept.")
            if not chunk:
                break


def sparse_copy(source, target):
    # A short seek or truncate can still allocate blocks on APFS. Punch only
    # known-zero aligned ranges in the candidate, never in the live image.
    with source.open("rb") as src, target.open("xb",buffering=0) as dst:
        os.ftruncate(dst.fileno(),source.stat().st_size)
        while True:
            block = src.read(1024 * 1024)
            if not block:
                break
            if block.count(0) == len(block) and len(block) % 4096 == 0:
                if sys.platform == "darwin":
                    fcntl.fcntl(dst, 99, struct.pack("=IIqq",0,0,dst.tell(),len(block)))
                dst.seek(len(block), 1)
            else:
                dst.write(block)


def rebuild(source, work, fmt, compress=False, ceiling=None):
    target = work / ("candidate." + fmt)
    stage("Rebuilding " + fmt.upper() + " into temporary storage")
    if fmt == "asif":
        def convert(path, output, kind):
            run("/usr/sbin/diskutil", "image", "create", "from", "--format", kind, path, output)
        convert(source, target, "ASIF")
        if ceiling is not None and target.stat().st_blocks * 512 >= ceiling:
            # This candidate is never eligible for a swap.
            return None
        stage("Comparing every logical byte")
        # Compare the guest-visible blocks, never the proprietary ASIF container.
        convert(source, work / "before.img", "RAW")
        convert(target, work / "after.img", "RAW")
        compare(work / "before.img", work / "after.img")
        (work / "before.img").unlink()
        (work / "after.img").unlink()
    elif fmt == "raw":
        sparse_copy(source, target)
        stage("Verifying sparse copy")
        compare(source,target)
    elif fmt == "qcow2":
        qemu = next((p for p in ("/opt/homebrew/bin/qemu-img", "/usr/local/bin/qemu-img")
                     if os.access(p, os.X_OK)), None)
        require(qemu, "Install QEMU to optimize emulated PCs.")
        def info(path):
            return json.loads(run(qemu, "info", "--output=json", "-f", fmt, path))
        meta = info(source)
        props = meta.get("format-specific", {}).get("data", {})
        require(not any(meta.get(k) for k in ("snapshots","backing-filename","encrypted"))
                and not any(props.get(k) for k in ("data-file","bitmaps","encrypt","corrupt")),
                "Detach backing files and resolve snapshots, encryption or dirty bitmaps first.")
        run(qemu, "check", "-f", fmt, source)
        run(qemu, "convert", "-f", fmt, "-O", fmt, "-S", "4k", *(["-c"] if compress else []), source, target)
        stage("Checking QCOW2 structure and guest-visible data")
        run(qemu, "check", "-f", fmt, target)
        require(info(target)["virtual-size"] == meta["virtual-size"], "Virtual capacity changed.")
        run(qemu, "compare", "-f", fmt, "-F", fmt, source, target)
    else:
        raise ValueError("Unsupported disk format.")
    return target


@contextlib.contextmanager
def exclusive(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(fd)


def protected(key, directory):
    vault = TART / "kiln-golden"
    index = vault / "catalog.json"
    require(not vault.is_symlink() and not index.is_symlink(), "Unexpected Golden Image links.")
    if not index.exists():
        require(not vault.exists() or not any(vault.iterdir()), "Golden catalog missing.")
        return
    for item in json.loads(index.read_bytes())["images"]:
        pc = item.get("pcID")
        name = "qemu:" + pc if pc else item["name"]
        base = PCS / pc if pc else TART / "vms" / name
        require(name.casefold() != key.casefold() and not (base.exists() and base.samefile(directory)),
                "Protected Golden Image. Create a maintenance clone.")


def swap(a, b):
    if ctypes.CDLL(None, use_errno=True).renamex_np(os.fsencode(a), os.fsencode(b), 2):
        raise OSError("Atomic APFS swap failed.")


def optimize(request):
    key = request["key"]
    pc = request.get("pc", False)
    name = key[5:] if pc else key
    require(name and name not in (".","..") and "/" not in name, "Invalid machine.")
    if pc:
        require(key.startswith("qemu:") and re.fullmatch(r"[A-F0-9-]{36}", name), "Invalid PC.")
    folder = (PCS if pc else TART / "vms") / name
    require(not folder.is_symlink() and folder.is_dir(), "Missing or linked VM folder.")
    config = folder / ("machine.json" if pc else "config.json")
    source = folder / ("disk.qcow2" if pc else "disk.img")
    require(folder.stat().st_ino == request["folder"] and regular(source).st_ino == request["inode"],
            "The VM changed. Scan again.")
    original = stamp(source), stamp(config)
    def unchanged():
        require(not folder.is_symlink() and folder.stat().st_ino == request["folder"]
                and (stamp(source), stamp(config)) == original, "The machine changed. Original kept.")
        for item in ("state.vzvmsave","overlay.asif","manifest.json","qemu.pid"):
            require(not os.path.lexists(folder / item), "Running, suspended or layered machine. Shut down first.")
        protected(key, folder)
    unchanged()
    # Advisory record locks are process-scoped. Never reopen config after lockf.
    # Also serialize against GoldenVault.promote, including the first promotion.
    vault = TART/"kiln-golden"
    vault.mkdir(mode=0o700, parents=True, exist_ok=True)
    with config.open("r+b") as handle, exclusive(folder), exclusive(vault):
        fcntl.lockf(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        data = json.load(handle)
        if pc:
            require(data["id"] == name, "Unexpected PC identity.")
        fmt = "qcow2" if pc else data.get("diskFormat", "raw")
        require(fmt in ("raw","asif","qcow2") and (fmt == "qcow2") == pc, "Unknown disk format.")
        unchanged()
        require(os.fstat(handle.fileno()).st_ino == original[1][1], "Configuration changed.")
        before = private_bytes(source)
        allocated = source.stat().st_blocks * 512
        require(before > 0, "All disk blocks are shared. Rebuilding would consume extra space.")
        required = source.stat().st_size
        if fmt == "asif":
            import plistlib
            meta = plistlib.loads(run("/usr/sbin/diskutil","image","info","--plist",source))
            capacity = meta.get("Size Info",{}).get("Total Bytes") or meta.get("Size")
            require(isinstance(capacity, int) and capacity > 0, "Unknown ASIF capacity.")
            required = 3 * capacity
        elif pc:
            required = int(data["diskGB"]) * GIB + allocated
        require(shutil.disk_usage(folder).free > required + GIB, "Insufficient scratch space for verified rebuild.")
        work = Path(tempfile.mkdtemp(prefix=".kiln-reclaim-", dir=folder))
        clean = True
        try:
            target = rebuild(source, work, fmt, request.get("compress",False), before)
            if target is None:
                return dict(before=before, allocated=allocated, after=(work/"candidate.asif").stat().st_blocks*512, saved=0)
            candidate = stamp(target)
            size = target.stat().st_blocks * 512
            require(size > 0 or fmt == "raw", "Empty candidate.")
            os.chmod(target, 0o600)
            with target.open("rb") as result:
                os.fsync(result.fileno())
            unchanged()
            before = private_bytes(source)
            savings = max(0, before - size)
            if savings and request["action"] == "compact":
                stage("Installing verified disk")
                # Once exchanged, the work directory holds the original. Preserve
                # it if rollback itself fails or we cannot verify its identity.
                clean = False
                try:
                    swap(source,target)
                except OSError:
                    clean = stamp(source) == original[0]
                    raise
                try:
                    require(stamp(source) == candidate and stamp(target) == original[0], "Unexpected swap result.")
                except Exception:
                    swap(source,target)
                    clean = stamp(source) == original[0]
                    raise
                clean = True
            else:
                savings = 0
            return dict(before=before, allocated=allocated, after=size, saved=savings)
        finally:
            if clean:
                shutil.rmtree(work)


def stacked_base(manifest):
    require(regular(manifest).st_size < 16 * 1024**2, "Unexpected manifest size.")
    layers = json.loads(manifest.read_bytes())["layers"]
    media = "application/vnd.cirruslabs.tart."
    require(len(layers) >= 3 and layers[0]["mediaType"] == media+"config.v1"
            and layers[-1]["mediaType"] == media+"nvram.v1"
            and all(x["mediaType"] == media+"disk.v2" for x in layers[1:-1]),
            "Conversion supports one immutable macOS base with one overlay.")
    field = "org.cirruslabs.tart.disk-file-content-digest"
    hashes = [x["annotations"][field] for x in layers[1:-1] if field in x.get("annotations", {})]
    require(len(hashes) == 1, "Cannot identify a single backing disk.")
    return digest(hashes[0])


def asif_info(path):
    import plistlib
    info = plistlib.loads(run("/usr/sbin/diskutil", "image", "info", "--plist", path))
    require(info["Image Format"] == "ASIF" and not info["ASIF Info"]["Is Cache"]
            and not info["Encryption Info"]["Is Encrypted"], "Expected an unencrypted ASIF disk.")
    identity = info["Identity Info"]
    return identity["UUID"], identity.get("Parent UUID"), info["Size Info"]["Total Bytes"]


def merge_disk(work, base, overlay, key, budget):
    # diskutil may update a shadow. Give it only private copy-on-write inputs.
    stage("Checking the immutable backing disk")
    checksum = hashlib.sha256()
    with base.open("rb") as source:
        for chunk in iter(lambda: source.read(8 * 1024**2), b""):
            checksum.update(chunk)
    require(checksum.hexdigest() == key, "Backing disk digest mismatch.")
    for path, name in ((base, "base.asif"), (overlay, "overlay.asif")):
        if ctypes.CDLL(None).clonefile(os.fsencode(path), os.fsencode(work/name), 1):
            raise ValueError("Conversion needs APFS copies on the same volume.")
    source, changes, candidate = work/"base.asif", work/"overlay.asif", work/"merged.asif"
    base_id, parent, _ = asif_info(source)
    _, expected, capacity = asif_info(changes)
    require(not parent and base_id and expected == base_id and capacity > 0,
            "The overlay does not match this backing disk.")
    require(shutil.disk_usage(work).free > 3 * capacity + GIB, "Insufficient temporary space to verify the disk.")
    create = ("/usr/sbin/diskutil", "image", "create", "from", "--format")
    stage("Merging changes into an independent APFS disk")
    run(*create, "ASIF", "--shadow", changes, source, candidate)
    regular(candidate)
    os.chmod(candidate, 0o600)
    _, parent, size = asif_info(candidate)
    require(not parent and size == capacity, "Guest disk size or parent changed unexpectedly.")
    require(private_bytes(candidate) <= budget, "Independent disk would use more private space. Original kept.")
    stage("Comparing every guest-visible byte")
    before, after = work/"before.raw", work/"after.raw"
    # Use fresh inputs for the reference read, independent of the merge.
    changes.unlink()
    if ctypes.CDLL(None).clonefile(os.fsencode(overlay), os.fsencode(changes), 1):
        raise ValueError("Cannot copy the overlay for verification.")
    run(*create, "RAW", "--shadow", changes, source, before)
    run(*create, "RAW", candidate, after)
    require(regular(before).st_size == regular(after).st_size == capacity, "Incomplete verification images.")
    compare(before, after)
    for temp in (before, after, changes, source):
        temp.unlink()
    with candidate.open("rb") as result:
        os.fsync(result.fileno())
    return candidate


def move_new(source, target):
    # RENAME_EXCL must never overwrite a disk created by another process.
    if ctypes.CDLL(None).renamex_np(os.fsencode(source), os.fsencode(target), 4):
        raise OSError("Cannot move disk files safely.")


def independent(request):
    name = request["key"]
    require(name and name not in (".", "..") and "/" not in name, "Invalid machine.")
    folder = TART/"vms"/name
    vault = TART/"kiln-golden"
    require(folder.resolve() == folder and folder.is_dir() and vault.resolve() == vault,
            "Missing or linked VM folder.")
    config, manifest, overlay, nvram = [folder/x for x in ("config.json", "manifest.json", "overlay.asif", "nvram.bin")]
    key = stacked_base(manifest)
    base = TART/"cache/content/sha256"/key
    require(base.resolve() == base, "Unexpected backing path.")
    fileset = [config, manifest, overlay, nvram, base]
    original = [stamp(x) for x in fileset]

    def unchanged():
        require(folder.resolve() == folder and folder.stat().st_ino == request["folder"]
                and regular(overlay).st_ino == request["inode"]
                and [stamp(x) for x in fileset] == original
                and not any(os.path.lexists(folder/x) for x in ("state.vzvmsave", "disk.img", "qemu.pid")),
                "VM changed, suspended or already independent. Refresh and retry.")
        protected(name, folder)

    unchanged()
    vault.mkdir(mode=0o700, exist_ok=True)
    with exclusive(folder), exclusive(vault), os.fdopen(os.open(config, os.O_RDWR | os.O_NOFOLLOW), "r+b") as handle:
        fcntl.lockf(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        meta = json.load(handle)
        require(os.fstat(handle.fileno()).st_ino == original[0][1] and meta["os"] == "darwin"
                and meta.get("diskFormat") == "asif", "Expected a stopped macOS ASIF Linked Clone.")
        # Do not open config.json again while the process owns its POSIX lock.
        unchanged()
        budget = private_bytes(overlay)
        require(0 < budget <= request["limit"], "Private allocation changed. Review the disk again.")
        work = Path(tempfile.mkdtemp(prefix=".kiln-convert-", dir=TART))
        clean = True
        try:
            candidate = merge_disk(work, base, overlay, key, budget)
            target = folder/"disk.img"
            converted = stamp(candidate)
            stage("Installing the verified independent disk")
            with exclusive(TART):
                unchanged()
                size = private_bytes(candidate)
                require(size <= min(budget, private_bytes(overlay)), "Private storage increased. Original kept.")
                clean = False
                moved = []
                try:
                    for src, dst in [(candidate,target), (overlay,work/overlay.name), (manifest,work/manifest.name)]:
                        move_new(src, dst)
                        moved.append((src,dst))
                    require(stamp(target) == converted and stamp(work/overlay.name) == original[2]
                            and stamp(work/manifest.name) == original[1] and stamp(config) == original[0]
                            and stamp(nvram) == original[3], "Unexpected file change during conversion.")
                except Exception:
                    try:
                        for src, dst in reversed(moved):
                            move_new(dst, src)
                        unchanged()
                    except Exception as exc:
                        raise ValueError(f"Recovery required. Keep {work} and the VM folder together.") from exc
                    clean = True
                    raise
                clean = True
            return dict(before=budget, after=size, inode=converted[1])
        finally:
            if clean:
                shutil.rmtree(work)


def files(root, strict=False):
    if not root.exists():
        return
    require(not root.is_symlink(), "Unexpected linked storage folder.")
    def fail(error):
        if strict:
            raise error
    for parent, dirs, names in os.walk(root, onerror=fail):
        for name in names:
            path = Path(parent)/name
            if not path.is_symlink() and path.is_file():
                yield path
            elif strict:
                raise ValueError("Unexpected registry entry.")
        if strict:
            for name in dirs:
                require(not (Path(parent)/name).is_symlink(), "Unexpected linked registry directory.")


def total(root):
    count = 0
    for path in files(root):
        try:
            count += path.stat().st_blocks * 512
        except FileNotFoundError:
            pass
    return count


def digest(value):
    require(isinstance(value, str) and re.fullmatch("sha256:[a-f0-9]{64}",value), "Unknown digest. Cleanup paused.")
    return value[7:]


def registry_plan(root, excluding=None, allow_empty=False):
    # Retain every revision (including untagged/pinned manifests) and layer link.
    # Only completely orphaned blob files can ever become candidates.
    repos = root/"repositories"
    blobs = root/"blobs"/"sha256"
    require(repos.is_dir() and blobs.is_dir(), "No complete registry found.")
    live, manifests, tagged, data = set(), set(), set(), {}
    for path in files(root, strict=True):
        if excluding is not None and excluding in path.parents:
            continue
        rel = path.relative_to(root)
        if path.name == ".DS_Store":
            continue
        if rel.parts[0] == "repositories" and "_uploads" in rel.parts:
            # Upload state is outside the blob store. Never remove partial uploads.
            continue
        if rel.parts[0] == "blobs":
            key = digest("sha256:" + path.parent.name)
            require(path == blobs/key[:2]/key/"data", "Unknown registry layout.")
            regular(path)
            data[key] = path
            continue
        require(rel.parts[0] == "repositories" and path.name == "link" and "_uploads" not in rel.parts,
                "Finish or resolve pending registry uploads before cleanup.")
        require(regular(path).st_size <= 128, "Invalid registry link.")
        key = digest(path.read_text().strip())
        live.add(key)
        if "_manifests" in rel.parts:
            manifests.add(key)
            if path.parent.name == "current":
                tagged.add(key)
    require(allow_empty or excluding is not None or manifests or not data, "No manifest history. Cannot establish reachability.")
    pending = list(manifests)
    visited = set()
    while pending:
        key = pending.pop()
        if key in visited:
            continue
        visited.add(key)
        require(key in data and data[key].stat().st_size <= 16*1024**2, "Missing or oversized registry manifest.")
        raw = data[key].read_bytes()
        require(hashlib.sha256(raw).hexdigest() == key, "Manifest digest mismatch.")
        manifest = json.loads(raw)
        require(manifest.get("schemaVersion") == 2 and ("manifests" in manifest or "layers" in manifest),
                "Unsupported manifest type.")
        for field in ("config","subject","layers","manifests","blobs"):
            descriptors = manifest.get(field, [])
            for desc in descriptors if isinstance(descriptors,list) else [descriptors]:
                child = digest(desc["digest"])
                live.add(child)
                if field in ("manifests","subject"):
                    pending.append(child)
    require(live <= data.keys(), "Broken registry links. Cleanup paused.")
    return [data[key] for key in sorted(data.keys()-live)], len(manifests-tagged)


def receipt(paths):
    return hashlib.sha256(repr([(str(path),stamp(path)) for path in paths]).encode()).hexdigest()


def registry(request):
    root = REGISTRY/"data/docker/registry/v2"
    require(root.is_dir() and root.resolve() == root, "Missing or linked registry storage.")
    runtime = CONTAINERS/"machines/00000000-0000-0000-0000-000000005001/runtime.lock"
    if request["action"] == "registry" and not runtime.is_file():
        paths, retained = registry_plan(root)
        return dict(count=len(paths), retained=retained, bytes=sum(private_bytes(p) for p in paths), token="")
    require(runtime.is_file(), "Start and stop the managed registry before cleanup.")
    with contextlib.ExitStack() as locks:
        for path in [REGISTRY/"startup.lock",runtime]:
            file = locks.enter_context(os.fdopen(os.open(path, os.O_RDWR | os.O_NOFOLLOW),"r+b"))
            fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        require(not os.path.lexists(REGISTRY/"registry.sock"), "Stop the registry first.")
        if request["action"] in ("review-linked","release-linked"):
            with exclusive(TART/"kiln-golden"):
                return prepared_copy(root, request)
        paths, retained = registry_plan(root)
        if request["action"] == "collect":
            require(request["token"] == receipt(paths), "Registry changed. Scan again.")
            for path in paths:
                path.unlink()
            return dict(count=0,retained=retained,bytes=0,token="")
        return dict(count=len(paths), retained=retained, bytes=sum(private_bytes(p) for p in paths),
                    token=receipt(paths))


def prepared_copy(root, request):
    # A tagged target must be the only revision in a Kiln-owned repository.
    # Subtract the pre-existing orphans so this can never perform general GC.
    version = request["version"]
    require(re.fullmatch(r"[A-F0-9]{8}-(?:[A-F0-9]{4}-){3}[A-F0-9]{12}", version), "Invalid version.")
    vault = TART/"kiln-golden"
    catalog = vault/"catalog.json"
    prefs = SUPPORT/"library.json"
    regular(catalog)
    regular(prefs)
    item = next((i for i in json.loads(catalog.read_bytes())["images"] if i["id"] == version), None)
    require(item and item["os"] == "darwin" and not item.get("pcID"), "Check this Golden version.")
    name = item["name"]
    settings = json.loads(prefs.read_bytes())["machines"]
    saved = settings[name]
    repo = request["repo"]
    key = digest(request["digest"])
    pin = "localhost:5001/"+repo
    require(saved["machineIdentity"] == item["identity"] and
            not any(t.startswith(pin+":") for vm in settings.values() for t in (vm.get("explicitPublications") or {})),
            "Keep explicitly published images.")
    legacy = "tart-library/"+(re.sub("[^a-z0-9._-]", "-", name.lower())[:48].strip("-._") or "vm")
    legacy += "-"+hashlib.sha256(name.encode()).hexdigest()[:12]
    linked = saved.get("linkedBase", {})
    require((repo == "tart-library/prepared-"+version.lower() and linked ==
             dict(repository=repo, version=version, digest=request["digest"])) or
            (repo == legacy and saved.get("publishedImageReference") == pin+":base" and
             saved.get("publishedImageFingerprint") == item["digest"] and saved.get("publishedImageDigest") == request["digest"]),
            "No verified automatic publication for this version.")
    folder = root/"repositories"/repo
    require(folder.is_dir() and folder.resolve() == folder, "Check the registry repository.")
    before, _ = registry_plan(root)
    manifest = root/"blobs/sha256"/key[:2]/key/"data"
    require(regular(manifest).st_size <= 16*1024**2, "Unexpected manifest size.")
    raw = manifest.read_bytes()
    require(hashlib.sha256(raw).hexdigest() == key, "Manifest changed.")
    doc = json.loads(raw)
    layers = {digest(i["digest"]) for i in [doc["config"]]+doc["layers"]}
    disks = {i["digest"] for i in doc["layers"] if ".tart.disk." in i["mediaType"]}
    require(disks and set(doc).isdisjoint({"subject","manifests","blobs"}), "Expected a standalone Tart image.")
    expected = {"_manifests/revisions/sha256/"+key+"/link":key,
                "_manifests/tags/base/current/link":key,
                "_manifests/tags/base/index/sha256/"+key+"/link":key}
    expected.update({"_layers/sha256/"+k+"/link":k for k in layers})
    links = sorted(files(folder, strict=True))
    require({str(p.relative_to(folder)):digest(p.read_text().strip()) for p in links
             if regular(p).st_size <= 128} == expected and len(links) == len(expected),
            "Other uploads, tags or revisions exist. Keep this repository.")
    require(not (folder/"_uploads").exists() or not any((folder/"_uploads").iterdir()), "An upload is pending.")
    paths = sorted(set(registry_plan(root, excluding=folder)[0])-set(before))
    require(all(p.parent.name in layers | {key} for p in paths), "Unexpected registry change.")
    token = receipt([catalog,prefs]+links+paths)
    size = sum(private_bytes(p) for p in paths)
    base = TART/"vms"/name
    require(base.parent == TART/"vms" and base.resolve() == base and vault.resolve() == vault, "Invalid base path.")
    require(item["files"] == ["config.json","nvram.bin","disk.img"], "Unexpected source files.")
    def current(f):
        _, ino, ns, length = stamp(f)
        return f"{ino}:{length}:{ns//10**9}:{ns%10**9}"
    require([current(base/f) for f in item["files"]] == item["stamp"], "The Golden source changed.")
    for guest in (TART/"vms").iterdir():
        if guest.name == ".DS_Store":
            continue
        require(guest.is_dir() and not guest.is_symlink(), "Unverified VM folder.")
        if (guest/"disk.img").is_file() and not os.path.lexists(guest/"overlay.asif"):
            continue
        data = guest/"manifest.json"
        require((guest/"overlay.asif").is_file() and not (guest/"disk.img").exists() and
                regular(data).st_size < 16*1024**2, "Unverified VM. Keep the registry copy.")
        chain = {desc["digest"] for desc in json.loads(data.read_bytes())["layers"] if ".tart.disk." in desc["mediaType"]}
        child = settings.get(guest.name,{})
        require(chain and not disks.issubset(chain) and child.get("stackedGoldenID") != version and
                child.get("cloneImageReference") != pin+"@"+request["digest"], "Keep the backing image for "+guest.name+".")
    if request["action"] == "release-linked":
        require(token == request["token"], "The registry changed. Review storage again.")
        with open(base/"config.json","r+b") as config:
            fcntl.lockf(config, fcntl.LOCK_EX | fcntl.LOCK_NB)
            require(not (base/"state.vzvmsave").exists() and receipt([catalog,prefs]+links+paths) == token, "Source changed.")
            # Detach only this repository. Blobs remain recoverable as orphans
            # if interrupted before unlinks, never remove other live layers.
            staging = Path(tempfile.mkdtemp(dir=REGISTRY,prefix=".retire-"))
            folder.rename(staging/"retired")
            try:
                remaining = set(registry_plan(root, allow_empty=True)[0])
                require(set(paths) <= remaining, "Registry references changed.")
            except Exception:
                (staging/"retired").rename(folder)
                staging.rmdir()
                raise
            shutil.rmtree(staging)
            for path in paths:
                path.unlink()
    return dict(count=len(paths), retained=len(layers)+1-len(paths), bytes=size, token=token)



def interrupted(root, hours):
    for file in (root/"runs").glob("*/run.json"):
        if not re.fullmatch("[a-f0-9]{32}",file.parent.name) or file.parent.is_symlink() or file.is_symlink():
            continue
        try:
            run_info = json.loads(file.read_bytes())
            if run_info.get("cleaned") is False and run_info["id"] == file.parent.name and time.time()-file.stat().st_mtime >= hours*3600:
                with exclusive(file.parent/"lease"):
                    yield file.parent.name
        except (OSError,ValueError,KeyError):
            continue


def installers(root, keep):
    entries = sorted((p for p in root.glob("*.ipsw") if not p.is_symlink() and p.is_file()),
                     key=lambda p:(p.stat().st_mtime,p.name), reverse=True)
    return entries[keep:]


def survey(request):
    cache = TART/"cache"
    images = installers(cache/"IPSWs",request.get("keep",1))
    return dict(packages=total(CI/"cache")+total(CI/"package-pool"), runs=total(CI/"runs"),
                containers=total(CONTAINERS/"machines")+total(CONTAINERS/"images")+total(CONTAINERS/"images-amd64"),
                registry=total(REGISTRY/"data"), installers=total(cache/"IPSWs"),
                oci=total(cache/"OCIs")+total(cache/"content"), vault=total(TART/"kiln-golden"),
                old=len(images), token=receipt(images), interrupted=list(interrupted(CI,request.get("hours",24))))


def clear_installers(request):
    root = TART/"cache/IPSWs"
    require(root.resolve()==root,"Unexpected cache location.")
    paths = installers(root,request["keep"])
    require(receipt(paths)==request["token"], "Installers changed. Scan again.")
    with contextlib.ExitStack() as locks:
        for path in paths:
            locks.enter_context(exclusive(path))
            check = subprocess.run(["/usr/sbin/lsof","-t",str(path)],capture_output=True,timeout=20)
            # Our own advisory lock may be visible. Reject every other user.
            require(check.returncode == 0 and set(check.stdout.split()) == {str(os.getpid()).encode()},
                    "An installer may still be in use.")
        for path in paths:
            path.unlink()
    return dict(count=len(paths))


if __name__ == "__main__":
    try:
        os.umask(0o077)
        request = json.load(sys.stdin)
        action = request["action"]
        handler = {"independent":independent, "survey":survey, "analyze":optimize, "compact":optimize, "registry":registry,
                   "review-linked":registry,"release-linked":registry,"collect":registry, "installers":clear_installers}[action]
        print(json.dumps(handler(request)),flush=True)
    except Exception as exc:
        print(json.dumps(dict(error="Storage is busy. Stop the workload and retry." if isinstance(exc,BlockingIOError)
                              else str(exc))),flush=True)
        sys.exit(1)

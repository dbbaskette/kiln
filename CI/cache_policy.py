"""Space used by Kiln's disposable package files. Never traverse native Mac caches."""
import fcntl
import json
import os
import re
import shutil
import time

import packages
import shared

DEFAULT = dict(days=30, limitMiB=2048)
MIB = 1024 * 1024


def validate(policy):
    if (not isinstance(policy, dict) or set(policy) != set(DEFAULT)
            or any(type(v) is not int for v in policy.values())
            or not 0 <= policy["days"] <= 3650 or not 0 <= policy["limitMiB"] <= 1048576):
        raise ValueError("Check the cache age and storage limit.")
    return policy


def settings(root, update=None):
    path = root / "package-retention.json"
    if update is not None:
        shared.atomic(path, validate(update))
        return update
    if path.is_symlink():
        raise ValueError("Refusing linked cache settings.")
    return validate(json.loads(path.read_text())) if path.exists() else DEFAULT.copy()


def directory_bytes(path):
    return sum(info.st_blocks * 512 for _, info in packages.files(path))


def entries(root, data):
    # Only index-owned blobs and exact CI-generated directory names are evictable.
    for key, item in data["items"].items():
        if item["host"] or not re.fullmatch("[0-9a-f]{64}", key):
            continue
        path = root / "package-pool" / key
        if path.is_symlink() or not path.exists():
            continue
        if path.is_dir() and item["kind"] == "SwiftPM":
            size = directory_bytes(path)
        elif path.is_file():
            size = path.stat().st_blocks * 512
        else:
            continue
        yield path, "shared", item["added"], size
    base = root / "cache"
    if base.is_symlink() or not base.is_dir():
        return
    for project in base.iterdir():
        if not re.fullmatch("[0-9a-f]{32}", project.name) or project.is_symlink() or not project.is_dir():
            continue
        for path in project.iterdir():
            if re.fullmatch("[0-9a-f]{24}", path.name) and not path.is_symlink() and path.is_dir():
                yield path, project.name, path.stat().st_mtime, directory_bytes(path)
    for kind in packages.STORES:
        path = packages.store(root, kind)
        if path.is_dir():
            yield path, "legacy", path.stat().st_mtime, directory_bytes(path)


def plan(items, policy, now):
    budget = policy["limitMiB"] * MIB
    cutoff = now - policy["days"] * 86400
    remaining = sum(row[3] for row in items)
    for row in sorted(items, key=lambda x: (x[2], x[0])):
        if (policy["days"] and row[2] < cutoff) or (budget and remaining > budget):
            remaining -= row[3]
            yield row


def npm_keys(path):
    # Limit consolidation to complete npm-only working directories. Keep each
    # surviving cache's own index, permissions and isolation from other projects.
    base = path / "npm/_cacache/content-v2"
    if not base.is_dir() or base.resolve() != base or set(path.iterdir()) != {path / "npm"}:
        return {}
    if {p.name for p in (path / "npm").iterdir()} - {"_cacache", "_logs", "_update-notifier-last-checked"}:
        return {}
    keys = {}
    for file, info in packages.files(base):
        key = file.relative_to(base).as_posix()
        if not re.fullmatch("sha512/[0-9a-f]{2}/[0-9a-f]{2}/[0-9a-f]{124}", key):
            return {}
        keys[key] = info.st_size
    return keys


def verified_copy(path, other, keys):
    for key in keys:
        expected = key[7:].replace("/", "")
        for cache in (path, other):
            file = cache / "npm/_cacache/content-v2" / key
            try:
                with shared.safe_open(file) as source:
                    if shared.digest(source, "sha512") != expected:
                        return False
            except (OSError, shared.Invalid):
                return False
    return True


def manual_plan(items, policy, now, verify=False):
    # Preview by npm integrity key. Recheck all bytes under the exclusive lease
    # before reclaiming an older copy. A manual cleanup also applies the limits.
    newest = {}
    remaining = []
    for row in sorted(items, key=lambda x: x[2], reverse=True):
        path, group, _, _ = row
        if re.fullmatch("[0-9a-f]{32}", group):
            keys = npm_keys(path)
            if keys:
                identity = (group, frozenset(keys.items()))
                other = newest.setdefault(identity, path)
                if other != path and (not verify or verified_copy(path, other, keys)):
                    yield row, True
                    continue
        remaining.append(row)
    for row in plan(remaining, policy, now):
        yield row, False


def report(root):
    with shared.locked(root, "index.lock", False):
        data = shared.state(root)
    policy = settings(root)
    items = list(entries(root, data))
    groups = {}
    for path, group, used, size in items:
        row = groups.setdefault(group, dict(id=group, bytes=0, lastUsed=0, count=0, eligible=0))
        row["bytes"] += size
        row["lastUsed"] = max(used, row["lastUsed"])
        row["count"] += 1
    duplicates = 0
    for (_, group, _, size), duplicate in manual_plan(items, policy, time.time()):
        if duplicate:
            duplicates += size
        groups[group]["eligible"] += size
    scanner = root / "cache/scanner"
    return dict(policy=policy, duplicateNpm=duplicates, groups=sorted(groups.values(), key=lambda r: -r["bytes"]),
                scanner=directory_bytes(scanner) if scanner.resolve() == root.resolve() / "cache/scanner" else 0)


def clean(root, *, manual=False):
    # Same lock order as clear-packages. A running or interrupted guest may still have a mount.
    with (root / "queue.lock").open("a") as queue:
        fcntl.flock(queue, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if any(json.loads(p.read_text()).get("cleaned") is not True
               for p in (root / "runs").glob("*/run.json")):
            raise BlockingIOError("Finish or recover jobs before cleaning caches.")
        with shared.locked(root, "sessions.lock", wait=False), shared.locked(root, "index.lock"):
            data = shared.state(root)
            items = list(entries(root, data))
            freed = 0
            changed = False
            try:
                policy = settings(root)
                now = time.time()
                expired = plan(items, policy, now)
                if manual:
                    expired = (row for row, _ in manual_plan(items, policy, now, verify=True))
                for path, group, _, size in expired:
                    if path.is_symlink() or path.resolve() != root.resolve() / path.relative_to(root):
                        raise ValueError("Refusing a linked cache path.")
                    if path.is_dir():
                        shutil.rmtree(path)
                    else:
                        path.unlink()
                    if group == "shared":
                        del data["items"][path.name]
                        changed = True
                    freed += size
            finally:
                if changed:
                    shared.atomic(root / "package-pool/index.json", data)
            return dict(freed=freed)


def maintain(root):
    try:
        if any(settings(root).values()):
            clean(root)
    except BlockingIOError:
        pass  # Another guest or job owns the library. Retry on the next idle transition.
    except (OSError, ValueError, TypeError, KeyError) as exc:
        return str(exc)

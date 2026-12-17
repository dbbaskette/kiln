"""Private Tart homes, each containing one Kiln-owned Linux machine."""

import contextlib
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import subprocess as sp
import time
import uuid

import kiln_ci as ci

HERE = Path(__file__).parent
MODES = ("k3s", "kind", "docker")
VERSIONS = ("1.37", "1.36")


def root():
    path = ci.ROOT / "infrastructure"
    ci.check(not path.is_symlink(), "Infrastructure storage must be a local directory.")
    return path


def label(value):
    ci.check(
        isinstance(value, str) and re.fullmatch("[a-z][a-z0-9-]{0,39}", value),
        "Use 1–40 lowercase letters, digits or hyphens.",
    )
    return value


@contextlib.contextmanager
def lock(name):
    root().mkdir(mode=0o700, parents=True, exist_ok=True)
    ci.check(re.fullmatch("[a-z][a-z0-9-]{0,55}", name), "Invalid lock name.")
    with (root() / (name + ".lock")).open("a") as guard:
        fcntl.flock(guard, fcntl.LOCK_EX)
        yield


def home(r):
    return root() / label(r["name"])


def machine(r):
    return home(r) / "vms" / "node"


def identity(r):
    folder = machine(r)
    ci.check(
        not any(
            f.is_symlink() for f in [home(r), folder.parent, folder, home(r) / "images"]
        )
        and folder.is_dir()
        and folder.stat().st_ino == r["inode"]
        and (folder / ".owner").is_file()
        and not (folder / ".owner").is_symlink()
        and not (home(r) / "machine.json").is_symlink()
        and (folder / ".owner").read_text() == ci.identifier(r["id"])
        and all(
            (folder / k).is_file()
            and not (folder / k).is_symlink()
            and (folder / k).stat().st_nlink == 1
            for k in ("disk.img", "nvram.bin", "config.json")
        ),
        "Machine identity changed. Inspect its isolated Tart home before continuing.",
    )


def read(name):
    r = ci.load(root() / label(name) / "machine.json")
    ci.check(r and r["name"] == name, "Unknown infrastructure machine.")
    identity(r)
    return r


def save(r):
    ci.write(home(r) / "machine.json", r)


def env(r):
    return dict(ci.environment(), TART_HOME=str(home(r)))


def call(r, *args, timeout=30, data=None):
    identity(r)
    p = sp.run(
        ["tart", *args], input=data, capture_output=True, env=env(r), timeout=timeout
    )
    if p.returncode:
        raise ci.Issue(
            ci.redact(p.stderr.decode(errors="replace")[-650:])
            or "The guest command failed."
        )
    return p.stdout.decode(errors="replace")


def guest(r, *args, data=None, timeout=90):
    return call(
        r,
        "exec",
        *(["-i"] if data is not None else []),
        "node",
        *args,
        data=data,
        timeout=timeout,
    )


def info(r):
    return json.loads(call(r, "get", "node", "--format", "json"))


def report(r):
    data = info(r)
    active = data["Running"]
    return dict(
        {k: v for k, v in r.items() if k != "access"},
        state=(r["phase"] if active else "stopped"),
        running=active,
        bytes=(machine(r) / "disk.img").stat().st_blocks * 512,
        checkpoint=(home(r) / "checkpoint").is_dir(),
    )


def machines():
    result = []
    for path in sorted(root().glob("*/machine.json")):
        try:
            result.append(report(read(path.parent.name)))
        except Exception:
            result.append(dict(name=path.parent.name, state="Needs attention"))
    return result


def reserved():
    total = 0
    for path in root().glob("*/machine.json"):
        r = read(path.parent.name)
        if info(r)["Running"]:
            total += r["memory"]
    return total


def admit(r):
    import studio

    settings = studio.resources()
    total, battery = studio.machine()
    ceiling = min(settings["memory"] or total, total - settings["reserve"])
    if battery and settings["battery"]:
        ceiling //= 2
    used = reserved() + sum(
        ci.load(p, {}).get("estimate", 0)
        for p in (ci.ROOT / "runs").glob("*/run.json")
        if ci.leased(p.parent)
    )
    ci.check(
        used + r["memory"] <= ceiling,
        f"Guest budget exceeded. Available {max(0, ceiling - used)} MiB.",
    )
    ci.check(
        shutil.disk_usage(root()).free > 8 * 1024**3,
        "Free at least 8 GiB for infrastructure.",
    )


def provision(
    name,
    driver="k3s",
    base="Docker Buildx",
    version="1.37",
    cpus=4,
    memory=6144,
    idle=30,
    intel=False,
):
    ci.check(
        driver in MODES and version in VERSIONS, "Unsupported cluster configuration."
    )
    ci.check(
        re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 ._-]{0,95}", base)
        and ci.protected_default(base, "linux"),
        "Use a protected Linux builder. Run kiln image setup-builder first.",
    )
    ci.check_golden(base)
    source = Path(os.environ.get("TART_HOME", ci.HOME / ".tart")) / "vms" / base
    ci.check(
        json.loads(
            sp.check_output(
                ["tart", "get", base, "--format", "json"],
                env=ci.environment(),
                timeout=15,
            )
        )["State"]
        == "stopped",
        "Stop the base first.",
    )
    r = dict(
        name=label(name),
        id=uuid.uuid4().hex,
        driver=driver,
        base=base,
        version=version,
        cpus=ci.number(cpus, 4, 16),
        memory=ci.number(memory, 4096, 65536),
        idle=ci.number(idle, 0, 1440),
        intel=intel,
        phase="stopped",
        created=time.time(),
    )
    ci.check(not os.path.lexists(home(r)), "This name is already in use.")
    home(r).mkdir(mode=0o700)
    try:
        target = machine(r)
        target.mkdir(parents=True)
        (home(r) / "images").mkdir()
        for file in ("config.json", "nvram.bin", "disk.img"):
            sp.run(
                ["/bin/cp", "-c", source / file, target / file], check=True, timeout=90
            )
        ci.check_golden(base)
        (target / ".owner").write_text(r["id"])
        r["inode"] = target.stat().st_ino
        call(
            r,
            "set",
            "node",
            "--random-mac",
            "--cpu",
            str(cpus),
            "--memory",
            str(memory),
        )
        save(r)
        return r
    except BaseException:
        shutil.rmtree(home(r))
        raise


def keep_alive(r):
    if r["idle"]:
        # Coalesce bursts of host and guest commands under systemd's start limit.
        # This lock is independent of the machine lock held by interactive shells.
        path = home(r) / "idle.lock"
        with path.open("a+") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            f.seek(0)
            if 0 <= time.time() - float(f.read() or 0) < 5:
                return
            guest(r, "sudo", "-n", "systemctl", "restart", "kiln-idle.timer", timeout=8)
            f.truncate(0)
            f.write(str(time.time()))


def touch(r):
    keep_alive(r)
    r["lastUse"] = time.time()
    save(r)


def start(r):
    ci.check(
        ":" not in str(home(r)), "Infrastructure storage path cannot contain a colon."
    )
    with (ci.ROOT / "environment.lock").open("a") as guard:
        fcntl.flock(guard, fcntl.LOCK_EX)
        if info(r)["Running"]:
            ci.check(
                r["phase"] == "ready", "Stop the incomplete machine before retrying."
            )
            touch(r)
            return
        admit(r)
        r["phase"] = "starting"
        save(r)
        with (home(r) / "boot.log").open("wb") as log:
            process = sp.Popen(
                [
                    "tart",
                    "run",
                    "--no-graphics",
                    "--no-clipboard",
                    "--no-audio",
                    "--dir=images:" + str(home(r) / "images") + ":ro",
                    *(["--rosetta=rosetta"] if r["intel"] else []),
                    "node",
                ],
                stdin=sp.DEVNULL,
                stdout=log,
                stderr=sp.STDOUT,
                start_new_session=True,
                env=env(r),
            )
        for _ in range(60):
            ci.check(
                process.poll() is None,
                "Failed to boot. Inspect the machine's boot.log.",
            )
            try:
                guest(r, "/usr/bin/true", timeout=3)
                break
            except (ci.Issue, sp.TimeoutExpired):
                time.sleep(1)
        else:
            stop(r)
            raise ci.Issue("The builder guest agent did not respond.")
    try:
        guest(
            r,
            "/bin/bash",
            "-s",
            "--",
            r["driver"],
            r["version"],
            "yes" if r["intel"] else "no",
            data=(HERE / "infra-guest.sh").read_bytes(),
            timeout=900,
        )
        if r["idle"]:
            guest(
                r,
                "sudo",
                "-n",
                "systemd-run",
                "--unit=kiln-idle",
                "--on-active=" + str(r["idle"]) + "m",
                "/usr/bin/systemctl",
                "poweroff",
            )
        r["phase"] = "ready"
        touch(r)
    except BaseException:
        stop(r)
        raise


def stop(r):
    if r.get("access"):
        import kube_access

        kube_access.close(r)
    if info(r)["Running"]:
        call(r, "stop", "node", "--timeout", "60", timeout=75)
    ci.check(info(r)["State"] == "stopped", "Machine did not stop.")
    r["phase"] = "stopped"
    save(r)


def verify_removal(r):
    identity(r)
    ci.check(
        set(machine(r).parent.iterdir()) == {machine(r)}
        and not any(home(r).glob("previous-*")),
        "Unexpected VM or incomplete restore in this private home. Inspect it first.",
    )
    saved = home(r) / "checkpoint"
    if os.path.lexists(saved):
        marker = saved / ".owner"
        ci.check(
            not saved.is_symlink()
            and marker.is_file()
            and not marker.is_symlink()
            and marker.read_text() == r["id"],
            "Checkpoint ownership changed.",
        )


def remove(r):
    verify_removal(r)
    stop(r)
    verify_removal(r)
    if r.get("access"):
        import kube_access

        kube_access.remove(r)
    shutil.rmtree(home(r))
    ci.check(not home(r).exists(), "Cleanup incomplete.")


def checkpoint(r, restore):
    """Publish complete APFS copies only. A failed restore retains the old node."""
    import tempfile

    ci.check(info(r)["State"] == "stopped", "Stop the machine first.")
    verify_removal(r)
    dest = machine(r) if restore else home(r) / "checkpoint"
    source = home(r) / "checkpoint" if restore else machine(r)
    ci.check(
        not source.is_symlink()
        and not dest.is_symlink()
        and source.is_dir()
        and (source / ".owner").read_text() == r["id"],
        "No verified checkpoint.",
    )
    with tempfile.TemporaryDirectory(dir=home(r)) as tmp:
        stage = Path(tmp) / "new"
        stage.mkdir()
        for name in ("config.json", "nvram.bin", "disk.img", ".owner"):
            src = source / name
            ci.check(
                src.is_file() and not src.is_symlink() and src.stat().st_nlink == 1,
                "Unexpected disk layout.",
            )
            sp.run(["/bin/cp", "-c", src, stage / name], check=True, timeout=90)
        identity(r)
        ci.check(info(r)["State"] == "stopped", "Machine started during checkpoint.")
        previous = home(r) / ("previous-" + uuid.uuid4().hex)
        if dest.exists():
            dest.rename(previous)
        try:
            stage.rename(dest)
            if restore:
                r["inode"] = dest.stat().st_ino
                save(r)
        except BaseException:
            if dest.exists():
                dest.rename(stage)
            if previous.exists():
                previous.rename(dest)
            raise
        if previous.exists():
            shutil.rmtree(previous)


def dispatch(action, args):
    ci.check(
        not os.environ.get("TART_WORKER") or action in ("status", "list"),
        "Nested infrastructure operations are disabled.",
    )
    if action in ("socket", "forward"):
        import bridge

        return bridge.serve(read(args.name), args)
    if action == "list":
        return dict(machines=machines(), versions=VERSIONS)
    name = label(args.name)
    with lock("machine-" + name):
        if action == "create":
            r = provision(
                name,
                args.driver,
                args.base,
                args.version,
                args.cpus,
                args.memory,
                args.idle,
                args.intel,
            )
            r["autoAccess"] = not args.no_kubectl
            if args.kubeconfig:
                r["configPath"] = args.kubeconfig
            try:
                start(r)
                import kube_access

                kube_access.automatic(r)
                return report(r)
            except BaseException:
                remove(r)
                raise
        r = read(name)
        if r.get("run"):
            ci.check(
                action == "status",
                "CI owns this machine. Use run cancel or run recover instead.",
            )
        if action == "access":
            import kube_access

            return kube_access.action(r, args)
        if action == "trust":
            import kube_check

            ci.check(not args.id or args.id == r["id"], "Cluster identity changed.")
            ci.check(r["driver"] != "docker", "Select a Kubernetes cluster.")
            return kube_check.grant(r, args.path, args.revoke)
        if action == "start":
            start(r)
            import kube_access

            kube_access.automatic(r)
        elif action == "stop":
            stop(r)
        elif action in ("checkpoint", "restore"):
            ci.check(args.id == r["id"], "Verify the exact machine ID.")
            checkpoint(r, action == "restore")
        elif action == "delete":
            ci.check(args.id == r["id"], "Check the exact ID in infra list.")
            remove(r)
            return dict(cleaned=True, name=name)
        elif action == "status":
            pass
        else:
            import cluster

            return cluster.execute(action, r, args)
        return report(r)

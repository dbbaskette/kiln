"""Create an empty, protected build appliance. Never attach a working tree here."""

import os
from pathlib import Path
import re
import shutil
import subprocess as sp
import tempfile
import uuid

import kiln_ci as ci
import ubuntu_quick
from studio import digest

HERE = Path(__file__).resolve().parent
URL = "https://cloud-images.ubuntu.com/noble/20261215/noble-server-cloudimg-arm64.img"
SHA = "988fa609ca9078ab9374d7574adb0c86ff108340a1afd24e1131018dcf9fb6c5"


def build_appliance(root, env):
    def run(*cmd, timeout=180):
        sp.run(
            cmd,
            check=True,
            cwd=root,
            env=env,
            timeout=timeout,
            stdout=sp.DEVNULL,
            stderr=sp.DEVNULL,
        )

    image = root / "ubuntu.img"
    run(
        "/usr/bin/curl",
        "-q",
        "-fsSL",
        "--proto",
        "=https",
        "--retry",
        "2",
        URL,
        "-o",
        image,
        timeout=600,
    )
    ci.check(digest(image) == SHA, "Ubuntu image checksum mismatch. No VM started.")
    seed = root / "seed"
    seed.mkdir()
    report = root / "out"
    report.mkdir()
    script = (HERE / "builder-setup.sh").read_text()
    (seed / "user-data").write_text(
        script.replace(
            "# KILN_AGENT", ubuntu_quick.CI_AGENT.replace("$USER_NAME", "ubuntu")
        )
    )
    (seed / "meta-data").write_text("instance-id: kiln-" + uuid.uuid4().hex + "\n")
    run(
        "/usr/bin/hdiutil",
        "makehybrid",
        "-iso",
        "-joliet",
        "-default-volume-name",
        "CIDATA",
        "-o",
        "config.iso",
        "seed",
    )
    run("tart", "create", "build", "--linux", "--disk-size", "1")
    run("tart", "set", "build", "--cpu", "4", "--memory", "8192")
    disk = root / "vms/build/disk.img"
    run("qemu-img", "convert", "-f", "qcow2", "-O", "raw", image, disk)
    run("qemu-img", "resize", "-f", "raw", disk, "48G")
    # Keep the VM process attached. On timeout/interrupt stop only this private VM.
    with sp.Popen(
        [
            "tart",
            "run",
            "build",
            "--no-graphics",
            "--no-clipboard",
            "--no-audio",
            f"--disk={root}/config.iso:ro",
            f"--dir={report}:tag=output",
        ],
        env=env,
        cwd=root,
        stdout=sp.DEVNULL,
        stderr=sp.DEVNULL,
    ) as process:
        try:
            status = process.wait(timeout=900)
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=15)
                except sp.TimeoutExpired:
                    process.kill()
    ci.check(
        status == 0 and (report / "stage").read_bytes() == b"complete\n",
        "Builder provisioning failed. Check network and disk capacity.",
    )
    (disk.parent / "control.sock").unlink(missing_ok=True)
    return disk.parent


def install(name):
    ci.check(
        re.fullmatch("[A-Za-z0-9][A-Za-z0-9 _.-]{0,62}", name)
        and not name.endswith((" ", ".")),
        "Choose a simple new builder name.",
    )
    env = ci.environment()
    home = Path(env.get("TART_HOME", ci.HOME / ".tart")).resolve()
    folder = home / "vms" / name
    folder.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    ci.check(
        not folder.parent.is_symlink() and not os.path.lexists(folder),
        "Choose a new VM name. Existing VMs are never replaced.",
    )
    app = HERE.parents[1] / "MacOS/Kiln"
    if (HERE.parent / "Package.swift").is_file():
        app = HERE.parent / ".build/debug/Kiln"
    ci.check(app.is_file(), "Build Kiln first with swift build --product Kiln.")
    for tool in ("tart", "qemu-img", "node"):
        ci.check(
            shutil.which(tool, path=env["PATH"]),
            "Install " + tool + " before provisioning.",
        )
    with tempfile.TemporaryDirectory(prefix="kiln-builder-", dir=home) as tmp:
        root = Path(tmp)
        vm = build_appliance(root, dict(env, TART_HOME=tmp))
        ubuntu_quick.publish(vm, folder)
    # The Swift vault owns all promotion checks, catalog locking and APFS recovery.
    try:
        sp.run(
            [app, "--protect-builder", name],
            env=env,
            stdin=sp.DEVNULL,
            stdout=sp.DEVNULL,
            stderr=sp.PIPE,
            timeout=600,
            check=True,
        )
        ci.check(ci.protected_default(name, "linux"), "Missing Golden Image.")
        ci.check_golden(name)
    except Exception as exc:
        raise ci.Issue(
            "The new VM was created. Check its protection in Image Library before building."
        ) from exc
    return dict(name=name, protected=True, memory=8192, cpus=4)

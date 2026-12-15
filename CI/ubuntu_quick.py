"""Private two-boot Ubuntu installer. JSON on stdin, fixed progress messages on stdout."""
import ctypes
import hashlib
import json
import mmap
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

BOOT = b"""set timeout=0
menuentry "Kiln" {
 linux /casper/vmlinuz autoinstall noprompt --- console=tty0
 initrd /casper/initrd
}
"""
TOOLS = "git build-essential python3-pip python3-venv nodejs npm default-jdk"
MOUNT = "mkdir -p /run/kiln && (mountpoint -q /run/kiln || mount -t virtiofs kiln /run/kiln)"
INSTALL = {"started": "Installing Ubuntu on the new disk", "installed": "Shutting down the installer"}
SETUP = {"booted": "Checking the installed system", "update": "Updating Ubuntu on disk",
         "tools": "Installing profile packages", "agents": "Installing Codex and Claude Code",
         "custom": "Running your setup script", "snaps": "Refreshing snaps",
         "verify": "Verifying the guest", "ready": "Shutting down the verified VM"}


class Problem(Exception):
    pass


def validate(c):
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 ._-]{0,62}", c["name"]) or c["name"].endswith((" ", ".")):
        raise Problem("Choose a simple VM name of up to 63 characters.")
    if not re.fullmatch(r"[a-z][a-z0-9_-]{0,30}", c["user"]) or c["user"] in ("root", "daemon", "ubuntu", "admin", "sudo"):
        raise Problem("Choose a different Linux username.")
    if not 8 <= len(c["password"].encode()) <= 128 or any(x in c["password"] for x in "\r\n\0"):
        raise Problem("Use a password of 8 to 128 bytes.")
    if c["profile"] not in ("clean", "developer", "ai", "ci", "custom"):
        raise Problem("Choose a supported Ubuntu profile.")
    if any(not re.fullmatch(r"[a-z0-9][a-z0-9.+-]+", pkg) for pkg in c["packages"].split()):
        raise Problem("Enter space-separated Ubuntu package names.")
    if not (2 <= c["cpu"] <= 64 and (8 if c["desktop"] else 4) <= c["memory"] <= 256 and 32 <= c["disk"] <= 4096):
        raise Problem("Check the CPU, memory and disk settings.")


def command(*args, **kw):
    return subprocess.run(args, check=True, timeout=180, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, **kw).stdout


def prepare(src, iso, checksum):
    # Patch only a verified private copy. Never change ISO offsets or boot catalog.
    if src.is_symlink() or not src.is_file():
        raise Problem("Expected a regular Ubuntu ISO.")
    try:
        command("/bin/cp", "-c", src, iso)
    except subprocess.CalledProcessError:
        shutil.copyfile(src, iso)
    iso.chmod(0o600)
    with iso.open("r+b") as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(4194304), b""):
            digest.update(block)
        if digest.hexdigest() != checksum:
            raise Problem("The ISO changed after verification. Check the download.")
        cfg = command("/usr/bin/tar", "-xOf", iso, "boot/grub/grub.cfg")
        if len(cfg) < len(BOOT) or b"/casper/vmlinuz" not in cfg or b"/casper/initrd" not in cfg:
            raise Problem("Unrecognized Ubuntu boot menu. Try a manual install.")
        with mmap.mmap(stream.fileno(), 0) as media:
            offset = media.find(cfg)
            if offset < 0:
                raise Problem("Unsupported Ubuntu media. Try a manual install.")
            new = BOOT.ljust(len(cfg))
            media[offset:offset+len(cfg)] = new
            # Some releases include the menu in the boot media self-check.
            old = hashlib.md5(cfg).hexdigest().encode()
            pos = media.find(old + b"  ./boot/grub/grub.cfg")
            if pos >= 0:
                media[pos:pos+32] = hashlib.md5(new).hexdigest().encode()


CI_AGENT = r"""agent_dir=$(mktemp -d)
curl --fail --location --proto '=https' --proto-redir '=https' --max-time 240 --retry 3 'https://github.com/openai/tart-guest-agent/releases/download/v0.16.0/tart-guest-agent-linux-arm64.tar.gz' -o "$agent_dir/agent.tar.gz"
echo "f056bcb6dd849d1b9e80363dd30b3725025d91bdb9876b3d8ef3b6b6ea01ab70  $agent_dir/agent.tar.gz" | sha256sum -c -
tar -xzf "$agent_dir/agent.tar.gz" -C "$agent_dir" tart-guest-agent
install -m755 "$agent_dir/tart-guest-agent" /usr/local/bin/tart-guest-agent
rm -f "$agent_dir/agent.tar.gz" "$agent_dir/tart-guest-agent"
rmdir "$agent_dir"
install -d -m755 /mnt/kiln
cat > /etc/systemd/system/kiln-ci.service <<'EOF'
[Unit]
Description=Kiln CI guest agent
After=network.target
[Service]
User=$USER_NAME
ExecStart=/usr/local/bin/tart-guest-agent --run-rpc
Restart=on-failure
[Install]
WantedBy=multi-user.target
EOF
echo '$USER_NAME ALL=(root) NOPASSWD: /usr/bin/mount -t virtiofs com.apple.virtio-fs.automount /mnt/kiln' > /etc/sudoers.d/kiln-mount
chmod 440 /etc/sudoers.d/kiln-mount
visudo -cf /etc/sudoers.d/kiln-mount
systemctl enable --now kiln-ci
systemctl is-active kiln-ci
"""


def setup(c):
    steps = [
        "set -e", MOUNT, "mark() { touch /run/kiln/$1; }",
        "trap 'mark failed' ERR", "mark booted",
        'findmnt -n -o SOURCE / | grep -q "^/dev/vda"',
        "id " + c["user"], "export DEBIAN_FRONTEND=noninteractive",
        "apt() { apt-get -o DPkg::Lock::Timeout=300 -o Acquire::Retries=3 -y \"$@\"; }"
    ]
    packages = []
    if c["desktop"]:
        packages.append("spice-vdagent")
        if c["autologin"]:
            steps += [r"sed -i '/^\[daemon\]/a AutomaticLoginEnable=true\nAutomaticLogin=" + c["user"] + "' /etc/gdm3/custom.conf"]
    if c["ssh"]:
        packages.append("openssh-server")
    if c["profile"] in ("developer", "ai", "ci"):
        packages += TOOLS.split()
    if c["profile"] == "ci":
        packages += ["maven", "jq", "ruby", "curl", "ca-certificates"]
    if c["profile"] == "custom":
        packages += c["packages"].split()
    if packages or c["updates"]:
        steps += ["mark update", "apt update"]
    if c["updates"]:
        steps.append("apt -o Dpkg::Options::=--force-confold upgrade")
    if packages:
        steps += ["mark tools", "apt install " + " ".join(packages)]
    if c["ssh"]:
        steps += ["systemctl enable --now ssh"]
    if c["profile"] == "ci":
        steps.append(CI_AGENT.replace("$USER_NAME", c["user"]))
    if c["profile"] == "ai":
        steps += ["mark agents", "npm install -g @openai/codex @anthropic-ai/claude-code",
                  "codex --version", "claude --version"]
    if c["updates"]:
        steps += ["mark snaps", "timeout 900 snap refresh"]
    if c["profile"] == "custom" and c["script"].strip():
        import base64
        script = base64.b64encode(c["script"].encode()).decode()
        steps += ["mark custom", "echo " + script + " | base64 -d | bash -e"]
    steps += ["mark verify"]
    if packages:
        steps += ["dpkg-query -W -f='${db:Status-Abbrev}\\n' " + " ".join(packages) + " | grep -c '^ii' | grep -x " + str(len(set(packages)))]
    if c["desktop"]:
        steps += ["for i in {1..90}; do systemctl is-active --quiet display-manager && break; sleep 2; done",
                  "systemctl is-active display-manager"]
    if c["ssh"]:
        steps += ["systemctl is-active ssh"]
    steps += ["sync", "mark ready", "systemctl poweroff --no-block"]
    return "\n".join(steps)


def seed_config(c, digest):
    def mark(stage):
        return MOUNT + " && touch /run/kiln/" + stage
    hostname = re.sub("[^a-z0-9]+", "-", c["name"].lower()).strip("-")
    return {"autoinstall": {
        "version": 1, "locale": "en_US.UTF-8", "keyboard": {"layout": "us"},
        "timezone": c["timezone"],
        "identity": {"username": c["user"], "hostname": hostname, "password": digest},
        "refresh-installer": {"update": False},
        "storage": {"layout": {"name": "direct", "match": {"path": "/dev/vda"}}},
        "shutdown": "poweroff", "early-commands": [mark("started")],
        "late-commands": [mark("installed")], "error-commands": [mark("failed")],
        "user-data": {"runcmd": [["bash", "-c", setup(c)]]}
    }}


def make_seed(c, root):
    openssl = Path("/opt/homebrew/bin/openssl")
    if not openssl.is_file():
        raise Problem("Install OpenSSL with brew install openssl for Linux password hashing.")
    digest = command(openssl, "passwd", "-6", "-stdin", input=c.pop("password").encode()).decode().strip()
    if not digest.startswith("$6$"):
        raise Problem("Unable to secure the Ubuntu password.")
    folder = root / "seed"
    folder.mkdir()
    (folder / "meta-data").write_text("instance-id: kiln-" + secrets.token_hex(12) + "\n")
    (folder / "user-data").write_text("#cloud-config\n" + json.dumps(seed_config(c, digest)) + "\n")
    command("/usr/bin/hdiutil", "makehybrid", "-iso", "-joliet", "-default-volume-name",
            "CIDATA", "-o", root / "config.iso", folder)


def marked(report, key):
    try:
        return stat.S_ISREG((report / key).lstat().st_mode)
    except FileNotFoundError:
        return False


def boot(tart, root, env, installing, parent):
    stages = INSTALL if installing else SETUP
    report = root / "report"
    args = [tart, "run", "install", "--no-graphics", "--no-clipboard", "--no-audio",
            "--dir=" + str(report) + ":tag=kiln"]
    if installing:
        args += ["--disk=" + str(root / media) + ":ro" for media in ("boot.iso", "config.iso")]
    print("Starting Ubuntu installer" if installing else "Booting without installation media", flush=True)
    process = subprocess.Popen(args, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    deadline = time.monotonic() + 5400
    last = ""
    poweroff_due = None
    try:
        while True:
            status = process.poll()
            if os.getppid() != parent or time.monotonic() > deadline:
                raise Problem("Installation interrupted or timed out.")
            current = next((stage for stage in reversed(stages) if marked(report, stage)), "")
            if current and last != current:
                print(stages[current], flush=True)
                last = current
            if marked(report, "failed") or (status is not None and (status or last != list(stages)[-1])):
                raise Problem("Ubuntu stopped during " + stages.get(last, "startup") + ". Check network, resources and profile settings.")
            if status is not None:
                return
            # Desktop can leave its live session waiting for an eject prompt.
            # Only request shutdown after curtin has completed late-commands.
            if installing and current == "installed":
                if poweroff_due is None:
                    poweroff_due = time.monotonic() + 75
                elif time.monotonic() >= poweroff_due:
                    print("Closing the completed live installer", flush=True)
                    subprocess.run([tart, "stop", "install", "--timeout", "60"], env=env,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=90)
                    poweroff_due = deadline
            time.sleep(1)
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


def publish(source, dest):
    # macOS RENAME_EXCL will never replace a concurrently created VM.
    lib = ctypes.CDLL(None, use_errno=True)
    if lib.renamex_np(os.fsencode(source), os.fsencode(dest), 4):
        raise Problem("Could not add VM to the library. Check for a duplicate name.")


def install(c):
    validate(c)
    parent = os.getppid()
    home = Path(os.environ.get("TART_HOME", Path.home() / ".tart")).resolve()
    library = home / "vms"
    library.mkdir(mode=0o700, parents=True, exist_ok=True)
    dest = library / c["name"]
    if os.path.lexists(dest) or library.is_symlink():
        raise Problem("Check the VM library path and choose an unused name.")
    with tempfile.TemporaryDirectory(prefix="kiln-quick-", dir=home) as directory:
        root = Path(directory)
        env = dict(os.environ, TART_HOME=directory, TART_NO_AUTO_PRUNE="1")
        tart = c["tart"]
        print("Preparing private installation media", flush=True)
        make_seed(c, root)
        prepare(Path(c["iso"]), root / "boot.iso", c["checksum"])
        (root / "report").mkdir()
        command(tart, "create", "install", "--linux", "--disk-size", str(c["disk"]), "--disk-format", "asif", env=env)
        command(tart, "set", "install", "--cpu", str(c["cpu"]), "--memory", str(1024*c["memory"]),
                "--display", "1440x900", env=env)
        boot(tart, root, env, True, parent)
        boot(tart, root, env, False, parent)
        publish(root / "vms/install", dest)


if __name__ == "__main__":
    def cancel(*_):
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        raise Problem("Cancelled.")
    signal.signal(signal.SIGTERM, cancel)
    signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGTERM})
    try:
        install(json.load(sys.stdin))
    except Problem as error:
        print(error, flush=True)
        sys.exit(1)
    except (subprocess.SubprocessError, OSError, ValueError, KeyError):
        print("Couldn’t prepare Ubuntu. Check Tart, OpenSSL, disk space and access to Downloads.", flush=True)
        sys.exit(1)

"""Opt-in end-to-end test on a fresh Ubuntu Server ARM64 installation."""
import argparse
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import sys

PROJECT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT / "CI"))
import ubuntu_quick

PROOF = r"""echo original >/opt/proof
cat >/usr/local/bin/prove <<'EOF'
#!/bin/bash
set -eu
mkdir -p /run/kiln-proof
mount -t virtiofs proof /run/kiln-proof
cat /opt/proof >/run/kiln-proof/result
cat /run/kiln-proof/write >/opt/proof
sync
systemctl poweroff --no-block
EOF
chmod 755 /usr/local/bin/prove
cat >/etc/systemd/system/prove.service <<'EOF'
[Unit]
Description=Snapshot verification
After=local-fs.target
[Service]
Type=oneshot
ExecStart=/usr/local/bin/prove
[Install]
WantedBy=multi-user.target
EOF
systemctl enable prove.service"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("iso", type=Path)
    parser.add_argument("sha256", help="Expected Ubuntu Server ARM64 ISO checksum")
    args = parser.parse_args()
    tart = shutil.which("tart")
    if not tart:
        parser.error("Tart is required")
    # Use a new, private home for every invocation. Keep a failed lab
    # for inspection if a guest is still running or cleanup failed.
    root = Path("/private/tmp") / ("kiln-snapshots-" + secrets.token_hex(8))
    root.mkdir(mode=0o700)
    lab = root / "live"
    print("Temporary lab", lab, flush=True)
    os.environ.update(TART_HOME=str(lab), TART_NO_AUTO_PRUNE="1", KILN_LIVE_SNAPSHOTS=str(lab))
    base = "kiln-lab-base"
    ubuntu_quick.install(dict(name=base, user="kiln", password=secrets.token_hex(16),
                              desktop=False, cpu=4, disk=64, memory=4, profile="custom",
                              packages="", script=PROOF, timezone="UTC", autologin=False,
                              ssh=False, updates=False, tart=tart, iso=str(args.iso.resolve()),
                              checksum=args.sha256.lower()))
    try:
        subprocess.run(["swift", "test", "--filter", "testLiveSnapshotRoundTrip"], cwd=PROJECT, check=True)
    finally:
        subprocess.run([tart, "delete", base], timeout=60, check=True)
        if not any((lab / "vms").iterdir()):
            shutil.rmtree(root)


if __name__ == "__main__":
    main()

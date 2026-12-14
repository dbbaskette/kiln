"""Executed by Tart Guest Agent only. Preview and bind deletion to a guest-local tree."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import subprocess


def inspect(home, area, token=""):
    if area == "simulators":
        args = ["/usr/bin/xcrun","simctl","runtime","delete","--outdated"]
        preview = subprocess.check_output(args+["--dry-run"],text=True,stderr=subprocess.STDOUT,timeout=30)
        fingerprint = hashlib.sha256(preview.encode()).hexdigest()
        if token:
            if token != fingerprint or not preview.strip():
                raise ValueError("Runtime list changed. Inspect again.")
            devices = json.loads(subprocess.check_output(["/usr/bin/xcrun","simctl","list","devices","-j"],timeout=15))
            if any(d["state"] != "Shutdown" for group in devices["devices"].values() for d in group):
                raise ValueError("Shut down guest simulators first.")
            subprocess.check_output(args,stderr=subprocess.STDOUT,timeout=60)
            return dict(count=0,bytes=0,path="Finished removing outdated runtimes.",token="")
        return dict(count=int(bool(preview.strip())),bytes=0,path=preview[:1200] or "No outdated runtimes.",token=fingerprint)
    if area not in ("Library/Developer/Xcode/DerivedData", "Library/Logs/DiagnosticReports", ".npm/_cacache", ".Trash"):
        raise ValueError("Unknown cleanup target.")
    folder = home / area
    device = home.stat().st_dev
    if home.resolve() != home or folder.resolve() != folder or device != Path("/Users").stat().st_dev or folder.stat().st_dev != device:
        raise ValueError("Unexpected mount or link.")
    entries = sorted(folder.iterdir())
    digest = hashlib.sha256(str(folder).encode())
    size = 0
    for item in [folder, *entries]:
        stat = item.lstat()
        if stat.st_dev != device or item.is_symlink():
            raise ValueError("Unexpected mount or link.")
        digest.update(str((item.name,stat.st_ino,stat.st_mtime_ns)).encode())
    def fail(error):
        raise error
    for parent, dirs, names in os.walk(folder,onerror=fail):
        dirs.sort()
        for name in sorted(names)+dirs:
            item = Path(parent)/name
            info = item.lstat()
            if info.st_dev != device or item.is_symlink():
                raise ValueError("Nested mount or link. Review the folder in the VM.")
            size += info.st_blocks*512
            digest.update(str((item,info.st_ino,info.st_size,info.st_mtime_ns)).encode())
    if token:
        if digest.hexdigest() != token:
            raise ValueError("Folder changed. Inspect again.")
        for item in entries:
            if item.is_dir():
                shutil.rmtree(item)
            else:
                item.unlink()
        return inspect(home, area)
    return dict(count=len(entries),bytes=size,path=str(folder),token=digest.hexdigest())


if __name__ == "__main__":
    print(json.dumps(inspect(Path.home(),sys.argv[1],"" if sys.argv[2]=="preview" else sys.argv[2])))

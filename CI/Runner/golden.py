"""Read-only protection checks shared by Kiln CI, Stacks and the runner."""
import json
import subprocess
from pathlib import Path


def check_image(home, name, *, cleanup=False):
    home = Path(home)
    catalog = home / "kiln-golden" / "catalog.json"
    if not catalog.exists():
        return
    images = json.loads(catalog.read_bytes())["images"]
    for item in images:
        if item.get("pcID") or item["name"].casefold() != name.casefold():
            continue
        if cleanup:
            raise ValueError("Cannot clean up a protected Golden Image.")
        folder = home / "vms" / name
        if folder.is_symlink() or item["files"] != ["config.json", "nvram.bin", "disk.img"]:
            raise ValueError("Unexpected Golden Image layout.")
        stamps = []
        for filename in item["files"]:
            path = folder / filename
            info = path.lstat()
            if path.is_symlink() or info.st_nlink != 1 or not path.is_file():
                raise ValueError("Unexpected Golden Image file.")
            stamps.append(f"{info.st_ino}:{info.st_size}:{info.st_mtime_ns // 10**9}:{info.st_mtime_ns % 10**9}")
        if stamps != item["stamp"]:
            raise ValueError("Golden Image changed outside Kiln. Restore a verified copy first.")


def record_clone(folder, base):
    """Display metadata only. Never authorize a disk operation from this."""
    if folder.is_dir() and not folder.is_symlink() and Path("/usr/bin/xattr").exists():
        subprocess.run(["/usr/bin/xattr", "-w", "dev.kiln.clone-source",
                        f"{folder.stat().st_ino}:{base}", folder], timeout=10, check=True)

"""Build a local OCI image in a disposable Linux Golden Image clone."""

import fcntl
import hashlib
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess as sp
import uuid
import tempfile

import tart_ci as ci


def inputs(root, names):
    ci.check(
        len(names) <= 32 and len(set(names)) == len(names),
        "Use up to 32 distinct inputs.",
    )
    for name in names:
        ci.relative(name)
        path = root / name
        ci.check(
            path.parent.resolve() == path.parent
            and path.is_file()
            and not path.is_symlink()
            and path.stat().st_nlink == 1,
            "Each input must be one regular, unlinked file.",
        )
        try:
            ci.git(root, "check-ignore", "--", name)
        except sp.CalledProcessError as exc:
            raise ci.Issue("Use explicitly ignored build inputs.") from exc


def stage(root, folder, names):
    tracked = ci.git(root, "ls-files", "-z", "--cached").split(b"\0")
    digest = hashlib.sha256()
    folder.mkdir(mode=0o700)
    for raw in sorted(set(tracked) - {b""}) + list(map(os.fsencode, names)):
        name = os.fsdecode(raw)
        path = root / name
        ci.check(
            path.parent.resolve() == path.parent and root in path.parents,
            "Linked source directories are not supported.",
        )
        target = folder / name
        target.parent.mkdir(exist_ok=True, parents=True)
        with os.fdopen(
            os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb"
        ) as src:
            meta = os.fstat(src.fileno())
            ci.check(
                stat.S_ISREG(meta.st_mode) and meta.st_nlink == 1,
                "Build sources must be regular files.",
            )
            # COPY preserves these bits inside the image. Tracked scripts and
            # config must remain readable by non-root runtime users.
            mode = 0o600 if name in names else 0o755 if meta.st_mode & 0o111 else 0o644
            digest.update(raw + b"\0" + str((mode, meta.st_size)).encode())
            with target.open("xb") as out:
                while chunk := src.read(1024 * 1024):
                    digest.update(chunk)
                    out.write(chunk)
            target.chmod(mode)
    return digest.hexdigest()


def import_image(archive, layout, reference, arch):
    import stacks

    ci.check(stat.S_ISREG(archive.lstat().st_mode), "Missing OCI archive.")
    stacks.unpack_layout(archive, layout)
    index = ci.load(layout / "index.json")
    ci.check(len(index["manifests"]) == 1, "Expected one OCI manifest.")

    def blob(descriptor):
        value = descriptor["digest"]
        ci.check(re.fullmatch("sha256:[a-f0-9]{64}", value), "Invalid OCI digest.")
        path = layout / "blobs/sha256" / value[7:]
        h = hashlib.sha256()
        with path.open("rb") as f:
            while chunk := f.read(1024 * 1024):
                h.update(chunk)
        ci.check(
            path.stat().st_size == descriptor["size"] and h.hexdigest() == value[7:],
            "OCI content verification failed.",
        )
        return path

    manifest = ci.load(blob(index["manifests"][0]))
    config = ci.load(blob(manifest["config"]))
    ci.check(
        config["architecture"] == arch and config["os"] == "linux",
        "Unexpected platform.",
    )
    for layer in manifest["layers"]:
        blob(layer)
    sp.run(
        [ci.ENGINE, "import-layout", reference, arch, layout],
        stdout=sp.DEVNULL,
        stderr=sp.DEVNULL,
        check=True,
        timeout=600,
    )
    return index["manifests"][0]["digest"]


class Builder(ci.Pipeline):
    def planned_steps(self):
        return self.config["steps"]

    def vm_options(self):
        return dict(KILN_BUILD_ARCH=self.args.arch)

    def capture(self):
        self.source.mkdir()
        self.payload = self.source / "payload"
        self.payload.mkdir()
        self.record.update(
            commit=ci.git(self.repo, "rev-parse", "HEAD").decode().strip(),
            oneOff=True,
            detail="Private image build",
            mode="build",
        )
        self.record["fingerprint"] = stage(
            self.repo, self.payload / "context", self.args.input
        )
        for key, value in (
            ("arch", self.args.arch),
            ("tag", self.args.tag),
            ("recipe", self.recipe),
        ):
            (self.payload / key).write_text(value)
        shutil.copyfile(
            Path(__file__).with_name("builder-guest.sh"), self.payload / "build.sh"
        )
        self.save()

    def mac(self, step, output, env, state):
        # Keep the guest-writable exchange in the ephemeral tree so interruption
        # recovery and failed builds remove partial exports with the context.
        exchange = self.source / "exchange"
        exchange.mkdir()
        # Never expose a writable subtree through the read-only source share.
        # The runner takes a separate source folder for builder requests.
        super().mac(step, exchange, env, state, source=self.payload)
        self.watch()
        archive = next(exchange.glob("*/image.tar"))
        digest = import_image(
            archive, self.source / "layout", self.reference, self.args.arch
        )
        self.record.update(
            image=self.reference, manifest=digest, architecture=self.args.arch
        )
        self.save()
        if self.args.oci:
            target = Path(self.args.oci).absolute()
            with tempfile.TemporaryDirectory(dir=target.parent) as staging:
                new = Path(staging) / "export"
                with archive.open("rb") as src, new.open("xb") as out:
                    os.fchmod(out.fileno(), 0o600)
                    shutil.copyfileobj(src, out)
                self.watch()
                os.link(new, target)
            self.record["oci"] = str(target)
        self.save()


def build(args, recipe):
    ci.check(not os.environ.get("TART_WORKER"), "Nested builds are disabled.")
    root = ci.project_root(args.path)
    ci.check(
        len(args.tag) <= 195
        and re.fullmatch(
            r"[a-z0-9]+(?:[._/-][a-z0-9]+)*:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}", args.tag
        ),
        "Specify an explicit image:tag.",
    )
    ci.check(
        ci.protected_default(args.base, "linux"), "Select a protected Linux builder."
    )
    ci.check_golden(args.base)
    ci.check(
        os.access(ci.ENGINE, os.X_OK),
        "Install the Kiln container runtime before building.",
    )
    inputs(root, args.input)
    if args.oci:
        target = Path(args.oci).absolute()
        ci.check(
            target.parent.is_dir()
            and not os.path.lexists(target)
            and not target.resolve().is_relative_to(root),
            "Choose a new archive outside the checkout.",
        )
    config = dict(
        cache=False,
        timeout=args.timeout,
        linuxBase=args.base,
        steps=[dict(name="Build OCI image", platform="linux-vm", guest="build.sh")],
    )
    project = ci.project_for(root, config)
    if args.dry_run:
        return dict(
            ci.preview(project, "quick"),
            arch=args.arch,
            tag=args.tag,
            inputs=len(args.input),
            source="tracked",
            export=bool(args.oci),
            registration="none",
        )
    uid = uuid.uuid4().hex
    directory = ci.ROOT / "runs" / uid
    directory.mkdir(parents=True)
    with (directory / "lease").open("a") as lease:
        fcntl.flock(lease, fcntl.LOCK_EX)
        job = Builder(root, config, "quick", directory, project["id"])
        job.args, job.recipe = args, recipe
        job.reference = f"localhost/kiln-build/{uid}/{args.tag}"
        previous = {
            sig: signal.signal(sig, lambda *_: (directory / "cancel").touch())
            for sig in (signal.SIGINT, signal.SIGTERM)
        }
        try:
            return dict(job.run(), directory=str(directory))
        finally:
            for sig, handler in previous.items():
                signal.signal(sig, handler)

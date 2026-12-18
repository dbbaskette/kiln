"""Build a local OCI image in a disposable Linux Golden Image clone."""

import contextlib
import fcntl
import hashlib
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import json
import subprocess as sp
import uuid
import tempfile

import kiln_ci as ci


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


def stage(root, folder, names, *, source=None, expected=None):
    # CI and the build can wait in different queues. Match the bytes of all
    # tracked files in the CI snapshot before accepting extra ignored inputs.
    base = source or root
    tracked = ci.git(root, "ls-files", "-z", "--cached").split(b"\0")
    digest = hashlib.sha256()
    if folder is not None:
        folder.mkdir(mode=0o700)
    for raw in sorted(set(tracked) - {b""}) + [None] + list(map(os.fsencode, names)):
        if raw is None:
            ci.check(
                expected is None or digest.hexdigest() == expected,
                "Tracked files changed since testing. Run the build and checks again.",
            )
            continue
        name = os.fsdecode(raw)
        path = base / name
        ci.check(
            path.parent.resolve() == path.parent and base in path.parents,
            "Linked source directories are not supported.",
        )
        target = folder / name if folder is not None else None
        if target:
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
            with target.open("xb") if target else contextlib.nullcontext() as out:
                while chunk := src.read(1024 * 1024):
                    digest.update(chunk)
                    if out:
                        out.write(chunk)
            if target:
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
        opts = dict(KILN_BUILD_ARCH=self.args.arch)
        for field, key in (("cpus", "CPU"), ("memory", "MEMORY"), ("disk", "DISK")):
            opts["KILN_BUILD_" + key] = str(getattr(self.args, field, 0) or "")
        opts.update(
            KILN_BUILD_SECRETS="yes" if self.record.get("buildSecrets") else "no",
            KILN_BUILD_HELPER=str(ci.ENGINE),
            KILN_BUILD_RUN=self.dir.name,
        )
        return opts

    def log(self, text):
        super().log(text)
        # Keep stable progress markers for the history view without persisting recipe output.
        for line in text.splitlines():
            if line in (
                "Installing verified pack CLI",
                "Detecting buildpacks",
                "Restoring buildpack layers",
                "Building application",
                "Exporting buildpack image",
                "Checking guest tools",
                "Enabling Rosetta in the disposable builder",
                "Preparing the project layer cache",
                "Installing Compose in this clone",
                "Growing the disposable root filesystem",
                "Running guest recipe",
                "BuildKit started",
                "Writing guest image",
                "Saving project layers",
                "Verifying and exporting local image",
                "Importing verified layers",
                "Scanning image with Trivy",
                "Publishing image",
            ):
                self.record["phase"] = line
                self.save()

    def cache_path(self):
        a = self.args
        identity = [a.profile, a.file, a.arch, a.base, a.tag.split(":")[0]]
        if a.method == "buildpacks":
            import buildpacks

            identity += [
                a.method,
                buildpacks.resolve(vars(a)),
                a.environment,
                a.runImage,
            ]
        key = hashlib.sha256(json.dumps(identity).encode()).hexdigest()
        return ci.ROOT / "cache" / "buildx" / self.record["project"] / (key + ".tar")

    def execute(self):
        if getattr(self.args, "cache", "isolated") == "reuse":
            cache = self.cache_path()
            cache.parent.mkdir(parents=True, exist_ok=True)
            if cache.is_file() and not cache.is_symlink():
                os.link(cache, self.payload / "layers.tar")
                self.record["cacheHit"] = True
            (self.payload / "cache").touch()
        super().execute()

    def capture(self):
        if getattr(self.args, "disk", 0):
            disk = (
                Path(os.environ.get("TART_HOME", ci.HOME / ".tart"))
                / "vms"
                / self.args.base
                / "disk.img"
            )
            ci.check(
                self.args.disk * 10**9 > disk.stat().st_size,
                "Select a disk larger than the base or inherit its size.",
            )
        self.source.mkdir()
        self.payload = self.source / "payload"
        self.payload.mkdir()
        if getattr(self.args, "method", "bash") in ("buildpacks", "rebase"):
            import buildpacks

            buildpacks.prepare(self)
        if getattr(self.args, "method", "bash") == "compose":
            (self.payload / "compose").touch()
        if getattr(self.args, "disk", 0):
            (self.payload / "grow").write_text(str(self.args.disk))
        self.record.update(
            commit=ci.git(self.repo, "rev-parse", "HEAD").decode().strip(),
            oneOff=True,
            detail="Private image build",
            mode="build",
        )
        self.record["fingerprint"] = stage(
            self.repo,
            self.payload / "context",
            self.args.input,
            expected=getattr(self.args, "testedSource", None),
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
        ci.check(not archive.parent.is_symlink(), "Invalid image output.")
        if getattr(self.args, "method", "bash") == "buildpacks":
            import buildpacks

            self.record["sbomReports"] = buildpacks.sbom(archive, output)
        self.log("Importing verified layers\n")
        digest = import_image(
            archive, self.source / "layout", self.reference, self.args.arch
        )
        self.record.update(
            image=self.reference,
            manifest=digest,
            architecture=self.args.arch,
            imageBytes=archive.stat().st_size,
        )
        self.save()
        self.watch()
        if getattr(self.args, "cache", "isolated") == "reuse":
            layers = archive.with_name("layers.tar")
            ci.check(
                stat.S_ISREG(layers.lstat().st_mode) and layers.stat().st_nlink == 1,
                "Missing build layer cache.",
            )
            layers.replace(self.cache_path())
        if getattr(self.args, "scan", False):
            import stacks

            self.record["scanningImages"] = True
            self.save()
            self.log("Scanning image with Trivy\n")
            findings = stacks.scan_layout(self, self.source / "layout", output)
            (output / "report.json").unlink(missing_ok=True)
            ci.write(output / "findings.json", findings)
            self.record.pop("scanningImages", None)
            self.record["imageFindings"] = len(findings)
            self.log(
                f"{len(findings)} high or critical findings. See results/01/findings.json\n"
            )
            self.save()
            self.watch()
        if self.args.oci:
            target = Path(self.args.oci).absolute()
            with tempfile.TemporaryDirectory(dir=target.parent) as staging:
                new = Path(staging) / "export"
                with archive.open("rb") as src, new.open("xb") as out:
                    os.fchmod(out.fileno(), 0o600)
                    shutil.copyfileobj(src, out)
                self.watch()
                os.link(new, target)
            if getattr(self.args, "temporaryExport", False):
                self.temporary_archive = str(target)
            else:
                self.record["oci"] = str(target)
        if getattr(self.args, "push", None):
            self.watch()
            ci.check(
                not self.record.get("imageFindings"),
                "Publishing blocked by high or critical findings. Local image kept.",
            )
            self.log("Publishing image\n")
            sp.run(
                [
                    ci.ENGINE,
                    "publish-layout",
                    self.args.push,
                    self.args.arch,
                    self.source / "layout",
                ],
                check=True,
                stdout=sp.DEVNULL,
                stderr=sp.DEVNULL,
                timeout=900,
            )
            self.record["published"] = self.args.push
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
        plan = ci.preview(project, "quick")
        plan["memory"] = max(
            getattr(args, "memory", plan["memory"]),
            ci.scan_step()["memory"] + 128 if getattr(args, "scan", False) else 0,
        )
        return dict(
            plan,
            profile=getattr(args, "profile", ""),
            method=getattr(args, "method", "bash"),
            builder=getattr(args, "builder", None)
            if getattr(args, "method", "") == "buildpacks"
            else None,
            files=args.input,
            secrets=getattr(args, "secrets", []),
            scan=getattr(args, "scan", False),
            cpus=getattr(args, "cpus", None),
            disk=getattr(args, "disk", 0),
            cache=getattr(args, "cache", "isolated"),
            push=getattr(args, "push", None),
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
        job.record.update(
            mode="build",
            trigger="Image build · " + getattr(args, "method", "bash"),
            tag=args.tag,
            architecture=args.arch,
            base=args.base,
            profile=getattr(args, "profile", ""),
            method=getattr(args, "method", "bash"),
            file=getattr(args, "file", ""),
            service=getattr(args, "service", ""),
            scan=getattr(args, "scan", False),
            cache=getattr(args, "cache", "isolated"),
            cpus=getattr(args, "cpus", 4),
            memory=getattr(args, "memory", 8192),
            disk=getattr(args, "disk", 0),
            inputCount=len(args.input),
            buildSecrets=getattr(args, "secrets", []),
        )
        job.save()
        job.reference = f"localhost/kiln-build/{uid}/{args.tag}"
        previous = {
            sig: signal.signal(sig, lambda *_: (directory / "cancel").touch())
            for sig in (signal.SIGINT, signal.SIGTERM)
        }
        try:
            result = dict(job.run(), directory=str(directory))
            if hasattr(job, "temporary_archive"):
                result["oci"] = job.temporary_archive
            return result
        finally:
            for sig, handler in previous.items():
                signal.signal(sig, handler)


def merge_archives(builds, target):
    """Combine two verified Kiln outputs into one portable, deduplicated OCI index."""
    import stacks
    import tarfile
    import io

    target = Path(target).absolute()
    with tempfile.TemporaryDirectory(dir=target.parent) as stage:
        directory = Path(stage)
        descriptors = []
        seen = set()
        exported = directory / "combined.tar"
        with tarfile.open(exported, "x") as result:
            for run in builds:
                arch = run["architecture"]
                folder = directory / arch
                stacks.unpack_layout(run["oci"], folder)
                index = ci.load(folder / "index.json")
                ci.check(
                    len(index["manifests"]) == 1, "Expected one platform manifest."
                )
                descriptor = index["manifests"][0]
                ci.check(
                    descriptor["digest"] == run["manifest"], "Unexpected OCI manifest."
                )
                descriptor["platform"] = dict(os="linux", architecture=arch)
                descriptor.pop("annotations", None)
                descriptors.append(descriptor)
                for file in (folder / "blobs/sha256").iterdir():
                    if file.name not in seen:
                        result.add(
                            file, arcname="blobs/sha256/" + file.name, recursive=False
                        )
                        seen.add(file.name)
                shutil.rmtree(folder)
            ci.check(
                {d["platform"]["architecture"] for d in descriptors}
                == {"amd64", "arm64"},
                "Incomplete platform index.",
            )
            for name, value in (
                (
                    "index.json",
                    dict(
                        schemaVersion=2,
                        mediaType="application/vnd.oci.image.index.v1+json",
                        manifests=descriptors,
                    ),
                ),
                ("oci-layout", {"imageLayoutVersion": "1.0.0"}),
            ):
                data = json.dumps(value).encode()
                row = tarfile.TarInfo(name)
                row.size = len(data)
                result.addfile(row, io.BytesIO(data))
        exported.chmod(0o600)
        os.link(exported, target)


def dispatch(options):
    import argparse
    import build_profiles

    if options.arch != "both":
        return build(options, build_profiles.command(options))
    ci.check(not options.push, "Choose a single platform for registry publishing.")
    if options.oci:
        dest = Path(options.oci).absolute()
        ci.check(
            dest.parent.is_dir()
            and not os.path.lexists(dest)
            and not dest.resolve().is_relative_to(Path(options.path)),
            "Choose an unused OCI path outside the checkout.",
        )
    results = []
    with tempfile.TemporaryDirectory(prefix="kiln-architectures-") as scratch:
        for arch in ("arm64", "amd64"):
            spec = argparse.Namespace(**vars(options))
            spec.arch = arch
            spec.temporaryExport = True
            spec.oci = str(Path(scratch) / (arch + ".tar")) if options.oci else None
            result = build(spec, build_profiles.command(spec))
            if not options.dry_run and (
                result.get("status") != "Passed" or not result.get("cleaned")
            ):
                return dict(result, completed=[r["id"] for r in results])
            results.append(result)
        if options.dry_run:
            return dict(
                results[0],
                arch="both",
                platforms=results,
                checks=[s for r in results for s in r["checks"]],
            )
        ci.check(
            results[0]["fingerprint"] == results[1]["fingerprint"]
            and results[0]["commit"] == results[1]["commit"],
            "Sources changed between builds. Individual images remain in history.",
        )
        response = dict(
            results[0],
            platforms=[
                dict(
                    arch=r["architecture"],
                    image=r["image"],
                    manifest=r["manifest"],
                    id=r["id"],
                )
                for r in results
            ],
        )
        if options.scan:
            response["imageFindings"] = sum(r["imageFindings"] for r in results)
        if options.oci:
            merge_archives(results, dest)
            response["oci"] = str(dest)
        return response

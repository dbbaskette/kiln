"""Cloud Native Buildpacks. Only the disposable guest runs pack."""

import json
import re
import shlex
import shutil
import stat
import subprocess as sp

import kiln_ci as ci

NOBLE = "paketobuildpacks/ubuntu-noble-builder@sha256:5cf8c562594762db22a1aaf75e195a53f501b33e09f2512eb92e14a0565f1a5b"
SLIM = "paketobuildpacks/ubuntu-noble-builder-buildpackless@sha256:8f25a1321fbcd2eef71ec949820fffb14e051bdf9cace1bf60f078556f3a26a0"
CATALOG = {
    "paketo": (NOBLE, []),
    "paketo-node": (
        SLIM,
        [
            "paketobuildpacks/nodejs@sha256:867eeafc78efd0395019f995bf0f7ebf9d748970093ce0c8e4e7993d140e9b45"
        ],
    ),
    "paketo-go": (
        SLIM,
        [
            "paketobuildpacks/go@sha256:6b8ad5f4f1d4a9a8c93d4395c41e1a8765f1fec97d39c49f8631ceaceba63b92"
        ],
    ),
}
MARKERS = {
    "pom.xml": ("Java · Maven", "BP_JVM_VERSION"),
    "build.gradle": ("Java · Gradle", "BP_JVM_VERSION"),
    "build.gradle.kts": ("Java · Gradle", "BP_JVM_VERSION"),
    "package.json": ("Node.js", "BP_NODE_VERSION"),
    "go.mod": ("Go", "BP_GO_VERSION"),
    "requirements.txt": ("Python", "BP_CPYTHON_VERSION"),
    "pyproject.toml": ("Python", "BP_CPYTHON_VERSION"),
    "Gemfile": ("Ruby", "BP_MRI_VERSION"),
    "composer.json": ("PHP", "BP_PHP_VERSION"),
    "project.toml": ("Buildpacks descriptor", ""),
}


def detect(root):
    files = set(
        ci.git(root, "ls-files", "-z", "--cached").decode(errors="replace").split("\0")
    )
    for file, (language, variable) in MARKERS.items():
        if file in files:
            return dict(language=language, marker=file, variable=variable)
    if any("/" not in f and f.endswith((".csproj", ".fsproj", ".sln")) for f in files):
        return dict(language=".NET", marker="project", variable="BP_DOTNET_SDK_VERSION")
    return None


def image(ref):
    ci.check(
        isinstance(ref, str)
        and len(ref) <= 320
        and re.fullmatch(
            r"(?:[a-z0-9]+(?:[.-][a-z0-9]+)*(?::[0-9]{1,5})?/)?(?:[a-z0-9]+(?:[._-][a-z0-9]+)*/)*[a-z0-9]+(?:[._-][a-z0-9]+)*(?::[a-zA-Z0-9_][a-zA-Z0-9._-]{0,127})?(?:@sha256:[a-f0-9]{64})?",
            ref,
        ),
        "Use an OCI image name with an optional tag or SHA-256 digest.",
    )
    return ref


def resolve(p):
    key = p["builder"]
    ci.check(isinstance(key, str), "Choose a builder.")
    builder, order = CATALOG.get(key, (key, []))
    image(builder)
    refs = p["buildpacks"]
    ci.check(
        isinstance(refs, list) and len(refs) <= 16, "Specify up to 16 buildpack images."
    )
    return builder, [image(ref) for ref in refs] or order


def validate(p):
    resolve(p)
    ci.check(
        not p["arguments"],
        "Use buildpack environment settings instead of Docker build arguments.",
    )
    ci.check(
        not p["secrets"] and not p["inputs"],
        "Buildpacks receive tracked files only. Use a reviewed Dockerfile for private inputs.",
    )
    ci.check(isinstance(p["runImage"], str) and isinstance(p["previous"], str), "Use OCI references.")
    ci.check(p["method"] == "rebase" or not p["previous"], "Only rebase takes a previous image.")
    if p["runImage"]:
        image(p["runImage"])
    if p["method"] == "rebase":
        ci.check(
            re.fullmatch(
                r"localhost/kiln-build/[a-f0-9]{32}/[a-z0-9][a-z0-9./_-]*:[a-zA-Z0-9_.-]+",
                ci.string(p["previous"]),
            ),
            "Select an existing local Kiln build to rebase.",
        )
        ci.check(
            not p["environment"] and not p["buildpacks"] and p["cache"] == "isolated",
            "Rebase uses the existing app layers. Clear build settings and choose isolated cache.",
        )


def recipe(p):
    if p.method == "rebase":
        lines = [
            'skopeo copy --override-arch "${DOCKER_DEFAULT_PLATFORM#linux/}" oci:/mnt/kiln/source/prior docker-archive:/tmp/prior.tar:"$KILN_IMAGE"\ndocker load -i /tmp/prior.tar',
            'pack rebase "$KILN_IMAGE"',
        ]
    else:
        builder, order = resolve(vars(p))
        flags = [
            "--builder",
            builder,
            "--platform",
            "linux/" + p.arch,
            "--sbom-output-dir",
            "/tmp/kiln-sbom",
        ]
        for bp in order:
            flags.extend(["--buildpack", "docker://" + bp])
        for value in p.environment:
            flags.extend(["--env", value])
        if p.cache == "reuse":
            flags.extend(["--cache", "type=build;format=volume;name=kiln-cnb-cache"])
        if p.cache == "fresh":
            flags.append("--clear-cache")
        lines = ['pack build "$KILN_IMAGE" ' + shlex.join(flags)]
    if p.runImage:
        lines[-1] += " --run-image " + shlex.quote(p.runImage)
    return "\n".join(lines)


def prepare(job):
    (job.payload / "pack").touch()
    if job.args.method == "rebase":
        ref = job.args.previous
        uid = ref.split("/")[2]
        old = ci.load(ci.ROOT / "runs" / uid / "run.json")
        ci.check(
            old.get("image") == ref
            and old.get("project") == job.record["project"]
            and old.get("architecture") == job.args.arch
            and old.get("method") in ("buildpacks", "rebase"),
            "Choose a Buildpacks image for this project and platform.",
        )
        digest = sp.check_output(
            [ci.ENGINE, "scan-layout", ref, job.args.arch, job.payload / "prior"],
            env=ci.environment(),
            text=True,
            timeout=300,
        ).strip()
        ci.check(
            digest == old["manifest"],
            "The prior image changed. Choose a verified image.",
        )
        job.record["previous"] = ref
    else:
        job.record["builder"], job.record["buildpacks"] = resolve(vars(job.args))


def sbom(archive, output):
    # Retain only bounded, ordinary JSON reports. No guest paths or links on the Mac.
    root = archive.with_name("sbom")
    if not root.exists():
        return 0
    ci.check(stat.S_ISDIR(root.lstat().st_mode), "Invalid SBOM directory.")
    count = size = 0
    for source in root.iterdir():
        info = source.lstat()
        count += 1
        size += info.st_size
        ci.check(
            count <= 512
            and size <= 64 * 1024 * 1024
            and stat.S_ISREG(info.st_mode)
            and info.st_nlink == 1
            and re.fullmatch(r"[0-9]+\.json", source.name),
            "Invalid SBOM report.",
        )
        json.loads(source.read_bytes())
        dest = output / "sbom"
        dest.mkdir(exist_ok=True)
        shutil.copyfile(source, dest / source.name)
    return count

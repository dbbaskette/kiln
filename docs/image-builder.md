# Build a Linux image on your Mac

Open **Containers → Images → Build Image**. Choose a trusted Git checkout and an output tag, then select ARM64 or AMD64. Pick **Dockerfile** for a conventional root Dockerfile, or **Bash recipe** when the build needs multiple stages, a running service, or a commit. Add private files one at a time. Review the proposed build and confirm. Kiln closes the sheet and records the job in **All Runs**. The new image appears under **On this Mac** with a **Local build** badge. Use **Run…** to configure a container, or copy its reference to use in a stack.

## Set up once

```sh
kiln image setup-builder --yes
kiln vm check 'Docker Buildx'
```

The app offers **Create Golden Image** when the default builder is absent. Setup needs Apple silicon, macOS 26+, Tart, Node, qemu-img, Xcode Command Line Tools, APFS and internet access. Install Rosetta for AMD64. A new name can be supplied with `--name`. No existing VM is overwritten. For a source checkout, first run `swift build --product Kiln` and use `./CI/kiln`.

Kiln verifies a pinned Ubuntu 24.04 ARM64 cloud image, installs guest Docker Engine, Buildx, Skopeo and the Tart agent, checks for an empty image store and protects the stopped VM with a verified APFS recovery copy. The 48 GiB disk is sparse. The base has no project mount and uses no memory at rest. Each job uses a fresh 4 CPU, 8 GiB clone. The Ubuntu user has administrative and Docker privileges inside that clone. Keep the base dedicated to builds. Never sign into it or add personal data. To update it, create a new named builder and test it before retiring the old version.

## CLI contract

At a trusted Git root with at least one commit, pipe a Bash recipe to `kiln image build`. The recipe runs inside the clone. Docker Desktop, a Mac Docker CLI, a host socket and a registry for the output are unnecessary.

```sh
printf '%s\n' 'docker buildx build --load -t "$KILN_IMAGE" .' |
  kiln --json image build --arch arm64 --tag demo:dev
```

- `--path` defaults to the current directory. Kiln stages the working contents of tracked regular files, including local edits. Stage new source paths in Git first. Links and submodules are unsupported. The working directory is a guest copy.
- `--input PATH` adds one explicitly ignored regular file at its project-relative path. Repeat up to 32 times. No directories, globs, absolute paths, parent traversal or links. Private files stay owner-only. Tracked files get Git-style read and execute permissions so non-root runtime users can read them.
- `--base` selects the protected Linux builder. The default is `Docker Buildx`. `--arch` selects `amd64` (CLI default) or `arm64` (app default). Kiln sets `DOCKER_DEFAULT_PLATFORM` and `KILN_IMAGE`. The guest must leave the selected `--tag name:version` in its Docker store.
- `--dry-run` previews the base, resource estimate, tag, architecture and input count. It never executes the recipe. `--timeout` accepts 10–7200 seconds after admission, default 3600.
- `--oci PATH` also writes a private OCI tar to a new path outside the project. Choose a local, unsynced destination. Protect it like the original installers. Kiln verifies the Linux architecture, manifest, config and layer digests before importing into its local image store.
- The foreground call returns a JSON run with `id`, `status`, `cleaned`, `directory`, `commit` and `fingerprint`. Successful builds include `image`, `manifest`, `architecture` and optionally `oci`. Consume the returned `image` verbatim. It has a unique local name so an existing build is never overwritten. Remove unused images from **Containers → Images**. An archive write failure after import can leave the verified local image in the library.
- Use `kiln run list --active`, `kiln run logs ID`, or `kiln run cancel ID --yes` from another terminal. Wait for cleanup. Exit 0 indicates success, 1 failure, 2 an invalid request, 4 incomplete cleanup and 130 cancellation. The VM, guest layers and staging directory are disposable. Build jobs have no automatic replay snapshot.

**Review the recipe and Dockerfiles.** The clone has network access for public dependencies. Scoped input selection limits what enters the guest. A recipe can read those files, upload them or bake them into a layer. Use trusted recipes only, prefer BuildKit read-only bind mounts and avoid broad COPY instructions. Kiln filters recipe output to fixed progress messages. Do not pass credentials via recipe text, image tags or filenames. No host registry login, personal environment file or SSH agent is required.

## Multi-stage example for Greenplum SNE

From the Greenplum repository, use the existing build verb inside the guest. This selects precisely the four local installers required for the MCP variant. The portable vector build is intentional for 7.9.2.

```bash
set -euo pipefail
args=(--arch amd64 --tag greenplum-sne-mcp:7.9.2-pxf8.1.2-madlib2.2.1-mcp1.1.2
  --input files/greenplum-db-7.9.2-el9-x86_64.rpm
  --input files/pxf-gp7-8.1.2-2.el9.x86_64.rpm
  --input files/madlib-2.2.1-gp7-el9-x86_64.tar.gz
  --input files/gp-mcp-server-1.1.2-linux-x64.tar.gz)
recipe='GPSNE_VECTOR_BUILD=portable ./gpsne build --variant mcp --no-cache'
kiln --json image build "${args[@]}" --dry-run <<< "$recipe"
result=$(kiln --json image build "${args[@]}" <<< "$recipe")
image=$(printf '%s' "$result" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin)["image"])')
kiln --json ci exec --image "$image" --arch amd64 --memory 4096 --cpus 4 \
  <<< 'exec /bin/bash kiln/check.sh'
```

The recipe builds from Rocky Linux, initializes and stops a temporary cluster, commits the seed and adds the three extensions. The last command boots a fresh Kiln guest. It uses the repository's test script directly as the image user. It does not need root access or a writable system directory. The runtime check uses a fresh generated password and exposes no host port.

A future `gpsne build --engine kiln` wrapper can resolve filenames and versions, send this recipe through stdin and remember the returned local reference outside Git. It should call the existing guest Docker route explicitly to avoid recursion. Use the returned reference as the Compose service's `image` in place of `build` and specify `platform: linux/amd64`. The original `kiln stack up --build` remains the optional host Docker route. Keep licensed images and archives local.

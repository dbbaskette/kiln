# Build a Linux image on your Mac

Open **Containers → Builds → Build Image**. Pick a trusted Git checkout or clone a public HTTPS repository into a new folder. Private repository? Use your existing checkout. Kiln loads profiles from `kiln.build.yaml` in the checkout. Without a profile it discovers the root Dockerfile or looks for a Compose service with a build definition. For a recognized application without either, try Buildpacks. Review the source, builder, inputs and output before you start. Docker, Buildx and Compose run inside a disposable Linux clone. No host Docker socket, Docker Desktop or registry is required for a local build.

## Set up once

```sh
kiln image setup-builder --yes
kiln vm check 'Docker Buildx'
```

The app offers **Create Docker Buildx Golden Image** when the default builder is absent. Setup needs Apple silicon, macOS 26+, Tart, Node, qemu-img, Xcode Command Line Tools, APFS and internet access. Install Rosetta for AMD64. A new name can be supplied with `--name`. No existing VM is overwritten. For a source checkout, first run `swift build --product Kiln` and use `./CI/kiln`.

Kiln verifies a pinned Ubuntu 24.04 ARM64 cloud image, installs guest Docker Engine, Buildx, Compose, Skopeo and the Tart agent, checks for an empty image store and protects the stopped VM with a verified APFS recovery copy. The 48 GiB disk is sparse. The base has no project mount and uses no memory at rest. Each job defaults to a fresh 4 CPU, 8 GiB clone. Older builders can install Compose inside the clone on demand. The Ubuntu user has administrative and Docker privileges inside that clone. Keep the base dedicated to builds. Never sign into it or add personal data. To update it, create a new named builder and test it before retiring the old version.

## Save a profile, build it anywhere in Kiln

Choose **Save Profile** to name a configuration or make it the project default. Kiln saves up to 64 profiles in the checkout. Review the file before adding it to Git. It contains public arguments, environment values, inline recipes, input paths and Keychain references. Saving rewrites comments and formatting as JSON-compatible YAML. If the file changed on disk, reopen the checkout before saving again.

For example, a project with a Dockerfile and a Compose service called `app` could use this `kiln.build.yaml` at the root.

```yaml
version: 1
default: dev
profiles:
  dev:
    tag: my-app:dev
    arguments: ["MODE=dev"]
    cache: reuse
  test:
    tag: my-app:test
    method: compose
    file: compose.yaml
    service: app
    scan: true
```

```sh
kiln --json image profiles
kiln image build --dry-run
kiln image build
kiln image build --profile test
kiln image history --path . --limit 10
```

To save from a tool, pipe a single JSON settings object to `kiln image save-profile NAME --yes`. Add `--default` to select it. For an existing file pass `--revision` with the revision returned by `image profiles`. Use `image build --spec-stdin` for a one-time explicit JSON configuration. Treat that input as a trusted build request. Without a named or default profile, Kiln uses project discovery. Profiles are optional. They cannot authorize automatic launch, registry publishing or an archive destination.

## Cloud Native Buildpacks

In **Source** choose **Buildpacks**. Kiln looks for tracked project markers at the root and suggests a runtime variable when available. The selected builder determines which applications actually build. Use `paketo` for general discovery, `paketo-node` or `paketo-go` for a narrower builder, or supply a trusted OCI builder and optional ordered buildpack images. Review third-party code before running it. Only public configuration and tracked regular files are supported in this mode.

```sh
kiln image builders
kiln image build --method buildpacks --builder paketo-node --tag web:dev --cache reuse
kiln image build --method buildpacks --builder paketo-go --tag api:dev --arch both --oci "$HOME/api.oci.tar"
kiln image build --method rebase --previous "$IMAGE" --tag web:rebased --cache isolated
```

Run the Node and Go examples in their respective projects. For rebase set IMAGE to an exact local Buildpacks reference and match its architecture. A compatible run image replaces runtime layers without recompiling the app. Specify `--run-image` to override the default. Retest the result. Rebase does not update application dependencies.

A saved Node profile could contain the following settings.

```yaml
version: 1
default: dev
profiles:
  dev:
    method: buildpacks
    builder: paketo-node
    tag: web:dev
    arch: arm64
    environment: ["BP_NODE_VERSION=22.*"]
    cache: reuse
```

The guest runs pack and collects available SBOM files into the step results. A software inventory and a Trivy vulnerability scan answer different questions. Select **Scan with Trivy** to check the exported image. A dual build runs sequentially and creates two local references. An optional OCI archive contains both platforms. Choose one platform to publish. A deployment from a dual build uses the native ARM64 result.

[Gate on CI, generate a Stack draft or deploy to a local cluster](cloud-native.md#first-run). Test and destination flags are per invocation and stay outside the saved profile.

## Choose what to build

| Method | What runs |
| --- | --- |
| `buildpacks` | Guest pack builds the project with the chosen builder. |
| `rebase` | Updates the runtime base of a local Buildpacks image. |
| `dockerfile` | Buildx uses the tracked `file` (default `Dockerfile`) and the project root as context. |
| `compose` | Builds the selected `service` in the tracked Compose `file` and tags the result. It does not start the stack. |
| `script` | Runs a tracked Bash `file` from the project root. |
| `bash` | Runs the inline `recipe`. Scripts and recipes must leave an image named `$KILN_IMAGE` in the guest Docker store. |

- **Builder** · Select a compatible protected Linux builder with `base`. Choose `arch` of `arm64`, `amd64` or `both`, 1–16 `cpus`, 4096–32768 MiB of `memory`, and `disk` of 0 to inherit or a larger size in decimal GB up to 512. Only the clone grows. Use `timeout` in seconds.
- **Arguments** · Pass a list of public `NAME=value` strings in `arguments` for Dockerfile or Compose, or `environment` for the guest build process. CLI equivalents are `--build-arg` and `--env`. For scripts, manage Buildx arguments in the script.
- **Private inputs** · List individual ignored files under `inputs`. For a secret, grant this project build access through Kiln’s Keychain UI. Use `secrets: [{key: NPM, reference: team/npm, file: true}]` or `--secret NPM=team/npm`. Dockerfiles can use `RUN --mount=type=secret,id=NPM` and read `/run/secrets/NPM`. Scripts and Compose must explicitly use the guest file at `/dev/shm/kiln-secrets/NPM`. Saved private inputs and references require explicit review in the app or `--allow-private` in the CLI. Never store raw credentials in a profile.
- **Layers** · `cache: isolated` starts clean. `fresh` also requests a pull and disables layer reuse for Dockerfile or Compose. `reuse` preserves BuildKit layers or Buildpacks cache on this Mac for builds without private inputs or Keychain grants. Layers may include intermediate source files. Protect them accordingly. In a cached build choose **Clear Layers** or run `kiln image clear-cache --path . --yes` while the queue is idle. This clears all profiles for that checkout, leaving images, archives and history intact.

## Follow the build

**Containers → Builds** shows active and past jobs. Search by project, tag or profile. Select a run for progress, duration, image size, source commit, filtered logs and cleanup status. Cancel an active build or open its Trivy findings. **Rebuild** uses the current working tree and current saved settings. For a one-off build, re-enter the recipe and inputs as needed. Every successful import has its own local reference. Run a version from history or use it in a stack. Removing a local version does not delete its history.

**Output** always keeps a verified local image after import. For this run you can export OCI, start a container from the app, or publish to a registry. The CLI requires `--push registry.example.com/team/app:v1 --yes`. Publishing supports anonymous writes over HTTPS or Kiln’s loopback registry on port 5001. Kiln does not reuse Docker login credentials. With `scan: true` or `--scan`, high or critical Trivy findings block automatic start and publishing. Inspect the local image and any requested archive before sharing them.

## CLI contract

At a trusted Git root with at least one commit, pipe a Bash recipe to `kiln image build`. The recipe runs inside the clone. Docker Desktop, a Mac Docker CLI, a host socket and a registry for the output are unnecessary.

```sh
printf '%s\n' 'docker buildx build --load -t "$KILN_IMAGE" .' |
  kiln --json image build --arch arm64 --tag demo:dev
```

- `--path` defaults to the current directory. Kiln stages the working contents of tracked regular files, including local edits. Stage new source paths in Git first. Links and submodules are unsupported. The working directory is a guest copy.
- `--input PATH` adds one explicitly ignored regular file at its project-relative path. Repeat up to 32 times. No directories, globs, absolute paths, parent traversal or links. Private files stay owner-only. Tracked files get Git-style read and execute permissions so non-root runtime users can read them.
- `--base` selects the protected Linux builder. The default is `Docker Buildx`. `--arch` defaults to `arm64` for profiles and discovery. Piped recipes default to `amd64` for compatibility. Kiln sets `DOCKER_DEFAULT_PLATFORM` and `KILN_IMAGE`. The guest must leave the selected `--tag name:version` in its Docker store.
- `--dry-run` previews the base, resource estimate, tag, architecture and input count. It never executes the recipe. `--timeout` accepts 10–7200 seconds after admission, default 3600.
- `--oci PATH` also writes a private OCI tar to a new path outside the project. Choose a local, unsynced destination. Protect it like the original installers. Kiln verifies the Linux architecture, manifest, config and layer digests before importing into its local image store.
- The foreground call returns a JSON run with `id`, `status`, `cleaned`, `directory`, `commit` and `fingerprint`. Successful builds include `image`, `manifest`, `architecture` and optionally `oci`. Consume the returned `image` verbatim. It has a unique local name so an existing build is never overwritten. Remove unused images from **Containers → Images**. An archive write failure after import can leave the verified local image in the library.
- Use `kiln run list --active`, `kiln run logs ID`, or `kiln run cancel ID --yes` from another terminal. Wait for cleanup. Exit 0 indicates success, 1 failure, 2 an invalid request, 4 incomplete cleanup and 130 cancellation. Kiln removes the clone and staging directory. Only opted-in reusable layers persist in the project cache. Build jobs have no automatic replay snapshot.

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

A future `gpsne build --engine kiln` wrapper can resolve filenames and versions, send this recipe through stdin and remember the returned local reference outside Git. It should call the existing guest Docker route explicitly to avoid recursion. Use the returned reference as the Compose service's `image` in place of `build` and specify `platform: linux/amd64`. The `kiln stack up --build` route uses a disposable guest with tracked files only. Keep licensed images and archives local.

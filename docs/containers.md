# Linux containers in Kiln

On an Apple silicon Mac running macOS 26 or later, open **Containers**. The app ships with its own Linux kernel, init system and runtime. You can keep Docker Desktop or Apple's separate container tool installed. Each uses a separate store. Kiln manages the workloads created here.

## Preview a website

1. Select **Containers → New… → Use preset → Web server**. An empty library also shows the starter directly.
2. Under **Ports & folders**, leave `8080 → 80` or choose a free Mac port. Drop a site folder containing `index.html` and set its Linux path to `/usr/share/nginx/html`. Leave **Read only** on.
3. Choose **Create & Start**. The first launch pulls `nginx:alpine`. When Nginx is ready, click the web address. Save a change on your Mac, then reload the page.
4. Filter **Logs** for `GET`. Turn off **Follow** to inspect older output. The live view reads the most recent 64 KiB. **Show in Finder** reveals the current log, its rotated predecessor and runtime diagnostics.
5. Select **Terminal** to open an interactive `/bin/sh` in Terminal.app. Try `uname -r` or `ls /usr/share/nginx/html`. Exit the shell with `exit`. The server keeps running.

**Stop** releases the guest's memory and retains its disk. Choose **… → Edit** while stopped to change settings. **Restart** reuses the disk. **Duplicate Settings** starts with a separate disk and omits environment values, mounts and host ports. **Delete** removes the selected disk and logs permanently. Files in Mac folders survive deletion, including changes the guest made to writable mounts.

## Run an Intel container

Choose **Containers → New… → Use preset → Linux shell**. Select **AMD64 (Intel)** and click **Create & Start**. Open **Terminal** and run `uname -m` and `cat /etc/apk/arch`. Both should print `x86_64` in this Alpine image.

| Architecture | How Kiln chooses the image |
| --- | --- |
| Automatic | For a pull, check the registry and prefer Linux ARM64, falling back to Linux AMD64. For a new container, use downloaded variants first, preferring ARM64 when both are present. |
| ARM64 | Require the native Linux ARM64 variant. |
| AMD64 (Intel) | Require the Linux x86-64 variant. Translate its programs with Rosetta. |

Each container boots an ARM64 kernel. For Intel workloads the app mounts Rosetta and registers a Linux binary handler before launching the image's process. Some Intel binaries and CPU instructions may be incompatible. Translation costs extra CPU time. For a complete x86-64 operating system, use **New VM → Emulate**.

Rosetta must be available on the host Mac to start an Intel container. When it is missing, choose **Install Rosetta…** and review the macOS prompt. Downloading images alone does not install Rosetta. Search for `Intel`, `Rosetta` or `ARM64` in the sidebar to find matching workloads or downloaded images.

After the first start the badge reflects the disk's architecture. A disk keeps that architecture through restarts and tag changes. To try both variants, use **Duplicate Settings…**, choose the other architecture and give the new container its own port. The registry service always uses native ARM64.

## Choose an image

Open **Containers → Images**. Enter a repository like `alpine` and click **Browse Tags**. Filter by version, select a tag and click **Pull Image**. You can also paste a complete public OCI reference. Select the architecture before pulling. The same tag can have separate ARM64 and AMD64 rows. **Run…** carries the selected row’s architecture into the editor. A registry can list tags for unsupported platforms. The registry must allow anonymous access.

**Run…** opens a configuration sheet. An empty command uses the image's entry point and default arguments. An override replaces both. For shell syntax, specify the shell explicitly, for example `/bin/sh -c "echo ready && sleep infinity"`. Minimal images may lack a shell. Environment values are saved in plain text in the app's private directory. Use **Secrets → Attach** to deliver a [Keychain credential](studio-secrets.md) at launch. Duplicate Settings omits secret bindings.

Pulling an updated tag affects new containers. Existing disks retain their own image references even when a public tag is removed from the catalog. Removing the last reference lets the engine reclaim unused layers.

## Ports, sharing and lifetime

- Each TCP forward defaults to **This Mac only** at `127.0.0.1`. Choose **Local network** or a specific Mac interface for a port to [share it with another device](network-ports.md). The guest service should listen on its network interface. Shared ports remain active while the container runs, including after you quit Kiln. Turn networking off to run offline. A missing image still needs a host-side download.
- Each running workload has its own lightweight Linux VM. Memory settings apply to the workload, plus 128 MiB of guest overhead. The writable EXT4 disk is sparse with a 4 GiB capacity. Use a dedicated Mac folder for larger project files.
- Shared directories use VirtioFS. Grant write access only to a folder the image should be able to change. Keep database state on EXT4. For example, Redis may fail with an ownership error if you mount a Mac folder over `/data`.
- Closing the library leaves running workloads available. Reopen **Containers** to stop them. They do not automatically start after a reboot. The managed registry has a separate quit preference.
- Files live in `~/Library/Application Support/Tart Library/Containers`. Use **Show in Finder** to inspect a workload. Avoid editing its disk or settings while the helper is running.

## One registry for two kinds of image

Select **Image Library → Start** to run Distribution 3.1.4 with a private socket and the app's loopback relay on port 5001. The first start pulls the Distribution image. Tart VM manifests appear in **Image Library**. Container manifests and indexes from the registry appear in **Containers → Images**. Refresh after publishing from an external tool. The container catalog can pull from `localhost:5001` over HTTP. Other registries use HTTPS.

The registry reuses `~/TartRegistry/data`. Stop any older registry using that folder or port before the first start. Never run two writers on it. The app does not remove existing Docker or Apple container installations. When a different process owns the registry socket, the app leaves it alone.

## Build and runtime sources

The macOS 13 library target launches a separate signed executable built for macOS 26. [TartContainers](../ContainerEngine/Package.swift) links [Apple Containerization 0.60.0](https://github.com/apple/containerization/tree/0.60.0) directly. Only this helper gets the virtualization entitlement. Each workload has a separate helper process. A lock protects its disk and a second lock serializes changes to the image store.

[The resource script](../scripts/container-resources.sh) checks SHA-256 hashes before packaging the following runtime files.

| Component | Source | In the app |
| --- | --- | --- |
| Linux 6.18.56 ARM64 | [Kata Containers 4.3.1](https://github.com/kata-containers/kata-containers/releases/tag/4.3.1), production `vmlinux-6.18.56-208` | 18 MiB |
| Apple vminit | [Containerization vminitd](https://github.com/apple/containerization/tree/0.60.0/vminitd), ARM64 layer from `ghcr.io/apple/containerization/vminit:0.60.0` | 61 MiB compressed |

The first build downloads the larger Kata release archive and extracts just the kernel. Later builds reuse the two verified files in `~/Library/Caches/TartLibrary/Runtime` or `$TART_RUNTIME_CACHE`. On first launch of a workload the helper expands the init layer into a shared read-only filesystem. The helper uses the [resolved Swift dependencies](../ContainerEngine/Package.resolved). For redistribution, review the [Linux source and licensing](https://www.kernel.org/), [Kata kernel build inputs](https://github.com/kata-containers/kata-containers/tree/4.3.1/tools/packaging/kernel), [Apple license](https://github.com/apple/containerization/blob/0.60.0/LICENSE) and dependency notices. The [local signing process](../README.md#signing-local-builds) preserves the virtualization entitlement on the container helper.

## Test with disposable data

Build the app before the live tests. The Intel probe requires Rosetta on the host. The tests use public images, loopback ports 5001 and 18327, and a dedicated directory outside your real registry. Stop any service occupying those ports first. Ordinary `swift test` skips the live tests.

```sh
test_root="$(mktemp -d /private/tmp/tart-live.XXXXXX)"
TART_TEST_CONTAINERS=1 TART_CONTAINER_HOME="$test_root" \
  TART_CONTAINER_HELPER="$PWD/dist/Kiln.app/Contents/MacOS/TartContainers" \
  swift test --filter ContainerTests
```

To test LAN access on a trusted network, add `KILN_TEST_LAN=1` to the environment above and select `--filter ContainerTests.testLiveNetworkAccess`. This briefly publishes two ports serving a fixed response from a Python container. A second container checks those ports and verifies that a third, private port stays local. macOS may ask to allow incoming connections for TartContainers.

The tests stop their workloads and leave the disposable image store and registry at `$test_root` for inspection. Remove that test directory when finished.

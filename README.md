# Tart Library

A native macOS library for [Tart](https://tart.run/) VMs, with a two-column library informed by [UTM's VM library](https://docs.getutm.app/basics/basics/).

## Open the app

Tart must be installed on this Mac. Build the app with:

```sh
./scripts/build-app.sh
open "dist/Tart Library.app"
```

The app discovers Tart at `/opt/homebrew/bin/tart` or `/usr/local/bin/tart`. Set `TART_BINARY` to an absolute path to use another installation. Its VM library is Tart's own; the app does not copy VM disks. App-only settings are stored in `~/Library/Application Support/Tart Library/library.json`.

## What it does

- Browse local VMs, running VMs, clones, and OCI images. A cached tag, cached digest, and published tag for one manifest appear as **one image** with their status and references. VM details separate guest disk capacity from allocated host storage.
- Use **New VM** to install macOS from an IPSW, install ARM Linux from an ISO, clone a local VM, or clone an OCI image. The source, resources, optional shared folder, and final review are in one flow. Linux installer media stays attached read only until you eject it in **Devices**.
- Choose **Standalone** (a separate `disk.img`) or **Stacked** (an immutable OCI base with a writable overlay). Tart requires macOS 27 or later and a macOS OCI image for stacked cloning. For a stopped local macOS source, Tart Library verifies whether an existing cached/published image matches before it publishes another base, pins the digest, and creates the clone. Other HTTP registries have a **Registry uses plain HTTP** option. The local base name and OCI digest are recorded. Existing macOS VMs with matching configuration can be identified as likely clones; confirm or change the relationship in Overview.
- Run, stop, suspend when launched with suspendable mode, rename, delete, import, export, and edit VM settings. Settings cover compute, display, storage, network, sharing, removable media, and boot flags. Save a display name, purpose, and notes without changing the Tart CLI name. New macOS 27 VMs can create their administrator account during setup, with the login saved in Keychain. First boot provisioning is also available from the More menu for compatible macOS guests; the password is passed only for that launch and hidden from Activity.
- Publish a local VM to the registry from its detail view. The default destination is `localhost:5001/<vm-name>:base`; the image appears under **Images**. Pull an image into the Tart cache, inspect cache storage, prune caches, and log out of a registry from **Image tools**. Activity shows the current stage and live Tart output, plus progress percentages when Tart emits them.
- Save multiple host folders per VM with read-only options. They are passed as `--dir` arguments on the next run from this app. Tart does not store them in its VM configuration.
- Use **Tart commands** for every installed CLI subcommand and option, including registry operations, networking, disk attachments, guest commands, and cache pruning. This field tokenizes arguments but never invokes a shell. Registry login has a separate password form that sends the secret through standard input.

Tart's CLI is the source of truth. Command output and errors are shown in Activity. Interactive terminal features, including `tart exec -i`, are best run in Terminal; the command view closes stdin after the provided arguments. A running VM opens Tart's own display window.

## Library navigation

Select a VM once to inspect it. Local clones stay indented beneath their base;
**Likely clone** marks inferred ancestry. Use **Start VM** for a stopped VM and
**Open desktop** for a running VM. **More** contains connection options, guest
login, publishing, and file actions. Stop requests confirmation; clone, rename,
export, and delete require a stopped VM.

Configuration pages are directly accessible: **General**, **Hardware**,
**Storage**, **Network**, **Devices**, and **Sharing**. Saved network, device,
and folder changes apply on the next launch. The current operation remains
visible in the bottom activity strip.

The window opens at a comfortable 1280 × 820 size. The detail column stays centered
on large displays; settings categories wrap onto a second row in compact windows.
Overview shows processors, memory, and guest disk capacity first. Hardware provides
CPU controls, memory presets in GB, display presets, and inline validation before
you save. Shared-folder access instructions are expandable to keep the form clear.

The VM list and each VM's running state are read straight from Tart's VM folder,
so they appear at launch and follow starts and stops within about two seconds
while the window is on screen. Tart's own listing, which supplies cached images
and ASIF disk capacity, runs after actions, on Command-R, when the VM folder
changes, and about once a minute. Nothing is polled while the app is hidden.

Use Command-N for a new VM, Command-Shift-I to import, Command-F to search,
and Command-R to refresh. See the [October interface review](docs/design/2026-10-07-library-redesign.md)
for the design decisions and reference products.

## Native macOS controls (0.4.0)

- Start/Open Desktop, connection options, Clone, and More live in the window toolbar.
- The category bar uses native Liquid Glass on macOS 26+, with an opaque fallback
  for Reduce Transparency and conventional controls on older systems.
- macOS and Linux have distinct artwork. Clone families can be collapsed; searching
  expands matching results. Inferred origins remain labeled as likely clones.
- Settings use grouped forms with explicit Save and Revert. Unsaved drafts survive
  refreshes and page/VM changes during the app session; quitting discards drafts.
  Network and Devices save independently. Launch settings apply on the next start.
- Drop a `.tvm` file on the library to review its import name. Drop a folder on
  Sharing to prepare it, then explicitly save. Shared-folder mounts change on the
  next launch; files inside an existing mounted folder remain live.
- Use ⌘1–⌘7 for detail pages, ⌘S to save the current form, ⌘F to search, ⌘R to
  refresh, ⌘N for a new VM, and ⇧⌘I to import. Native list selection supports arrows.
- A layered Icon Composer pastry icon follows system appearance. State transitions
  respect Reduce Motion; saves and operations give inline completion feedback.

## Local OCI registry for stacked clones

Tart Library has Start/Stop controls in **Images** for the official Distribution registry under [Apple container](https://github.com/apple/container). Docker is not required. Install Apple's separate `container` CLI (`brew install container`) and its kernel (`container system start --enable-kernel-install`) once. The app then creates and manages the `tart-registry` container. Images live in `~/TartRegistry/data` outside the container. Port 5001 is used because this Mac already has a listener on port 5000.

On this macOS 27 build, Apple container's TCP port publishing resets connections. Tart Library instead connects through Apple container's published Unix socket at `~/TartRegistry/registry.sock` and forwards it to `127.0.0.1:5001`. The socket sits inside the private `~/TartRegistry` directory. By default, quitting Tart Library stops the container and leaves images on disk. **Keep registry available after quitting** installs a user LaunchAgent for the bundled loopback relay and leaves the container running so other local Tart processes can pull. The [registry strategy and native fallback spec](docs/builtin-registry.md) explains the longer term native server option.

To publish a new revision of the macOS base and create a stacked test VM, use Tart rather than `docker push`. Small chunks and one transfer completed successfully here after the default monolithic push stalled. `--populate-cache` lets Tart reuse the image for the clone:

```sh
tart push --insecure --concurrency 1 --chunk-size 4 --populate-cache tanzu-brand-golden-gate-base localhost:5001/golden-gate:base
tart clone --stacked --insecure localhost:5001/golden-gate:base test-vm
```

In the app, choose **Clone** on a stopped local macOS VM and select **Stacked**; the app handles publication and the OCI reference. Its forwarding endpoint binds to loopback only. The old [Docker Compose file](registry.compose.yaml) remains as a recovery option; its container is stopped and is not required by the app. Do not run both at once because they use the same port and storage directory.

## Development

Use Xcode 26 or later to build the native glass controls and layered icon. The app
retains a macOS 13 deployment target with availability fallbacks.

```sh
SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/tart-library-module-cache \
CLANG_MODULE_CACHE_PATH=/private/tmp/tart-library-module-cache \
swift test --disable-sandbox --scratch-path .build
```

The `--disable-sandbox` flag is needed when building inside a sandboxed Codex session. Normal local SwiftPM installations can omit it.

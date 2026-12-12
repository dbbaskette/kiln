<h1 align="center">
  <img src="docs/images/tart-library.svg" alt="Tart Library — Virtual machines for Apple silicon" width="100%">
</h1>

<p align="center">
  <strong>Start a Mac. Clone a test lab. Boot an Intel PC.</strong><br>
  One native macOS app for your <a href="https://tart.run/">Tart</a> VMs and <a href="https://www.qemu.org/">QEMU</a> PCs.
</p>

<p align="center">
  <a href="#quick-start"><strong>Quick start</strong></a> &nbsp;·&nbsp;
  <a href="#pick-your-machine">Choose a VM</a> &nbsp;·&nbsp;
  <a href="#try-a-clean-build">Clone a base</a> &nbsp;·&nbsp;
  <a href="docs/workspace.md">User guide</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/gallery-dark.png">
  <img src="docs/images/gallery-light.png" alt="Tart Library gallery with six sample machines, two running guests, resource totals and clones grouped beneath their bases" width="100%">
</picture>

Already using Tart? **Your machines are already here.** Open the library and see which VMs are running, how much memory they have, and which base each clone came from. Start a VM in Terminal and watch it appear in **Running**. Click **Connect** to get back to its desktop.

## Quick start

Use an Apple silicon Mac with Xcode 26 or later. From the repository root, install [Tart](https://tart.run/quick-start/) if you need it, then build and open the app.

```sh
brew install openai/tools/tart
./scripts/build-app.sh
open "dist/Tart Library.app"
```

Press <kbd>⌘</kbd> <kbd>N</kbd> for **New VM**, or choose a machine from **Local VMs**. Tart Library reads your existing Tart disks in place. QEMU and the local registry are optional.

## Pick your machine

<p align="center">
  <img src="docs/images/virtualize.png" width="49%" alt="Virtualize offers macOS, ARM Linux, a local clone or an OCI image">
  <img src="docs/images/emulate.png" width="49%" alt="Emulate offers Linux, Windows and other x86-64 PC installers">
</p>

| What you want to run | Choose in **New VM** | Bring |
| --- | --- | --- |
| 🍎 macOS or Linux at native ARM speed | **Virtualize** and clear **Enable Intel apps** | A macOS IPSW or ARM64 Linux ISO |
| 🧩 An Intel app inside an ARM guest | **Virtualize** and leave **Enable Intel apps** on | The same ARM installer |
| 💿 An entire Intel operating system | **Emulate** and drop in your ISO | An x86-64 installer and `brew install qemu` |

**Need just one Intel app?** Keep the ARM guest and check **Overview** for Rosetta status. On Linux, the guest agent can register translation at startup with administrator access. In macOS, the app checks for Rosetta and guides you through installation inside the guest. [See setup and limitations](docs/workspace.md#choosing-an-execution-mode).

**Need the whole PC?** QEMU emulates the processor, so expect longer boot times. Choose UEFI or legacy BIOS, allocate a disk that grows as you use it, and eject the ISO after installation. We [booted Alpine Linux](docs/images/alpine-boot.png) this way. Windows installers must work without TPM or Secure Boot. Windows installation hasn't been verified.

## Try a clean build

<p align="center">
  <img src="docs/images/clone.png" width="49%" alt="Clone VM with a choice between a standalone copy and a stacked clone">
  <img src="docs/images/artwork.png" width="44%" alt="Artwork picker with twelve original landscapes and a custom pastry image">
</p>

Imagine you need to test an installer on a clean Mac. Keep a **Golden Gate** base ready, then give each experiment its own machine.

1. **Clone the stopped base.** Choose **Standalone** for an independent disk. On macOS 27 or later, choose **Stacked** for a writable overlay backed by an immutable macOS OCI image. Tart Library can publish the local base and pin its digest for you.
2. **Make the clone easy to spot.** Name it `Golden Gate QA`, pick one of 12 landscapes or drop in your own artwork. The sidebar nests it under its base. **Likely clone** marks an inferred relationship you can confirm in Overview.
3. **Bring in your build.** Choose **Send File** for a running Tart VM with the guest agent. For a project folder, drag it into **Sharing**, choose read-only or writable access, save, and start the VM. Files stay live once mounted.
4. **Run the test and throw away the clone.** Shut down inside the guest, then delete the clone. Your base is ready for the next run. Keep any OCI image that still backs other clones.

> [!TIP]
> A clone inherits the contents of the base disk, including signed-in sessions. For repeatable tests, start with a base that has no personal accounts. Changes to writable shared folders persist on your Mac even after you delete a VM.

## A few Mac touches

- **Find the right desktop.** Star favorites, switch between Gallery and List, or search for a name, note, clone source, `ARM64`, `Intel` or `QEMU`. The header totals CPU and memory across all running VMs.
- **Skip repetitive setup.** Choose a Light, Developer or Build preset. On compatible macOS 27 installations, create the first administrator and save its login in Keychain. [Guest login, clipboard, SSH and Screen Sharing](docs/connections-and-guest-login.md)
- **Tune a Tart VM.** Adjust display, CPU, memory, networking, disks and boot options. Save or revert changes by section. The app keeps unfinished drafts while you switch machines during a session.
- **Keep the CLI close.** Open **Tart commands** for advanced options. Watch output and progress in Activity. Drop a `.tvm` onto the library to review an import.

| Shortcut | Action | Shortcut | Action |
| --- | --- | --- | --- |
| ⌘ N | New VM | ⇧ ⌘ I | Import a VM |
| ⌘ F | Search | ⌘ R | Refresh |
| ⌘ 0 | Switch library and detail views | ⌘ 1–7 | Jump to a Tart detail page |

## Under the hood

<details>
<summary><strong>Run a local OCI registry for stacked clones</strong></summary>

Install [Apple container](https://github.com/apple/container) and its kernel once. Docker is optional.

```sh
brew install container
container system start --enable-kernel-install
```

Open **Images → Start**. Tart Library manages the Distribution registry in `tart-registry`. Publish a stopped VM from its detail view. **Images** groups cached and published references to the same manifest together. **Image tools** handles pulls, cache inspection, pruning and registry logout.

The relay connects `127.0.0.1:5001` to `~/TartRegistry/registry.sock`. Images stay in `~/TartRegistry/data` when the container stops. Quitting normally stops the registry. **Keep registry available after quitting** installs a user LaunchAgent for the relay and keeps the container running.

For the equivalent CLI workflow, replace `my-mac-base` with your stopped macOS VM name. These HTTP options are for the local loopback registry.

```sh
tart push --insecure --concurrency 1 --chunk-size 4 --populate-cache \
  my-mac-base localhost:5001/golden-gate:base
tart clone --stacked --insecure localhost:5001/golden-gate:base test-vm
```

The [Docker Compose fallback](registry.compose.yaml) shares the same port and data directory. Run only one registry at a time. [Registry design and native fallback](docs/builtin-registry.md)

</details>

<details>
<summary><strong>Find disks, settings and command options</strong></summary>

| Item | Location |
| --- | --- |
| Tart executable | `/opt/homebrew/bin/tart` or `/usr/local/bin/tart`. Override with an absolute `TART_BINARY` path. |
| Tart VMs | `~/.tart/vms` or `$TART_HOME/vms` |
| Emulated PCs | `~/Library/Application Support/Tart Library/Emulated` or `$TART_HOME/Emulated` |
| Preferences and custom artwork | `library.json` and `Artwork/` inside `~/Library/Application Support/Tart Library/` |

**Show in Finder** reveals the selected machine. QEMU PCs have separate QCOW2 disks. Deleting a PC moves its folder to the Trash and leaves the installer in place. Cloning, OCI publishing, folder sharing and guest-agent actions belong to Tart VMs.

The app reads Tart's VM folder while visible and refreshes cached images and disk capacity separately. Shared folders are passed as `--dir` arguments on the next launch from the app. **Tart commands** parses arguments without starting a shell. Use the separate registry login form for passwords and Terminal for interactive commands such as `tart exec -i`.

</details>

<details>
<summary><strong>Build, test and refresh screenshots</strong></summary>

The Swift package targets macOS 13 and later. The app build uses Xcode 26 or later for native Liquid Glass controls and the layered [Icon Composer artwork](Resources/ARTWORK.md). Older systems use standard controls.

```sh
swift test
```

In a sandboxed development session, use a writable module cache if needed.

```sh
SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/tart-library-module-cache \
CLANG_MODULE_CACHE_PATH=/private/tmp/tart-library-module-cache \
swift test --disable-sandbox --scratch-path .build
```

The screenshots use sample data. Build the app first so the previews pick up its version and icon. Run the preview test in a graphical session.

```sh
TART_GALLERY_RENDER="$TMPDIR/gallery.png" swift test --filter GalleryPreviewTests
```

[Verification options](docs/workspace.md#verification) · [Interface design notes](docs/design/2026-10-07-library-redesign.md)

</details>

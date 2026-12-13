<h1 align="center">
  <img src="docs/images/tart-library.svg" alt="Tart Library — VMs and containers for Apple silicon" width="100%">
</h1>

<p align="center">
  <strong>Test your changes before you push. Run a clean Mac, an Intel Linux tool and a local database from one window.</strong><br>
  A native workspace for local CI, Tart virtual machines, Linux containers and QEMU PCs.
</p>

<p align="center">
  <a href="#get-started">Get started</a> &nbsp; · &nbsp;
  <a href="#agent-workspaces">Agent workspaces</a> &nbsp; · &nbsp;
  <a href="#test-before-you-push">Local CI</a> &nbsp; · &nbsp;
  <a href="#run-a-container">Containers</a> &nbsp; · &nbsp;
  <a href="#choose-a-virtual-machine">Virtual machines</a> &nbsp; · &nbsp;
  <a href="#clone-a-test-machine">Clones</a> &nbsp; · &nbsp;
  <a href="docs/workspace.md">User guide</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/gallery-dark.png">
  <img src="docs/images/gallery-light.png" alt="Tart Library showing running machines, clone families and resource totals" width="100%">
</picture>

**New in 0.10** · Give Codex or Claude Code a clean Mac or Linux workspace. Keep editing on your Mac while a disposable guest checks your changes, or try an isolated fix and review the patch before it touches your checkout.

Run ARM64 and Intel AMD64 Linux containers side by side. Browse OCI tags, open a shell, watch live logs and share a project folder. The app bundles [Apple Containerization](https://github.com/apple/containerization), a Linux kernel and the guest init system. Docker Desktop and Apple's separate `container` CLI are optional.

Already using [Tart](https://tart.run/)? Your VMs appear in **Local VMs**. Select **Running** to find a VM started from Terminal, then **Connect** to return to its desktop.

## Get started

For the full app, use an Apple silicon Mac with macOS 26 or later and Xcode 26 or later. From the repository root, run the following commands. Skip the Homebrew step if Tart is already installed.

```sh
brew install openai/tools/tart
./scripts/build-app.sh
open "dist/Tart Library.app"
```

The first build downloads the Swift dependencies and [verified runtime files](docs/containers.md#build-and-runtime-sources). Later builds reuse the cached kernel and init layer. The VM interface targets macOS 13 and later. Containers and the managed registry require macOS 26 or later.

## Agent workspaces

<img src="docs/images/agent-workspaces.png" width="100%" alt="Tart Library Agent workspaces with Codex, Hybrid editing and Full CI selected">

**Start with Hybrid.** Open **Local CI → Add Project**, select a trusted Git folder and save its checks. Choose **New task** or **Agent workspaces**, pick **Codex** or **Claude Code**, and describe your change. Your official CLI stays on the Mac. Follow the task in run history, open results or cancel from the same window.

| Mode | Where edits happen | What runs |
| --- | --- | --- |
| 💻 **Local** | Your checkout | The CLI’s host tools, subject to its permissions |
| 🌉 **Hybrid** · default | Your checkout through scoped file tools | Your saved checks on a disposable copy after editing. Full CI is preselected. |
| 🛡️ **Isolated** | A disposable Mac or Linux guest | Shell commands and tests inside that guest. Review the returned patch before applying it. |

**Already in Claude Code or Codex?** Install the matching skill under **Agent workspaces**, then open a new chat from the project root.

- Claude Code · `/tart-library Use Hybrid. Edit locally and run Full CI in Tart Library.`
- Codex · `$tart-library Use Hybrid. Edit locally and run Full CI in Tart Library.`

Skills guide your existing chat. Launch from Tart Library for a new task with restricted project tools. Sign in on your Mac using `codex login` or `claude auth login`. Provider usage limits apply. Review the [workspace guide](docs/agent-workspaces.md) for tool access, environment requirements and patch handling.

## Test before you push

<img src="docs/images/local-ci.png" width="100%" alt="Tart Library Local CI showing a four-step pipeline, test logs and verified cleanup">

Choose **Local CI → Add Project**, select a trusted Git checkout, review the detected checks and save. The app includes your uncommitted changes. You can work locally with GitHub monitoring switched off.

| Choose | What happens |
| --- | --- |
| ⚡ **Quick Test** | Run the fast checks. Reuse dependency caches and get a fresh guest disk. |
| 🧪 **Full CI** | Add integration and OS checks. Start disposable databases, run a Linux client or verify an installer on a clean Mac. |
| 📦 **Release Test** | Run explicit packaging checks and collect their output. Publishing stays separate. |
| 🛡️ **Scan** | Check the working files with Trivy. Choose Off, Report or Block for automatic scanning in Full CI and Release Test. |

**One plan, two ways to run it.** Choose **Agent workspaces** to install the bundled Codex or Claude Code skill. Or use the CLI from a registered project folder.

```sh
ci="/Applications/Tart Library.app/Contents/Resources/CI/tart_ci.py"
"$ci" plan "$PWD" full
"$ci" run "$PWD" quick
"$ci" latest "$PWD"
```

Keep the results and discard the test machines. The **Results** button opens logs and artifacts in Finder. For GitHub Actions, the optional **GitHub runner** panel manages a separate on-demand service for explicitly approved repositories. Idle monitoring needs zero service-owned VMs.

[Build a pipeline](docs/local-ci.md) · [See this repository’s example](.tart-ci.yml) · [Configure GitHub workers](docs/runner.md) · [Read the assistant skill](skills/tart-library/SKILL.md)

> [!NOTE]
> Local CI uses Xcode’s Python 3 and system Ruby for YAML. Mac checks also need a stopped, clean base, Tart Guest Agent, Node.js and the shared macos-test-suite runner. Linux checks use the bundled engine. Screenshots use sample data.

## Run a container

<img src="docs/images/containers.png" width="100%" alt="Running Nginx container with an AMD64 Rosetta badge, a forwarded port, read-only project mount and live request log">

Choose **Containers → New… → Use preset**. Set a name, review the settings and click **Create & Start**. The first start downloads any missing image.

| Try | What to do next |
| --- | --- |
| 🌐 Web server | Click **Open in Browser** to see Nginx at `http://127.0.0.1:8080`. To preview your site, mount its folder at `/usr/share/nginx/html` before starting. |
| 🐚 Linux shell | Choose **AMD64 (Intel)**, open **Terminal** and run `uname -m`. Alpine should print `x86_64`. |
| 🔴 Redis | Connect your Mac app to `127.0.0.1:6379`. Keep database files on the persistent Linux disk. |
| 📦 Custom image | Enter a public Linux OCI reference, or choose a downloaded image. Configure the command, environment, ports and folders. |

<p align="center">
  <img src="docs/images/container-catalog.png" width="61%" alt="Image catalog with ARM64 and AMD64 copies of the same Nginx tag">
  <img src="docs/images/container-editor.png" width="37%" alt="Container editor with AMD64 selected for an Alpine shell">
</p>

### Which architecture should I choose?

- **Automatic** prefers downloaded variants on first start. When choosing between both architectures, it picks native ARM64. An Intel-only image uses Rosetta.
- **ARM64** requires an Apple silicon compatible Linux image.
- **AMD64 (Intel)** runs x86-64 Linux programs through Rosetta on an ARM64 kernel. Choose this to test Intel builds. Translation can be slower and some programs may be incompatible.

Use **Containers → Images** to browse tags and pull either architecture. Both copies can coexist. **Run…** selects the matching architecture. **Duplicate Settings…** creates a separate disk so you can try the other one. [Architecture and Rosetta setup](docs/containers.md#run-an-intel-container)

> [!TIP]
> **Stop** releases memory and keeps your disk. Running containers stay available after you quit the app. Shared folders default to read-only. Changes to writable Mac folders survive container deletion.

The current release supports anonymous registry access and TCP forwarding on Mac loopback. Interactive terminals use Terminal.app and require `/bin/sh` in the image. [Ports, mounts, storage and logs](docs/containers.md)

## Choose a virtual machine

<p align="center">
  <img src="docs/images/virtualize.png" width="49%" alt="Virtualize a Mac or ARM Linux guest, clone a base or use an OCI image">
  <img src="docs/images/emulate.png" width="49%" alt="Emulate a complete x86-64 PC from an installer">
</p>

| Goal | Choose in **New VM** | What you need |
| --- | --- | --- |
| 🍎 A macOS or ARM Linux desktop | **Virtualize** | A macOS IPSW or ARM64 Linux ISO |
| 🧩 Intel apps in an ARM guest | **Virtualize → Enable Intel apps** | A compatible guest and Rosetta setup |
| 💿 An entire x86-64 PC | **Emulate** | An x86-64 ISO and `brew install qemu` |

Rosetta translates applications. [QEMU](https://www.qemu.org/) emulates a complete PC, including the processor. Expect slower boot times. [Alpine Linux booted successfully](docs/images/alpine-boot.png). Windows installation is unverified, and the emulated PC lacks TPM and Secure Boot. [Choosing an execution mode](docs/workspace.md#choosing-an-execution-mode)

## Clone a test machine

<p align="center">
  <img src="docs/images/clone.png" width="49%" alt="Clone sheet with standalone and stacked disk options">
  <img src="docs/images/artwork.png" width="44%" alt="Artwork picker with built-in landscapes and a custom image">
</p>

1. **Clone a stopped base.** Choose **Standalone** for an independent disk. On macOS 27 or later, **Stacked** creates a writable overlay backed by an immutable macOS OCI image. Tart Library can publish the base and pin its digest.
2. **Make it recognizable.** Pick a landscape or drop in your own artwork. The sidebar groups clones under their base. Confirm inferred relationships marked **Likely clone** in Overview.
3. **Bring in your build.** Use **Send File** with the Tart Guest Agent, or add a folder under **Sharing** and start the VM. [Guest login, clipboard and connections](docs/connections-and-guest-login.md)
4. **Clean up.** Shut down the test guest and delete its clone. Keep the images backing your remaining stacked clones.

Clones inherit signed-in sessions. For repeatable tests, use a base without personal accounts.

## Reference

<details>
<summary><strong>Local OCI registry</strong></summary>

Choose **VM Images → Start** to launch Distribution 3.1.4 with the bundled engine. The registry uses `127.0.0.1:5001` and keeps data in `~/TartRegistry/data`. Stop any older registry using that folder or port first.

Published VM bases appear in **VM Images**. Linux container images appear in **Containers → Images**. The registry stops when you quit unless you select **Keep registry available after quitting**, which installs a user LaunchAgent for its relay.

[Registry setup and migration](docs/containers.md#one-registry-for-two-kinds-of-image) · [Design history](docs/builtin-registry.md) · [Optional Compose fallback](registry.compose.yaml)

</details>

<details>
<summary><strong>Keyboard shortcuts and files</strong></summary>

| Shortcut | Action |
| --- | --- |
| ⌘ N | Create a container in Containers, or a VM elsewhere |
| ⇧ ⌘ I | Import a VM |
| ⌘ F / ⌘ R | Search / refresh |
| ⌘ 0 | Switch between the library and details |
| ⌘ 1–7 | Jump to a Tart detail page |

Tart disks live under `~/.tart/vms` or `$TART_HOME/vms`. Preferences, artwork, container storage and emulated PCs live under `~/Library/Application Support/Tart Library/` by default. **Show in Finder** opens the relevant folder. Use an absolute `TART_BINARY` path to override the Tart executable.

</details>

<details>
<summary><strong>Tests and development</strong></summary>

Run `swift test` for the app suite. The release build also compiles the pinned [container helper](ContainerEngine/Package.swift) and verifies the signed bundle. Use [disposable container integration tests](docs/containers.md#test-with-disposable-data) for real image pulls, Intel translation, storage, networking and registry checks.

The screenshots use sample data. Build the app first, then render them from a graphical session.

```sh
TART_GALLERY_RENDER="$TMPDIR/gallery.png" swift test --filter GalleryPreviewTests
```

[Verification options](docs/workspace.md#verification) · [Artwork](Resources/ARTWORK.md) · [Design notes](docs/design/2026-10-07-library-redesign.md)

</details>

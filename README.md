<h1 align="center">
  <img src="docs/images/tart-library.svg" alt="Tart Library — VMs and containers for Apple silicon" width="100%">
</h1>

<p align="center">
  <strong>Give your code a clean Mac to break.</strong><br>
  Try a fix from Claude Code or Codex, test it in disposable guests, and review the result before you push.
</p>

<p align="center">
  <a href="#get-started">Get started</a> &nbsp; · &nbsp;
  <a href="#agent-workspaces">Claude Code &amp; Codex</a> &nbsp; · &nbsp;
  <a href="#test-before-you-push">Local CI</a> &nbsp; · &nbsp;
  <a href="#run-a-container">Containers</a> &nbsp; · &nbsp;
  <a href="#choose-a-virtual-machine">Virtual machines</a> &nbsp; · &nbsp;
  <a href="#reference">Reference</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/gallery-dark.png">
  <img src="docs/images/gallery-light.png" alt="The VM gallery groups a QA clone under its macOS base and shows two running desktops with Connect buttons" width="100%">
</picture>

**Tart Library** is a native Mac app for [Tart](https://tart.run/) virtual machines, Linux containers and local CI. Test an installer on a fresh copy of macOS, run an Intel Linux tool alongside a Redis server, or reconnect to a desktop you started from Terminal.

**New in 0.11.0** · [Start a workspace from chat](#agent-workspaces). Pick where your assistant edits, get a run ID back in the conversation, and follow the checks with Tart Library closed.

## Get started

For the full app, use an **Apple silicon Mac with macOS 26+ and Xcode 26+**. Build from the repository root. Skip the first line if you already have Tart.

```sh
brew install openai/tools/tart
./scripts/build-app.sh
open dist
```

Drag **Tart Library.app** into **Applications** and open it there. Connect your assistants after moving the app so their shortcuts point to the installed copy. The first build downloads Swift dependencies and [verifies the Linux kernel and guest runtime](docs/containers.md#build-and-runtime-sources).

| Try this first | Where to go |
| --- | --- |
| 🖥️ Connect to an existing desktop | **Running → Connect**. Tart Library finds VMs started outside the app. |
| 🌐 Preview a folder of HTML | **Containers → New… → Use preset → Web server**. [Mount the folder and open your site](#run-a-container). |
| 🧪 Test uncommitted changes | **Local CI → Add Project**. Review the commands, save, then choose **Quick Test**. |
| ✨ Ask for a fix in chat | **Local CI → Agent workspaces**. Connect your client once, then [try a command](#agent-workspaces). |

The VM interface targets macOS 13+. Containers and the managed registry require macOS 26+. You can use the library and run local CI without a coding assistant or a GitHub runner.

## Agent workspaces

Suppose your importer crashes on an empty file. You want the fix in your checkout and a clean environment for the tests. Open a chat in the project and send **one** of these commands.

**Claude Code**

```text
/tart-hybrid Fix the crash when importing an empty CSV. Add a regression test.
```

**Codex**

```text
$tart-hybrid Fix the crash when importing an empty CSV. Add a regression test.
```

**Look for a run ID.** The shortcut asks your assistant to preview the saved checks and start a separate worker through Tart Library’s local MCP server. The run ID confirms the launch. An ordinary bug report alone leaves the choice of tools to the assistant.

| Mode | Claude Code | Codex | What changes on your Mac |
| --- | --- | --- | --- |
| 🌗 **Hybrid** · default | `/tart-hybrid` | `$tart-hybrid` | The worker edits your checkout through scoped file tools. Full CI then tests a snapshot. Edits remain if checks fail. |
| 🧊 **Isolated** | `/tart-isolated` | `$tart-isolated` | The worker edits a guest copy. Ask it to run tests explicitly. Review the patch before applying it. |
| 💻 **Local** | `/tart-local` | `$tart-local` | The worker uses its normal CLI tools in your checkout. You choose when to run checks. |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/agent-workspaces-dark.png">
  <img src="docs/images/agent-workspaces.png" width="100%" alt="Agent workspaces shows copyable commands, client sign-in status and an isolated task ready for review">
</picture>

### Connect once

1. Sign in to your preferred CLI on the Mac with `claude auth login` or `codex login`.
2. In **Local CI → Agent workspaces**, select the client and choose **Connect**. This installs personal skills and registers the local server. [Terminal setup](docs/agent-workspaces.md#set-up-once) works too.
3. Start a fresh chat in a trusted Git checkout with at least one commit. On first use, review the proposed checks before approving the project. Include the details in your command because the worker receives the task text only.

Ask your assistant to check or cancel a run by ID, even after reopening the chat in the same client and project. For an isolated change, open **Workspace activity → Review changes** to apply or discard the patch.

> [!NOTE]
> The CLI stays signed in on your Mac. The worker may send prompts, code and tool output to your provider and uses your plan allowance. [How access, checks and cleanup work](docs/agent-workspaces.md)

## Test before you push

Would your tests still pass without that package you installed six months ago? **Local CI** copies your working files, including uncommitted changes and non-ignored new files, into fresh guests. Each step gets its own copy. The run keeps its logs, reports and a fingerprint of the files it tested.

<img src="docs/images/local-ci.png" width="100%" alt="A Full CI run with a Trivy report, ARM64 unit tests, AMD64 Redis integration and a macOS installer check. Cleanup is verified.">

| Choose | What runs |
| --- | --- |
| ⚡ **Quick Test** | Fast checks with optional dependency caches. |
| 🧪 **Full CI** | Quick checks plus integration and OS tests. Bring up temporary PostgreSQL or Redis services as needed. |
| 📦 **Release Test** | Full CI plus explicit packaging steps. Collect the artifacts under **Results**. |
| 🛡️ **Scan** | A standalone Trivy scan of working files. Choose **Off**, **Report** or **Block** for scans during Full CI and Release Test. |

<details>
<summary><strong>Try a two-step pipeline for a Node project</strong></summary>

Save this as <code>.tart-ci.yml</code> in a project with a lockfile, a test script and a build script. Review it when you add the project. For a project you already registered, reimport the configuration from its menu.

```yaml
steps:
  - name: Unit tests
    image: node:22-bookworm
    run: npm ci && npm test
  - name: Intel Linux build
    when: full
    platform: amd64
    image: node:22-bookworm
    run: npm ci && npm run build
```

Quick Test runs the first step on ARM64. Full CI also builds on Linux AMD64 through Rosetta. To preview the saved plan and run a quick check from the project root, use the bundled CLI.

```sh
ci="/Applications/Tart Library.app/Contents/Resources/CI/tart_ci.py"
"$ci" plan "$PWD" full
"$ci" run "$PWD" quick
"$ci" latest "$PWD"
```

</details>

**What you need** · Local CI uses Xcode’s Python 3 and system Ruby for YAML. Linux checks use the bundled engine. Mac checks also require Node.js, the shared `macos-test-suite` runner and a stopped, clean Tart base with the guest agent and any tools your tests need.

**When GitHub should start the job** · The optional [GitHub runner](docs/runner.md) handles approved Actions jobs on demand. It holds zero worker VMs while idle. A local run leaves GitHub’s required checks unchanged.

[Build a pipeline](docs/local-ci.md) · [See this repository’s checks](.tart-ci.yml) · [Configure Trivy](docs/local-ci.md#trivy) · [Read the assistant skill](skills/tart-library/SKILL.md)

## Run a container

Preview a site and watch requests arrive in the same window. Tart Library bundles [Apple Containerization](https://github.com/apple/containerization), a Linux kernel and the guest init system. Docker Desktop and Apple’s separate `container` CLI are optional.

1. Choose **Containers → New… → Use preset → Web server**.
2. Drop in the folder containing `index.html`. Mount it read-only at `/usr/share/nginx/html` and keep the default port mapping.
3. Click **Create & Start**, then **Open in Browser**. Edit the file on your Mac, reload `http://127.0.0.1:8080` and filter **Logs** for `GET`.

<img src="docs/images/containers.png" width="100%" alt="Nginx serving a read-only Mac folder on port 8080, with live request logs and an AMD64 Rosetta badge">

<details>
<summary><strong>Run ARM64 and Intel images side by side</strong></summary>

<p align="center">
  <img src="docs/images/container-catalog.png" width="61%" alt="Image catalog with ARM64 and AMD64 copies of the same Nginx tag">
  <img src="docs/images/container-editor.png" width="37%" alt="Container editor with AMD64 selected for an Alpine shell">
</p>

Browse tags in **Containers → Images**. Pull both variants of a tag and use **Run…** to start the selected one. **Automatic** prefers downloaded variants at first start, choosing ARM64 when both are present. **Duplicate Settings…** gives a second container its own disk.

**AMD64 (Intel)** translates x86-64 Linux programs through Rosetta on an ARM64 kernel. Some programs may be slower or incompatible. Try the Linux shell preset with AMD64 selected, open **Terminal** and run `uname -m`. Alpine should print `x86_64`.

[Architecture and Rosetta setup](docs/containers.md#run-an-intel-container)

</details>

**Stop** releases memory and keeps the disk. Manually started containers keep running when you quit the app. Shared folders default to read-only. Edits to writable Mac folders survive container deletion.

Registry pulls support anonymous access. Forwarded ports use TCP on Mac loopback. Interactive shells use Terminal.app and require `/bin/sh` in the image. [Ports, mounts, storage and logs](docs/containers.md)

## Choose a virtual machine

<p align="center">
  <img src="docs/images/virtualize.png" width="49%" alt="Virtualize a Mac or ARM Linux guest, clone a base or use an OCI image">
  <img src="docs/images/emulate.png" width="49%" alt="Emulate a complete x86-64 PC from an installer">
</p>

| Goal | Choose in **New VM** | What you need |
| --- | --- | --- |
| 🍎 A macOS or ARM Linux desktop | **Virtualize** | A macOS IPSW or ARM64 Linux ISO |
| 🧩 Intel apps in an ARM guest | **Virtualize → Enable Intel apps** | A compatible guest and Rosetta setup |
| 💿 A complete x86-64 PC | **Emulate** | An x86-64 ISO and `brew install qemu` |

Rosetta translates applications. [QEMU](https://www.qemu.org/) emulates the entire PC, including the CPU. Expect slower boot times. [Alpine Linux booted successfully](docs/images/alpine-boot.png). Windows installation is unverified, and the emulated PC lacks TPM and Secure Boot. [Choosing an execution mode](docs/workspace.md#choosing-an-execution-mode)

## Clone a test machine

<p align="center">
  <img src="docs/images/clone.png" width="49%" alt="Clone sheet with standalone and stacked disk options">
  <img src="docs/images/artwork.png" width="44%" alt="Artwork picker with built-in landscapes and a custom image">
</p>

1. **Clone a stopped base.** Choose **Standalone** for an independent disk. On macOS 27+, **Stacked** creates a writable overlay backed by an immutable macOS OCI image. Tart Library can publish the base and pin its digest.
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

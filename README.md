<h1 align="center">
  <img src="docs/images/kiln.svg" alt="Kiln · Powered by Tart" width="100%">
  <br>
  Your Mac is your development cloud.
</h1>

<p align="center">
  <strong>Build locally. Experiment freely. Ship confidently.</strong>
</p>

<p align="center">
  <a href="https://github.com/dbbaskette/kiln/releases/download/v3.0.0/Kiln-3.0.0-arm64.dmg"><strong>Download Kiln 3.0</strong></a> &nbsp; · &nbsp;
  <a href="output/pdf/Kiln-User-Guide.pdf"><strong>PDF user guide</strong></a> &nbsp; · &nbsp;
  <a href="docs/guide.md"><strong>Illustrated manual</strong></a> &nbsp; · &nbsp;
  <a href="#get-started"><strong>Get started</strong></a> &nbsp; · &nbsp;
  <a href="https://raw.githubusercontent.com/dbbaskette/kiln/main/docs/media/kiln-tour.mp4"><strong>▶ Watch Kiln in 60 seconds</strong></a> &nbsp; · &nbsp;
  <a href="#top-10-features"><strong>Top 10 features</strong></a>
</p>

<p align="center">
  <a href="https://raw.githubusercontent.com/dbbaskette/kiln/main/docs/media/kiln-tour.mp4"><img src="docs/images/kiln-tour.jpg" width="680" alt="Play the 60-second Kiln tour"></a>
  <br>
  <a href="docs/media/kiln-tour.mp4">View the MP4 in this repository</a> · 60 seconds · 9.8 MiB
</p>

**Kiln 3.2** brings [Tart](https://tart.run/) virtual machines, Linux containers, Kubernetes, local CI and AI workspaces together in one native app for Apple silicon. Boot a clean macOS desktop, run PostgreSQL beside your app or give a coding agent a disposable copy of your project. You can use the VM and container libraries on their own, without Docker Desktop or an AI account.

<p align="center">
  <a href="#virtual-machines">Virtual machines</a> &nbsp; · &nbsp;
  <a href="#storage">Storage</a> &nbsp; · &nbsp;
  <a href="#golden-images">Golden Images</a> &nbsp; · &nbsp;
  <a href="#linux-containers">Containers</a> &nbsp; · &nbsp;
  <a href="#image-builder">Image Builder</a> &nbsp; · &nbsp;
  <a href="#kiln-stacks">Stacks</a> &nbsp; · &nbsp;
  <a href="#local-ci">Local CI</a> &nbsp; · &nbsp;
  <a href="#agent-workspaces">Agent workspaces</a> &nbsp; · &nbsp;
  <a href="#more-tools">More tools</a> &nbsp; · &nbsp;
  <a href="#reference">Reference</a>
</p>

## Top 10 features

1. 🤖 **[AI agent workspaces](#agent-workspaces)** — Stay in Claude Code or Codex. Edit locally and test in a clean guest with **Hybrid**, review a patch before applying it with **Isolated**, or work directly in your checkout with **Local**.

2. ⚡ **[Local CI before you push](#local-ci)** — Test uncommitted changes in Linux containers or disposable Ubuntu and macOS clones. Kiln keeps the logs and build artifacts, then cleans up the guests.

3. 🖥️ **[Virtual machines](#virtual-machines) and [containers](#linux-containers)** — Run macOS and Linux desktops, pull images from Docker Hub or try Intel software. Share a web server with your phone over Wi-Fi.

4. 🔍 **[Kiln Verify](#kiln-verify)** — Have Claude write a fix and Codex review it, or use a fresh session of the same assistant. See the review, CI results and Trivy scan in one report.

5. 📦 **[Shared Package Library](#package-library)** — Fresh machines, warm caches. Let guests reuse verified downloads from your Mac across **npm, Maven, pip, Gradle, SwiftPM, Cargo and Go**.

6. 🧬 **[Golden Images & Clones](#clones-and-checkpoints)** — Build one clean VM. Spin up copies that share unchanged disk blocks, take checkpoints before upgrades and roll back a bad install.

7. 🧪 **[Stacks](#kiln-stacks) and [Developer Lab](#developer-lab)** — Run Compose services alongside a disposable Mac. Launch your app with PostgreSQL and Redis. Give a mock payment API a two-second delay and a 503 response, then trace what happens at checkout.

8. 🕵️ **[Failure Detective](docs/developer-lab.md#trace-a-regression)** — Replay yesterday’s failed build from its saved files. For supported Linux pipelines, bisect the commits since the last passing run to find a likely cause.

9. 🛡️ **[Security scans](#security) and [Kiln Secrets](#kiln-secrets)** — Scan projects and cached dependencies with Trivy. Block new findings and grant individual workloads access to credentials in macOS Keychain.

10. 🔌 **[MCP tool profiles](#mcp-tools)** — Give a reviewer access to test results and a container access to mock routes. Choose the tools each agent, image or VM can call.

> **Try it in Claude Code.** After you [connect your assistant](#connect-once), send these prompts one at a time. In Codex, replace `/` with `$`.
>
> `/kiln-hybrid Upgrade the compatible npm dependencies, fix any breakage and run the full test suite.`
>
> `/kiln-verify --reviewer codex`
>
> Have one subscription? Use `--reviewer same` for a fresh review session.

<details>
<summary>See the VM and container libraries</summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/gallery-dark.png">
    <img src="docs/images/gallery-light.png" alt="VM gallery with macOS and Linux desktops, running machines and clones grouped under their bases" width="49%">
  </picture>
  <img src="docs/images/containers.png" width="49%" alt="Container library with Nginx, Redis and Alpine, an open web port and live request logs">
</p>

</details>

## Storage

**How much space would you actually get back?** Two clones can each show 40 GB on disk while sharing nearly every block. Open **VMs → Storage** to see which bytes belong to one machine, which are shared and where the rest of your Mac’s space is going.

![Kiln Storage dashboard with exclusive and shared disk space, free space and cleanup suggestions](docs/images/storage.png)

- **Review a disk** and choose **Analyze** to preview a rebuild. **Reclaim Space** checks the guest data and keeps the original if a replacement would cost more space. The VM keeps its full disk capacity.
- **Follow dependencies** back to base images, check growth over time and set alerts for a busy development VM. Golden Images stay protected. Work on a maintenance clone instead.
- **Make room for CI** with a free-space reserve, review old installers and interrupted jobs, or scan the stopped local registry for orphaned blobs. Cache budgets prompt a review.

**New in 2.4** · Start creating a VM and the setup sheet gets out of the way. Keep browsing, then open **Activity** with **⌘⇧A** to check progress or jump to the new VM. Turn on **Notify when away** for a macOS notification when a creation or storage job finishes or needs attention. Leave Kiln running while it works.

[Storage guide, disk formats and scratch space requirements →](docs/storage.md)

## Image Builder

**Go from source to a running app on your Mac.** Pick a checkout, run the project’s tests, build with a Dockerfile or Cloud Native Buildpacks, then choose where the image goes. Start a container, write a Stack draft or deploy to a local Kubernetes cluster. The image can stay on this Mac the whole time.

Save a fast development build and a separate test build with Trivy enabled. Open **Containers → Builds** and choose a checkout or clone a public Git repository. Kiln discovers Dockerfiles, Compose services and named profiles in `kiln.build.yaml`. Build natively on ARM64 or use Rosetta for AMD64. The Docker engine lives inside a disposable Linux VM. Your Mac needs neither Docker Desktop nor a Docker socket.

| In Kiln | What you can do |
| --- | --- |
| **Source** | Use Paketo or a custom buildpack builder, a Dockerfile, one Compose service, a tracked Bash script or an inline recipe. Save each variant as a profile. |
| **Builder** | Pick a Golden Image, set CPUs and memory, grow the clone disk and choose how to reuse layers. |
| **Inputs** | Pass public arguments, attach individual ignored files and grant access to named Keychain secrets. |
| **Output** | Keep versions locally, export OCI, check the image with Trivy, start it or explicitly publish to a registry. |
| **Build history** | See progress, compare sizes and durations, read logs, open findings, clear cached layers or rebuild from the current checkout. |

```sh
kiln image build --dry-run
kiln image build
kiln image build --profile test
kiln image history --path .
```

Set up the builder once. Every build uses a fresh clone, and your saved profile works in Terminal and coding assistants. **[Create your first profile →](docs/image-builder.md)**

## Local Kubernetes and Docker clients

| Where to go | What you can do |
| --- | --- |
| **Kubernetes → Workloads** | Keep a K3s cluster for development. Load a local image, check readiness, follow a Service to its pods and open the app in your browser. |
| **Kubernetes → Containers** | Inspect app and system containers, check restarts and read previous logs. Use a [read-only Mac context](docs/cloud-native.md#use-kubectl-on-your-mac) without changing your default. |
| **CI → Overview** | Run a Job from a manifest or Helm chart on fresh kind or K3s clusters. Test two Kubernetes releases in sequence, keep diagnostics and remove the guests. |
| **Develop → Data services** | Choose from 14 templates including Valkey, Redis, PostgreSQL and Kafka. Check the image architecture and choose whether to keep data. |
| **Manage → Infrastructure** | Set memory and idle stop, checkpoint a cluster, or connect Docker CLI and Testcontainers to a dedicated guest through a private socket. |
| **Stacks → Docker migration** | Check Compose compatibility before moving data. Kiln leaves existing Docker contexts and volumes alone. |

[Build and deploy your first service, run cluster CI and connect Docker clients →](docs/cloud-native.md)

## Kiln Stacks

**New in 2.1** · Open a Compose project, start its services and give a disposable Mac a private connection to them. No Docker daemon is needed for prebuilt images. Your existing Compose services stay in place. Add a Mac under `x-kiln` when you need one.

```yaml
services:
  web:
    image: nginx:alpine
    expose: [80]
x-kiln:
  machines:
    desktop:
      base: macos-base
      depends_on: [web]
```

Choose **Stacks → Templates → Integration check** for a first run without a VM base. Watch nginx turn healthy, then see Alpine fetch a page by service name. The check finishes and both guests disappear. Turn on **Trivy** to scan the exact images before launch. Build a recipe visually, inspect the live dependency map, trace an HTTP endpoint, or reuse the integration check in **Local CI**, **Hybrid** and **Kiln Verify**.

**[Explore Stacks](docs/stacks.md)** · [Compose compatibility](docs/stacks.md#what-works-in-21) · [CLI and CI examples](docs/stacks.md#cli-local-ci-and-assistants)

## Discover in Kiln 2.2

**Start with a base. Give it the tools you use. Keep the recipe.**

- **VMs → Discover VMs** offers Apple restores, Ubuntu Desktop and Server installers, prepared Tart images, and a Mac builder. Pick the latest Ubuntu release or LTS and Kiln verifies the ARM64 ISO in your Downloads folder. Review the provisioning script and turn a clean clone into a reusable developer Mac.
- **Containers → Images** lets you browse Docker Hub tags, compare Linux architectures and sizes, and send an image straight to a kit.
- **Agents → Skill Library** brings public and local skills together. Read the files, test a script in a disposable guest, then assign a pinned profile to Claude Code, Codex, a VM, or a container.
- **Stacks → Development Kits** suggests a runtime from your project. Add a database, a disposable VM, and optional read-only skills. Save a reviewable `kiln-kit.yaml` alongside your code.

[Build your first kit and learn how sharing works](docs/discover.md)

## New in Kiln 2.0

- **Manage → What’s Running** brings active VMs, containers, jobs and pending cleanup into one view. Open any row to manage it.
- **Local CI** previews the actual checks, secret names, services and peak Linux memory before launch. Each Linux guest includes 128 MiB of runtime overhead.
- **Dependency Doctor** runs npm or Maven upgrade trials in guests. Review the patch from the dashboard before changing your checkout.
- **Pull and compare update** compares a container’s pinned manifest with the newly downloaded image. Prepare a separate disk and keep the original for rollback.
- **Upgrading from 1.x** — Review saved access in each VM’s Overview. Kiln pauses unbound or mismatched settings until you choose to restore them or start fresh. New clones no longer inherit saved logins or package access.

## Get started

**[Choose your first task →](docs/getting-started.md)** The new **Help → Kiln Guide** opens on the tool you’re using. Search by task, follow the steps offline, then jump to the screen. The [45-page user manual](output/pdf/Kiln-User-Guide.pdf) groups tasks by capability. Start on page 37 for Buildpacks, Kubernetes and Docker clients.

| Try this | Follow it through |
| --- | --- |
| [Run a local check](docs/getting-started.md#runs) | Add a checkout, test its README and find the report in Artifacts. GitHub can stay off. |
| [Make a clean test Mac](docs/getting-started.md#image-library) | Protect a base, check CI readiness and start an independent clone. |
| [Serve a site](docs/getting-started.md#containers) | Start a web server, open its port, follow a request and stop the guest. |
| [Build a project image](docs/getting-started.md#builds) | Save a build profile, scan the result and run a local version. |
| [Work from chat](docs/getting-started.md#agent-workspaces) | Connect a client, choose a workspace and follow the run ID. |
| [Reproduce an API failure](docs/getting-started.md#mock) | Return a simulated 503 and compare the retry in Observe. |

**VM tools** · Create independent APFS clones by default, [convert an existing Linked Clone](docs/storage.md#convert-a-linked-clone) without losing its changes and [repair clipboard sharing](docs/connections-and-guest-login.md#clipboard).

**VM testing** · [Check a Golden Image for CI](docs/ci-images.md), run jobs in Linux VMs and [browse your build outputs](docs/guide.md#find-a-build-output).

**[Download Kiln 3.0.0 for Apple silicon](https://github.com/dbbaskette/kiln/releases/tag/v3.0.0)** · [Installer (.dmg)](https://github.com/dbbaskette/kiln/releases/download/v3.0.0/Kiln-3.0.0-arm64.dmg) · [3.0 guide (.pdf)](https://github.com/dbbaskette/kiln/releases/download/v3.0.0/Kiln-User-Guide.pdf) · [App bundle (.zip)](https://github.com/dbbaskette/kiln/releases/download/v3.0.0/Kiln-3.0.0-arm64.zip) · [SHA-256 checksums](https://github.com/dbbaskette/kiln/releases/download/v3.0.0/SHA256SUMS)

Finish active jobs and quit Kiln before upgrading. Open the disk image and drag Kiln to Applications, replacing the existing app. The disk image also includes the 45-page guide.

The disk image, app and three helpers are signed with an Apple Development certificate for testing. This release lacks Developer ID distribution signing and Apple notarization. macOS may block it. See [Apple’s guidance on downloaded apps](https://support.apple.com/en-us/102445) or build from source below.

The app requires macOS 13 or later. Containers and the managed registry require macOS 26 or later. Install Tart separately for Tart VMs. Local CI and agent tools use Python 3.9 or later at `/usr/bin/python3`, available with Xcode Command Line Tools.

### Build from source

To build the full app, use an **Apple silicon Mac with macOS 26 or later and Xcode 26 or later**. Skip the Homebrew command if you already have Tart.

```sh
brew install openai/tools/tart
git clone https://github.com/dbbaskette/kiln.git
cd kiln
./scripts/build-app.sh
open dist
```

Move **Kiln.app** into **Applications** and open it. The first build downloads Swift dependencies and [verifies the bundled Linux kernel and guest runtime](docs/containers.md#build-and-runtime-sources). If the kernel is missing from the cache and the Mac lacks `zstd`, Kiln verifies the Zstandard source archive, builds a temporary decoder and removes it after extraction. The VM interface targets macOS 13+. Containers and the built-in registry require macOS 26+.

### Signing local builds

Kiln signs the app and its three native helpers with hardened runtime. The build uses your Apple Development certificate when one valid identity is available and requests an Apple timestamp. With no identity, local builds use ad hoc signing. To select among multiple identities, set `KILN_SIGN_IDENTITY` to the 40-character fingerprint shown by `security find-identity -v -p codesigning`. Use `KILN_SIGN_IDENTITY=-` for an explicit ad hoc build.

`./scripts/package-release.sh` requires Apple Development signing by default and checks both the ZIP and the installer payload. Set `KILN_RELEASE_DIR` to keep test packages separate from existing releases. The PKG itself is unsigned. Apple Development signing is for testing. Public distribution requires a separate [Developer ID and notarization workflow](https://developer.apple.com/developer-id/).

**Already using Tart?** Open **VMs → Local VMs** to see the machines in your Tart library, including those started from Terminal. **New to Kiln?** Try **Containers → New… → Use preset → Linux shell**, choose **Create & Start**, then open **Terminal**. You’ll have an Alpine Linux shell without downloading an OS installer.

[Upgrade from Tart Studio or Tart Library](#upgrading-to-kiln) · [Explore the nine areas of Kiln](docs/workspace.md#find-your-tools) · [Keyboard shortcuts](#reference)

## Virtual machines

Choose **Gallery** for a visual library or **List** for a larger collection. Star the VMs you use most, filter by **Running**, or search by guest OS, notes and clone source. The resource totals show what you’ve allocated across all running machines, even when a filter hides some of them.

**Both macOS slots busy?** Submit the install or start anyway. Kiln queues it and starts it automatically when a slot opens. Click the **0/2** counter in the toolbar or press **⌘⇧A** to see which VMs and CI projects are running, review the waiting order or cancel a request. You can minimize Kiln while you wait. Quitting clears pending desktop requests, including any unsaved first-boot options.

Linux guests and containers use separate capacity. Kiln checks Tart’s running guests and estimates other macOS guests from system processes. Apps outside Kiln can still take a slot during startup. Kiln rechecks before boot and retries a confirmed capacity race up to three times, leaving partial installations alone.

### Ubuntu Quick Install

Open **New VM → Virtualize → Linux → Quick Install**, or pick Ubuntu Desktop or Server in **Discover VMs**. Choose LTS or the latest release, name your VM, and set a local password. Review the plan, click **Install Ubuntu**, and follow progress in **Activity**. The installer runs in the background while you use the library.

<p align="center">
  <img src="docs/images/ubuntu-quick-install.png" alt="Ubuntu Quick Install in Kiln with five profiles, account options and Golden Image protection" width="680">
</p>

| Profile | Ready on first use |
| --- | --- |
| **Clean** | Ubuntu Desktop with clipboard integration, or a lean Server install |
| **Developer** | Git, build tools, Java, Python, pip, venv, Node.js and npm |
| **AI Workspace** | Developer tools plus Codex and Claude Code. Sign in inside the VM. Assign tools separately in **Agents → MCP tools**. |
| **CI Runner** | Desktop or Server with developer tools, Maven, jq and the Tart guest agent. GitHub registration is separate. |
| **Custom** | Extra apt packages and an optional one-time Bash script. Save a reusable preset for packages, hardware, updates and SSH. |

Desktop starts with 4 CPUs, 8 GB RAM and a 100 GB disk. Server uses 4 CPUs, 4 GB RAM and 64 GB. Adjust these under **Resources & sharing**. SSH, automatic desktop login, Keychain storage, shared caches and Golden protection are opt-in. Custom scripts run as root in the guest and can remain in cloud-init logs. Keep secrets out of them. Kiln leaves passwords and scripts out of saved presets.

Kiln verifies Canonical’s ARM64 ISO in Downloads, prepares a private boot copy and installs onto a fresh disk. It detaches the installer before applying optional package and snap updates. This avoids running Software Updater against the small temporary filesystem in a live Desktop session. Kiln checks the root disk, account, packages and requested services before adding the stopped VM to Local VMs. Keep Kiln open until it finishes. Cancelling in Activity discards the temporary VM and keeps the verified download.

Quick Install requires Apple silicon, macOS 26+, Tart with ASIF support, internet access, Xcode Command Line Tools and Homebrew OpenSSL (\`brew install openssl\`). Choose **Manual** for other ARM64 ISOs, interactive partitioning or a different locale. Quick Install uses US English and the Mac’s time zone.

### Image Library

**VMs → Local VMs** shows every local machine. **Clones** filters that list. **Image Library** brings protected bases, registry publications and downloads together. A **Golden** base is a locked **Local** VM. **Registry** means the image is published. **Cached** means Tart has a local copy. Select a card to inspect versions, storage and known dependencies. Registry layer sizes can include shared data.

**Start with Clone.** Publishing is optional. Open the image’s **… → Publish to Registry** only when you want a separate OCI copy. Kiln starts the local registry, suggests a valid versioned tag, checks for conflicts and verifies the uploaded digest. On supported macOS Golden Images, publishing also populates the local cache for Linked Clones.

A Golden Image and its verified OCI copies share one card. Unrelated downloads and publications remain visible on their own. Kiln combines registry and cache entries only when the repository and manifest digest match. It labels stacked backing images when it has a matching publication record. Download, clone or remove a verified cached copy from its details. Cache removal leaves the published copy in place and is blocked while stacked or unverified disks are present.

### Golden Images

**Get one Mac exactly right. Try the next Xcode beta in a copy.**

Shut down a standalone VM and choose **VMs → Image Library → Promote VM**. Kiln takes an APFS copy of the disk, configuration and firmware and checks it against the original with SHA-256. Once verification succeeds, Kiln locks the original against starting, changing or deleting it. The gold lock follows it back to the library.

**Still have the installer attached?** Finish installing the OS and shut down. Review the filenames and choose **Eject ISO & Promote**. Kiln detaches read-only installer ISOs and keeps the files on your Mac. If you also attached a data disk, remove it first under **Settings → Boot & devices** and save. Kiln never ejects data disks for you.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/image-library-dark.png">
  <img src="docs/images/image-library.png" width="630" alt="Golden versions with Linked Clone readiness, CI checks and storage controls">
</picture>

| I want to… | Choose |
| --- | --- |
| Try something once | **Disposable Clone** starts a disposable copy. Save work outside the guest and keep Kiln open until shutdown so it can remove the disk. |
| Keep a new workspace | **Clone** starts with a space-efficient local disk. Choose [Advanced](#clone-a-test-machine) only if you need a separate writable overlay. |
| Update the base | **… → Create Maintenance Clone** makes a working copy. Update it, test it and shut down. Choose **Promote as New Version** from its menu. |
| Roll back or recover | Expand **Versions**. **Make Current** changes the default for the family. **Restore** checks the saved copy and creates a new VM without overwriting the original. |

The version list shows notes, linked clones, registered macOS CI projects and how much recovery storage is shared or exclusive. New copies from the family use its current version. Existing clones, stacks and CI jobs keep their original sources. Pick a clean Tart base with the Guest Agent for macOS checks in CI and agent workspaces.

**Retire a version** from its actions menu or version history. Review the source VM, recovery copy and dependencies, type the exact image name, then confirm **Move both to Trash**. Kiln verifies the recovery copy and checks the source again before moving the pair. Other versions stay in place. If you remove the current version, the newest remaining version becomes current.

**Before promoting**, remove personal accounts and secrets from the guest, disconnect extra disks and eject installers. Protection applies inside Kiln. External Tart commands and direct filesystem changes can still affect the source. Keep a separate backup for disk failure. [See storage, recovery and supported VM types](docs/golden-images.md).

**Startup fix in 2.3** · Kiln waits for disk inspection before launch and defers full inventory during startup. If a new macOS 27 guest hasn’t begun setup, choose **More → First boot provisioning → Use saved login** to reuse the account stored in Keychain.

### Clones and checkpoints

**Try the upgrade. Keep a way back.** In **VMs → Image Library**, choose **Clone** on a Golden Image and name the VM. APFS shares unchanged disk blocks on your Mac. Each copy writes its own changes, with no registry upload. In a fresh Ubuntu test, the clone initially shared all 7.82 GB of allocated disk data.

<p align="center">
  <img src="docs/images/snapshot-tree.png" width="610" alt="Clones grouped under Ubuntu Desktop Golden v1.0 with per-clone storage and actions">
</p>

1. Open **VMs → Clones** and pick **Checkpoints & Reset** next to your VM.
2. Shut down the clone, type a name such as “Before Xcode beta” and choose **Save Checkpoint**.
3. Try the upgrade. To undo it, shut down and **Roll Back** to that checkpoint. **Reset to Golden** takes you all the way back to the exact version you cloned, even if the family has a newer default.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/snapshots-dark.png">
  <img src="docs/images/snapshots.png" width="520" alt="Checkpoints &amp; Reset showing shared and private disk space, named checkpoints and Reset to Golden">
</picture>

Kiln saves the previous state before either restore. It replaces the guest disk and firmware, including the saved disk capacity. Your VM configuration, network identity and share settings stay in place. Files in shared folders and on external disks are outside the checkpoint. **Private** shows blocks unique to this disk. **Shared** includes blocks also used by other clones or checkpoints.

Checkpoint controls require a recorded Golden version. Older inferred clones keep working without a guessed reset target. [See checkpoint storage, safeguards and cleanup](docs/golden-images.md#checkpoints-and-reset).

### Choose a virtual machine

Open **New VM**. For a fresh install, choose **Light**, **Developer** or **Build** to set CPU, memory and disk together. You can also start from a local base or a published Tart image.

| What you want to run | Choose | What to bring |
| --- | --- | --- |
| A macOS or ARM Linux desktop | **Virtualize** | A macOS IPSW or ARM64 Linux ISO |
| Intel apps inside an ARM guest | **Virtualize → Enable Intel apps** | The same ARM installer and a compatible Rosetta setup |
| An entire x86-64 PC | **Emulate** | An x86-64 ISO and [QEMU](https://www.qemu.org/) via `brew install qemu` |

<p align="center">
  <img src="docs/images/virtualize.png" width="49%" alt="New VM with options for macOS, ARM Linux, a local clone or a Tart OCI image">
  <img src="docs/images/emulate.png" width="49%" alt="New VM with an x86-64 PC installer and firmware choices">
</p>

Rosetta translates compatible applications. QEMU emulates the whole PC, so expect slower boots. [See Alpine running under emulation](docs/images/alpine-boot.png). Windows installation is unverified. The emulated PC lacks TPM and Secure Boot. [Compare execution modes →](docs/workspace.md#choosing-an-execution-mode)

### Use your desktop

- **Reconnect.** Choose **Connect** on a running VM to return to its existing window. For a headless Tart guest, use **More → Screen Sharing & SSH** after enabling the service in the guest.
- **Move files.** Copy files in Finder and click **Paste Files** in the running VM’s Overview. The Tart Guest Agent writes real files to its **Tart Inbox**. Use **Send File** to pick them manually. For ongoing access, add a Mac folder under **Sharing** before starting the VM. Give it write access only if you want the guest to change those files.
- **Sign in.** Save guest credentials in the Mac Keychain. Click **Clipboard** to compare saved settings, live launch flags and guest support. Try **Repair Clipboard** or **Paste as Keystrokes** for a login field. [Guest login and connection guide →](docs/connections-and-guest-login.md)

### Clone a test machine

**Choose Clone and give it a name.** Kiln creates an independent disk by default. A local APFS clone shares unchanged blocks, needs no registry and can keep its own checkpoints when created from a Golden Image.

On one Apple silicon Mac, 12 regular clones of a 37.63 GiB base took a median **20 ms** each. Prepared Linked Clones took **8 ms** each after a one-time 50-second preparation from cache. These timings exclude publication, library refresh and guest boot. [How preparation works](docs/golden-images.md#prepare-once-clone-offline)

**Want a separate overlay?** On macOS 27+, select a supported macOS image and choose **Clone → Advanced → Use Linked Clone**. First use may publish the entire guest to the local registry. Keep its immutable backing disk available. Preparation is optional and off by default.

**Already have a Linked Clone?** Shut it down and choose **Review storage → Convert to Independent Clone**. Kiln compares every guest-visible byte and checks APFS private storage before switching. After conversion, open the Golden version’s **Storage → Review registry cleanup** to retire an unused automatic upload. [Conversion and space checks](docs/storage.md#convert-a-linked-clone)

**Does deleting the original double the space used?** No. APFS keeps any block still used by a clone. There is no catch-up copy. Kiln separately protects a Golden version while a clone uses it for reset. A Linked Clone uses Tart’s stacked format and needs the exact cached backing image to boot. Keep its backing disk available for the life of the clone.


Keep a clean macOS base for trying beta software. Shut it down, choose **Clone**, and give the copy a name. The sidebar groups clones under their base. If Kiln inferred the relationship, you can confirm **Likely clone** in Overview.

| Disk type | How it works |
| --- | --- |
| **Clone** | Default for local VMs and CI. On APFS the disks share unchanged blocks. Each boots independently. A clone of a protected image also gets checkpoints and reset. |
| **Advanced → Linked Clone** · macOS 27+ | The clone writes changes to an overlay backed by an immutable macOS OCI image. Kiln prepares the pinned version in the background or on first use. Keep the backing image while any clone uses it. |

<p align="center">
  <img src="docs/images/clone.png" width="49%" alt="Independent Clone with optional Advanced settings">
  <img src="docs/images/artwork.png" width="44%" alt="Artwork picker showing built-in landscapes and a custom image">
</p>

Give the test copy a different look with one of [12 scenes or your own artwork](docs/workspace.md#changing-vm-artwork). When you’re done, shut down and delete the copy. **Clones inherit signed-in sessions**, so use a base without personal accounts for repeatable tests.

## Linux containers

**Run a web server, database or shell without managing a Linux desktop.** Each container gets a lightweight Linux VM and a persistent disk. Kiln bundles [Apple Containerization](https://github.com/apple/containerization), a Linux kernel and an init system. It keeps its own images and workloads, separate from Docker Desktop and Apple’s `container` CLI.

### Pull an image from Docker Hub

1. Open **Containers → Images**. Enter `redis` and click **Browse Tags**, or paste `redis:7-alpine` directly. Kiln expands that short name to `docker.io/library/redis:7-alpine`.
2. Leave the architecture on **Automatic** and choose **Pull Image**. Kiln prefers Linux ARM64 and can fall back to AMD64.
3. Select the downloaded image and choose **Run…**. Under **Ports & folders**, check the preset `6379 → 6379` mapping and choose a free Mac port if needed. Choose **Create & Start**. With the default mapping, your app can reach Redis at `127.0.0.1:6379`.

You can also paste a full OCI reference from another registry, such as `ghcr.io/owner/image:tag`. **Pulls require anonymous access.** Kiln uses HTTPS for remote registries and supports its [local registry](#local-oci-registry) over HTTP.

<p align="center">
  <img src="docs/images/container-catalog.png" width="61%" alt="Container image catalog with ARM64 and AMD64 variants of the same Nginx tag">
  <img src="docs/images/container-editor.png" width="37%" alt="Container editor with AMD64 selected for an Alpine shell">
</p>

### Run a container

**Bring your own build.** Open **[Containers → Builds](#image-builder)** to create an image, run a previous version or export an OCI archive. [See the profile format and CLI examples →](docs/image-builder.md)

**Preview a website from a Mac folder.** Choose **Containers → New… → Use preset → Web server**. Under **Ports & folders**, drop in a folder containing `index.html`. Mount it read-only at `/usr/share/nginx/html` and keep the default `8080 → 80` mapping.

Click **Create & Start**, then click the web address. Edit the file on your Mac, reload `http://127.0.0.1:8080` and filter **Logs** for `GET`. Each refresh appears in the log.

- **Open a shell.** Choose **Terminal** to run `/bin/sh` in Terminal.app if the image includes it. Exiting the shell leaves the service running.
- **Keep your data.** **Stop** releases memory and keeps the disk. Manually started containers keep running when you quit Kiln. Changes to writable Mac folders survive container deletion. [Ports, storage and logs →](docs/containers.md#ports-sharing-and-lifetime)
- **Run Intel software.** Pick **AMD64 (Intel)** for x86-64 Linux programs. Rosetta translates them on an ARM64 kernel. Some programs run more slowly or may be incompatible. [Try both architectures side by side →](docs/containers.md#run-an-intel-container)
- **Connect a service.** Choose who can reach each TCP port, mount folders read-only by default and attach credentials from [Kiln Secrets](#kiln-secrets).

### Preview a site on your phone

Keep Redis private and share just the web server. Set **Network access → Local network** on the web port, start the container, then open **Manage → Network & Ports**. Scan the QR code from a phone on the same Wi-Fi. Each refresh hits the same site you’re editing on your Mac.

<img src="docs/images/network-ports.png" width="100%" alt="Network and Ports showing a web container and a development environment shared on Wi-Fi alongside a private Redis port">

The same controls work with **Tart VMs, emulated PCs and development environments**. New forwards default to **This Mac only**. You can also pick a specific interface. Kiln checks for conflicts and shows the addresses in use. Share only trusted services on a trusted network. [Set up ports and troubleshoot connections →](docs/network-ports.md)

### Local OCI registry

Keep your own VM bases and container images on this Mac. Choose **Image Library → Start** to launch Distribution 3.1.4 at `127.0.0.1:5001`. Published Tart bases appear in **Image Library** and Linux images in **Containers → Images**.

The registry stops when you quit Kiln by default. Your images stay in `~/TartRegistry/data` for the next launch. Stop any older registry using that folder or port first. **Keep registry available after quitting** installs a user LaunchAgent for the relay.

[Registry setup and migration](docs/containers.md#one-registry-for-two-kinds-of-image) · [Design history](docs/builtin-registry.md) · [Optional Compose fallback](registry.compose.yaml)

## Kiln CLI

**Give your harness a test lab.** Run the same checks you use in Local CI or send a one-off script to a disposable container or Golden Image clone. Kiln keeps the logs and artifacts and reports whether it removed the guest.

```sh
# In a trusted checkout, using the CLI from this source build
export PATH="/Applications/Kiln.app/Contents/Resources/CI:$PATH"
kiln --json ci plan
kiln --json ci run --detach
kiln --json run wait RUN_ID
```

For an unsaved test, try `printf '%s\n' 'swift test' | kiln ci exec --base "Golden Gate"`. The script runs in a temporary clone. In **CI → your repository → … → Copy CLI Command**, copy the command for your project. Use `kiln --json schema` for machine-readable discovery.

[CLI reference and harness example](docs/cli.md) · [CI configuration](docs/local-ci.md)

## Local CI

**Kiln 4.0** adds [Affected checks and CI Insights](docs/getting-started.md#affected-checks), local agent labels, and saved fixes for recurring failures. Run two [branch environments](docs/getting-started.md#branch-environments) side by side with separate apps, service containers and local URLs.

Track the local runner from another device with [Remote Dashboard](docs/getting-started.md#remote-dashboard). Open **Kiln → Settings → Remote Dashboard** and pair on your private network. The read-only view includes pipeline progress, service containers, scan results, the first-in, first-out queue and Mac health. Sharing is off by default.

**CI → Overview** maps the test guest to its disposable service containers. Select a connection to inspect its image, TCP port, startup state and logs. Use **Trace route** in **Kubernetes → Workloads** to open **Topology**, which shows how Ingress rules and Service ports connect to pods, with readiness, EndpointSlice membership and per-container logs.

For integration tests, use **Add service** in the pipeline editor or [attach a disposable database to a one-off check](docs/cli.md) with `kiln ci exec --service pgvector:16 --image IMAGE`. Kiln starts a separate database container and removes it after the run.

Open **CI → Overview** (⌃⌘3) to see running and queued checks across repositories, including one-off jobs from Terminal and coding agents. Select a job for the checkout, guest, ordered steps, Trivy status and live log. Open **Failures** to review recurring issues, inspect individual logs and track waits of five minutes or more. Open **Pipelines** to check automatic scan settings and preview a run.

**One pipeline, three ways to run.** Use a container for unit tests, a clone of Ubuntu Server for a service test and a clone of Golden Gate for the Mac build. Each VM gets its own disk changes. Kiln keeps the logs and declared outputs when the guest disappears.

1. In **VMs → Image Library**, choose **Check CI readiness**. Kiln boots a temporary clone, tests the guest agent, checks its tools and cleans up.
2. In **CI → Pipelines**, edit the pipeline, add a **Linux VM** or **macOS VM** step, then choose a stopped base. Names with spaces work.
3. Select **Browse artifacts** on a completed run. Search the results by path, commit or run ID, reveal a file or export the evidence.

[Prepare a base and copy a pipeline](docs/ci-images.md) · [Explore every workspace](docs/guide.md)

<img src="docs/images/artifacts.png" width="100%" alt="Project artifacts with filenames, sizes, source commits, run details and Finder actions">


**Turn a one-off test into a repeatable check.** In **CI → Add Project**, choose a trusted Git checkout, review the detected commands and save. Click **Quick Test** to try them. You can run the whole pipeline locally without a GitHub runner or a coding assistant.

### Test before you push

Choose a Linux container for fast checks, a Linux VM for system services, or a macOS VM for Swift and Xcode. Each step gets a copy of your working files, including uncommitted changes and non-ignored new files. The run keeps its logs, reports and a fingerprint of the files it tested.

<img src="docs/images/local-ci.png" width="100%" alt="A Full CI run with a Trivy report, ARM64 unit tests, AMD64 Redis integration and a macOS installer check. Cleanup is verified.">

| Choose | What runs |
| --- | --- |
| ⚡ **Quick Test** | Fast checks with optional dependency caches. |
| 🧪 **Full CI** | Quick checks plus integration and OS tests. Bring up temporary PostgreSQL or Redis services as needed. |
| 📦 **Release Test** | Full CI plus explicit packaging steps. Collect the artifacts under **Results**. |
| 🛡️ **Scan** | A standalone Trivy scan of working files. Choose **Report**, **Block new** or **Block all** for automatic scans. The default is **Off**. |

<details>
<summary><strong>Try a two-step pipeline for a Node project</strong></summary>

Save this as <code>.kiln-ci.yml</code> in a project with a lockfile, a test script and a build script. Or choose **CI → Add Project** to review a suggested file and save it visually. Kiln reads the current file for each new run.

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
export PATH="/Applications/Kiln.app/Contents/Resources/CI:$PATH"
kiln --json ci plan --mode full
kiln ci run --mode quick
kiln ci latest
```

</details>

Local CI uses Xcode’s Python 3 and system Ruby for YAML. Linux containers use the bundled engine. VM steps use Tart, Node.js and Kiln’s bundled runner. See [CI images](docs/ci-images.md) for guest requirements.

The optional [GitHub runner](docs/runner.md) handles approved Actions jobs on demand. It holds zero worker VMs while idle. A local run leaves GitHub’s required checks unchanged.

[Build a pipeline](docs/local-ci.md) · [See this repository’s checks](.kiln-ci.yml) · [Configure Trivy](docs/local-ci.md#trivy) · [Read the assistant skill](skills/kiln/SKILL.md)

## Agent workspaces

**Keep working in the chat you already use.** [Connect once](#connect-once), open a project and ask for a fix. These two shortcuts do the same job. Pick the one for your client.

**Claude Code**

```text
/kiln-hybrid Fix the crash when importing an empty CSV. Add a regression test.
```

**Codex**

```text
$kiln-hybrid Fix the crash when importing an empty CSV. Add a regression test.
```

**Look for a run ID.** The shortcut previews the checks and asks Kiln’s local MCP server to launch a worker. The run ID confirms it started. Kiln registers a new project automatically at launch, so you can skip setup in the Projects tab.

| Mode | Claude Code | Codex | What changes on your Mac |
| --- | --- | --- | --- |
| 🌗 **Hybrid** · default | `/kiln-hybrid` | `$kiln-hybrid` | The worker edits your checkout through scoped file tools. Full CI then tests a snapshot. Edits remain if checks fail. |
| 🧊 **Isolated** | `/kiln-isolated` | `$kiln-isolated` | The worker edits a guest copy. Ask it to run tests explicitly. Review the patch before applying it. |
| 💻 **Local** | `/kiln-local` | `$kiln-local` | The worker uses its normal CLI tools in your checkout. You choose when to run checks. |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/agent-workspaces-dark.png">
  <img src="docs/images/agent-workspaces.png" width="100%" alt="Agent workspaces shows copyable commands, client sign-in status and review shortcuts">
</picture>

### Connect once

1. [Install Kiln](#get-started), then sign in to [Claude Code](https://code.claude.com/docs/en/overview) or [Codex CLI](https://developers.openai.com/codex/cli/) with `claude auth login` or `codex login`.
2. In **Agents → Agent workspaces**, select the client and choose **Connect**. This installs personal skills and registers the local server. [Terminal setup](docs/agent-workspaces.md#set-up-once) works too.
3. Start a fresh chat in a trusted Git checkout with at least one commit. Kiln reads `.kiln-ci.yml` first. Without a file it uses local settings or detects tests. Include the details in your command because the worker receives the task text only.

Ask your assistant to check or cancel a run by ID, even after reopening the chat in the same client and project. For an isolated change, open **Workspace activity → Review changes** to apply or discard the patch.

> [!NOTE]
> The CLI stays signed in on your Mac. The worker may send prompts, code and tool output to your provider and uses your plan allowance. [How access, checks and cleanup work](docs/agent-workspaces.md)

<details>
<summary><strong>More prompts for upgrades, scans and isolated patches</strong></summary>

### Check dependencies and scan from chat

- **Update public npm packages.** Try `$kiln-hybrid Check both examples for npm updates, update the compatible dependencies and verify the lockfiles.` The worker can query npm and run a clean install in disposable Node 22 guests. Each checkout keeps its pinned versions.
- **Scan without an extra AI worker.** Use `$kiln-scan` in Codex or `/kiln-scan` in Claude Code. Trivy checks your working files for high and critical dependency vulnerabilities, misconfigurations and secrets. You get a count by severity and a local report, even in projects without a test plan.

### Try a change without touching your checkout

Say you want to upgrade a dependency, but you’re unsure what will break. Choose an environment in your saved pipeline that has Git and the tools your project needs. In a Node project that uses lodash and has a lockfile, try this in Claude Code.

```text
/kiln-isolated Upgrade lodash to the latest patch in its current minor version. Run npm ci and npm test. Return the patch and summarize any failures.
```

In Codex, start with `$kiln-isolated`. The worker edits a disposable copy. Ask to see the diff in chat, then use **Review changes** in Kiln to apply or discard it. Your checkout stays untouched until you choose **Apply changes**.

**Just need the tests?** Use `/kiln` or `$kiln` followed by “Run Quick Test on my working files and explain the first failure.” The general skill uses the existing chat without starting another coding agent.

</details>

## More tools

Press **⌘K** to jump to a VM, container, VM image, project, recent run or tool. Try “running linux”, a forwarded port, or part of a run ID. Click the Kiln logo for **What’s Running**. Open **Help → Kiln Guide** for contextual help.

| I want to… | Open |
| --- | --- |
| Give a container or build access to a Keychain item | [Kiln Secrets](#kiln-secrets) |
| See how much memory Kiln uses and set a budget for Linux jobs | [Resources](docs/workspace.md#find-your-tools) |
| Save a checkpoint or replay a failure | [Project dashboard](#your-project-dashboard) |
| Mock an API, trace a request or investigate a regression | [Developer lab](#developer-lab) |
| Reuse Mac downloads across seven package managers | [Package Library](#package-library) |
| Compare Trivy reports and manage exceptions | [Security](#security) |
| Run checks and request an independent code review | [Kiln Verify](#kiln-verify) |
| Choose which tools an agent, container or VM can call | [MCP tools](#mcp-tools) |

### Kiln Secrets

**One Keychain item can serve your dev container, a local build and a Hybrid check.** Give each workload access separately. Rotate the credential once and restart the workloads that use it. The reference in your project stays the same.

<details>
<summary><strong>View Kiln Secrets</strong></summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/secrets-dark.png">
  <img src="docs/images/secrets.png" alt="Kiln Secrets showing a shared npm credential, its expiration and access for a container and a local pipeline" width="100%">
</picture>

</details>

Open **Manage → Kiln Secrets** to generate a password or import selected names from a `.env` file. In a Linux container or pipeline step, open **Secrets → Attach**. Choose a memory-backed file or an environment variable. Grant access only to trusted code. For unattended jobs, check Keychain access first.

[Try a disposable password, migrate a project and set up agent permissions](docs/studio-secrets.md)

### Your project dashboard

<details>
<summary><strong>View the project dashboard</strong></summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/dashboard-dark.png">
  <img src="docs/images/dashboard.png" alt="Project dashboard with guest capacity, run times, security status and recent activity" width="100%">
</picture>

</details>

- **Try a risky upgrade.** Save a checkpoint, test npm or Maven upgrades in a guest, then inspect the resulting lockfile or POM in Artifacts.
- **Reproduce yesterday’s failure.** Launch the saved source and pipeline in new guests even after your checkout moves on.
- **Preview a full stack.** Give Kiln an app command and a port. Add PostgreSQL and Redis, seed the database, browse the app locally and let the stack shut down when idle.
- **Keep an eye on your Mac.** Open **Manage → Resources** to see the app’s own footprint, check guest reservations and set a memory budget. Turn on completion alerts and jump to recent runs from the menu bar.

[Build your first environment and explore the project tools →](docs/studio-verify.md#development-environments)

### Developer lab

**Can your app handle a slow payment API?** Open **Develop → Mock**. Give a route a two-second delay and a 503 response. Launch your app, watch the failed request in **Observe**, then switch the mock to success and retry.

<details>
<summary><strong>View the developer lab</strong></summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/lab-dark.png">
  <img src="docs/images/lab.png" alt="Developer lab shows a sample environment, its guest memory, HTTP errors and request timeline" width="100%">
</picture>

</details>

**Gateway** gives each environment a local address. Select **Local network** at launch to share the app for that session. **Observe** links gateway calls, mock replies and instrumented spans by trace ID. From a failed pipeline, choose **Investigate failure** to compare revisions, replay the saved files or let **Detective** narrow a supported Linux regression to a candidate commit. [Try it with your own app →](docs/developer-lab.md)

### Package Library

**Fresh VM. Warm cache.** Run a Python test in a disposable container, build a Swift app in a clean macOS clone, or let Gradle reuse a JAR that Maven already fetched on your Mac. Throw away the guest when the job is done. Keep the downloads for next time.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/packages-dark.png">
  <img src="docs/images/packages.png" alt="Kiln Package Library showing Mac cache hits, Kiln storage, bytes reused and seven package filters" width="100%">
</picture>

**npm · Maven · pip · Gradle · SwiftPM · Cargo · Go**

1. In **Manage → Package Library**, turn on **Prefer Mac caches for Local CI**. Eligible checks and Hybrid npm lockfile updates connect automatically.
2. For your own Tart VM, clone or container, enable **Share public packages from this Mac** before starting it. **Connect a guest** gives you a command to paste into the guest shell.
3. See what came from your Mac, what Kiln downloaded and how much traffic you saved. Search for a dependency, expand its versions or run **Scan Cache** to look for known vulnerabilities with Trivy.

Open **Storage & limits** for a cleanup preview, per-project usage and automatic retention settings. Kiln verifies public artifacts on demand and reads matching downloads in place. Missing files and public Git mirrors live in Kiln’s library. Guests get a temporary connection with no write access to your Mac’s package caches. Clearing Kiln’s downloads leaves your own caches alone.

[Supported sources, guest setup and limits](docs/local-ci.md#package-library)

### Security

Open **Quality → Security** and pick a project or **Scan folder** for a Git checkout you haven’t registered. Select a scan to see what changed. Click **New**, **Existing**, **Resolved** or **Accepted** to narrow the list. To defer a finding, record a reason and an expiration date.

<details>
<summary><strong>View a scan comparison</strong></summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/security-dark.png">
  <img src="docs/images/security.png" alt="Security view comparing two scans with a finding in each category" width="100%">
</picture>

</details>

**Block new** lets you adopt Trivy in a project with a backlog. The first completed scan establishes a baseline. Subsequent regressions stay blocked on retries until fixed or temporarily accepted. [Learn how comparisons and exceptions work](docs/local-ci.md#trivy).

### Kiln Verify

**One assistant writes the change. A fresh session reviews it.** Run a full pipeline and a Trivy scan against the same working files. Open the report to see why the reviewer flagged a line, which checks ran, how long each took and what changed on screen.

<details>
<summary><strong>View a Kiln Verify report</strong></summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/verify-dark.png">
  <img src="docs/images/verify.png" alt="A sample Verify report flags a cancelled file transfer and suggests a regression test" width="100%">
</picture>

</details>

| Try it in chat | What happens |
| --- | --- |
| `$kiln-review --reviewer same` | A fresh Codex session reviews your working diff using one subscription. |
| `/kiln-verify --reviewer codex` | Start in Claude Code, run the checks and ask Codex for the review. |
| `$kiln-verify --no-agent` | Run CI and Trivy without launching a reviewer. |

Open [Kiln → Settings → AI](docs/getting-started.md#ai-settings) with **⌘,** to check both subscriptions, set the preferred provider and global Verify reviewer, and control Ask Kiln log sharing or limit it to local previews.

[Ask Kiln](docs/getting-started.md#ask-kiln) can explain failed runs and Trivy findings, suggest pipeline improvements, diagnose Kubernetes containers and answer questions about active workloads. Review the local snapshot before sending it to a signed-in Codex or Claude Code CLI. Answers are advisory.

Use `/` in Claude Code or `$` in Codex. [Connect your client](#connect-once) once. In **Quality → Kiln Verify → Settings**, choose a reviewer, review depth and focus areas. Start manually or opt into review after a managed task or before a merge through Kiln skills. [Configure visual checks, benchmarks and proposed fixes →](docs/studio-verify.md)

### MCP tools

**Choose exactly which tools a workload can call.** Give a coding assistant the latest checks and failure evidence. Let a test container see mock routes. Set a default for an image digest or assign a profile to one Tart VM.

<details>
<summary><strong>View an MCP profile</strong></summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/mcp-dark.png">
  <img src="docs/images/mcp.png" alt="A sample MCP profile grants four tools to three recipients" width="100%">
</picture>

</details>

Start with five read-only Kiln tools in **Agents → MCP tools**. Add trusted local executables or public HTTPS servers and inspect their tools. The **Connect** tab checks a saved assignment and gives you a command to paste inside the guest for Codex or Claude Code. There’s also optional Streamable HTTP for guests without Python.

Local servers run as your Mac user. Remote calls can send data off your Mac. Connected chats see every profile assigned to that client. Managed workers use the matching project profile. [Set up a guest and review permissions →](docs/developer-lab.md#give-a-workload-a-small-set-of-tools)

## Upgrading to Kiln

1. Let active runs finish and quit Tart Studio or Tart Library. Move **Kiln.app** to Applications and open it. Only run one version at a time.
2. In **Agent workspaces**, choose **Connect** for each assistant and open a fresh chat. Try `$kiln-hybrid` in Codex or `/kiln-hybrid` in Claude Code. Kiln keeps the `tart-workspaces` server name and skips customized legacy shortcuts.
3. Update scripts to use `/Applications/Kiln.app`. Old `tart-studio://open/` links still work. Put new environment definitions in `.kiln.yml`. Kiln reads `.tart-studio.yml` when the new file is absent. Use [`.kiln-ci.yml` for CI pipelines](docs/local-ci.md#pipeline-files-and-upgrades). Kiln still reads `.tart-ci.yml` if the new file is absent. Saved plans keep their settings.
4. For older clones, run `git remote set-url origin https://github.com/dbbaskette/kiln.git`.

Kiln keeps the original preferences, Keychain service, container disks and CI history in place. Leave the existing **Tart Library** support folder and registry images where they are. macOS may ask you to reapprove Accessibility for [guest sign-in](docs/connections-and-guest-login.md).

## Reference

<details>
<summary><strong>Keyboard shortcuts and files</strong></summary>

<p align="center">
  <img src="docs/images/studio-guide.png" width="518" alt="The searchable Kiln Guide open to the Local CI walkthrough">
</p>

| Shortcut | Action |
| --- | --- |
| ⌃ ⌘ 1 / 2 | Virtual machines / Containers |
| ⌃ ⌘ 3 / 4 | CI / Agents |
| ⌃ ⌘ 5 / 6 / 7 | Develop / Quality / Manage |
| ⌃ ⌘ 8 / 9 | Stacks / Kubernetes |
| ⌘ N | Create a VM, container, build, project, cluster or infrastructure machine in its workspace |
| ⇧ ⌘ I | Import a VM |
| ⌘ K | Search machines, images, projects, runs and tools |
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

[Workflow review and memory measurements](docs/ux-audit.md) · [Verification options](docs/workspace.md#verification) · [Artwork](Resources/ARTWORK.md) · [Design notes](docs/design/2026-10-07-library-redesign.md)

</details>

<details>
<summary>Video credits</summary>

The Kiln overview uses an excerpt from *Happy Beats / Business Moves Vol. 1* by [Sascha Ende](https://ende.app/en/), licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The music was trimmed, faded and mixed with [Kenney](https://kenney.nl/) sound effects (CC0). The app screens show sample data.

</details>

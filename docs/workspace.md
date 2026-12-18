# Kiln workspace reference

[Getting started with Kiln](getting-started.md) has task walkthroughs for every workspace. Open **Help → Kiln Guide** in the current app to find the same instructions offline.

## Find your tools

Press **⌘K** to jump to a VM, container, VM image, repository, recent run or tool. Search for a port number, part of a run ID, an image digest or a phrase like “running Linux”. With an empty search, active jobs, cleanup work and running machines appear first. Use the arrow keys and Return to open a result. **⌘F** filters the current view where supported. Click the Kiln logo or press **⇧⌘0** for **What’s Running**. Press **⌘[** to return. Use **Help → Kiln Guide** for the current screen. Kiln resumes the last workspace on launch.

| Shortcut | Area | What lives here |
| --- | --- | --- |
| ⌃⌘1 | VMs | Local machines, clone families, favorites, VM images and registry |
| ⌃⌘2 | Containers | Linux workloads, terminals, logs, images and [Builds](image-builder.md) |
| ⌃⌘8 | Stacks | Compose projects, Development Kits, Templates and Docker migration |
| ⌃⌘9 | Kubernetes | [Local clusters](cloud-native.md), workloads, services, volumes, Helm, events and topology |
| ⌃⌘3 | CI | Overview, Runs, Failures, Pipelines, Artifacts, GitHub Runners and Checkpoints |
| ⌃⌘4 | Agents | Codex, Claude Code, workspace activity, Skill Library and [MCP tools](developer-lab.md#give-a-workload-a-small-set-of-tools) |
| ⌃⌘5 | Develop | Environments, data services, [Observe, Detective, Mock and Gateway](developer-lab.md) |
| ⌃⌘6 | Quality | Kiln Verify, Security, Performance and Dependencies |
| ⌃⌘7 | Manage | What’s Running, Infrastructure, Resources, Network & Ports, Kiln Secrets and Package Library |

The first four areas run workloads. **Stacks** starts a group of services from Compose. **Kubernetes** manages a local cluster and its namespaces. Use **Containers → Builds** for either destination. The rail groups related areas together and keeps the original keyboard shortcuts.

Select a repository in **CI** to see its runs and **Pipeline** settings. Project-aware tools carry the selection with you. Open **Local CI** for all runs. The initial page retains active jobs, the latest 100 completed runs, outstanding cleanup, pending agent patches and recent project results. Choose **Load older runs** to include earlier history in searches.

**Dashboard** links to patches awaiting review, cleanup and the latest scan with results. **Run CI** lists the available checks. In Local CI, filter the console, follow a running job or copy its run ID from the console menu. The Kiln menu bar shows recent jobs that open directly in run history. **Review cleanup** narrows the list to unfinished local cleanup. Inspect a run before choosing **Retry cleanup**.

![Memory controls with sample values](images/resources-dark.png)

In **Manage → Resources**, the Kiln app figure samples the main process’s physical memory footprint every five seconds while this panel is open. Helper processes, guests and other apps are separate. Reservations are estimated Linux workload budgets for active Kiln jobs. They exclude manual containers, VM desktops and runtime overhead. The limit previews settings until you save. The battery option halves the budget on battery power. For a live stack’s measured guest usage open **Develop → Observe**.

The screenshots in this guide use demonstration data.

[Upgrading to Kiln](../README.md#upgrading-to-kiln) covers existing installations, skills and data locations.

Open [Local CI](local-ci.md) to test a Git checkout, inspect results or configure Trivy. Use [Agent workspaces](agent-workspaces.md) to connect Claude Code or Codex and start tasks from chat. The GitHub runner is optional.

Open **Containers** for Linux services and **Image Library** for the managed registry and Tart bases. For x86-64 Linux tools, choose [AMD64 (Intel)](containers.md#run-an-intel-container) in the container editor. The [container guide](containers.md) covers presets, tag browsing, local ports, mounts, logs, terminals and the bundled runtime.

## Choosing an execution mode

Choose **New VM**. Use **Virtualize** for macOS and ARM Linux. Choose **Emulate** when the operating system itself needs an Intel processor. Switching between these choices in the wizard keeps their settings separate. An existing VM keeps its architecture.

| Goal | Choose | Installer |
| --- | --- | --- |
| Native ARM speed | Virtualize, clear **Enable Intel apps** | Apple silicon IPSW or ARM64 Linux ISO |
| Run some Intel apps inside ARM | Virtualize, leave **Enable Intel apps** selected | Same ARM installer |
| Boot an Intel PC operating system | Emulate | x86-64 ISO |

**Intel apps on ARM.** New installations request compatibility by default. Existing VMs retain their settings. Open **Overview** for status, controls and a setup command to paste in the guest when the Tart Guest Agent is missing. A gallery badge indicates the saved choice. Availability depends on the guest and application.

- On macOS the app tests Rosetta by running an Intel process. If needed, use **Copy Setup Command** in the guest’s Terminal and review Apple’s terms there. Select **Check Again** afterward. Clearing the preference stops checks and leaves Rosetta installed.
- On Linux, Tart attaches the translation share at startup. For opted-in launches, the guest agent tries to mount it read-only under /run and register the interpreter until shutdown. This requires root or passwordless sudo, VirtioFS and binfmt_misc. No packages are installed. Older custom mount tags remain intact. **Registered** confirms the handler, and dynamically linked apps may also require x86-64 libraries. After an in-guest reboot use **Check Again** and **Set Up for This Boot**. See [Apple’s Linux translation guide](https://developer.apple.com/documentation/virtualization/running-intel-binaries-in-linux-vms).

**Emulated PCs.** Install QEMU with `brew install qemu` if needed. Choose Linux, Windows or Other PC, then drop an installer into Configure. Choose UEFI for modern systems, or Legacy BIOS for older installers. This uses software emulation, an optional NAT network and a sparse QCOW2 disk. TPM and Secure Boot are unavailable. macOS uses Virtualize. After installation, shut down, eject the ISO and save. Connect returns to the QEMU display. The installer remains at its original path.

PC data lives under `~/Library/Application Support/Tart Library/Emulated/<UUID>/` by default, or under `$TART_HOME/Emulated/` with a custom Tart home. **Show in Finder** reveals the folder, including the last launch log. Delete moves this folder to the Trash. Tart-only cloning, registry, sharing and agent controls apply to virtualized machines. Search for ARM64, QEMU or Intel to narrow the gallery.

## Using the gallery

Open **Local VMs** and choose **Gallery** or **List**. The library remembers your choice. Select a card or sidebar row for details. Press **⌘0** to switch views. **⌘F** searches names, descriptions, notes, guest operating systems and clone sources. Press Return to open a single match or Escape to clear the search. Stars stay in this Mac’s Kiln preferences. Favorites, Running and Clones filter the library. The running count and allocated resources cover all running local guests, even when a filter hides some of them. These are configured resources, not utilization readings.

Use **Start**, **Resume**, or **Connect** directly in either view. The square Stop button asks for confirmation. To avoid losing unsaved changes, shut down from inside the guest instead. The sidebar keeps clone families together. Inferred relationships remain labeled as likely until confirmed.

## Changing VM artwork

Click the picture in VM details or choose **Artwork…** from a VM’s ellipsis menu. Select one of 12 scenes, click **Choose Image…**, or drop one local image from Finder onto the preview. **Fill** crops the center and **Fit** keeps the whole image visible. Choose **Save** to apply the preview or **Cancel** to leave the current artwork unchanged.

Kiln stores a resized PNG with a longest edge of up to 1,440 pixels in `~/Library/Application Support/Tart Library/Artwork/`. You can move the original. Switching to **Automatic** or another scene and saving removes an unused copy. The original file stays untouched. Artwork belongs to the local library and follows the VM when renamed in the app. Clones start with their own automatic artwork.

## Creating a workspace

In **New VM**, choose a macOS restore image, an ARM Linux installer, a local source or an OCI image. Light, Developer and Build presets set CPU, RAM and disk together for a fresh install. Review the three numbers before creation. A preset sets disk capacity as well as memory.

The Clone sheet suggests the next available name. You can change it before creating the VM. Local clones retain the guest’s contents, including any signed-in sessions on its disk. They can reference the base’s saved login in the host Keychain. Kiln clears the display name, notes, favorite, additional disk attachments and forwarded host ports. Copy shared folders only when the new guest should have the same access, including write access. For local standalone sources, Clone creates an independent disk by default. Advanced offers a Linked Clone for supported macOS bases. Editing the displayed parent leaves the backing image unchanged. To remove that dependency, shut down the VM and [convert the disk](storage.md#convert-a-linked-clone).

## Sending a file

Choose **Send File** on a running VM and select one regular file. The Tart Guest Agent needs to be running in a macOS or Linux guest with a POSIX shell. The file goes to `~/Tart Inbox` for the account running the agent, which can differ from the desktop user. Activity shows the destination. Files with the same name are refused. Use Sharing for whole directories, large transfers that would exceed the two-minute timeout, or ongoing access.

## Devices and networking

Tart 2.43 supports disabling USB accessories and exposing guest virtio socket ports as Unix sockets. Configure USB in Devices and enter comma-separated guest socket ports in Network. Each port creates a `vsock-<port>.sock` in the VM directory while it runs. These are separate from Softnet TCP forwarding rules. Changes apply at the next start.

## Verification

The standard Swift suite runs with disposable local fixtures. Set `TART_GALLERY_RENDER` to an absolute PNG path to render the gallery, list, clone dialog and VM details with sample data in a graphical session. Build the release first to include the mascot and current version from the app bundle. Set `TART_TEST_LIVE_INVENTORY=1` on a Mac with Tart to compare the directory snapshot against Tart. The optional live transfer check accepts only a disposable `tart-workspace-test-*` VM via `TART_TEST_TRANSFER_VM`. It writes a binary fixture in that guest and verifies its contents and duplicate handling. Use the shared macOS test runner and let it stop and remove the clone.


Execution tests use temporary folders. Set `TART_TEST_QEMU=1` for UEFI and BIOS lifecycle tests or `TART_TEST_PC_DISPLAY=1` for a brief native QEMU window. `TART_TEST_BOOT_ISO` accepts a temporary x86-64 ISO and writes a display capture beside it. Inspect the capture to verify boot progress. `TART_TEST_LINUX_TRANSLATION` requires an owned disposable `tart-workspace-linux-test-*` ARM guest launched with the rosetta tag. It registers the guest handler until shutdown. The existing disposable macOS transfer fixture also tests the Intel probe. Always stop and remove test clones after the run.

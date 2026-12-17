# Kiln illustrated manual

**[Getting started with Kiln](getting-started.md)** walks you through each tool and tells you what to check when you finish. The PDF groups complete workflows by capability, starting with VMs, containers and local CI.

[Open the 45-page user manual](../output/pdf/Kiln-User-Guide.pdf) · [Download the PDF](https://raw.githubusercontent.com/dbbaskette/kiln/main/output/pdf/Kiln-User-Guide.pdf)

**New in Kiln 3.0** · [Build a web app with Buildpacks, deploy it locally, test a Kubernetes Job and connect Docker clients](cloud-native.md). The PDF walkthrough starts on page 37.

**Start with the task you want to do.** The pictures show Kiln’s native views with example data. The VM names, job results and package findings are examples. Some older screenshots use previous labels.

[VMs](#virtual-machines) · [Containers](#containers) · [Stacks](#stacks) · [Projects](#projects-and-local-ci) · [Artifacts](#find-a-build-output) · [Agents](#agents) · [Develop](#develop) · [Quality](#quality) · [Manage](#manage) · [Troubleshooting](#troubleshooting)

![The VM library with the workspace rail, filters and machine cards](images/gallery-light.png)

## First launch

1. Install Kiln in Applications. Check the [requirements and signing notes](../README.md#get-started). The VM library uses Tart. Linux containers use Kiln’s packaged runtime. Whole Intel PCs use QEMU.
2. Select an area on the left. The second column lists the tools in that area. Use **⌘K** to search across areas. A search field in a tool filters that view.
3. Choose the smallest environment that matches your task. Try a container for a command or database, a VM for a desktop or system service, or a stack for cooperating machines.
4. Keep personal logins on the host or in a separate interactive VM. A test can read the contents of its guest and any directories you share with it.

![The command palette](images/palette.png)

## Virtual machines

### Install and open an OS

In **VMs → Discover VMs**, choose an installer or published image. A macOS restore file ends in IPSW. Use an ARM64 ISO for native Linux. An OCI VM image is an already prepared disk. A container image with a similar name cannot boot as a VM.

![Discover VM installers](images/discover.png)

For Ubuntu, choose **Quick Install**, Desktop or Server, then a profile. **Clean** starts small. **Developer** adds build tools. **AI Workspace** adds coding clients. **CI Runner** adds a non-root guest agent and build dependencies. **Custom** accepts extra packages and a setup script that runs inside the guest. Choose a local account and save the login. Let setup finish on disk before running guest software updates. More virtual disk space will not enlarge the live installer’s temporary filesystem.

![Ubuntu edition, profile and account setup](images/ubuntu-quick-install.png)

For macOS, use **New VM → Virtualize**, select the restore image and allocate resources. On compatible systems configure the initial account, automatic login and SSH separately. Creation continues in the background. Open ongoing operations to see progress. If both macOS slots are occupied, the job waits for capacity.

| Option | What it runs |
| --- | --- |
| Virtualize | Native ARM operating system |
| Enable Intel apps | Compatible Intel programs inside an ARM guest with translation configured |
| Emulate | A complete Intel PC, including its guest OS, through QEMU |

![Virtualization options](images/virtualize.png)

Use **Discover VMs → Build my Mac** to prepare a stopped Mac from a clean source with Homebrew and the guest agent. Review the provisioning script and any permanent skill copies before building.

![Build my Mac tool selection](images/build-my-mac.png)

**Local VMs** shows local machines, including clones. **Running**, **Favorites** and **Clones** narrow the view. Select a card to inspect it. Start a stopped machine or connect to a running one. Shut down the guest normally before changing its disk, promoting or backing it up. Force stop can lose unsaved work.

![VM details and controls](images/details.png)

Use **Guest login** to save or choose credentials from Keychain. On a clone, choose **Use saved login from** to reuse the base login. Select **Clipboard** in a running VM to check saved, launch and guest status. **Check Guest** inspects the agent. **Repair Clipboard** asks before changing the guest. Try **Paste as Keystrokes** for one line in a focused login field. **Paste Files** sends Finder files to the agent’s **~/Tart Inbox**. Use **Send File** for a file picker or **Sharing** for a host folder. Start with read-only sharing. A write to a read-write share changes your Mac’s file even after a clone is deleted. Check boot media, attached disks, display, network, and shared folders in the VM settings. Click the artwork to personalize a machine.

[Connections, clipboard and login](connections-and-guest-login.md) · [VM workspace and devices](workspace.md) · [Ports](network-ports.md)

### Golden Images, clones and recovery

Prepare the guest, remove private data, shut it down and choose **Image Library → Promote VM**. Review installer ejection. Remove external data disks yourself. Kiln verifies a recovery copy and protects the original. Choose **Verify CI readiness** now or **Check CI readiness** later to test a temporary copy. Use **Clone** for an independent APFS disk. Linked Clone preparation is off by default.

For a separate overlay, choose **Clone → Advanced → Use Linked Clone**. To prepare ahead of time, use **Advanced → Prepare Linked Clones** on a supported Golden version. First use can publish all guest data to the local registry. [Preparation and recovery](golden-images.md#prepare-once-clone-offline)

To keep an existing VM and remove its backing dependency, shut it down and choose **Review storage → Convert to Independent Clone**. Kiln checks data and private space before switching. [Conversion and registry cleanup](storage.md#convert-a-linked-clone)

![Protected images and their clone actions](images/image-library.png)

| Choose | Disk behavior | Use when |
| --- | --- | --- |
| **Clone** | Independent disk. APFS shares unchanged blocks and allocates new ones as you write. | Everyday local work, persistent desktops and CI |
| **Linked Clone** | A private overlay depends on an immutable cached macOS image. | You need a separate overlay or many copies of one prepared version |
| **Disposable Clone** | A temporary local clone removed after shutdown. | One-off testing. Save needed files outside the guest first. |
| **Maintenance Clone** | A working copy associated with its original family. | Update the OS or tools and promote a new version |

![Clone and Linked Clone choices](images/clone.png)

A normal clone needs no registry. If either disk disappears, APFS keeps every block still needed by the other. Kiln separately protects the source version for reset and dependency tracking. **Likely clone** means Kiln inferred a relationship from metadata. A recorded CI parent is exact. Neither a matching name nor a guess authorizes a restore.

**Golden** identifies a protected local template. **Registry** means published. **Cached** is a local download. **Publish to Registry** creates an OCI copy for distribution. Download a published image to use it locally. Removing a tag and clearing its local cache are separate operations. Check linked dependencies before removing either.

### Checkpoints, versions and disk space

In **VMs → Clones**, stop a clone with a recorded version and open **Checkpoints & Reset**. Save a named checkpoint. **Roll Back** restores one of those states. **Reset to Golden** returns to the original version. Neither operation reverses writes to external shares. Kiln saves the previous disk state before a restore.

![A clone’s checkpoints and reset controls](images/snapshots.png)

Use **Promote as New Version** after testing a maintenance clone. **Make Current** affects future choices. Existing clones stay pinned. **Restore as New VM** recovers a verified copy. To retire a version, review dependencies, type its name and confirm moving both filesets to Trash. Emptying Trash is a separate irreversible action.

In **VMs → Storage**, scan first. Capacity is the guest’s maximum disk size. Allocated space includes shared data. Private space estimates the blocks unique to one disk. Do not add every allocated figure to estimate reclaimable storage. Check dependencies and use the supported guest cleanup or stopped-disk maintenance action. A recovery copy on the same disk is useful for rollback but cannot survive loss of that disk.

![Storage inventory](images/storage.png)

[Golden Image lifecycle](golden-images.md) · [Disk maintenance and recovery](storage.md) · [CI readiness](ci-images.md)

## Containers

In **Containers → Container images**, enter a trusted repository, browse tags and pull a version for your architecture. For example, use an Alpine image for shell experiments or PostgreSQL for a local database. Look at the selected platform before downloading. A tag can move. Use a digest for reproducibility.

![Container image browser](images/container-catalog.png)

Create a container from the image. Set its name, command, CPU, memory, mounts and ports. Map a host folder for persistent data. Use Keychain grants for sensitive inputs. Start it, inspect logs, open a terminal and confirm the expected service responds. Recreate a disposable container to test a clean start. Keep the data you care about outside its writable layer.

![Container editor](images/container-editor.png)

Kiln can manage the local OCI registry. Quitting Kiln can stop its process. Published images persist in its data directory. A local pulled image, a registry tag and a running container have different lifetimes. [Container runtime and registry guide](containers.md)

### Build your own image

In **Containers → Builds**, choose **Build Image**. Select a Git checkout and set the source, builder, private inputs and output. Save a profile to reuse it from Terminal. Build history shows versions, elapsed time, cleanup and scan findings. [Build a local image and share settings with the CLI](image-builder.md).

## Stacks

Open **Stacks → Templates** for an example or **Open project** for a trusted Compose file. Review the plan before starting it. Check each image, VM base, published port, writable directory and resource estimate. Resolve unsupported Compose options instead of assuming Docker behavior. Kiln extensions can include VMs alongside containers.

![Stack plan and launch controls](images/stacks.png)

Start the stack, inspect its nodes, run the test and stop it as a unit. For CI, specify the service whose exit determines the result. Keep long-lived data outside disposable hosts. [Compose compatibility, VM extensions and example files](stacks.md)

## Projects and Local CI

**[Follow a first run from a Git folder to a report in Finder](getting-started.md#local-ci)**. Open **Help → Kiln Guide** for the same steps in Kiln. For repository checks, use [`.kiln-ci.yml`](local-ci.md#pipeline-files-and-upgrades).

Choose **Projects** and add a Git folder. Check the detected pipeline before saving. The Dashboard summarizes activity and offers shortcuts. Select the repository before using its project-specific pages.

![Project dashboard](images/dashboard.png)

Select the repository under **Projects → Repositories**, then choose **Pipeline** to choose the environment per step. Quick runs fast checks. Full includes quick steps plus integration checks. Release includes the earlier levels and explicit packaging steps. Set Trivy policy, add services, review the plan and start. Tests use a snapshot of tracked and non-ignored files. Changes made to the guest copy do not edit the checkout.

![Edit a pipeline with separate Linux and macOS bases](images/pipeline.png)

To drive checks from Terminal or a coding agent, use **Projects → your repository → … → Copy CLI Command**. Preview the plan, run it and use the returned ID to wait for cleanup or collect artifacts. [Automate Kiln](cli.md).

Select a run to follow step status, logs, timing and cleanup. **Cancel** requests cleanup. A failed check and a failed cleanup are different problems. Handle a leftover worker before retrying. Use **Reproduce failure** when a saved source snapshot is available. **Checkpoints** stores project state, separately from VM checkpoints.

![Local CI history and logs](images/local-ci.png)

[Complete configuration reference](local-ci.md) · [VM checks and a three-environment example](ci-images.md)

### Find a build output

**Projects → Artifacts** is a project-scoped browser of files produced on this Mac. Select **Browse artifacts** on a finished run to narrow it to that run. Clear the run chip for all runs. Search by filename, path, commit, status or run ID. Sort by newest, largest or name. **Run** goes back to the source job. **Reveal** opens the file’s location. The menu copies a path, filters a run or exports its evidence.

![Artifact browser showing output names, paths, commits and sizes](images/artifacts.png)

Declare outputs relative to the guest working directory. For example, add this to a pipeline with a step that writes the files.

```yaml
artifacts:
  - reports/
  - dist/app.zip
```

The browser indexes up to 250 matching files per run, including declared outputs, screenshots, ZIPs, installers and findings reports. Missing paths are skipped. For a complete view, open **Results** in Finder. Review what you export before sharing it. Removing a run’s stored files removes those outputs.

| What you want | Where to look | Scope |
| --- | --- | --- |
| A ZIP or report from yesterday’s build | Projects → Artifacts | Local run results |
| An npm version or Maven JAR already downloaded | Manage → Package Library | Shared dependency inventory |
| A published VM or container image | Image Library or Container images | OCI repositories and tags |
| A private versioned Maven or npm publishing endpoint | External package repository | Kiln does not host those publication APIs |

### GitHub runner

**Projects → GitHub runner** manages an optional on-demand controller. A local run does not contact GitHub to register a runner. The service monitors explicitly configured jobs, starts disposable guests for matching work and cleans them up. Review the repository, workflow, labels, resource bounds and authorization before enabling. [Setup and policy](runner.md)

![GitHub runner setup and activity](images/github.png)

## Agents

**Agent workspaces** connects Claude Code and Codex. Connect the selected client and start a fresh chat in a trusted checkout. Ask for a change using the installed skill. The first invocation can register the project from the detected plan.

![Agent workspace and prompt examples](images/agent-workspaces.png)

- **Hybrid** edits in the current checkout and checks the result in disposable environments. Try `$kiln-hybrid fix the failing test and run full checks` in Codex or `/kiln-hybrid fix the failing test and run full checks` in Claude Code.
- **Isolated** uses a disposable workspace. Review the proposed patch before applying it.
- **Local** works in the checkout with host permissions. Request verification separately.

In **Skill Library**, inspect the source and contents of a skill before assigning it. Recheck changes before updating. In **MCP tools**, choose a server and allow only the operations a profile needs. Assign the profile to a target and connect a compatible client. Access to a tool is distinct from permission to read a host directory.

![Skill catalog and assignments](images/skill-library.png)
![MCP tool profiles](images/mcp.png)

[Agent commands and troubleshooting](agent-workspaces.md) · [Guest tools and trust](developer-lab.md)

## Develop

1. **Environments** starts a project from its environment configuration. Check ports, startup command, mounts and runtime. Use the template for a first setup.
2. **Data services** lets you inspect the environment’s database. Check the selected target before executing SQL. Take a dump before restoring data.
3. **Mock** simulates a service, including slow and failed responses. **Gateway** gives the app a local address. **Observe** shows requests, traces, logs and resource use. Exercise one request and follow its trace ID.
4. **Detective** helps reproduce or narrow down a failure. Review the selected source and command before starting a bisect.
5. Stop and clean up the environment when finished. Check the idle timer for unattended jobs.

![Environment plan](images/environments.png)

![Project checkpoints and their saved state](images/checkpoints.png)
![Data services and queries](images/data-services.png)
![Developer lab](images/lab.png)

[Walk through a simulated dependency failure](developer-lab.md)

## Quality

**Kiln Verify** combines saved checks and evidence with an optional reviewer. Choose an available client. Inspect the verdict and open findings before acting. **Security** runs Trivy and tracks findings. Report records results. Block new compares with a baseline. Block all enforces unresolved findings. A missing scan is not a clean report.

![Verification report](images/verify.png)
![Security scan](images/security.png)

**Performance** compares timing and budgets. Compare like environments. **Dependencies** shows indexed project requirements, versions and matches. The Package Library answers a different question about bytes stored locally.

![Performance history](images/performance.png)
![Dependency inventory](images/dependencies.png)

[Verification workflow](studio-verify.md) · [Scan policies](local-ci.md#trivy)

## Manage

![Active guests and shortcuts to resource limits and forwarding](images/whats-running.png)

| Page | Use it to |
| --- | --- |
| What’s Running | Identify active workloads, their owners and leftover jobs before cleanup |
| Resources | Reserve memory for macOS, set guest limits, idle timers and replay retention |
| Network & Ports | Review forwarded ports and choose whether peers on the LAN may connect |
| Kiln Secrets | Store credentials in Keychain and grant a named secret to an approved target |
| Package Library | Browse cached versions, inspect origin and scan supported dependencies |

![Guest budgets](images/resources-dark.png)
![Network and ports](images/network-ports.png)

Prefer loopback for a service used only by this Mac. Before sharing with the LAN, confirm the guest service listens on a reachable interface and requires appropriate authentication. Remove the forward when finished. [Network guide](network-ports.md)

Create a secret, grant access to the intended workload and choose the expected file or environment delivery. Avoid logging the value. Container secret bindings do not apply to VM steps. [Secret grants](studio-secrets.md)

![Keychain grants](images/secrets.png)

In **Package Library**, enable host cache sharing if desired. Search for a package or version, filter by ecosystem or findings, and expand a package to compare versions. Check whether a download came from the Mac, Kiln, or both. **Scan Cache** checks supported inventory with Trivy. Separate lockfiles may require several versions. Compiled outputs and installed dependencies still belong to each guest.

![Package inventory](images/packages.png)

[Cache behavior for npm, Maven, pip, Gradle, SwiftPM, Cargo and Go](local-ci.md#package-library)

## Troubleshooting

| Problem | First check |
| --- | --- |
| VM won’t start | Look at current operations, available macOS slots, attached media and free space. Never boot a Golden source directly. |
| CI VM gets an IP but hangs | Agent availability and mount permissions. Boot a clone and follow the [readiness checklist](ci-images.md). |
| Clipboard gives only a filename | Transfer the actual file via Send File or Sharing. |
| Build output missing | Confirm the step produced a declared path, then inspect Results in Finder. |
| Disk usage looks doubled | Compare private and shared blocks. Include recovery copies, caches and Trash in the review. |
| Agent command is absent | Reconnect the client, open a fresh chat and use the explicit shortcut. |
| A job seems to persist | Check What’s Running, the run log and cleanup status before stopping anything. |

[Return to the README](../README.md)

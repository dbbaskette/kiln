# Kiln UX audit

[Read the 2.9 review of all 37 screens](ux-review-2.9.md) · [Try the walkthroughs](getting-started.md)

## Cross-app review · December 2026

| Friction | Change |
| --- | --- |
| Finding the machine behind a forwarded port | Search by port, status, machine name or image. Container selection follows the visible results. |
| Getting from a menu bar job to its output | Open the run directly. Follow or filter the console and copy the run ID. Local log refresh looks up one run instead of enumerating history. |
| Older jobs waiting on a decision | The first history page retains pending patches and incomplete cleanup. Dashboard links to both. |
| Connecting a chat or guest | Copy a complete client-specific example in Agent workspaces. Test a profile on the Mac and run the guest-side check from Connect. |
| Checking cached downloads | Filter by source, ecosystem and finding together. Reopen the last cache report without running a new scan. |

## Kiln 1.6 workflow review · December 2026

The growth problem showed up most clearly at 960 × 640. In the old layout Local CI held 17 tools before the first repository. Six were visible in a compact window. The sample project selected in the detail pane was below the scroll area. That made running an existing pipeline harder than finding a new feature.

### What changed

| Workflow | Problem found | Implemented change |
| --- | --- | --- |
| Switch work | Getting to an agent, secret or scan required knowing where CI kept it | Seven labeled areas, contextual sidebars, a keyboard guide and a [searchable destination list](images/palette.png) |
| Open a repository | Long tools list hid projects and their status | Projects puts repositories just below Dashboard and Local CI. Search by repository in ⌘K |
| Work across tools | Agent and project pickers could drift apart | Shared project selection and links to Verify, tool grants, security reports and pipeline settings |
| Connect an assistant | Setup came after the full list of commands | Sign-in status and connection controls now precede commands. Active tasks and reviewable patches get priority |
| Debug an app | An environment, its data and its request logs were separate tasks | [Environment shortcuts](images/environments.png) open [Observe](images/lab.png), [Mock](images/mock-dark.png) and [Gateway](images/gateway-dark.png) for that project |
| Diagnose a failure | The run log gave little context for a retry | Open [Detective](images/detective-dark.png) on that specific failure. Replays and bisection probes stay out of the baseline picker |
| Manage permissions | Easy to leave an edited form by mistake | Profile and lab navigation warns about unsaved changes. Guest assignment and external tool risks are disclosed before saving |
| Control resource use | Full run history was loaded repeatedly, including by the menu bar | [Resources](images/resources-dark.png) separates app footprint, Linux job reservations and budget. History paging preserves live jobs, cleanup issues and recent project reports |

### Measurements and checks

The comparison used 1,800 synthetic completed runs with six steps each on macOS 27.0.1. Each row uses the median of three new Python helper processes measured with `/usr/bin/time -l`. The full CLI history remains available as the control.

| Status request | JSON bytes | Peak resident memory |
| --- | ---: | ---: |
| Full history | 1,791,602 | 39.9 MiB |
| Main window, 100 recent runs | 47,329 | 25.3 MiB |
| Menu bar, 16 recent summaries | 5,508 | 24.8 MiB |

These are helper measurements. They exclude the SwiftUI app, the VM runtime and guest memory. Live Observe refreshes read one environment by ID. The UI releases run details and log text when leaving project tools. Idle and inactive views refresh less frequently. Guest tool adapters use filesystem notifications and start a handler on request.

The review used native sample-data renders in light and dark, including compact windows. The [navigation map](workspace.md#find-your-tools) lists the new keyboard routes. Automated checks cover route validation, project context, memory calculations, profile revocation, external stdio discovery, replay, mock responses, telemetry and Git bisection. Additional live checks covered the VM inventory, file transfer, Intel compatibility probe, QEMU lifecycle, AMD64 Linux, mounts, networking, registry persistence during a round trip and the guest tool adapter. The final suite ran on macOS 27.0.1, a disposable macOS 27.0 clone and Linux ARM64.

### Remaining checks

- Test actual VoiceOver announcements and focus traversal with a keyboard user. Screen renders alone cannot verify those interactions.
- Exercise a complete task through each signed-in assistant, including profile refresh and external server prompts. Automated tests use local fixtures and avoid paid requests.
- Check installer boot and the native QEMU display with a graphical test session, and test translation inside a dedicated ARM Linux Tart VM.
- Measure extended interactive sessions against a large real library. The per-process measurements above do not establish a whole-app memory ceiling. Status still scans saved records on disk.

## Earlier VM library review · September 2026


Observed in the running macOS app on 2026-09-24, at its 940 px minimum width. Compared with the official UTM, VMware Fusion, and Parallels documentation linked below. This is a product and interaction audit, not a claim that Tart has every feature of those hypervisors.

## What already works

- Local VMs, running VMs, clones, published registry images, and Tart's OCI cache are discoverable without a terminal.
- The selected VM has direct Run, Clone, Publish, Settings, and Sharing actions. A clone can link back to its local parent; new local stacked clones also record a pinned OCI digest.
- Import, export, rename, delete, registry login, and the full Tart command fallback exist. The local registry can be started and stopped in the app.

## Priority 1: remove misleading information and dead ends

| Observation in this app | Recommended behavior | Why |
| --- | --- | --- |
| `Registry images: 1` and `Tart cache: 2` show one published tag plus cached tag and digest rows. The two cache rows refer to the same OCI manifest. | Present one **Image** entity per manifest digest, with `Published locally`, `Cached`, and `tag` badges. Let users expand to see references and locations. Count distinct images, not references. | The current numbers imply extra VMs and duplicate images. This already caused confusion in this project. |
| The stacked test VM reports `Space used: 0 GB` even though its overlay occupies hundreds of MB. | Show `<1 GB` when Tart reports an integer zero, or measure allocated bytes and format adaptively as MB/GB. Separate guest disk capacity, overlay use, and shared base use. Never sum shared bytes across clones. | `0 GB` reads as no storage use. |
| At 940 px, long VM names wrap over two lines in the detail header and truncate almost completely in the list. Three columns leave roughly half the window for details. | First, widen the default window and use a smaller, selectable secondary full name under a concise display name. Then consider a two-pane library with category filters above the list and a wide detail pane. Preserve the local/registry/cache distinction as facets. | Names and lineage are the core navigation data. |
| **New VM → Linux** creates a blank disk, then tells the user to enter `run --disk ...` in Tart commands. | Add an ARM Linux installer ISO picker and a **Create and start installer** action. Save the ISO as a removable run attachment until installation is done; expose Eject afterward. | The current flow stops immediately before the work users came to do. Tart already supports `run --disk`. |
| **New VM** opens on **Clone image** with a hardcoded remote macOS image, and creation options appear only after switching tabs. | Start with a source choice: **Install macOS**, **Install Linux**, **Clone local VM**, **Use OCI image**. Keep source, CPU, memory, disk, sharing, and final review in one guided flow. Do not preselect a large remote download. | Prevents surprising downloads and gives the user one coherent creation path. |

## Priority 2: make clone and registry behavior legible

1. Show **Standalone copy** and **Stacked clone** as cards or radio rows with the actual storage relationship: a standalone clone has its own disk file (initial blocks may be shared by APFS); a stacked clone depends on an immutable OCI base and writes to an overlay. Display the selected source and destination names together in the final step.
2. Before the first local stacked clone, show that Kiln will publish the source, the approximate source size, the local registry destination, and available host space. Subsequent clones should say **Reuse published base** when the source fingerprint matches. The already published `golden-gate:base` image should be linkable to the existing base after a verified match, avoiding another large publication.
3. Show a real operation panel for publish, pull, clone, import, and export: stage, bytes/progress where Tart reports them, elapsed time, cancel when safe, and retry. Keep the operation visible if the sheet closes. Current `TartProcess.run` only displays output after completion, so the static “may take a few minutes” message is weak for a large image.
4. Registry image details should show the immutable digest, tag, cached status, source VM if known, clones using it, and a Copy reference action. A mutable tag selected for cloning should resolve to a digest and record that digest in clone metadata.
5. The registry currently stops on app quit. Make that lifecycle explicit in the Registry view. If the intended product is a host for images, offer a managed background mode and explain whether other Tart processes can pull when the window is closed.

## Priority 3: make VM settings task based

- Replace the current undifferentiated hardware form with **General**, **Compute & display**, **Storage**, **Network**, **Sharing**, and **Boot** sections. Show the current value and units. Validate values before Save and disable unsupported operations for a stacked disk instead of leaving an empty `Disk size (GB)` field.
- Convert “Fit display to window” / “Use fixed display size” into one control that reflects the current state. Place “Generate new MAC address” and “Generate new serial” under an Advanced section with a brief consequence.
- Add network choices Tart already exposes at run time: shared/NAT, host only, bridged interface, and Softnet where available. Add removable disk/ISO attachment and eject to the VM detail or Boot section. Keep advanced flags available without making them the default path.
- Store an optional display name, note, and purpose label (`base`, `test`, etc.) locally. Show these beside the Tart system name and preserve the actual CLI name for commands. Parallels displays VM descriptions in Control Center.
- Offer run modes only when they are applicable. **Suspend** should be paired with launching in Tart's `--suspendable` mode; showing Suspend for every running VM may lead to a failed action.
- Empty states should name the selected filter (“No VMs running”) and offer a relevant next action. “No matching VMs” currently appears even with an empty search.

## Tart CLI coverage to close

The **Tart commands** sheet makes every installed command reachable, but these common tasks still require typing flags instead of using controls: attach/eject an ISO or disk; select networking and port exposure; choose clipboard/audio, VNC, Rosetta, or nested virtualization at launch; pull an image without cloning; run `exec` against a VM; prune caches with a visible storage estimate; log out of a registry; replace a disk; and set first-boot provisioning. Prioritize installer media, networking, and cache management. Keep rare flags in a structured Advanced run sheet.

Do not copy snapshot terminology from Fusion or Parallels. Tart 2.37 has no snapshot or revert subcommand. Clones and exports can support a **save a test copy** workflow, but the UI must not promise live snapshots or rollback.

## Suggested implementation order

1. Correct image identity/counts and storage formatting; fix empty-state wording and long-name layout.
2. Complete Linux installation and removable ISO/disk controls.
3. Add publish/clone progress and link the existing published base to avoid duplicate storage.
4. Rework Settings around tasks and add persistent run options.
5. Add descriptions, preview images if safely captured, and advanced operation controls.

## Product references

- [UTM basics: library, settings, shared folder, and removable media](https://docs.getutm.app/basics/basics/)
- [UTM Linux creation flow](https://docs.getutm.app/guides/debian/)
- [UTM drive behavior](https://docs.getutm.app/settings-apple/drive/)
- [Parallels macOS VM configuration](https://kb.parallels.com/en/128842)
- [Parallels descriptions in Control Center](https://docs.parallels.com/pdfm-ug-26/parallels-desktop-for-mac-26-users-guide/parallels-desktop-preferences-and-virtual-machine-settings/virtual-machine-settings/general-settings)
- [VMware Fusion Virtual Machine Library and Settings](https://knowledge.broadcom.com/external/article/344570)
- [VMware Fusion snapshot behavior](https://knowledge.broadcom.com/external/article/303399)

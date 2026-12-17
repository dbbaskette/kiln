# Kiln navigation review

**17 December 2026 · baseline 3.0.0 (5f5a3fe)**

Kiln feels native in the VM library and in the project run history. Finding the next tool takes too much knowledge of how the app was built. The highest-cost example was the route from a finished image to a running Kubernetes service. It required remembering the image, guessing that clusters lived inside Stacks and finding the right namespace again.

## Baseline assessment

These are qualitative ratings for macOS navigation. They do not measure runtime performance or certify accessibility.

| Dimension | Score out of 4 | Evidence |
| --- | --- | --- |
| Accessibility | 2 | Selection traits and keyboard search worked. Several menus used only an ellipsis, and resource views had no direct keyboard search result. |
| Performance | 3 | The app already suspends much of its polling offscreen. The full repository list was built inside the navigation stack. |
| Appearance | 3 | Consistent SF Symbols and selection colors. Container destinations used separate controls at opposite ends of the window. |
| Platform conventions | 2 | New and Refresh did not follow the visible cluster tool. A back chevron jumped to VMs from unrelated areas. |
| Adaptivity | 2 | Long repository lists displaced key tools. Cluster views depended on a six-segment picker beside a narrow detail pane. |
| **Total** | **12 / 20** | **Significant navigation changes warranted** |

## Findings and changes

| Priority | Where | What got in the way | Change |
| --- | --- | --- | --- |
| P1 | StudioNavigation, StudioMenu | Kubernetes was inside Stacks, last on the rail. | Put VMs, Containers, Stacks and Kubernetes together. Keep existing shortcuts and add ⌃⌘9. Make all six cluster views searchable and directly routable. |
| P1 | CloudDesk, KilnApp | Refresh loaded CI history. Resource changes could only be made inside the detail area. | Refresh the active cluster or infrastructure list. Preserve cluster and namespace across resource views. Provide a view menu when the sidebar is hidden. |
| P1 | LiveWorkloads | An active cluster or Docker Engine could be missed when deciding how to free memory. | Show managed machines and reservations. Separate the loading and unavailable states from a verified empty list. Poll only on the active screen. |
| P1 | ImageBuildHistory, ContainerViews | Successful builds ended at Run or Remove. A manual deploy required identifying the right image again. | Pass the local build to Kubernetes. Match its reference, architecture and digest again before presenting the sheet. Leave the final destination, port and deployment confirmation to the user. |
| P2 | StudioSidebar | Repositories hid artifacts, checkpoints and the GitHub runner. | Place Local CI and its tools above a lazy repository list. |
| P2 | ContainerSidebar | Workloads, images and builds had competing controls and the title always read Containers. | Put the three pages together above saved containers. Keep a compact picker for a collapsed sidebar. |
| P2 | Stacks and Manage | The Compose migration preview was far from Compose. | Move it to Stacks and keep links from Infrastructure and Containers. Keep the same migration URL. |
| P2 | DeveloperLab and Help | Four different empty states looked identical. Detailed help for cluster resources was missing. | Show the selected purpose, offline steps, a success check and an Open action. |
| P2 | KilnApp and CloudDesk | VM commands occupied the footer elsewhere. The back icon implied history. | Scope Tart commands to VMs, label the VM jump honestly and label machine and resource menus. |
| P3 | Search and handoffs | Users had to know internal names such as Data services to find Valkey. | Add task vocabulary and related links, with one owner for each destination. |

## How the nine areas fit

| Area | Primary task | Frequent handoff |
| --- | --- | --- |
| VMs | Discover, create and operate machines. Manage images, clones, favorites and storage. | Check What’s Running for activity beyond VMs. |
| Containers | Start workloads, browse images and build from source. | Deploy a local build to Kubernetes or combine services in Stacks. |
| Stacks | Start a Compose application, analyze a development kit, use a template or preview migration. | Open Data services to get a database recipe. |
| Kubernetes | Operate clusters, workloads, services, volumes, charts, events and topology. | Open Builds for a new image or Infrastructure to manage the guest disk. |
| Projects | Test a repository, inspect the dashboard, restore source, find artifacts and manage GitHub runners. | Review evidence in Quality. |
| Agents | Connect coding assistants and assign skills and MCP tools. | Run independent checks in Verify. |
| Develop | Launch environments, select data services and use Observe, Detective, Mock and Gateway. | Follow a published endpoint to Network & Ports. |
| Quality | Verify changes, scan for findings, review performance and dependencies. | Open artifacts or inspect the package cache. |
| Manage | Inspect running workloads, infrastructure, resources, host ports, secrets and cached packages. | Return to the relevant workload before stopping it. |

## Cluster workspace

![Workloads in the Kubernetes area using a sample development cluster](images/kubernetes-navigation.png)

## Verification and remaining work

- Exercise every permanent destination at 960 × 640 with the native window controls present. Check rail position as the selected destination changes. Discover VMs is a sheet, so the route sweep excludes it.
- Compare the first-use screens with populated fixtures and a dark cluster window. The tests use sample content to avoid capturing a user's inventory.
- Check the offline guide, palette routes, stable shortcut mapping, architecture filtering and resource searches.
- The separate live test used the installed CLI, a real local Node application, Paketo, an ARM64 build clone and a disposable K3s cluster. The manifest matched. One replica became ready and the service returned the editor, its JavaScript and a successful API write and read. The forward closed and Kiln removed the owned guest.
- Manual follow-up should cover VoiceOver traversal, multiwindow menu routing and destructive dialogs. A screenshot does not prove those interactions. The existing PDF documents the released 3.0 layout. Use the bundled guide for this branch.

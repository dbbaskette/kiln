# Kiln 2.9 workflow and UI review

**Method** · Native macOS design review. Web detection does not apply. Baseline 3ae3e7b, 16 December 2026. Reviewed the routes and supporting code, compared SwiftUI renders using test data, and exercised a scratch local pipeline. The host session was locked. The renders establish layout and content. Keyboard focus, permission prompts, VoiceOver behavior and individual guest operations still require hands-on testing.

## Verdict

Kiln’s strongest screen is the repository run view. You can see what ran, whether it passed, whether the guest went away and what to open next. Too many neighboring screens make the user reconstruct those answers. The highest cost comes when the meaning of a selection changes silently. The second is the work required to get from an empty page to a first useful result.

### P1 · Keep the target visible and stable

In **Data services**, switching projects could preserve text and results from the previous database. A query intended for one project could be run on another after confirmation. The editor now belongs to one project, the prompts identify the project, and replacing an active environment clears results and dismisses pending confirmations. A project change drops the draft. Save important SQL outside Kiln.

The same problem showed up in navigation. Choosing a specific OCI image in Find could open the entire catalog because changing pages cleared the filter. Kiln now carries the selected digest across that transition. The CI preview also shows the repository path, so two checkouts with the same name can be distinguished.

### P1 · Give every empty screen an exit

**Local CI** is a cross-project history. A new user expecting a Run button there had to discover that selecting a repository unlocks it. **Stacks** and **Templates** could lead to essentially the same first screen. The guide mostly named the destinations.

Local CI now offers a way to open a repository, Stacks starts with an existing Compose project and Templates starts with a recipe. A searchable [walkthrough](getting-started.md) opens at the current tool. Each topic explains the purpose, the steps and the expected outcome. Where there’s a matching tool, Open navigates there without launching work. The app bundles these instructions for offline use. Screenshots, longer examples and further reading live in the Markdown edition.

![The Local CI walkthrough in Kiln](images/studio-guide.png)

## Screen inventory

Each line records what matters on that screen. Some controls were already working. The review focused on first use, finding the right target again, interpreting status and leaving safely.

| Area and screen | Review and disposition |
| --- | --- |
| VMs · Local VMs | Cards are quick to scan. New users with an empty gallery now get the first-task guide. Long names still compete with the favorite control. |
| Discover VMs | Keep installer choice and guest architecture together. The walkthrough calls out a reboot test so returning to installation media is recognizable. |
| Image Library | The distinction between a protected version, a registry copy and cached backing data matters most before deletion. Show dependency details before reclaiming storage. Selecting a specific base no longer clears it when search resets. |
| Clones | Independent and linked disks have very different cleanup consequences. Keep both the source and storage relationship legible at narrow widths. |
| Favorites | A star filters the library. The guide explains how removing it affects the VM. |
| Running | This filter covers VMs. The walkthrough directs people looking for other workloads to What’s Running. |
| Storage | Keep guest capacity, private allocation and reclaimable bytes separate. Rescan after an operation before reporting savings. |
| Containers · Containers | A web server with a local port makes a good first task. Emphasize that closing a window leaves workloads running. |
| Container images | Search now preserves a specific digest from Find. Verify the selected layer set before replacing a running workload. |
| Builds | New and Refresh follow the active tab. Search includes IDs, revisions and digests. Older history remains reachable when the current page has no match. Improved contrast for build actions. |
| Projects · Dashboard | Useful for triage. A project choice should stay visible while following an issue to a run. |
| Local CI | A repository choice exposes test actions. Preview now identifies the checkout. Review network, secret grants and cleanup separately from a passing result. |
| Checkpoints | Project source recovery and VM disk checkpoints share a term. The guide names both scopes. Label the object in future confirmation dialogs. |
| Artifacts | Changing projects could retain the previous run filter and hide results. Reset stale selection and explain where to reveal files. The browser covers recorded outputs. |
| GitHub runner | Empty state now distinguishes GitHub-dispatched jobs from local checks. Installing a service should never be a prerequisite for trying CI. |
| Agents · Agent workspaces | Start with the prompt in the client. Keep the selected repository, mode and run ID visible through handoff. |
| Skill Library | Review source and scope before granting access. Installation and assignment need separate verification. |
| MCP tools | A server check on the Mac does not establish guest access. The guide includes a recipient-side check. |
| Develop · Environments | Local-only ports are the safest first example. The guide explains when to relaunch. |
| Data services | Fixed project scoping and confirmation context. Test changing environments during a long query in an unlocked session. |
| Developer lab | Previously the parent and a child could both look selected. Highlight the active tool and show its name. Failed loads have a retry action. |
| Observe | Trace filtering is useful but easy to forget. The guide includes returning to all events. |
| Detective | A fresh run and reproducing a saved failure use different sources. Check which revision is available before promising reproduction. |
| Mock | A deliberate 503 with a delay makes the retry behavior observable. Keep real customer data out of fixtures. |
| Gateway | Saving a route and applying it to a guest are separate events. Include reopening the address after relaunch. |
| Quality · Kiln Verify | Reviewers are optional. The first path explains checks-only operation, scope and the base revision. |
| Security | A completed scan may contain findings. Inspect severity and affected files before deciding whether to ship. |
| Performance | Ensure timings are comparable before trusting changes. Repeated runs and consistent guest resources matter. |
| Dependencies | Keep exploratory updates disposable. The guide ends with the lockfile and project tests. |
| Manage · What’s Running | Search recognizes job IDs. Empty searches have a recovery path. Following a job should take you to its run. Resource limits are distinct from live usage. |
| Resources | Use this for budgets. Link back to workloads before increasing limits. |
| Network & Ports | Test both local reachability and removal of sharing. Opening a listener is a separate decision from starting a guest. |
| Kiln Secrets | Name recipients and review grants. Revocation cannot retrieve a secret already copied into a guest. |
| Package Library | Reuse depends on package manager and lockfile. Avoid implying every copy of a dependency disappears. |
| Stacks · Stacks | Open an existing folder first. For a new project, choose templates, visual creation or analysis. |
| Development Kits | Preview the output and review it for local paths before sharing the generated file. |
| Templates | Separate recipe picker. Try Integration check in a disposable folder and confirm service exit and cleanup. |

Other surfaces inspected include the command palette, menu commands, VM inspector, clone and checkpoint dialogs, Linux setup, container editor, pipeline configuration, the four builder tabs and Help. This is coverage of every navigation destination plus selected dialogs. It does not exhaust the permutations of every modal, guest OS or error.

## What still gets in the way

1. **Orientation after a jump.** The rail, sidebar, tabs and command palette offer multiple ways in. A previous-location command would make the return from a job, trace or artifact predictable. Preserve search and selection per destination.
2. **Information density.** Artwork helps distinguish areas, but several banners compete with the primary action. At the smallest supported width, reserve the best contrast for the action, move secondary controls into a menu and keep project names accessible in full.
3. **Progress across tools.** VM Activity, Builds, What’s Running and CI each tell part of the story. Use one job link and a consistent state vocabulary across these views. Keep long build logs next to the selected result when width allows.
4. **Accessibility and editing.** On an unlocked Mac, tab through a first run, switch projects with draft SQL, cancel a restore, use Escape from nested sheets and repeat with VoiceOver, increased contrast and reduced transparency. Check focus returns to the originating control. Preserve per-project drafts if users need to switch frequently.

## Baseline heuristic score

Design judgment on the original screens, from 0 (blocked) to 4 (consistently clear). These scores are a prioritization aid, not measured usability outcomes.

| Heuristic | /4 | Main observation |
| --- | ---: | --- |
| System status | 3 | Good run and cleanup detail, fragmented progress. |
| Familiar terms | 3 | Good VM and container labels, ambiguous checkpoints. |
| User control | 2 | No consistent route back after a jump. |
| Consistency | 2 | Build controls and duplicate navigation states. |
| Error prevention | 2 | Project context could shift under a draft. |
| Recognition | 2 | Repository selection hides key CI controls. |
| Efficiency | 3 | Strong keyboard entry points. |
| Visual hierarchy | 2 | Busy banners, cramped secondary actions. |
| Error recovery | 2 | Empty searches and stalled loads can look final. |
| Help | 1 | The old overview was a map with little task guidance. |
| **Total** | **22/40** | **Two high-priority workflow issues identified.** |

## Regression checks

The navigation tests compare the guide with the tool catalog, validate destinations and exercise context selection and OCI deep links. Native gallery fixtures include empty and populated states, narrow screens, light and dark appearances and a saved image build profile. For a repeatable first-run test, follow [Try a pipeline](getting-started.md#try-a-pipeline-that-produces-a-report) and look for the exact README byte count in Artifacts. Verify cleanup independently of the test status.

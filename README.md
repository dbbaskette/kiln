<h1 align="center">
  <img src="docs/images/kiln.svg" alt="Kiln 1.6 — Agents, VMs, containers and local CI on Apple silicon" width="100%">
</h1>

<p align="center">
  <strong>Give your agent a clean workspace. Test on a fresh Mac. Review before you merge.</strong><br>
  Start in Claude Code or Codex. Kiln runs your checks on macOS or Linux, gathers the results and cleans up the guests.
</p>

<p align="center">
  <a href="#get-started">Get started</a> &nbsp; · &nbsp;
  <a href="#upgrading-to-kiln">Upgrade</a> &nbsp; · &nbsp;
  <a href="#developer-lab">Developer lab</a> &nbsp; · &nbsp;
  <a href="#mcp-tools">MCP tools</a> &nbsp; · &nbsp;
  <a href="#kiln-verify">Kiln Verify</a> &nbsp; · &nbsp;
  <a href="#agent-workspaces">Agent workspaces</a> &nbsp; · &nbsp;
  <a href="#test-before-you-push">Local CI</a> &nbsp; · &nbsp;
  <a href="#kiln-secrets">Secrets</a> &nbsp; · &nbsp;
  <a href="#package-library">Packages</a> &nbsp; · &nbsp;
  <a href="#run-a-container">Containers</a> &nbsp; · &nbsp;
  <a href="#choose-a-virtual-machine">Virtual machines</a> &nbsp; · &nbsp;
  <a href="#reference">Reference</a>
</p>

**Kiln** brings agent workspaces, [Tart](https://tart.run/) virtual machines, Linux containers and local CI together in one native Mac app. Let an agent experiment on a disposable copy, or edit locally and run your saved checks in fresh guests. You can close Kiln and follow the run from chat.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/gallery-dark.png">
  <img src="docs/images/gallery-light.png" alt="The VM gallery groups a QA clone under its macOS base and shows two running desktops with Connect buttons" width="100%">
</picture>

**Find the right tool in a keystroke.** Press **⌘K** and type a repository name, “scan”, “trace”, “bisect” or “RAM”. The seven areas on the left keep machines, projects, agents and diagnostics within reach. [See the navigation map →](docs/workspace.md#find-your-tools)

## Developer lab

**Can your app handle a slow payment API?** Open **Develop → Mock**. Give a route a two-second delay and a 503 response. Launch your app, watch the failed request in **Observe**, then switch the mock to success and retry.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/lab-dark.png">
  <img src="docs/images/lab.png" alt="Developer lab shows a sample environment, its guest memory, HTTP errors and request timeline" width="100%">
</picture>

**Gateway** gives each environment a local address. **Observe** links gateway calls, mock replies and instrumented spans by trace ID. From a failed pipeline, choose **Investigate failure** to compare revisions, replay the saved files or let **Detective** narrow a supported Linux regression to a candidate commit. [Try it with your own app →](docs/developer-lab.md)

## MCP tools

**Choose exactly which tools a workload can call.** Give a coding assistant the latest checks and failure evidence. Let a test container see mock routes. Set a default for an image digest or assign a profile to one Tart VM.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/mcp-dark.png">
  <img src="docs/images/mcp.png" alt="A sample MCP profile grants four tools to three recipients" width="100%">
</picture>

Start with five read-only Kiln tools in **Agents → MCP tools**. You can also connect trusted local stdio servers. External tools execute as your Mac user. Connected chats see every profile assigned to that client. Managed workers use the matching project profile. [Set up a guest and review permissions →](docs/developer-lab.md#give-a-workload-a-small-set-of-tools)

## Kiln Verify

**One assistant writes the change. A fresh session reviews it.** Run a full pipeline and a Trivy scan against the same working files. Open the report to see why the reviewer flagged a line, which checks ran, how long each took and what changed on screen.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/verify-dark.png">
  <img src="docs/images/verify.png" alt="A sample Verify report flags a cancelled file transfer and suggests a regression test" width="100%">
</picture>

| Try it in chat | What happens |
| --- | --- |
| `$kiln-review --reviewer same` | A fresh Codex session reviews your working diff using one subscription. |
| `/kiln-verify --reviewer codex` | Start in Claude Code, run the checks and ask Codex for the review. |
| `$kiln-verify --no-agent` | Run CI and Trivy without launching a reviewer. |

Use `/` in Claude Code or `$` in Codex. [Connect your client](#connect-once) once. In **Quality → Kiln Verify → Settings**, choose a reviewer, review depth and focus areas. Start manually or opt into review after a managed task or before a merge through Kiln skills. [Configure visual checks, benchmarks and proposed fixes →](docs/studio-verify.md)

## Your project dashboard

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/dashboard-dark.png">
  <img src="docs/images/dashboard.png" alt="Project dashboard with guest capacity, run times, security status and recent activity" width="100%">
</picture>

- **Try a risky upgrade.** Save a checkpoint, test npm or Maven upgrades in a guest, then inspect the resulting lockfile or POM in Artifacts.
- **Reproduce yesterday’s failure.** Launch the saved source and pipeline in new guests even after your checkout moves on.
- **Preview a full stack.** Give Kiln an app command and a port. Add PostgreSQL and Redis, seed the database, browse the app locally and let the stack shut down when idle.
- **Keep an eye on your Mac.** Open **Manage → Resources** to see the app’s own footprint, check guest reservations and set a memory budget. Turn on completion alerts and jump to recent runs from the menu bar.

[Build your first environment and explore the project tools →](docs/studio-verify.md#development-environments)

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

**No project setup in the UI.** Your first workspace shortcut saves the checks on this Mac when the task starts. Previewing a plan alone saves nothing.

**Look for a run ID.** A workspace shortcut asks your assistant to preview the saved checks and start a separate worker through Kiln’s local MCP server. The run ID confirms the launch. An ordinary bug report alone leaves the choice of tools to the assistant.

| Mode | Claude Code | Codex | What changes on your Mac |
| --- | --- | --- | --- |
| 🌗 **Hybrid** · default | `/kiln-hybrid` | `$kiln-hybrid` | The worker edits your checkout through scoped file tools. Full CI then tests a snapshot. Edits remain if checks fail. |
| 🧊 **Isolated** | `/kiln-isolated` | `$kiln-isolated` | The worker edits a guest copy. Ask it to run tests explicitly. Review the patch before applying it. |
| 💻 **Local** | `/kiln-local` | `$kiln-local` | The worker uses its normal CLI tools in your checkout. You choose when to run checks. |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/agent-workspaces-dark.png">
  <img src="docs/images/agent-workspaces.png" width="100%" alt="Agent workspaces shows copyable commands, client sign-in status and review shortcuts">
</picture>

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

### Connect once

1. [Install Kiln](#get-started), then sign in to [Claude Code](https://code.claude.com/docs/en/overview) or [Codex CLI](https://developers.openai.com/codex/cli/) with `claude auth login` or `codex login`.
2. In **Agents → Agent workspaces**, select the client and choose **Connect**. This installs personal skills and registers the local server. [Terminal setup](docs/agent-workspaces.md#set-up-once) works too.
3. Start a fresh chat in a trusted Git checkout with at least one commit. Your first task automatically adds the project to Local CI using its `.tart-ci.yml` or detected tests. Existing projects keep their saved settings. Include the details in your command because the worker receives the task text only.

Ask your assistant to check or cancel a run by ID, even after reopening the chat in the same client and project. For an isolated change, open **Workspace activity → Review changes** to apply or discard the patch.

> [!NOTE]
> The CLI stays signed in on your Mac. The worker may send prompts, code and tool output to your provider and uses your plan allowance. [How access, checks and cleanup work](docs/agent-workspaces.md)

## Get started

For the full app, use an **Apple silicon Mac with macOS 26+ and Xcode 26+**. Skip the Homebrew step if you already have Tart. If you have a checkout, run the last two commands from its root.

```sh
brew install openai/tools/tart
git clone https://github.com/dbbaskette/kiln.git
cd kiln
./scripts/build-app.sh
open dist
```

Drag **Kiln.app** into **Applications** and open it there. Connect your assistants after moving the app so their shortcuts point to the installed copy. The first build downloads Swift dependencies and [verifies the Linux kernel and guest runtime](docs/containers.md#build-and-runtime-sources).

| Try this first | Where to go |
| --- | --- |
| 🖥️ Connect to an existing desktop | **Running → Connect**. Kiln finds VMs started outside the app. |
| 🌐 Preview a folder of HTML | **Containers → New… → Use preset → Web server**. [Mount the folder and open your site](#run-a-container). |
| 🧪 Test uncommitted changes | **Projects → Add Project**. Review the commands, save, then choose **Quick Test**. |
| ✨ Ask for a fix in chat | **Agents → Agent workspaces**. Connect your client once, then [try a command](#agent-workspaces). |

The VM interface targets macOS 13+. Containers and the managed registry require macOS 26+. You can use the library and run local CI without a coding assistant or a GitHub runner.

**Find your way around Kiln 1.6.** Click the pastry to open the Kiln Guide. Jump from a running VM to a failing test, or open Agent workspaces to review a patch.

<p align="center">
  <img src="docs/images/studio-guide.png" width="518" alt="The Kiln Guide with the seven destinations and their keyboard shortcuts">
</p>

## Upgrading to Kiln

1. Let active runs finish and quit Tart Studio or Tart Library. Move **Kiln.app** to Applications and open it. Only run one version at a time.
2. In **Agent workspaces**, choose **Connect** for each assistant and open a fresh chat. Try `$kiln-hybrid` in Codex or `/kiln-hybrid` in Claude Code. Kiln keeps the `tart-workspaces` server name and skips customized legacy shortcuts.
3. Update scripts to use `/Applications/Kiln.app`. Old `tart-studio://open/` links still work. Put new environment definitions in `.kiln.yml`. Kiln reads `.tart-studio.yml` when the new file is absent. CI pipelines still use `.tart-ci.yml`.
4. For older clones, run `git remote set-url origin https://github.com/dbbaskette/kiln.git`.

Kiln keeps the original preferences, Keychain service, container disks and CI history in place. Leave the existing **Tart Library** support folder and registry images where they are. macOS may ask you to reapprove Accessibility for [guest sign-in](docs/connections-and-guest-login.md).

## Test before you push

Would your tests still pass without that package you installed six months ago? **Local CI** copies your working files, including uncommitted changes and non-ignored new files, into fresh guests. Each step gets its own copy. The run keeps its logs, reports and a fingerprint of the files it tested.

<img src="docs/images/local-ci.png" width="100%" alt="A Full CI run with a Trivy report, ARM64 unit tests, AMD64 Redis integration and a macOS installer check. Cleanup is verified.">

| Choose | What runs |
| --- | --- |
| ⚡ **Quick Test** | Fast checks with optional dependency caches. |
| 🧪 **Full CI** | Quick checks plus integration and OS tests. Bring up temporary PostgreSQL or Redis services as needed. |
| 📦 **Release Test** | Full CI plus explicit packaging steps. Collect the artifacts under **Results**. |
| 🛡️ **Scan** | A standalone Trivy scan of working files. Choose **Report**, **Block new** or **Block all** for automatic scans. The default is **Off**. |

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
ci="/Applications/Kiln.app/Contents/Resources/CI/tart_ci.py"
"$ci" plan "$PWD" full
"$ci" run "$PWD" quick
"$ci" latest "$PWD"
```

</details>

**What you need** · Local CI uses Xcode’s Python 3 and system Ruby for YAML. Linux checks use the bundled engine. Mac checks also require Node.js, the shared `macos-test-suite` runner and a stopped, clean Tart base with the guest agent and any tools your tests need.

**When GitHub should start the job** · The optional [GitHub runner](docs/runner.md) handles approved Actions jobs on demand. It holds zero worker VMs while idle. A local run leaves GitHub’s required checks unchanged.

[Build a pipeline](docs/local-ci.md) · [See this repository’s checks](.tart-ci.yml) · [Configure Trivy](docs/local-ci.md#trivy) · [Read the assistant skill](skills/kiln/SKILL.md)

## Kiln Secrets

**One Keychain item can serve your dev container, a local build and a Hybrid check.** Give each workload access separately. Rotate the credential once and restart the workloads that use it. The reference in your project stays the same.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/secrets-dark.png">
  <img src="docs/images/secrets.png" alt="Kiln Secrets showing a shared npm credential, its expiration and access for a container and a local pipeline" width="100%">
</picture>

Open **Manage → Kiln Secrets** to generate a password or import selected names from a `.env` file. In a Linux container or pipeline step, open **Secrets → Attach**. Choose a memory-backed file or an environment variable. Grant access only to trusted code. For unattended jobs, check Keychain access first.

[Try a disposable password, migrate a project and set up agent permissions](docs/studio-secrets.md)

## Security

Open **Quality → Security** and pick a project or **Scan folder** for a Git checkout you haven’t registered. Select a scan to see what changed. Click **New**, **Existing**, **Resolved** or **Accepted** to narrow the list. To defer a finding, record a reason and an expiration date.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/security-dark.png">
  <img src="docs/images/security.png" alt="Security view comparing two scans with a finding in each category" width="100%">
</picture>

**Block new** lets you adopt Trivy in a project with a backlog. The first completed scan establishes a baseline. Subsequent regressions stay blocked on retries until fixed or temporarily accepted. [Learn how comparisons and exceptions work](docs/local-ci.md#trivy).

## Package Library

**Give every build a clean disk and a head start.** Two projects can use the same Maven release without downloading it twice. In a two-project test on Apple silicon, the first build fetched 76 files from Maven Central. A fresh container served all 76 from the Mac on the second build.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/packages-dark.png">
  <img src="docs/images/packages.png" alt="Package Library with a shared storage breakdown, npm and Maven version groups, and a filter for Trivy findings" width="100%">
</picture>

Open **Manage → Package Library** to see public tarballs from Hybrid’s npm lockfile tool and Maven Central downloads from Kiln’s Maven 3.9 pipelines. Search by name, version or advisory ID. Expand a package to copy a coordinate, or sort by size before clearing a cache under **Manage**. **Scan Cache** checks every indexed version in both shared stores for known high and critical vulnerabilities. **Findings** shows exact version matches from saved project and cache reports. An empty list says nothing about unscanned dependencies.

Downloads persist after Kiln quits. The Maven mirror runs only during a build. [See which builds share downloads and how to opt out](docs/local-ci.md#package-library).

## Run a container

Preview a site and watch requests arrive in the same window. Kiln bundles [Apple Containerization](https://github.com/apple/containerization), a Linux kernel and the guest init system. Docker Desktop and Apple’s separate `container` CLI are optional.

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

Test an installer on a fresh copy of macOS, run Intel tools on ARM, or reconnect to a desktop you started from Terminal.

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

1. **Clone a stopped base.** Choose **Standalone** for an independent disk. On macOS 27+, **Stacked** creates a writable overlay backed by an immutable macOS OCI image. Kiln can publish the base and pin its digest.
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
| ⌃ ⌘ 1 / 2 | Virtual machines / Containers |
| ⌃ ⌘ 3 / 4 | Local CI / Agent workspaces |
| ⌃ ⌘ 5 / 6 / 7 | Develop / Quality / Manage |
| ⌘ N | Create a VM in VMs, a container in Containers, or add a project in other areas |
| ⇧ ⌘ I | Import a VM |
| ⌘ K | Find a tool or project |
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

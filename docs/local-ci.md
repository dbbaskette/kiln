# Local CI in Kiln

New to Kiln? [Run a first check and find its output](getting-started.md#runs). Use **CI → Overview** to see all jobs. Select a repository to edit its pipeline and start checks.

Choose **CI → Add Project** to review a trusted Git checkout. For an existing project use **Edit Pipeline** or **… → Regenerate from project**. Review the diff before replacing checks. Kiln reads manifests and proposes checks without running them. Saving writes `.kiln-ci.yml` in the working tree. You decide when to commit. A first [agent task](agent-workspaces.md) can still register a checkout without writing a file.

![Pipeline editor with Trivy policy, a cache switch and platform pickers](images/pipeline.png)

## Which button should I use?

| Action | Source | What runs |
| --- | --- | --- |
| Quick Test | Working files, including edits | Steps marked Quick + |
| Full CI | Working files | Quick checks followed by Full + checks |
| Release Test | Working files | Full CI followed by explicit release checks. No automatic publishing. |
| Scan | Working files | A standalone Trivy filesystem scan |
| GitHub runner | The workflow's checkout | Approved Actions jobs requesting a configured self-hosted label |

Use Quick Test while editing. Use Full CI before pushing. A push or PR starts GitHub CI only if its workflow specifies that event. The Actions controller can be off for all four local actions. Passing locally never changes a PR check.

Start local runs from the app, Terminal or a connected assistant. The queue serializes local runs across windows. Each run takes its own copy when submitted. The copy includes Git-tracked files and non-ignored untracked files. It excludes Git metadata, rejects external symlinks and does not expand submodules. Avoid changing the checkout during capture. A commit plus a working-file fingerprint identifies what was tested. Rerunning tests takes a new snapshot.

Choose **All runs** to search local jobs, previous Mac test suite runs, and GitHub worker records. **Issues** filters unsuccessful runs. The console shows the latest output. **Results** opens that run's folder. Recycled means the GitHub worker was removed. Check the workflow in GitHub for its test result. An old status file alone never counts as a live service.

### When both macOS slots are busy

Kiln’s local macOS steps, Mac builds and macOS Stack guests check capacity before boot. A waiting job reports **Waiting for a macOS VM slot** and checks again every two seconds. The existing job timeout and cancellation controls still apply. Open **Activity** with **⌘⇧A** to see which guests are running. Cancel a CI job from its run page.

Desktop requests run in submission order. An installation with first boot enabled keeps priority for its own first boot. Local jobs coordinate startup with the desktop through a shared lock and have their own queue. An independent Tart command, an external runner or another virtualization app can still start a guest outside Kiln. Kiln leaves those guests running.

### Verify and reproduce

[Kiln Verify](studio-verify.md) adds a full run with a Trivy report, optional independent review and visual or performance checks. Ordinary Quick, Full and Release runs retain eligible failed source snapshots locally for seven days by default. Review **Resources** to disable retention before testing sensitive projects. Explicit checkpoints persist separately. **Reproduce** tests the saved inputs. A new ordinary run captures current files. Long-running development environments have a separate lease and count against the Linux memory budget.

## Pipeline files and upgrades

Use `.kiln-ci.yml` at the Git root for checks. The separate `.kiln.yml` describes a development environment, and `kiln.build.yaml` stores image build profiles. A project can use all three. [See Kiln’s own pipeline](../.kiln-ci.yml).

- CI, Verify and agent workspaces read the current `.kiln-ci.yml` before each new run. Review changes on a new branch before granting access to secrets. History, Keychain grants and the selected Mac and Linux VM bases stay local.
- Kiln reads `.tart-ci.yml` when the current file is absent. Saving an older pipeline creates `.kiln-ci.yml` and leaves the original untouched. Remove the legacy file from Git when all clients support the new name.
- A project without either file can use an existing local plan or basic automatic detection. Use **Edit Pipeline** to keep those checks and save them to the repository. **Regenerate from project** proposes replacements from scratch.
- A broken file, symlink or missing file after registration with a repository pipeline stops execution. Repair or restore the file. If the editor reports a concurrent change, reopen it before saving. Changed settings can reformat YAML and remove comments.

### Generate and review

1. Review the stage counts and commands. Quick runs portable checks when available. Full adds tests and service integrations. Release adds local build or package commands when detected. Inspect project scripts for side effects.
2. Check the proposed images, ports and connection variables. Kiln looks for dependencies in common manifests, Compose files and Spring test settings. A dependency can be optional. Remove unused services and add missing ones. Kafka uses private container DNS and requires a Linux container for the test step.
3. Review Trivy (Report by default) and dependency caching. For Swift and custom VM scripts choose a clean stopped VM on this Mac. Keep literal credentials out of service settings.
4. Choose **Create .kiln-ci.yml** or confirm **Save Changes**. Preview the result with `kiln --json ci plan --mode full`.

For automation use `kiln ci`. The low-level command is now `CI/kiln_ci.py`. The former `CI/tart_ci.py` forwards to it. Use `KILN_CI_HOME` to override the local job store, `KILN_CI_BASE` for the default Mac base and `KILN_CI_SUITE` for a compatible VM runner. Nonempty Kiln variables take priority over their old `TART_CI_*` equivalents. Leave these unset for the standard installation. Tart’s own `TART_HOME` and VM disks are unchanged.

## Define a pipeline

Kiln recognizes common Node, Python, Go, Rust, Gradle, Maven, SwiftPM and guest-script layouts. Review any suggested commands. A repository can supply a `.kiln-ci.yml` file. JSON works too. Use **Pipeline** to edit checks, service presets, scanning and caching. **Advanced** exposes commands, image tags, memory, CPU and artifact paths. The base, security policy and cache switch are controlled by the fields above the editor. Use the project menu to reveal the file in Finder. JSON copied from the menu includes your local VM settings.

```yaml
base: Golden Gate
linuxBase: Ubuntu Server
cache: true
security: report
timeout: 1800
services:
  postgres:
    image: postgres:17
    port: 5432
  redis:
    image: redis:8
    port: 6379
steps:
  - name: Unit tests
    platform: arm64
    image: node:22-bookworm
    services: false
    run: npm ci && npm test
  - name: API integration
    platform: arm64
    when: full
    image: node:22-bookworm
    memory: 2048
    cpus: 2
    run: npm ci && npm run integration
  - name: Linux service
    platform: linux-vm
    when: full
    run: systemctl is-active multi-user.target
  - name: Mac installer
    platform: macos
    when: release
    run: bash scripts/check-installer.sh
artifacts:
  - reports/
```

Adapt the scripts to your repository. Set `platform: amd64` for Linux x86-64 applications via Rosetta. A VM step accepts either a shell command in `run` or a path in `guest`. A guest script uses the shared suite's read-only source and writable results mounts and writes PASS to `result.txt` on success. Mac resources come from the base. Each step gets a fresh guest and a fresh copy of source, so install dependencies in each step. For a build and test that need the same directory, use a single multiline shell command. Standard shell exit status applies. Use explicit checks for pipelines and background processes.

- Linux container checks require the bundled engine on Apple silicon, macOS 26+, an image with `/bin/sh`, and common shell utilities. Each has a disposable 4 GiB sparse disk. Use `$CI_RESULTS` for reports and large outputs. The sidebar hides CI-owned containers to prevent accidental edits.
- VM checks use the bundled runner adapted from macos-test-suite. They require Tart, Node.js and a stopped base with a working guest agent. Set KILN_CI_SUITE only for a compatible custom runner. See [guest setup and clone lifecycle](ci-images.md).
- Jobs have network access. Use trusted repositories and images, synthetic data, and bases without personal sign-ins. Services start on first use, persist through the run and stop during cleanup. Put `services: false` on steps that do not need them. The built-in PostgreSQL images use a TCP readiness probe inside the database container. The Redis and Valkey presets check an authenticated PING. Custom images must accept TCP connections. Check application-level readiness in your test if necessary.
- Use `WEB_HOST` and `WEB_PORT` for a service named web, or the corresponding uppercase name for any other service. Linux test containers share the job’s private network with their services. A Tart VM uses a temporary port on its VM network bridge. The relay accepts traffic from that guest IP. No LAN port is published. This does not isolate a guest from the rest of your network.
- In **Add service → PostgreSQL**, choose 16 or 17 with optional pgvector. The corresponding pipeline service name is `postgres`. Use `image: pgvector/pgvector:pg16` for version 16 with vector support, then run `CREATE EXTENSION IF NOT EXISTS vector` in your test database. For an unsaved check use [ci exec --service pgvector:16](cli.md).
- The postgres preset supplies `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE` and a generated `PGPASSWORD`. Redis uses `REDIS_HOST`, `REDIS_PORT` and a generated `REDIS_PASSWORD` with the default command. Service `env` accepts a string map and `command` accepts an argument array. Never save production credentials in pipeline files.
- Most Linux dependency directories are scoped to the project, step settings and recognized root lockfiles. Use **Clear dependency cache** when needed. A reused directory does not guarantee a package cache hit. The scanner database is shared separately. Image tags can change. Pin immutable image references when reproducibility matters.
- Local timeouts range from 10 to 7200 seconds. The underlying guest runner has its own limits. Cancel requests and failures stop subsequent steps. Cleanup removes owned disks and temporary source while keeping logs and reports. If interrupted, inspect the run and retry cleanup. Recovery refuses live jobs and unrelated containers. If a Mac clone remains, check its exact name and ownership in the runner log before removing it.

## Package Library

Open **Manage → Package Library**. **Prefer Mac caches for Local CI** is off by default. Turn it on once per Mac to share public downloads with eligible Linux containers, disposable macOS clones and Hybrid’s npm lockfile helper. Leave dependency caching enabled in **Pipeline**. The setting applies to future steps. It leaves existing guests, GitHub runners and your Mac’s package-manager settings alone.

### Storage and cleanup

Open **Storage & limits** or run `kiln --json package storage` for a read-only preview of shared downloads, project working caches, potential duplicate npm stores and the Trivy database. Managed space uses allocated file sizes. Filesystem sharing and compression can affect the space actually reclaimed.

Kiln reads matching Mac artifacts first, then its own downloads, then public upstream sources. When a matching file appears on the Mac later, Kiln compares the bytes on the next request and removes the identical Kiln payload. The Mac copy stays read-only. SwiftPM still uses an independent public mirror.

By default Kiln retires managed caches unused for 30 days and targets 2 GiB. Adjust either limit independently or select **No expiry** and **No limit** to disable automatic cleanup. After a job or guest session ends, cleanup waits for an idle queue, completed recovery and no active package sessions. It removes expired downloads and whole working cache directories, then the least recently used items until under budget. The legacy Maven and npm stores are each managed as a unit. Native Mac caches, scanner data, image layers, usage statistics and run results stay separate.

**Clean now** applies the saved limits and also checks for redundant npm-only working caches within each project. Kiln compares content keys for the preview and verifies SHA-512 hashes in both copies at cleanup. It keeps the newer cache and removes the older matching directory including its logs and index. Cache warming and dependency trials respect the project's cache choice.

### Connect your own guest

Enable **Share public packages from this Mac** before launch. New interactive Tart clones start with package sharing off, even when the source VM has it enabled. Each launch gets its own connection. For a VM, use Shared networking with suspension off and start it from Kiln. For a container, enable networking and leave Kiln Secrets detached. Select **Connect a guest** for copyable commands.

| Guest | Run in a fresh shell inside the guest |
| --- | --- |
| macOS VM | `. '/Volumes/My Shared Files/KilnPackages/setup.sh'` |
| Linux VM | Mount Tart’s shared directories if needed, then source `KilnPackages/setup.sh` under the mount |
| Linux container | `. /kiln-packages/setup.sh` |

Run your usual install or build command in that shell. Closing the shell resets its environment. Start a new session after a guest restart. Only the setup directory is mounted read-only. A temporary HTTP endpoint on the Mac’s private bridge checks the guest IP and a random session token. It closes when the step or guest ends. Keep session URLs out of logs and source control.

### What gets reused

Kiln looks up requested artifacts on demand, so the library shows packages guests have used. It does not crawl your home folder. Registry metadata and verification can require the internet even on a cache hit. Public payloads use HTTPS upstream. The guest cannot write to the Mac’s cache through this endpoint.

| Manager | Public source and supported Mac locations |
| --- | --- |
| npm | npm registry tarballs in `~/.npm/_cacache`. Hybrid returns canonical registry links. Ordinary guest installs omit registry URLs from new lockfiles. |
| Maven | Central releases in `~/.m2/repository`. Use Maven 3.9+ for temporary settings. Snapshots and mutable metadata stay online. |
| Gradle | Central repositories via a temporary init script. Also checks [Gradle’s artifact store](https://docs.gradle.org/current/userguide/dependency_caching.html) in `~/.gradle/caches/modules-2/files-2.1`. Maven and Gradle share each Central URL. |
| pip | PyPI wheels and source distributions from the HTTP v2 cache under `~/Library/Caches/pip` or `~/.cache/pip`. Locally built wheels stay private. |
| SwiftPM | Public HTTPS GitHub dependencies. A matching bare repository in `~/Library/Caches/org.swift.swiftpm/repositories` can seed an independent [read-only Git mirror](https://git-scm.com/docs/git-http-backend). Public refs refresh after 30 minutes on the next request. Binary targets and SSH URLs use the normal client. |
| Cargo | [crates.io sparse index](https://doc.rust-lang.org/cargo/reference/registry-index.html) and verified crate archives from `~/.cargo/registry/cache/index.crates.io-*`. |
| Go | Public [Go module proxy](https://go.dev/ref/mod#module-proxy) downloads from `~/go/pkg/mod/cache/download`. Kiln checks module sums when reusing local files. The Go client keeps checksum verification enabled. |

Kiln checks local bytes against upstream digests and falls back to a public download when a candidate fails verification. Transfers are limited to 512 MiB per artifact. Kiln keeps missing files in `CI/package-pool` under its Application Support directory. It can also read existing Kiln npm and Maven downloads. Compiled outputs, installed modules, extracted files, guest-side working caches and private dependencies stay separate. A Swift mirror can use additional disk so the guest sees only public Git history.

### Scope and controls

- **CI** detects package commands in steps and small macOS guest scripts. Indirect commands inside other scripts may need an explicit step. Protected steps, scanner steps and projects with `cache: false` skip sharing. Kiln respects common overrides including project `.npmrc`, Cargo config, SwiftPM mirrors and Maven settings flags.
- **Public dependencies only.** Package names can be sent to public registries. Leave sharing off for private registries, authenticated workflows and custom mirrors. npm’s automatic audit upload is disabled in a shared shell. Use **Scan Cache** or run an explicit audit outside the shared shell. A temporary setup can override guest settings for the life of the shell.
- **Sharing off** keeps the original project caches, Maven 3.9 Central mirror and Hybrid npm lockfile cache. Disable dependency caching in **Pipeline** to bypass those stores too.
- **Bytes reused** counts repeat transfers. **Kiln storage** excludes native Mac files. A **Mac** badge marks packages last served from your Mac, and **Mixed** marks packages with more than one source. Refresh after command-line runs. Search by name, version or advisory ID.
- **Scan Cache** builds a CycloneDX inventory of indexed packages across filters. Trivy checks for high and critical vulnerabilities. An incomplete inventory report cannot replace the baseline. **Findings** matches exact names and versions in saved reports. A Git mirror records a HEAD revision, which may differ from the version a project selected. Scan the project’s lockfiles too. No findings does not establish safety.
- Search by ecosystem, package, version, finding or source. Try `pip wheel Mac` or `npm HIGH`. **Last cache report** reopens the latest completed cache scan when available. The report reflects the inventory at scan time.
- **Manage** clears Kiln-owned downloads and usage history for the selected source when idle. It leaves Mac caches, project caches and Trivy data in place. A Central file shared by Maven and Gradle is counted under the first source that indexed it.

The local CLI supports `"$ci" packages`, `"$ci" package-sharing enable`, `"$ci" package-sharing disable` and `"$ci" clear-packages pip`. Substitute any manager name from the table. Clearing takes effect immediately.

## Keychain credentials

Open **Manage → Kiln Secrets** to create a credential, then attach its reference to a Linux step. Local CI, development environments and managed agent checks have separate grants. Protected steps skip package caches. [See the YAML examples and access checklist](studio-secrets.md#use-in-a-project).

## Trivy

In Codex run `$kiln-scan`, in Claude Code run `/kiln-scan`, or use `"$ci" run "$PWD" scan` at the Git root. The CLI returns totals by severity and the first 50 findings, with the full summary in `results/01/findings.json`. The scan works without registration or a test command.

Open **Quality → Security**. Pick a project and choose **Scan now**, use **Scan folder** on a trusted Git checkout without registration, or choose **Package Library** for the shared cache. From a project, **Scan** opens the same view. **Review findings** opens a specific report from run history.

The **Policy** button opens Pipeline. These settings apply to Full CI and Release Test. Quick Test skips scanning. Standalone project scans still evaluate a saved blocking policy.

| Policy | Behavior |
| --- | --- |
| **Off** (`off`) | Default. Only run a scan on request. |
| **Report** (`report`) | Show findings and continue. |
| **Block new** (`block-new`) | The first completed report establishes a baseline. Stop when an unaccepted finding appears that was absent from the last report. Repeating a blocked scan keeps the regression blocked. |
| **Block all** (`block`) | Stop on any unaccepted high or critical finding. |

**New** means absent from the previous completed scan for that checkout or the shared cache. The first report lists everything as new. **Existing** means present in both reports, which can include a still-blocking regression. **Resolved** means absent from this report. An incomplete scanner run fails without replacing the comparison. A completed scan that blocks CI still counts as a report.

**Accept risk** on the latest report requires a reason and a future expiration. Decisions apply to this Mac and source, scoped by rule, severity, target, package, installed version and occurrence. Secret findings also use the reported start line when available. No secret values are used for matching. Acceptances expire automatically, can be revoked, and end when the finding disappears. Re-scan to evaluate a changed decision. Completed job outcomes stay unchanged. Cache exceptions never exempt a project.

The CLI also supports `"$ci" scan-cache` and `"$ci" security RUN_ID`. A scan returns counts of changed and blocked findings. Review a report for the full list, including resolved findings. Keep reasons free of sensitive information. Decisions and reports are stored locally in the CI support folder.

The scanner uses the [Trivy 0.77.0 release](https://github.com/aquasecurity/trivy/releases/tag/v0.77.0) in its own Linux container. It downloads databases and checks the source tree for dependency vulnerabilities, secrets and misconfiguration. The saved findings summary lists file paths, rule IDs, severity, packages and fixes where available. It omits secret matches. This is a [filesystem scan](https://trivy.dev/docs/latest/target/filesystem/). It does not scan Git history, running hosts or arbitrary remote systems. Database and image downloads need network access. Logs and raw test outputs may contain sensitive material. Inspect them before sharing.

## Coding assistants and Terminal

Open [**Agents → Agent workspaces**](agent-workspaces.md) to connect Codex or Claude Code. Start tasks in chat with `$kiln-hybrid` or `/kiln-hybrid`. Use the [general skill](../skills/kiln/SKILL.md) to inspect pipelines, run checks and summarize failures in your existing chat. Existing custom skills are preserved.

Use **Local CI → … → Copy CLI Command** for the selected project. The [CLI reference](cli.md) includes one-off guest checks, retry IDs, workspace tasks, exit codes and a Python harness.

```sh
export PATH="/Applications/Kiln.app/Contents/Resources/CI:$PATH"
kiln --json ci plan --mode full
kiln --json ci run --mode full
kiln --json ci latest
kiln --json run list
```

A preview saves nothing. A normal run saves newly detected checks without overwriting existing settings. Local plans, logs and results live in `~/Library/Application Support/Tart Library/CI`. These actions do not require GitHub credentials.

For lower-level scripts, set `ci="/Applications/Kiln.app/Contents/Resources/CI/kiln_ci.py"` before using the examples above.

## Optional GitHub runner service

The app bundles the on-demand controller from local-ci-service revision `b407f0e` and recognizes the existing user LaunchAgent. There is one service, separate from the app window. Its lifecycle, repository list and history appear under **GitHub runner**. The agent continues to monitor when the app quits if enabled. It normally uses one VM at a time and none while idle. Both Linux and Mac Actions jobs continue to use ephemeral Tart VMs. Local Linux jobs can use containers without registering any runner.

Use a reviewed machine-local allowlist at `~/.local/share/local-ci-service/config.json`. An update can reuse the previous installed allowlist in `app/config.json`. The file is never read from an incoming PR. Review the [configuration schema](../CI/Runner/configuration.py) and [service guide](runner.md). Stop an idle controller before updating. Installation stays disabled until you choose Start. Enabling it requires an existing authorized GitHub CLI login, Python 3.10+, appropriate test bases and dedicated workflow labels. No GitHub runner binaries, account tokens or personal allowlists ship in the app.

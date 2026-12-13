# Local CI in Kiln

Your first [agent task](agent-workspaces.md) automatically registers its trusted Git checkout and saves the detected pipeline. To configure a project manually, use **Projects → Add Project**. Review the detected commands, choose a clean stopped base for Mac checks, and save. The app keeps the plan on this Mac. It never commits your settings, registers the repository with GitHub or starts a job just because you opened a folder.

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

### Verify and reproduce

[Kiln Verify](studio-verify.md) adds a full run with a Trivy report, optional independent review and visual or performance checks. Ordinary Quick, Full and Release runs retain eligible failed source snapshots locally for seven days by default. Review **Resources** to disable retention before testing sensitive projects. Explicit checkpoints persist separately. **Reproduce** tests the saved inputs. A new ordinary run captures current files. Long-running development environments have a separate lease and count against the Linux memory budget.

## Define a pipeline

Kiln recognizes common Node, Python, Go, Rust, Gradle, Maven, SwiftPM and guest-script layouts. Review any suggested commands. A repository can supply a `.tart-ci.yml` file. JSON works too. Use **Pipeline** to edit checks, service presets, scanning and caching. **Advanced** exposes commands, image tags, memory, CPU and artifact paths. The base, security policy and cache switch are controlled by the fields above the editor. Use the project menu to copy the complete JSON or reimport after changing the file. Local edits to the stored plan survive a branch switch.

```yaml
base: tanzu-brand-golden-gate-base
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
  - name: Mac installer
    platform: macos
    when: release
    run: bash scripts/check-installer.sh
artifacts:
  - reports/
```

Adapt the scripts to your repository. Set `platform: amd64` for Linux x86-64 applications via Rosetta. A Mac step accepts either a shell command in `run` or a path in `guest`. A guest script uses the shared suite's read-only source and writable results mounts and writes PASS to `result.txt` on success. Mac resources come from the base. Each step gets a fresh guest and a fresh copy of source, so install dependencies in each step. For a build and test that need the same directory, use a single multiline shell command. Standard shell exit status applies. Use explicit checks for pipelines and background processes.

- Linux checks require the bundled engine on Apple silicon, macOS 26+, an image with `/bin/sh`, and common shell utilities. Each has a disposable 4 GiB sparse disk. Use `$CI_RESULTS` for reports and large outputs. The sidebar hides CI-owned containers to prevent accidental edits.
- Mac checks require Tart, Node, a stopped test base with Tart Guest Agent, and the shared runner at `~/Projects/macos-test-suite/scripts/tart-test-vm.sh` or `TART_CI_SUITE`. The project’s own Swift build needs a base with full Xcode. Installing Kiln does not provision Xcode or modify bases.
- Jobs have network access. Use trusted repositories and images, synthetic data, and bases without personal sign-ins. Services start on first use, persist through the run and stop during cleanup. Put `services: false` on steps that do not need them. A TCP listener must respond before the step starts. Check application-level readiness in your test if necessary.
- Use `WEB_HOST` and `WEB_PORT` for a service named web, or the corresponding uppercase name for any other service. Each client gets a temporary port bound to its VM network bridge. The relay accepts traffic from that guest IP. No LAN port is published. This does not isolate a guest from the rest of your network.
- The postgres preset supplies `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE` and a generated `PGPASSWORD`. Redis uses `REDIS_HOST`, `REDIS_PORT` and a generated `REDIS_PASSWORD` with the default command. Service `env` accepts a string map and `command` accepts an argument array. Never save production credentials in pipeline files.
- Most Linux dependency directories are scoped to the project, step settings and recognized root lockfiles. Use **Clear dependency cache** when needed. A reused directory does not guarantee a package cache hit. The scanner database is shared separately. Image tags can change. Pin immutable image references when reproducibility matters.
- Local timeouts range from 10 to 7200 seconds. The underlying guest runner has its own limits. Cancel requests and failures stop subsequent steps. Cleanup removes owned disks and temporary source while keeping logs and reports. If interrupted, inspect the run and retry cleanup. Recovery refuses live jobs and unrelated containers. If a Mac clone remains, check its exact name and ownership in the runner log before removing it.

## Package Library

Open **Manage → Package Library** to inspect public downloads across projects. Expand rows to see the cached versions, dates and sizes or copy an npm specifier or Maven coordinate. The storage bar includes index data and registry metadata. Use **Refresh** after a command-line run.

The Hybrid npm helper has a separate shared cache for public registry metadata and tarballs under `CI/cache/public-npm/node22`. Only the lockfile helper mounts it. A temporary relay on the guest’s private bridge forwards HTTPS to `registry.npmjs.org:443` and closes after each operation. The guest verifies the registry certificate. Version lookups query npm online and clean installs reuse cached downloads. No installed modules are shared. Setting `cache: false` bypasses it. Regular npm test steps keep their own project caches.

For Maven, leave caching enabled and use Kiln’s suggested image.

```yaml
cache: true
steps:
  - name: Maven tests
    image: maven:3.9-eclipse-temurin-21
    run: mvn -B verify
```

Kiln generates temporary Maven settings for official Maven 3.9 image tags. Only Central is mirrored. The guest reads over HTTP on its private VM bridge. Kiln accepts requests only from the current guest, retrieves files over HTTPS from Maven Central and keeps one copy per release path under `CI/cache/public-maven/central`. The guest never mounts that directory. Checksums, POMs and JARs count as separate files in the step’s hit and download totals. Snapshots and repository metadata are fetched fresh. Locally installed artifacts stay in the disposable guest. The mirror shuts down on exit.

Other images, steps specifying custom Maven settings or `MAVEN_ARGS`, and projects with `.mvn/maven.config` retain project-scoped caches. Set `cache: false` or turn off dependency caching in **Pipeline** to bypass both public stores. macOS guests and GitHub runner VMs use their own tools.

**Scan Cache** builds a temporary CycloneDX inventory from all indexed npm tarballs and Maven releases, even when filtered. Trivy checks known high and critical vulnerabilities in those versions. Kiln verifies that every expected name and version appears in the scanner output. Empty inventories and incomplete reports do not replace the baseline. The scanner sees the inventory and its own database. It never mounts or executes the archives. This check excludes project-private caches, registry metadata, the Mac’s own package directories, secrets and malware.

**Findings** matches the exact package and installed version from the latest cache scan and each project’s latest saved Trivy scan. Run a new scan to include version details in older reports. Run **Scan Cache** again after downloads change. A resolved finding may mean a version left the cache.

Use **Manage** to clear npm or Maven downloads for all projects when jobs are idle. This leaves project caches, the Trivy database and your Mac’s own package directories alone. The CLI supports `"$ci" packages`, `"$ci" clear-packages npm` and `"$ci" clear-packages Maven`. The clear commands delete the selected shared downloads immediately.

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

```sh
ci="/Applications/Kiln.app/Contents/Resources/CI/tart_ci.py"
"$ci" detect "$PWD"
"$ci" add "$PWD"
"$ci" plan "$PWD" full
"$ci" run "$PWD" quick
"$ci" latest "$PWD"
"$ci" status
```

Commands emit JSON. Use the ID returned by a run for `logs`, `artifacts`, `cancel` and `recover`. Use a project directory or ID for `plan`, `run`, `latest`, `clear-cache` and `forget`. Exit codes are 0 for success, 1 for a non-passing run and 2 for command errors. Local plans, logs and results live in `~/Library/Application Support/Tart Library/CI`. A report-only scan can succeed with findings. These local actions do not require GitHub credentials.

## Optional GitHub runner service

The app bundles the on-demand controller from local-ci-service revision `b407f0e` and recognizes the existing user LaunchAgent. There is one service, separate from the app window. Its lifecycle, repository list and history appear under **GitHub runner**. The agent continues to monitor when the app quits if enabled. It normally uses one VM at a time and none while idle. Both Linux and Mac Actions jobs continue to use ephemeral Tart VMs. Local Linux jobs can use containers without registering any runner.

Use a reviewed machine-local allowlist at `~/.local/share/local-ci-service/config.json`. An update can reuse the previous installed allowlist in `app/config.json`. The file is never read from an incoming PR. Review the [configuration schema](../CI/Runner/configuration.py) and [service guide](runner.md). Stop an idle controller before updating. Installation stays disabled until you choose Start. Enabling it requires an existing authorized GitHub CLI login, Python 3.10+, appropriate test bases and dedicated workflow labels. No GitHub runner binaries, account tokens or personal allowlists ship in the app.

# Kiln Verify and project tools

Open **Quality → Kiln Verify**, choose a trusted project and describe the expected result. Use `HEAD` for working changes. For committed work, enter the commit where your branch split from its target. Verify compares that base with the captured working files, including staged and non-ignored untracked changes.

![Example of a review requesting a change](images/verify.png)

## Choose the right run

| Action | What it does |
| --- | --- |
| Review only | Starts a fresh read-only review of a filtered diff. Requires a signed-in reviewer. |
| Verify | Runs Full CI with Trivy, project visual and benchmark steps if configured, and the selected review. |
| No agent | Runs the checks without sending a review request. Networked guests may still fetch packages and images. |
| Scan | Runs [Trivy](local-ci.md#trivy) alone from Security, Package Library or chat. |

Select **Settings** for global defaults or an independent project policy. Choose **Use global defaults** to remove an override. The **Author** field identifies who wrote the change. Select Human for your own work.

- **Automatic** prefers the other signed-in provider, then a fresh session on the author’s provider. For a human author it prefers Codex, then Claude Code. With no provider ready, Verify reports checks only. An explicitly selected unavailable provider fails.
- **Same agent** needs Codex or Claude Code as author. A new session works with a single subscription. Choose a named provider for a human author.
- **Quick**, **Standard** and **Comprehensive** change review guidance and limit the diff to 20,000, 75,000 or 180,000 characters. Select the relevant areas, such as correctness, security, performance, UI or requirements. Oversized, private, binary or linked content can leave gaps. The Files tab identifies omissions. An agent review with omissions cannot pass.
- **Manual** is the default. **After managed task** verifies a successful workspace task in a separate run. Hybrid runs its own checks first. Isolated review uses the proposed patch on a copy. **Before merge** applies through the Kiln skills and the local `merge-check` command. Git and GitHub can still be used independently. Keep all required remote gates.
- **Propose automatic fixes** lets the original agent propose exact edits to eligible changed text files after a review requests changes. Full Verify can run one to three rounds on a disposable copy. This is unavailable for human authors, review-only runs and isolated patches. A proposed fix stays in `proposal.patch`. Inspect it and rerun on your actual checkout before merging.

**Data sharing.** A reviewer uses the Mac CLI subscription and receives your requirements, a filtered diff and selected evidence, including check names and findings. A correction request may include whole eligible text files. Redaction is limited. Keep secrets out of source and prompts. Screenshots stay local unless you enable sharing, which sends up to six images. A session may consume plan allowance. Use **No agent** when sharing is inappropriate. The app never puts subscription credentials in the test guest.

## Run from chat or Terminal

[Connect the skills](agent-workspaces.md#set-up-once). Try `$kiln-review --reviewer same --focus correctness,security Check cancellation during export` or `/kiln-verify --no-agent`. Both commands accept `--author`, `--reviewer`, `--depth` and `--focus`. Supply a base when reviewing commits. The CLI can use a saved project or detect checks from a trusted checkout. A review alone can run without a pipeline.

```sh
ci="/Applications/Kiln.app/Contents/Resources/CI/kiln_ci.py"
"$ci" verify-policy "$PWD"
echo '{"author":"human","options":{"reviewer":"none"}}' | "$ci" verify "$PWD"
echo '{"author":"codex","reviewOnly":true,"options":{"reviewer":"same"}}' | "$ci" verify "$PWD"
```

For a clean pull request checkout, fetch the target and use the actual merge base. A disabled merge policy returns `required: false` without testing. An enabled policy runs Full Verify. Match the verified commit to the PR head before merging.

```sh
base=$(git merge-base origin/main HEAD) &&
printf '{"author":"human","base":"%s"}\n' "$base" | "$ci" merge-check "$PWD"
```

Inspect the overall status, cleanup, skipped checks and `verification.json` in Results. A favorable review cannot override a failed check or a changed checkout. Full Verify enables report-only Trivy when the pipeline has security off. Configure a [blocking policy](local-ci.md#trivy) to fail on findings. **Export** creates a local folder with artifacts and a SHA-256 manifest. Inspect files and traces for sensitive information before sharing.

## Browser and native checks

Choose the project tab in Verify settings. Under Visual verification, enter a server command such as `npm ci && npm run dev -- --host 0.0.0.0` and its guest URL, such as `http://127.0.0.1:5173/`. Kiln starts Chromium inside a disposable Playwright Linux guest and captures desktop, tablet and mobile views, a trace and axe accessibility findings. A project may supply `scripts/ci/studio-journey.cjs` to interact with the page before each screenshot.

```js
module.exports = async ({ page, name }) => {
  await page.getByRole("link", { name: "Catalog" }).click()
  await page.getByRole("heading", { name: "Products" }).waitFor()
  if (name === "mobile") await page.getByLabel("Menu").click()
}
```

A failed journey fails the step. Overflow, axe findings and screenshot changes are advisory. Review the images before accepting a baseline. Kiln compares PNG bytes, so dynamic content can cause changes. For Mac apps specify a guest command that generates consistently named PNGs under `$CI_RESULTS`. This requires the [macOS runner](local-ci.md) and an appropriately configured base.

The benchmark command uses the first ordinary Full CI step’s guest settings with a fresh copy. Include setup in the command. The budget covers the entire checks phase including startup, excluding the review. Zero disables the limit. Performance shows historical job and benchmark durations.

## Development environments

[Developer lab](developer-lab.md) adds local routes, request traces and API fixtures for these environments.

Add a `.kiln.yml` file at the Git root. Adjust the runtime, command and port for your app.

```yaml
environment:
  services: ['postgres:17', 'redis:8']
  application:
    runtime: node:22-bookworm
    command: npm ci && npm run dev -- --host 0.0.0.0
    port: 5173
    memory: 2048
  lifecycle:
    idleTimeout: 30m
```

**Develop → Environments → Launch environment** runs the saved working files in a guest. Optional `application.migrations` runs before the app command. Configure the app for `PGHOST`, `PGPORT`, `PGUSER`, `PGPASSWORD`, `PGDATABASE` or `REDIS_HOST`, `REDIS_PORT` and `REDIS_PASSWORD`. Bind to all interfaces inside the guest. Restart to pick up host edits.

Kiln publishes a Mac loopback port by default. Choose [network access](network-ports.md) before launch to share only the app gateway for that session. Use the numeric URL if your browser cannot resolve the project’s `.localhost` alias. HTTPS uses a temporary self-signed certificate and leaves system trust unchanged. The connection list keeps the initial method and time of the last 20 connections. App logs can contain more. Traffic and database use extend the idle timer. **Stop and clean up** removes the owned guests. The timer can also stop a stack after the window closes.

**Data services** works with a running `postgres` service and Homebrew libpq. Inspect tables, load example SQL, execute your own statements or save a dump. A dump contains private development data. Restore a saved dump to a fresh project database. Kiln checks its digest and runs the import in a transaction.

## Keep useful results, release the guests

- **Checkpoints** save the Git-listed working files and pipeline. Test a saved copy or export it to a new folder. The original checkout stays untouched. Save database dumps separately. Changes in external APIs, package repositories and mutable image tags can affect replays.
- **Investigate failure → Reproduce** uses a failed Quick, Full or Release run’s source and plan. The default retention period is seven days. Expired copies are pruned on a later overview or capture. Kiln skips automatic capture for recognized private paths. Disable retention in Resources for sensitive work. Explicit snapshots, dumps, exports, logs and evidence persist in `~/Library/Application Support/Tart Library/CI`.
- **Dependencies** indexes root npm lockfiles with a packages map and declared Maven POM coordinates. Filter multiple versions or exact scan matches and export CycloneDX. This inventory cannot resolve all Maven properties or transitive dependencies. **Warm cache** uses Node 22 or Maven 3.9 in a guest. **Dependency Doctor** runs `npm update` and tests, or Maven’s latest-releases goal and verify. Check the generated files in Artifacts. Review available versions separately for major npm upgrades.
- **Manage → Resources** limits estimated Linux guest memory, reserves headroom and can halve the budget on battery. A job over budget fails before launch. Ordinary CI is serialized. Development stacks have separate leases. Mac VM memory comes from the base. Retry cleanup only for interrupted Kiln-owned runs.
- **Menu bar** shows active and recent runs. Opt into completion notifications in Resources. Press **⌘ K** to navigate. In Shortcuts, use Open URLs with `kiln://open/verify`, `kiln://open/dashboard` or `kiln://open/data-services`. These links only open pages.

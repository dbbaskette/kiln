# Agent workspaces

Start with a command in the chat you already have open. The command loads a skill that asks **tart-workspaces**, a local MCP server, to preview the project and start a separate worker using the same client. The launch happens when the server accepts `workspace_start`. Look for a **run ID**. A preview or an ordinary message alone starts nothing.

## Set up once

1. Install [Codex CLI](https://developers.openai.com/codex/cli/) or [Claude Code](https://code.claude.com/docs/en/overview) on your Mac. Sign in using `codex login` or `claude auth login`. The worker checks for subscription sign-in and leaves credentials with the official client. Provider policies, plan limits and extra usage settings apply. Prompts, code and tool results can reach the provider.
2. With Kiln installed in Applications, open **Agents → Agent workspaces**. Select a client and choose **Connect**. You can also run the matching command below in Terminal. Each installs the three mode shortcuts, kiln-scan, kiln-review, kiln-verify and the general kiln skill, then registers a user-level stdio MCP server through the official CLI. No listening network port or idle VM is needed.
3. Start a fresh chat in a trusted Git checkout with at least one commit. Invoke a shortcut with your task. The first launch adds the checkout to **Local CI** automatically. The app can stay closed.

Kiln uses an existing saved plan first. For a new project it reads `.tart-ci.yml` or detects tests, including standalone Node and Python tests in `tests/` and one level of subprojects. The standalone Node check installs `jq` in the guest when tracked shell scripts under `scripts/` or `tests/` use it. A preview with `registration: on_start` leaves the project list alone. Starting the task saves the plan locally. A changed plan needs a new preview. If detection fails, the shortcut can use documented test commands or ask for the missing command in chat. Use **Pipeline** to change the saved checks later. Automatic registration never enables GitHub Actions.


```sh
ci="/Applications/Kiln.app/Contents/Resources/CI/tart_ci.py"
"$ci" connect claude
"$ci" connect codex
```

## Moving from Tart Studio or Tart Library

Open **Kiln → Agent workspaces** and select **Connect** for each previously configured client. Kiln recognizes the standard user-level server at the old Applications path. It installs seven Kiln skills and archives unmodified legacy shortcuts under `~/.claude/tart-backups/` or `~/.codex/tart-backups/`. A customized skill stays in place. If a registration conflicts, review your client configuration before changing it. Restart the client to reload the tools.

## What to type

| Mode | Claude Code | Codex |
| --- | --- | --- |
| Hybrid | `/kiln-hybrid` | `$kiln-hybrid` |
| Isolated | `/kiln-isolated` | `$kiln-isolated` |
| Local | `/kiln-local` | `$kiln-local` |

Append your task on the same line. For example, `/kiln-hybrid Fix the import bug and add a regression test`. Use a self-contained request because the new worker receives the task, not the whole parent conversation. The originating assistant retains its own tools and permissions. Use `/kiln` or `$kiln` for ordinary CI questions without launching another coding agent.

The assistant previews mode and checks through `workspace_plan`, then submits the task once. Ask it to wait, check status, cancel, or inspect a patch by run ID. An active run can continue after disconnect. A new chat in the same client can use the same project and run ID. A plan expires in 15 minutes or when the connection closes. A new plan produces a new ID. Check the previous run before resubmitting. The client can prompt for permission to use MCP. The five default chat tools cannot apply patches, administer host resources, change GitHub settings or overwrite saved pipelines.

**Optional profiles.** In **Agents → MCP tools**, choose a project, select tools and assign Codex or Claude Code. Connected chats see every profile assigned to their client. Managed workers get just the matching project profile, including in Hybrid and Isolated. Local executables run as your Mac user. Remote tools receive arguments over HTTPS. Both may change files or contact services outside the usual mode restrictions. Review these grants before launching workers. [Profile and guest setup](developer-lab.md#give-a-workload-a-small-set-of-tools).

If commands are missing, restart your client and check `claude mcp get tart-workspaces` or `codex mcp get tart-workspaces`. Use **Recheck** to refresh the status. To disconnect use `claude mcp remove tart-workspaces -s user` or `codex mcp remove tart-workspaces`. This leaves personal skills and existing runs intact.

### Kiln Verify

Connect again after upgrading and start a fresh chat. The seven skills include the general `kiln` guide, three workspace commands, `kiln-scan` and two new commands.

| Goal | Claude Code | Codex |
| --- | --- | --- |
| Fresh read-only review | `/kiln-review --reviewer same` | `$kiln-review --reviewer same` |
| Checks and optional review | `/kiln-verify` | `$kiln-verify` |
| Checks without a reviewer | `/kiln-verify --no-agent` | `$kiln-verify --no-agent` |

These two shortcuts use the installed CLI directly. Include requirements and specify the original author if needed. A managed task can return a separate `verifyID` and `verifyStatus` when automatic verification is enabled. Read the child report before starting another job. [Settings, data sharing and limitations](studio-verify.md).

### Standalone scan

Use `$kiln-scan` or `/kiln-scan` on its own. The assistant runs the [local Trivy scan](local-ci.md#trivy) directly. This needs no additional CLI worker and saves no project settings. For existing projects the saved security policy applies. Otherwise Kiln uses the checkout’s pipeline policy if present. The command prints counts and up to 50 findings with the path to the full filtered report.

## Pick where a new task runs

**Hybrid** is the default. The host CLI starts in an empty run directory with project access through a task-specific stdio MCP server. It can list, read, create and edit checkout text files up to 1 MiB. Choose Quick Test, Full CI, Release Test or Trivy where configured. After successful tool use and CLI exit, the runner snapshots the edited worktree and runs those checks. A failure or cancellation leaves local edits in place. Use a follow-up task to fix failures.

**Local** starts the CLI in your checkout using its normal local tools and permissions. No checks are appended. Noninteractive clients may decline commands requiring approval. Use Local only when you want host access.

For public npm dependencies, Hybrid can check each standalone `package.json` against the registry’s latest tags. After editing the manifest it can regenerate a v2 or v3 lockfile and run `npm ci` with lifecycle scripts disabled. The helper uses temporary Node 22 guests, sends package names to the public registry and receives no personal npm configuration. An existing lockfile is replaced only after verification. The manifest edit itself remains if resolution fails. For npm workspaces, overrides, custom registries or other package managers, choose a suitable Isolated environment.

**Isolated** gives the client one default project tool, a shell inside the guest. By default the first saved step supplies the image, architecture and resources or Mac base. Ask for a different saved environment by name. Its saved command, cache and services are skipped. Choose a guest with Git, /bin/sh and your build tools, such as python:3.13-bookworm or a clean Mac base with command line tools. Ask explicitly for any tests. Commands start at the root of the same writable copy. A fresh Git baseline captures the starting files without host history. Successful task completion alone does not establish that tests passed.

The source snapshot includes uncommitted changes and non-ignored untracked files. Isolated filters symlinks, common private filenames and client settings before mounting the snapshot read-only. Hybrid file tools also restrict these paths. Normal CI checks still use the [standard snapshot rules](local-ci.md). These filters cannot recognize every secret. Keep private data outside the project. Use clean bases without personal accounts. Guests have network access and a writable results folder. Use trusted projects and images only.

For Codex, Hybrid and Isolated enable the CLI’s bundled Code Mode host so models can call Kiln tools. The worker’s host shell stays disabled. If the CLI reports a missing `codex-code-mode-host`, update or reinstall the full Codex CLI distribution. Kiln sets the flag for each worker, so you can leave your global Codex configuration unchanged.

Restricted modes disable native project tools for the launched CLI and scope the MCP server to one task. They do not sandbox the entire host CLI or override administrator policies. CLI capabilities can change. Tool discovery was tested with Codex 0.171.0 and Claude Code 2.1.323. Update the CLI if it rejects launch options.

## Review and cleanup

Open a recent task from **Agent workspaces** or select a run in project history. **Cancel** requests shutdown. The shared CI queue serializes tasks. Timeouts use the saved pipeline limit, with an additional 30-minute Mac guest runner limit. Inspect any interrupted run and use **Retry cleanup** after confirming inactivity. No background pool is created.

**Review changes** shows an isolated task’s proposed text patch. **Apply changes** verifies the reviewed digest, original commit, working-file fingerprint and Git applicability. It updates the checkout without staging or committing. If your files changed, inspect Results and reconcile manually. **Discard** closes the proposal. Raw results, including the original guest diff, logs and prompts, stay in the private run directory. Review before sharing. Binary, link and oversized patches require manual inspection. The in-app review limit is 4 MiB.

## Terminal

Run only for a task you want to submit to the signed-in client. Pass JSON on stdin from a registered project root.

```sh
ci="/Applications/Kiln.app/Contents/Resources/CI/tart_ci.py"
"$ci" clients
"$ci" plan "$PWD" full
printf '%s\n' '{"client":"claude","prompt":"Add a regression test for empty projects.","mode":"hybrid","check":"full"}' | "$ci" workspace "$PWD"
"$ci" latest "$PWD"
```

Use client `codex` or `claude`. Omitting mode selects Hybrid. Isolated takes a zero-based `step` from the saved pipeline. Use `patch RUN_ID` to inspect a proposal. Prefer reviewing and confirming it in the app. The CLI also accepts `apply RUN_ID` and `discard RUN_ID` with the reviewed digest on stdin. Use `logs`, `artifacts` and `cancel` with the run ID. Workspace exit status is 0 for successful completion, 1 for a failed run and 2 for invalid input or other command errors.

# Agent workspaces

Tart Library starts the official Codex or Claude Code CLI on your Mac. Each launch is a new, single task. It has its own prompt and does not inherit a conversation open in another app. The GitHub runner can stay off.

## Set up once

1. Install a current [Codex CLI](https://developers.openai.com/codex/cli/) or [Claude Code](https://code.claude.com/docs/en/overview). The app looks in Homebrew, standard system paths, Node version directories under `~/.nvm`, and `~/.local/bin`.
2. In Terminal, run `codex login` with ChatGPT or `claude auth login` with your Claude account. Select **Recheck** after signing in. Tart Library checks the CLI login method locally and refuses unrecognized or API-key logins. It leaves account credentials with the client. Plan limits, extra usage settings and your provider’s data policies still apply. Prompts, code and tool results can reach the provider.
3. In **Local CI → Add Project**, select the root of a trusted Git checkout with at least one commit. Review and save the [pipeline](local-ci.md). Ensure the checks actually run on the platforms you need.
4. Choose **New task** on that project, or **Agent workspaces** in the sidebar. Select a client and mode, enter a task and confirm the destination.

## Work from a chat you already have open

Install **Assistant skills** for the desired client and start a fresh session in the project directory. Claude Code uses `/tart-library`. Codex uses `$tart-library`. Try “Use Hybrid. Add a regression test, run Full CI through Tart Library and report the first failure and cleanup status.”

This guides the current chat. It cannot restrict that chat's permissions or change its configuration. To check where execution happened, look for a new run under the project in **Local CI**. Inspect the platform for each step and the cleanup indicator. A normal host test command will not appear there.

## Pick where a new task runs

**Hybrid** is preselected. The host CLI starts in an empty run directory with project access through a task-specific stdio MCP server. It can list, read, create and edit checkout text files up to 1 MiB. Choose Quick Test, Full CI, Release Test or Trivy where configured. After successful tool use and CLI exit, the runner snapshots the edited worktree and runs those checks. A failure or cancellation leaves local edits in place. Use a follow-up task to fix failures.

**Local** starts the CLI in your checkout using its normal local tools and permissions. No checks are appended. Noninteractive clients may decline commands requiring approval. Use Local only when you want host access.

**Isolated** gives the client one project tool, a shell inside the guest. The selected pipeline step supplies the image, architecture and resources or Mac base. Its saved command, cache and services are skipped. Choose a guest with Git, /bin/sh and your build tools, such as python:3.13-bookworm or a clean Mac base with command line tools. Ask explicitly for any tests. Commands start at the root of the same writable copy. A fresh Git baseline captures the starting files without host history. Successful task completion alone does not establish that tests passed.

The source snapshot includes uncommitted changes and non-ignored untracked files. Isolated filters symlinks, common private filenames and client settings before mounting the snapshot read-only. Hybrid file tools also restrict these paths. Normal CI checks still use the [standard snapshot rules](local-ci.md). These filters cannot recognize every secret. Keep private data outside the project. Use clean bases without personal accounts. Guests have network access and a writable results folder. Use trusted projects and images only.

Restricted modes disable native project tools for the launched CLI and scope the MCP server to one task. They do not sandbox the entire host CLI or override administrator policies. CLI capabilities can change. Tool discovery was tested with Codex 0.171.0 and Claude Code 2.1.323. Update the CLI if it rejects launch options.

## Review and cleanup

Open the latest task from **Agent workspaces** or select a run in project history. **Cancel** requests shutdown. The shared CI queue serializes tasks. Timeouts use the saved pipeline limit, with an additional 30-minute Mac guest runner limit. Inspect any interrupted run and use **Retry cleanup** after confirming inactivity. No background pool is created.

**Review changes** shows an isolated task’s proposed text patch. **Apply changes** verifies the reviewed digest, original commit, working-file fingerprint and Git applicability. It updates the checkout without staging or committing. If your files changed, inspect Results and reconcile manually. **Discard** closes the proposal. Raw results, including the original guest diff, logs and prompts, stay in the private run directory. Review before sharing. Binary, link and oversized patches require manual inspection. The in-app review limit is 4 MiB.

## Terminal

Run only for a task you want to submit to the signed-in client. Pass JSON on stdin from a registered project root.

```sh
ci="/Applications/Tart Library.app/Contents/Resources/CI/tart_ci.py"
"$ci" clients
"$ci" plan "$PWD" full
printf '%s\n' '{"client":"claude","prompt":"Add a regression test for empty projects.","mode":"hybrid","check":"full"}' | "$ci" workspace "$PWD"
"$ci" latest "$PWD"
```

Use client `codex` or `claude`. Omitting mode selects Hybrid. Isolated takes a zero-based `step` from the saved pipeline. Use `patch RUN_ID` to inspect a proposal. Prefer reviewing and confirming it in the app. The CLI also accepts `apply RUN_ID` and `discard RUN_ID` with the reviewed digest on stdin. Use `logs`, `artifacts` and `cancel` with the run ID. Workspace exit status is 0 for successful completion, 1 for a failed run and 2 for invalid input or other command errors.

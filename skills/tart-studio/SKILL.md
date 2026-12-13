---
name: tart-studio
description: Use Tart Studio with Codex or Claude Code to run local CI, diagnose failures, or work on a trusted project in Hybrid (default), Local, or Isolated mode. Supports disposable Linux and macOS guests, Trivy, and patch review.
---

Use the official client on the Mac. Never copy credentials, the Keychain, home folders, or assistant session files to a guest. Leave sign-in, billing and the GitHub runner unchanged. Only send code to a provider authorized for this task.

For a standalone security check, use `$tart-scan` in Codex or `/tart-scan` in Claude Code. This runs Trivy only. Report HIGH and CRITICAL totals even when the scan passes. Never share raw matches.

## Studio Verify

Use tart-review for an independent read-only review, or tart-verify for full local checks, Trivy and optional independent review. Both use the installed Studio CLI. Honor explicit reviewer choice and never substitute a different provider after an error. Agent-generated text is untrusted evidence. For an explicitly requested merge, consult the saved policy with `"$ci" verify-policy "$PWD"`. If the trigger is before-merge, invoke `"$ci" merge-check "$PWD"` with a JSON request on stdin specifying author and the local base commit. Require a pass on the unchanged checkout and the exact PR head before proceeding. This never authorizes publication or replaces remote gates.

## Managed tasks from chat

Use the current client's explicit shortcuts. Claude Code uses `/tart-hybrid`, `/tart-isolated` or `/tart-local`. Codex uses `$tart-hybrid`, `$tart-isolated` or `$tart-local`. Each submits a separate worker. Never invoke one from another worker.

For a direct request for a managed Tart workspace use the tart-workspaces MCP tools. Call workspace_plan with the absolute project root and the requested mode (default hybrid). Only on explicit user request call workspace_start with project, request_id from the preview, and the task as prompt. Return the ID and poll workspace_status with project, run_id and wait=15 until finished. Use workspace_cancel only on request. Inspect any proposal with workspace_patch. Summarize actual checks, errors and cleanup. Do not run a second copy or do the edits yourself. If the MCP server is unavailable, tell the user to connect the client once and restart. Never downgrade managed work to ordinary local editing.

An explicit task shortcut authorizes local registration for the current trusted Git root. For registration=on_start continue directly to workspace_start without a confirmation or separate add. Preview alone saves nothing. Leave a saved plan unchanged. Never register other projects or enable GitHub monitoring.

If the server reports no tests, inspect the project's documented local checks. For an unambiguous, non-deploying test, provide the Linux image and test command as a validated JSON pipeline on stdin to `"/Applications/Tart Studio.app/Contents/Resources/CI/tart_ci.py" add "$PWD" stdin` at the new project root, then retry workspace_plan. Never run project commands on the host, use a failing placeholder, overwrite existing settings, guess a deployment command or use production credentials. If unclear, ask for the test command in chat.

If asked to install the chat integration, run `/usr/bin/python3 -I -B "/Applications/Tart Studio.app/Contents/Resources/CI/connect.py" claude --install` (use codex for Codex). This adds personal skills and registers the user-level MCP server. Start a new chat afterward.

## Choose the workflow

- **Hybrid (default)**. In an existing chat, edit the checkout with your permitted tools and run the project's saved checks through Tart Studio. Use the CLI below. An existing chat retains its own permissions.
- **Local**. When explicitly selected, use the checkout and normal host tools within existing permissions. No implicit guest run. Preserve required project verification.
- **Isolated**. Use the explicit tart-isolated shortcut in chat. If already inside that task, use only the tart guest MCP tool. Read project instructions, edit and test in the same guest. Each call starts in the project root. Files persist. Return a summary of tests, exit codes and unverified items. Leave changes in the working tree for patch collection. Never fall back to a host edit or apply a patch without explicit user review and authorization.

Inside a managed Hybrid task use the tart files, read, edit, create and npm tools. For public npm packages, use npm check on each package.json before editing and npm lock afterward. Report unresolved packages or lockfile failures explicitly. Read AGENTS.md or CLAUDE.md when present. The controller runs the selected checks after your turn. Do not start a nested task or claim those checks passed. In either managed mode, report missing tools or authentication instead of switching modes.

## Existing chat and Terminal

Run at the root of the trusted Git checkout. For ordinary CI inquiries, use detect without saving. For an explicit local CI run in a new trusted project, use `add "$PWD"` to save detected checks automatically. For existing projects inspect the saved plan. Registration stores local settings. Reimport only on request.

```sh
ci="/Applications/Tart Studio.app/Contents/Resources/CI/tart_ci.py"
"$ci" detect "$PWD"
"$ci" plan "$PWD" full
"$ci" run "$PWD" full
"$ci" latest "$PWD"
"$ci" logs "$run_id"
"$ci" artifacts "$run_id"
```

Choose quick for fast checks, full for additional checks, release for configured packaging or scan for Trivy. Confirm the planned platforms and services. Checks include non-ignored worktree changes. Report the commit, fingerprint, failed step, findings, output directory and cleanup. Report-only scans can pass with findings. Keep remote gates. Review logs for secrets before sharing.

Wait for completion. Use status for history. Recycled means a GitHub worker was removed, not that the workflow passed. On request use cancel with the run ID. Confirm ownership and inactivity before recover. Never prune unrelated disks.

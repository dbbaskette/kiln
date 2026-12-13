---
name: tart-library
description: Use Tart Library with Codex or Claude Code to run local CI, diagnose failures, or work on a trusted project in Hybrid (default), Local, or Isolated mode. Supports disposable Linux and macOS guests, Trivy, and patch review.
---

Use the official client on the Mac. Never copy credentials, the Keychain, home folders, or assistant session files to a guest. Do not change sign-in, billing, global MCP configuration, or the GitHub runner. Only send code to a provider authorized for this task.

## Choose the workflow

- **Hybrid (default)**. In an existing chat, edit the checkout with your permitted tools and run the project's saved checks through Tart Library. Use the CLI below. An existing chat retains its own permissions.
- **Local**. When explicitly selected, use the checkout and normal host tools within existing permissions. No implicit guest run. Preserve required project verification.
- **Isolated**. Use a new task under Local CI → Agent workspaces. If already inside that task, use only the tart guest MCP tool. Read project instructions, edit and test in the same guest. Each call starts in the project root. Files persist. Return a summary of tests, exit codes and unverified items. Leave changes in the working tree for patch collection. Never fall back to a host edit or apply a patch without explicit user review and authorization.

Inside a managed Hybrid task use the tart files, read, edit and create tools. Read AGENTS.md or CLAUDE.md when present. The controller runs the selected checks after your turn. Do not start a nested task or claim those checks passed. In either managed mode, report missing tools or authentication instead of switching modes.

## Existing chat and Terminal

Run at the root of the trusted Git checkout. For new projects inspect detected commands before saving a pipeline with Add Project or `add "$PWD"`. For existing projects inspect the saved plan. Registration stores local settings. Reimport only on request.

```sh
ci="/Applications/Tart Library.app/Contents/Resources/CI/tart_ci.py"
"$ci" detect "$PWD"
"$ci" plan "$PWD" full
"$ci" run "$PWD" full
"$ci" latest "$PWD"
"$ci" logs "$run_id"
"$ci" artifacts "$run_id"
```

Choose quick for fast checks, full for additional checks, release for configured packaging or scan for Trivy. Confirm the planned platforms and services. Checks include non-ignored worktree changes. Report the commit, fingerprint, failed step, findings, output directory and cleanup. Report-only scans can pass with findings. Keep remote gates. Review logs for secrets before sharing.

Only if the user explicitly asks for an independent worker, check `"$ci" clients`. Use Agent workspaces or pass one JSON object on stdin to `"$ci" workspace "$PWD"`. Set client to codex or claude, mode to hybrid, local or isolated, and prompt to the authorized task. Hybrid accepts check (default full). Isolated accepts step (zero-based index of a saved Git-capable environment). Never launch a worker to duplicate the current assistant's own work. An isolated run returns a patch digest when there are edits. Read it with `"$ci" patch "$run_id"` and direct the user to Review changes in the app.

Wait for completion. Use status for history. Recycled means a GitHub worker was removed, not that the workflow passed. On request use cancel with the run ID. Confirm ownership and inactivity before recover. Never prune unrelated disks.

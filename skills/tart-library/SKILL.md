---
name: tart-library
description: Run and diagnose Tart Library local CI on an Apple silicon Mac, including disposable containers, macOS checks, optional Trivy scans and runner history. Use when asked to test a project with Tart Library or inspect its CI.
---

Use the installed command with quoted paths. The JSON status contains local projects, run history, and a separate GitHub worker summary.

```sh
ci="/Applications/Tart Library.app/Contents/Resources/CI/tart_ci.py"
"$ci" latest "$PWD"
"$ci" detect "$PWD"
"$ci" plan "$PWD" full
"$ci" run "$PWD" full
"$ci" logs "$run_id"
"$ci" artifacts "$run_id"
```

Run from the repository root. If the project is new, use detect before registration. For existing projects use plan to inspect the saved pipeline. Use `status` for all projects and both runner histories. Review detected commands and services before registering a trusted checkout with `add "$PWD"`. Registration saves a local copy. Review changes before importing again. Never register a new repository for GitHub Actions during a local test.

Select `quick` for the project's fast checks, `full` for those plus integration or Mac steps, `release` for additional configured packaging checks, and `scan` for a standalone Trivy scan. The source includes non-ignored worktree edits. Check the plan for OS coverage. Use project-required verification and preserve remote gates. A report-only scan can return success with findings.

Wait for completion. Report the commit, worktree fingerprint, failed step, findings, result directory and cleanup state. Review logs for secrets before sharing. Recycled means a GitHub worker was removed. It says nothing about the workflow result.

For a requested cancellation use `cancel "$run_id"`. For an interrupted local run confirm ownership and inactivity before using `recover "$run_id"`. Never prune unrelated disks or change background service state to get a test through.

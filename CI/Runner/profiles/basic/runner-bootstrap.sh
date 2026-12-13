#!/usr/bin/env bash
set -euo pipefail
if [[ "$(uname -s)" == Linux ]]; then shared=/mnt/shared/bootstrap
else shared='/Volumes/My Shared Files/bootstrap'; fi
runner=/tmp/local-ci-actions-runner
[[ ! -e "$runner" ]] || { echo 'Base has an existing runner; refusing reuse.' >&2; exit 1; }
mkdir -m 700 "$runner"
tar -xzf "$shared/runner.tar.gz" -C "$runner"
"$runner/bin/Runner.Listener" --version

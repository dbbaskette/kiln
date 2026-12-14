#!/bin/sh
# Run in the assigned guest. Never overwrite or remove a user's MCP connection.
set -eu
base=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
name=kiln-guest
if command -v python3 >/dev/null && python3 -I -c 'import sys;sys.exit(sys.version_info < (3,9))'; then
    set -- python3 -I -B "$base/studio.py"
elif command -v curl >/dev/null && [ -r "$base/endpoint" ] && [ -r "$base/token" ]; then
    set -- sh "$base/relay.sh"
else
    echo 'Use Python 3.9+, or enable HTTP on this profile and install curl.' >&2
    exit 1
fi
found=0
failed=0
for client in codex claude; do
    command -v "$client" >/dev/null 2>&1 || continue
    found=1
    if output=$("$client" mcp get "$name" 2>&1); then
        echo "$client: preserved existing $name. Check with $client mcp get $name."
        continue
    fi
    case "$output" in
        *"No MCP server"*|*"No MCP Server"*|*"no MCP server"*) ;;
        *) echo "$client: cannot verify configuration. No changes made." >&2; failed=1; continue ;;
    esac
    if [ "$client" = claude ]; then
        claude mcp add --scope user "$name" -- "$@" || failed=1
    else
        codex mcp add "$name" -- "$@" || failed=1
    fi
done
if [ "$found" = 0 ]; then
    echo "No Codex or Claude Code CLI found on PATH." >&2
    exit 1
fi
echo "Open a new chat in the guest to discover the assigned tools."
exit "$failed"

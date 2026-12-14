#!/bin/sh
# Stdio fallback for guests without Python. Curl reads the bearer from a file.
set -eu
base=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
while IFS= read -r request; do
    url=$(cat "$base/endpoint")
    case "$url" in http://*/mcp) ;; *) exit 1 ;; esac
    response=$(printf '%s' "$request" | curl -q --fail --silent --show-error --noproxy '*' --max-time 25 \
        -H "@$base/authorization" -H 'Content-Type: application/json' \
        -H 'Accept: application/json, text/event-stream' --data-binary @- "$url")
    if [ -n "$response" ]; then printf '%s\n' "$response"; fi
done

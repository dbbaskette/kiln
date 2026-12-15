#!/bin/bash
# Sign nested executables first, then seal the complete bundle, including notices.
set -euo pipefail
cd "$(dirname "$0")/.."
app=$PWD/dist/Kiln.app
requested="$1"

if [[ "$requested" == - ]]; then
    identity=-
else
    # Select by fingerprint, never by a partial display name.
    identities=$(/usr/bin/security find-identity -v -p codesigning |
        awk '$3 == "\"Apple" && $4 == "Development:" && length($2) == 40 && $2 ~ /^[[:xdigit:]]+$/ {print toupper($2)}' |
        sort -u)
    if [[ "$requested" == auto || "$requested" == development ]]; then
        if [[ -z "$identities" && "$requested" == auto ]]; then
            echo "No Apple Development identity found. Using ad hoc signing for this local build." >&2
            identity=-
        elif [[ -z "$identities" || "$identities" == *$'\n'* ]]; then
            echo "Expected one Apple Development identity. Set KILN_SIGN_IDENTITY to its SHA-1 fingerprint or use - for an ad hoc build." >&2
            exit 1
        else
            identity="$identities"
        fi
    else
        identity=$(printf '%s' "$requested" | tr '[:lower:]' '[:upper:]')
        if [[ ! "$identity" =~ ^[0-9A-F]{40}$ ]] || ! grep -Fxq "$identity" <<< "$identities"; then
            echo "KILN_SIGN_IDENTITY must select a valid Apple Development identity on this Mac." >&2
            exit 1
        fi
    fi
fi

options=(--force --sign "$identity" --options runtime)
if [[ "$identity" != - ]]; then
    options+=(--timestamp)
    echo "Signing Kiln and helpers with Apple Development and hardened runtime."
else
    echo "Signing Kiln and helpers ad hoc with hardened runtime."
fi

sign_component() {
    local target=$1 metadata
    shift
    /usr/bin/codesign "${options[@]}" "$@" "$target"
    /usr/bin/codesign --verify --strict "$target"
    metadata=$(/usr/bin/codesign -dvvv "$target" 2>&1)
    grep -Eq '^CodeDirectory .*flags=.*runtime' <<< "$metadata" || {
        echo "Missing hardened runtime on $target" >&2
        exit 1
    }
    if [[ "$identity" != - ]]; then
        grep -q '^Timestamp=' <<< "$metadata" || {
            echo "Missing secure timestamp on $target" >&2
            exit 1
        }
        /usr/bin/codesign --verify -R "=certificate leaf = H\"$identity\"" "$target"
    fi
}

sign_component "$app/Contents/MacOS/KilnMCPKey"
sign_component "$app/Contents/MacOS/TartRegistryRelay"
sign_component "$app/Contents/MacOS/TartContainers" --entitlements ContainerEngine/virtualization.entitlements
/usr/bin/codesign -d --entitlements - --xml "$app/Contents/MacOS/TartContainers" 2>/dev/null |
    /usr/bin/python3 -c 'import plistlib,sys
if plistlib.loads(sys.stdin.buffer.read()).get("com.apple.security.virtualization") is not True:
    sys.exit("Missing virtualization entitlement on TartContainers")'
sign_component "$app"
/usr/bin/codesign --verify --deep --strict "$app"

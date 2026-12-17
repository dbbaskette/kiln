#!/bin/bash
# Reproducible build inputs. Only the extracted kernel and compressed init layer ship in the app.
set -euo pipefail
cache="${TART_RUNTIME_CACHE:-$HOME/Library/Caches/TartLibrary/Runtime}"
out="${1:?Provide a destination directory}"
mkdir -p "$cache" "$out"
out=$(cd "$out" && pwd)
cache=$(cd "$cache" && pwd)
cd "$cache"
verify() { echo "$1  $2" | /usr/bin/shasum -a 256 -c - >/dev/null 2>&1; }
kernel=dece388830720fe8bddb41552fff5f486240aeece5acc0aebc1812761e3e3f66
archive=2c5bf7cde334ad5307d482f45cceda496f91c9b6b96f5278c47f4f4eac1bbae6
init=547a10bddc535c2eca7eb974f6e80cabde331f998fc72b53ef62ad9ea49febb4
work=$(mktemp -d "$cache/build.XXXXXX")
trap 'rm -rf "$work"' EXIT
if ! verify "$kernel" vmlinux; then
    echo "Fetching Kata 4.3.1 for Linux 6.18.56 ARM64"
    curl --retry 3 --max-time 900 -fsSL https://github.com/kata-containers/kata-containers/releases/download/4.3.1/kata-static-4.3.1-arm64.tar.zst -o "$work/kata.zst"
    verify "$archive" "$work/kata.zst" || { echo "Kata archive checksum mismatch" >&2; exit 1; }
    # macOS tar may delegate .zst decoding to an unavailable external tool.
    # Build only the CLI in the temporary directory on clean Xcode guests.
    if ! command -v zstd >/dev/null; then
        echo "Building temporary Zstandard 1.6.0 for kernel extraction"
        curl --retry 3 --max-time 180 -fsSL https://github.com/meta/zstd/archive/refs/tags/v1.6.0.tar.gz -o "$work/zstd.tar.gz"
        verify 289bb207935e5b4f241239f9832e665fa6b9636c3f87f479e125371e13842b8e "$work/zstd.tar.gz" ||
            { echo "Zstandard archive checksum mismatch" >&2; exit 1; }
        tar -xzf "$work/zstd.tar.gz" -C "$work"
        make -C "$work/zstd-1.6.0/programs" -j4 zstd
        export PATH="$work/zstd-1.6.0/programs:$PATH"
    fi
    zstd -dc "$work/kata.zst" | tar -xOf - ./opt/kata/share/kata-containers/vmlinux-6.18.56-208 > "$work/kernel"
    verify "$kernel" "$work/kernel" || { echo "Kernel checksum mismatch" >&2; exit 1; }
    mv "$work/kernel" vmlinux
fi
if ! verify "$init" vminit.tar.gz; then
    echo "Fetching Apple vminit 0.60.0 ARM64"
    curl -fsS --retry 3 'https://ghcr.io/token?scope=repository:apple/containerization/vminit:pull&service=ghcr.io' -o "$work/token"
    token=$(plutil -extract token raw -o - "$work/token")
    curl -fsSL --retry 3 --max-time 300 -H "Authorization: Bearer $token" "https://ghcr.io/v2/apple/containerization/vminit/blobs/sha256:$init" -o "$work/init"
    verify "$init" "$work/init" || { echo "Apple init layer checksum mismatch" >&2; exit 1; }
    mv "$work/init" vminit.tar.gz
fi
install -m 644 vmlinux vminit.tar.gz "$out/"

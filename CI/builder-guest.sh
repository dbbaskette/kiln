#!/bin/bash
# Only fixed status messages cross the guest boundary. Never stream build output.
set -euo pipefail
src=/mnt/kiln/source
out=/mnt/kiln/results
phase() { printf '%s\n' "$1"; }
phase "Checking guest tools"
docker info >/dev/null
docker buildx version >/dev/null
test -z "$(docker image ls -q)"
# Ubuntu cloud-init pins the original NIC's MAC. Tart assigns clones a fresh one.
if ! ip -4 route show default | grep -q .; then
    nic=$(ls /sys/class/net | grep -E '^(en|eth)' | head -1)
    printf '[Match]\nName=%s\n[Network]\nDHCP=ipv4\n' "$nic" |
        sudo -n tee /run/systemd/network/01-kiln.network >/dev/null
    sudo -n networkctl reload
    sudo -n networkctl reconfigure "$nic"
fi
for i in {1..30}; do
    if ip -4 route show default | grep -q .; then break; fi
    sleep 1
done
ip -4 route show default | grep -q .
arch=$(cat "$src/arch")
if [ "$arch" = amd64 ]; then
    phase "Enabling Rosetta in the disposable builder"
    sudo -n mkdir -p /mnt/rosetta
    sudo -n mount -t virtiofs rosetta /mnt/rosetta
    [ -e /proc/sys/fs/binfmt_misc/register ] || sudo -n mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc
    echo ':rosetta:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x3e\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/mnt/rosetta/rosetta:OCF' | sudo -n tee /proc/sys/fs/binfmt_misc/register >/dev/null
fi
export KILN_IMAGE="$(cat "$src/tag")"
export DOCKER_DEFAULT_PLATFORM="linux/$arch" BUILDKIT_PROGRESS=plain
work=$(mktemp -d)
cd "$work"
cp -R --preserve=mode "$src/context/." .
if [[ -f "$src/grow" ]]; then
    phase "Growing the disposable root filesystem"
    rootdev=$(findmnt -no SOURCE /)
    parent=$(lsblk -ndo PKNAME "$rootdev")
    part=$(cat "/sys/class/block/${rootdev##*/}/partition")
    sudo -n growpart "/dev/$parent" "$part" >/dev/null || [[ $? == 1 ]]
    sudo -n resize2fs "$rootdev" >/dev/null
    test "$(df -B1 --output=size / | tail -1)" -ge "$(( $(cat "$src/grow") * 900000000 ))"
fi
if [[ -f "$src/compose" ]] && ! docker compose version >/dev/null 2>&1; then
    phase "Installing Compose in this clone"
    sudo -n apt-get -qq update >/dev/null 2>&1
    sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends docker-compose-v2 >/dev/null 2>&1
fi
if [[ -f "$src/cache" ]]; then
    phase "Preparing the project layer cache"
    if [[ -f "$src/layers.tar" ]]; then
        mkdir /tmp/old-cache
        tar xf "$src/layers.tar" -C /tmp/old-cache
    fi
    docker buildx create --driver docker-container --name kiln-cache >/dev/null
fi
phase "Running guest recipe"
# Report only known lifecycle events. Do not pass through user-controlled lines.
bash -eo pipefail "$src/recipe" 2>&1 | awk '
    /^#[0-9]+ building with/ {print "BuildKit started"; fflush()}
    /^#[0-9]+ exporting to image/ {print "Writing guest image"; fflush()}
    /failed to solve/ {print "BuildKit failed"; fflush()}
    /failed to fetch|Could not resolve|Connection timed out/ {print "Network error"; fflush()}
    /Illegal instruction/ {print "Unsupported CPU instruction"; fflush()}
    /No space left/ {print "Builder disk full"; fflush()}
'
if [[ -f "$src/cache" ]]; then
    phase "Saving project layers"
    tar cf "$out/layers.tar" -C /tmp/new-cache .
fi
phase "Verifying and exporting local image"
tag=$(cat "$src/tag")
test "$(docker image inspect -f '{{.Os}}/{{.Architecture}}' "$tag")" = "$DOCKER_DEFAULT_PLATFORM"
docker save "$tag" -o /tmp/kiln-docker.tar
skopeo copy --override-arch "$arch" docker-archive:/tmp/kiln-docker.tar oci-archive:/tmp/kiln-oci.tar:kiln >/dev/null
cp /tmp/kiln-oci.tar "$out/image.tar"
echo PASS > "$out/result.txt"

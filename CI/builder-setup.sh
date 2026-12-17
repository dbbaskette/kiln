#!/bin/bash
set -eu
export DEBIAN_FRONTEND=noninteractive
mkdir -p /mnt/out
mount -t virtiofs output /mnt/out
trap 'sync; systemctl poweroff --no-block' EXIT
echo packages >/mnt/out/stage
apt-get -o Acquire::Retries=3 -o APT::Update::Error-Mode=any -qq update
apt-get install -y --no-install-recommends docker.io docker-buildx docker-compose-v2 skopeo file ca-certificates openssl curl
systemctl enable --now docker
usermod -aG docker ubuntu
systemctl disable --now ssh.socket ssh.service || true
echo agent >/mnt/out/stage
# KILN_AGENT
echo verify >/mnt/out/stage
docker info >/dev/null
docker buildx version
skopeo --version
test -z "$(docker image ls -q)"
apt-get clean
# Every clone gets its own machine ID. No package inputs or project mounts here.
cloud-init clean --logs --machine-id
echo complete >/mnt/out/stage

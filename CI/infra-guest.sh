#!/bin/bash
# Bootstraps a private, single-node development VM. No host home or project mounts.
set -euo pipefail
kind=$1
minor=$2
intel=$3
nic=$(ls /sys/class/net | grep -E '^(en|eth)' | head -1)
if ! ip -4 route show default | grep -q .; then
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
# Block unsolicited inbound traffic on the VM's external interface.
for fw in iptables ip6tables; do
    sudo -n "$fw" -I INPUT -i "$nic" -m conntrack --ctstate NEW -j DROP
    sudo -n "$fw" -I FORWARD -i "$nic" -m conntrack --ctstate NEW -j DROP
done
if [ "$intel" = yes ]; then
    sudo -n mkdir -p /mnt/rosetta
    sudo -n mount -t virtiofs rosetta /mnt/rosetta
    [ -e /proc/sys/fs/binfmt_misc/register ] || sudo -n mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc
    echo ':rosetta:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x3e\x00:\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/mnt/rosetta/rosetta:OCF' | sudo -n tee /proc/sys/fs/binfmt_misc/register >/dev/null
fi
sudo -n mkdir -p /mnt/kiln-images
sudo -n mount -t virtiofs -o ro com.apple.virtio-fs.automount /mnt/kiln-images
if [ "$kind" = docker ]; then docker info >/dev/null; exit; fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
install_tool() {
    local name=$1 digest=$2 url=$3 target=/usr/local/bin/$1
    if [ -x "$target" ] && [ "$name" != helm ] && echo "$digest  $target"|sha256sum --check --status; then return; fi
    if [ "$name" = helm ] && [ -x "$target" ] && [ "$(helm version --template '{{.Version}}')" = v4.3.3 ]; then return; fi
    curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 --max-time 240 "$url" -o "$name"
    echo "$digest  $name" | sha256sum --check --status
    if [ "$name" = helm ]; then
        tar xzf helm linux-arm64/helm
        mv linux-arm64/helm helm
    fi
    sudo -n install -m755 "$name" "$target"
}
install_tool helm 4df87b2eb63600185b960efb3eb16524e4cc50a0165555943639fae4ca462637 https://get.helm.sh/helm-v4.3.3-linux-arm64.tar.gz
install_tool kubectl da160b41491cc5c5e575d78bb665810fb900f70fad666d834094b24ec56d304f https://dl.k8s.io/release/v1.37.3/bin/linux/arm64/kubectl
if [ "$kind" = k3s ]; then
    sudo -n systemctl stop docker.socket docker.service containerd.service
    if [ "$minor" = 1.37 ]; then
        install_tool k3s 7bbdc4f00188922273a26ab6309a9faa5ae197bd9665a2c30f9449a51693af84 https://github.com/k3s-io/k3s/releases/download/v1.37.3%2Bk3s1/k3s-arm64
    else
        install_tool k3s 07c1f431b6fb6a809092a530fe3050215592b6a853f1918b8273dcfc9406b21b https://github.com/k3s-io/k3s/releases/download/v1.36.7%2Bk3s1/k3s-arm64
    fi
    sudo -n systemd-run --unit=kiln-k3s --property=Delegate=yes --property=KillMode=control-group /usr/local/bin/k3s server --secrets-encryption --disable=servicelb --disable=traefik --disable=metrics-server --node-name=kiln
    for i in {1..100}; do
        if sudo -n k3s kubectl get node kiln -o name >/dev/null 2>&1; then break; fi
        sleep 2
    done
    install -m700 -d "$HOME/.kube"
    sudo -n install -m600 -o "$(id -u)" /etc/rancher/k3s/k3s.yaml "$HOME/.kube/config"
else
    install_tool kind 20022bee6cfcd5086cb7234d218e3454e6090022f2a8f55d1fa7fcf42c3867a2 https://github.com/kubernetes-sigs/kind/releases/download/v0.33.0/kind-linux-arm64
    node=kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5
    if [ "$minor" = 1.36 ]; then node=kindest/node:v1.36.4@sha256:099e049362a1526b2db71494e1947aae99bd16290d7c895f2b7ea312e3cbfaed; fi
    if docker inspect kiln-control-plane >/dev/null 2>&1; then
        docker start kiln-control-plane >/dev/null
        kind export kubeconfig --name kiln
    else
        kind create cluster --name kiln --image "$node" --wait 180s
    fi
fi
for i in {1..60}; do
    if kubectl --request-timeout=3s get --raw=/readyz >/dev/null 2>&1; then break; fi
    sleep 1
done
kubectl wait --for=condition=Ready node --all --timeout=180s
kubectl -n kube-system wait --for=create deployment/coredns --timeout=120s
kubectl -n kube-system rollout status deployment/coredns --timeout=180s

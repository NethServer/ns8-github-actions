#!/usr/bin/env bash
set -euo pipefail

sudo mkdir -p "${VM_DIR}"
sudo chown "$USER:$USER" "${VM_DIR}"

sudo apt-get update -qq
sudo apt-get install -y -qq qemu-system-x86 qemu-utils cloud-image-utils skopeo
sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 || true

mkdir -p ~/.ssh && chmod 700 ~/.ssh
keyfile="${HOME}/.ssh/ns8ci"
rm -f "${keyfile}" "${keyfile}.pub"
ssh-keygen -t rsa -b 4096 -m PEM -N '' -C ns8-ci -f "${keyfile}"
echo "SSH_KEYFILE=${keyfile}" >> "${GITHUB_ENV}"

if ! grep -qx 'Host ns8' ~/.ssh/config 2>/dev/null; then
  cat >> ~/.ssh/config <<EOF
Host ns8
  HostName ${VM_IP}
  User root
  IdentityFile ${keyfile}
  StrictHostKeyChecking no
  UserKnownHostsFile /dev/null
  BatchMode yes
  ConnectTimeout 10
  ServerAliveInterval 30
  ServerAliveCountMax 20
  LogLevel ERROR
EOF
fi
chmod 600 ~/.ssh/config

sudo modprobe tun
sudo sysctl -w net.ipv4.ip_forward=1
sudo ip link add name "${BR}" type bridge
sudo ip addr add "${GW_IP}/24" dev "${BR}"
sudo ip link set "${BR}" up
sudo ip tuntap add dev "${TAP}" mode tap user "$USER"
sudo ip link set "${TAP}" master "${BR}"
sudo ip link set "${TAP}" up
sudo chmod 0666 /dev/kvm /dev/net/tun
sudo chmod 0666 /dev/vhost-net || true
sudo iptables -t nat -A POSTROUTING -s "${SUBNET}" ! -d "${SUBNET}" -j MASQUERADE
sudo iptables -I FORWARD 1 -i "${BR}" -j ACCEPT
sudo iptables -I FORWARD 1 -o "${BR}" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT

mkdir -p ~/.config/containers
printf '[containers]\nnetns = "host"\n' > ~/.config/containers/containers.conf

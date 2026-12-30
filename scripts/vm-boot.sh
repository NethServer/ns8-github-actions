#!/usr/bin/env bash
set -uo pipefail

cd "${VM_DIR}"
sudo modprobe vhost_net || true
sudo chmod 0666 /dev/kvm /dev/net/tun /dev/vhost-net 2>/dev/null || true

# When booting from a cached CoW overlay, cloud-init may have been removed by
# NS8 install.sh (e.g. on Debian 13). Mount the Linux root partition (excluding
# EFI/BIOS boot partitions) and inject this job's fresh SSH pubkey directly.
if [ -f cluster-ready.qcow2 ]; then
  sudo modprobe nbd max_part=8
  sudo qemu-nbd --connect=/dev/nbd0 "${VM_DIR}/guest.qcow2"
  sudo partprobe /dev/nbd0 2>/dev/null || true
  part=""
  for _ in $(seq 1 20); do
    for candidate in $(lsblk -ln -o NAME,TYPE /dev/nbd0 | awk '$2=="part" {print "/dev/"$1}'); do
      fstype=$(sudo blkid -o value -s TYPE "${candidate}" 2>/dev/null || true)
      case "${fstype}" in
        ext4|xfs|btrfs) part="${candidate}" ;;
      esac
    done
    [ -n "${part}" ] && break
    sleep 0.5
  done
  if [ -z "${part}" ]; then
    echo "::error::Could not find Linux root filesystem partition on /dev/nbd0"
    lsblk -f /dev/nbd0 || true
    sudo qemu-nbd --disconnect /dev/nbd0 || true
    exit 1
  fi
  mkdir -p "${VM_DIR}/mnt"
  sudo mount "${part}" "${VM_DIR}/mnt"
  sudo mkdir -p "${VM_DIR}/mnt/root/.ssh"
  sudo chmod 700 "${VM_DIR}/mnt/root/.ssh"
  sudo cp "${SSH_KEYFILE}.pub" "${VM_DIR}/mnt/root/.ssh/authorized_keys"
  sudo chmod 600 "${VM_DIR}/mnt/root/.ssh/authorized_keys"
  sudo chown -R 0:0 "${VM_DIR}/mnt/root/.ssh"
  sudo sync
  sudo umount "${VM_DIR}/mnt"
  sudo qemu-nbd --disconnect /dev/nbd0
fi

qemu-system-x86_64 \
  -name ns8-ci \
  -machine q35,accel=kvm \
  -cpu host \
  -smp "${VM_CPUS}",sockets=1,cores="${VM_CPUS}",threads=1 \
  -m "${VM_MEM}" \
  -display none -monitor none \
  -serial file:"${VM_DIR}/console.log" \
  -device virtio-rng-pci \
  -drive if=virtio,file="${VM_DIR}/guest.qcow2",format=qcow2,cache=unsafe,discard=unmap \
  -drive if=virtio,file="${VM_DIR}/seed.iso",format=raw,readonly=on \
  -netdev tap,id=n0,ifname="${TAP}",script=no,downscript=no,vhost=on \
  -device virtio-net-pci,netdev=n0,mac="${VM_MAC}" \
  -daemonize -pidfile "${VM_DIR}/qemu.pid"

for i in $(seq 1 120); do
  timeout 2 bash -c "</dev/tcp/${VM_IP}/22" 2>/dev/null && ok=1 && break
  sleep 2
done
if [ "${ok:-0}" != "1" ]; then
  echo "::error::the guest never opened port 22"
  tail -n 300 "${VM_DIR}/console.log" || true
  exit 1
fi

set -e
for i in $(seq 1 30); do
  rc=0
  ssh ns8 'if command -v cloud-init >/dev/null 2>&1; then cloud-init status --wait --long; else true; fi' || rc=$?
  [ "${rc}" != "255" ] && break
  sleep 4
done
[ "${rc}" = "0" ] || exit "${rc}"
ssh ns8 'systemctl is-system-running --wait || true'
ssh ns8 'cat /etc/os-release | head -2; hostname -f; df -h /; free -m; ip -4 -o addr show'
ssh ns8 'getent hosts registry-1.docker.io'

podman run --rm -v "$HOME/.ssh:/keys:ro" docker.io/library/alpine:3 sh -c \
  "apk add --no-cache openssh-client >/dev/null && \
   ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o ConnectTimeout=10 \
       -i /keys/ns8ci root@${VM_IP} 'echo CONTAINER_TO_VM_SSH_OK; hostname -f'"

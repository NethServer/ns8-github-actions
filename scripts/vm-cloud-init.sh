#!/usr/bin/env bash
set -euo pipefail

pubkey=$(cat "${SSH_KEYFILE}.pub")

cat > "${VM_DIR}/meta-data" <<EOC
instance-id: ns8-ci-0001
local-hostname: ns8-ci
EOC

cat > "${VM_DIR}/network-config" <<EOC
version: 2
ethernets:
  eth0:
    match:
      macaddress: "${VM_MAC}"
    set-name: eth0
    dhcp4: false
    dhcp6: false
    addresses:
      - "${VM_IP}/24"
    routes:
      - to: 0.0.0.0/0
        via: "${GW_IP}"
    nameservers:
      addresses: [1.1.1.1, 8.8.8.8]
    mtu: 1500
EOC

cat > "${VM_DIR}/user-data" <<EOC
#cloud-config
hostname: ns8-ci
fqdn: ns8-ci.test.local
prefer_fqdn_over_hostname: true
manage_etc_hosts: false

disable_root: false
ssh_pwauth: false
users:
  - name: root
    ssh_authorized_keys:
      - "${pubkey}"

growpart:
  mode: auto
  devices: ["/"]
resize_rootfs: true

write_files:
  - path: /etc/ssh/sshd_config.d/00-ci-root.conf
    permissions: '0600'
    content: |
      PermitRootLogin prohibit-password
      PubkeyAuthentication yes
      UseDNS no
  - path: /usr/local/sbin/ns8ci-prepare
    permissions: '0755'
    content: |
      #!/bin/bash
      if systemctl is-active --quiet systemd-resolved; then
          systemctl disable --now systemd-resolved
          rm -f /etc/resolv.conf
          printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf
      fi
      if [ -d "/var/log/journal/\$(cat /etc/machine-id)" ]; then
          journalctl --flush
          rm -rf /run/log/journal/*
      fi
      systemctl restart ssh 2>/dev/null || systemctl restart sshd

runcmd:
  - [ bash, -c, "echo '${VM_IP} ns8-ci.test.local ns8-ci' >> /etc/hosts" ]
  - [ /usr/local/sbin/ns8ci-prepare ]

final_message: "cloud-init done after \$UPTIME seconds"
EOC

cd "${VM_DIR}"
cloud-localds -v --network-config=network-config seed.iso user-data meta-data

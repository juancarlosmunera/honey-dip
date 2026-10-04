#!/usr/bin/env bash
# suricata-offload.sh  --  stop Suricata seeing truncated packets.  Run ON a sensor.
#
# DigitalOcean's virtio NIC ships with rx-gro-hw on: the hypervisor hands the
# guest coalesced packets up to 64 KB, but Suricata's af-packet snaplen is
# MTU-sized, so those packets are truncated ("SURICATA AF-PACKET truncated
# packet"), payloads are never inspected and exploit signatures never fire.
# This turns receive offloads off now and installs a oneshot unit that does it
# at every boot, before docker starts. Idempotent.
set -euo pipefail

IF="${1:-eth0}"
UNIT=/etc/systemd/system/nic-offload-off.service

sudo tee "$UNIT" >/dev/null <<EOF
[Unit]
Description=Disable NIC receive offloads on $IF for Suricata capture
After=network-online.target
Wants=network-online.target
Before=docker.service

[Service]
Type=oneshot
ExecStart=/usr/sbin/ethtool -K $IF rx-gro-hw off gro off
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now nic-offload-off.service
/usr/sbin/ethtool -k "$IF" | grep -E "rx-gro-hw|generic-receive-offload"
systemctl is-enabled nic-offload-off.service

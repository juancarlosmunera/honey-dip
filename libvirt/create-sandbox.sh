#!/usr/bin/env bash
# Create the isolated analysis VM on this workstation (libvirt/KVM).
#
# Usage: create-sandbox.sh <installer.iso> [name] [ram_mb] [disk_gb]
#
# The VM gets: the isolated network from isolated-net.xml, a spare CD-ROM
# drive (samples arrive on an ISO from scripts/pack-samples.sh), no USB
# redirection and no shared folders. Finish the OS install in virt-viewer or
# virt-manager, snapshot it clean, and roll back after every detonation:
#   virsh snapshot-create-as <name> clean
#   virsh snapshot-revert    <name> clean
set -euo pipefail

ISO="${1:?usage: $0 <installer.iso> [name] [ram_mb] [disk_gb]}"
NAME="${2:-honey-sandbox}"
RAM="${3:-8192}"
DISK="${4:-60}"
HERE="$(cd "$(dirname "$0")" && pwd)"

for t in virsh virt-install; do
  command -v "$t" >/dev/null || { echo "$t not found (dnf install libvirt virt-install)" >&2; exit 1; }
done
[[ -r "$ISO" ]] || { echo "cannot read $ISO" >&2; exit 1; }

# 1. isolated network
if ! virsh net-info honey-sandbox >/dev/null 2>&1; then
  virsh net-define "$HERE/isolated-net.xml"
  virsh net-autostart honey-sandbox
fi
virsh net-info honey-sandbox | grep -q 'Active:.*yes' || virsh net-start honey-sandbox

# 2. the VM
virt-install \
  --name "$NAME" \
  --memory "$RAM" \
  --vcpus 4 \
  --cpu host-passthrough \
  --osinfo detect=on,require=off \
  --disk size="$DISK",format=qcow2,discard=unmap \
  --disk device=cdrom,bus=sata \
  --cdrom "$ISO" \
  --network network=honey-sandbox,model=virtio \
  --graphics spice,listen=none \
  --video virtio \
  --controller usb,model=none \
  --noautoconsole

echo
echo "VM '$NAME' is installing. Attach a console with:  virt-viewer $NAME"
echo "After the install, in virt-manager disable clipboard sharing on the spice channel."
echo "Sample ISOs mount with:  virsh change-media $NAME <cdrom target> /path/samples.iso"
echo "  (find the target with: virsh domblklist $NAME)"

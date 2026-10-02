#!/usr/bin/env bash
# Pull captured samples off a sensor, over WireGuard, straight into a
# password-protected 7z (password: infected, headers encrypted) and an ISO
# you can attach read-only to the sandbox VM. The samples are never written
# to this machine unencrypted: tar on the sensor streams into 7z here.
#
# Usage: pack-samples.sh <sensor_wg_ip> <ssh_user> [outdir]
#
# Collected from the sensor's ~/tpotce/data: cowrie/downloads,
# dionaea/binaries, adbhoney/downloads (whichever exist). Nothing is deleted
# on the sensor. Run it from the admin workstation with the tunnel up.
set -euo pipefail

IP="${1:?usage: $0 <sensor_wg_ip> <ssh_user> [outdir]}"
USER_="${2:?usage: $0 <sensor_wg_ip> <ssh_user> [outdir]}"
OUTDIR="${3:-./samples}"
PASS="infected"

command -v 7z >/dev/null || { echo "7z not found (dnf install p7zip p7zip-plugins)" >&2; exit 1; }
mkdir -p "$OUTDIR"
stamp="$(date -u +%Y%m%dT%H%MZ)"
base="$OUTDIR/samples-${IP//./-}-$stamp"

# Remote side: list the directories that exist, tar them to stdout.
remote='cd ~/tpotce/data || exit 1
dirs=""
for d in cowrie/downloads dionaea/binaries adbhoney/downloads; do [ -d "$d" ] && dirs="$dirs $d"; done
[ -n "$dirs" ] || { echo "no sample directories found under ~/tpotce/data" >&2; exit 2; }
tar czf - $dirs'

ssh -p 64295 "$USER_@$IP" "$remote" \
  | 7z a -si"samples-$stamp.tgz" -p"$PASS" -mhe=on -bso0 -bsp0 "$base.7z"

echo "archive: $base.7z  (password: $PASS)"

for mk in genisoimage xorrisofs mkisofs; do
  if command -v "$mk" >/dev/null; then
    "$mk" -quiet -o "$base.iso" -V SAMPLES -r -J "$base.7z"
    echo "iso:     $base.iso"
    echo "attach:  virsh change-media honey-sandbox <cdrom target> $(readlink -f "$base.iso")"
    echo "         (target from: virsh domblklist honey-sandbox)"
    break
  fi
done

echo "hashes for lookups (VirusTotal, MalwareBazaar) are best computed inside the sandbox after extraction."

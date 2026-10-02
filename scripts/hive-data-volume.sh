#!/usr/bin/env bash
# Move T-Pot's data directory onto a mounted block-storage volume via a bind
# mount. Run ON THE HIVE, after T-Pot's first start (so ~/tpotce/data exists).
#
#   scripts/hive-data-volume.sh [volume-mountpoint]   (default /mnt/tpot-data)
#
# Sequence: stop tpot -> move ~/tpotce/data aside (kept as data.pre-volume
# until you delete it) -> fresh ~/tpotce/data -> fstab bind entry that
# requires the volume mount -> mount -> copy the original content back in
# (ownership preserved) -> start tpot -> show where the data now lives.
# Idempotent: exits early if the bind is already in place.
set -euo pipefail
VOL="${1:-/mnt/tpot-data}"
DATA="$HOME/tpotce/data"

mountpoint -q "$VOL" || { echo "$VOL is not a mounted volume (df -h; check /etc/fstab)" >&2; exit 1; }
[[ -d "$HOME/tpotce" ]] || { echo "no ~/tpotce; install T-Pot first" >&2; exit 1; }
if mountpoint -q "$DATA" && findmnt -no SOURCE "$DATA" | grep -q "$(findmnt -no SOURCE "$VOL")"; then
  echo "already bound: $DATA -> $VOL"; df -h "$DATA" | tail -1; exit 0
fi

echo "== stopping tpot"; sudo systemctl stop tpot
if [[ -d "$DATA" && ! -e "$DATA.pre-volume" ]]; then sudo mv "$DATA" "$DATA.pre-volume"; fi
sudo mkdir -p "$DATA"
line="$VOL $DATA none bind,x-systemd.requires=$VOL,nofail 0 0"
grep -qF "$VOL $DATA" /etc/fstab || echo "$line" | sudo tee -a /etc/fstab >/dev/null
sudo mount "$DATA"
mountpoint -q "$DATA" || { echo "bind mount failed" >&2; exit 1; }
if [[ -d "$DATA.pre-volume" ]]; then
  echo "== copying original data onto the volume (ownership preserved)"
  sudo cp -a "$DATA.pre-volume/." "$DATA/"
fi
echo "== starting tpot"; sudo systemctl start tpot
echo "== result"; df -h "$DATA" | tail -1
echo "original kept at $DATA.pre-volume; remove it once you trust the volume: sudo rm -rf $DATA.pre-volume"

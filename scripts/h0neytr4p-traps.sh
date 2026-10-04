#!/usr/bin/env bash
# h0neytr4p-traps.sh  --  deploy the repo's extra h0neytr4p traps onto a sensor.
#
# T-Pot bakes h0neytr4p's traps into the image. This overlays the repo's
# h0neytr4p/traps/ tree on top of the baked set through a read-only bind-mount,
# the same override pattern used for the hive logstash filter and the S7
# template. Unlike citrix-sensor.sh (which runs ON the box and needs nothing
# from the repo), this is RUN FROM THE WORKSTATION because the extra trap files
# live in the repo. Bring the honeynet tunnel up first.
#
#   scripts/h0neytr4p-traps.sh <sensor-wg-ip|user@host> [ssh-port]
#
# Idempotent: seeds the persistent host traps dir from the running container on
# first run, overlays the repo traps every run, inserts the bind-mount only if
# absent (backing up docker-compose.yml), recreates h0neytr4p, and prints the
# loaded trap count. Verify exposure from the hive, never from the workstation.
set -euo pipefail

TARGET="${1:?usage: h0neytr4p-traps.sh <sensor-wg-ip|user@host> [ssh-port]}"
PORT="${2:-64295}"
case "$TARGET" in *@*) SSH_TGT="$TARGET" ;; *) SSH_TGT="honey@$TARGET" ;; esac
SSH=(ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes -p "$PORT" "$SSH_TGT")

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$HERE/h0neytr4p/traps"
[ -d "$SRC" ] || { echo "no $SRC in repo" >&2; exit 1; }
[ -n "$(find "$SRC" -type f -name '*.json' 2>/dev/null)" ] || { echo "no trap json under $SRC" >&2; exit 1; }

echo "[*] target: $SSH_TGT:$PORT"

# 1. seed the persistent host traps dir from the running container if empty
"${SSH[@]}" '
set -e
DST="$HOME/tpotce/data/h0neytr4p/traps"
if [ ! -d "$DST" ] || [ -z "$(ls -A "$DST" 2>/dev/null)" ]; then
  mkdir -p "$DST"
  docker cp h0neytr4p:/opt/h0neytr4p/traps/. "$DST/"
  echo "[*] seeded baked trap set"
else
  echo "[*] host traps dir already seeded"
fi
'

# 2. overlay the repo traps onto the host dir (tar preserves the subdir layout)
( cd "$SRC" && find . -type f -print0 | tar --null -T - -cf - ) | "${SSH[@]}" '
set -e
DST="$HOME/tpotce/data/h0neytr4p/traps"
# docker cp seeds dirs owned by tpot (the daemon preserves the image uid). We
# are in the tpot group with write access to those dirs, but cannot reset their
# metadata, so archive FILES ONLY (no directory entries): tar writes each file
# and auto-creates any new category dir without touching existing dir metadata.
# The container runs as tpot, so make every file we own world-readable.
tar -C "$DST" --no-same-owner --no-same-permissions -xf -
find "$DST" -user "$(id -un)" -exec chmod a+rX {} +
echo "[*] overlaid repo traps; total files now: $(find "$DST" -type f | wc -l)"
'

# 3. ensure the bind-mount, revalidate, recreate, report
"${SSH[@]}" '
set -e
cd "$HOME/tpotce"
CF=docker-compose.yml
mount="      - \${TPOT_DATA_PATH}/h0neytr4p/traps/:/opt/h0neytr4p/traps/:ro"
anchor="      - \${TPOT_DATA_PATH}/h0neytr4p/payloads/:/data/h0neytr4p/payloads/"
if grep -qF "$mount" "$CF"; then
  echo "[*] bind-mount already present"
else
  cp "$CF" "$CF.bak-h0traps-$(date -u +%Y%m%d%H%M%S)"
  python3 - "$CF" "$anchor" "$mount" <<"PY"
import sys
p, a, m = sys.argv[1:4]
s = open(p).read()
assert s.count(a + "\n") == 1, "payloads anchor not unique"
open(p, "w").write(s.replace(a + "\n", a + "\n" + m + "\n", 1))
PY
  echo "[*] inserted traps bind-mount"
fi
docker compose config >/dev/null && echo "[*] compose ok"
docker compose up -d --no-deps h0neytr4p
sleep 5
docker ps --filter name=h0neytr4p --format "[*] {{.Names}}: {{.Status}}"
docker logs h0neytr4p 2>&1 | grep -aoE "Loaded [0-9]+ trap\(s\) on Port:443" | tail -1
'
echo "[*] done. Now verify the new traps from the hive (public IP), not the workstation."

#!/usr/bin/env bash
# Create the honeynet machines on Hetzner Cloud in one go: hive + one sensor
# per location, Debian 13, our cloud-init (user "honey"), then print the
# honeynet.sh commands to run next.
#
#   providers/hetzner.sh <ssh-key-name> <hive-location> <sensor-location>...
#   e.g. providers/hetzner.sh laptop nbg1 hel1 ash
#
# Needs the hcloud CLI (dnf install hcloud), authenticated once with
# `hcloud context create honeynet` (read/write API token from the Cloud
# console: project > Security > API tokens). Locations: nbg1 fsn1 hel1 (EU),
# ash hil (US), sin (Singapore).
#
# Types: HIVE_TYPE (default cx43, 16 GB). Sensors default to cx33 (8 GB) and
# to cpx31 in ash/hil, where the CX series does not exist; override per
# location with SENSOR_TYPE_<loc>=... . IMAGE defaults to debian-13, PUBKEY to
# ~/.ssh/id_ed25519.pub. Re-running skips servers that already exist; nothing
# here deletes anything (hcloud server delete <name> does).
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
KEY="${1:?usage: $0 <ssh-key-name> <hive-location> <sensor-location>...}"
HIVE_LOC="${2:?usage: $0 <ssh-key-name> <hive-location> <sensor-location>...}"
shift 2
SENSOR_LOCS=("$@")
(( ${#SENSOR_LOCS[@]} >= 1 )) || { echo "give at least one sensor location" >&2; exit 1; }
IMAGE="${IMAGE:-debian-13}"
HIVE_TYPE="${HIVE_TYPE:-cx43}"
PUBKEY="${PUBKEY:-$HOME/.ssh/id_ed25519.pub}"

command -v hcloud >/dev/null || { echo "hcloud CLI not found (dnf install hcloud)" >&2; exit 1; }
hcloud server-type list >/dev/null 2>&1 || { echo "hcloud is not authenticated: run 'hcloud context create honeynet'" >&2; exit 1; }
[[ -r "$PUBKEY" ]] || { echo "no public key at $PUBKEY (set PUBKEY=/path/to/key.pub)" >&2; exit 1; }

sensor_type() {
  local v="SENSOR_TYPE_${1//-/_}"
  if [[ -n "${!v:-}" ]]; then echo "${!v}"; return; fi
  case "$1" in ash|hil) echo cpx31 ;; *) echo cx33 ;; esac
}

if ! hcloud ssh-key describe "$KEY" >/dev/null 2>&1; then
  hcloud ssh-key create --name "$KEY" --public-key-from-file "$PUBKEY" >/dev/null
  echo "uploaded ssh key '$KEY' to the project"
fi

mkdir -p "$HERE/wireguard/out"
UD="$HERE/wireguard/out/user-data.yaml"
sed "s|SSH_PUBLIC_KEY|$(cat "$PUBKEY")|" "$HERE/cloud-init/user-data.yaml" > "$UD"

create() { # name type location
  if hcloud server describe "$1" >/dev/null 2>&1; then echo "exists:  $1"; return; fi
  if hcloud server create --name "$1" --type "$2" --image "$IMAGE" --location "$3" \
       --ssh-key "$KEY" --user-data-from-file "$UD" --label "honeynet=${1#honey-}" >/dev/null; then
    echo "created: $1  ($2 in $3)"
  else
    echo "failed:  $1  ($2 in $3). Check availability with: hcloud server-type describe $2" >&2
    exit 1
  fi
}

create honey-hive "$HIVE_TYPE" "$HIVE_LOC"
i=0
for loc in "${SENSOR_LOCS[@]}"; do
  i=$((i + 1))
  create "$(printf 'honey-sensor%02d' "$i")" "$(sensor_type "$loc")" "$loc"
done

hive_ip="$(hcloud server ip honey-hive)"
echo
hcloud server list -o columns=name,type,datacenter,ipv4,status | grep -E '^NAME|^honey-'
echo
echo "next, from the repo root (give cloud-init a minute on first boot; honeynet.sh retries):"
echo "  ./honeynet.sh init $hive_ip ${#SENSOR_LOCS[@]}"
echo "  ./honeynet.sh install hive honey@$hive_ip"
i=0
for loc in "${SENSOR_LOCS[@]}"; do
  i=$((i + 1)); name="$(printf 'sensor%02d' "$i")"
  echo "  ./honeynet.sh install $name honey@$(hcloud server ip "honey-$name")"
done

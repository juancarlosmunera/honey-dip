#!/usr/bin/env bash
# Create the honeynet machines on DigitalOcean in one go: hive + one sensor
# per region, Debian 13, our cloud-init (user "honey"), then print the
# honeynet.sh commands to run next. Mirrors providers/hetzner.sh.
#
#   providers/digitalocean.sh <ssh-key-name> <hive-region> <sensor-region>...
#   e.g. providers/digitalocean.sh laptop nyc3 sgp1
#
# Needs the doctl CLI (dnf install doctl, or snap/brew), authenticated once
# with `doctl auth init` (API token from the DO console: API > Tokens, with
# read+write). DO signup needs only a card/PayPal - no ID documents, no
# biometric check. New accounts get $200 credit for 60 days.
#
# Regions: nyc1 nyc3 sfo3 tor1 lon1 ams3 fra1 blr1 sgp1 syd1 (confirm with
# `doctl compute region list`). Sizes default to s-8vcpu-16gb (hive) and
# s-4vcpu-8gb (sensor); override with HIVE_SIZE / SENSOR_SIZE (see
# `doctl compute size list`). IMAGE defaults to debian-13-x64, PUBKEY to
# ~/.ssh/id_ed25519.pub. Re-running skips droplets that already exist; nothing
# here deletes anything (doctl compute droplet delete <name> does).
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
KEY="${1:?usage: $0 <ssh-key-name> <hive-region> <sensor-region>...}"
HIVE_REGION="${2:?usage: $0 <ssh-key-name> <hive-region> <sensor-region>...}"
shift 2
SENSOR_REGIONS=("$@")
(( ${#SENSOR_REGIONS[@]} >= 1 )) || { echo "give at least one sensor region" >&2; exit 1; }
IMAGE="${IMAGE:-debian-13-x64}"
HIVE_SIZE="${HIVE_SIZE:-s-8vcpu-16gb}"
SENSOR_SIZE="${SENSOR_SIZE:-s-4vcpu-8gb}"
PUBKEY="${PUBKEY:-$HOME/.ssh/id_ed25519.pub}"

command -v doctl >/dev/null || { echo "doctl CLI not found (dnf install doctl, or snap install doctl)" >&2; exit 1; }
doctl account get >/dev/null 2>&1 || { echo "doctl is not authenticated: run 'doctl auth init'" >&2; exit 1; }
[[ -r "$PUBKEY" ]] || { echo "no public key at $PUBKEY (set PUBKEY=/path/to/key.pub)" >&2; exit 1; }

# `|| true` so a non-zero list (with pipefail set) can't silently abort the run;
# a genuine failure is caught by the empty-fingerprint checks below.
fingerprint() { { doctl compute ssh-key list --no-header --format Name,FingerPrint 2>/dev/null || true; } | awk -v n="$KEY" '$1==n {print $2; exit}'; }
fp="$(fingerprint)"
if [[ -z "$fp" ]]; then
  doctl compute ssh-key import "$KEY" --public-key-file "$PUBKEY" >/dev/null
  fp="$(fingerprint)"
  echo "uploaded ssh key '$KEY' to the account"
fi
[[ -n "$fp" ]] || { echo "could not determine the fingerprint for ssh key '$KEY'" >&2; exit 1; }

mkdir -p "$HERE/wireguard/out"
UD="$HERE/wireguard/out/user-data.yaml"
sed "s|SSH_PUBLIC_KEY|$(cat "$PUBKEY")|" "$HERE/cloud-init/user-data.yaml" > "$UD"

create() { # name size region
  if doctl compute droplet get "$1" >/dev/null 2>&1; then echo "exists:  $1"; return; fi
  if doctl compute droplet create "$1" --region "$3" --size "$2" --image "$IMAGE" \
       --ssh-keys "$fp" --user-data-file "$UD" --tag-name honeynet --wait >/dev/null; then
    echo "created: $1  ($2 in $3)"
  else
    echo "failed:  $1  ($2 in $3). Check: doctl compute size list / doctl compute image list-distribution" >&2
    exit 1
  fi
}
ip_of() { doctl compute droplet get "$1" --no-header --format PublicIPv4; }

create honey-hive "$HIVE_SIZE" "$HIVE_REGION"
i=0
for r in "${SENSOR_REGIONS[@]}"; do
  i=$((i + 1))
  create "$(printf 'honey-sensor%02d' "$i")" "$SENSOR_SIZE" "$r"
done

hive_ip="$(ip_of honey-hive)"
echo
doctl compute droplet list --tag-name honeynet --format Name,Region,PublicIPv4,Status
echo
echo "next, from the repo root (give cloud-init a minute on first boot; honeynet.sh retries):"
echo "  ./honeynet.sh init $hive_ip ${#SENSOR_REGIONS[@]}"
echo "  ./honeynet.sh install hive honey@$hive_ip"
i=0
for r in "${SENSOR_REGIONS[@]}"; do
  i=$((i + 1)); name="$(printf 'sensor%02d' "$i")"
  echo "  ./honeynet.sh install $name honey@$(ip_of "honey-$name") --ics   # Siemens ICS sensor"
done

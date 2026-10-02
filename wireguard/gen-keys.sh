#!/usr/bin/env bash
# Generate WireGuard keys and wg0.conf files for the honeynet.
#
# Usage: gen-keys.sh <HIVE_PUBLIC_IP> <N_SENSORS> [WG_PORT]
#
# Writes, under wireguard/out/:
#   hive/wg0.conf       hub: peers = admin + every sensor, forwards admin -> sensors
#   admin/wg0.conf      your workstation
#   sensorNN/wg0.conf   one per sensor
#   inventory.csv       role, wg address, public key
#
# Addressing: 10.77.0.1 hive, 10.77.0.2 admin, 10.77.0.11.. sensors.
# Every peer pair gets its own preshared key.
set -euo pipefail

HIVE_IP="${1:?usage: $0 <HIVE_PUBLIC_IP> <N_SENSORS> [WG_PORT]}"
N="${2:?usage: $0 <HIVE_PUBLIC_IP> <N_SENSORS> [WG_PORT]}"
PORT="${3:-51820}"
NET="10.77.0"

command -v wg >/dev/null || { echo "wg not found (install wireguard-tools)" >&2; exit 1; }
[[ "$N" =~ ^[0-9]+$ ]] && (( N >= 1 && N <= 200 )) || { echo "N_SENSORS must be 1..200" >&2; exit 1; }

OUT="$(cd "$(dirname "$0")" && pwd)/out"
# Guard the key material, not the directory: providers/*.sh park the rendered
# cloud-init in out/ before init runs, and that must not block key generation.
if [[ -e "$OUT/inventory.csv" || -e "$OUT/hive/private.key" || -e "$OUT/admin/private.key" ]]; then
  echo "refusing to overwrite existing keys in $OUT; move them away first" >&2
  exit 1
fi
umask 077
mkdir -p "$OUT"/{hive,admin}

keypair() { # $1 = dir; writes private.key/public.key, prints the public key
  wg genkey > "$1/private.key"
  wg pubkey < "$1/private.key" > "$1/public.key"
  cat "$1/public.key"
}

HIVE_PUB=$(keypair "$OUT/hive")
ADMIN_PUB=$(keypair "$OUT/admin")
ADMIN_PSK=$(wg genpsk)

# ---- hive: interface + admin peer; sensor peers are appended below ----------
cat > "$OUT/hive/wg0.conf" <<EOF
# Hive hub. Install at /etc/wireguard/wg0.conf, then:
#   systemctl enable --now wg-quick@wg0
# ip_forward lets the admin reach sensors through this hub (hairpin on wg0).
[Interface]
Address = ${NET}.1/24
ListenPort = ${PORT}
PrivateKey = $(cat "$OUT/hive/private.key")
PostUp = sysctl -q -w net.ipv4.ip_forward=1

[Peer]
# admin workstation
PublicKey = ${ADMIN_PUB}
PresharedKey = ${ADMIN_PSK}
AllowedIPs = ${NET}.2/32
EOF

# ---- admin workstation ------------------------------------------------------
cat > "$OUT/admin/wg0.conf" <<EOF
# Admin workstation. Only the honeynet range goes through the tunnel.
# Install at /etc/wireguard/honeynet.conf, then: wg-quick up honeynet
[Interface]
Address = ${NET}.2/32
PrivateKey = $(cat "$OUT/admin/private.key")

[Peer]
# hive (hub); sensors are reached through it
PublicKey = ${HIVE_PUB}
PresharedKey = ${ADMIN_PSK}
Endpoint = ${HIVE_IP}:${PORT}
AllowedIPs = ${NET}.0/24
PersistentKeepalive = 25
EOF

# ---- sensors ----------------------------------------------------------------
for (( i=1; i<=N; i++ )); do
  name=$(printf 'sensor%02d' "$i")
  addr="${NET}.$((10 + i))"
  mkdir -p "$OUT/$name"
  SPUB=$(keypair "$OUT/$name")
  SPSK=$(wg genpsk)

  cat > "$OUT/$name/wg0.conf" <<EOF
# ${name}. Install at /etc/wireguard/wg0.conf, then:
#   systemctl enable --now wg-quick@wg0
# Fixed ListenPort so the sensor firewall can pin the hive's packets to it.
[Interface]
Address = ${addr}/32
ListenPort = ${PORT}
PrivateKey = $(cat "$OUT/$name/private.key")

[Peer]
# hive (hub); the admin's traffic arrives through it too
PublicKey = ${HIVE_PUB}
PresharedKey = ${SPSK}
Endpoint = ${HIVE_IP}:${PORT}
AllowedIPs = ${NET}.0/24
PersistentKeepalive = 25
EOF

  cat >> "$OUT/hive/wg0.conf" <<EOF

[Peer]
# ${name}
PublicKey = ${SPUB}
PresharedKey = ${SPSK}
AllowedIPs = ${addr}/32
EOF
done

# ---- inventory ---------------------------------------------------------------
{
  echo "role,wg_ip,public_key"
  echo "hive,${NET}.1,${HIVE_PUB}"
  echo "admin,${NET}.2,${ADMIN_PUB}"
  for (( i=1; i<=N; i++ )); do
    name=$(printf 'sensor%02d' "$i")
    echo "${name},${NET}.$((10 + i)),$(cat "$OUT/$name/public.key")"
  done
} > "$OUT/inventory.csv"

echo "generated configs for hive, admin and ${N} sensor(s) in $OUT"
echo "inventory: $OUT/inventory.csv"
echo "private keys are in $OUT/*/private.key: do not commit, do not email."

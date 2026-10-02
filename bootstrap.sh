#!/usr/bin/env bash
# honey-dip bootstrap: turns a fresh VPS into a honeynet hive or sensor host.
#
#   sudo ./bootstrap.sh hive    [--pub IFACE] [--admin-ip IP] [--wg-conf FILE]
#   sudo ./bootstrap.sh sensor  [--pub IFACE] [--admin-ip IP] [--hive-pub-ip IP] [--wg-conf FILE]
#   sudo ./bootstrap.sh close     # remove the BREAK-GLASS rules once tunnel SSH is proven
#   sudo ./bootstrap.sh verify
#
# In order:
#   1. installs wireguard + nftables (apt or dnf); disables firewalld/ufw
#   2. passwordless sudo for the invoking user (T-Pot's unattended install needs it)
#   3. installs wg0.conf and brings the tunnel up (hive: also ip_forward)
#   4. renders firewall/<role>.nft with this host's values, checks and loads it
#   5. prints the T-Pot unattended install command for this role
# Normally driven by honeynet.sh from the workstation; works standalone too.
#
# Defaults: --pub is the interface holding the default route; --admin-ip is
# the address this SSH session comes from (the break-glass rules); on a sensor
# --hive-pub-ip is read from the Endpoint line of wg0.conf.
# Expects next to this script: firewall/<role>.nft and wg0.conf (or --wg-conf).
# Safe to re-run: it refreshes the configs and skips what is already done.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROLE="${1:-}"
usage() { sed -n '2,7p' "$0" >&2; }
case "$ROLE" in hive|sensor|close|verify) shift ;; *) usage; exit 2 ;; esac

PUB="" ADMIN_IP="" HIVE_PUB_IP="" WG_CONF=""
while (( $# )); do
  case "$1" in
    --pub)         PUB="$2"; shift 2 ;;
    --admin-ip)    ADMIN_IP="$2"; shift 2 ;;
    --hive-pub-ip) HIVE_PUB_IP="$2"; shift 2 ;;
    --wg-conf)     WG_CONF="$2"; shift 2 ;;
    *) usage; exit 2 ;;
  esac
done

[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }
is_ipv4() { [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; }
say() { printf '\n== %s\n' "$*"; }

. /etc/os-release
case "$ID" in
  debian|ubuntu)              FAMILY=apt; NFT_MAIN=/etc/nftables.conf ;;
  fedora|rocky|almalinux|rhel) FAMILY=dnf; NFT_MAIN=/etc/sysconfig/nftables.conf ;;
  *) echo "unsupported distribution: $ID" >&2; exit 1 ;;
esac

# ---------------------------------------------------------------- close -----
if [[ "$ROLE" == close ]]; then
  if grep -q BREAK-GLASS "$NFT_MAIN"; then
    sed -i '/BREAK-GLASS/d' "$NFT_MAIN"
    nft -c -f "$NFT_MAIN" && nft -f "$NFT_MAIN"
    echo "break-glass rules removed and ruleset reloaded; management is tunnel-only now"
  else
    echo "no break-glass rules present"
  fi
  exit 0
fi

# ---------------------------------------------------------------- verify ----
if [[ "$ROLE" == verify ]]; then
  say "interfaces";      ip -br addr show
  say "default route";   ip -o route show default | awk '{print $5; exit}'
  say "wireguard";       wg show 2>/dev/null || echo "wg0 not up"
  say "nftables"
  if nft list table inet honeynet >/dev/null 2>&1; then
    echo "inet honeynet loaded, $(nft list table inet honeynet | grep -c '^[[:space:]]*chain ') chains"
    nft list table inet honeynet | grep -q BREAK-GLASS && echo "BREAK-GLASS rules still present: run 'bootstrap.sh close' once tunnel SSH is proven"
  else
    echo "MISSING: table inet honeynet is not loaded"
  fi
  for u in nftables wg-quick@wg0 tpot; do
    printf '%-14s enabled=%s active=%s\n' "$u" "$(systemctl is-enabled "$u" 2>/dev/null || echo n/a)" "$(systemctl is-active "$u" 2>/dev/null || echo n/a)"
  done
  say "containers";      docker ps --format '{{.Names}}' 2>/dev/null | wc -l | sed 's/$/ running/'
  say "sshd listens on"; ss -ltnH 2>/dev/null | awk '{print $4}' | grep -E ':(22|64295)$' | sort -u
  say "egress drops, last 24h (expect none on a healthy box)"
  journalctl -k --since -24h --no-pager 2>/dev/null | grep -c 'egress-drop' | sed 's/$/ dropped packets logged/'
  exit 0
fi

# -------------------------------------------------------------- inputs ------
TARGET_USER="${SUDO_USER:-}"
[[ -n "$TARGET_USER" && "$TARGET_USER" != root ]] || { echo "invoke via sudo from the non-root user that will own T-Pot" >&2; exit 1; }

WG_CONF="${WG_CONF:-$HERE/wg0.conf}"
[[ -r "$WG_CONF" ]] && grep -q '^\[Interface\]' "$WG_CONF" || { echo "wg0.conf not found or not a WireGuard config: $WG_CONF" >&2; exit 1; }
NFT_TPL="$HERE/firewall/$ROLE.nft"
[[ -r "$NFT_TPL" ]] || { echo "missing $NFT_TPL" >&2; exit 1; }

PUB="${PUB:-$(ip -o route show default | awk '{print $5; exit}')}"
[[ -n "$PUB" ]] && ip link show "$PUB" >/dev/null 2>&1 || { echo "cannot determine the public interface; pass --pub" >&2; exit 1; }

if [[ -z "$ADMIN_IP" ]]; then
  ADMIN_IP="${SSH_CONNECTION%% *}"
  [[ -n "$ADMIN_IP" ]] || ADMIN_IP="$(who -m 2>/dev/null | sed -nE 's/.*\(([^)]+)\).*/\1/p')"
fi
is_ipv4 "$ADMIN_IP" || { echo "cannot determine your IPv4 address for the break-glass rule; pass --admin-ip" >&2; exit 1; }

if [[ "$ROLE" == sensor ]]; then
  HIVE_PUB_IP="${HIVE_PUB_IP:-$(sed -nE 's/^[[:space:]]*Endpoint[[:space:]]*=[[:space:]]*([0-9.]+):.*/\1/p' "$WG_CONF" | head -1)}"
  is_ipv4 "$HIVE_PUB_IP" || { echo "cannot read the hive's IPv4 endpoint from $WG_CONF; pass --hive-pub-ip" >&2; exit 1; }
fi

say "role=$ROLE pub=$PUB admin_ip=$ADMIN_IP ${HIVE_PUB_IP:+hive_pub_ip=$HIVE_PUB_IP} user=$TARGET_USER"

# ------------------------------------------------------------ packages ------
say "packages"
if [[ "$FAMILY" == apt ]]; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get -qq update && apt-get -qq install -y wireguard nftables curl wget git
  if command -v ufw >/dev/null; then ufw --force disable >/dev/null; systemctl disable --now ufw 2>/dev/null || true; fi
else
  dnf -q install -y wireguard-tools nftables curl wget git
  systemctl disable --now firewalld 2>/dev/null || true
fi

# ------------------------------------------------------- passwordless sudo --
# T-Pot's install.sh -s (unattended) refuses to run when sudo asks for a
# password. Standard on cloud images; remove /etc/sudoers.d/90-honeynet later
# if you prefer prompts.
say "sudo"
printf '%s ALL=(ALL) NOPASSWD: ALL\n' "$TARGET_USER" > /etc/sudoers.d/90-honeynet
chmod 440 /etc/sudoers.d/90-honeynet
visudo -cf /etc/sudoers.d/90-honeynet >/dev/null
echo "passwordless sudo for $TARGET_USER"

# ------------------------------------------------------------- tunnel -------
say "wireguard"
install -d -m 700 /etc/wireguard
install -m 600 -o root -g root "$WG_CONF" /etc/wireguard/wg0.conf
if [[ "$ROLE" == hive ]]; then
  echo 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/90-honeynet.conf
  sysctl -q --system
fi
systemctl enable -q wg-quick@wg0
systemctl restart wg-quick@wg0
if [[ "$ROLE" == sensor ]]; then
  printf 'waiting for a handshake with the hive'
  for _ in $(seq 1 15); do
    if wg show wg0 latest-handshakes | awk '$2 > 0 {found=1} END {exit !found}'; then echo " ok"; break; fi
    printf '.'; sleep 2
  done
  wg show wg0 latest-handshakes | awk '$2 > 0 {found=1} END {exit !found}' \
    || echo " none yet (is the hive up and bootstrapped? the tunnel will come up on its own once it is)"
else
  echo "peers configured: $(wg show wg0 peers | wc -l). Handshakes appear as the admin box and sensors connect."
fi

# ------------------------------------------------------------ firewall ------
say "nftables -> $NFT_MAIN"
tmp="$(mktemp)"
sed -E \
  -e "s|^(define pub[[:space:]]*=).*|\1 \"$PUB\"|" \
  -e "s|^(define admin_ips[[:space:]]*=).*|\1 { $ADMIN_IP }|" \
  -e "s|^(define hive_pub_ip[[:space:]]*=).*|\1 $HIVE_PUB_IP|" \
  "$NFT_TPL" > "$tmp"
nft -c -f "$tmp"
[[ -f "$NFT_MAIN" && ! -f "$NFT_MAIN.orig" ]] && cp "$NFT_MAIN" "$NFT_MAIN.orig"
install -m 644 "$tmp" "$NFT_MAIN"; rm -f "$tmp"
systemctl enable -q nftables
nft -f "$NFT_MAIN"
echo "loaded. This SSH session stays up; new sessions from $ADMIN_IP are allowed (break-glass) and from the tunnel."

# ---------------------------------------------------------------- next ------
WG_ADDR="$(sed -nE 's/^[[:space:]]*Address[[:space:]]*=[[:space:]]*([0-9.]+).*/\1/p' "$WG_CONF" | head -1)"
case "$ROLE" in
  hive)   TPOT_ARGS="-s -t h -u <webuser> -p <password>" ;;
  sensor) TPOT_ARGS="-s -t s" ;;
esac
cat <<EOF

== host ready. T-Pot's own installer is next, as $TARGET_USER (not root), unattended:

    cd ~ && curl -fsSL -o tpot-install.sh https://github.com/telekom-security/tpotce/raw/master/install.sh
    bash tpot-install.sh $TPOT_ARGS
    sudo systemctl reboot                      # sshd moves to 64295

afterwards, from the workstation over the tunnel:
    ssh -p 64295 $TARGET_USER@$WG_ADDR 'sudo honey-dip/bootstrap.sh close && sudo honey-dip/bootstrap.sh verify'
EOF
[[ "$ROLE" == sensor ]] && echo "then pair it from the workstation:  ./honeynet.sh pair <sensor name>"
exit 0

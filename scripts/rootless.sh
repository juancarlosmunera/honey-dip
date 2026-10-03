#!/usr/bin/env bash
# Run a command inside a ROOTLESS network namespace that has the admin
# WireGuard tunnel up. No sudo anywhere: pasta (passt) spawns an unprivileged
# user+net namespace with egress, and the WireGuard interface is created
# inside it. Each call is a fresh namespace and a fresh handshake
# (sub-second); nothing persists on the host.
#
#   scripts/rootless.sh <command...>
#   e.g. scripts/rootless.sh ./honeynet.sh install hive honey@<ip>
#        scripts/rootless.sh ssh -p 64295 honey@10.77.0.1
#        scripts/rootless.sh firefox --no-remote -P honeynet https://10.77.0.1:64297
#          (--no-remote: otherwise firefox hands the URL to an already running
#           instance outside the namespace, which has no tunnel)
#
# The interface is named "honeynet" so honeynet.sh's tunnel_up() sees it and
# never reaches for sudo. Local DNS inside the namespace is not available
# (the host resolver is a loopback stub); honeynet.sh only ever uses IPs.
# Needs: pasta, wireguard-tools, wireguard/out/admin/wg0.conf (gen-keys).
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
CONF="$HERE/wireguard/out/admin/wg0.conf"
(( $# )) || { echo "usage: $0 <command...>" >&2; exit 2; }
[[ -r "$CONF" ]] || { echo "no $CONF; run wireguard/gen-keys.sh first" >&2; exit 1; }
for t in pasta wg; do command -v "$t" >/dev/null || { echo "$t not found" >&2; exit 1; }; done

addr=$(sed -nE 's/^[[:space:]]*Address[[:space:]]*=[[:space:]]*//p' "$CONF" | head -1)
routes=$(sed -nE 's/^[[:space:]]*AllowedIPs[[:space:]]*=[[:space:]]*//p' "$CONF" | tr ',' ' ')
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
stripped="$tmp/wg.conf"
# Inside the namespace we are uid 0, so ssh looks in /root/.ssh (unreadable)
# and host-root files appear owned by nobody, so it refuses
# /etc/ssh/ssh_config.d/*. -F skips the system config; point known_hosts at
# the real home. Keys come from the agent (SSH_AUTH_SOCK is inherited).
userconf="$HOME/.ssh/config"; [[ -r "$userconf" ]] || userconf=/dev/null
mkdir "$tmp/bin"
printf '#!/bin/sh\nexec /usr/bin/ssh -F %q -o UserKnownHostsFile=%q "$@"\n' \
  "$userconf" "$HOME/.ssh/known_hosts" > "$tmp/bin/ssh"; chmod +x "$tmp/bin/ssh"
export PATH="$tmp/bin:$PATH"
# wg-quick(8) re-execs itself with sudo when not root, so its "strip" is
# unusable here; drop the wg-quick-only keys ourselves.
sed -E '/^[[:space:]]*(Address|DNS|MTU|Table|PreUp|PostUp|PreDown|PostDown|SaveConfig)[[:space:]]*=/d' "$CONF" > "$stripped"

# Inside: uid 0 in the namespace, real user on disk. The command's exit
# status is passed back through pasta.
pasta --foreground --config-net --quiet -- bash -c '
  set -e
  ip link add honeynet type wireguard
  wg setconf honeynet "$1"
  ip addr add "$2" dev honeynet
  ip link set honeynet up
  for r in $3; do ip route add "$r" dev honeynet; done
  shift 3
  exec "$@"
' _ "$stripped" "$addr" "$routes" "$@"

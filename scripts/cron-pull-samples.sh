#!/usr/bin/env bash
# cron-pull-samples.sh: unattended hourly wrapper around pull-samples.sh.
#
# - makes sure the NetworkManager WireGuard connection `honeynet` is up
#   (skips the run if scripts/rootless.sh is active, since both share the
#   admin key and the hive's endpoint would flip between them)
# - runs scripts/pull-samples.sh (incremental; sensors are never modified,
#   attacker servers are never contacted)
# - appends a timestamped log to samples/pull.log
#
# Install (runs at minute 7 of every hour):
#   crontab -e
#   7 * * * * /home/jcmunera/Documents/VS_Projects/honey-dip/scripts/cron-pull-samples.sh
#
# SSH auth: the admin key has a passphrase and cron has no agent, so this
# attaches to the desktop session's agent (keychain, then GNOME gcr). Runs
# need you logged in with the key unlocked; otherwise they log a skip.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
LOG="$HERE/samples/pull.log"
mkdir -p "$HERE/samples"
exec >>"$LOG" 2>&1
echo "=== $(date -u +%FT%TZ) start"

# ---- attach to the desktop session's ssh-agent (key has a passphrase) ----
agent_ok() { [[ -S "${1:-}" ]] && SSH_AUTH_SOCK="$1" ssh-add -l >/dev/null 2>&1; }
if ! agent_ok "${SSH_AUTH_SOCK:-}"; then
  unset SSH_AUTH_SOCK
  kc="$HOME/.keychain/$(hostname)-sh"
  [[ -r "$kc" ]] && . "$kc" >/dev/null
  agent_ok "${SSH_AUTH_SOCK:-}" || SSH_AUTH_SOCK="/run/user/$(id -u)/gcr/ssh"
  agent_ok "$SSH_AUTH_SOCK" || { echo "no usable ssh-agent (log in / unlock the key) - skipping"; exit 0; }
fi
export SSH_AUTH_SOCK
echo "ssh-agent: $SSH_AUTH_SOCK"

if pgrep -f 'scripts/rootless.sh' >/dev/null; then
  echo "rootless.sh is running; not touching the NM tunnel - skipping this run"
  exit 0
fi
if ! ip link show honeynet >/dev/null 2>&1; then
  echo "tunnel down; bringing up NM connection honeynet"
  nmcli connection up honeynet || { echo "could not bring tunnel up"; exit 1; }
  sleep 3
fi

"$HERE/scripts/pull-samples.sh"
rc=$?
echo "=== $(date -u +%FT%TZ) done rc=$rc"
exit $rc

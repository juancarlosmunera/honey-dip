#!/usr/bin/env bash
# honeynet.sh: the whole honeynet, driven from your workstation.
#
#   ./honeynet.sh init    <HIVE_PUBLIC_IP> <N_SENSORS>   keys, local tunnel, hive web credentials
#   ./honeynet.sh install hive     <user>@<ip>           tunnel + firewall + unattended T-Pot + reboot + checks
#   ./honeynet.sh install sensorNN <user>@<ip> [--ics]   same, pairs it; --ics = Siemens ICS (Conpot) sensor
#   ./honeynet.sh pair    sensorNN                       pairing only (what T-Pot's deploy.sh does, unattended)
#   ./honeynet.sh verify  <name>                         remote state, tunnel side, public side
#   ./honeynet.sh status                                 one line per machine
#
# Needs: ssh key login to each fresh VPS as a non-root sudo user; wireguard-tools
# and sudo locally for the admin tunnel. Debian 13 on the VPSs is the tested path.
# State lives in wireguard/out/: inventory.csv and the wg0.conf files (gen-keys),
# hosts.tsv and hive/web-credentials (written here). All of it is gitignored.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/wireguard/out"
HOSTS="$OUT/hosts.tsv"
TPOT_INSTALLER_URL="https://github.com/telekom-security/tpotce/raw/master/install.sh"
WG_LOCAL="honeynet"            # name of the wg-quick interface on this workstation
HIVE_WG="10.77.0.1"
SSH_BASE=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o ServerAliveInterval=30 -o BatchMode=yes)

die()   { echo "error: $*" >&2; exit 1; }
say()   { printf '\n== %s\n' "$*"; }
usage() { sed -n '2,9p' "$0" >&2; }
rand()  { head -c 96 /dev/urandom | base64 -w0 | tr -dc 'A-Za-z0-9' | head -c "$1"; }

role_of()  { case "$1" in hive) echo hive ;; sensor[0-9][0-9]) echo sensor ;; *) die "machine name must be 'hive' or 'sensorNN', got '$1'" ;; esac; }
wg_ip_of() { awk -F, -v n="$1" '$1==n {print $2}' "$OUT/inventory.csv" 2>/dev/null; }

# hosts.tsv: name  ssh_user  public_host  wg_ip  state
host_get() { awk -F'\t' -v n="$1" '$1==n' "$HOSTS" 2>/dev/null | tail -1; }
host_set() { # name user host wg state
  local tmp; tmp=$(mktemp)
  { [[ -f "$HOSTS" ]] && awk -F'\t' -v n="$1" '$1!=n' "$HOSTS"; printf '%s\t%s\t%s\t%s\t%s\n' "$@"; } > "$tmp"
  mv "$tmp" "$HOSTS"
}
field() { cut -f"$2" <<<"$1"; }

pub_ssh() { local target=$1 port=$2; shift 2; ssh "${SSH_BASE[@]}" -p "$port" "$target" "$@"; }
wg_ssh()  { # name [cmd...]; over the tunnel on T-Pot's SSH port
  local rec; rec=$(host_get "$1"); shift
  ssh "${SSH_BASE[@]}" -p 64295 "$(field "$rec" 2)@$(field "$rec" 4)" "$@"
}

tunnel_up() {
  ip link show "$WG_LOCAL" >/dev/null 2>&1 && return 0
  [[ -r "$OUT/admin/wg0.conf" ]] || die "no $OUT/admin/wg0.conf; run init first"
  echo "bringing up the local tunnel '$WG_LOCAL' (sudo)"
  [[ -f "/etc/wireguard/$WG_LOCAL.conf" ]] || sudo install -m 600 "$OUT/admin/wg0.conf" "/etc/wireguard/$WG_LOCAL.conf"
  sudo systemctl enable --now "wg-quick@$WG_LOCAL" 2>/dev/null || sudo wg-quick up "$WG_LOCAL"
  ip link show "$WG_LOCAL" >/dev/null 2>&1 || die "could not bring up the local tunnel"
}

# poll a remote test over the tunnel until it passes or the timeout (seconds) hits
wait_wg() { # name timeout "remote test"
  local rec; rec=$(host_get "$1"); local user; user=$(field "$rec" 2); local wg; wg=$(field "$rec" 4)
  local start; start=$(date +%s)
  while :; do
    if ssh "${SSH_BASE[@]}" -o ConnectTimeout=5 -p 64295 "$user@$wg" "$3" >/dev/null 2>&1; then echo " ok"; return 0; fi
    if (( $(date +%s) - start > $2 )); then echo " timeout"; return 1; fi
    printf '.'; sleep 10
  done
}

# ------------------------------------------------------------------ scripts run on the machines
# Hive side of pairing: a logstash web user for this sensor, appended to .env
# and to nginx's lswebpasswd (picked up without a restart). Prints the base64
# "user:password" the sensor needs. Mirrors T-Pot's deploy.sh.
hive_pair_script() { cat <<'EOF'
set -euo pipefail
name=$1
env=~/tpotce/.env
grep -q '^TPOT_TYPE=HIVE' "$env" || { echo "hive .env does not say TPOT_TYPE=HIVE" >&2; exit 1; }
user="sensor-$name"
pw=$(head -c 96 /dev/urandom | base64 -w0 | tr -dc 'a-zA-Z0-9' | head -c 32)
if command -v htpasswd >/dev/null; then enc=$(htpasswd -b -n "$user" "$pw"); else enc="$user:$(openssl passwd -apr1 "$pw")"; fi
enc_b64=$(printf '%s' "$enc" | base64 -w0)
existing=$(grep '^LS_WEB_USER=' "$env" | sed 's/^LS_WEB_USER=//' | tr -d "\"'")
kept=""
for e in $existing; do   # replace an earlier entry for the same sensor
  case "$(printf '%s' "$e" | base64 -d 2>/dev/null)" in "$user:"*) ;; *) kept="${kept:+$kept }$e" ;; esac
done
new="${kept:+$kept }$enc_b64"
sed -i "/^LS_WEB_USER=/c\\LS_WEB_USER=$new" "$env"
pwfile=~/tpotce/data/nginx/conf/lswebpasswd
{ for e in $new; do printf '%s' "$e" | base64 -d; echo; done; } | sudo tee "$pwfile" >/dev/null
printf '%s' "$user:$pw" | base64 -w0
EOF
}

# Sensor side of pairing. Mirrors T-Pot's installer/install/deploy.yml.
sensor_pair_script() { cat <<'EOF'
set -euo pipefail
b64=$1 hive=$2
env=~/tpotce/.env
cp ~/tpotce/compose/sensor.yml ~/tpotce/docker-compose.yml
set_kv() { if grep -q "^$1=" "$env"; then sed -i "s|^$1=.*|$1=$2|" "$env"; else printf '%s=%s\n' "$1" "$2" >> "$env"; fi; }
set_kv TPOT_HIVE_USER "$b64"
set_kv TPOT_HIVE_IP "$hive"
set_kv TPOT_TYPE SENSOR
set_kv WEB_USER ""
set_kv LS_WEB_USER ""
grep -E '^(TPOT_TYPE|TPOT_HIVE_IP)=' "$env"
EOF
}

# ------------------------------------------------------------------ commands
cmd_init() {
  local hive_ip=${1:?usage: init <HIVE_PUBLIC_IP> <N_SENSORS>} n=${2:?usage: init <HIVE_PUBLIC_IP> <N_SENSORS>}
  "$HERE/wireguard/gen-keys.sh" "$hive_ip" "$n"
  ( umask 077; printf 'WEB_USER=%s\nWEB_PASSWORD=%s\n' "${WEB_USER:-tpot$(rand 6)}" "${WEB_PASSWORD:-$(rand 24)}" > "$OUT/hive/web-credentials" )
  tunnel_up
  echo
  echo "init done. Local tunnel '$WG_LOCAL' is up and will handshake once the hive is installed."
  echo "hive web UI credentials: $OUT/hive/web-credentials"
  echo "next: ./honeynet.sh install hive <user>@$hive_ip"
}

cmd_install() {
  local name=${1:?usage: install <hive|sensorNN> <user>@<ip>} target=${2:?usage: install <hive|sensorNN> <user>@<ip>}
  local role; role=$(role_of "$name")
  local ics=0 _opt
  for _opt in "${@:3}"; do case "$_opt" in --ics) ics=1 ;; *) die "unknown option: $_opt" ;; esac; done
  [[ $ics == 1 && $role != sensor ]] && die "--ics applies only to a sensor"
  [[ "$target" == *@* ]] || die "target must be user@host"
  local user=${target%@*} host=${target#*@}
  [[ "$user" != root ]] || die "use a non-root sudo user; T-Pot's installer refuses root"
  local wg; wg=$(wg_ip_of "$name"); [[ -n "$wg" ]] || die "$name is not in $OUT/inventory.csv; run init first"
  [[ -r "$OUT/$name/wg0.conf" ]] || die "missing $OUT/$name/wg0.conf"
  [[ "$(field "$(host_get "$name")" 5)" == installed ]] && die "$name is already installed; use verify or pair, or delete its line in $HOSTS to force"
  if [[ $role == sensor ]]; then
    [[ "$(field "$(host_get hive)" 5)" == installed ]] || die "install the hive first"
  fi
  tunnel_up

  say "$name: preflight ($target)"
  local tries=0
  until pub_ssh "$target" 22 true 2>/dev/null; do   # cloud-init may still be creating the user
    (( ++tries >= 12 )) && die "ssh key login to $target failed after 2 min (ssh-copy-id, or check the key cloud-init/the provider injected)"
    printf '.'; sleep 10
  done
  local remote_sudo; remote_sudo=$(pub_ssh "$target" 22 'sudo -n true 2>/dev/null && echo nopasswd || echo passwd')
  local os; os=$(pub_ssh "$target" 22 '. /etc/os-release && echo "$PRETTY_NAME"')
  echo "os: $os, sudo: $remote_sudo"
  [[ "$os" == Debian* ]] || echo "note: Debian 13 is the tested path; on the RPM family T-Pot's installer re-enables firewalld (set to ACCEPT, so the honeynet rules still govern)"

  say "$name: copying bootstrap, firewall ruleset and wg0.conf"
  pub_ssh "$target" 22 'mkdir -p honey-dip/firewall'
  scp -q "${SSH_BASE[@]}" -P 22 "$HERE/bootstrap.sh" "$target:honey-dip/"
  # --ics ships the ICS ruleset as the box's sensor.nft, so bootstrap (role
  # sensor) loads it unchanged; everything else about a sensor is identical.
  local fw_src="$HERE/firewall/$role.nft"
  [[ $ics == 1 ]] && fw_src="$HERE/firewall/sensor-ics.nft"
  scp -q "${SSH_BASE[@]}" -P 22 "$fw_src" "$target:honey-dip/firewall/$role.nft"
  scp -q "${SSH_BASE[@]}" -P 22 "$OUT/$name/wg0.conf" "$target:honey-dip/"

  say "$name: bootstrap (packages, passwordless sudo, tunnel, firewall)"
  local tty=()
  [[ $remote_sudo == passwd ]] && { tty=(-t); echo "sudo will ask for $user's password once"; }
  # ${SSH_CONNECTION%% *} is expanded by the remote login shell, before sudo drops it
  ssh "${SSH_BASE[@]}" "${tty[@]}" -p 22 "$target" \
    'cd honey-dip && sudo ./bootstrap.sh '"$role"' --admin-ip "${SSH_CONNECTION%% *}"'

  say "$name: T-Pot unattended install (10-25 min, mostly image pulls; log: ~/tpot-install.log on the box)"
  local tpot_args="-s -t s"
  if [[ $role == hive ]]; then
    # shellcheck disable=SC1091
    . "$OUT/hive/web-credentials"
    tpot_args="-s -t h -u $WEB_USER -p $WEB_PASSWORD"
  fi
  pub_ssh "$target" 22 bash -s <<EOF
set -eo pipefail
cd ~
curl -fsSL -o tpot-install.sh '$TPOT_INSTALLER_URL'
bash tpot-install.sh $tpot_args </dev/null 2>&1 | tee tpot-install.log
cat /proc/sys/kernel/random/boot_id > .honeynet-installed-boot
EOF
  host_set "$name" "$user" "$host" "$wg" rebooting

  # the installer's playbook already moved sshd to 64295 (break-glass lets us in there)
  say "$name: rebooting"
  pub_ssh "$target" 64295 'sudo systemctl reboot' 2>/dev/null || pub_ssh "$target" 22 'sudo systemctl reboot' 2>/dev/null || true

  say "$name: waiting for it over the tunnel ($wg:64295)"
  wait_wg "$name" 600 '[ "$(cat /proc/sys/kernel/random/boot_id)" != "$(cat ~/.honeynet-installed-boot)" ]' \
    || die "$name did not come back within 10 min. Break-glass is still open: ssh -p 64295 $target"

  say "$name: closing break-glass; waiting for T-Pot to start"
  wg_ssh "$name" 'sudo honey-dip/bootstrap.sh close'
  wait_wg "$name" 600 'systemctl is-active -q tpot && [ "$(docker ps -q | wc -l)" -ge 3 ]' \
    || echo "T-Pot is still starting; run ./honeynet.sh verify $name in a few minutes"
  host_set "$name" "$user" "$host" "$wg" installed

  cmd_verify "$name"
  if [[ $role == hive ]]; then
    echo
    echo "hive installed. Web UI: https://$HIVE_WG:64297  (credentials: $OUT/hive/web-credentials)"
    echo "next: ./honeynet.sh install sensor01 <user>@<ip>"
  else
    cmd_pair "$name"
    [[ $ics == 1 ]] && ics_customize "$name" "$user" "$wg"
  fi
}

# Stage the Siemens S7-300 Conpot identity on an ICS sensor after pairing. The
# firewall already restricts it to Siemens-native ports; the Conpot identity
# needs on-box docker interaction, so we copy the toolkit and print the one
# manual step rather than blind-editing the compose file.
ics_customize() { # name user wg
  local name=$1 user=$2 wg=$3
  say "$name: staging the Siemens ICS (Conpot) identity toolkit"
  ssh "${SSH_BASE[@]}" -p 64295 "$user@$wg" 'mkdir -p honey-dip/ics/siemens-s7-300'
  scp -q "${SSH_BASE[@]}" -P 64295 "$HERE/ics/extract-template.sh" "$HERE/ics/customize-identity.sh" "$user@$wg:honey-dip/ics/"
  scp -q "${SSH_BASE[@]}" -P 64295 "$HERE/ics/siemens-s7-300/identity.env" "$user@$wg:honey-dip/ics/siemens-s7-300/"
  cat <<EOF

$name is up as an ICS sensor: the firewall exposes only Siemens-native ports
(80 web, 102 S7comm, 161 SNMP). One on-box step gives Conpot the S7-300
identity (the conpot image is already pulled):

  ssh -p 64295 $user@$wg
    cd honey-dip
    ./ics/extract-template.sh default ~/tpotce/data/conpot/templates/s7-300
    ./ics/customize-identity.sh ~/tpotce/data/conpot/templates/s7-300 ics/siemens-s7-300/identity.env
    # mount that dir + set CONPOT_TEMPLATE in ~/tpotce/docker-compose.yml (docs/ICS.md), then:
    sudo systemctl restart tpot

verify the identity agrees across protocols (from your workstation):
  snmpwalk -v2c -c public $wg 1.3.6.1.2.1.1.1.0
  nmap -sS -p102 --script s7-info $wg
EOF
}

cmd_pair() {
  local name=${1:?usage: pair <sensorNN>}
  [[ $(role_of "$name") == sensor ]] || die "pair takes a sensor name"
  [[ -n "$(host_get "$name")" ]] || die "$name has not been installed by this tool"
  [[ "$(field "$(host_get hive)" 5)" == installed ]] || die "install the hive first"
  tunnel_up

  say "pair $name -> hive (unattended equivalent of T-Pot's deploy.sh)"
  local hive_user_b64
  hive_user_b64=$(hive_pair_script | wg_ssh hive bash -s "$name")
  [[ -n "$hive_user_b64" ]] || die "the hive did not return a credential"

  wg_ssh hive 'cat ~/tpotce/data/nginx/cert/nginx.crt' > "$OUT/$name/hive.crt"
  [[ -s "$OUT/$name/hive.crt" ]] || die "no hive certificate yet; has the hive's T-Pot started at least once?"
  wg_ssh "$name" 'sudo tee tpotce/data/hive.crt >/dev/null' < "$OUT/$name/hive.crt"
  sensor_pair_script | wg_ssh "$name" bash -s "$hive_user_b64" "$HIVE_WG"

  say "$name: rebooting to apply, then waiting for logstash"
  local old_boot; old_boot=$(wg_ssh "$name" 'cat /proc/sys/kernel/random/boot_id')
  wg_ssh "$name" 'sudo systemctl reboot' 2>/dev/null || true
  wait_wg "$name" 600 '[ "$(cat /proc/sys/kernel/random/boot_id)" != "'"$old_boot"'" ] && systemctl is-active -q tpot && docker ps --format "{{.Names}}" | grep -q logstash' \
    || echo "logstash is not up yet; check with ./honeynet.sh status shortly"
  echo "paired. In Kibana (https://$HIVE_WG:64297) filter on this sensor's hostname; events arrive within minutes."
}

cmd_verify() {
  local name=${1:?usage: verify <name>}
  local rec; rec=$(host_get "$name"); [[ -n "$rec" ]] || die "$name has not been installed by this tool"
  local role; role=$(role_of "$name"); local host; host=$(field "$rec" 3); local wg; wg=$(field "$rec" 4)
  tunnel_up
  say "$name: remote state";  wg_ssh "$name" 'sudo honey-dip/bootstrap.sh verify' || true
  say "$name: tunnel side";   "$HERE/scripts/check-exposure.sh" "$role" "$wg" wg || true
  say "$name: public side, from this workstation (meaningful once break-glass is closed)"
  "$HERE/scripts/check-exposure.sh" "$role" "$host" public || true
}

cmd_status() {
  [[ -s "$HOSTS" ]] || die "nothing installed yet"
  tunnel_up
  printf '%-9s %-16s %-10s %-8s %-6s %s\n' NAME HOST STATE TPOT CONTS EGRESS-DROPS-24H
  while IFS=$'\t' read -r name user host wg state; do
    local out
    out=$(ssh -n "${SSH_BASE[@]}" -o ConnectTimeout=5 -p 64295 "$user@$wg" \
      'printf "%s %s %s" "$(systemctl is-active tpot)" "$(docker ps -q 2>/dev/null | wc -l)" "$(sudo journalctl -k --since -24h 2>/dev/null | grep -c egress-drop)"' 2>/dev/null \
      || echo "unreachable - -")
    # shellcheck disable=SC2086
    printf '%-9s %-16s %-10s %-8s %-6s %s\n' "$name" "$host" "$state" $out
  done < "$HOSTS"
  echo
  sudo wg show "$WG_LOCAL" latest-handshakes 2>/dev/null \
    | awk '{ printf "tunnel handshake %s: %s\n", substr($1,1,12) "...", ($2 ? strftime("%F %T", $2) : "never") }'
}

main() {
  case "${1:-}" in
    init)    shift; cmd_init "$@" ;;
    install) shift; cmd_install "$@" ;;
    pair)    shift; cmd_pair "$@" ;;
    verify)  shift; cmd_verify "$@" ;;
    status)  cmd_status ;;
    *) usage; exit 2 ;;
  esac
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi

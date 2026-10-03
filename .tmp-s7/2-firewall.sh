# Run on sensor01: replace the standard sensor ruleset with the ICS one
# (public inbound: S7comm 102/tcp and SNMP 161/udp only), behind a dead-man
# switch that restores the current ruleset after 5 minutes unless disarmed.
set -euo pipefail
LIVE=/etc/nftables.conf
TPL=~/honey-dip/firewall/sensor.nft          # the ICS ruleset, as shipped by install --ics
grep -q 'define ics_tcp' "$TPL" || { echo "$TPL is not the ICS ruleset" >&2; exit 1; }
getdef() { sudo -n sed -nE "s/^define $1[[:space:]]*=[[:space:]]*//p" "$LIVE" | head -1; }
pub=$(getdef pub); hive=$(getdef hive_pub_ip); admin=$(getdef admin_ips)
echo "live values: pub=$pub hive_pub_ip=$hive admin_ips=$admin"
[[ -n "$pub" && -n "$hive" && -n "$admin" ]]
tmp=$(mktemp)
sed -E -e "s|^(define pub[[:space:]]*=).*|\1 $pub|" \
       -e "s|^(define hive_pub_ip[[:space:]]*=).*|\1 $hive|" \
       -e "s|^(define admin_ips[[:space:]]*=).*|\1 $admin|" \
       -e 's|^(define ics_tcp[[:space:]]*=).*|\1 { 102 }      # S7comm only: Conpot HTTP is off and Snare holds 80 on this box|' \
       -e '/BREAK-GLASS/d' "$TPL" > "$tmp"
grep -nE '^define (pub|hive_pub_ip|admin_ips|ics_tcp|ics_udp)' "$tmp"
sudo -n nft -c -f "$tmp" && echo "ruleset check ok"
bk="$LIVE.standard-$(date +%Y%m%d%H%M)"
sudo -n cp -p "$LIVE" "$bk"; echo "backup: $bk"
sudo -n systemctl stop honeynet-fw-rollback.timer 2>/dev/null || true
sudo -n systemd-run --quiet --unit=honeynet-fw-rollback --on-active=300 /bin/sh -c "cp -p $bk $LIVE && nft -f $LIVE"
echo "rollback armed: $(systemctl list-timers honeynet-fw-rollback.timer --no-legend | awk '{print $1, $2, $3}')"
sudo -n install -m 644 "$tmp" "$LIVE"; rm -f "$tmp"
sudo -n nft -f "$LIVE"
echo "-- public inbound now:"; sudo -n nft list table inet honeynet | grep -E 'dport .*(102|161|1-64000)|BREAK-GLASS' | sed 's/^\s*/   /'

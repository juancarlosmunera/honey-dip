set -uo pipefail
PUB=159.203.107.135
if ! command -v conntrack >/dev/null; then
  echo "conntrack tool missing; restarting sentrypeer so docker clears its UDP flow"
  docker restart sentrypeer >/dev/null && echo "sentrypeer restarted"
  exit 0
fi
echo "== tracked flows to $PUB on non-ICS ports, before"
sudo -n conntrack -L -d "$PUB" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i ~ /^dport=/){split($i,a,"="); print $1, a[2]; break}}' | grep -vE ' (102|161|51820)$' | sort | uniq -c | sort -rn | head -10
for pd in $(sudo -n conntrack -L -d "$PUB" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i ~ /^dport=/){split($i,a,"="); print $1":"a[2]; break}}' | grep -vE ':(102|161|51820)$' | sort -u); do
  sudo -n conntrack -D -d "$PUB" -p "${pd%%:*}" --dport "${pd##*:}" >/dev/null 2>&1
done
echo "== after"; sudo -n conntrack -L -d "$PUB" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i ~ /^dport=/){split($i,a,"="); print $1, a[2]; break}}' | sort | uniq -c | sort -rn | head -5

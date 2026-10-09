#!/usr/bin/env bash
# suricata-homenet.sh  --  let Suricata's inbound rules see the sensor.  Run ON a sensor.
#
# The T-Pot Suricata image sets HOME_NET to RFC1918 only. On a DigitalOcean
# droplet the public IP sits directly on eth0, so attack traffic is addressed
# OUTSIDE HOME_NET and every "$EXTERNAL_NET -> $HOME_NET" rule (plus the
# $HTTP_SERVERS / $SQL_SERVERS / ... groups that alias it) can never match:
# no EternalBlue, no web CVEs, only direction-agnostic INFO/stream alerts.
# This keeps a pristine copy of the image's suricata.yaml, prepends eth0's
# global non-RFC1918 addresses to HOME_NET, and bind-mounts the result
# read-only over /etc/suricata/suricata.yaml. No image rebuild.
#
#   suricata-homenet.sh [iface]   (default: eth0)
#
# Idempotent: regenerates from the pristine copy every run. Backs up
# docker-compose.yml before inserting the mount. Undo: restore that backup and
# recreate suricata.
set -euo pipefail

IF="${1:-eth0}"
cd "$HOME/tpotce"
CF=docker-compose.yml
D="$HOME/tpotce/data/suricata/homenet"
mkdir -p "$D"

[ -s "$D/suricata.yaml.orig" ] || docker cp suricata:/etc/suricata/suricata.yaml "$D/suricata.yaml.orig"
grep -q '^    HOME_NET: "\[192.168.0.0/16,10.0.0.0/8,172.16.0.0/12\]"$' "$D/suricata.yaml.orig" \
  || { echo "unexpected HOME_NET in pristine suricata.yaml; refusing" >&2; exit 1; }

# eth0's global addresses that RFC1918 does not already cover
ADDRS=$(ip -o addr show dev "$IF" scope global | awk '{print $4}' | python3 -c '
import sys, ipaddress
priv = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
out = []
for line in sys.stdin:
    a = ipaddress.ip_interface(line.strip()).ip
    if not any(a in n for n in priv):
        out.append(f"{a}/{a.max_prefixlen}")
print(",".join(out))')
[ -n "$ADDRS" ] || { echo "no public address on $IF" >&2; exit 1; }

sed -E "s#^    HOME_NET: \"\[#    HOME_NET: \"[$ADDRS,#" "$D/suricata.yaml.orig" > "$D/suricata.yaml"
chmod a+r "$D/suricata.yaml"
echo "[*] HOME_NET now: $(grep -c '^    HOME_NET: ' "$D/suricata.yaml") line, $(echo "$ADDRS" | tr ',' '\n' | wc -l) public address(es) added"

python3 - "$CF" <<'PY'
import sys, shutil, time
p = sys.argv[1]
a = "     - ${TPOT_DATA_PATH}/suricata/log:/var/log/suricata"
m = "     - ${TPOT_DATA_PATH}/suricata/homenet/suricata.yaml:/etc/suricata/suricata.yaml:ro"
s = open(p).read()
if m in s:
    print("[*] mount already present"); sys.exit(0)
assert s.count(a + "\n") == 1, "suricata log volume anchor not unique"
shutil.copy(p, f"{p}.bak-homenet-{time.strftime('%Y%m%d%H%M%S', time.gmtime())}")
open(p, "w").write(s.replace(a + "\n", a + "\n" + m + "\n", 1))
print("[*] inserted suricata.yaml mount")
PY

docker compose config >/dev/null && echo "[*] compose ok"
docker compose up -d --no-deps --force-recreate suricata
# the entrypoint runs suricata-update before starting the engine
for _ in $(seq 1 36); do
  docker logs suricata 2>&1 | grep -q "Engine started" && break
  sleep 5
done
docker logs suricata 2>&1 | grep -aE "rules successfully loaded|Engine started" | tail -2
docker exec suricata grep -E '^    HOME_NET: ' /etc/suricata/suricata.yaml | sed -E 's/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/32/<public>\/32/g'

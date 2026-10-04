#!/usr/bin/env bash
# conpot-mibfix.sh  --  make Conpot serve IF-MIB / IP-MIB.  Run ON the sensor.
#
# The T-Pot Conpot image pairs a new pysnmp with the old pysnmp_mibs package,
# whose compiled MIBs spell access as "readonly"/"readwrite"/"readcreate".
# The new pysnmp only accepts "read-only"/"read-write"/"read-create", so every
# IF-MIB / IP-MIB object answers noAccess and the interface, IP and ARP tables
# walk empty (a loud honeypot tell). This copies IF-MIB.py and IP-MIB.py out of
# the running container, fixes only the setMaxAccess keywords, and bind-mounts
# them read-only over the originals for one Conpot service. No image rebuild.
#
# Only apply to a service whose template sets realistic IF/IP-MIB values: the
# stock IEC104 template, once its tables answer, leaks the Docker bridge IP
# (172.17.0.2) and Conpot's default MAC -- worse than the noAccess it replaces.
#
#   conpot-mibfix.sh [compose-service]   (default: conpot_s7300)
#
# The argument is the compose service key (stock T-Pot uses e.g. conpot_IEC104
# for container conpot_iec104). Idempotent. Backs up docker-compose.yml first.
set -euo pipefail

SVC="${1:-conpot_s7300}"
cd "$HOME/tpotce"
CF=docker-compose.yml
D="$HOME/tpotce/data/conpot/mibfix"
PM=/usr/lib/python3.12/site-packages/pysnmp_mibs
mkdir -p "$D"
CTR=$(awk -v svc="  $SVC:" '$0==svc{f=1;next} f&&/^  [^ ]/{f=0} f&&/container_name:/{print $2; exit}' "$CF")
[ -n "$CTR" ] || { echo "service $SVC not found in $CF" >&2; exit 1; }

for m in IF-MIB IP-MIB; do
  if [ ! -s "$D/$m.py" ]; then
    docker cp "$CTR:$PM/$m.py" "$D/$m.py"
    sed -i -E 's/setMaxAccess\("readonly"\)/setMaxAccess("read-only")/g;
               s/setMaxAccess\("readwrite"\)/setMaxAccess("read-write")/g;
               s/setMaxAccess\("readcreate"\)/setMaxAccess("read-create")/g;
               s/setMaxAccess\("notaccessible"\)/setMaxAccess("not-accessible")/g;
               s/setMaxAccess\("accessiblefornotify"\)/setMaxAccess("accessible-for-notify")/g' "$D/$m.py"
    chmod a+r "$D/$m.py"
    echo "[*] patched $m.py"
  fi
done

# Append the two mounts after the last entry of the service's volumes list.
python3 - "$CF" "$SVC" "$D" "$PM" <<'PY2'
import sys, re, shutil, time
p, svc, d, pm = sys.argv[1:5]
s = open(p).read()
mounts = [f"     - {d}/{m}.py:{pm}/{m}.py:ro" for m in ("IF-MIB", "IP-MIB")]
blk = re.search(rf"^  {re.escape(svc)}:\n(?:(?!^  \S|^# ).*\n)*", s, re.M)
assert blk, f"service {svc} not found"
if all(m in blk.group(0) for m in mounts):
    print("[*] mounts already present"); sys.exit(0)
vol = re.search(r"^    volumes:\n((?:^     - .*\n)+)", blk.group(0), re.M)
assert vol, "volumes list not found in service block"
at = blk.start() + vol.end()
shutil.copy(p, f"{p}.bak-mibfix-{time.strftime('%Y%m%d%H%M%S', time.gmtime())}")
open(p, "w").write(s[:at] + "".join(m + "\n" for m in mounts) + s[at:])
print("[*] inserted MIB mounts")
PY2

docker compose config >/dev/null && echo "[*] compose ok"
docker compose up -d --no-deps --force-recreate "$SVC"
sleep 12
docker logs "$CTR" 2>&1 | grep -E "server started" | tail -2

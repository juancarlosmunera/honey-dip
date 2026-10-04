#!/usr/bin/env bash
# citrix-sensor.sh  --  run ON a T-Pot sensor after honeynet.sh install/pair.
#
# Turns the box into a Citrix NetScaler Gateway front: swaps h0neytr4p (which
# also binds 443) for T-Pot's stock citrixhoneypot. The service block is taken
# from the box's own compose/tpot_services.yml, so it matches the installed
# T-Pot version. Everything else in the sensor stack stays as it is.
#
# Idempotent. Backs up docker-compose.yml first. Only cowrie-style single
# services are recreated: h0neytr4p is removed, citrixhoneypot is started.
#
# Afterwards narrow the cloud firewall to tcp 443 + icmp (+ udp 51820 from
# the hive) - the host nft for a standard sensor is broad (1-64000).
set -euo pipefail

TPOT="$HOME/tpotce"
COMPOSE="$TPOT/docker-compose.yml"
CATALOG="$TPOT/compose/tpot_services.yml"
[ -f "$COMPOSE" ] || { echo "no $COMPOSE (install/pair first)" >&2; exit 1; }
[ -f "$CATALOG" ] || { echo "no $CATALOG" >&2; exit 1; }
cd "$TPOT"

cp -n "$COMPOSE" "$COMPOSE.bak-citrix-$(date -u +%Y%m%d%H%M)" || true

python3 - "$COMPOSE" "$CATALOG" <<'PY'
import re, sys
compose_path, catalog_path = sys.argv[1:3]
s = open(compose_path).read()
cat = open(catalog_path).read()

def block(text, service):
    """The '# ... service' comment + mapping for one top-level service."""
    m = re.search(r'(?m)^# [^\n]*\n  %s:\n(?:(?!^# |^  [a-z_0-9]+:$).*\n)*' % re.escape(service), text)
    return m

if '  citrixhoneypot:\n' in s:
    print("citrixhoneypot already in docker-compose.yml")
else:
    src = block(cat, 'citrixhoneypot')
    assert src, "citrixhoneypot not found in catalogue"
    citrix = src.group(0).rstrip('\n') + '\n\n'
    old = block(s, 'h0neytr4p')
    if old:
        s = s[:old.start()] + citrix + s[old.end():]
        print("replaced h0neytr4p service block with citrixhoneypot")
    else:
        # no h0neytr4p: put citrix before the first service comment after the networks block
        m = re.search(r'(?m)^# [^\n]*\n  [a-z_0-9]+:\n', s)
        s = s[:m.start()] + citrix + s[m.start():]
        print("added citrixhoneypot service block")

# networks
s = s.replace('\n  h0neytr4p_local:\n', '\n', 1)
if '\n  citrixhoneypot_local:\n' not in s:
    s = s.replace('\nnetworks:\n', '\nnetworks:\n  citrixhoneypot_local:\n', 1)
open(compose_path, 'w').write(s)
PY

echo "== validate"
docker compose config >/dev/null && echo "compose ok"

echo "== remove h0neytr4p (443 clash)"
docker rm -f h0neytr4p 2>/dev/null && echo "removed container h0neytr4p" || echo "no h0neytr4p container"
docker network rm tpotce_h0neytr4p_local 2>/dev/null && echo "removed its network" || true

echo "== start citrixhoneypot"
docker compose up -d --no-deps citrixhoneypot
for i in $(seq 1 24); do
  sleep 5
  [ "$(docker inspect -f '{{.State.Running}}' citrixhoneypot 2>/dev/null)" = true ] && break
done
docker ps --filter name=citrixhoneypot --format '  {{.Names}}: {{.Status}} | {{.Ports}}'

echo "== local probe"
curl -sk -m 10 -o /dev/null -w '  https://127.0.0.1/ -> HTTP %{http_code}\n' https://127.0.0.1/ || echo "  no answer yet"
echo "== done. Now narrow the cloud firewall to tcp/443 + icmp (+ wg from the hive)."

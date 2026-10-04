#!/usr/bin/env bash
# build.sh  --  regenerate the Cybersecurity Awareness Month charts from the hive.
# Run from the workstation with the honeynet tunnel up. Aggregate queries only;
# the PNGs contain no attacker or sensor IPs. Writes png/*.png beside this file.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cp fetch.py fetch2.py render.py "$W/"
ssh -p 64295 -o BatchMode=yes honey@10.77.0.1 \
  "curl -s -H 'Content-Type: application/json' http://127.0.0.1:64298/logstash-*/_search -d @-" > "$W/web_all.json" <<'Q'
{"size":0,"query":{"bool":{"must":[{"terms":{"t-pot_ip_ext.keyword":["159.203.107.135","161.35.218.239","143.198.78.249"]}}],
"must_not":[{"query_string":{"query":"src_ip:(162.225.16.124 OR 149.88.17.* OR 104.248.147.202 OR 159.203.107.135 OR 161.35.218.239 OR 143.198.78.249 OR 10.77.0.*)"}},
{"terms":{"type.keyword":["P0f","Suricata","Fatt","NGINX"]}}]}},
"aggs":{"p":{"terms":{"field":"path.keyword","size":3000}},"u":{"terms":{"field":"request_uri.keyword","size":3000}},"url":{"terms":{"field":"url.keyword","size":3000}}}}
Q
( cd "$W" && python3 fetch.py data.json && python3 fetch2.py && python3 render.py ) | grep -v findfont
mkdir -p png && cp "$W"/out/*.png png/
echo "[*] charts in $(pwd)/png -- NOTE: render.py has the 58-hour window, the"
echo "    time-to-first-attack cards and the footer dates hard-coded; update them."

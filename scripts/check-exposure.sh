#!/usr/bin/env bash
# Verify what a honeynet VM exposes, from where this script runs.
#
# Run it twice per machine:
#   from a host OUTSIDE the mesh (phone hotspot, another VPS) against the
#   public IP:          check-exposure.sh hive   203.0.113.1  public
#                       check-exposure.sh sensor 198.51.100.7 public
#   from the admin workstation with the tunnel up, against the wg address:
#                       check-exposure.sh hive   10.77.0.1  wg
#                       check-exposure.sh sensor 10.77.0.11 wg
#
# Exit status is non-zero when something that must be closed is open, or
# something that must be open is not. TCP only; uses bash's /dev/tcp so it
# works without nmap. If nmap is installed, a wider scan is printed as well.
set -uo pipefail

ROLE="${1:?usage: $0 hive|sensor <ip> [public|wg]}"
IP="${2:?usage: $0 hive|sensor <ip> [public|wg]}"
SIDE="${3:-public}"

MGMT=(64294 64295 64297)
# a sample of ports T-Pot's honeypots listen on
HONEY=(21 22 23 25 80 110 143 443 445 1433 1883 3306 3389 5555 5900 8080)

fail=0
probe() { timeout 3 bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null; }
must_be_closed() {
  for p in "$@"; do
    if probe "$IP" "$p"; then echo "  FAIL  $p/tcp is reachable"; fail=1
    else echo "  ok    $p/tcp closed or filtered"; fi
  done
}
must_be_open() {
  for p in "$@"; do
    if probe "$IP" "$p"; then echo "  ok    $p/tcp reachable"
    else echo "  FAIL  $p/tcp not reachable"; fail=1; fi
  done
}

echo "== $ROLE at $IP, probing from the $SIDE side"
case "$ROLE:$SIDE" in
  hive:public)
    echo "-- management must be invisible"; must_be_closed "${MGMT[@]}"
    echo "-- honeypot ports must be invisible too (the hive is not a sensor)"; must_be_closed "${HONEY[@]}"
    ;;
  sensor:public)
    echo "-- management must be invisible"; must_be_closed "${MGMT[@]}"
    echo "-- honeypot ports (informational; which are open depends on the edition)"
    open=0
    for p in "${HONEY[@]}"; do
      if probe "$IP" "$p"; then echo "  open  $p/tcp"; open=$((open+1)); else echo "  -     $p/tcp"; fi
    done
    if (( open == 0 )); then echo "  WARN  no honeypot port answered: is T-Pot running? is \`pub\` set to the right interface?"; fail=1; fi
    ;;
  hive:wg)
    echo "-- admin access over the tunnel"; must_be_open 64295 64297
    ;;
  sensor:wg)
    echo "-- admin access over the tunnel"; must_be_open 64295
    echo "-- honeypot ports must NOT be reachable over the tunnel"; must_be_closed 22 23 80 445
    ;;
  *) echo "unknown role/side: $ROLE $SIDE" >&2; exit 2 ;;
esac

if [[ "$SIDE" == public ]] && command -v nmap >/dev/null; then
  echo "-- nmap top 200 TCP ports (connect scan, no root needed)"
  nmap -Pn -sT --top-ports 200 --open "$IP" | sed -n '/^PORT/,/^$/p'
fi

if (( fail )); then echo "== RESULT: problems found"; exit 1; fi
echo "== RESULT: as expected"

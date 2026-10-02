#!/usr/bin/env bash
# Apply a device identity to an EXTRACTED Conpot template, removing the stock
# default tells. Run ics/extract-template.sh first so this edits real files.
#
#   ics/customize-identity.sh <extracted-template-dir> [identity.env]
#   e.g. ics/customize-identity.sh ~/tpotce/data/conpot/templates/default-custom \
#            ics/siemens-s7-300/identity.env
#
# It does the safe, high-confidence part automatically: the databus/SNMP
# identity strings that Conpot ships with fixed, scanner-known values
# ("Technodrome", "Mouser Factory", "Siemens, SIMATIC, S7-200"). Literal
# string replacement (via python3), so slashes/commas in values are fine; it
# reports every change and then greps for any default tell left behind.
#
# The S7comm SZL fields (module order number, serial, plant id, module name)
# live in the s7comm template and their element names vary by Conpot version,
# so this script does NOT guess them - it prints the exact values to set and
# shows where, from your extracted files. That keeps it honest.
set -euo pipefail

DIR="${1:?usage: $0 <extracted-template-dir> [identity.env]}"
ENVF="${2:-$(dirname "$0")/siemens-s7-300/identity.env}"
[[ -d "$DIR" ]]  || { echo "not a directory: $DIR (run extract-template.sh first)" >&2; exit 1; }
[[ -r "$ENVF" ]] || { echo "identity file not found: $ENVF" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 required" >&2; exit 1; }
# shellcheck disable=SC1090
. "$ENVF"

# default tell  ->  replacement.  The combined sysDescr string is replaced
# before the bare "S7-200" so the long form is handled first.
mapfile -t PAIRS <<EOF
Siemens, SIMATIC, S7-200	${SIE_SYSDESCR}
Technodrome	${SIE_SYSTEM_NAME}
Mouser Factory	${SIE_FACILITY}
EOF

echo "== applying identity from $ENVF to $DIR"
total=0
while IFS=$'\t' read -r old new; do
  [[ -n "$old" ]] || continue
  n=$(DIR="$DIR" OLD="$old" NEW="$new" python3 - <<'PY'
import os, glob
old, new, d = os.environ["OLD"], os.environ["NEW"], os.environ["DIR"]
count = 0
for path in glob.glob(os.path.join(d, "**", "*.xml"), recursive=True):
    with open(path, encoding="utf-8") as fh: text = fh.read()
    c = text.count(old)
    if c:
        with open(path, "w", encoding="utf-8") as fh: fh.write(text.replace(old, new))
        count += c
print(count)
PY
)
  printf '  %3s x  %-28s -> %s\n' "$n" "$old" "$new"
  total=$((total + n))
done < <(printf '%s\n' "${PAIRS[@]}")
echo "  $total replacement(s)"

echo
echo "== residual default tells (should be none):"
if grep -rniE 'technodrome|mouser|s7-200' "$DIR" 2>/dev/null; then
  echo "  ^ still present - edit these by hand"
else
  echo "  none"
fi

echo
echo "== set these S7comm SZL / Modbus fields by hand in $DIR"
echo "   (grep -rniE 'order|serial|vendor|module|plant|szl|6ES7' \"$DIR\" to find them):"
printf '   module order number (MLFB) : %s\n' "$SIE_ORDER_NUMBER"
printf '   module / CPU name          : %s\n' "$SIE_MODULE_NAME"
printf '   serial number              : %s  (fictional - change)\n' "$SIE_SERIAL"
printf '   plant identification       : %s\n' "$SIE_PLANT_ID"
printf '   hardware / firmware        : HW %s / %s\n' "$SIE_HW_VERSION" "$SIE_FW_VERSION"
printf '   copyright                  : %s  (keep - real Siemens string)\n' "$SIE_COPYRIGHT"
echo
echo "== SNMP system group (set in the snmp template / databus):"
printf '   sysName                    : %s\n' "${SIE_SYS_NAME:-}"
printf '   sysLocation                : %s\n' "${SIE_SYS_LOCATION:-}"
printf '   sysContact                 : %s\n' "${SIE_SYS_CONTACT:-}"
echo
echo "== process values (set in the Modbus/S7 data blocks, to look live):"
printf '   flow %s m3/h · pressure %s bar · level %s%% · pump %s\n' \
  "${SIE_PV_FLOW_M3H:-?}" "${SIE_PV_PRESSURE_BAR:-?}" "${SIE_PV_LEVEL_PCT:-?}" "${SIE_PV_MOTOR_RUN:-?}"
echo
echo "a real S7-300 speaks S7comm + SNMP + web only; if you keep the Modbus"
echo "block, it is firewalled off by sensor-ics.nft's Siemens port set anyway."

# Run on sensor01: Siemens S7-300 identity into the extracted Conpot template,
# swap the four stock Conpot services for one conpot_s7300, restart T-Pot.
set -euo pipefail
export T=~/tpotce/data/conpot/templates/s7-300
C=~/tpotce/docker-compose.yml
set -a; . ~/honey-dip/ics/siemens-s7-300/identity.env; set +a
export SIE_SERIAL="S C-W7K219470318"   # fresh fictional serial, Siemens format

echo "== 1. template identity"
python3 - <<'PY'
import os, re, pathlib
E = os.environ; T = pathlib.Path(E["T"])
def setkeys(text, kv):
    for k, v in kv.items():
        pat = re.compile(r'(<key name="%s">\s*<value type="value">)[^<]*(</value>)' % re.escape(k))
        if pat.search(text):
            text = pat.sub(lambda m: m.group(1) + '"' + v + '"' + m.group(2), text, count=1)
        else:
            new = ('            <key name="%s">\n                <value type="value">"%s"</value>\n'
                   '            </key>\n' % (k, v))
            assert '        </key_value_mappings>' in text
            text = text.replace('        </key_value_mappings>', new + '        </key_value_mappings>', 1)
    return text
def edit(rel, fn):
    p = T/rel; s = p.read_text(); s2 = fn(s); p.write_text(s2)

edit("template.xml", lambda s: setkeys(
    re.sub(r'<entity name="protocols">[^<]*</entity>', '<entity name="protocols">s7comm, SNMP</entity>',
    re.sub(r'<entity name="description">[^<]*</entity>',
           '<entity name="description">Siemens SIMATIC S7-300 CPU 315-2 PN/DP</entity>',
    s.replace('<entity name="unit">S7-200</entity>', '<entity name="unit">S7-300</entity>'))), {
    "FacilityName":      E["SIE_FACILITY"],
    "SystemName":        E["SIE_SYSTEM_NAME"],
    "SystemDescription": E["SIE_MODULE_NAME"],
    "sysContact":        E["SIE_SYS_CONTACT"],
    "sysName":           E["SIE_SYS_NAME"],
    "sysLocation":       E["SIE_SYS_LOCATION"],
    "s7_id":             E["SIE_SERIAL"],
    "s7_module_type":    E["SIE_MODULE_NAME"],
    "sysDescr":          E["SIE_SYSDESCR"],
    "s7_mlfb":           E["SIE_ORDER_NUMBER"],
    "s7_plant_id":       E["SIE_PLANT_ID"],
    "s7_location":       "Schaltschrank 2",
}))

def s7(s):
    pairs = [
     ('<plant_ident id="W#16#0003">FacilityName</plant_ident>', '<plant_ident id="W#16#0003">s7_plant_id</plant_ident>'),
     ('<location id="W#16#000B">empty</location>', '<location id="W#16#000B">s7_location</location>'),
     ('<module_identification id="W#16#0001">empty</module_identification>',
      '<module_identification id="W#16#0001">s7_mlfb</module_identification>'),
     ('<hardware_identification id="W#16#0006">empty</hardware_identification>',
      '<hardware_identification id="W#16#0006">s7_mlfb</hardware_identification>'),
     # stock file gives firmware the same id as hardware, which overwrites the hardware entry
     ('<firmware_identification id="W#16#0006">', '<firmware_identification id="W#16#0007">'),
    ]
    for a, b in pairs:
        assert a in s, a
        s = s.replace(a, b)
    return s
edit("s7comm/s7comm.xml", s7)
edit("snmp/snmp.xml", lambda s: s.replace('<value>SystemDescription</value>', '<value>sysDescr</value>', 1))
edit("modbus/modbus.xml", lambda s: s.replace('S7-200', 'S7-300'))
edit("ftp/ftp.xml", lambda s: s.replace('Technodrome - Mouser Factory', E["SIE_FACILITY"]))

# a real S7-300 answers S7comm + SNMP; switch the rest off
for rel in ["http/http.xml","modbus/modbus.xml","ftp/ftp.xml","tftp/tftp.xml","enip/enip.xml","bacnet/bacnet.xml","ipmi/ipmi.xml"]:
    def off(s, rel=rel):
        s2, n = re.subn(r'^(<\w+ [^>]*?)enabled="True"', r'\1enabled="False"', s, count=1, flags=re.M)
        assert n == 1 or 'enabled="False"' in s.split("\n", 1)[0], rel
        return s2
    edit(rel, off)
print("template edited")
PY
echo "-- residual default tells:"
grep -rnwE 'Technodrome|Mouser|S7-200|DoE|88111222' "$T" --include=*.xml || echo "   none"
grep -rnF -e 'Pump Control Unit' -e 'IM151' "$T" --include=*.xml || true
echo "-- protocols still enabled:"; grep -lE '^<\w+ [^>]*enabled="True"' "$T"/*/*.xml | sed 's|.*/||'
echo "-- served identity:"; grep -A1 -E 'key name="(SystemName|SystemDescription|FacilityName|sysName|sysLocation|sysContact|sysDescr|s7_id|s7_mlfb|s7_plant_id|s7_location|s7_module_type|Copyright)"' "$T/template.xml" | grep -oE 'name="[^"]+"|"[^"]*"</value>' | paste - - | sed 's|</value>||; s|^|   |'
chmod -R o+rX "$T"
rm -rf ~/honey-dip/ics/s7-300-template.applied && cp -a "$T" ~/honey-dip/ics/s7-300-template.applied

echo "== 2. compose"
python3 - "$C" "$T" <<'PY'
import re, sys, pathlib
src = pathlib.Path(sys.argv[1]); tdir = sys.argv[2]; s = src.read_text()
remove = {"conpot_IEC104","conpot_guardian_ast","conpot_ipmi","conpot_kamstrup_382"}
out, skipping, removed = [], False, set()
for line in s.split("\n"):
    m = re.match(r'^  ([A-Za-z0-9_]+):\s*$', line)
    if m:
        skipping = m.group(1) in remove
        if skipping: removed.add(m.group(1)); continue
    elif skipping:
        # block ends at the next column-0 line; "#   key: x" is commented-out block content
        if line and not line[0].isspace() and not re.match(r'^#\s{2,}', line):
            skipping = False
        else:
            continue
    out.append(line)
assert removed == remove, removed
s = "\n".join(out)
s = re.sub(r'(?m)^# Conpot (IEC104|guardian_ast|ipmi|kamstrup_382) service[^\n]*\n', '', s)
for net in ["conpot_local_IEC104","conpot_local_guardian_ast","conpot_local_ipmi","conpot_local_kamstrup_382"]:
    s, n = re.subn(r'(?m)^  '+net+r':[ \t]*\n', '', s); assert n == 1, net
s, n = re.subn(r'(?m)^networks:\n', 'networks:\n  conpot_local_s7300:\n', s, count=1); assert n == 1
svc = f"""# Conpot Siemens S7-300 service (honey-dip ICS profile)
  conpot_s7300:
    container_name: conpot_s7300
    restart: always
    depends_on:
      tpotinit:
        condition: service_healthy
    environment:
     - CONPOT_CONFIG=/etc/conpot/conpot.cfg
     - CONPOT_JSON_LOG=/var/log/conpot/conpot_s7300.json
     - CONPOT_LOG=/var/log/conpot/conpot_s7300.log
     - CONPOT_TEMPLATE=/usr/lib/conpot-template
     - CONPOT_TMP=/tmp/conpot
    tmpfs:
     - /tmp/conpot:uid=2000,gid=2000
    networks:
     - conpot_local_s7300
    ports:
     - "102:102"
     - "161:161/udp"
    image: ${{TPOT_REPO}}/conpot:${{TPOT_VERSION}}
    pull_policy: ${{TPOT_PULL_POLICY}}
    read_only: true
    volumes:
     - ${{TPOT_DATA_PATH}}/conpot/log:/var/log/conpot
     - {tdir}:/usr/lib/conpot-template:ro

"""
m = re.search(r'(?m)^# Cowrie service[^\n]*\n', s) or re.search(r'(?m)^  cowrie:\n', s)
assert m, "cowrie anchor"
s = s[:m.start()] + svc + s[m.start():]
pathlib.Path(str(src) + ".new").write_text(s)
print("compose rewritten to", str(src) + ".new")
PY
cd ~/tpotce
docker compose --project-directory ~/tpotce -f "$C.new" config -q
echo "compose validates: $(docker compose --project-directory ~/tpotce -f "$C.new" config --services | wc -l) services; conpot: $(docker compose --project-directory ~/tpotce -f "$C.new" config --services | grep conpot | tr '\n' ' ')"
bk="$C.bak-$(date +%Y%m%d%H%M)"; cp -p "$C" "$bk"; mv "$C.new" "$C"; echo "backup: $bk"

echo "== 3. restart tpot"
sudo -n systemctl restart tpot
for i in $(seq 1 48); do sleep 5; [ "$(docker inspect -f '{{.State.Running}}' conpot_s7300 2>/dev/null)" = true ] && break; done
sleep 30
docker ps -a --format 'table {{.Names}}\t{{.Status}}' | grep -E "NAMES|conpot|logstash|tpotinit"
echo "running containers: $(docker ps -q | wc -l)"
echo "-- docker port conpot_s7300:"; docker port conpot_s7300 || true
echo "-- conpot_s7300 log:"; docker logs conpot_s7300 2>&1 | grep -vE '^\s*$' | tail -20

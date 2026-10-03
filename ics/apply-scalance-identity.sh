#!/usr/bin/env bash
# apply-scalance-identity.sh  --  run ON a T-Pot ICS sensor (e.g. sensor01).
#
# Dresses the malware-capture honeypots as a small Siemens site so the box is
# internally consistent with its S7-300 (Conpot) front:
#
#   SSH 22  (Cowrie)  -> SCALANCE M-800 router : banner SSH-2.0-OpenSSH_8.3,
#                        hostname "scalance", Telnet disabled (real SCALANCE
#                        firmware ships SSH-only).  [verified: a real SCALANCE
#                        S615/M-800 at FW V07.02 advertises OpenSSH_8.3]
#   SMB 445 (Dionaea) -> WinCC engineering PC on Windows 7 SP1 : real Win7 SP1
#                        SMB1 strings (Dionaea is SMBv1-only, which fits an old
#                        WinCC box - the EternalBlue demographic).
#   FTP 21  (Dionaea) -> FileZilla Server on that same PC : verified real
#                        FileZilla banner.  INTERIM: the genuine Siemens
#                        CP 343-1 FTP banner is not published anywhere public;
#                        swap welcome_msg in dionaea/conf/ftp.yaml when you can
#                        pull it from Shodan/Censys or a real device.
#
# Known limit: Cowrie still serves a Linux shell (not a SCALANCE CLI) and its
# SSH KEX/cipher list is Twisted-conch's, not OpenSSH 8.3's - a deep scanner
# can still tell.  This fixes the scan-visible banners, not the full stack.
#
# Persists via bind-mounts over the images' baked configs (same mechanism as
# the S7 Conpot template) and recreates only cowrie + dionaea. Idempotent.
set -euo pipefail

TPOT="$HOME/tpotce"
COMPOSE="$TPOT/docker-compose.yml"
[ -f "$COMPOSE" ] || { echo "no $COMPOSE" >&2; exit 1; }
cd "$TPOT"
# .env is not purely shell-sourceable (some YAML-ish lines), so read the one
# var we need directly.
DATA="$(grep -E '^TPOT_DATA_PATH=' "$TPOT/.env" | tail -1 | cut -d= -f2- | sed 's/[[:space:]]*#.*//; s/^["'\'']//; s/["'\'']$//')"
[ -n "$DATA" ] || { echo "TPOT_DATA_PATH not found in .env" >&2; exit 1; }
case "$DATA" in /*) ;; *) DATA="$TPOT/${DATA#./}";; esac   # resolve relative

PERSONA="ubuntu-jammy"
PCFG="/home/cowrie/cowrie/personas/$PERSONA/cowrie.cfg"
mkdir -p "$DATA/cowrie/conf" "$DATA/dionaea/conf"

echo "== cowrie.cfg: SCALANCE identity (derived from persona $PERSONA)"
docker exec cowrie cat "$PCFG" \
 | sed -e 's/^hostname = .*/hostname = scalance/' \
       -e 's#^ssh_version = .*#ssh_version = OpenSSH_8.3, OpenSSL 1.1.1g  21 Apr 2020#' \
       -e 's/^version = SSH-2.0-OpenSSH.*/version = SSH-2.0-OpenSSH_8.3/' \
 | awk '/^\[telnet\]/{t=1} t&&/^enabled = true/{$0="enabled = false"; t=0} {print}' \
 > "$DATA/cowrie/conf/cowrie.cfg"
grep -q 'version = SSH-2.0-OpenSSH_8.3' "$DATA/cowrie/conf/cowrie.cfg" || { echo "cowrie.cfg gen failed" >&2; exit 1; }

echo "== dionaea smb.yaml: WinCC PC on Windows 7 SP1"
docker exec dionaea cat /opt/dionaea/etc/dionaea/services/smb.yaml \
 | sed -e 's/native_os: .*/native_os: Windows 7 Professional 7601 Service Pack 1/' \
       -e 's/native_lan_manager: .*/native_lan_manager: Windows 7 Professional 6.1/' \
       -e 's/server_name: .*/server_name: WINCC-ES1/' \
       -e 's/primary_domain: .*/primary_domain: WORKGROUP/' \
       -e 's/oem_domain_name: .*/oem_domain_name: WORKGROUP/' \
 > "$DATA/dionaea/conf/smb.yaml"
grep -q '7601 Service Pack 1' "$DATA/dionaea/conf/smb.yaml" || { echo "smb.yaml gen failed" >&2; exit 1; }

echo "== dionaea ftp.yaml: FileZilla Server banner (interim)"
cat > "$DATA/dionaea/conf/ftp.yaml" <<'YAML'
- name: ftp
  config:
    root: /opt/dionaea/var/dionaea/roots/ftp
    response_messages:
      welcome_msg: "220-FileZilla Server 0.9.54 beta\r\n220-written by Tim Kosse (tim.kosse@filezilla-project.org)\r\n220 Please visit https://filezilla-project.org/"
YAML

echo "== docker-compose.yml: bind-mounts + pin persona + drop telnet port"
cp -n "$COMPOSE" "$COMPOSE.bak-identity-$(date -u +%Y%m%d%H%M)" || true
python3 - "$COMPOSE" "$PERSONA" "$PCFG" <<'PY'
import sys
path, persona, pcfg = sys.argv[1:4]
s = open(path).read()
if 'COWRIE_PERSONA' not in s:
    s = s.replace('    container_name: cowrie\n',
                  '    container_name: cowrie\n    environment:\n      COWRIE_PERSONA: %s\n' % persona, 1)
    s = s.replace('      - ${TPOT_DATA_PATH}/cowrie/log/tty:/home/cowrie/cowrie/log/tty\n',
                  '      - ${TPOT_DATA_PATH}/cowrie/log/tty:/home/cowrie/cowrie/log/tty\n'
                  '      - ${TPOT_DATA_PATH}/cowrie/conf/cowrie.cfg:%s:ro\n' % pcfg, 1)
    s = s.replace('      - "23:23"\n', '', 1)
if 'dionaea/conf/smb.yaml' not in s:
    s = s.replace('     - ${TPOT_DATA_PATH}/dionaea/rtp:/opt/dionaea/var/dionaea/rtp\n',
                  '     - ${TPOT_DATA_PATH}/dionaea/rtp:/opt/dionaea/var/dionaea/rtp\n'
                  '     - ${TPOT_DATA_PATH}/dionaea/conf/smb.yaml:/opt/dionaea/etc/dionaea/services/smb.yaml:ro\n'
                  '     - ${TPOT_DATA_PATH}/dionaea/conf/ftp.yaml:/opt/dionaea/etc/dionaea/services/ftp.yaml:ro\n', 1)
open(path, 'w').write(s)
print("compose updated")
PY

echo "== validate + recreate cowrie, dionaea"
docker compose config >/dev/null
docker compose up -d --no-deps cowrie dionaea
sleep 6
docker ps --filter name=cowrie --filter name=dionaea --format '  {{.Names}}: {{.Status}}'
echo "== done"

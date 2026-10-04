# Siemens S7-300 Conpot template (hardened)

Overlays the stock Conpot `s7-300` template with a plausible-plant persona to
beat automated honeypot fingerprinting (Censys/Shodan/nmap `s7-info`).

## What this fixes vs stock Conpot

| Field | Stock (tell) | Hardened |
|---|---|---|
| `sysContact` | `leitstand@example.invalid` (German, RFC-2606 reserved) | `scada@ps2.local` |
| `sysObjectID` | `0.0` | `1.3.6.1.4.1.4196.1.1.5.2.21` (Siemens enterprise) |
| SNMP IF-MIB | absent (empty walk) | populated, ifIndex=1, Siemens OUI `00:0e:8c` |
| SNMP IP-MIB | absent | ipAddrTable @ 192.168.0.1/24 |
| SNMP ipNetToMedia (ARP) | absent | 2 plant neighbors (SCALANCE gw, HMI) |
| S7 `firmware_identification` (SZL 0x11/0x07) | empty | `V 2.6.0` |
| `s7_id` | `S C-W7K219470318` (Conpot default, Google-indexed) | rotated |

MAC addresses use Siemens OUIs:
- Device: `00:0e:8c:5f:2a:71`
- Gateway (SCALANCE): `00:0e:8c:a1:1b:02`
- HMI: `00:1b:1b:7c:4d:10`

## Layout (bind-mount target on sensor)

```
~/tpotce/data/conpot/templates/s7-300/
  template.xml           <- this file (databus)
  snmp/snmp.xml          <- MIB -> databus mapping
  s7comm/s7comm.xml      <- SSL (System Status List) mapping
  <stock subdirs unchanged: bacnet enip ftp http ipmi modbus ssl tftp>
```

Only three files are managed by this repo; everything else stays from the
baked image via the `templates/s7-300` bind-mount already in the compose file.

## Required: MIB access fix

The T-Pot Conpot image's `pysnmp_mibs` IF-MIB/IP-MIB use legacy access
keywords the bundled pysnmp rejects, so those tables answer `noAccess` no
matter what the template says (stock templates included). Run once per
sensor, on the sensor, before or after deploying the template:

```bash
ssh -p 64295 honey@10.77.0.11 'bash -s' < ics/siemens-s7-300/conpot-mibfix.sh
```

A T-Pot reinstall that regenerates `docker-compose.yml` drops the mounts;
rerun the script.

## Deploy

```bash
# From the workstation, with the honeynet NM tunnel up:
scp -P 64295 \
  ics/siemens-s7-300/template/template.xml \
  honey@10.77.0.11:tpotce/data/conpot/templates/s7-300/template.xml
scp -P 64295 \
  ics/siemens-s7-300/template/snmp/snmp.xml \
  honey@10.77.0.11:tpotce/data/conpot/templates/s7-300/snmp/snmp.xml
scp -P 64295 \
  ics/siemens-s7-300/template/s7comm/s7comm.xml \
  honey@10.77.0.11:tpotce/data/conpot/templates/s7-300/s7comm/s7comm.xml

ssh -p 64295 honey@10.77.0.11 \
  'cd tpotce && docker compose up -d --no-deps --force-recreate conpot_s7300'
```

## Verify (from any non-hive, non-workstation VPS)

```bash
snmpwalk -v2c -c public <sensor01-public-ip> system
snmpwalk -v2c -c public <sensor01-public-ip> ifTable
snmpwalk -v2c -c public <sensor01-public-ip> ipAddrTable
snmpwalk -v2c -c public <sensor01-public-ip> ipNetToMediaTable
nmap -sV --script s7-info -p 102 <sensor01-public-ip>
```

Note: the hive and sensors cannot run this check -- their egress allowlist
drops outbound 102/161. Use an outside VPS, or confirm from real scanner
sessions in `~/tpotce/data/conpot/log/conpot_s7300.log`.

MAC values are set as `bytes.fromhex(...)` (databus values are evaluated as
Python); a `"0x..."` string loses the leading zero byte and returns 5 octets.

Expected: non-empty IF-MIB with Siemens OUI, non-empty IP table, non-empty
ARP table, S7 firmware `V 2.6.0`, module `6ES7 315-2EH13-0AB0`.

## Rollback

`git checkout <prev-commit> -- ics/siemens-s7-300/template/` on the workstation
then rerun the three `scp` lines + the compose recreate.

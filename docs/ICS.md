# Building a believable ICS honeypot sensor

For security research and teaching. The goal is a sensor that looks enough like
a real industrial device that scanners and attackers interact with it, so you
capture ICS reconnaissance and attack traffic instead of being skipped as an
obvious decoy. Nothing here hides activity from your provider or from
defenders; the egress rules (below) do the opposite.

## Conpot, and what it emulates

T-Pot's ICS honeypot is **Conpot** (`dtagdevsec/conpot` image). It emulates the
protocols field devices speak. T-Pot ships it as several containers, one per
profile, each selected by the `CONPOT_TEMPLATE` environment variable:

| `CONPOT_TEMPLATE` | Emulates | Host ports (from T-Pot's compose) |
|---|---|---|
| `default` | Siemens S7-200 PLC + HMI | 80, 102, 161/udp, 502, 2121, 44818, 47808/udp |
| `IEC104` | IEC 60870-5-104 RTU | 2404 |
| `guardian_ast` | Veeder-Root fuel tank gauge | 10001 |
| `ipmi` | IPMI BMC | 623/udp |
| `kamstrup_382` | Kamstrup smart meter | 1025, 50100 |

The protocols in the `default` profile: HTTP (80, the device web page), S7comm
(102), SNMP (161), Modbus (502), FTP (2121→21), EtherNet/IP (44818), BACnet
(47808). This doc uses `default` (Siemens S7) as the baseline; the method is
the same for the others.

## Principle 1: a focused profile, not the zoo

A standard T-Pot sensor runs ~20 honeypots on one IP. A real PLC does not also
run SSH, Telnet, SMB, MSSQL, RDP and a mail server. One IP answering Modbus
*and* all of those is the single clearest honeypot signal, and it is what
Shodan's honeypot scoring keys on.

So an ICS sensor runs **Conpot and little else**. Two ways to get there:

- **Trim the compose.** After `install.sh`, edit `~/tpotce/docker-compose.yml`
  to keep the `conpot_*` service(s) you want plus T-Pot's logging/shipping
  services, and remove the other honeypots. `~/tpotce/compose/customizer.py`
  generates a compose from a selected service set and checks for port
  conflicts; use it rather than hand-deleting if you can.
- **Match the firewall.** Deploy with `firewall/sensor-ics.nft` instead of
  `sensor.nft`. It opens only the ICS ports (80/102/502/44818 tcp, 161/47808
  udp), so even if a honeypot you forgot is still running, the internet cannot
  reach it. To use it with the existing tooling, copy it over the sensor role
  file before bootstrap, or point bootstrap at it:
  `cp firewall/sensor-ics.nft firewall/sensor.nft` on your workstation before
  `honeynet.sh install`, or install it by hand per `DEPLOY.md` section 6.

## Principle 2: change the default identity, consistently

Conpot's `default` template ships with identity strings that every scanner and
every honeypot-detection script already knows. These are the tells to change:

| Where | Default value | Element |
|---|---|---|
| Databus (template.xml) | `Technodrome` | `SystemName` key |
| Databus (template.xml) | `Mouser Factory` | `FacilityName` key |
| Databus (template.xml) | `Siemens, SIMATIC, S7-200` | `SystemDescription` key |
| Modbus (modbus/modbus.xml) | `Siemens` | `<device_info><VendorName>` |
| Modbus | `SIMATIC` | `<ProductCode>` |
| Modbus | `S7-200` | `<MajorMinorRevision>` |

`SystemName` "Technodrome" and `FacilityName` "Mouser Factory" are placeholder
jokes in the shipped template; leaving them is an instant giveaway. The SNMP
responder and the HTTP page read identity from the same databus keys, so
changing the databus changes them everywhere at once — which is the point:
**every protocol must agree on one device.**

### How to edit

1. On the sensor, pull the real template out of the image so you edit genuine
   files, not a guess: `ics/extract-template.sh default ~/tpotce/data/conpot/templates/s7-custom`
   (confirm the paths it prints; the schema varies slightly by Conpot version).
2. Choose one coherent identity and apply it everywhere. Example — a Schneider
   Modicon instead of the default Siemens:
   - `template.xml` databus: `SystemName` → `M340-PLC-01`, `FacilityName` →
     a plausible-but-fictional site name, `SystemDescription` → `Schneider
     Electric BMX P34 2020, Modicon M340`.
   - `modbus.xml` `<device_info>`: `VendorName` → `Schneider Electric`,
     `ProductCode` → `BMXP342020`, `MajorMinorRevision` → `02.70`.
   - Keep SNMP `sysDescr`, the HTTP server header and any HMI page text telling
     the same story. Grep the extracted dir for the old strings to be sure none
     survive: `grep -rniE 'technodrome|mouser|simatic|s7-200|siemens' .`
3. Mount the edited dir and point `CONPOT_TEMPLATE` at it (the extract script
   prints the exact compose lines). Restart: `systemctl restart tpot`.

Pick a device that actually exists and whose firmware version is real; a
`MajorMinorRevision` that no real unit ever shipped is itself a tell.

## Principle 3: data that looks alive

- **Modbus/registers:** the `<blocks>`/`<block>` values in `modbus.xml` are
  static by default. Static readings across many polls read as fake. Conpot's
  live-value support is limited (see mushorg/conpot issue #372); the practical
  options are to set plausible starting values that match the pretended process
  (e.g. a tank level, a motor speed) and accept the limitation, or to drive
  values with Conpot's databus/`eval` features where your version supports them.
- **SNMP:** set uptime, contact and location to match the identity, not the
  defaults.
- **HTTP/HMI:** the default web page is recognisable; replace it with something
  consistent with the device, or close port 80 if the real model has no web UI.

## Principle 4: egress stays tight

`firewall/sensor-ics.nft` is a strict outbound allowlist: the WireGuard tunnel
to the hive, DNS, NTP, and 80/443 for maintenance only. Conpot does not fetch
payloads, so there is no reason for this box to open any other outbound
connection, and any attempt is logged (`honeynet egress-drop`) and should be
treated as a compromise. This both protects third parties and gives you a clean
story for an abuse desk (see `PROVIDERS.md`): the device only listens.

## Verify the disguise

After a week of exposure, from off the mesh:

- **Shodan:** look up the sensor IP. Check whether it is tagged as a honeypot /
  Conpot, and its Honeyscore. Shodan ICS filters worth knowing: `tag:ics`,
  `product:conpot`. If it shows as Conpot, an identity string leaked — re-grep
  the template.
- **Censys:** check how it fingerprints the services and whether the protocol
  banners agree with each other.
- `scripts/check-exposure.sh sensor <public-ip> public` confirms only the ICS
  ports are open and management is closed.

## Honest limits

Conpot is protocol emulation. Done well, this is convincing to mass scanners
and automated tooling, which is where your data volume comes from. A patient
human doing deep protocol analysis (malformed-frame handling, timing, S7
function coverage) can often still tell it is Conpot. Closing that last gap
means a virtualized real PLC runtime or hardware-in-the-loop — a much larger
project, with vendor-firmware licensing to consider — and is out of scope here.

Treat ICS attack traffic, and any files it carries, with the same care as the
rest of the honeynet: analyze only in the isolated sandbox (`libvirt/`), never
on your workstation.

## Sources

- T-Pot Conpot service definitions (image, templates, ports): https://github.com/telekom-security/tpotce/blob/master/docker/conpot/docker-compose.yml
- Conpot project and templates: https://github.com/mushorg/conpot
- Conpot customization (template.xml, device_info, databus): https://conpot.readthedocs.io/en/latest/usage/customization.html
- Static vs. live register values: https://github.com/mushorg/conpot/issues/372

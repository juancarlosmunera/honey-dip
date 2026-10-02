# honey-dip

A distributed T-Pot honeynet with the operational glue T-Pot leaves to you:
one private **Hive** on a VPS, N internet-facing **Sensors** on other
providers and regions, a WireGuard mesh carrying all management and
sensor-to-hive traffic, host firewalls that keep management invisible and
egress controlled, an isolated local **sandbox** for the samples, and one
script that deploys all of it from your workstation.

T-Pot itself is upstream: <https://github.com/telekom-security/tpotce>.

## Deployment model

**This is not a container you deploy.** T-Pot already runs as ~20 Docker
containers (Cowrie, Dionaea, Suricata, Elastic, ...) that its own installer
manages on the host. What honey-dip adds, WireGuard and nftables, has to live
on the VPS host because it governs the host's network namespace and gates the
ports Docker publishes. The VPS is the VM; the deployable unit is **one fresh
VPS that accepts your SSH key**.

```
providers/digitalocean.sh <ssh-key-name> nyc3 sgp1       # optional: creates hive + 1 sensor on DigitalOcean
./honeynet.sh init    <HIVE_PUBLIC_IP> 1                 # keys, local tunnel, hive web credentials
./honeynet.sh install hive     honey@<HIVE_PUBLIC_IP>    # ~15-25 min, unattended
./honeynet.sh install sensor01 honey@<SENSOR_IP> --ics   # ~15 min, pairs itself; --ics = Siemens ICS sensor
./honeynet.sh status
```

Which provider: `docs/PROVIDERS.md`. Short version: Hetzner for the hive and
an EU sensor, DigitalOcean for a second sensor on another network, Vultr for
continents nobody else covers (after a ticket to unblock inbound 445).
`cloud-init/user-data.yaml` creates the `honey` user on any cloud-init
provider so `honeynet.sh` can log in straight away.

`install` copies the pieces over, runs `bootstrap.sh` (tunnel + firewall),
runs T-Pot's installer in its unattended mode, reboots, waits for the machine
over the tunnel, closes the break-glass rule, verifies from inside and from
outside, and for sensors pairs with the hive. `docs/DEPLOY.md` has every step.

## Topology

```
                   internet (attackers)
                           |
            +--------------+--------------+
            |              |              |
        Sensor 1       Sensor 2       Sensor N     public: TCP/UDP 1-64000 (honeypots)
      10.77.0.11     10.77.0.12     10.77.0.1N     management: wg0 only
            \              |              /
             \    WireGuard 10.77.0.0/24 /
              +------------+------------+
                           |
                     Hive 10.77.0.1                public: UDP 51820 only
              (Elastic, Kibana, data store)        everything else: wg0 only
                           |
                   Admin 10.77.0.2  (your workstation, wg client)
                           .
                           .  offline transfer: encrypted archive on an ISO
                           .
                 Sandbox VM (libvirt, isolated network, no route anywhere)
```

The hive is also the WireGuard hub: the admin workstation reaches sensors
*through* it, so sensors never need an inbound rule for your changing home IP,
and a compromised sensor can reach exactly one thing: the hive's intake port.

## Sizing

Upstream minimums are from the T-Pot README's requirements table (it lists no
CPU figure). The "comfortable" column is this repo's recommendation.

| Machine | Upstream minimum | Comfortable | Notes |
|---|---|---|---|
| Hive | 16 GB RAM, 256 GB SSD | 4 vCPU, 16-32 GB RAM, 256-512 GB NVMe/SSD | RAM goes to Elasticsearch, Logstash and Kibana (three JVMs). Disk grows with sensors x 30-day retention; plan ~50-80 GB per busy sensor. Shared vCPUs are fine; fast disk matters more than cores. |
| Sensor | 8 GB RAM, 128 GB SSD | 2-4 vCPU, 8 GB RAM, 128 GB SSD | Suricata is the heaviest process, then ~20 honeypot containers at 50-300 MB each. Trimmed to a handful of honeypots (or T-Pot's Mini edition), 4 GB works. |
| Sandbox | - | 4 vCPU, 8 GB RAM, 60 GB | Local libvirt VM. Snapshot clean, revert after every detonation. |
| Admin | - | anything | `wireguard-tools`, `nmap`, `p7zip`, `genisoimage`; sudo for the local tunnel. |

Bandwidth is not the constraint: brute-force sessions are tiny and payloads
are KB to a few MB. A sensor typically moves a few GB per day; the 1 TB+
monthly quotas most VPS plans include are ample. Upstream tests on Telekom's
cloud and notes community success on Azure and GCP; other providers work but
are untested by the T-Pot team, which is one more reason for the verify step.

## Ports that matter

| Port | Role | Source |
|---|---|---|
| 64294/tcp | sensor to hive data transmission (NGINX reverse proxy) | T-Pot README |
| 64295/tcp | SSH; T-Pot's installer moves sshd here | T-Pot README |
| 64297/tcp | NGINX reverse proxy for the web UI (Kibana, maps, tools) | T-Pot README |
| 51820/udp | WireGuard | our choice |

All three 642xx ports are reachable **only over wg0** in these rulesets.

## Layout

```
honeynet.sh                  init / install / pair / verify / status, from the workstation
providers/hetzner.sh         one command: hive + sensors on Hetzner Cloud with the cloud-init below
providers/digitalocean.sh    same, on DigitalOcean (doctl) - card/PayPal signup, no ID documents
cloud-init/user-data.yaml    first-boot user "honey" (key, passwordless sudo) for any cloud-init provider
bootstrap.sh                 runs on each VPS: packages, passwordless sudo, tunnel, firewall; also close / verify
wireguard/gen-keys.sh        generates wg0.conf for hive, admin and each sensor
firewall/hive.nft            nftables ruleset for the hive (bootstrap renders it)
firewall/sensor.nft          nftables ruleset for a general sensor (bootstrap renders it)
firewall/sensor-ics.nft      ICS sensor ruleset: Siemens S7 native ports only (80/102/161), strict egress
ics/extract-template.sh      pull Conpot's real template out of the image to customise it
ics/customize-identity.sh    apply a device identity to an extracted template, stripping the default tells
ics/siemens-s7-300/          Siemens S7-300 CPU 315-2 PN/DP identity (identity.env)
docs/ICS.md                  building a believable ICS/SCADA (Conpot) sensor: profile, Siemens identity, verification
scripts/check-exposure.sh    verifies what a VM exposes, from outside and over wg
scripts/pack-samples.sh      pulls captured samples into an encrypted archive + ISO
libvirt/isolated-net.xml     isolated libvirt network for the sandbox
libvirt/create-sandbox.sh    creates the sandbox VM on this workstation
docs/DEPLOY.md               the four commands, what they do, verification, operations, manual path
docs/PROVIDERS.md            provider comparison, recommendation, per-provider commands, abuse-notice reply
```

## Conventions

- Generated keys, configs, `hosts.tsv` and the hive's web credentials live in
  `wireguard/out/` (gitignored). Never commit them. Each machine receives only
  its own `wg0.conf`.
- Both rulesets carry rules tagged `BREAK-GLASS` keyed on the IP you install
  from. `honeynet.sh install` removes them as soon as SSH over the tunnel is
  proven; `bootstrap.sh verify` nags if they are still there.
- Debian 13 is the tested base. T-Pot's installer works on the RPM family too
  but re-enables firewalld there.
- Captured samples are live malware. They leave a sensor only inside a
  password-protected archive (password `infected`) and are opened only inside
  the sandbox VM. `scripts/pack-samples.sh` never writes them unencrypted.
- Unexpected outbound traffic from a sensor is an incident, not noise. The
  rulesets log it under the kernel log prefix `honeynet egress-drop`, and
  `honeynet.sh status` shows the 24-hour count per machine.

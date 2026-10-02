# Choosing VPS providers

Checked October 2026. Prices move; treat them as orders of magnitude and
check the provider's page or CLI before ordering.

## What matters, in order

1. **Inbound ports are not filtered upstream.** Sensors need 1-64000 open, and
   the samples come mostly over 22/23 (Cowrie), 445 (Dionaea) and 5555 (ADB).
   A provider that filters 445 costs you most Windows-targeting binaries.
2. **The abuse desk tolerates a honeypot that only listens.** Nobody's terms
   mention honeypots. What gets accounts closed is not answering abuse or
   CERT notices in time, or a box that scans or sends mail, which the sensor
   ruleset makes impossible. Have the reply template below ready.
3. **cloud-init and a CLI**, so `cloud-init/user-data.yaml` creates the user
   and `honeynet.sh` can take it from there.
4. **Debian 13 image.** It is the tested base.
5. **RAM per euro.** The hive wants 16 GB; sensors 8 GB.

The hive is the easy one: it exposes nothing but UDP 51820, so any provider
with cheap RAM works, and it will never be the subject of an abuse notice.
The sensors are where the provider choice matters.

## The candidates

| Provider | 8 GB sensor | 16 GB hive | Inbound filtering | Terms & abuse | Regions | Notes |
|---|---|---|---|---|---|---|
| **Hetzner Cloud** | CX33 4 vCPU/8 GB/80 GB, ~€6.5-8.5 (EU); CPX31 ~€14-17 (US) | CX43 8 vCPU/16 GB/160 GB, ~€12-16 | None known | Terms silent on honeypots, forbid DDoS, spam, open relays, mining. Forwards abuse/CERT-Bund notices with 6-48 h deadlines; well trodden for T-Pot. May ask for ID at signup. | Nuremberg, Falkenstein, Helsinki, Ashburn, Hillsboro, Singapore | IPv4 +€0.50/mo. 20 TB traffic in EU, less in US/SG. `hcloud` CLI, cloud-init. Prices rose up to ~33% on 1 April 2026; check `hcloud server-type list`. |
| **DigitalOcean** | s-4vcpu-8gb, $48 | 8 vCPU/16 GB, $96 | None known; outbound SMTP blocked | AUP forbids probing/scanning and harmful software, nothing about passive honeypots; an NPS study picked DO because it "did not discourage security applications such as honeypots". Many T-Pot write-ups. | NYC, SFO, Toronto, London, Amsterdam, Frankfurt, Bangalore, Singapore, Sydney | 2x Hetzner's price. `doctl`, cloud-init. Good second network for a US or APAC sensor. |
| **Vultr** | vc2-4c-8gb, $40 | 16 GB, $80 | **Blocks inbound 137/138/139/445 and 25 by default**; a support ticket removes them. Permanently blocks 17/19/1900/53413/11211. | AUP page could not be retrieved for this check; T-Pot-on-Vultr guides exist. | 33 regions incl. São Paulo, Santiago, Mexico City, Johannesburg, Tel Aviv, Mumbai, Tokyo, Seoul | Only choice for several continents. Open the 445 ticket before deploying a sensor; the permanent blocks only cost you ddospot's ports. |
| **Contabo** | Cloud VPS 4: 4 vCPU/8 GB/100 GB, €5.50 | Cloud VPS 8: 8 vCPU/24 GB/300 GB, €14 | Unknown | Terms not reviewed here; support and abuse handling are slow by reputation. | EU, UK, US (3), Singapore, Japan, India, Australia | Cheapest RAM; the €5.50/€14 are 24-month effective rates, monthly terms cost more and may carry a setup fee. cloud-init and API exist. Debian 13 not listed on the plan page at check time. Fine for the hive, riskier for sensors. |
| Oracle Cloud Free Tier | 4 OCPU / 24 GB ARM, free | same | Security lists must be opened | Accounts get terminated without explanation; capacity for ARM shapes is scarce. | many | Tempting for a free hive. Do not make it the only copy of anything you care about. |

## Recommendation

**Start on Hetzner, add DigitalOcean for the second sensor.**

- Hive: Hetzner `cx43` in Nuremberg or Falkenstein.
- Sensor 1: Hetzner `cx33` in Helsinki (a different country and network path
  from the hive, same account and CLI).
- Sensor 2: DigitalOcean `s-4vcpu-8gb` in Singapore or New York. A second
  provider gives you a second network, which changes who scans you, and a
  second abuse desk, so one unhappy provider cannot take the whole honeynet down.
- Later: Vultr for South America or Africa, after the 445 ticket.

Roughly €25-30/month for hive + Hetzner sensor, plus $48 for the DO sensor.
Hetzner alone (hive + 2 EU sensors) lands around €25-35/month.

One command creates the Hetzner machines with the right user already on them:

```
dnf install hcloud
hcloud context create honeynet            # paste a read/write API token (project > Security > API tokens)
providers/hetzner.sh <ssh-key-name> nbg1 hel1 ash    # hive in Nuremberg, sensors in Helsinki and Ashburn
```

It prints the `honeynet.sh init` and `install` commands with the new IPs.
The sensor type defaults to `cx33` in EU/Singapore and `cpx31` in the US
locations (no CX series there); override with `HIVE_TYPE` and
`SENSOR_TYPE_<location>` if a type is unavailable.

## DigitalOcean, one command

Same experience as the Hetzner provisioner, and DO's signup needs only a
card/PayPal — no ID document, no biometric check. New accounts get $200 credit
for 60 days, which covers a hive + sensor for roughly two months.

```
dnf install doctl
doctl auth init                              # paste an API token (API > Tokens, read+write)
./providers/digitalocean.sh <ssh-key-name> nyc3 sgp1   # hive in NYC, sensor in Singapore
```

It creates the droplets (Debian 13, the `honey` user via cloud-init) and prints
the `honeynet.sh init` / `install` lines — with `--ics` on the sensor so it
comes up as the Siemens ICS honeypot. Sizes default to s-8vcpu-16gb (hive) and
s-4vcpu-8gb (sensor); override with `HIVE_SIZE` / `SENSOR_SIZE`.

## The others, by hand

Render the cloud-init once: `sed "s|SSH_PUBLIC_KEY|$(cat ~/.ssh/id_ed25519.pub)|" cloud-init/user-data.yaml > wireguard/out/user-data.yaml`

DigitalOcean (confirm slugs with `doctl compute image list-distribution` and `doctl compute size list`):

```
doctl compute droplet create honey-sensor02 --region sgp1 --size s-4vcpu-8gb --image debian-13-x64 \
  --ssh-keys <fingerprint> --user-data-file wireguard/out/user-data.yaml --wait
./honeynet.sh install sensor02 honey@<ip>
```

Vultr (open the ticket to unblock 445/139 first; confirm plan and OS ids with `vultr-cli plans list` and `vultr-cli os list`):

```
vultr-cli instance create --region sao --plan vc2-4c-8gb --os <debian-13 id> --ssh-keys <id> \
  --label honey-sensor03 --userdata "$(cat wireguard/out/user-data.yaml)"
./honeynet.sh install sensor03 honey@<ip>
```

## When the abuse notice arrives

It will, eventually: CERT-Bund, Shadowserver and provider scanners report
"open SMB", "open Telnet", "exposed ICS protocol" to the network owner, and
Hetzner forwards those with a deadline. Reply inside the deadline, from the
account's contact address, with something like:

> This server is an intentional security-research honeypot (T-Pot,
> https://github.com/telekom-security/tpotce) operated by <name / company>.
> The reported services are emulations that exist to record attacks; they are
> not exploitable, hold no third-party data, and the host does not originate
> scans, mail or attacks: outbound traffic is firewalled to package updates and
> an encrypted collection tunnel. Contact: <email>, reachable daily. We can
> take the host offline within <N> hours on request.

Keep the account's contact email one you read every day. Deadlines are short
(Hetzner: around 6 h for port-scan reports, 24 h for network attacks, 48 h for
mail), and a missed one means a blocked IP, not a conversation.

## Sources

- T-Pot README, system requirements and distributed deployment: https://github.com/telekom-security/tpotce
- Hetzner terms: https://www.hetzner.com/legal/terms-and-conditions/ ; abuse deadlines reported at https://lowendtalk.com/discussion/195720/hetzner-abuse-suspension-issue ; a Hetzner-hosted honeynet that received Hetzner/BSI notices: https://github.com/BrentDean/HoneyNet
- Hetzner 2026 prices: https://www.bitdoze.com/hetzner-cloud-cost-optimized-plans/ , https://northflank.com/blog/hetzner-cloud-server-price-increases , https://comparedge.com/tools/hetzner/pricing ; IPv4 surcharge: https://docs.hetzner.com/cloud/servers/overview/
- `hcloud server create` flags: https://linuxjunkies.org/guides/hetzner-cloud-server-setup
- DigitalOcean AUP: https://www.digitalocean.com/legal/acceptable-use-policy ; prices: https://www.digitalocean.com/pricing/droplets ; NPS study on cloud honeypots: https://faculty.nps.edu/ncrowe/oldstudents/cloud_honeypots_icss21.htm ; T-Pot on DO: https://rishikeshjadhav.medium.com/lurebox-t-pot-honeypot-deployment-on-digital-ocean-and-investigation-abea00d955b0
- Vultr blocked ports: https://docs.vultr.com/what-ports-are-blocked ; prices and regions: https://www.vultr.com/pricing/ , https://www.vultr.com/features/datacenter-regions/ ; T-Pot on Vultr: https://mannygyan.com/tpot-honeypot/
- Contabo plans and cloud-init: https://contabo.com/en/vps/ , https://contabo.com/en/cloud-init/
- Oracle free tier terminations: https://community.oracle.com/customerconnect/discussion/842370/my-always-free-account-was-terminated-without-any-reason-or-information , https://dev.to/nobinkhan/beware-of-oracle-cloud-my-experience-with-unexplained-account-termination-12i

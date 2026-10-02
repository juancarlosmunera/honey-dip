# Deployment

Four commands from the workstation. Everything else in this file is what
happens underneath, how to verify, how to operate, and the manual path for
when you want to do a step by hand.

`<user>` is the non-root sudo user on each VPS (T-Pot's installer refuses
root). The VPS must accept your SSH key for that user before you start.

## 0. Before you buy

- [ ] Pick providers with `PROVIDERS.md` (short version: Hetzner for hive and
      first sensor, DigitalOcean for the second). `providers/hetzner.sh` creates
      the Hetzner machines in one command; for other providers pass
      `cloud-init/user-data.yaml` at creation so the `honey` user exists.
- [ ] Keep the account's contact email one you read daily and have the
      abuse-notice reply from `PROVIDERS.md` ready. A missed deadline, not the
      honeypot itself, is what gets IPs blocked.
- [ ] Sizes: "Sizing" in the README. Hive 16 GB / 256 GB SSD, sensor
      8 GB / 128 GB SSD are the upstream minimums.
- [ ] Sensors on different providers and continents. One IP gives a skewed picture.
- [ ] **Debian 13** netinst, nothing else installed, SSH key auth, a sudo user.
      T-Pot also supports Ubuntu, Fedora Server, Alma, Rocky and OpenSUSE, but
      on the RPM family its installer re-enables firewalld, so Debian is the
      path this repo tests against.

## 1. The four commands

```
sudo dnf install wireguard-tools nmap p7zip p7zip-plugins genisoimage     # workstation, once

./honeynet.sh init    <HIVE_PUBLIC_IP> 2                 # keys, local tunnel, hive web credentials
./honeynet.sh install hive     <user>@<HIVE_PUBLIC_IP>   # ~15-25 min
./honeynet.sh install sensor01 <user>@<SENSOR_IP>        # ~15 min, pairs itself with the hive
./honeynet.sh install sensor02 <user>@<SENSOR_IP>
./honeynet.sh status
```

Each `install` does, in order, and stops at the first failure:

1. Preflight: key login works, notes whether sudo needs a password, prints the OS.
2. Copies `bootstrap.sh`, the role's `.nft` ruleset and that machine's `wg0.conf`.
3. Runs `bootstrap.sh` (packages, passwordless sudo, tunnel, firewall with a
   break-glass rule for the IP you are connecting from). If sudo needs a
   password you type it once here.
4. Runs T-Pot's own `install.sh -s` unattended (`-t h -u … -p …` for the hive,
   `-t s` for a sensor). Log: `~/tpot-install.log` on the box.
5. Reboots; waits for the machine to answer **over the tunnel** on 64295.
6. Closes the break-glass rule, waits for `tpot.service` and its containers.
7. Runs `verify` (remote state, tunnel side, public side from your workstation).
8. Sensors only: pairs with the hive (section 3).

The hive's web UI is `https://10.77.0.1:64297`; credentials are in
`wireguard/out/hive/web-credentials` (set `WEB_USER`/`WEB_PASSWORD` in the
environment before `init` to choose your own).

## 2. Verify

`./honeynet.sh verify <name>` at any time. It prints:

- the machine's own view: `bootstrap.sh verify` (tunnel handshakes, firewall
  table loaded, break-glass gone, services, container count, sshd port,
  egress drops in the last 24 h);
- the tunnel side: management ports reachable on the wg address, honeypot
  ports **not** reachable there;
- the public side, from your workstation, which counts as "outside" once
  break-glass is closed: hive shows nothing at all; a sensor shows management
  closed and honeypot ports open. If 23 or 445 never show as open while 22
  does, the provider or its upstream filters them and that sensor will catch
  fewer samples.

Also worth doing once per sensor, on the box:
`timeout 5 bash -c '</dev/tcp/scanme.nmap.org/22'` must fail, and
`sudo journalctl -k | grep egress-drop` must show that attempt.

## 3. What pairing does

`install sensorNN` ends with `pair`; `./honeynet.sh pair sensorNN` re-runs it.
It is the unattended equivalent of T-Pot's `deploy.sh`, which has no
non-interactive mode:

- on the hive: creates a logstash web user `sensor-<name>` with a random
  password, appends its htpasswd entry (base64) to `LS_WEB_USER` in
  `~/tpotce/.env` and rewrites `~/tpotce/data/nginx/conf/lswebpasswd`, which
  nginx reads per request, so the hive is not restarted;
- copies the hive's `data/nginx/cert/nginx.crt` to the sensor as `data/hive.crt`;
- on the sensor: `compose/sensor.yml` becomes `docker-compose.yml`, `.env` gets
  `TPOT_HIVE_IP=10.77.0.1`, `TPOT_HIVE_USER=<base64 user:password>`,
  `TPOT_TYPE=SENSOR`, empty `WEB_USER` and `LS_WEB_USER`; then it reboots;
- waits until the sensor is back with a `logstash` container running.

The hive address written is the **WireGuard** one. The public one is
firewalled shut, so a sensor pointed at it would silently send nothing.

## 4. Running it

- [ ] `./honeynet.sh status` weekly: tpot active, container counts, egress
      drops. A burst of egress drops on a sensor means something inside tried to
      reach out on a port honeypots never use: treat it as a compromise until shown otherwise.
- [ ] **Samples.** `scripts/pack-samples.sh 10.77.0.11 <user>`; mount the ISO
      in the sandbox; hash, look up on VirusTotal and MalwareBazaar, submit what
      is new. Cowrie's logs hold download URLs and C2 addresses, often worth more
      than the binaries.
- [ ] **Exposure.** After one to two weeks, look the sensor IPs up on Shodan
      (including Honeyscore) and Censys. A tagged IP is cheap to replace (section 5).
- [ ] **Updates.** `~/tpotce/update.sh -y` on each box (T-Pot README), then
      `./honeynet.sh verify <name>` to confirm the firewall table is still loaded.
- [ ] **Disk.** `df -h` on the hive monthly; Elastic retention is 30 days by default.
- [ ] **Daily reboot.** T-Pot's installer schedules a randomized daily reboot;
      the tunnel and firewall are enabled at boot, so nothing to do.
- [ ] **Hive trimming (optional).** The Hive edition runs honeypots too; the
      firewall makes them unreachable, but `~/tpotce/compose/customizer.py` can
      build a compose file with only the tools. Back up, replace, `systemctl restart tpot`.
- [ ] **Community sharing.** By default captures go to Sicherheitstacho via the
      `ewsposter` service (T-Pot README, "Community Data Submission"). Remove
      that section from `~/tpotce/docker-compose.yml` if this honeynet will ever
      touch client data.
- [ ] **Passwordless sudo** was set for `<user>` on every box
      (`/etc/sudoers.d/90-honeynet`) because T-Pot's unattended mode requires it.
      Standard on cloud images; delete the file if you prefer prompts.

## 5. Adding or replacing a sensor

`gen-keys.sh` refuses to overwrite existing keys in `wireguard/out/`. For one more sensor:

```
umask 077; mkdir wireguard/out/sensor04
wg genkey | tee wireguard/out/sensor04/private.key | wg pubkey > wireguard/out/sensor04/public.key
wg genpsk > wireguard/out/sensor04/psk
```

Copy an existing sensor's `wg0.conf`, swap the address (`10.77.0.14/32`),
private key and PSK; append a matching `[Peer]` block to `out/hive/wg0.conf`;
add `sensor04,10.77.0.14,<pubkey>` to `out/inventory.csv`; add it live on the
hive without disturbing the others:

```
sudo wg set wg0 peer <sensor04 public key> preshared-key <(cat psk) allowed-ips 10.77.0.14/32
sudo cp <updated hive wg0.conf> /etc/wireguard/wg0.conf     # so it survives a restart
```

Then `./honeynet.sh install sensor04 <user>@<ip>`. Decommission an old one
with `sudo wg set wg0 peer <old key> remove`, delete its block and its line in
`hosts.tsv`, destroy the VPS. If a replacement reuses an IP, clear the old host
key first: `ssh-keygen -R <ip>; ssh-keygen -R '[10.77.0.1x]:64295'`.

## 6. The manual path

Everything `honeynet.sh` does can be done by hand; this is the same sequence.

```
# on the VPS, after copying bootstrap.sh, firewall/<role>.nft and wg0.conf into ~/honey-dip
cd honey-dip && sudo ./bootstrap.sh hive            # or: sensor
cd ~ && curl -fsSL -o tpot-install.sh https://github.com/telekom-security/tpotce/raw/master/install.sh
bash tpot-install.sh -s -t h -u <webuser> -p <password>     # sensor: bash tpot-install.sh -s -t s
sudo systemctl reboot

# from the workstation, over the tunnel
ssh -p 64295 <user>@10.77.0.1 'sudo honey-dip/bootstrap.sh close && sudo honey-dip/bootstrap.sh verify'

# pairing by hand: T-Pot's interactive way, on the hive
ssh-keygen; ssh-copy-id -p 64295 <user>@10.77.0.11
cd ~/tpotce && ./deploy.sh        # sensor 10.77.0.11; hive address 10.77.0.1
```

Why the firewall works alongside Docker: Docker publishes container ports with
DNAT in prerouting, so an ordinary `input` chain never sees that traffic. The
rulesets' `edge` chain hooks prerouting at priority mangle (after conntrack,
before DNAT), so it governs containers and host services alike, and the files
replace only their own table instead of `flush ruleset`, which would wipe
Docker's rules. Details are in the comments at the top of each `.nft` file.

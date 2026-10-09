#!/usr/bin/env bash
# final-export.sh: take everything the honeynet captured down to ONE local
# folder, so reports can be run offline after the droplets are destroyed.
#
#   <dest>/malware/           every captured sample, all sensors and honeypots
#                             (pull-samples.sh: live files + nightly .tgz rolls),
#                             hash-named, read-only, with MANIFEST.tsv
#   <dest>/events/            every hive Elasticsearch index (all honeypots,
#                             Suricata, P0f, ...) as <index>.ndjson.gz, one
#                             {"_index","_id","_source"} document per line,
#                             plus _mapping.json; doc counts checked against ES
#   <dest>/sensors/<name>.tgz each sensor's raw ~/tpotce/data (honeypot logs,
#                             Cowrie tty, Dionaea bistreams, Suricata eve, ...)
#   <dest>/SHA256SUMS, README.md, export.log
#
# Contains LIVE MALWARE and attacker IPs: it lands under the gitignored
# samples/ tree, unencrypted, read-only. Attacker servers are never contacted
# and nothing on the droplets is changed or deleted.
#
#   Usage: scripts/final-export.sh [--dest DIR] [--indices PATTERN] [sensor ...]
#     default dest     samples/honeynet-export-<UTC date>
#     default indices  logstash-*
#     default sensors  every sensor in wireguard/out/hosts.tsv
#
# Safe to run unattended from cron: attaches to the desktop ssh-agent and
# brings the NM honeynet tunnel up, like cron-pull-samples.sh. Re-running into
# the same dest refreshes everything.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
HOSTS="$HERE/wireguard/out/hosts.tsv"
DEST="$HERE/samples/honeynet-export-$(date -u +%F)"
PATTERN="logstash-*"
NAMES=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dest) DEST="$2"; shift 2 ;;
    --indices) PATTERN="$2"; shift 2 ;;
    -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) NAMES+=("$1"); shift ;;
  esac
done
[[ ${#NAMES[@]} -gt 0 ]] || mapfile -t NAMES < <(cut -f1 "$HOSTS" | grep -v '^hive$')
mkdir -p "$DEST"/{malware,events,sensors}
find "$DEST" -type f -exec chmod u+w {} + 2>/dev/null
exec > >(tee -a "$DEST/export.log") 2>&1
echo "=== $(date -u +%FT%TZ) export start -> $DEST"
fail=0

# ---- ssh-agent + tunnel (same logic as cron-pull-samples.sh) -------------
agent_ok() { [[ -S "${1:-}" ]] && SSH_AUTH_SOCK="$1" ssh-add -l >/dev/null 2>&1; }
if ! agent_ok "${SSH_AUTH_SOCK:-}"; then
  unset SSH_AUTH_SOCK
  kc="$HOME/.keychain/$(hostname)-sh"
  [[ -r "$kc" ]] && . "$kc" >/dev/null
  agent_ok "${SSH_AUTH_SOCK:-}" || SSH_AUTH_SOCK="/run/user/$(id -u)/gcr/ssh"
  agent_ok "$SSH_AUTH_SOCK" || { echo "no usable ssh-agent (log in / unlock the key)"; exit 1; }
fi
export SSH_AUTH_SOCK
if pgrep -f 'scripts/rootless.sh' >/dev/null; then
  echo "rootless.sh is running; not touching the NM tunnel"; exit 1
fi
if ! ip link show honeynet >/dev/null 2>&1; then
  nmcli connection up honeynet || { echo "could not bring tunnel up"; exit 1; }
  sleep 3
fi
SSH=(ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o ServerAliveInterval=30 -o BatchMode=yes -p 64295)
wg_of() { awk -F'\t' -v n="$1" '$1==n{print $2"@"$4}' "$HOSTS" | tail -1; }
HIVE="$(wg_of hive)"

# ---- 1. malware samples --------------------------------------------------
echo "--- malware samples"
"$HERE/scripts/pull-samples.sh" --dest "$DEST/malware" "${NAMES[@]}" || { echo "pull-samples failed"; fail=1; }

# ---- 2. hive Elasticsearch events ----------------------------------------
echo "--- hive events ($PATTERN)"
read -r -d '' DUMP <<'PY' || true
import gzip, json, sys, urllib.request
idx = sys.argv[1]; ES = "http://127.0.0.1:64298"
def call(path, body=None, method="POST"):
    r = urllib.request.Request(ES + path, method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(r, timeout=300))
out = gzip.GzipFile(fileobj=sys.stdout.buffer, mode="wb")
r = call(f"/{idx}/_search?scroll=5m", {"size": 5000, "sort": ["_doc"]})
n = 0
while r["hits"]["hits"]:
    for h in r["hits"]["hits"]:
        out.write((json.dumps({"_index": h["_index"], "_id": h["_id"], "_source": h["_source"]}) + "\n").encode())
        n += 1
    r = call("/_search/scroll", {"scroll": "5m", "scroll_id": r["_scroll_id"]})
call("/_search/scroll", {"scroll_id": [r["_scroll_id"]]}, method="DELETE")
out.close()
print(n, file=sys.stderr)
PY
"${SSH[@]}" "$HIVE" "curl -s '127.0.0.1:64298/$PATTERN/_mapping'" > "$DEST/events/_mapping.json" || fail=1
mapfile -t IDX < <("${SSH[@]}" "$HIVE" "curl -s '127.0.0.1:64298/_cat/indices/$PATTERN?h=index&s=index'")
for i in "${IDX[@]}"; do
  [[ -n "$i" ]] || continue
  want=$("${SSH[@]}" "$HIVE" "curl -s '127.0.0.1:64298/$i/_count'" | python3 -c 'import json,sys;print(json.load(sys.stdin)["count"])')
  got=$("${SSH[@]}" "$HIVE" "python3 - $i" <<<"$DUMP" 2>&1 >"$DEST/events/$i.ndjson.gz" | tail -1)
  if [[ "$got" =~ ^[0-9]+$ ]] && (( got >= want )); then
    printf '  %-22s %8s docs  %s\n' "$i" "$got" "$(du -h "$DEST/events/$i.ndjson.gz" | cut -f1)"
  else
    echo "  $i: FAILED (got '$got', expected $want)"; fail=1
  fi
done

# ---- 3. raw sensor data --------------------------------------------------
echo "--- raw sensor data"
for name in "${NAMES[@]}"; do
  tgt="$(wg_of "$name")"; [[ -n "$tgt" ]] || { echo "  skip $name: not in hosts.tsv"; continue; }
  # sudo: some T-Pot files are tpot-owned 0600. Exit 1 = files changed while
  # read (live logs), which is fine; anything above that is a real failure.
  "${SSH[@]}" "$tgt" 'sudo tar -C "$HOME/tpotce/data" --warning=no-file-changed --exclude=./elk -czf - .' \
    > "$DEST/sensors/$name.tgz"; rc=$?
  if (( rc <= 1 )) && tar tzf "$DEST/sensors/$name.tgz" >/dev/null 2>&1; then
    printf '  %-9s %s\n' "$name" "$(du -h "$DEST/sensors/$name.tgz" | cut -f1)"
  else
    echo "  $name: FAILED (rc=$rc)"; fail=1
  fi
done

# ---- 4. checksums, README, lock ------------------------------------------
( cd "$DEST" && find . -type f ! -name SHA256SUMS ! -name export.log ! -name README.md -print0 \
    | sort -z | xargs -0 sha256sum > SHA256SUMS )
nsamp=$(find "$DEST/malware" -maxdepth 1 -type f ! -name MANIFEST.tsv | wc -l)
ndocs=$(grep -hoE '^  logstash-\S+ +[0-9]+' "$DEST/export.log" | awk '{print $2}' | tail -n "${#IDX[@]}" | paste -sd+ | bc)
cat > "$DEST/README.md" <<MD
# honey-dip honeynet export

Taken $(date -u +%FT%TZ) from the hive and ${NAMES[*]}.

| Path | Contents |
|---|---|
| \`malware/\` | ${nsamp} captured samples (hash-named), \`MANIFEST.tsv\` = sensor, honeypot, bytes, name |
| \`events/\` | ${#IDX[@]} Elasticsearch indices, ${ndocs:-?} documents, NDJSON.gz; \`_mapping.json\` |
| \`sensors/\` | raw \`~/tpotce/data\` per sensor (honeypot logs, Cowrie tty, Dionaea bistreams, Suricata eve) |
| \`SHA256SUMS\` | integrity of every file above (\`sha256sum -c SHA256SUMS\`) |

**Live malware and attacker IPs.** Never execute outside the sandbox; never
publish IPs, URLs or raw attacker commands. Read events with e.g.
\`zcat events/logstash-*.ndjson.gz | jq -c '._source | select(.type=="Cowrie")'\`.
MD
find "$DEST" -type f ! -name export.log -exec chmod 0444 {} +
echo "=== $(date -u +%FT%TZ) export done fail=$fail  ($(du -sh "$DEST" | cut -f1))"
exit $fail

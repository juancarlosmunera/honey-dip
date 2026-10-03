#!/usr/bin/env bash
# pull-samples.sh: pull every captured malware artifact off the sensors, over
# WireGuard, into ONE flat local folder - unencrypted, for analysis.
#
# Unlike pack-samples.sh (which builds a password-protected 7z of one sensor),
# this sweeps ALL sensors and ALL T-Pot capture directories and drops the raw
# files, named by their own hash, into a single folder. Re-running is
# incremental: existing files are kept, only new hashes are added.
#
# It gathers from every honeypot that stores attacker-delivered files -
# discovered automatically as any  downloads/ binaries/ payloads/ uploads/
# files/  directory under ~/tpotce/data (cowrie, dionaea, adbhoney, honeytrap,
# h0neytr4p, glutton, log4pot, miniprint, tanner, ...) - including the files
# that T-Pot's nightly cleanup has already rolled into <dir>.tgz archives.
# Logs, pcaps, bistreams and JSON are skipped; only sample files are taken.
#
# Nothing is deleted on the sensors. The attacker/distribution servers are
# never contacted. Pulled files are made read-only and non-executable.
#
#   Usage: scripts/pull-samples.sh [--dest DIR] [sensor ...]
#     no args     every host in wireguard/out/hosts.tsv (hive included; it
#                 simply yields nothing - it has no attacker exposure)
#     sensor ...  only those host names (e.g. sensor01 sensor02)
#     --dest DIR  output folder (default: samples/tpot-malware)
#
# Run it from the admin workstation with the tunnel up.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
HOSTS="$HERE/wireguard/out/hosts.tsv"
SSH_BASE=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o ServerAliveInterval=30 -o BatchMode=yes)
DEST="$HERE/samples/tpot-malware"

die() { echo "error: $*" >&2; exit 1; }
field() { cut -f"$2" <<<"$1"; }

# ---- args ----------------------------------------------------------------
NAMES=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dest) DEST="$2"; shift 2 ;;
    --dest=*) DEST="${1#*=}"; shift ;;
    -h|--help) sed -n '2,33p' "$0"; exit 0 ;;
    -*) die "unknown option: $1" ;;
    *) NAMES+=("$1"); shift ;;
  esac
done

[[ -f "$HOSTS" ]] || die "no $HOSTS; run honeynet.sh init/install first"
if [[ ${#NAMES[@]} -eq 0 ]]; then
  mapfile -t NAMES < <(cut -f1 "$HOSTS")
fi

mkdir -p "$DEST"
# let an earlier read-only run be overwritten/merged into
find "$DEST" -type f -exec chmod u+w {} + 2>/dev/null || true
partial="$(mktemp)"

# ---- the builder that runs on each sensor --------------------------------
# Reads its host label as $1, prints a tar.gz of {files/, manifest.tsv}.
read -r -d '' REMOTE <<'REMOTE_EOF' || true
set -u
name="${1:-?}"
cd "$HOME/tpotce/data" 2>/dev/null || { echo "pull-samples: no ~/tpotce/data on $name" >&2; exit 0; }

dirs=$(find . -maxdepth 2 -type d \
         \( -name downloads -o -name binaries -o -name payloads -o -name uploads -o -name files \) \
         2>/dev/null | sed 's#^\./##' | sort -u)
[ -n "$dirs" ] || { echo "pull-samples: no capture dirs on $name" >&2; exit 0; }

stage=$(mktemp -d); flat="$stage/files"; work="$stage/w"; man="$stage/manifest.tsv"
mkdir -p "$flat"

skip() { case "$1" in *.json|*.log|*.txt|*.pcap|*.sqlite|*.yaml|*.yml|.*) return 0;; esac; return 1; }
collect() {                     # $1=file on disk  $2=honeypot label
  b=$(basename "$1"); skip "$b" && return 0
  [ -s "$1" ] || return 0       # skip empties
  [ -e "$flat/$b" ] || cp "$1" "$flat/$b" 2>/dev/null || return 0
  printf '%s\t%s\t%s\t%s\n' "$name" "$2" "$(stat -c %s "$1" 2>/dev/null || echo 0)" "$b" >> "$man"
}

for d in $dirs; do
  hp=${d%%/*}
  # live files (recursive, in case a honeypot nests them)
  if [ -d "$d" ]; then
    find "$d" -type f 2>/dev/null | while IFS= read -r f; do collect "$f" "$hp"; done
  fi
  # files already rolled into <dir>.tgz and its daily rotations
  for a in "$d".tgz "$d".tgz.*; do
    [ -s "$a" ] || continue
    rm -rf "$work"; mkdir -p "$work"
    tar xzf "$a" -C "$work" 2>/dev/null || continue
    if [ -d "$work/data/$d" ]; then
      find "$work/data/$d" -type f 2>/dev/null | while IFS= read -r f; do collect "$f" "$hp"; done
    fi
  done
done
rm -rf "$work"

touch "$man"
cd "$stage"
tar czf - files manifest.tsv 2>/dev/null
rm -rf "$stage"
REMOTE_EOF

# ---- sweep the hosts -----------------------------------------------------
for name in "${NAMES[@]}"; do
  rec="$(awk -F'\t' -v n="$name" '$1==n' "$HOSTS" | tail -1)"
  [[ -n "$rec" ]] || { echo "skip $name: not in hosts.tsv" >&2; continue; }
  user="$(field "$rec" 2)"; wg="$(field "$rec" 4)"
  [[ -n "$user" && -n "$wg" ]] || { echo "skip $name: no user/wg_ip" >&2; continue; }

  printf '== %-9s %s@%s ... ' "$name" "$user" "$wg"
  tmp="$(mktemp -d)"
  if ssh "${SSH_BASE[@]}" -p 64295 "$user@$wg" "bash -s -- $name" <<<"$REMOTE" > "$tmp/bundle.tgz" 2>/dev/null \
       && tar xzf "$tmp/bundle.tgz" -C "$tmp" 2>/dev/null; then
    got=0
    if [[ -d "$tmp/files" ]]; then
      for f in "$tmp/files"/*; do
        [[ -e "$f" ]] || continue
        b="$(basename "$f")"
        if [[ ! -e "$DEST/$b" ]]; then cp "$f" "$DEST/$b"; fi
        got=$((got+1))
      done
    fi
    [[ -f "$tmp/manifest.tsv" ]] && cat "$tmp/manifest.tsv" >> "$partial"
    echo "$got files"
  else
    echo "unreachable / no data"
  fi
  rm -rf "$tmp"
done

# ---- finalise: manifest + lock read-only ---------------------------------
{ printf 'sensor\thoneypot\tbytes\tname\n'; sort -u "$partial"; } > "$DEST/MANIFEST.tsv"
rm -f "$partial"
find "$DEST" -type f -exec chmod 0444 {} +

# ---- summary -------------------------------------------------------------
nfiles=$(find "$DEST" -maxdepth 1 -type f ! -name MANIFEST.tsv | wc -l)
total=$(du -sh "$DEST" 2>/dev/null | cut -f1)
echo
echo "folder : $DEST  ($nfiles unique files, $total)"
echo "index  : $DEST/MANIFEST.tsv"
if [[ -s "$DEST/MANIFEST.tsv" ]]; then
  echo "by honeypot (occurrences across sensors):"
  tail -n +2 "$DEST/MANIFEST.tsv" | cut -f2 | sort | uniq -c | sort -rn | sed 's/^/  /'
fi
echo
echo "Files are read-only (0444) and unencrypted. Handle as live malware;"
echo "compute hashes and detonate only inside the sandbox."

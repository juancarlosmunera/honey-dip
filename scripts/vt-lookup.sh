#!/usr/bin/env bash
# vt-lookup.sh: look up every captured sample on VirusTotal BY HASH ONLY and
# rank them by how rarely they have been seen in the wild.
#
# Only the SHA-256 leaves this machine (GET /api/v3/files/<sha256>). There is
# no upload code path: a file VirusTotal has never seen stays unseen, and its
# owner is not tipped off that a copy was captured. Uploading is a separate,
# deliberate decision - do it by hand in the VT web UI if you choose to.
#
# The API key is read from $VT_API_KEY, else from ~/.config/virustotal/apikey
# (one line, chmod 600). It is passed to curl through a 0600 header file, never
# on the command line, so it does not show up in `ps`.
#
# Results are cached per hash under <dest>/json/, so re-runs only query what is
# missing (the free tier allows 4 lookups/min and 500/day).
#
#   Usage: scripts/vt-lookup.sh [--dest DIR] [--rate N] [SAMPLE_DIR]
#     SAMPLE_DIR  folder of samples (default: samples/honeynet-final-2026-10-10/malware)
#     --dest DIR  output folder (default: <SAMPLE_DIR>/../vt)
#     --rate N    lookups per minute (default 4, the free-tier limit)
#
# Output: <dest>/vt-summary.tsv, rarest first. "NOT-ON-VT" rows and rows with
# few unique_sources / a recent first_submission are the ones worth a look.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$HERE/samples/honeynet-final-2026-10-10/malware"
DEST=""
RATE=4

die() { echo "error: $*" >&2; exit 1; }

# ---- args ----------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dest) DEST="${2:?}"; shift 2 ;;
    --rate) RATE="${2:?}"; shift 2 ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) SRC="$1"; shift ;;
  esac
done
[[ -d "$SRC" ]] || die "no sample folder: $SRC"
DEST="${DEST:-$(dirname "$SRC")/vt}"
command -v jq >/dev/null || die "jq is required"

KEY="${VT_API_KEY:-}"
[[ -z "$KEY" && -r "$HOME/.config/virustotal/apikey" ]] && KEY="$(tr -d '[:space:]' <"$HOME/.config/virustotal/apikey")"
[[ -n "$KEY" ]] || die "no API key: set VT_API_KEY or write it to ~/.config/virustotal/apikey"

mkdir -p "$DEST/json"
HDR="$(mktemp)"; chmod 600 "$HDR"; trap 'rm -f "$HDR"' EXIT
printf 'x-apikey: %s\n' "$KEY" >"$HDR"
unset KEY VT_API_KEY

# ---- lookups -------------------------------------------------------------
PAUSE=$(( (60 + RATE - 1) / RATE ))
mapfile -t FILES < <(find "$SRC" -maxdepth 1 -type f ! -name 'MANIFEST*' ! -name '*.tsv' -printf '%f\n' | sort)
echo "== ${#FILES[@]} samples in $SRC  (hash-only, ${RATE}/min)"

n=0
for f in "${FILES[@]}"; do
  sha="$(sha256sum <"$SRC/$f" | cut -c1-64)"
  out="$DEST/json/$sha.json"
  [[ -s "$out" ]] && continue
  (( n++ > 0 )) && sleep "$PAUSE"
  code="$(curl -sS -o "$out.part" -w '%{http_code}' -H @"$HDR" \
          "https://www.virustotal.com/api/v3/files/$sha")" || code=000
  case "$code" in
    200) mv "$out.part" "$out"; echo "  hit   ${sha:0:16}  $f" ;;
    404) echo '{"not_found":true}' >"$out"; rm -f "$out.part"; echo "  NEW   ${sha:0:16}  $f" ;;
    429) rm -f "$out.part"; die "rate/quota exceeded - re-run later, finished lookups are cached" ;;
    401|403) rm -f "$out.part"; die "API key rejected (HTTP $code)" ;;
    *)   rm -f "$out.part"; echo "  ERR   ${sha:0:16}  HTTP $code (will retry next run)" ;;
  esac
done

# ---- summary -------------------------------------------------------------
# rarity: not on VT first, then fewest unique submitters, then newest first-seen
{
  printf 'rarity\tsha256\tfile\tfirst_seen\tlast_seen\tsubmissions\tunique_sources\tmalicious/engines\tlabel\tnames\n'
  for f in "${FILES[@]}"; do
    sha="$(sha256sum <"$SRC/$f" | cut -c1-64)"
    j="$DEST/json/$sha.json"
    [[ -s "$j" ]] || continue
    jq -r --arg sha "$sha" --arg f "$f" '
      def d: if . then (todate | .[0:10]) else "-" end;
      if .not_found then
        ["0", $sha, $f, "NOT-ON-VT", "-", "0", "0", "-", "-", "-"]
      else .data.attributes as $a
        | ($a.last_analysis_stats // {}) as $s
        | ([$s.malicious, $s.suspicious, $s.undetected, $s.harmless, $s.timeout, $s["type-unsupported"], $s.failure]
           | map(. // 0) | add) as $tot
        | [ (($a.unique_sources // 0) | tostring),
            $sha, $f,
            ($a.first_submission_date | d), ($a.last_submission_date | d),
            (($a.times_submitted // 0) | tostring), (($a.unique_sources // 0) | tostring),
            "\($s.malicious // 0)/\($tot)",
            ($a.popular_threat_classification.suggested_threat_label // "-"),
            (($a.names // [])[0:3] | join(" | ")) ]
      end | @tsv' "$j"
  done | sort -t$'\t' -k1,1n -k4,4r
} >"$DEST/vt-summary.tsv"

echo
echo "summary: $DEST/vt-summary.tsv"
column -t -s$'\t' "$DEST/vt-summary.tsv" | cut -c1-200 | head -40

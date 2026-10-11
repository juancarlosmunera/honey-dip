#!/usr/bin/env bash
# build-pdfs.sh: render the honeynet report markdown into PDFs.
#
# Pipeline: pandoc (markdown -> docx) then LibreOffice headless (docx -> pdf).
# This machine has no pandoc PDF engine (no weasyprint/wkhtmltopdf/LaTeX/chromium),
# so we go through docx, which also gives the cleanest tables + embedded images.
#
# Images referenced relatively in a report resolve against that report's own
# directory (pandoc is run from there). Re-run any time the markdown changes.
#
#   Usage: reports/tools/build-pdfs.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."          # -> reports/
command -v pandoc >/dev/null || { echo "pandoc required"; exit 1; }
SOFFICE="$(command -v libreoffice || command -v soffice)" || { echo "libreoffice required"; exit 1; }

# per-report: <src md>  <output pdf basename>
REPORTS=(
  "honeynet-malware-xorddos-adb-2026-10/index.md:honeynet-malware-xorddos-adb-2026-10"
  "honeynet-activity-2026-10/index.md:honeynet-activity-2026-10"
)

PROFILE="$(mktemp -d)"; trap 'rm -rf "$PROFILE"' EXIT   # isolated LO profile (avoids lock clashes)

# Pull one scalar out of the YAML front matter (strips surrounding quotes).
fm_field() { awk -v k="$1" 'NR==1&&$0=="---"{f=1;next} f&&$0=="---"{exit}
             f&&$0~"^"k":"{sub("^"k":[ ]*","");gsub(/^"|"$/,"");print;exit}' "$2"; }

# Body only: drop the Hugo YAML front matter (gfm would otherwise leak it as text).
strip_frontmatter() { awk 'NR==1&&$0=="---"{f=1;next} f&&$0=="---"{f=0;next} !f{print}' "$1"; }

for entry in "${REPORTS[@]}"; do
  src="${entry%%:*}"; base="${entry##*:}"
  dir="$(dirname "$src")"
  echo "[*] $src -> $base.pdf"
  title="$(fm_field title "$src")"
  date="$(fm_field date "$src")"
  classification="$(fm_field classification "$src")"
  strip_frontmatter "$src" > "$dir/.$base.body.md"
  ( cd "$dir" && pandoc ".$base.body.md" \
      --from gfm --to docx \
      --standalone --toc --toc-depth=2 \
      --metadata title="$title" \
      --metadata subtitle="$date  —  $classification" \
      -o "/tmp/$base.docx" )
  rm -f "$dir/.$base.body.md"
  "$SOFFICE" --headless --nologo --nofirststartwizard \
      -env:UserInstallation="file://$PROFILE" \
      --convert-to pdf --outdir "$(pwd)" "/tmp/$base.docx" >/dev/null
  rm -f "/tmp/$base.docx"
  [ -f "$base.pdf" ] && echo "    wrote reports/$base.pdf ($(du -h "$base.pdf" | cut -f1))"
done
echo "[*] done"

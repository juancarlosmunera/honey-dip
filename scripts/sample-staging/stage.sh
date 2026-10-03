# Run on a sensor as: bash -s <sensor-name>. Gathers every captured artifact,
# live folders plus T-Pot's rotated .tgz archives, into ~/sample-staging/<name>/
# {malware,streams}. Prints a TSV manifest of the malware on stdout; progress on stderr.
set -uo pipefail
S=${1:?sensor name}
D=~/tpotce/data; ST=~/sample-staging
sudo -n rm -rf "$ST"; mkdir -p "$ST/raw"
cd "$D" || exit 1
for t in $(sudo -n find cowrie dionaea adbhoney honeytrap miniprint -maxdepth 1 -type f -name "*.tgz*" -size +0 2>/dev/null | sort); do
  if sudo -n tar xzf "$t" -C "$ST/raw" 2>/dev/null; then echo "  unpacked $t" >&2; else echo "  COULD NOT UNPACK $t" >&2; fi
done
for d in cowrie/downloads dionaea/binaries dionaea/bistreams adbhoney/downloads honeytrap/attacks honeytrap/downloads miniprint/uploads; do
  [ -d "$d" ] && { sudo -n mkdir -p "$ST/raw/data/$d"; sudo -n cp -r "$d/." "$ST/raw/data/$d/"; }
done
sudo -n chown -R "$(id -u):$(id -g)" "$ST"
O="$ST/$S"; mkdir -p "$O/malware" "$O/streams"
for pair in cowrie/downloads:cowrie dionaea/binaries:dionaea adbhoney/downloads:adbhoney honeytrap/downloads:honeytrap miniprint/uploads:miniprint; do
  src="$ST/raw/data/${pair%%:*}"; [ -d "$src" ] && [ -n "$(ls -A "$src")" ] && { mkdir -p "$O/malware/${pair##*:}"; cp -r "$src/." "$O/malware/${pair##*:}/"; }
done
for pair in dionaea/bistreams:dionaea-bistreams honeytrap/attacks:honeytrap-attacks; do
  src="$ST/raw/data/${pair%%:*}"; [ -d "$src" ] && [ -n "$(ls -A "$src")" ] && { mkdir -p "$O/streams/${pair##*:}"; cp -r "$src/." "$O/streams/${pair##*:}/"; }
done
rm -rf "$ST/raw"; find "$O" -type d -empty -delete
echo "  $S: $(find "$O/malware" -type f 2>/dev/null | wc -l) malware files, $(find "$O/streams" -type f 2>/dev/null | wc -l) stream files, $(du -sh "$O" | cut -f1) staged" >&2
python3 - "$O" "$S" <<'PY'
import os, sys, hashlib
O, S = sys.argv[1], sys.argv[2]
ARCH = {3:"x86",62:"x86-64",40:"ARM",183:"AArch64",8:"MIPS",20:"PowerPC",21:"PowerPC64",2:"SPARC",42:"SuperH",243:"RISC-V",4:"m68k"}
def kind(b):
    if b[:4] == b"\x7fELF":
        le = b[5] == 1; m = int.from_bytes(b[18:20], "little" if le else "big")
        return "ELF %s-bit %s%s" % ("32" if b[4] == 1 else "64", ARCH.get(m, m), "" if le else " big-endian")
    if b[:2] == b"MZ": return "Windows PE executable"
    if b[:2] == b"#!": return "script " + b[2:].split(b"\n")[0].decode("latin1", "replace").strip()[:30]
    for sig, name in [(b"\x1f\x8b","gzip"), (b"PK\x03\x04","zip/apk/jar"), (b"BZh","bzip2"), (b"\xfd7zXZ\x00","xz"), (b"7z\xbc\xaf","7z"), (b"Rar!","rar")]:
        if b.startswith(sig): return name
    try: b.decode("ascii"); return "text"
    except UnicodeDecodeError: return "data"
base = os.path.join(O, "malware")
for root, _, files in sorted(os.walk(base)):
    for f in sorted(files):
        p = os.path.join(root, f); d = open(p, "rb").read()
        print("\t".join([S, os.path.relpath(root, base), hashlib.sha256(d).hexdigest(), str(len(d)), kind(d[:64]), f]))
PY

#!/usr/bin/env bash
# Copy Conpot's baked-in template OUT of the image, so you customise the real
# files instead of hand-writing XML that may not match your Conpot version.
#
#   ics/extract-template.sh [template] [dest]
#   e.g. ics/extract-template.sh default ~/tpotce/data/conpot/templates/s7-custom
#
# Templates ship inside the conpot image: default (Siemens S7), IEC104,
# guardian_ast, ipmi, kamstrup_382, proxy. After extracting, edit the identity
# (see docs/ICS.md), then bind-mount the dir into the container and point
# CONPOT_TEMPLATE at the mounted path in ~/tpotce/docker-compose.yml.
#
# NOTE: not yet run against the live image in this repo's testing. The image
# tag and the in-image template path are the two things to confirm on the box;
# this script discovers the path rather than hard-coding it, but check its echo.
set -euo pipefail

TEMPLATE="${1:-default}"
DEST="${2:-$HOME/tpotce/data/conpot/templates/${TEMPLATE}-custom}"
IMAGE="${CONPOT_IMAGE:-dtagdevsec/conpot:24.04.1}"

command -v docker >/dev/null || { echo "docker not found (run this on the sensor)" >&2; exit 1; }
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "pulling $IMAGE"; docker pull "$IMAGE"; }

# ask the image where conpot keeps its templates
base=$(docker run --rm --entrypoint python3 "$IMAGE" -c \
  'import conpot, os; print(os.path.join(os.path.dirname(conpot.__file__), "templates"))' 2>/dev/null) \
  || { echo "could not locate the template dir inside $IMAGE; inspect it with: docker run --rm -it --entrypoint sh $IMAGE" >&2; exit 1; }
src="$base/$TEMPLATE"
echo "image template path: $src"

cid=$(docker create "$IMAGE")
trap 'docker rm -f "$cid" >/dev/null 2>&1 || true' EXIT
mkdir -p "$DEST"
docker cp "$cid:$src/." "$DEST/" || { echo "copy failed; is '$TEMPLATE' a real template name?" >&2; exit 1; }

echo "extracted '$TEMPLATE' -> $DEST"
echo "files:"; find "$DEST" -maxdepth 2 -type f | sed 's/^/  /'
echo
echo "next: edit the identity in $DEST (docs/ICS.md), then in ~/tpotce/docker-compose.yml"
echo "give the conpot service:"
echo "    volumes:"
echo "      - $DEST:/usr/lib/conpot-template:ro"
echo "    environment:"
echo "      - CONPOT_TEMPLATE=/usr/lib/conpot-template"
echo "(confirm the in-container mount path works with: docker logs conpot_default)"

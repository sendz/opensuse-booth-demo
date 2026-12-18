#!/bin/bash
# Export the built booth container and configured guest images for offline transfer.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cd "$ROOT"

export PATH="$HOME/.local/bin:$PATH"

IMAGE="${BOOTH_IMAGE:-localhost/opensuse-booth:latest}"
IMAGES_DIR="${BOOTH_IMAGES_DIR:-$ROOT/build/images}"

usage() {
    cat >&2 <<'EOF'
Usage: backup-kiosk.sh DEST_DIR

Exports the booth container image and all guest images referenced by
config/distros.toml into DEST_DIR:

  DEST_DIR/booth-container.tar
  DEST_DIR/images/<flavor>.qcow2
  DEST_DIR/manifest.txt
  DEST_DIR/SHA256SUMS

Use an exFAT/NTFS/ext4 target for files larger than 4 GiB.

Environment overrides:
  BOOTH_IMAGE       Container image tag (default: localhost/opensuse-booth:latest)
  BOOTH_IMAGES_DIR  Directory with guest .qcow2 images (default: build/images)
EOF
    exit 2
}

if (( $# != 1 )); then
    usage
fi
case "$1" in
    -h|--help) usage ;;
esac

DEST="$1"

log() {
    printf '[backup-kiosk] %s\n' "$*"
}

die() {
    printf '[backup-kiosk] ERROR: %s\n' "$*" >&2
    exit 1
}

command -v podman >/dev/null 2>&1 || die "podman is required."
command -v cp >/dev/null 2>&1 || die "cp is required."
command -v sha256sum >/dev/null 2>&1 || die "sha256sum is required."
command -v python3 >/dev/null 2>&1 || die "python3 is required."

podman image exists "$IMAGE" >/dev/null 2>&1 || \
    die "Container image $IMAGE not found; run ./setup-kiosk.sh first."

IMAGE_SPECS=$(python3 - <<'PY'
import os
import tomllib

with open("config/distros.toml", "rb") as fh:
    cfg = tomllib.load(fh)

for distro in cfg["distro"]:
    for flavor in distro["flavor"]:
        print(f"{flavor['id']}\t{os.path.basename(flavor['image'])}")
PY
)

while IFS=$'\t' read -r flavor image_name; do
    [[ -n "$flavor" ]] || continue
    src="$IMAGES_DIR/$image_name"
    [[ -s "$src" ]] || \
        die "Missing guest image $src for '$flavor'; run ./setup-kiosk.sh first."
done < <(printf '%s\n' "$IMAGE_SPECS")

if [[ -e "$DEST" && ! -d "$DEST" ]]; then
    die "Destination exists and is not a directory: $DEST"
fi
mkdir -p "$DEST/images"

log "Saving container image $IMAGE to $DEST/booth-container.tar..."
podman save --output "$DEST/booth-container.tar" "$IMAGE"

log "Copying guest images to $DEST/images/..."
while IFS=$'\t' read -r flavor image_name; do
    [[ -n "$flavor" ]] || continue
    src="$IMAGES_DIR/$image_name"
    dst="$DEST/images/$image_name"
    log "  $flavor -> $dst"
    cp --sparse=always --reflink=auto -f "$src" "$dst"
    chmod 0644 "$dst"
done < <(printf '%s\n' "$IMAGE_SPECS")

COMMIT=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)
CREATED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
FLAVORS=$(printf '%s\n' "$IMAGE_SPECS" | awk -F '\t' 'NF { printf "%s%s", sep, $1; sep="," }')
cat > "$DEST/manifest.txt" <<EOF
image=$IMAGE
commit=$COMMIT
created=$CREATED
flavors=$FLAVORS
EOF

log "Generating SHA256SUMS..."
(
    cd "$DEST"
    sha256sum booth-container.tar images/*.qcow2 > SHA256SUMS
)

log "Backup complete in $DEST"
log "Transfer the directory to the other machine and run ./restore-kiosk.sh <that-directory>."

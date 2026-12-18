#!/bin/bash
# Restore a booth backup directory produced by backup-kiosk.sh.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cd "$ROOT"

export PATH="$HOME/.local/bin:$PATH"

IMAGE="${BOOTH_IMAGE:-localhost/opensuse-booth:latest}"
IMAGES_DIR="${BOOTH_IMAGES_DIR:-$ROOT/build/images}"

usage() {
    cat >&2 <<'EOF'
Usage: restore-kiosk.sh BACKUP_DIR

Verifies and restores a backup produced by backup-kiosk.sh:

  - checks SHA256SUMS if present
  - loads BACKUP_DIR/booth-container.tar with podman
  - copies guest images from BACKUP_DIR/images/ into build/images/

Then start the kiosk with ./run-kiosk.sh.

Environment overrides:
  BOOTH_IMAGE       Container image tag (default: localhost/opensuse-booth:latest)
  BOOTH_IMAGES_DIR  Directory for restored guest images (default: build/images)
EOF
    exit 2
}

if (( $# != 1 )); then
    usage
fi
case "$1" in
    -h|--help) usage ;;
esac

SRC="$1"

log() {
    printf '[restore-kiosk] %s\n' "$*"
}

die() {
    printf '[restore-kiosk] ERROR: %s\n' "$*" >&2
    exit 1
}

command -v podman >/dev/null 2>&1 || die "podman is required."
command -v cp >/dev/null 2>&1 || die "cp is required."
command -v python3 >/dev/null 2>&1 || die "python3 is required."

[[ -d "$SRC" ]] || die "Backup directory not found: $SRC"
[[ -f "$SRC/booth-container.tar" ]] || die "Missing $SRC/booth-container.tar"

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
    src="$SRC/images/$image_name"
    [[ -s "$src" ]] || \
        die "Missing backup image $src for '$flavor'."
done < <(printf '%s\n' "$IMAGE_SPECS")

if [[ -f "$SRC/SHA256SUMS" ]]; then
    command -v sha256sum >/dev/null 2>&1 || die "sha256sum is required to verify the backup."
    log "Verifying SHA256SUMS in $SRC..."
    (cd "$SRC" && sha256sum -c SHA256SUMS)
else
    log "Warning: $SRC/SHA256SUMS not found; skipping checksum verification."
fi

if [[ -f "$SRC/manifest.txt" ]]; then
    log "Backup manifest:"
    sed 's/^/  /' "$SRC/manifest.txt"
fi

log "Loading container image from $SRC/booth-container.tar..."
podman load -i "$SRC/booth-container.tar"

if ! podman image exists "$IMAGE" >/dev/null 2>&1; then
    log "Warning: loaded image tag is not $IMAGE; check manifest.txt/podman images."
fi

mkdir -p "$IMAGES_DIR"
log "Restoring guest images to $IMAGES_DIR/..."
while IFS=$'\t' read -r flavor image_name; do
    [[ -n "$flavor" ]] || continue
    src="$SRC/images/$image_name"
    dst="$IMAGES_DIR/$image_name"
    log "  $flavor -> $dst"
    cp --sparse=always --reflink=auto -f "$src" "$dst"
    chmod 0644 "$dst"
done < <(printf '%s\n' "$IMAGE_SPECS")

log "Restore complete. Start the kiosk with ./run-kiosk.sh"

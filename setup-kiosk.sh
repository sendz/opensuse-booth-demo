#!/bin/bash
# Prepare and start the local nested openSUSE booth kiosk preview.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cd "$ROOT"

export PATH="$HOME/.local/bin:$ROOT/.venv/bin:$PATH"

IMAGE="${BOOTH_IMAGE:-localhost/opensuse-booth:latest}"
IMAGES_DIR="${BOOTH_IMAGES_DIR:-$ROOT/build/images}"
SETUP_ONLY=0

usage() {
    cat >&2 <<'EOF'
Usage: setup-kiosk.sh [--setup-only]

Options:
  --setup-only    Prepare venv, container, and VM images without starting the preview
  -h, --help      Show this help

Run from a Wayland desktop session. Environment overrides:
  BOOTH_IMAGE          Container image tag (default: localhost/opensuse-booth:latest)
  BOOTH_IMAGES_DIR     Directory for guest .qcow2 images (default: build/images)
  BOOTH_REGISTRY_REPO  OCI registry repo for pulling missing images
EOF
    exit 2
}

while (( $# > 0 )); do
    case "$1" in
        --setup-only) SETUP_ONLY=1; shift ;;
        -h|--help) usage ;;
        *) usage ;;
    esac
done

log() {
    printf '[setup-kiosk] %s\n' "$*"
}

die() {
    printf '[setup-kiosk] ERROR: %s\n' "$*" >&2
    exit 1
}

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "Missing required command '$1'. $2"
}

# 1. Python virtualenv and runtime dependencies
if [[ ! -x "$ROOT/.venv/bin/python" ]]; then
    log "Creating Python 3.13 virtualenv in .venv..."
    if command -v uv >/dev/null 2>&1; then
        uv venv --python 3.13 "$ROOT/.venv"
    else
        require_cmd python3.13 "Install python3.13 or uv first."
        python3.13 -m venv "$ROOT/.venv"
    fi
fi
PY="$ROOT/.venv/bin/python"

if ! "$PY" -c "import booth, jinja2" >/dev/null 2>&1; then
    log "Installing project runtime dependencies..."
    if command -v uv >/dev/null 2>&1; then
        uv pip install --python "$PY" -e "$ROOT"
    else
        "$PY" -m pip install -e "$ROOT"
    fi
fi

ensure_kiwi() {
    [[ -x "$ROOT/.venv/bin/kiwi-ng" ]] && return 0
    log "Installing kiwi-ng into .venv..."
    if command -v uv >/dev/null 2>&1; then
        uv pip install --python "$PY" kiwi
    else
        "$PY" -m pip install kiwi
    fi
}

ensure_sqv() {
    command -v sqv >/dev/null 2>&1 && return 0
    log "sqv not found; attempting local install of sequoia-sqv..."
    if command -v zypper >/dev/null 2>&1 \
        && command -v rpm2cpio >/dev/null 2>&1 \
        && command -v cpio >/dev/null 2>&1; then
        local tmpdir rpm
        tmpdir=$(mktemp -d)
        if zypper --non-interactive --pkg-cache-dir "$tmpdir" \
            download sequoia-sqv >/dev/null 2>&1; then
            rpm=$(find "$tmpdir" -name '*.rpm' -print -quit)
            if [[ -n "$rpm" ]] && (cd "$tmpdir" && rpm2cpio "$rpm" | cpio -idmu ./usr/bin/sqv >/dev/null 2>&1); then
                mkdir -p "$HOME/.local/bin"
                install -m 0755 "$tmpdir/usr/bin/sqv" "$HOME/.local/bin/sqv"
                rm -rf "$tmpdir"
                export PATH="$HOME/.local/bin:$PATH"
                command -v sqv >/dev/null 2>&1 && return 0
            fi
        fi
        rm -rf "$tmpdir"
    fi
    die "sqv is required for KIWI box verification; install sequoia-sqv (e.g. sudo zypper install sequoia-sqv)."
}

# 2. Container runtime
require_cmd podman "Install podman first."

log "Building container image $IMAGE..."
podman build -f "$ROOT/Containerfile" -t "$IMAGE" "$ROOT" >/dev/null

# 3. Guest images referenced by config/distros.toml
mkdir -p "$IMAGES_DIR"
IMAGE_SPECS=$("$PY" - <<'PY'
import os
import tomllib

with open("config/distros.toml", "rb") as fh:
    cfg = tomllib.load(fh)

for distro in cfg["distro"]:
    for flavor in distro["flavor"]:
        print(f"{flavor['id']}\t{os.path.basename(flavor['image'])}")
PY
)

try_pull_image() {
    local flavor="$1" dst="$2"
    local repo="${BOOTH_REGISTRY_REPO:-ghcr.io/dcermak/opensuse-booth-demo}"
    local ref="${repo}/images/${flavor}:latest"
    local zst="$IMAGES_DIR/${flavor}.qcow2.zst"
    local tmp="$IMAGES_DIR/${flavor}.qcow2.tmp"

    rm -f "$zst" "$tmp"
    log "Trying to pull guest image artifact $ref..."
    if ! podman artifact pull "$ref" >/dev/null 2>&1; then
        return 1
    fi
    if ! podman artifact extract "$ref" "$zst" >/dev/null 2>&1; then
        podman artifact rm "$ref" >/dev/null 2>&1 || true
        return 1
    fi
    podman artifact rm "$ref" >/dev/null 2>&1 || true

    if command -v zstd >/dev/null 2>&1; then
        if ! zstd -d --sparse --rm -f -o "$tmp" "$zst" >/dev/null 2>&1; then
            rm -f "$zst" "$tmp"
            return 1
        fi
    else
        if ! podman run --rm --user 0:0 --security-opt label=disable \
            --volume "${IMAGES_DIR}:/images:rw" \
            --entrypoint zstd "$IMAGE" \
            -d --sparse --rm -f -o "/images/${flavor}.qcow2.tmp" \
            "/images/${flavor}.qcow2.zst" >/dev/null 2>&1; then
            rm -f "$zst" "$tmp"
            return 1
        fi
    fi
    mv -f "$tmp" "$dst"
    chmod 0644 "$dst"
    return 0
}

while IFS=$'\t' read -r flavor image_name; do
    [[ -n "$flavor" ]] || continue
    dst="$IMAGES_DIR/$image_name"
    if [[ -s "$dst" ]]; then
        log "Guest image ready: $dst"
        continue
    fi
    if try_pull_image "$flavor" "$dst"; then
        log "Guest image pulled: $dst"
        continue
    fi
    log "Guest image not available from registry; building '$flavor' with KIWI..."
    require_cmd qemu-system-x86_64 "Install QEMU for image finalization."
    ensure_kiwi
    ensure_sqv
    "$PY" "$ROOT/images/build.py" --flavor "$flavor" \
        --output-dir "$IMAGES_DIR"
    [[ -s "$dst" ]] || die "KIWI finished but expected image is missing: $dst"
    log "Guest image built: $dst"
done < <(printf '%s\n' "$IMAGE_SPECS")

if (( SETUP_ONLY )); then
    log "Setup complete. Images are in $IMAGES_DIR."
    exit 0
fi

# 4. Start the nested Wayland preview
export BOOTH_IMAGE="$IMAGE"
export BOOTH_IMAGES_DIR="$IMAGES_DIR"
exec "$ROOT/run-kiosk.sh"

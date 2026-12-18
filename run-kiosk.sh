#!/bin/bash
# Start the local nested openSUSE booth kiosk using the already-prepared container and images.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cd "$ROOT"

export PATH="$HOME/.local/bin:$PATH"

IMAGE="${BOOTH_IMAGE:-localhost/opensuse-booth:latest}"
IMAGES_DIR="${BOOTH_IMAGES_DIR:-$ROOT/build/images}"
SWAYSOCK_IN="/tmp/booth-runtime/sway-ipc.sock"

usage() {
    cat >&2 <<'EOF'
Usage: run-kiosk.sh [--help]

Starts the nested Wayland kiosk preview. Run ./setup-kiosk.sh first if the
container or guest images are not prepared yet.

Environment overrides:
  BOOTH_IMAGE       Container image tag (default: localhost/opensuse-booth:latest)
  BOOTH_IMAGES_DIR  Directory with guest .qcow2 images (default: build/images)
EOF
    exit 2
}

case "${1:-}" in
    -h|--help) usage ;;
    "") ;;
    *) usage ;;
esac

log() {
    printf '[run-kiosk] %s\n' "$*"
}

die() {
    printf '[run-kiosk] ERROR: %s\n' "$*" >&2
    exit 1
}

command -v podman >/dev/null 2>&1 || die "podman is required."

find_wayland_socket() {
    local socket="${WAYLAND_DISPLAY:-}"
    [[ -n "$socket" ]] || return 1
    if [[ "$socket" != /* ]]; then
        [[ -n "${XDG_RUNTIME_DIR:-}" ]] || return 1
        socket="$XDG_RUNTIME_DIR/$socket"
    fi
    [[ -S "$socket" ]] || return 1
    printf '%s\n' "$socket"
}

podman image exists "$IMAGE" >/dev/null 2>&1 || \
    die "Container image $IMAGE not found; run ./setup-kiosk.sh first."

PY="$(command -v python3.13 || command -v python3 || true)"
[[ -n "$PY" ]] || die "python3 is required to read config/distros.toml."

while IFS=$'\t' read -r flavor image_name; do
    [[ -n "$flavor" ]] || continue
    dst="$IMAGES_DIR/$image_name"
    [[ -s "$dst" ]] || \
        die "Missing guest image $dst for '$flavor'; run ./setup-kiosk.sh first."
done < <("$PY" - <<'PY'
import os
import tomllib

with open("config/distros.toml", "rb") as fh:
    cfg = tomllib.load(fh)

for distro in cfg["distro"]:
    for flavor in distro["flavor"]:
        print(f"{flavor['id']}\t{os.path.basename(flavor['image'])}")
PY
)

WAYLAND_SOCKET=$(find_wayland_socket) || \
    die "WAYLAND_DISPLAY is not set to a valid Wayland socket; run from a Wayland desktop session."
log "Using host Wayland display: $WAYLAND_SOCKET"

if [[ "${XDG_CURRENT_DESKTOP:-}" == *GNOME* ]] && command -v gsettings >/dev/null 2>&1; then
    current=$(gsettings get org.gnome.desktop.wm.keybindings toggle-fullscreen 2>/dev/null || true)
    if [[ "$current" == "@as []" || -z "$current" ]]; then
        log "Configuring GNOME fullscreen shortcut Super+F..."
        gsettings set org.gnome.desktop.wm.keybindings toggle-fullscreen "['<Super>f']" || true
    fi
fi

if [[ -n "$(podman ps -a -q --filter 'name=^booth-preview$')" ]]; then
    log "Removing existing booth-preview container..."
    podman rm -f booth-preview >/dev/null 2>&1 || true
fi

log "Starting nested kiosk preview..."
BOOTH_IMAGE="$IMAGE" "$ROOT/scripts/preview-nested.sh" --no-build "$IMAGES_DIR" &
PREVIEW_PID=$!

cleanup() {
    trap - EXIT INT TERM
    kill "$PREVIEW_PID" >/dev/null 2>&1 || true
    podman stop -t 2 booth-preview >/dev/null 2>&1 || true
    wait "$PREVIEW_PID" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

for _ in $(seq 1 60); do
    if ! kill -0 "$PREVIEW_PID" >/dev/null 2>&1; then
        set +e
        wait "$PREVIEW_PID"
        rc=$?
        set -e
        exit "$rc"
    fi
    if podman exec -e "SWAYSOCK=$SWAYSOCK_IN" booth-preview \
        swaymsg -t get_outputs -r >/dev/null 2>&1; then
        podman exec -e "SWAYSOCK=$SWAYSOCK_IN" booth-preview \
            swaymsg 'output WL-1 mode 1920x1080' >/dev/null 2>&1 || true
        podman exec -e "SWAYSOCK=$SWAYSOCK_IN" booth-preview \
            swaymsg 'output WL-2 mode 1920x1080' >/dev/null 2>&1 || true
        break
    fi
    sleep 0.5
done

log "Kiosk running. Press Super+F (Windows key + F) on a Sway window for fullscreen; Ctrl+C to stop."
set +e
wait "$PREVIEW_PID"
rc=$?
set -e
exit "$rc"

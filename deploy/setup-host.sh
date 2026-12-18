#!/bin/bash
# Configure a MicroOS booth host, install the booth Quadlet, and pull the
# container and guest VM OCI artifacts from GHCR (no repo checkout required).
set -euo pipefail

ALL_FLAVORS=(
    tumbleweed-gnome
    tumbleweed-kde
    tumbleweed-xfce
    leap-gnome
    leap-kde
    leap-xfce
    slowroll-gnome
    slowroll-kde
    kalpa
    microos
    leap-micro
)

# Matches the bundled kiosk config (config/distros.toml)
DEFAULT_FLAVORS=(
    tumbleweed-gnome
    leap-kde
    leap-xfce
    leap-micro
)

REGISTRY_REPO="${BOOTH_REGISTRY_REPO:-ghcr.io/dcermak/opensuse-booth-demo}"
CONTAINER_IMAGE="${BOOTH_CONTAINER_IMAGE:-${REGISTRY_REPO}:latest}"
IMAGES_DIR="/var/lib/booth/images"

usage() {
    cat >&2 <<'EOF'
Usage: setup-host.sh [--skip-images | --images-only] [--flavor NAME]...

Options:
  --skip-images    Configure host and pull container image only
  --images-only    Pull and decompress guest .qcow2 images only
  --flavor NAME    Pull only the given flavor (repeatable; default: bundled kiosk lineup)
  -h, --help       Show this help
EOF
    exit 2
}

SKIP_IMAGES=0
IMAGES_ONLY=0
SELECTED_FLAVORS=()

while (( $# > 0 )); do
    case "$1" in
        --skip-images) SKIP_IMAGES=1; shift ;;
        --images-only) IMAGES_ONLY=1; shift ;;
        --flavor)
            (( $# >= 2 )) || usage
            SELECTED_FLAVORS+=("$2")
            shift 2
            ;;
        -h|--help) usage ;;
        *) usage ;;
    esac
done

if (( SKIP_IMAGES && IMAGES_ONLY )); then
    echo "ERROR: --skip-images and --images-only cannot be combined" >&2
    exit 2
fi

if [[ $(id -u) -ne 0 ]]; then
    echo "Run as root" >&2
    exit 1
fi

if (( ${#SELECTED_FLAVORS[@]} == 0 )); then
    SELECTED_FLAVORS=("${DEFAULT_FLAVORS[@]}")
else
    for f in "${SELECTED_FLAVORS[@]}"; do
        valid=0
        for known in "${ALL_FLAVORS[@]}"; do
            if [[ "$f" == "$known" ]]; then
                valid=1
                break
            fi
        done
        if (( ! valid )); then
            echo "ERROR: unknown flavor '$f'" >&2
            exit 2
        fi
    done
fi

if (( ! IMAGES_ONLY )); then
    SEAT_GID=$(getent group seat | cut -d: -f3)
    RENDER_GID=$(getent group render | cut -d: -f3)
    KVM_GID=$(getent group kvm | cut -d: -f3)
    for var in SEAT_GID RENDER_GID KVM_GID; do
        if [[ -z "${!var}" ]]; then
            echo "Missing required host group for $var (install seatd / kvm packages first)" >&2
            exit 1
        fi
    done

    install -d -m 0755 "$IMAGES_DIR" /etc/booth
    install -d -m 0755 -o 1000 -g 1000 /var/lib/booth/state

    # Host escape hardening
    install -d -m 0755 /etc/sysctl.d /etc/systemd/logind.conf.d /etc/systemd/system.conf.d
    cat > /etc/sysctl.d/99-booth.conf <<'EOF'
# Prevent Magic SysRq reboot or Secure Access Key escapes from the audience keyboard.
kernel.sysrq = 0
EOF
    cat > /etc/systemd/logind.conf.d/booth.conf <<'EOF'
[Login]
HandlePowerKey=ignore
HandleSuspendKey=ignore
HandleHibernateKey=ignore
HandleRebootKey=ignore
EOF
    cat > /etc/systemd/system.conf.d/booth.conf <<'EOF'
[Manager]
CtrlAltDelBurstAction=none
EOF
    chmod 0644 /etc/sysctl.d/99-booth.conf /etc/systemd/logind.conf.d/booth.conf /etc/systemd/system.conf.d/booth.conf
    sysctl --system >/dev/null

    # Own tty1 exclusively for Sway, block Ctrl+Alt+Del, and pause automatic updates
    systemctl mask --now getty@tty1.service autovt@tty1.service ctrl-alt-del.target
    systemctl disable --now transactional-update.timer || true
    systemctl enable --now seatd.service

    # Install Quadlet
    install -d -m 0755 /etc/containers/systemd
    cat > /etc/containers/systemd/booth.container <<EOF
[Unit]
Description=openSUSE Booth Interactive VM Demo
After=seatd.service local-fs.target
Requires=seatd.service
StartLimitIntervalSec=0

[Container]
Image=${CONTAINER_IMAGE}
AutoUpdate=registry
ContainerName=booth
Network=host
User=1000:1000
GroupAdd=${SEAT_GID}
GroupAdd=${RENDER_GID}
GroupAdd=${KVM_GID}
DropCapability=all
AddCapability=SYS_CHROOT
RunInit=true
ShmSize=512m
SecurityLabelDisable=true
Environment=TMPDIR=/var/tmp
Environment=GLYCIN_DISABLE_SANDBOX=i-know-the-risks
AddDevice=/dev/dri
AddDevice=/dev/kvm
Volume=/dev/input:/dev/input:ro
Volume=/run/udev:/run/udev:ro
Volume=/sys/class/drm:/sys/class/drm:ro
Volume=/run/seatd.sock:/run/seatd.sock
Volume=/var/lib/booth/images:/var/lib/booth/images:ro
Volume=/var/lib/booth/state:/var/lib/booth/state:rw
Volume=/etc/booth:/etc/booth:ro
Volume=/var/tmp:/var/tmp:rw

[Service]
ExecStartPre=/usr/bin/chvt 1
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
    chmod 0644 /etc/containers/systemd/booth.container
    systemctl daemon-reload

    echo "[setup] Pulling booth container image: $CONTAINER_IMAGE"
    podman pull "$CONTAINER_IMAGE"
fi

if (( ! SKIP_IMAGES )); then
    install -d -m 0755 "$IMAGES_DIR"
    USE_HOST_ZSTD=0
    if command -v zstd >/dev/null 2>&1; then
        USE_HOST_ZSTD=1
    elif ! podman image exists "$CONTAINER_IMAGE"; then
        podman pull "$CONTAINER_IMAGE"
    fi

    for flavor in "${SELECTED_FLAVORS[@]}"; do
        ref="${REGISTRY_REPO}/images/${flavor}:latest"
        zst="${IMAGES_DIR}/${flavor}.qcow2.zst"
        tmp="${IMAGES_DIR}/${flavor}.qcow2.tmp"
        dst="${IMAGES_DIR}/${flavor}.qcow2"

        rm -f "$zst" "$tmp"
        echo "[setup] Pulling OCI artifact: $ref"
        podman artifact pull "$ref"
        podman artifact extract "$ref" "$zst"
        podman artifact rm "$ref" >/dev/null

        echo "[setup] Decompressing sparse image: $dst"
        if (( USE_HOST_ZSTD )); then
            zstd -d --sparse --rm -f -o "$tmp" "$zst"
        else
            podman run --rm --user 0:0 --security-opt label=disable \
                --volume "${IMAGES_DIR}:/images:rw" \
                --entrypoint zstd "$CONTAINER_IMAGE" \
                -d --sparse --rm -f -o "/images/${flavor}.qcow2.tmp" "/images/${flavor}.qcow2.zst"
        fi
        mv -f "$tmp" "$dst"
        chmod 0644 "$dst"
    done
fi

echo "Host ready. Start with: systemctl start booth.service"

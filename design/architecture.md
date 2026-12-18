# Architecture

## Topology

The booth runs on a minimal openSUSE MicroOS host with all demo components
inside a single Podman Quadlet container (`booth.container`)

- **Host packages:** `openssh-server`, `podman`, `seatd`, `seatd-systemd`,
  `firewalld`
- **Host storage:** at least `100 GiB` free disk space for uncompressed sparse
  `.qcow2` images under `/var/lib/booth/images/` (the 4 bundled kiosk images at
  ~5–10 GiB each, or all 11 published flavors; `deploy/setup-host.sh` defaults
  to the bundled kiosk lineup) plus space in `/var/tmp` for overlays
- **Single container contents:** `sway`, `swaybg`, `MozillaFirefox`,
  `qemu-x86`, `qemu-hw-display-virtio-gpu`, `qemu-hw-display-virtio-gpu-pci`,
  `qemu-hw-display-virtio-vga`, `qemu-ui-gtk`, `qemu-ui-opengl`, `libseat1`,
  `Mesa-dri`, `xkeyboard-config`, `zstd`, the Python backend (`jinja2` +
  stdlib), the status images under `/usr/share/booth/`
  (`tv-not-connected.png`, `prompt-1.png`, `prompt-2.png`,
  `prompt-mouse.png`), and the default configuration and assets under
  `/usr/share/booth/config/` (`distros.toml`, `teaser.png`, `icons/`,
  `screenshots/`).

Running Sway, Firefox, QEMU, and the Python supervisor in one container avoids
host libvirt setup, cross-container IPC/socket permission mismatches, and
separate image-deployment steps.

## Supervision

The Python entrypoint is the container's main process:

1. Starts the loopback HTTP server first so Firefox never loads an error page
2. Starts `sway`, waits for `SWAYSOCK` and Sway's Wayland socket
   (`$XDG_RUNTIME_DIR/wayland-*`), and exports `WAYLAND_DISPLAY` to that socket
   for all subsequent Wayland clients (`firefox`, QEMU)
3. Runs stateless output and input discovery and configures both Sway seats
4. Launches Firefox Kiosk on the touchscreen output and waits for it to map
   before moving `seat0` focus to the TV
5. Spawns and reaps QEMU child processes on API requests.

If any long-lived child (HTTP server, `sway`, Firefox) exits or the
connected display set changes, the entrypoint exits so systemd's
`Restart=always` restarts the container cleanly. Only VM child exits are handled
in-process. The saved hardware choice makes these restarts unattended.

Known limitations:
- A restart ends the running guest session, e.g. when the TV powers off,
  switches HDMI input, or Firefox crashes
- While the TV is disconnected, the touchscreen shows "TV not connected"
  instead of the kiosk

## Host Setup & Quadlet Requirements

- **Seat & VT ownership:** `seatd-systemd` binds Sway to whichever VT is active
  when it connects. `booth.container` runs `ExecStartPre=/usr/bin/chvt 1` and
  masks both `getty@tty1` and `autovt@tty1`

- **Local admin recovery:** `tty2`–`tty6` remain enabled so staff can plug in an
  additional keyboard and press `Ctrl+Alt+F2` to log in locally when SSH is
  unreachable

- **Host escapes blocked outside Sway:**
  - `kernel.sysrq=0` (prevents Magic SysRq reboot/SAK).
  - `HandlePowerKey=ignore`, `HandleSuspendKey=ignore`,
    `HandleHibernateKey=ignore`, `HandleRebootKey=ignore` in `logind.conf`
  - Mask `ctrl-alt-del.target` and set `CtrlAltDelBurstAction=none` (covers the
    brief window during container restarts when the kernel console reads all
    keyboards)
  - Disable `transactional-update.timer` during events so the booth does not
    reboot mid-demo
- **Big screen / TV settings:** disable auto power-off and no-signal standby,
  disable HDMI-CEC, and keep a fixed HDMI input, because each of these can drop
  the output and restart the container
- **Quadlet flags:**
  - `Image=ghcr.io/dcermak/opensuse-booth-demo:latest` with `AutoUpdate=registry`
  - `Restart=always` and `RestartSec=3` in `[Service]`, `StartLimitIntervalSec=0`
    in `[Unit]`; otherwise a flapping TV exhausts systemd's default start limit
    (5 starts in 10 s) and stops the booth permanently
  - `User=1000:1000` with host `seat`, `render`, and `kvm` GIDs templated via
    `GroupAdd=` (the `seat` GID is dynamically allocated by sysusers).
  - `DropCapability=all`, `AddCapability=SYS_CHROOT` (required by Firefox's
    sandbox helper under the default seccomp profile)
  - `RunInit=true`, `ShmSize=512m`, `SecurityLabelDisable=true` (required for
    `/dev/kvm` and `/run/seatd.sock` under MicroOS SELinux)
  - `Network=host` (required because udev hotplug netlink events do not cross
    network namespaces).
  - Mounts: `/dev/dri`, `/dev/kvm`, `/dev/input:ro`, `/run/udev:ro`,
    `/sys/class/drm:ro`, `/run/seatd.sock`, `/var/lib/booth/images:ro`,
    `/var/lib/booth/state` (read-write, saved hardware choice),
    `/etc/booth:ro` (for optional host overrides)
  - `TMPDIR=/var/tmp` must reside on disk (never `tmpfs`) because QEMU stores
    `snapshot=on` overlays there.
  - `GLYCIN_DISABLE_SANDBOX=i-know-the-risks` in the container environment
    (required because `gdk-pixbuf` delegates image decoding to `glycin`, whose
    `bwrap --unshare-all` fails inside an unprivileged container)

## Security Boundaries

This is an isolated booth demo, not a hardened service:

- The web UI and API bind exclusively to loopback (`127.0.0.2:8080`, avoiding
  `127.0.0.1` which QEMU slirp maps to `10.0.2.2` inside the guest)
- Only the audience keyboard and mouse control the VM on the TV and cannot
  trigger Sway bindings or host VT switching
- Operational warning: while an admin is switched to `tty2`, the kernel console
  reads all keyboards including the audience keyboard

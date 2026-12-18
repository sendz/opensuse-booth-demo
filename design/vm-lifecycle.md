# VM Lifecycle & Guest Images

## Direct QEMU Execution

VMs are launched directly by the Python backend via `qemu-system-x86_64`

- **Display:** native QEMU GTK backend (`-display
  gtk,full-screen=on,show-menubar=off,show-tabs=off`, plus `,gl=on` when
  `[vm].gl = true`). Plain `gtk_window_fullscreen()` obeys Sway's `assign
  [app_id="^qemu"] workspace vm` without spawning windows on the touchscreen.
  Visitors cannot close the window (no title bars, no closing keybindings), and
  QEMU's own hotkeys are blocked in Sway

- **Hardware profile (sized for 16 GB host worst case):**
  - `-machine q35`, `-accel kvm`, `-cpu host` (falls back to `-accel tcg -cpu max` in non-KVM CI).
  - Configurable via `[vm]` in `distros.toml`: default `4096 MiB` RAM (`ram_mb`),
    `4` vCPUs (`cpus`), and `gl = false`
  - `-nodefaults -monitor none -serial none -audio none`
  - `-device virtio-vga` (or `virtio-vga-gl` when `gl = true`; VGA class
    sets `boot_vga=1` so GDM does not stall 10 s waiting for a primary GPU)
    and `-device virtio-tablet-pci` (absolute pointer)
  - `-netdev user,id=net0 -device virtio-net-pci,netdev=net0,romfile=`
    (user-mode slirp networking; zero host bridge/NAT/firewall setup; empty
    `romfile` skips UEFI PXE option-ROM probing)
- **UEFI firmware:** discovered at startup from
  `/usr/share/qemu/firmware/*.json` (first `x86_64` `pc-q35-*` split non-SMM,
  non-Secure-Boot flash descriptor with `nvram-template`; per QEMU's firmware
  schema, an omitted `mapping.mode` defaults to `split`). Both pflash drives
  pass the descriptor's explicit `format`: code is mounted
  `unit=0,readonly=on`, and the vars template is opened with `unit=1,snapshot=on`
  so QEMU creates and unlinks the ephemeral NVRAM overlay in `TMPDIR` with no
  per-launch temp copy or cleanup.
- **Immutable base disks:** base `.qcow2` images under `/var/lib/booth/images/`
  are mounted read-only (stored sparse and uncompressed on the booth host for
  fast cold boot). QEMU opens the disk with `-drive
  file=<path>,format=qcow2,if=virtio,snapshot=on`, creating a temporary overlay
  in `TMPDIR` (`/var/tmp`) and immediately unlinking it (`BDRV_O_TEMPORARY`) so
  even `SIGKILL` leaks no disk files
- **Runtime locale & keyboard layout:** passed per launch via systemd SMBIOS
  type 11 credentials (`-smbios
  type=11,value=io.systemd.credential:booth.locale=<locale>` and `-smbios
  type=11,value=io.systemd.credential:booth.keymap=<keymap>`) so the same built
  images work across events without needing rebuilding

## State Machine & Concurrency

Backend VM state is a single `active_flavor_id: str | None` plus the active
`(generation, Popen)` pair, guarded by a non-blocking `threading.Lock`:

- Concurrent `launch` or `reset` requests while a transition is in progress
  return HTTP `409 Conflict`
- **Launch (`POST /api/launch/<id>`):** terminate any running QEMU process and
  wait for exit, switch `seat0` to `workspace vm`, spawn new QEMU with
  incremented `generation`, and update `active_flavor_id`
- **Reset (`POST /api/reset`):** restarts the currently active
  `active_flavor_id` with a fresh `snapshot=on` session, like a launch
- **Guest exit watcher:** a waiter thread blocks on `proc.wait()` (guest
  shutdown or crash). Under the lock, it clears
  `active_flavor_id` and runs `swaymsg workspace teaser` **only if**
  `generation` still matches the current launch (preventing a stopped VM from
  clobbering its replacement)

## Guest Images (`images/`)

All 11 guest flavors are built from one composable KIWI 11 description
(`images/booth.kiwi`, `images/config.sh`, `images/disk.sh`, `images/root/`)
using `kiwi-ng system boxbuild` locally and in an 11-job GitHub Actions matrix:

| Flavor | Base OS | Desktop / Target | Root FS |
| --- | --- | --- | --- |
| `tumbleweed-gnome` | Tumbleweed | GNOME (GDM) | Mutable Btrfs |
| `tumbleweed-kde` | Tumbleweed | KDE Plasma (SDDM) | Mutable Btrfs |
| `tumbleweed-xfce` | Tumbleweed | XFCE (LightDM) | Mutable Btrfs |
| `leap-gnome` | Leap 16.0 | GNOME (GDM) | Mutable Btrfs |
| `leap-kde` | Leap 16.0 | KDE Plasma (SDDM) | Mutable Btrfs |
| `leap-xfce` | Leap 16.0 | XFCE (LightDM) | Mutable Btrfs |
| `slowroll-gnome` | Slowroll | GNOME (GDM) | Mutable Btrfs |
| `slowroll-kde` | Slowroll | KDE Plasma (SDDM) | Mutable Btrfs |
| `kalpa` | Kalpa (MicroOS base) | KDE Plasma (SDDM) + pre-installed Flatpaks | Transactional RO Btrfs |
| `microos` | MicroOS | TTY1 (`multi-user.target`) | Transactional RO Btrfs |
| `leap-micro` | Leap Micro 6.2 | TTY1 (`multi-user.target`) | Transactional RO Btrfs |

Every profile produces a fixed-size 20 GiB sparse UEFI GPT `.qcow2` disk
(`image="oem"` with `<oem-resize>false</oem-resize>`, so no first-boot OEM
repartitioning occurs). Built images are kept sparse and uncompressed on the
booth host for fast boot, compressed with `zstd`, and published to GHCR as
`ghcr.io/dcermak/opensuse-booth-demo/images/<flavor>:latest` OCI artifacts
(overwriting the previous `:latest` tag and pruning untagged versions). Hosts
pull and extract them via `podman artifact` and sparse `zstd` decompression.

### Build-Time Booth Baseline

Applied deterministically in `images/booth.kiwi`, `images/root/`,
`images/config.sh`, and `images/disk.sh`:

- **Pre-created autologin `demo` user:** with password `demo`, passwordless
  `sudo`, a polkit rule granting `demo` admin authorization and upstream
  `openSUSE-repos-*` installed. Desktop autologin uses openSUSE's
  `/etc/sysconfig/displaymanager` (`DISPLAYMANAGER_AUTOLOGIN`) plus the
  installed DM service (with an `/etc/sddm.conf.d/` `DefaultSession` drop-in
  to `plasmawayland.desktop` when `sddm-qt6-branding-openSUSE` is absent, as on
  Kalpa). MicroOS uses a `getty@tty1` drop-in.
  `gnome-keyring-pam` and `pam_kwallet6` are omitted where optional so autologin
  does not prompt to unlock a keyring

- **Booth-selectable locale & keyboard layout:** `glibc-locale` and
  `xkeyboard-config` are installed in every image. `booth-locale.service` runs
  early (`DefaultDependencies=no`, `After=local-fs.target`, before
  `sysinit.target`, `systemd-vconsole-setup.service`, the display manager, or
  `getty@tty1`), importing optional `booth.locale` and `booth.keymap` systemd
  credentials from QEMU SMBIOS and applying them to `/etc/locale.conf`,
  `/etc/vconsole.conf`, `/etc/X11/xorg.conf.d/00-keyboard.conf`, and the `demo`
  desktop session config on the ephemeral overlay.

- **Fast cold boot (GRUB timeout `0`, VM-targeted initrd & trimmed services):**
  - `kernel-firmware-all`, `plymouth`, and `plymouth-dracut` are omitted (with
    no `splash=silent` kernel parameter); QEMU virtio devices need no firmware
    blobs and omitting Plymouth avoids `plymouth-quit-wait` delaying
    `graphical.target`.
  - `/etc/dracut.conf.d/99-booth.conf` omits bare-metal, network-boot, and
    unused storage-stack dracut modules (`drm`, `plymouth`, `network*`, `cifs`,
    `nfs`, `fcoe*`, `lvm`, `dm*`, `mdraid`, `multipath`, `crypt*`, `fido2`,
    `pkcs11`, `tpm2-tss`, `ostree`, `resume`, `nvdimm`, `lunmask`, `qemu-net`,
    `virtfs`, `virtiofs`, `biosdevname`) while keeping Btrfs, QEMU virtio,
    SELinux, and MicroOS transactional/health-checker modules.
  - `update-desktop-database` and `suse-update-mime-defaults` run once at build
    time; per-boot cache rebuilders and unneeded bare-metal/network daemons
    (`update-desktop-database.service`, `appstream-sync-cache.service`,
    `NetworkManager-wait-online.service`, `firewalld.service`,
    `ModemManager.service`, `bluetooth.service`, `cups.{service,path,socket}`,
    `avahi-daemon.{service,socket}`, `auditd.service`, `audit-rules.service`,
    `lvm2-monitor.service`, `lvm2-lvmpolld.socket`, `blk-availability.service`,
    `mcelog.service`, `smartd.service`, `smartd_generate_opts.path`,
    `irqbalance.service`, `switcheroo-control.service`) are masked. KDE's
    `ksplash` stays enabled.

- **Welcome experience:** `jeos-firstboot` and `gnome-initial-setup` are omitted
  and `systemd-firstboot.service` is masked. GUI welcome apps are left:
  `opensuse-welcome`, `plasma6-welcome`, and `gnome-tour` so that the visitors
  get the default openSUSE experience after installation

- **No guest screen lock, idle suspend, or display blanking** systemd sleep
  targets are masked; GNOME uses system dconf defaults; KDE/Kalpa disable
  `kscreenlockerrc` autolock and mask `plasma-powerdevil.service`; XFCE
  disables power-manager DPMS/blanking and the installed screensaver

- **Timers, indexers & PackageKit:** all enabled `.timer` units and
  `rebootmgr.service` are masked so stale `Persistent=true` timers and
  automatic reboots never fire on visitor launches;
  Baloo and GNOME LocalSearch/Tracker are disabled.
  `packagekit.service` stays enabled so visitors can browse and install
  software, while background auto-refresh, offline updates, and tray update
  notifiers (GNOME Software autostart/dconf, Discover notifier,
  `pk-update-icon`) are disabled.

### Automated Headless Finalization & Smoke Test (`booth-finalize`)

Orchestrated by `images/build.py` after `kiwi-ng system boxbuild`, using the
exact booth QEMU hardware profile, a hard host timeout, QMP socket, and serial
log capture.

Activation is gated solely on a temporary virtio-serial port named
`booth.finalize` (`99-booth-finalize.rules` triggers `booth-finalize.service`
via `SYSTEMD_WANTS`). At booth runtime that device is absent, so the unit does
nothing then

1. **Pass 1 (write-through finalization on a copy):** boots with user networking
   and reboots enabled so SELinux relabeling and Kalpa's `kalpa-firstboot`
   Flathub installation finish into the base disk. Before shutdown,
   `booth-finalize.sh` deletes `~/.config/kwinoutputconfig.json` (avoiding a
   persisted headless resolution), clears welcome-app "seen" markers so visitors
   see them fresh, counts installed Flatpak apps under `demo`, runs
   `fstrim -a`, writes JSON status to `booth.finalize`, and powers off

2. **Pass 2 (booth-mode smoke test):** boots the finalized disk with
   `snapshot=on`, `unit=1,snapshot=on` OVMF vars, offline slirp (`restrict=on`),
   and test SMBIOS `booth.locale`/`booth.keymap` credentials. Asserts zero QMP
   `RESET` events, an active `demo` session, zero failed systemd units, and
   applied locale/keymap; saves a QMP `screendump` and serial log on failure.

3. **Compaction:** rewrites the finalized image with `qemu-img convert -O qcow2`
   to drop trimmed blocks while staying uncompressed for fast booth launches.

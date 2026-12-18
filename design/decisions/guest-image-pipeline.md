# Guest Image Pipeline Decisions

Architectural decisions for building, finalizing, and verifying the 11 openSUSE
booth VM images

## 1. Single Composable KIWI Description Built via `kiwi-ng system boxbuild`

- **Alternatives considered:**
  - *Customize upstream pre-built images with Combustion/Ignition:* upstream
    formats are inconsistent across the 11 flavors
  - *Unattended Agama ISO installs in QEMU:* slower per flavor, harder to share
    build logic across mutable and transactional roots, and not compatible with
    KIWI tooling
- **Decision:** One KIWI 11 description (`images/booth.kiwi`) using
  `<profile>` + `<requires>` composition (5 base-OS profiles owning
  `<type>` and repos + 6 UI/role profiles owning only packages = 11 concrete
  flavors), built locally and in an 11-job GitHub Actions matrix via
  `kiwi-ng system boxbuild`.
- **Why:**
  - Every baseline setting is defined once in `images/config.sh`,
    `images/disk.sh`, and `images/root/` instead of maintained per distro.
  - `config.sh` branches on installed packages/binaries rather than
    `$kiwi_profiles` because profiles pulled in via `<requires>` are not
    guaranteed to appear verbatim in `$kiwi_profiles`.
  - Fixed-size 20 GiB sparse disks with `<oem-resize>false</oem-resize>`
    eliminate first-boot OEM repartitioning across all 11 flavors.
  - Running one GitHub Actions runner per flavor avoids runner disk exhaustion
    and builds all 11 images in parallel

## 2. Two-Pass Headless Finalization & Smoke Test Triggered by `virtio-serial`

- **Alternatives considered:**
  - *Self-deleting first-boot systemd unit:* fragile on transactional read-only
    roots (Kalpa, MicroOS) and breaks if SELinux autorelabel triggers an
    intermediate reboot.
  - *Manual write-through boot per image:* unmaintainable across 11 flavors and
    repeated rebuilds.
- **Decision:** Gate `booth-finalize.service` on a udev rule matching a temporary
  virtio-serial port (`booth.finalize`). `booth-finalize` (`src/booth/finalize.py`)
  runs two automated headless QEMU passes:
  1. **Pass 1 (write-through on a copy):** network enabled, reboots allowed so
     SELinux relabeling and Kalpa's `kalpa-firstboot` Flathub installation
     finish into the base disk; removes persisted KDE geometry
     (`kwinoutputconfig.json`), clears welcome-app "seen" markers, runs
     `fstrim -a`, reports JSON status on `booth.finalize`, and powers off.
  2. **Pass 2 (booth-mode smoke test):** boots the finalized disk with
     `snapshot=on`, `unit=1,snapshot=on` OVMF vars, offline slirp, and test
     SMBIOS locale/keymap credentials, asserting 0 QMP `RESET` events, an
     active `demo` session, and 0 failed units.
- **Why:**
  - At booth runtime (`-nodefaults -serial none`), `booth.finalize` is absent so
    the unit never fires and read-only roots need zero mutations.
  - Finalizing into a copy preserves the raw KIWI output if finalization fails.
  - Pass 2 validates the exact second-boot `snapshot=on` path visitors see
    (catching relabel loops, broken autologin, or failed units) and captures a
    QMP `screendump` + serial log on failure.

## 3. Runtime Booth-Selectable Locale & Keyboard via QEMU SMBIOS Credentials

- **Alternatives considered:**
  - *Hardcode locale/keymap at CI build time:* forces separate image sets per
    event/country.
  - *Rebuild images on the booth host before each event:* slow and inflexible.
- **Decision:** Ship country-neutral images with `glibc-locale` and
  `xkeyboard-config`, plus an early-boot `booth-locale.service` that imports
  `booth.locale` and `booth.keymap` from QEMU `-smbios type=11` systemd
  credentials before the display manager or `getty@tty1` starts.
- **Why:** Native systemd support needs no extra kernel modules or config
  drives, runs in milliseconds on the ephemeral `snapshot=on` overlay (even on
  read-only Kalpa/MicroOS because `/etc` is overlayfs), and lets one set of CI
  images work at any booth.

## 4. Keep Welcome Apps & PackageKit; Mask All Timers

- **Decision:**
  - Omit `jeos-firstboot` and `gnome-initial-setup`, but keep
    `opensuse-welcome-launcher`, `plasma6-welcome`, and `gnome-tour` (and
    reset their "seen" markers at the end of Pass 1).
  - Keep `packagekit.service` enabled, grant `demo` polkit authorization,
    and install `openSUSE-repos-*`; disable only background auto-refresh,
    offline updates, and tray update notifiers.
  - Mask all enabled `.timer` units and `rebootmgr.service` in one loop.
- **Why:**
  - Welcome apps and trying software installation are part of the openSUSE
    booth experience; without the polkit rule, GUI installs fail against the
    locked root account.
  - Because timer timestamps freeze at build time, every `Persistent=true`
    timer (`logrotate`, `fstrim`, `mandb`, `fwupd-refresh`,
    `transactional-update`, `snapper-*`, `btrfs-*`) would fire on every
    visitor launch once an image ages.

## 5. Uncompressed Sparse Disks on the Booth Host; `zstd` for Transfer Only

- **Decision:** Store finalized images sparse and uncompressed on the booth host
  (requiring `>= 100 GiB` free disk space), and compress with `zstd` only
  for CI artifact uploads and network transfer.
- **Why:** `zlib`-compressed `qcow2` (`qemu-img -c`) decompresses on
  every boot read and slows time-to-desktop; booth hardware easily accommodates
  ~60–100 GiB for all 11 uncompressed sparse images.

## 6. VM-Targeted Initrd & Boot Service Trimming

- **Decision:**
  - Omit `kernel-firmware-all`, `plymouth`, and `plymouth-dracut` (and
    `splash=silent`) across all 11 flavors (wherever possible, some flavors
    require certain packages), and ship `/etc/dracut.conf.d/99-booth.conf`
    omitting unused bare-metal, network-root, and storage-stack dracut modules
    while preserving Btrfs, QEMU virtio, SELinux, and MicroOS
    transactional/health-checker modules
  - Pre-run `update-desktop-database` and `suse-update-mime-defaults` at build
    time, and mask `update-desktop-database.service`,
    `appstream-sync-cache.service`, `NetworkManager-wait-online.service`, and
    unneeded hardware/network daemons (`firewalld`, `ModemManager`,
    `bluetooth`, `cups`, `avahi-daemon`, `auditd`, `audit-rules`, `lvm2`,
    `blk-availability`, `mcelog`, `smartd`, `irqbalance`,
    `switcheroo-control`).
    Keep KDE's `ksplash` and GNOME user session units intact.

**TODO**: maybe we will want to re-enable some of these later on, if desktops prove
to have missing functionality

- **Why:**
  - Because KIWI invokes `dracut --no-hostonly`, including `kernel-firmware-all`
    and `drm`/`plymouth` bloats `/boot/initrd` to ~259 MiB (mostly bare-metal
    GPU/NIC firmware) that GRUB2 must read via UEFI BlockIo on every launch,
    and `plymouth-quit-wait` blocks `graphical.target` until the desktop shell
    registers.
  - Guests run exclusively on QEMU virtio devices behind slirp NAT on ephemeral
    `snapshot=on` overlays, so per-boot cache rebuilds and bare-metal daemons
    burn CPU and critical-chain wall time on every visitor launch without
    providing booth-relevant functionality

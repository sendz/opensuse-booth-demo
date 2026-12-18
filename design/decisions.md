# Design Decisions vs. `Architecture.md`

`Architecture.md` is kept as the historical starting point. This document
records why the current design in `design/` diverges from it.

## 1. Direct QEMU in a Single Container Instead of `libvirt`

- **`Architecture.md`:** Orchestrate VMs with `libvirt` from a Python backend.
- **Current design:** Spawn `qemu-system-x86_64` directly from the Python
  entrypoint inside a single Podman Quadlet container (`booth.container`)
  alongside `sway` and Firefox.
- **Why:**
  - Keeps the MicroOS host minimal (`podman`, `seatd`, `seatd-systemd`,
    `openssh-server`, `firewalld`) with no modular libvirt daemon setup
    (`virtqemud`/`virtproxyd`), no host NAT/`dnsmasq`/firewall rules, and no
    SELinux `svirt` vs. container label conflicts
  - Eliminates `libvirt-python` native build dependencies (`libvirt-devel` + C
    compiler) and cross-container socket/UID permission mismatches.
  - QEMU's `-drive ...,snapshot=on` (for both the guest disk and UEFI OVMF vars)
    creates and immediately unlinks its temporary overlay (`BDRV_O_TEMPORARY`),
    removing `qemu-img` overlay lifecycle management and guaranteeing zero
    leaked files even on `SIGKILL`.
  - `Popen.wait()` replaces a libvirt event loop for detecting guest shutdown or
    crashes.

## 2. Native QEMU GTK Display Instead of SPICE / `remote-viewer`

- **`Architecture.md`:** Display the VM fullscreen on the big screen (originally
  implying a libvirt viewer).
- **Current design:** QEMU's built-in GTK backend (`-display
  gtk,full-screen=on,show-menubar=off,show-tabs=off`).
- **Why:**
  - `remote-viewer --kiosk` creates a fullscreen window on every connected
    monitor and requests monitor-targeted fullscreen, overriding Sway's `assign`
    rules and covering Firefox on the touchscreen.
  - QEMU GTK calls plain `gtk_window_fullscreen()`, which obeys Sway's `assign
    [app_id="^qemu"] workspace vm`, removes a second supervised child process
    per VM, and drops SPICE socket/vdagent coordination.
  - QEMU GTK hotkeys (`Ctrl+Alt+F/M/G/Q/+/=/-/0`) cannot be disabled in QEMU
    itself, so Sway consumes them per-device on the audience keyboard with `nop`
    bindings and `seat seat0 shortcuts_inhibitor disable`.

## 3. Two-Seat Sway Input Routing Instead of USB Passthrough

- **`Architecture.md`:** Pass the audience keyboard and mouse directly through
  to the VM via USB passthrough.
- **Current design:** Two Sway seats — `seat0` (`fallback false`, audience
  keyboard + mouse only) and `seat touch` (`fallback true`, touchscreen + all
  other/newly plugged devices).
- **Why:**
  - No dynamic USB attach/detach or host device filtering is required across VM
    launches and resets.
  - Sway executes all `swaymsg` IPC commands and resolves active workspaces
    against `seat0`. Placing the audience pair on `seat0` lets the backend
    manage TV focus directly while keeping the touchscreen and newly plugged
    admin keyboards on `seat touch`.
  - Per-device `xkb_options srvrkeys:none` blocks `Ctrl+Alt+Fn` VT switching on
    the audience keyboard alone, while any admin keyboard keeps the default
    keymap and can still switch to `tty2` for local recovery when SSH is
    unavailable.

## 4. Cold Boot Only (No "Hot Cache")

- **`Architecture.md`:** Keep popular VMs pre-booted and frozen in the
  background ("hot cache") to reduce cold-boot time.
- **Current design:** Always cold-boot on a fresh `snapshot=on` overlay, relying
  on finalized images and GRUB timeout `0` to keep boot fast.
- **Why:**
  - Worst-case booth hardware has 16 GB RAM, leaving no reliable headroom for
    multiple resident paused VMs alongside an active 4 GB VM, Firefox, and the
    host OS.
  - Avoids cache warm-up, eviction, and replenishment complexity until real
    hardware boot times show it is actually needed.

## 5. Static Teaser Image and Always-On Display

- **`Architecture.md`:** Optional teaser video or full-screen image when idle.
- **Current design:** Static image rendered by `swaybg` (`output <tv_output> bg
  <teaser.png> fill`) on `workspace teaser` whenever no VM is running; once a
  VM is launched, the TV stays on indefinitely with no idle timeout or screen
  blanking.
- **Why:**
  - `swaybg` avoids extra focus/hotkey surface and an extra video-player
    process to supervise.
  - Keeping the VM running with the display permanently awake avoids
    interrupting active demos or blanking the booth screen.

## 6. On-Screen Sway Prompt & Conditional `hardware.json` Instead of a Terminal CLI

- **`Architecture.md`:** Unattended CLI that prompts ("press key on keyboard
  that is going to be passed through") when device selection is ambiguous.
- **Current design:** Automatic discovery on startup via EDID bytes 21–22
  (outputs) and `vendor:product` grouping (inputs); when ambiguous, an on-screen
  prompt driven by Sway backgrounds (`prompt-1.png`, `prompt-2.png`,
  `prompt-mouse.png`) and temporary `bindsym --input-device=... nop pick` IPC
  events. The prompted selection is saved to
  `/var/lib/booth/state/hardware.json` and reused only if every saved device is
  still present.
- **Why:**
  - The booth runs as an unattended systemd Quadlet container with no
    interactive terminal attached; Sway `binding` IPC events identify the
    pressed keyboard/pointer without needing `/dev/input` read permissions
    (`root:input 0660`).
  - A key press (`1`/`2`) resolves both touchscreen output and audience keyboard
    in one step without relying on unmapped touch coordinates (which span both
    outputs before `map_to_output` is applied).
  - Saving a prompted choice keeps crash and TV power-cycle restarts unattended,
    while invalidating it whenever hardware changes preserves
    hardware-agnosticism across events.

## 7. Uniform `distros.toml` Schema (Always `[[distro.flavor]]`)

- **`Architecture.md`:** Separate schema shapes for multi-flavor distributions
  vs. single-flavor distributions (e.g. Kalpa).
- **Current design:** Every `[[distro]]` entry contains one or more
  `[[distro.flavor]]` tables; single-flavor distributions define one flavor and
  the UI hides the flavor selector.
- **Why:** One uniform schema eliminates dual-branch config parsing, validation,
  and template rendering.

## 8. Loopback API Bound to `127.0.0.2:8080`

- **`Architecture.md`:** Bind web UI only on loopback.
- **Current design:** Bind specifically to `127.0.0.2:8080` rather than
  `127.0.0.1`.
- **Why:** QEMU user-mode networking (slirp) maps guest `10.0.2.2` to host
  `127.0.0.1` with no flag to disable it; binding to `127.0.0.2` stays
  loopback-only for Firefox while preventing a guest VM from reaching
  `/api/launch` or `/api/reset`.

## 9. In-Repo KIWI Guest Images with Automated Headless Finalization

- **`Architecture.md`:** Assumed pre-existing immutable `.qcow2` images on disk.
- **Current design:** Build all 11 guest `.qcow2` images from one composable
  KIWI description in-repo (`images/`) via `kiwi-ng system boxbuild`,
  followed by an automated two-pass headless QEMU finalization and booth-mode smoke test
  (see `design/decisions/guest-image-pipeline.md`).
- **Why:**
  - Upstream openSUSE artifacts vary widely by distribution (live ISOs, raw OEM
    images, install-only ISOs for Slowroll); KIWI provides one consistent
    pipeline.
  - Fixed-size `<oem-resize>false</oem-resize>` images plus automated finalization
    finish SELinux relabeling and Kalpa Flathub installation once into the base
    disk so every `snapshot=on` visitor boot starts fast and clean.

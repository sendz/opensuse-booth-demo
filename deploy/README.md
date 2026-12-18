# MicroOS Host Deployment & Hardware Checklist

## Host Setup

1. Install required host packages on MicroOS (`openssh-server`, `podman`,
   `seatd`, `seatd-systemd`, `firewalld`) and ensure at least 100 GiB free under
   `/var/lib/booth/images/` plus space under `/var/tmp/` for the qemu overlays.

2. Run the contained setup script as root:
   ```bash
   curl -fsSL https://raw.githubusercontent.com/dcermak/opensuse-booth-demo/main/deploy/setup-host.sh | bash
   systemctl start booth.service
   ```
   By default the script pulls the four bundled kiosk images (Tumbleweed GNOME,
   Leap KDE Plasma, Leap XFCE, Leap Micro Server); pass `--flavor NAME` to pull
   other published flavors instead. To refresh images later, pass
   `--images-only` to the setup script (e.g.
   `curl -fsSL https://raw.githubusercontent.com/dcermak/opensuse-booth-demo/main/deploy/setup-host.sh | bash -s -- --images-only`),
   or run `podman auto-update` for the container.

3. **Optional config override:** Default `distros.toml`, `teaser.png`, icons,
   and screenshots are bundled into the container. To customize the kiosk
   lineup or change `[guest]` locale/keymap or `[vm]` settings, place your
   `distros.toml` (and any custom assets referenced by it) under `/etc/booth/`
   and restart `booth.service`

4. On the TV/big screen, disable auto power-off, no-signal standby, and
   HDMI-CEC, and keep a fixed HDMI input.

## Hardware Bring-Up Acceptance Checklist

When deploying on new conference hardware:

1. **Discovery / prompt:** If EDID or input devices are ambiguous, follow the
   on-screen prompt (`1`/`2` on the audience keyboard, plus a mouse click if
   inputs are ambiguous). Delete `/var/lib/booth/state/hardware.json` and
   restart `booth.service` to clear a saved selection and re-run discovery.

2. **Audience keyboard (`seat0`):** Types into the running VM without clicking,
   `Ctrl+Alt+F2` does **not** switch host VT, QEMU GTK hotkeys
   (`Ctrl+Alt+F/M/G/Q/=/+/-/0`) do nothing

3. **Admin keyboard (plug in after boot -> `seat touch`):** `Ctrl+Alt+F2` opens
   `tty2`, `Ctrl+Alt+F1` returns cleanly

4. **Touchscreen:** Tapping UI controls and screen edges/corners interacts
   only with Firefox and never moves the big-screen pointer

5. **Audience mouse:** Restricted to the big screen and cannot cross onto the
   touchscreen

6. **VM lifecycle:** Launching/switching/resetting from the touchscreen works;
   shutting down a guest returns the TV to the teaser image

7. **TV power-cycle:** Touchscreen shows "TV not connected" until the TV
   returns, then restarts unattended without prompting

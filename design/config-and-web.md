# Configuration, Web Interface & Testing

## Configuration (`distros.toml`)

Default configuration and static assets (`distros.toml`, `teaser.png`,
`icons/`, `screenshots/`) are bundled into the container under
`/usr/share/booth/config/`. When `--config` is omitted, the
backend loads `/etc/booth/distros.toml` if present and otherwise falls back to
`/usr/share/booth/config/distros.toml`. Relative asset paths resolve against the
directory containing the loaded `distros.toml`.

The bundled default kiosk lineup is openSUSE Tumbleweed GNOME, openSUSE Leap
16.0 KDE Plasma and XFCE, and openSUSE Leap Micro 6.2 Server.

One uniform schema: every `[[distro]]` entry contains one or more
`[[distro.flavor]]` entries. Distributions with a single flavor (e.g. Kalpa)
define one flavor and the UI omits the flavor selector.

```toml
[display]
teaser_image = "teaser.png"

[guest]
locale = "en_US.UTF-8"
keymap = "us"

[vm]
ram_mb = 4096 # optional, default 4096
cpus = 4      # optional, default 4
gl = false    # optional, default false (true enables virtio-vga-gl + GTK gl=on)

[[distro]]
id = "tumbleweed"
name = "Tumbleweed"
subtitle = "The rolling release with the latest software."
icon = "icons/tumbleweed.svg"

  [[distro.flavor]]
  id = "tumbleweed-gnome"
  name = "GNOME"
  image = "/var/lib/booth/images/tumbleweed-gnome.qcow2"
  screenshot = "screenshots/tumbleweed-gnome.png"
  bullets = [
    "Always up to date",
    "Broad, modern software selection",
    "Well tested and reliable",
  ]
```

Startup validates all entries in the active `distros.toml` strictly and fails if
any referenced `.qcow2` image, icon, screenshot, or teaser file is missing or
any flavor `id` is duplicated.

## HTTP Server & API

Implemented with Python stdlib `ThreadingHTTPServer` and `jinja2`, bound strictly to `127.0.0.2:8080`.

| Method & Path | Behavior |
| --- | --- |
| `GET /` | Serves static HTML pre-generated from `distros.toml` at startup |
| `GET /static/<path>` | Serves vendored local CSS, fonts, Material Icons (UI iconography), official openSUSE logos, and configured distro icons and screenshots |
| `GET /api/status` | Returns `{"active_id": str \| null, "active_name": str \| null}` |
| `POST /api/launch/<id>` | Launches flavor `<id>`; returns `200`, `404` (unknown id), or `409` (busy) |
| `POST /api/reset` | Restarts the currently active flavor fresh; returns `200`, `409` (no active VM or busy) |

## Air-Gapped Frontend & Kiosk Browser

- **Zero runtime internet access:** all CSS, fonts (`Source Sans 3`, `Source
  Code Pro`), Material Icons (UI iconography only), official openSUSE logos and
  distro icons, and screenshots are served locally from `/static/`.
- **Brand compliance:** follows `openSUSE Brand & Web Design Guidelines (Draft).md`
- **Minimal vanilla JS:**
  - Switches visible distro/flavor details client-side.
  - Shows a confirmation dialog before launching a different distro or resetting
    while a VM is active.
  - Polls `GET /api/status` (~2s) to display the active VM banner and
    enable/disable the **Reset VM** button.
  - Touch ergonomics: `touch-action: manipulation; user-select: none`.
- **Firefox Kiosk profile:** generated ephemerally before launch with
  `apz.allow_zooming = false` (disables pinch-zoom), captive-portal checks
  disabled, and `browser.quitShortcut.disabled = true` plus
  `browser.tabs.closeWindowWithLastTab = false` so an admin keyboard on `seat
  touch` cannot close Firefox and thereby restart the container.

## Testing Strategy

Favor real integration and whole-system tests with lightweight fixtures over mock-heavy unit tests:

1. **Pure logic tests (minimal):** `distros.toml` schema validation, EDID size
   parsing, TV mode selection, saved hardware choice matching, and
   `vendor:product` input grouping using captured real hardware
   fixtures (`inputs.json`, `outputs.json`, `edid.txt`)
2. **Backend + HTTP + process integration tests:** real `ThreadingHTTPServer`,
   real generated HTML/static files, fixture `distros.toml`, and real subprocess
   lifecycles (launch, reset, concurrent `409`, generation-guarded guest exit
   cleanup)
3. **Whole-container headless Sway integration test:** runs the real container
   with `WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=2`, a pre-filled
   `hardware.json` (touch = `HEADLESS-1`, TV = `HEADLESS-2`), real Sway, real Firefox
   Kiosk, real HTTP backend, and a lightweight GTK fixture window (or tiny QEMU
   test image), verifying via `swaymsg -t get_tree` and HTTP calls that Firefox
   stays pinned on output 1, the VM window stays on output 2, and VM exit
   (e.g. guest shutdown) returns output 2 to `teaser`
4. **Local Wayland desktop preview, offline transfer & manual booth acceptance
   checklist:** `setup-kiosk.sh` prepares the virtualenv/container and ensures
   the four bundled kiosk images exist in `build/images/` (pulling from GHCR or
   building missing ones with KIWI); `run-kiosk.sh` starts the already-prepared
   nested preview via `scripts/preview-nested.sh` with outputs set to 1920×1080;
   `backup-kiosk.sh` exports the container tar plus configured guest images,
   manifest, and SHA-256 checksums to a directory (e.g. on a USB disk), and
   `restore-kiosk.sh` verifies and loads them on another machine; physical
   hardware verification covers the 2-keyboard VT split, blocked QEMU hotkeys on
   the audience keyboard, 4-corner touch mapping, the interactive prompt, and a
   TV power-cycle restart

# Bundled Kiosk Lineup & Host Setup Defaults

## Decision

The bundled default kiosk configuration (`config/distros.toml`) exposes four
flavors:

- **openSUSE Tumbleweed** — GNOME
- **openSUSE Leap 16.0** — KDE Plasma and XFCE
- **openSUSE Leap Micro 6.2** — Server (TTY)

`deploy/setup-host.sh` defaults to pulling those four guest images when no
`--flavor` is given. The full guest image pipeline still builds and publishes
all supported flavors as OCI artifacts for operators who want a different
lineup via `/etc/booth/distros.toml` or `--flavor`.

## Why

- The kiosk showcases openSUSE's current desktop and immutable server offerings
  without overwhelming visitors with overlapping choices.
- Tumbleweed GNOME shows the rolling-release desktop; Leap KDE Plasma and Leap
  XFCE demonstrate the stable distribution's two desktop flavors; Leap Micro
  Server introduces the lightweight immutable container host.
- Keeping host setup aligned with the bundled config avoids downloading unused
  multi-gigabyte images onto booth hardware while preserving full flexibility
  through `--flavor` and `/etc/booth/` overrides.

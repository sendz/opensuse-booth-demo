# Booth Guest Images

Single KIWI 11 description (`booth.kiwi`) producing all 11 booth flavors via
`kiwi-ng system boxbuild`, followed by an automated two-pass headless QEMU
finalization and booth-mode smoke test (`booth-finalize` from `booth.finalize`).

## Flavors

`tumbleweed-gnome`, `tumbleweed-kde`, `tumbleweed-xfce`, `leap-gnome`,
`leap-kde`, `leap-xfce`, `slowroll-gnome`, `slowroll-kde`, `kalpa`, `microos`,
`leap-micro`.

## Local Usage

```bash
pip install --no-deps -e .
python3 ./images/build.py --flavor microos
python3 ./images/build.py --flavor leap-micro
python3 ./images/build.py --flavor tumbleweed-gnome
python3 ./images/build.py --flavor kalpa

# Build all 11 flavors
python3 ./images/build.py --all

# Re-run finalization + smoke test on an existing raw KIWI image without rebuilding
python3 ./images/build.py --flavor tumbleweed-gnome --finalize-only build/images/raw/tumbleweed-gnome/*.qcow2
```

Finalized sparse uncompressed images are written to
`build/images/<flavor>.qcow2` (ready for `/var/lib/booth/images/`), with
finalize/smoke JSON reports, serial logs, and screenshots in
`build/images/<flavor>-logs/`.

Pass `--compress-zstd` to also generate `<flavor>.qcow2.zst` for transfer.

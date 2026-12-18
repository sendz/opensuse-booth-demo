#!/usr/bin/env python3
"""Build and finalize openSUSE booth VM images via kiwi-ng system boxbuild."""

import argparse
import shutil
import subprocess
import sys
from pathlib import Path

IMAGES_DIR = Path(__file__).resolve().parent

FLAVORS = [
    "tumbleweed-gnome",
    "tumbleweed-kde",
    "tumbleweed-xfce",
    "leap-gnome",
    "leap-kde",
    "leap-xfce",
    "slowroll-gnome",
    "slowroll-kde",
    "kalpa",
    "microos",
    "leap-micro",
]


def find_built_qcow2(target_dir: Path) -> Path:
    matches = sorted(target_dir.glob("*.qcow2"))
    if not matches:
        raise FileNotFoundError(f"No .qcow2 file produced in {target_dir}")
    if len(matches) > 1:
        raise RuntimeError(f"Expected 1 .qcow2 in {target_dir}, found: {matches}")
    return matches[0]


def run_boxbuild(
    flavor: str,
    target_dir: Path,
    *,
    box: str,
    box_memory: str,
    box_cpus: int,
    container: bool,
) -> Path:
    if target_dir.exists():
        shutil.rmtree(target_dir)
    target_dir.mkdir(parents=True, exist_ok=True)

    cmd = [
        "kiwi-ng",
        "--profile",
        flavor,
        "--kiwi-file",
        "booth.kiwi",
        "system",
        "boxbuild",
        "--box",
        box,
    ]
    if container:
        cmd.append("--container")
    else:
        cmd.extend(["--box-memory", box_memory, "--box-smp-cpus", str(box_cpus)])

    cmd.extend(
        [
            "--",
            "--description",
            str(IMAGES_DIR),
            "--target-dir",
            str(target_dir),
        ]
    )

    print(f"[build] Running: {' '.join(cmd)}")
    subprocess.run(cmd, check=True)
    return find_built_qcow2(target_dir)


def run_finalize(
    flavor: str,
    raw_qcow2: Path,
    final_qcow2: Path,
    log_dir: Path,
    *,
    finalize_timeout: int,
    smoke_timeout: int,
    ram: int,
    cpus: int,
) -> None:
    cmd = [
        sys.executable,
        "-m",
        "booth.finalize",
        str(raw_qcow2),
        str(final_qcow2),
        "--log-dir",
        str(log_dir),
        "--finalize-timeout",
        str(finalize_timeout),
        "--smoke-timeout",
        str(smoke_timeout),
        "--ram",
        str(ram),
        "--cpus",
        str(cpus),
    ]
    if flavor == "kalpa":
        cmd.append("--expect-flatpaks")
    subprocess.run(cmd, check=True)


def compress_zstd(src: Path) -> Path:
    dst = src.with_name(src.name + ".zst")
    print(f"[build] Compressing {src} -> {dst}")
    subprocess.run(["zstd", "-T0", "-f", "-o", str(dst), str(src)], check=True)
    return dst


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument(
        "--flavor", action="append", choices=FLAVORS, help="Flavor(s) to build"
    )
    group.add_argument("--all", action="store_true", help="Build all 11 flavors")

    parser.add_argument(
        "--output-dir", type=Path, default=Path("build/images"), help="Output directory"
    )
    parser.add_argument(
        "--box", default="tumbleweed", help="KIWI box name (default: tumbleweed)"
    )
    parser.add_argument(
        "--box-memory", default="8G", help="Box VM memory (default: 8G)"
    )
    parser.add_argument(
        "--box-cpus", type=int, default=4, help="Box VM vCPU count (default: 4)"
    )
    parser.add_argument(
        "--container",
        action="store_true",
        help="Use boxbuild --container (Podman, host disk)",
    )
    parser.add_argument(
        "--skip-finalize",
        action="store_true",
        help="Stop after KIWI build (skip headless finalization)",
    )
    parser.add_argument(
        "--finalize-only",
        type=Path,
        help="Skip KIWI build and finalize this existing raw .qcow2",
    )
    parser.add_argument(
        "--compress-zstd",
        action="store_true",
        help="Also produce .qcow2.zst for transfer/CI",
    )
    parser.add_argument(
        "--finalize-timeout", type=int, default=900, help="Pass 1 timeout in seconds"
    )
    parser.add_argument(
        "--smoke-timeout", type=int, default=300, help="Pass 2 timeout in seconds"
    )
    parser.add_argument(
        "--ram", type=int, default=4096, help="Finalize/smoke VM RAM in MiB"
    )
    parser.add_argument("--cpus", type=int, default=4, help="Finalize/smoke VM vCPUs")
    args = parser.parse_args()

    flavors = FLAVORS if args.all else args.flavor
    if args.finalize_only and len(flavors) != 1:
        parser.error("--finalize-only requires exactly one --flavor")

    args.output_dir.mkdir(parents=True, exist_ok=True)

    for flavor in flavors:
        print(f"=== Flavor: {flavor} ===")
        raw_dir = args.output_dir / "raw" / flavor
        final_qcow2 = args.output_dir / f"{flavor}.qcow2"
        log_dir = args.output_dir / f"{flavor}-logs"

        if args.finalize_only:
            raw_qcow2 = args.finalize_only
        else:
            raw_qcow2 = run_boxbuild(
                flavor,
                raw_dir,
                box=args.box,
                box_memory=args.box_memory,
                box_cpus=args.box_cpus,
                container=args.container,
            )

        if args.skip_finalize:
            print(f"[build] Raw image ready: {raw_qcow2}")
            continue

        run_finalize(
            flavor,
            raw_qcow2,
            final_qcow2,
            log_dir,
            finalize_timeout=args.finalize_timeout,
            smoke_timeout=args.smoke_timeout,
            ram=args.ram,
            cpus=args.cpus,
        )

        if args.compress_zstd:
            compress_zstd(final_qcow2)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())

"""Tier 1 tests for distros.toml parsing and strict validation."""

from __future__ import annotations

import shutil
from collections.abc import Callable
from pathlib import Path

import pytest

from booth.cli import resolve_default_config
from booth.config import BoothConfig, ConfigError, load_config


def test_load_valid_config_defaults(booth_config: BoothConfig) -> None:
    assert booth_config.guest.locale == "de_DE.UTF-8"
    assert booth_config.guest.keymap == "de"
    assert booth_config.vm.ram_mb == 4096
    assert booth_config.vm.cpus == 4
    assert booth_config.vm.gl is False
    assert len(booth_config.distros) == 2
    assert booth_config.flavor_display_name("tumbleweed-gnome") == "Tumbleweed GNOME"
    assert booth_config.flavor_display_name("kalpa") == "Kalpa"


def test_load_custom_vm_options(
    write_distros_toml: Callable[[str], Path],
) -> None:
    cfg = load_config(
        write_distros_toml("\n[vm]\nram_mb = 6144\ncpus = 6\ngl = true\n")
    )
    assert cfg.vm.ram_mb == 6144
    assert cfg.vm.cpus == 6
    assert cfg.vm.gl is True


def test_missing_file_fails_fast(
    write_distros_toml: Callable[[str], Path],
    booth_assets: dict[str, Path],
) -> None:
    cfg_path = write_distros_toml("")
    booth_assets["img_gnome"].unlink()
    with pytest.raises(ConfigError, match="file not found"):
        load_config(cfg_path)


def test_duplicate_flavor_id_fails(
    tmp_path: Path,
    booth_assets: dict[str, Path],
) -> None:
    cfg = tmp_path / "distros.toml"
    cfg.write_text(
        f"""
[display]
teaser_image = "{booth_assets["teaser"]}"
[guest]
locale = "en_US.UTF-8"
keymap = "us"

[[distro]]
id = "a"
name = "A"
subtitle = "Sub"
icon = "{booth_assets["icon_tw"]}"
  [[distro.flavor]]
  id = "dup"
  name = "One"
  image = "{booth_assets["img_gnome"]}"
  screenshot = "{booth_assets["shot_gnome"]}"
  bullets = ["b1"]

[[distro]]
id = "b"
name = "B"
subtitle = "Sub"
icon = "{booth_assets["icon_kalpa"]}"
  [[distro.flavor]]
  id = "dup"
  name = "Two"
  image = "{booth_assets["img_kalpa"]}"
  screenshot = "{booth_assets["shot_kalpa"]}"
  bullets = ["b1"]
""",
        encoding="utf-8",
    )
    with pytest.raises(ConfigError, match="duplicate flavor id"):
        load_config(cfg)


@pytest.mark.parametrize(
    "vm_block",
    [
        "\n[vm]\nram_mb = 0\n",
        "\n[vm]\ncpus = -1\n",
        "\n[vm]\nram_mb = true\n",
        '\n[vm]\ngl = "yes"\n',
    ],
)
def test_invalid_vm_options_fail(
    write_distros_toml: Callable[[str], Path], vm_block: str
) -> None:
    cfg_path = write_distros_toml(vm_block)
    with pytest.raises(ConfigError, match=r"vm\."):
        load_config(cfg_path)


def test_repo_distros_toml_resolves_relative_assets(tmp_path: Path) -> None:
    repo_root = Path(__file__).resolve().parent.parent
    cfg_dir = tmp_path / "config"
    cfg_dir.mkdir()
    shutil.copy(repo_root / "assets" / "teaser.png", cfg_dir / "teaser.png")
    shutil.copytree(repo_root / "config" / "icons", cfg_dir / "icons")
    shutil.copytree(repo_root / "config" / "screenshots", cfg_dir / "screenshots")

    img_dir = tmp_path / "images"
    img_dir.mkdir()
    raw = (repo_root / "config" / "distros.toml").read_text(encoding="utf-8")
    raw = raw.replace("/var/lib/booth/images/", f"{img_dir}/")
    cfg_path = cfg_dir / "distros.toml"
    cfg_path.write_text(raw, encoding="utf-8")

    # Missing qcow2 referenced in distros.toml must fail fast.
    with pytest.raises(ConfigError, match="file not found"):
        load_config(cfg_path)

    for line in raw.splitlines():
        if line.strip().startswith("image = "):
            Path(line.split("=", 1)[1].strip().strip('"')).write_bytes(b"qcow2")

    cfg = load_config(cfg_path)
    assert cfg.display.teaser_image == (cfg_dir / "teaser.png").resolve()
    assert set(cfg.flavors_by_id) == {
        "tumbleweed-gnome",
        "leap-kde",
        "leap-xfce",
        "leap-micro",
    }
    assert cfg.flavor_display_name("leap-micro") == "Leap Micro 6.2"


def test_resolve_default_config_prefers_override(tmp_path: Path) -> None:
    override = tmp_path / "etc" / "distros.toml"
    builtin = tmp_path / "share" / "distros.toml"
    builtin.parent.mkdir(parents=True)
    builtin.write_text("builtin", encoding="utf-8")

    assert resolve_default_config(override, builtin) == builtin

    override.parent.mkdir(parents=True)
    override.write_text("override", encoding="utf-8")
    assert resolve_default_config(override, builtin) == override

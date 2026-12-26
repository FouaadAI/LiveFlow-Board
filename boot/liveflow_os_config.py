#!/usr/bin/env python3
"""LiveFlow OS - boot/liveflow_os_config (Phase 6 master-image materializer).

Materializes the Phase 6 generators (setup/pi_image.py) into their target
files when invoked against a mounted image root (default: current image
build dir). Text generation only - this script never flashes anything.

Usage:
    python boot/liveflow_os_config.py --out /path/to/image-root
    python boot/liveflow_os_config.py --print-config   # stdout only

Marker contract (validated by tests): the config contains the Waveshare
DSI overlay + audio dtparams, the units contain WatchdogSec/Restart=always
and the power-button path unit, and the boot script carries the placeholder
whisper/llama cmake flag set.
"""
from __future__ import annotations

import argparse
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

from setup.pi_image import (generate_boot_script,  # noqa: E402
                            generate_config_txt, generate_systemd_units)

UNIT_DIR = "etc/systemd/system"
CONFIG_TARGET = "boot/firmware/config.txt"
BOOT_SCRIPT_TARGET = "opt/liveflow/boot.sh"


def materialize(out_root: pathlib.Path) -> list:
    written = []
    cfg = out_root / CONFIG_TARGET
    cfg.parent.mkdir(parents=True, exist_ok=True)
    cfg.write_text(generate_config_txt(), encoding="utf-8")
    written.append(str(cfg))
    for name, content in generate_systemd_units().items():
        unit = out_root / UNIT_DIR / name
        unit.parent.mkdir(parents=True, exist_ok=True)
        unit.write_text(content, encoding="utf-8")
        written.append(str(unit))
    boot = out_root / BOOT_SCRIPT_TARGET
    boot.parent.mkdir(parents=True, exist_ok=True)
    boot.write_text(generate_boot_script(), encoding="utf-8")
    written.append(str(boot))
    return written


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", type=pathlib.Path, default=None,
                    help="image root to write into (default: print only)")
    ap.add_argument("--print-config", action="store_true",
                    help="print config.txt to stdout and exit")
    args = ap.parse_args()
    if args.print_config:
        print(generate_config_txt())
        return 0
    if args.out is None:
        print("nothing to do: pass --out or --print-config", file=sys.stderr)
        return 2
    for path in materialize(args.out):
        print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

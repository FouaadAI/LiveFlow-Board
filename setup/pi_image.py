"""LiveFlow OS - setup/pi_image.py

Raspberry Pi CM5 OS-integration generators (Phase 6).

Pure text generators - no files are written at import; every function
returns a string (config.txt / systemd units / boot-compile script) that
the master-image build (tools/, deploy/) materializes. Content markers are
validated by tests (tests/test_phase456_ui_updater.py, Phase 6 section)
and every 🟡 placeholder documented in brain/HARDWARE_NOTES.md is flagged
in comments so shippers cross-check before flashing.

Hardware facts (verified, brain/HARDWARE_NOTES.md):
  - Raspberry Pi CM5 Lite 8 GB (BCM2712, Cortex-A76) on Waveshare CM5-NANO-B
  - Waveshare 8-DSI-TOUCH-A, 800x1280, DSI + I2C touch
  - 2x 1 W/8 Ohm speakers + USB/I2S mic; USB-C 27 W

🟡 placeholders to re-verify before shipping (per HARDWARE_NOTES
   Nach-Kauf-Checkliste): mic MEMS module (INMP441 I2S vs USB codec),
   DSI-FPC cable routing, speaker amp chip, BMS/PCM board.
"""

from __future__ import annotations

from typing import Dict

# ---------------------------------------------------------------------------
# 1) /boot/config.txt for the Waveshare 8-DSI-TOUCH-A on CM5
# ---------------------------------------------------------------------------
CONFIG_TXT = """\
# LiveFlow OS - /boot/firmware/config.txt (Raspberry Pi CM5 + Waveshare 8-DSI-TOUCH-A)
# Phase 6 master image target; hardware reference: brain/HARDWARE_NOTES.md
# Display: Waveshare 8inch DSI LCD (C), 800x1280, I2C touch (goodix)

[all]
# --- DSI display + touch (Waveshare 8-DSI-TOUCH-A) -------------------------
# vc4-kms-dsi-waveshare-8inc is the documented Waveshare overlay for the 8"
# DSI panel (firmware >= 2023-05); touch on I2C1 ( pins: SDA1/GP2, SCL1/GP3).
dtoverlay=vc4-kms-dsi-waveshare-8inc
dtoverlay=goodix

# --- audio ------------------------------------------------------------------
# On-board analog + HDMI audio off; speaker output via I2S codec or USB.
dtparam=audio=on
# INMP441 I2S MEMS microphone alternative:
#   I2S mic on gpio 18/19/20/21 (PCM), documented placeholder - verify the
#   shipped MEMS module (USB codec vs I2S INMP441) before flashing.
dtoverlay=googlevoicehat-soundcard
# 🟡 placeholder: real mic pickup TBD (HARDWARE_NOTES Nach-Kauf-Checkliste)

# --- connectivity / boot ----------------------------------------------------
# Bluetooth + WLAN stay ENABLED by default (cloud brain + Pro mode optional);
# offline-first kiosk works with both radios down.
dtparam=bt-wifi=on

# --- CM5-specific ------------------------------------------------------------
dtparam=pciex1
usb_max_current_enable=1
enable_uart=1

[cm5]
dtoverlay=dwc2
"""

# ---------------------------------------------------------------------------
# 2) systemd units (kiosk UI, audio pipeline, core services, power button)
# ---------------------------------------------------------------------------
UI_UNIT = """\
[Unit]
Description=LiveFlow UI kiosk (Phase 4 web-shell on 127.0.0.1:8080)
After=graphical.target liveflow-core.service
Wants=liveflow-core.service

[Service]
Type=simple
User=liveflow
# Kiosk browser placeholder: chromium in cage/kiosk mode binds the local
# WebPanel; swap the binary path when the kiosk runtime is finalized.
ExecStart=/usr/bin/chromium-browser --kiosk --disable-features=Translate \\
  --noerrdialogs --incognito http://127.0.0.1:8080/
Restart=always
RestartSec=5
WatchdogSec=30
NotifyAccess=all
Environment=HOME=/home/liveflow

[Install]
WantedBy=graphical.target
"""

AUDIO_UNIT = """\
[Unit]
Description=LiveFlow audio pipeline (whisper STT + Piper TTS workers)
After=liveflow-core.service sound.target
Wants=liveflow-core.service

[Service]
Type=simple
User=liveflow
ExecStart=/opt/liveflow/venv/bin/python -m liveflow run
Restart=always
RestartSec=5
WatchdogSec=60
NotifyAccess=all
SupplementaryGroups=audio gpio
Environment=HOME=/home/liveflow

[Install]
WantedBy=graphical.target
"""

CORE_UNIT = """\
[Unit]
Description=LiveFlow core (fast router, timers, power, offline state)
After=network.target

[Service]
Type=simple
User=liveflow
ExecStart=/opt/liveflow/venv/bin/python -m liveflow.cli serve-core
Restart=always
RestartSec=3
WatchdogSec=30
NotifyAccess=all
Environment=HOME=/home/liveflow

[Install]
WantedBy=graphical.target
"""

SHUTDOWN_PATH_UNIT = """\
[Unit]
Description=LiveFlow power button reaction (long-press overlay)

[Path]
PathExists=/run/liveflow/power-button-request
# Runtime script writes the request file after the 2s-long-press overlay;
# the unit then runs the ordered shutdown protocol (Phase 5 poweroff plan).

[Install]
WantedBy=multi-user.target
"""

SHUTDOWN_SERVICE_UNIT = """\
[Unit]
Description=LiveFlow ordered shutdown (services -> WAL checkpoint -> sync -> poweroff)
After=liveflow-ui.service liveflow-audio.service liveflow-core.service

[Service]
Type=oneshot
User=liveflow
ExecStart=/opt/liveflow/venv/bin/python -m setup.shutdown_runner poweroff

# the actual stop list comes from setup/shutdown_protocol.poweroff_command()
"""

# ---------------------------------------------------------------------------
# 3) boot compile script for llama.cpp + whisper.cpp + piper (Cortex-A76)
# ---------------------------------------------------------------------------
BOOT_SCRIPT = """\
#!/usr/bin/env bash
# LiveFlow OS - /opt/liveflow/boot.sh (Phase 6 image build)
# 🟡 placeholder command set: confirm real flags before shipping.
# Verified target: Raspberry Pi CM5 (BCM2712, Cortex-A76, 8 GB) on native
# ARM64 bookworm; whisper.cpp + llama.cpp + piper-tts all compiled ARM-native.
set -euo pipefail

WHISPER_DIR=${WHISPER_DIR:-/opt/whisper.cpp}
LLAMA_DIR=${LLAMA_DIR:-/opt/llama.cpp}
PIPER_DIR=${PIPER_DIR:-/opt/piper}

echo "[liveflow-boot] compiling whisper.cpp (no BLAS: native ARM kernels)"
cmake -S "${WHISPER_DIR}" -B "${WHISPER_DIR}/build" \\
  -DWHISPER_NO_BLAS=ON \\
  -DGGML_NATIVE=ON \\
  -DGGML_NATIVE_DEFAULT=ON \\
  -DGGML_BACKEND_DL=OFF
cmake --build "${WHISPER_DIR}/build" --config Release -j4

echo "[liveflow-boot] compiling llama.cpp (Q4_K_M target, 3 threads)"
cmake -S "${LLAMA_DIR}" -B "${LLAMA_DIR}/build" \\
  -DGGML_NATIVE=ON \\
  -DGGML_LLAMAFILE=OFF \\
  -DLLAMA_NATIVE=ON \\
  -DLLAMA_BUILD_SERVER=ON
cmake --build "${LLAMA_DIR}/build" --config Release -j4
# runtime contract (workflow Phase 2): --ctx-size 2048 --threads 3 Q4_K_M

echo "[liveflow-boot] piper phonemizer (onnxruntime arm64 wheels already vendored)"
python3 -m pip install --no-index --find-links /opt/liveflow/wheels piper-tts

echo "[liveflow-boot] done"
"""


def generate_config_txt() -> str:
    """Return the /boot/firmware/config.txt contents (text generation only)."""
    return CONFIG_TXT


def generate_systemd_units() -> Dict[str, str]:
    """Systemd unit map (unit name -> file content).

    Includes the three core services with Restart=always + WatchdogSec,
    plus liveflow-shutdown.path + its oneshot service (power button path).
    """
    return {
        "liveflow-ui.service": UI_UNIT,
        "liveflow-audio.service": AUDIO_UNIT,
        "liveflow-core.service": CORE_UNIT,
        "liveflow-shutdown.path": SHUTDOWN_PATH_UNIT,
        "liveflow-shutdown.service": SHUTDOWN_SERVICE_UNIT,
    }


def generate_boot_script() -> str:
    """Return the boot.sh compile script (llama.cpp + whisper.cpp + piper)."""
    return BOOT_SCRIPT


__all__ = ["generate_boot_script", "generate_config_txt",
           "generate_systemd_units"]

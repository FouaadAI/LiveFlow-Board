#!/usr/bin/env bash
# LiveFlow Board — Phase-2 Setup auf Raspberry Pi 5 (Raspberry Pi OS 64-bit)
# Installiert Systempakete, baut whisper.cpp, lädt Modelle und Stimme, richtet venv ein.
set -euo pipefail

WHISPER_DIR="${WHISPER_DIR:-/opt/whisper.cpp}"
VOICE_DIR="${HOME}/.liveflow/voices"
PYTHON="${PYTHON:-python3}"

echo "== 1/6 Systempakete =="
sudo apt update
sudo apt install -y build-essential git cmake libopenblas-dev \
  python3-dev python3-venv python3-pip portaudio19-dev libasound2-dev \
  alsa-utils curl

echo "== 2/6 whisper.cpp bauen (OpenBLAS + NEON) =="
if [ ! -d "$WHISPER_DIR" ]; then
  sudo git clone --depth 1 https://github.com/ggml-org/whisper.cpp "$WHISPER_DIR" \
    || (sudo mkdir -p "$(dirname "$WHISPER_DIR")" && sudo chown "$USER" "$(dirname "$WHISPER_DIR")" \
        && git clone --depth 1 https://github.com/ggml-org/whisper.cpp "$WHISPER_DIR")
fi
cd "$WHISPER_DIR"
cmake -B build -DGGML_OPENBLAS=ON -DGGML_NATIVE=ON
cmake --build build --config Release -j4
# Binary: build/bin/whisper-cli (neuere Builds) oder build/bin/main

echo "== 3/6 Whisper-Modell (ggml-base.bin, 74 MB, gute deutsche Qualität) =="
mkdir -p "$WHISPER_DIR/models"
curl -L -o "$WHISPER_DIR/models/ggml-base.bin" \
  "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin"

echo "== 4/6 Piper + deutsche Stimme =="
sudo "$PYTHON" -m pip install --break-system-packages piper-tts onnxruntime 2>/dev/null \
  || "$PYTHON" -m pip install --user piper-tts onnxruntime
mkdir -p "$VOICE_DIR"
curl -L "https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0/de/de_DE/thorsten/medium/de_DE-thorsten-medium.onnx.gz" \
  -o - | gunzip > "$VOICE_DIR/de_DE-thorsten-medium.onnx"
curl -L -o "$VOICE_DIR/de_DE-thorsten-medium.onnx.json" \
  "https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0/de/de_DE/thorsten/medium/de_DE-thorsten-medium.onnx.json"

echo "== 5/6 liveflow installieren =="
cd "$(dirname "$0")/.."
sudo "$PYTHON" -m pip install --break-system-packages -e ".[pi]" 2>/dev/null \
  || sudo "$PYTHON" -m pip install --break-system-packages -e .

echo "== 6/6 Doctor =="
liveflow doctor || echo "Hinweise oben beheben und erneut 'liveflow doctor' ausführen."
echo "Fertig. Test:  liveflow transcribe test.wav   |   liveflow say 'Hallo Welt'"

# Deployment — LiveFlow Board (Phase 2: Lokale Sprach-Pipeline)

## Ziel-Plattform
Raspberry Pi 5, Raspberry Pi OS 64-bit, Waveshare USB-Audio-Codec, 7–8″ IPS-Display.
Alles läuft **offline** (STT + TTS lokal). Nur Phase 3 (OpenRouter) braucht Internet.

## Schnellstart auf dem Pi

```bash
bash deploy/install.sh          # apt, whisper.cpp, Modelle, Piper, Stimme
liveflow doctor                 # Systemprüfung
liveflow devices                # Audio-Geräte listen
liveflow say "Hallo Welt"       # TTS-Test über Lautsprecher
liveflow transcribe test.wav    # STT-Test (16 kHz mono WAV)
liveflow run                    # Hauptschleife
```

## Manuell (Wenn install.sh scheitert)

### 1. Systempakete
```bash
sudo apt update
sudo apt install -y build-essential git cmake libopenblas-dev \
  python3-dev python3-venv python3-pip portaudio19-dev libasound2-dev \
  alsa-utils curl
```

### 2. whisper.cpp
```bash
sudo git clone --depth 1 https://github.com/ggml-org/whisper.cpp /opt/whisper.cpp
cd /opt/whisper.cpp
cmake -B build -DGGML_OPENBLAS=ON -DGGML_NATIVE=ON
cmake --build build --config Release -j4
curl -L -o models/ggml-base.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin
```
Fallback bei Latenzproblemen: `ggml-tiny.bin` (39 MB, schnell, schlechtere Qualität).

### 3. Piper + Stimme
```bash
pip3 install piper-tts onnxruntime
mkdir -p ~/.liveflow/voices
curl -L "https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0/de/de_DE/thorsten/medium/de_DE-thorsten-medium.onnx.gz" -o - | gunzip > ~/.liveflow/voices/de_DE-thorsten-medium.onnx
curl -L -o ~/.liveflow/voices/de_DE-thorsten-medium.onnx.json \
  "https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0/de/de_DE/thorsten/medium/de_DE-thorsten-medium.onnx.json"
```

### 4. liveflow
```bash
cd ~/LiveFlow-Board
pip3 install -e ".[pi]"
```

## Systemd (Autostart — wird in Phase 5 finalisiert)

```bash
sudo cp deploy/liveflow.service /etc/systemd/system/liveflow.service
sudo systemctl daemon-reload
sudo systemctl enable --now liveflow
journalctl -u liveflow -f
```

## Konfiguration (ENV-Variablen)

| Variable | Default | Bedeutung |
|---|---|---|
| `LIVEFLOW_WAKE_MODE` | `always` | `always` = Wake-Wort nötig, `button` = GPIO-Taster |
| `LIVEFLOW_WAKE_PHRASE` | `hey liveflow` | Trigger-Phrase (fuzzy). |
| `LIVEFLOW_VAD_THRESHOLD` | 450 | RMS-Energie-Schwelle (int16). An Raum angepasst tunen! |
| `LIVEFLOW_WHISPER_BIN` | `/opt/whisper.cpp/build/bin/whisper-cli` | Binärpfad |
| `LIVEFLOW_WHISPER_MODEL` | `/opt/whisper.cpp/models/ggml-base.bin` | Modellpfad |
| `LIVEFLOW_PIPER_BIN` | `piper` | Piper-Binär |
| `LIVEFLOW_PIPER_VOICE` | `~/.liveflow/voices/de_DE-thorsten-medium.onnx` | Stimme |
| `LIVEFLOW_SPEAKER_DEVICE` | (leer = ALSA default) | z. B. `hw:CARD=Codec` |
| `LIVEFLOW_OPENROUTER_API_KEY` | (leer) | Nur Phase 3 benötigt. Nie ins Repo! |

## Fehlersuche

| Problem | Lösung |
|---|---|
| Kein Mikrofon erkannt | `arecord -l` prüfen; USB-Codec stecken; `arecord -D hw:1,0 -f S16_LE -r 16000 test.wav` |
| Piper stumm | `aplay -l` prüfen; `LIVEFLOW_SPEAKER_DEVICE=hw:CARD=Codec` setzen |
| Whisper langsam | `ggml-tiny.bin` benutzen; `-t 4` Threads bestätigen |
| Wake-Wort falsch erkannt | `LIVEFLOW_PIPER_VOICE` prüfen? Nein: `LIVEFLOW_WAKE_PHRASE` kürzen; alternativ `LIVEFLOW_WAKE_MODE=button` |

## Latenz-Budget (LUMO-Referenz)

| Schritt | Zeit |
|---|---|
| VAD-Stille-Tail | 450 ms |
| Whisper base (4 Thread, 2–4 s Audio) | 0,7–1,8 s |
| Piper Synthese | 0,3–0,8 s |
| aplay-Playback ab Start | ~0,2 s |
| **Gesamt** | **≈ 2–4 s** |

## Phase 2 → Phase 3-Übergang

Dispatch-Schnittstelle: `liveflow.intents.IntentRegistry.dispatch(text)`.
Phase 3 registriert `OpenRouterBrain` als Fallback-Intent; Phase 4 Wetter/Nachrichten als Priorität-10-Intents. Voice-Kern bleibt unverändert.

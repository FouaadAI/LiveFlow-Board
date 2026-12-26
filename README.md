# LiveFlow Board — Python-Sprach-Pipeline (Phase 2)

Sprachgesteuerter KI-Desktop auf Raspberry Pi 5: lokale STT/TTS (Whisper.cpp + Piper),
OpenRouter GLM 5.3 Flash als Cloud-Gehirn (Pro-Modus).

> Modelle, Datenbanken, `venv` und Rohdaten liegen als Release-Assets bereit –
> siehe [`ASSETS.md`](ASSETS.md) bzw. das [Release `assets-v1`](https://github.com/FouaadAI/LiveFlow-Board/releases/tag/assets-v1).

## Schnellstart (Entwickler)

```bash
pip install -e ".[dev]"
pytest                              # 75 Tests, 80%+ Coverage
python -m liveflow doctor           # System-Checks
python -m liveflow --help
```

## Struktur

```
liveflow/
├── config.py            # Settings (env: LIVEFLOW_*), Validierung
├── audio_io.py          # arecord-Mikrofon-Worker + aplay
├── vad.py               # RMS-VAD State Machine
├── wake_word.py         # "hey liveflow" fuzzy wake + GPIO-Button
├── stt_whisper.py       # whisper.cpp subprocess
├── tts_piper.py         # piper | aplay subprocess chain
├── intents.py           # dispatch-Seam für Phase 3/4
├── brain_openrouter.py  # OpenRouter GLM 5.3 Flash (Phase 3)
├── orchestrator.py      # Pipeline: capture → VAD → STT → wake → intents → TTS
└── cli.py               # run | transcribe | say | devices | doctor | chat
```

Siehe `deploy/DEPLOYMENT.md` für die Pi-Installation und `Projekt Plan.md` für die Roadmap.

## Design/Gehäuse v6 „Slim" (Design-Freeze, druckreif)

| Datei | Inhalt |
|---|---|
| `enclosure/liveflow-v6.FCStd` | FreeCAD-Hauptmodell (Shell + FrontFrame + 15 Bauteil-Referenzen, Kollisionen 0) |
| `enclosure/liveflow-tablet-v6-shell.stl/.3mf/.step` | Rückwand+Spine, 221×224×14,2 mm — **druckreif** |
| `enclosure/liveflow-tablet-v6-front.stl/.3mf/.step` | FrontFrame mit Display-Öffnung, Sound-Slots, Mik-Loch — **druckreif** |
| `PARAMETER_UEBERSICHT_v6.md` | Vollständiges Datenblatt, verifizierte Maße (🍀STEP/DWG · 🟡Platzhalter · 🧮berechnet) |
| `DRUCKANLEITUNG_v6_SLIM.md` | Druckprofil (ASA, 0,16/0,2 mm, kein Support) + Montage-Checkliste + BOM |
| `brain/README.md` | Copilot-Brain-Index (pflicht-Einstieg bei jeder Session; Dateien ≤200 Zeilen) |
| `SAVEPOINT_2026-12-05_v6_FINAL.md` | Wiederaufnahme-Anchor: Modellzustand, Korrektur-Historie, offene Punkte |
| `enclosure/views/*.png` | Ansichten + 4 Beweisbilder der Design-Freeze-Audits |

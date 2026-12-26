# Große Dateien & Release-Assets

Der Git-Baum enthält den Quellcode, die Dokumentation, Tests, das Gehäuse und die UI-Assets.
Alle großen bzw. lokalen Dateien (Modelle, Datenbanken, Rohdaten, `venv`, Binaries) liegen
als Assets im GitHub-Release:

**https://github.com/FouaadAI/LiveFlow-Board/releases/tag/assets-v1**

| Asset | Inhalt |
|---|---|
| `liveflow-models-llm.tar.part-aa` + `.part-ab` | `models/llm/` – Gemma-4-E2B-it Q4_K_M GGUF (2,96 GB) |
| `liveflow-models-piper.tar.part-aa` + `.part-ab` | `models/piper/` – Piper-TTS-Stimmen (2,38 GB) |
| `liveflow-models-whisper.tar` | `models/whisper/` – ggml-small + ggml-base (606 MB) |
| `liveflow-models-SHA256SUMS.txt` | Original-Prüfsummen aus `models/SHA256SUMS` |
| `liveflow-storage.tar` | `storage/` – liveflow.db, recipes.db, kids_learn.db, sacred_islam.db (308 MB) |
| `liveflow-tools-raw.tar.gz` | `tools/_raw/` – Rohdatensätze für die DB-Build-Skripte (95 MB) |
| `liveflow-tools-llama-bin.tar.gz` | `tools/llama/bin/` – llama.cpp DLLs/Binaries (21 MB) |
| `liveflow-venv-printable.tar.gz` | `.venv-printable/` – Python-Umgebung (52 MB) |
| `liveflow-misc-dev-artifacts.tar.gz` | `.coverage`, `skill_usage.db`, `.pytest_cache`, `tools/_preflash`, Playwright-`node_modules`, `.FCBak` |
| `liveflow-SHA256SUMS.txt` | SHA-256-Prüfsummen aller Release-Assets |

## Wiederherstellen

1. Alle Assets aus dem Release in einen leeren Ordner herunterladen.
2. Gesplittete Archive zusammensetzen:

   ```bash
   cat liveflow-models-llm.tar.part-*   > liveflow-models-llm.tar
   cat liveflow-models-piper.tar.part-* > liveflow-models-piper.tar
   ```

   Windows (cmd):

   ```bat
   copy /b liveflow-models-llm.tar.part-aa+liveflow-models-llm.tar.part-ab liveflow-models-llm.tar
   copy /b liveflow-models-piper.tar.part-aa+liveflow-models-piper.tar.part-ab liveflow-models-piper.tar
   ```

3. Im Repo-Wurzelverzeichnis entpacken:

   ```bash
   tar -xf  liveflow-models-llm.tar
   tar -xf  liveflow-models-piper.tar
   tar -xf  liveflow-models-whisper.tar
   tar -xf  liveflow-storage.tar
   tar -xzf liveflow-tools-raw.tar.gz
   tar -xzf liveflow-tools-llama-bin.tar.gz
   tar -xzf liveflow-venv-printable.tar.gz
   tar -xzf liveflow-misc-dev-artifacts.tar.gz
   ```

4. Optional prüfen: `sha256sum -c liveflow-SHA256SUMS.txt`

Die großen Dateien bleiben per `.gitignore` aus dem Git-Baum heraus, damit das Repo unter
dem GitHub-Größenlimit bleibt.

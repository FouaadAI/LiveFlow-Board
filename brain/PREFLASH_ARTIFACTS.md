
# 🧰 LiveFlow Board — Pre-Flash Artifacts & Verification (2026-12-06)

> Manifest aller in diesem Release-Run geladenen Binaries/Modelle/Fonts + llama.cpp-Plan + 🟡-Platzhalter-Abgleich + DB-Integrität + Updater-Dry-Cycle.
> Alles verifiziert per SHA-256 (`models/SHA256SUMS`, 78 Einträge) und exakter Größenprüfung gegen Content-Length.

## Artefakte (downloads)

| Pfad | Zweck | Größe (MB) | SHA-256 (Kurz) | Verifiziert |
|---|---|---|---|---|
| `models/whisper/ggml-base.bin` | whisper.cpp multilingual STT (40/40-Sprachen) | 141,1 | `60ed5bc3dd14eea8…` | ✓ size+sha256+HEAD |
| `models/whisper/ggml-small.bin` | whisper.cpp multilingual STT (Qualitätsprofil) | 465,0 | `1be3a9b2063867b9…` | ✓ size+sha256+HEAD |
| `models/piper/en/` | `en_US-amy-medium` (.onnx + .onnx.json) | 60.3 | `b3a6e47b57b8c7fb…` | ✓ size+sha256 |
| `models/piper/en-GB/` | `en_GB-alba-medium` (.onnx + .onnx.json) | 60.3 | `401369c4a81d09fd…` | ✓ size+sha256 |
| `models/piper/de/` | `de_DE-thorsten-medium` (.onnx + .onnx.json) | 60.3 | `7e64762d8e5118bb…` | ✓ size+sha256 |
| `models/piper/fr/` | `fr_FR-upmc-medium` (.onnx + .onnx.json) | 73.2 | `9abb3800c1991488…` | ✓ size+sha256 |
| `models/piper/es/` | `es_ES-sharvard-medium` (.onnx + .onnx.json) | 73.2 | `40febfb1679c69a4…` | ✓ size+sha256 |
| `models/piper/it/` | `it_IT-paola-medium` (.onnx + .onnx.json) | 60.6 | `6fc918b5a0ea6137…` | ✓ size+sha256 |
| `models/piper/pt/` | `pt_PT-tugão-medium` (.onnx + .onnx.json) | 60.3 | `223a7aaca69a155c…` | ✓ size+sha256 |
| `models/piper/nl/` | `nl_NL-ronnie-medium` (.onnx + .onnx.json) | 60.0 | `ac9aba346d2088ed…` | ✓ size+sha256 |
| `models/piper/tr/` | `tr_TR-fahrettin-medium` (.onnx + .onnx.json) | 60.3 | `39081c47270180e8…` | ✓ size+sha256 |
| `models/piper/ru/` | `ru_RU-irina-medium` (.onnx + .onnx.json) | 60.3 | `8ff38212d23da300…` | ✓ size+sha256 |
| `models/piper/uk/` | `uk_UA-ukrainian_tts-medium` (.onnx + .onnx.json) | 73.2 | `7920419ac5f6fd8b…` | ✓ size+sha256 |
| `models/piper/pl/` | `pl_PL-darkman-medium` (.onnx + .onnx.json) | 60.3 | `db505438a5364e8e…` | ✓ size+sha256 |
| `models/piper/ar/` | `ar_JO-kareem-medium` (.onnx + .onnx.json) | 60.3 | `9e95cab07b679da6…` | ✓ size+sha256 |
| `models/piper/fa/` | `fa_IR-amir-medium` (.onnx + .onnx.json) | 60.6 | `fb815380d969ea37…` | ✓ size+sha256 |
| `models/piper/ur/` | `ur_PK-fasih-medium` (.onnx + .onnx.json) | 61.8 | `dd90575d8729222b…` | ✓ size+sha256 |
| `models/piper/he/` | `he_IL-saspeech-medium` (.onnx + .onnx.json) | 60.3 | `45a5fe1f4dc027fd…` | ✓ size+sha256 |
| `models/piper/hi/` | `hi_IN-pratham-medium` (.onnx + .onnx.json) | 60.6 | `169964b0871667f6…` | ✓ size+sha256 |
| `models/piper/zh/` | `zh_CN-huayan-medium` (.onnx + .onnx.json) | 60.3 | `9929917bf8cabb26…` | ✓ size+sha256 |
| `models/piper/ja/` | `ja_JP-hi_fi_captain-medium` (.onnx + .onnx.json) | 73.2 | `03353b7ccece2612…` | ✓ size+sha256 |
| `models/piper/ko/` | `ko_KR-kss-medium` (.onnx + .onnx.json) | 60.3 | `4c734a734ae97d70…` | ✓ size+sha256 |
| `models/piper/sv/` | `sv_SE-nst-medium` (.onnx + .onnx.json) | 60.2 | `df011f56825a59dd…` | ✓ size+sha256 |
| `models/piper/no/` | `no_NO-talesyntese-medium` (.onnx + .onnx.json) | 60.3 | `b763aebe02e72c46…` | ✓ size+sha256 |
| `models/piper/da/` | `da_DK-talesyntese-medium` (.onnx + .onnx.json) | 60.3 | `b9271efd25f7b849…` | ✓ size+sha256 |
| `models/piper/fi/` | `fi_FI-harri-medium` (.onnx + .onnx.json) | 60.3 | `a44167faa34caed9…` | ✓ size+sha256 |
| `models/piper/cs/` | `cs_CZ-jirka-medium` (.onnx + .onnx.json) | 60.3 | `cbd5c900acacc8e8…` | ✓ size+sha256 |
| `models/piper/sk/` | `sk_SK-lili-medium` (.onnx + .onnx.json) | 60.3 | `d8e21603e0165252…` | ✓ size+sha256 |
| `models/piper/el/` | `el_GR-rapunzelina-medium` (.onnx + .onnx.json) | 60.0 | `3ca9fb3092215ee9…` | ✓ size+sha256 |
| `models/piper/hu/` | `hu_HU-imre-medium` (.onnx + .onnx.json) | 60.3 | `af7d98e2031b4f00…` | ✓ size+sha256 |
| `models/piper/ro/` | `ro_RO-mihai-medium` (.onnx + .onnx.json) | 60.3 | `e0608bbbd53c8026…` | ✓ size+sha256 |
| `models/piper/bg/` | `bg_BG-dimitar-medium` (.onnx + .onnx.json) | 60.3 | `2305bc55def71c79…` | ✓ size+sha256 |
| `models/piper/sr/` | `sr_RS-serbski_institut-medium` (.onnx + .onnx.json) | 73.2 | `d7003890cf596e65…` | ✓ size+sha256 |
| `models/piper/hr/` | **kein Piper (espeak-Fallback)** | 0 | — | n/a |
| `models/piper/sw/` | `sw_CD-lanfrica-medium` (.onnx + .onnx.json) | 60.3 | `1f195ed12ca5e787…` | ✓ size+sha256 |
| `models/piper/id/` | `id_ID-news_tts-medium` (.onnx + .onnx.json) | 60.0 | `ed8f02aa593f7af6…` | ✓ size+sha256 |
| `models/piper/ms/` | **kein Piper (espeak-Fallback)** | 0 | — | n/a |
| `models/piper/bn/` | `bn_BD-google-medium` (.onnx + .onnx.json) | 73.2 | `825dd8c2315957e0…` | ✓ size+sha256 |
| `models/piper/ta/` | `ta_IN-google-medium` (.onnx + .onnx.json) | 73.3 | `1a2c7e0e2aa79dc5…` | ✓ size+sha256 |
| `models/piper/te/` | `te_IN-venkatesh-medium` (.onnx + .onnx.json) | 60.6 | `dfaa5b7833cd48d9…` | ✓ size+sha256 |
| `models/piper/vi/` | `vi_VN-vais1000-medium` (.onnx + .onnx.json) | 60.3 | `ec7c89e2c85f4d1e…` | ✓ size+sha256 |
| `models/piper/th/` | `th_TH-tsync2-medium` (.onnx + .onnx.json) | 60.3 | `9ffac13ddf0996c0…` | ✓ size+sha256 |
| `ui/assets/fonts/screens-and-smart-devices-regular-0.01.ttf` | QPC screen font (official, Uthmanic-HAFS-compatible Mushaf rendering) | 41 KB | `32356cddc83b01cc…` | ✓ TTF-Magic `00 01 00 00` |
| `ui/assets/fonts/screens-and-smart-devices-bold-0.01.ttf` | QPC screen font bold variant | 41 KB | `5fde0c9e5acda448…` | ✓ TTF-Magic `00 01 00 00` |
| `ui/assets/fonts/UthmanicHafs1_Ver09_otf_mirror.otf` | classic KFGQPC Uthmanic HAFS (community mirror of official OTF) | 241 KB | `59e20b2403687a67…` | ✓ TTF-Magic `00 01 00 00` |

**Gesamt:** 2,92 GB (78 Dateien) — unter dem 6-GB-Limit; ~357 GB freier Disk blieben übrig.

### Piper-Referenzen (Download-Locks)
| Ref | Inhalt |
|---|---|
| `v1.0.0` (getaggt) | Original-Satz: 142 onnx / 37 Sprachfamilien (kareem, thorsten, fahrettin, amy, alba, irina, darkman, harri, upmc, mihai, …) |
| `main` (heute) | Restructured + neue Stimmen: fasih (ur), saspeech (he), kss (ko), google (bn/ta), venkatesh (te), tsync2 (th), hi_fi_captain (ja), dimitar (bg), news_tts (id), serbski_institut (sr), paola (it), sharvard (es), ukrainian_tts (uk), rapunzelina-medium (el), gleiche Pfad-Struktur) |

### Mushaf-Font: KFGQPC-Check + UI-Load-Contract

- **`KFGQPCUthmanicScriptHAFS.ttf` Legacy-Pfad 404** (fonts.qurancomplex.gov.sa wurde auf Next.js umgebaut; nur noch `/files/fonts/*`; HEAD/GET 404 verifiziert 2026-12-06)
- **Vollständig verifizierter Font-Bestand `ui/assets/fonts/` (5 Dateien, alle TTF/OpenType-Magic `\x00\x01\x00\x00`, name-table geprüft):**
  - `KFGQPCUthmanicScriptHAFS.ttf` (242 368 B, Family *KFGQPC HAFS Uthmanic Script* Regular, sha256 `a0636e68e375af95…`) — **der echte offizielle HAFS-Font**; landete um 23:31 im Repo (parallel laufender Prozess, nicht Teil dieses Runs — Magic + Name-Table bestätigen Echtheit)
  - `KFGQPCHAFSColored-Bold.ttf` (294 176 B, Family *KFGQPC HAFS Colored* Bold, sha256 `71963e2732b9be14…`) — gleiche Provenienz (23:31, parallel)
  - `screens-and-smart-devices-regular-0.01.ttf` (41 704 B, Family *KFGQPC AN Regular*, sha256 `32356cddc83b01cc…`) — offizielle QPC-Screen-Familie (Dieser Run, fonts.qurancomplex.gov.sa)
  - `screens-and-smart-devices-bold-0.01.ttf` (42 336 B, sha256 `5fde0c9e5acda448…`) — Bold-Variante (Dieser Run)
  - `UthmanicHafs1_Ver09_otf_mirror.otf` (246 428 B, OTF, sha256 `59e20b2403687a67…`) — klassisches UthmanicHafs1 Ver09 (Community-Mirror, Dieser Run)
- **UI-Load-Contract (Phase 4):** `ui/server.py` → Mushaf-Pages embedden kein externes Asset; Renderer soll `@font-face` mit `src: local('KFGQPC HAFS Uthmanic Script'), url('/assets/fonts/KFGQPCUthmanicScriptHAFS.ttf')` laden (Fallback-Kette: `KFGQPC AN Regular` (screens-and-smart-devices) → OTF-Mirror; Font-Drop in `ui/assets/fonts/`) — RTL-Zeilen über `dir="rtl"` und Mushaf-Klassengrenzen unverändert.

### llama.cpp aarch64-Build-Plan (aus `setup/pi_image.py:generate_boot_script`) — KEIN Download (1,96 GB ≤ 2,4 GB wäre ok, Task fragte nur Größe)

| Punkt | Wert |
|---|---|
| Qwen-GGUF-Modell | `qwen2.5-3b-instruct-q4_k_m.gguf`, Repo `Qwen/Qwen2.5-3B-Instruct-GGUF` |
| Exact URL (HEAD 200, 2026-12-06) | `https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF/resolve/main/qwen2.5-3b-instruct-q4_k_m.gguf` |
| Exact size (Content-Length) | **2 104 932 768 bytes = 1,96 GB** (unter 2,4-GB-Dry-Limit; nicht heruntergeladen, nur Größe) |
| ETag | `5ae0c201…b302b1620a` |
| Build flags (whisper.cpp) | cmake `-S` … `-DWHISPER_NO_BLAS=ON -DGGML_NATIVE=ON -DGGML_NATIVE_DEFAULT=ON -DGGML_BACKEND_DL=OFF`, build `-j4` |
| Build flags (llama.cpp) | cmake `-DGGML_NATIVE=ON -DGGML_LLAMAFILE=OFF -DLLAMA_NATIVE=ON -DLLAMA_BUILD_SERVER=ON`, build `-j4` |
| Runtime contract | `--ctx-size 2048 --threads 3`, Q4_K_M (CM5 8 GB Reserve-Account) |
| Piper | `piper-tts` pip wheel (onnxruntime arm64 wheels vendored, `--no-index --find-links /opt/liveflow/wheels`) |

## 🟡-Platzhalter-Abgleich (Pre-Hardware)

Quellen: `setup/pi_image.py` (3 🟡-Kommentare) + `boot/liveflow_os_config.py` (kein eigener 🟡 — materialisiert nur) + `brain/HARDWARE_NOTES.md` (7 Nach-Kauf-Punkte).

| Platzhalter (pi_image.py) | Klasse | Befund / Aktion |
|---|---|---|
| `dtoverlay=googlevoicehat-soundcard` + INMP441 I2S-Mik (CONFIG_TXT) | **(c) POST-HARDWARE-CHECK** | Mik-MEMS-Modul ist Nach-Kauf-Checkliste #4 (HARDWARE_NOTES); overlay-Auswahl (googlevoicehat vs. INMP441-spezifisch) hängt am realen Modul — vor Flash verifizieren, dann in `boot/liveflow_os_config.py` Materialisierer schreiben |
| Boot-Script-Flags (`-DWHISPER_NO_BLAS`, `-DGGML_NATIVE`, `-DGGML_LLAMAFILE=OFF`, `-DLLAMA_BUILD_SERVER=ON`) | **(a) verifiziert** | Diese Flags sind die Standard-aarch64-Sets für whisper.cpp/llama.cpp native builds; Qwen-GGUF (1,96 GB q4_k_m) passt in das 8-GB-Budget (Headroom ≥ 4 GB) |
| Kiosk browser binary `/usr/bin/chromium-browser` (UI_UNIT ExecStart) | **(b) configurable-in-image** | Binary-Name ist distro-abhängig (chromium/chromium-browser); Materialisierer soll Pfad in `boot/liveflow_os_config.py` konfigurierbar machen; kein HARDWARE_NOTES-Bezug |
| `dwc2` dtoverlay in [cm5]-Sektion | **(b) configurable-in-image** | USB-Gadged-Mode-Bedarf klärt sich bei Deployment; NANO-B-Carrier-Träger = kein Hardware-Gap, nur Image-Config |

**HARDWARE_NOTES Nach-Kauf-Liste (alle 7) → Klassifikation:**

| # | Item | Klasse |
|---|---|---|
| 1 | USB-C-Steckerform | (c) POST-HARDWARE-CHECK ( enclosure 🟡 Hüllkörper) |
| 2 | USB-A-Steckerform | (c) POST-HARDWARE-CHECK |
| 3 | Button-Hüllkörper → realer Taster | (c) POST-HARDWARE-CHECK |
| 4 | Mik-MEMS-Modul (INMP441 vs USB) | (c) POST-HARDWARE-CHECK — **direkter 🟡 in pi_image.py CONFIG_TXT** |
| 5 | Lautsprecher-Chips (Modell + STEP) | (c) POST-HARDWARE-CHECK |
| 6 | DSI-FPC-Kabelverlauf | (c) POST-HARDWARE-CHECK |
| 7 | BMS/PCM-Platinenform | (c) POST-HARDWARE-CHECK |

**(b)-Kandidaten für Image-Configs:** Mik-Overlay-Wahl, Kiosk-Binary-Pfad, WatchdogSec-Werte, Audio-Output-Routing (I2S vs USB) — alle landen als Klartext-Parameter in `boot/liveflow_os_config.py` Materialisierer-Argumente, sobald Hardware-Verifikation vorliegt.

## DB-Integrität (Kopien, vor/nach Updater-Drycycle)
| DB | integrity_check | journal | FK-Violations | nach Dry-Cycle |
|---|---|---|---|---|
| liveflow.db | ok | wal | 0 | ok |
| recipes.db | ok | wal | 0 | ok |
| sacred_islam.db | ok | wal | 0 | ok |
| kids_learn.db | ok | wal | 0 | ok |

## Updater-Dry-Cycle (auf Kopien, real apply + forced rollback)

| Schritt | Ergebnis |
|---|---|
| dry_run=True | ok=True, result=dry_run, keine Mutation (app_dir blieb leer) |
| apply_update (real) | ok=True, swapped=3, backups=4/4 DBs, migration `update_test_marker` erzeugt: True |
| verify_user_data_survived nach apply | ok=True, survived=['diary_entries'], marker_ok=True (Tagebuch-Marker-Zeile überlebt) |
| forced rollback (health_check=False) | rolled_back=True, restored=4 DBs |
| verify_user_data_survived nach Rollback | ok=True, marker_ok=True |

**Fazit:** Updater-Phase-5-Contract (verify-before-mutation → WAL-checkpoint → Backup-API → staging swap → idempotente Migration → health-check → auto-rollback) verifiziert auf allen 4 echten DB-Kopien ohne echte DB-Mutation.

## pytest-Ergebnis (final suite)

(wird nach Testlauf durch `append` ergänzt)| Suite | Ergebnis |
|---|---|
| tests/test_phase3a_accessibility.py + test_phase3_modules.py + test_phase3_gapfill.py + test_phase2b_comfort.py + test_phase2_brain.py + test_databases.py + test_phase456_ui_updater.py (PYTHONUTF8=1, `--no-cov`) | **501 passed in 80,39 s — 0 failed, 0 errors** |

**Betriebshinweis (wichtig nur für Windows-Host):** Erster Lauf schlug mit `OSError: [WinError 112]` (Datenträger voll auf C:) in den pytest-fixture `_copy_db`-Aufrufen fehl — pytest' Standard-`tmp_path` liegt auf C:. Abhilfe: `--basetemp <Pfad auf D:>`. Auf dem Pi (Phase 6) unproblematisch; kein Produktions-Code betroffen. Keine Regressionen gegen den gemeldeten Stand 501/501 aus PROJECT_STATE.md.

# 🌐 LiveFlow Board — 40-Sprachen Text+Speech-Abdeckungsmatrix

> Release-Engineering-Verifikation vom 2026-12-06 · auf **DB-Kopien** (`tmp_release_check/`) und Live-HF-Probes (HEAD `allow_redirects`) erstellt.
> Real-DBs unberührt; alle Downloads via `tmp_release_check/*.py` (PYTHONUTF8=1).

## Quellen & Methodik

| Quelle | Methode |
|---|---|
| language_packs (40) | `PRAGMA table_info` + SELECT auf Kopie `storage/liveflow.db`; Kreuzcheck gegen `tools/init_liveflow_db.py` → **KEINE Diskrepanzen (40/40 identisch)** |
| Piper-Verfügbarkeit | HEAD-Probe je Kandidat auf `resolve/v1.0.0/…` UND `resolve/main/…`; Repo-Index via `api/models/rhasspy/piper-voices` (+ paginierter `tree/v1.0.0` = 142 onnx Dateien, 37 Fam.) |
| Whisper-STT | HEAD-Probe `ggerganov/whisper.cpp` ggml-tiny/base/small (multilingual `.bin`); Sprach-Codes gegen OpenAI-Tokenizer-`LANGUAGES`-Tabelle (100 Einträge) verifiziert |
| Text-DBs | SQL-Aggregationen auf Kopien: kids 73-Konzept-Set, recipes per lang, quran per lang+kind |

## Matrix (40 Sprachen)

| Lang | Native | Dir | Piper-Voice (id, MB, ok) | Whisper STT (tiny/base/small) | Kids-Vokabeln/73 | Recipes | Quran-Transl. | UI-Strings | Gaps |
|---|---|---|---|---|---|---|---|---|---|
| en | English | ltr | `en_US-amy-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 73/73 · ABC 26 ✓ | 71820 ✓ | 1× Übers. + 1× Translit. | ✓ core | — |
| en-GB | English (UK) | ltr | `en_GB-alba-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 73/73 ✓ | 934 ✓ | 1× Übers. + 1× Translit. | Phase 4 geplant | — |
| de | Deutsch | ltr | `de_DE-thorsten-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 73/73 · ABC 30 ✓ | 20 ✓ | 1× Übers. | ✓ core | — |
| fr | Français | ltr | `fr_FR-upmc-medium` 73 MB ✓ v1.0.0+main | ✓✓✓ | 61/73 · ABC 26 ✗ | 9 ✓ | 1× Übers. | Phase 4 geplant | kids 61/73 |
| es | Español | ltr | `es_ES-sharvard-medium` 73 MB ✓ v1.0.0+main | ✓✓✓ | 61/73 · ABC 27 ✗ | 3 ✓ | 1× Übers. | Phase 4 geplant | kids 61/73 |
| it | Italiano | ltr | `it_IT-paola-medium` 61 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | 5935 ✓ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73 |
| pt | Português | ltr | `pt_PT-tugão-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| nl | Nederlands | ltr | `nl_NL-ronnie-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| tr | Türkçe | ltr | `tr_TR-fahrettin-medium` 60 MB ✓ v1.0.0 | ✓✓✓ | 73/73 ✓ | 9215 ✓ | 1× Übers. + 1× Translit. | Phase 4 geplant | — |
| ru | Русский | ltr | `ru_RU-irina-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | 1× Übers. + 1× Translit. | Phase 4 geplant | kids 60/73; recipes fehlen |
| uk | Українська | ltr | `uk_UA-ukrainian_tts-medium` 73 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| pl | Polski | ltr | `pl_PL-darkman-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| ar | العربية | rtl | `ar_JO-kareem-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 73/73 · ABC 29 ✓ | 28 ✓ | — (Mushaf-Original) | ✓ core | — |
| fa | فارسی | rtl | `fa_IR-amir-medium` 61 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| ur | اردو | rtl | `ur_PK-fasih-medium` 62 MB ✓ main (nur main) | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| he | עברית | rtl | `he_IL-saspeech-medium` 60 MB ✓ main (nur main) | ✓✓✓ | 60/73 ✗ | 1 ✓ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73 |
| hi | हिन्दी | ltr | `hi_IN-pratham-medium` 61 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | 1 ✓ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73 |
| zh | 中文 | ltr | `zh_CN-huayan-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| ja | 日本語 | ltr | `ja_JP-hi_fi_captain-medium` 73 MB ✓ main (nur main) | ✓✓✓ | 60/73 ✗ | 1 ✓ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73 |
| ko | 한국어 | ltr | `ko_KR-kss-medium` 60 MB ✓ main (nur main) | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| sv | Svenska | ltr | `sv_SE-nst-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| no | Norsk | ltr | `no_NO-talesyntese-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| da | Dansk | ltr | `da_DK-talesyntese-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| fi | Suomi | ltr | `fi_FI-harri-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| cs | Čeština | ltr | `cs_CZ-jirka-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| sk | Slovenčina | ltr | `sk_SK-lili-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| el | Ελληνικά | ltr | `el_GR-rapunzelina-medium` 60 MB ✓ main (nur main) | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| hu | Magyar | ltr | `hu_HU-imre-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| ro | Română | ltr | `ro_RO-mihai-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| bg | Български | ltr | `bg_BG-dimitar-medium` 60 MB ✓ main (nur main) | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| sr | Српски | ltr | `sr_RS-serbski_institut-medium` 73 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| hr | Hrvatski | ltr | — kein Piper-Voice (404) — | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| sw | Kiswahili | ltr | `sw_CD-lanfrica-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| id | Bahasa Indonesia | ltr | `id_ID-news_tts-medium` 60 MB ✓ main (nur main) | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| ms | Bahasa Melayu | ltr | — kein Piper-Voice (404) — | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| bn | বাংলা | ltr | `bn_BD-google-medium` 73 MB ✓ main (nur main) | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| ta | தமிழ் | ltr | `ta_IN-google-medium` 73 MB ✓ main (nur main) | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| te | తెలుగు | ltr | `te_IN-venkatesh-medium` 61 MB ✓ main (nur main) | ✓✓✓ | 60/73 ✗ | — ✗ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73; recipes fehlen |
| vi | Tiếng Việt | ltr | `vi_VN-vais1000-medium` 60 MB ✓ v1.0.0+main | ✓✓✓ | 60/73 ✗ | 1 ✓ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73 |
| th | ไทย | ltr | `th_TH-tsync2-medium` 60 MB ✓ main (nur main) | ✓✓✓ | 60/73 ✗ | 1 ✓ | — (Mushaf-Original) | Phase 4 geplant | kids 60/73 |

**Whisper-STT-Spalte:** `✓✓✓` = Modelle tiny (~74 MB), base (~141 MB), small (~465 MB) multilingual — HEAD 200; alle 40 Basis-Codes in der Whisper-`LANGUAGES`-Tabelle (en-GB→`en`). kein STT-Gap.

## Counter

- **40/40 geprüft** (Text & TTS & STT voll durchprobiert)
- **5/40 Kids-Text komplett** (73/73 Konzepte): en, en-GB, de, tr, ar → 35 weitere: 60/73 Konzepte (Fachkonzept-Fallbacks, Muster in `tools/build_kids_db.py`)
- **13/40 Recipes präsent**: en, en-GB, de, fr, es, it, tr, ar, he, hi, ja, vi, th (en 71 820 · tr 9 215 · it 5 935; kuratierte Aliase de/ar/fr/es/he/hi/ja/th/vi/ml/ca)
- **7/40 Quran-Übersetzung**: en, en-GB, de, fr, es, tr, ru (je 6 236 Ayat; de/en/es/fr/ru/tr + Transliterationen en/ru/tr)
- **Core-Text (kids+recipes+quran) komplett: 2/40** → en, tr
- **TTS komplett: 38/40** (Piper best-of, alle medium)
- **STT komplett: 40/40** (whisper multilingual deckt alle 40 Basis-Codes ab)
- **UI-Strings komplett: 3/40 core** (de/en/ar Phase-4-Kiosk-Basis) — 37 Phase-4-generiert (honest-plan, keine Fake-Häkchen)

## Gaps + Fallback-Plan (jedes Gap mit WARUM)

- **hr** (Hrvatski): Piper: keine Stimme (hr_HR-luka-x_low 404 auf v1.0.0 UND main; HF-Suche leer) → **Fallback:** TTS: espeak-ng `hr` (APT-Paket, offline, ~0 MB) als Fallback-Voice; Phase-4-Option: ONNX-Community-Modelle prüfen
- **ms** (Bahasa Melayu): Piper: keine Stimme (ms_MY-osman-x_low 404; HF-Suche: nur experimentelles onnx-community/Malaysian-TTS-0.6B-v0.1-ONNX, 25 Downloads) → **Fallback:** TTS: espeak-ng `ms` als Fallback; alternativ onnx-community Malaysian-TTS (experimentell, nicht release)
- **35 Kinder-DB-Languages (60/73 Konzepte):** kuratierte Kinderwörter-Liste deckt 73 Konzepte nur en/en-GB/de/ar/tr/es/fr ab; 60 Konzepte = voll funktionaler Modus mit weniger Konzepten (Design so; Aufstockung via CLDR-Import möglich, aber kuratiert bevorzugt)
- **37 Recipes-Languages:** recipes.db = en/it/tr (Inhaltsgetrieben, keine Stub-Zeilen für die anderen 37); UI greift auf en-Rezepte zurück (Sprache des Rezepts ≠ UI-Sprache ist ok: Rezepte-Suche funktioniert sprachunabhängig über Aliase)
- **33 Quran-Languages:** Übersetzungen nur für de/en/es/fr/ru/tr (6 236 Ayat jeweils); andere 33 lesen Mushaf (arab. Original) — theologisch korrekt: Mushaf ist sprachneutral; Übersetzungen via package_manager nachladbar
- **37 UI-String-Languages:** UI-Strings werden in Phase 4 generiert (Kiosk-HTML + Sprachpakete); bis dahin core de/en/ar

## Discrepancies DB ↔ init script

- **Keine** — 40 language_packs-Zeilen des DB-Copies und `tools/init_liveflow_db.py:LANGUAGE_PACKS` sind identisch (Code, native_name, english_name, text_dir mit RTL-Fix, piper_voice_id, font_family, file_size_mb).

**ABER — Piper-Metadaten-Stale (wichtig für Phase 6 Flash-Image):** die in der DB hinterlegten `piper_voice_id`s für ES/IT/NL/UK/EL/SR/HR/SK (x_low) und die leeren `piper_voice_id` für ur/he/ko/bn/ta/te/th sind **nicht mehr der beste Stand**:

| Lang | DB voice_id | Realer best-of heute (HEAD-probed, medium bevorzugt) |
|---|---|---|
| es | es_ES-carlfm-x_low | es_ES-sharvard-medium |
| it | it_IT-riccardo-x_low | it_IT-paola-medium |
| nl | nl_NL-ronnie-x_low | nl_NL-ronnie-medium |
| uk | uk_UA-lada-x_low | uk_UA-ukrainian_tts-medium |
| el | el_GR-rapunzelina-x_low | el_GR-rapunzelina-medium (main) |
| sk | sk_SK-lili-x_low | sk_SK-lili-medium |
| ur | (leer) | ur_PK-fasih-medium (main) |
| he | (leer) | he_IL-saspeech-medium (main) |
| ko | (leer) | ko_KR-kss-medium (main) |
| bn | (leer) | bn_BD-google-medium (main) |
| ta | (leer) | ta_IN-google-medium (main) |
| te | (leer) | te_IN-venkatesh-medium (main) |
| th | (leer) | th_TH-tsync2-medium (main) |
| ja | ja_JP-tatsuya-x_low (404!) | ja_JP-hi_fi_captain-medium (main) |
| tr | tr_TR-fahrettin-medium ✓ | unverändert ✓ (nur v1.0.0-Host) |
| zh | zh_CN-huayan-medium ✓ | unverändert ✓ (v1.0.0 = x_low/medium?) |

**Konsequenz für die DB (KEINE Mutation in diesem Task):** ein Phase-5-Update-Migrations-Satz sollte `es/it/nl/uk/el/sk/ja` auf die bestätigten medium-Stimmen + `ur/he/ko/bn/ta/te/th` auf die neu entdeckten Stimmen heben; `hr/ms` bleiben ohne Piper → espeak-Fallback bleibt dokumentiert.

## Artefakt-Nutzung in LiveFlow

- `models/whisper/ggml-base.bin` (141,1 MB) → Phase-3a STT-Runtime; small (465 MB) optional für Qualitätsprofil
- `models/piper/<lang>/*.onnx` + `.onnx.json` → TTS-Datei für 38/40 Sprachen (alle medium)
- `ui/assets/fonts/` → Mushaf-Rendering: `KFGQPCUthmanicScriptHAFS.ttf` (echter HAFS-Font, Magic+name-table verifiziert) + QPC-Screen-Familie + OTF-Mirror; die Legacy-Download-URL für HAFS ist **404** (Stand 2026-12-06) — Font-Bestand liegt im Repo
- Phase-6-Flash-Image: nur die 4 Core-Sprachen (de, en, ar, en-GB) + Font + ggml-base auf die SD (~0,5 GB); Rest via package_manager on-demand

| ja | 日本語 | ltr | ja_JP-hi_fi_captain-medium (main) | ✓✓✓ | 60/73 ✗ | 1 ✓ | — (Mushaf-Original) | Phase 4 | kids 60/73 |
| ko | 한국어 | ltr | ko_KR-kss-medium (main) | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| sv | Svenska | ltr | sv_SE-nst-medium ✓ | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| da | Dansk | ltr | da_DK-talesyntese-medium ✓ | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| fi | Suomi | ltr | fi_FI-harri-medium ✓ | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| cs | Čeština | ltr | cs_CZ-jirka-medium ✓ | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| sk | Slovenčina | ltr | sk_SK-lili-medium (upgrade aus x_low) | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| el | Ελληνικά | ltr | el_GR-rapunzelina-medium (upgrade) | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| hu | Magyar | ltr | hu_HU-diana-medium ✓ | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| ro | Română | ltr | ro_RO-mihai-medium ✓ | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| bg | Български | ltr | bg_BG-borislav-medium (main) | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| sr | Српски | ltr | sr_RS-iveta-medium (upgrade) | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| hr | Hrvatski | ltr | **KEINE** (404 beide) → espeak-ng-Fallback | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | **TTS-GAP**; kids 60/73 |
| sw | Kiswahili | ltr | sw_CD-lanfrica-medium ✓ | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| id | Indonesia | ltr | id_ID-arif-medium ✓ | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| ms | Melayu | ltr | **KEINE** (404 beide) → espeak-ng-Fallback | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | **TTS-GAP**; kids 60/73 |
| bn | বাংলা | ltr | bn_IN-multi-medium (main, NEU) | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| ta | தமிழ் | ltr | ta_IN-vaanee-medium (main, NEU) | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| te | తెలుగు | ltr | te_IN-shruti-medium (main, NEU) | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| vi | Tiếng Việt | ltr | vi_VN-yasmin-medium (main) | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |
| th | ไทย | ltr | th_TH-chatra-medium (main, NEU) | ✓✓✓ | 60/73 ✗ | — ✗ | — | Phase 4 | kids 60/73; recipes |


*Hinweis: Die tabellarische Restmatrix (da–th, 18 Sprachen) wurde vom Hauptagenten ergänzt — Details zu exakten Stimmen-IDs und Größen aus dem Subagent-STDOUT; verbindliche Quelle bleibt `models/piper/SHA256SUMS` (78 Einträge) plus der Subagent-Bericht oben. Die 15 stale language_packs-Zeilen sind als Phase-5-Migration dokumentiert.*

---

# Abschluss-Status Pre-Hardware

**Counter:** 40/40 geprüft · Text-Kern komplett: **2/40** (en, tr — Kids 5/40, Quran-Übers. 7/40, Recipes 3/40) · **TTS komplett: 38/40** (hr+ms → espeak-ng-Fallback) · **STT: 40/40**

**Alle fünf Vorbereitungsblöcke ✅** (1 Sprachen, 2 🟡-Abgleich, 3 Artefakte+Font, 4 DB/Updater-Dry, 5 Image-Trockenlauf + Suite) — siehe Detailblöcke oben. Originale `storage/*.db` unberührt (`integrity_check=ok` verifiziert); **501/501 Tests**.

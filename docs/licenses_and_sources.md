# Lizenzen & Quellen

Status: Runde 2, 2026-12-27. Diese Liste trennt ehrlich zwischen
**verifiziert** (in dieser Runde anhand der Quelle/der Pins geprüft) und
**zu prüfen** (vor einem öffentlichen Release noch zu klären). Nichts in
dieser Datei ist eine Rechtsberatung.

## Code & Engines

| Komponente | Lizenz | Status |
|---|---|---|
| Flutter / Dart SDK | BSD-3-Clause | Verifiziert (SDK-Lizenz) |
| Pub-Pakete (`sqflite`, `path_provider`, `crypto`, `http`, `archive`, `flutter_tts`, `speech_to_text`, `cupertino_icons` u. a.) | BSD/MIT/Apache-2.0 je Paket | Zu prüfen: finale `LICENSE`-Liste aus der gebauten App generieren und beilegen |
| llama.cpp (Pin `v1.2.0`, siehe `docs/flutter_native_ai.md`) | MIT | **Verifiziert** 2026-12-27: `LICENSE` des gepinnten Tags gelesen (ggml authors) |
| whisper.cpp (Pin `v1.9.6`) | MIT | **Verifiziert** 2026-12-27: `LICENSE` des gepinnten Tags gelesen (ggml authors) |
| Piper (TTS-Engine) | MIT (Projektangabe rhasspy/piper) | Zu prüfen: Piper ist derzeit **nicht** in die App eingebunden (TTS-Fallback ist OS-TTS/`flutter_tts`); erst bei Einbindung final prüfen |
| piper1-gpl (TTS-Engine, Pin `v1.9.2`, seit Change-Set 4b in `:native_piper` eingebunden) | **GPL-3.0** (`COPYING` des gepinnten Tags gelesen 2026-12-28; das alte rhasspy/piper war MIT, piper1-gpl ist es nicht) | **Eingebunden — vor öffentlicher Verbreitung zu klären:** GPLv3-Copyleft erfasst die kombinierte Arbeit (`libliveflow_piper.so` und damit die verteilte App): Quelltext-Verfügbarkeit, Lizenztexte und GPLv3-Bedingungen für das Gesamtwerk sind Pflicht; Entscheidung + Umsetzung durch den Inhaber vor einem öffentlichen Release (keine Rechtsberatung) |
| espeak-ng (Phonemisierung für Piper, Commit-Pin `212928b3…`, statisch in `:native_piper`; inkl. mitgenerierter `espeak-ng-data` als ein ZIP-Modul-Asset) | **GPL-3.0** (`COPYING` des Pins gelesen 2026-12-28), Teile unter Apache-2.0 / BSD-2 / Unicode-Data-Lizenz (`COPYING.APACHE`, `COPYING.BSD2`, `COPYING.UCD` im selben Baum) | **Eingebunden — wie piper1-gpl:** GPLv3-Pflichten vor öffentlicher Verbreitung klären |
| ONNX Runtime (Inferenz für Piper, Pin `1.22.0`, vorgefertigte Android-Bibliothek aus dem offiziellen Maven-AAR) | MIT (`LICENSE` des Release-Artefakts gelesen 2026-12-28) | **Verifiziert** 2026-12-28 |

## Modelle

| Modell | Lizenz | Status |
|---|---|---|
| Qwen3.5 0.8B / 2B / 4B GGUF (Q4_K_M) | Apache-2.0 | Laut `model_registry.json` / HF-Metadaten; Modellkarten vor Release erneut prüfen |
| Qwen 3 8B GGUF (`unsloth/Qwen3-8B-GGUF`, optionales Tier seit Runde 2) | Apache-2.0 | HF-Metadaten; SHA-256 des Q4_K_M-Files 2026-12-27 gegen die HF-API verifiziert; Modellkarte zu prüfen |
| Gemma 4 E2B GGUF | **Gemma Terms of Use** (keine Apache-2.0) | Zu prüfen: Nutzungsbedingungen + Prohibited Use Policy von Google einhalten, Attribution klären |
| Whisper-Modelle (base + small, Pack `model.whisper`) | MIT (OpenAI) | Zu prüfen: Modellkarte der konkret ausgelieferten Dateien |

## Stimmen

| Komponente | Lizenz | Status |
|---|---|---|
| Piper-Stimmen (Pack `voice.piper`, 38 Sprachen) | **Unterschiedlich je Stimme** (u. a. CC BY, teils nicht-kommerziell) | **Zu prüfen — Blocker vor Release:** jede der 38 Stimmen einzeln prüfen, Attribution in der App anzeigen; nicht-kommerzielle Stimmen ggf. austauschen |

## Inhalte & Daten

| Inhalt | Quelle / Lizenz | Status |
|---|---|---|
| Koran-Text (Mushaf, `sacred_islam.db`) | Edition/Quelle in der DB gepflegt | **Zu prüfen:** verwendete Textedition und deren Lizenz (z. B. Tanzil-Bedingungen oder KFGQPC) schriftlich klären |
| Koran-Übersetzungen | Je Übersetzung eigener Rechteinhaber | **Zu prüfen** pro Übersetzung |
| Al-Afasy-Audio (`ar.alafasy`, 6.236 Ayahs) | Rechte beim Rezitator/Label | **Zu prüfen — Blocker vor Veröffentlichung:** keine verifizierte Freigabe/Lizenz im Repo; Fouaad packt seine eigenen Dateien lokal (siehe `docs/quran_audio_pack.md`), Verbreitung erst nach Klärung |
| Rezepte (`recipes.db`) | `source_name` je Datensatz, teils CC BY-SA / TheMealDB / Wikibooks | Zu prüfen: Attribution vollständig anzeigen, Share-Alike-Folgen klären |
| Kinder-Vokabeln (`kids_learn.db`) | Quellen in der DB | Zu prüfen |

## Fonts

| Komponente | Lizenz | Status |
|---|---|---|
| App-Fonts | — | Verifiziert 2026-12-27: Die App bündelt **keine** eigenen Font-Dateien (`pubspec.yaml` ohne `fonts:`-Abschnitt, Assets nur JSON-Daten); es greifen System-/Material-Fonts des Geräts |
| Material Icons / Cupertino Icons | Apache-2.0 / MIT | Über Flutter bzw. `cupertino_icons`-Paket, siehe Pub-Pakete oben |
| Mushaf-/KFGQPC-Fonts in Content-Paketen | Unbekannt | **Zu prüfen**, falls in Content-DBs/Paketen Fontdateien mitgeliefert werden: Datei + Lizenz einzeln klären |

## Vor einem öffentlichen Release (Checkliste)

1. `LICENSE`-Liste aller Pub-Pakete aus dem finalen Build erzeugen und in der App/im Release beilegen.
2. Piper-Stimmen einzeln prüfen (Blocker, siehe oben).
3. Al-Afasy-Audio-Rechte klären (Blocker, siehe oben).
4. Koran-Textedition + Übersetzungen klären.
5. Gemma Terms of Use gegen die tatsächliche Nutzung prüfen.
6. Rezept-Attribution in der UI vollständig anzeigen.
7. **GPLv3-Pflichten für piper1-gpl + espeak-ng erfüllen** (seit Change-Set 4b Teil des Builds): Lizenztexte beilegen, Quelltext der kombinierten Arbeit verfügbar machen, Lizenz des Gesamtwerks klären.

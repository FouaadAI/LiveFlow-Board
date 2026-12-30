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
| `file_picker` 8.3.7 (Reader-Dateiimport, seit Change-Set 7) | MIT | Gepinnt in `app/pubspec.yaml`; reiner Plattform-Picker, keine Netzfunktion |
| `xml` 7.0.1 (EPUB-Container/OPF-Parsing, seit Change-Set 7) | BSD-3-Clause | Gepinnt in `app/pubspec.yaml`; reines Dart, offline |
| **PDF-Import: bewusst NICHT umgesetzt (Entscheidung Change-Set 7, 2026-12-29; Präzisierung Phase 4, 2026-12-30)** | — | In reinem Dart gibt es keinen sauberen, offline-fähigen Open-Source-Weg zur PDF-Textextraktion, der zum Projekt passt; ein handgeschriebener Minimal-Parser wurde ausgeschlossen. Kommerzieller Kandidat ist `syncfusion_flutter_pdf` (Community License müsste beantragt werden) — **Lizenz-Entscheidung des Inhabers**. **Präzisierung Phase 4:** Die CS7-Formulierung „kein sauberer Weg" ist seit **Android API 35** zu breit — der neu aufgebaute Plattform-`PdfRenderer` bietet dort `Page.getTextContents()`/`searchText()` und ein passwortfähiges `LoadParams`; auf Geräten darunter (App-Minimum liegt darunter) bleibt die klassische API reine Bitmap-Fläche ohne Text, verschlüsselte PDFs scheitern klassisch vollständig, Formularwerte als Lesetext sind unbelegt. Bewertung + Zwei-Schritte-Plan (1. API-35-Teximport mit hartem Geräte-Gate und ehrlichen Ablehnungsmeldungen, 2. OCR nur bei belegtem Scan-Bedarf; Tesseract Apache-2.0 / Leptonica BSD-2, lizenzsauber, aber neuer Native-Bau) in `docs/phase4_evaluations.md` (E2). Bis zu einer Umsetzung verspricht `ReaderService.bookFormats` ehrlich nur txt/epub/md. |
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

## Sprachpakete Stufe 0 (tools/langpacks, 2026-12-28)

Gebaut mit `tools/langpacks/`; Artefakte liegen im Staging
(`~/workspace/liveflow-lang-staging/`), noch nicht im App-Manifest.

| Inhalt | Quelle / Lizenz | Status |
|---|---|---|
| Koran-Übersetzung Indonesisch (`id.indonesian`, Übersetzerangabe der Edition: „Bahasa Indonesia") | alquran.cloud, offene Edition, Lizenz im Einzelfall zu prüfen | Gebaut 2026-12-28 (6.236 Ayahs) |
| Koran-Übersetzung Urdu (`ur.jalandhry`, Fateh Muhammad Jalandhry) | alquran.cloud, offene Edition, Lizenz im Einzelfall zu prüfen | Gebaut 2026-12-28 (6.236 Ayahs) |
| Koran-Übersetzung Persisch (`fa.ansarian`, Hussain Ansarian) | alquran.cloud, offene Edition, Lizenz im Einzelfall zu prüfen | Gebaut 2026-12-28 (6.236 Ayahs) |
| Koran-Übersetzung Bengali (`bn.bengali`, Muhiuddin Khan) | alquran.cloud, offene Edition, Lizenz im Einzelfall zu prüfen | Gebaut 2026-12-28 (6.236 Ayahs) |
| Koran-Übersetzung Hindi (`hi.hindi`, Suhel Farooq Khan and Saifur Rahman Nadwi) | alquran.cloud, offene Edition, Lizenz im Einzelfall zu prüfen | Gebaut 2026-12-28 (6.236 Ayahs) |
| Koran-Übersetzung Italienisch (`it.piccardo`, Hamza Roberto Piccardo) | alquran.cloud, offene Edition, Lizenz im Einzelfall zu prüfen | Gebaut 2026-12-28 (6.236 Ayahs) |
| Koran-Übersetzung Niederländisch (`nl.keyzer`, Salomo Keyzer) | alquran.cloud, offene Edition, Lizenz im Einzelfall zu prüfen | Gebaut 2026-12-28 (6.236 Ayahs) |
| Koran-Übersetzung Chinesisch (`zh.jian`, Ma Jian) | alquran.cloud, offene Edition, Lizenz im Einzelfall zu prüfen | Gebaut 2026-12-28 (6.236 Ayahs) |
| Koran-Übersetzungen Ukrainisch / Polnisch | alquran.cloud führt dafür **keine** Übersetzungs-Edition: Die API fällt bei `uk.ukrainian` / `pl.polish` still (HTTP 200) auf die arabische Uthmani-Edition zurück (identischer JSON-Hash) — nicht gebaut, bleibt offen, bis eine verifizierbare offene Edition vorliegt | Offen (ehrlich, kein Ersatz durch Eigenübersetzung) |
| Adhkar-Übersetzung Englisch (`adhkar.en`) | Hisn al-Muslim API (hisnmuslim.com), Matching über arabischen Text: 260/267 Items (97,4 %) | Gebaut 2026-12-28; die API bietet außer Arabisch (Original) nur Englisch an — alle anderen geprüften Sprachcodes der 40er-Liste liefern HTTP 404 |
| Kinder-Vokabeln Vervollständigung (35 Sprachen auf 73/73) | Eigene Kuratierung (`tools/langpacks/data/kids_missing_concepts.json`), Provenienz in `db_meta` der Pack-DBs (`completed_by: tools/langpacks curated table`) | Gebaut 2026-12-28 |

## Sprachpakete Phase 3 (tools/langpacks, 2026-12-29)

Aktualisiert die Stufe-0-Zeile „Ukrainisch / Polnisch" oben: uk ist
inzwischen aus einer lizenzsauberen Quelle gebaut; pl bleibt aus
Lizenzgründen offen (Begründung unten). Gebaute Packs liegen im
Staging; Release-Upload + Manifest-Übernahme stehen noch aus.

| Inhalt | Quelle / Lizenz | Status |
|---|---|---|
| Adhkar-Übersetzung Persisch (`adhkar.fa`, 237/267 Items) | MuslimData-Projekt (kosratdev/muslim-data-ios / -android), gebündelte DB `muslim_db_v2.5.1.db`, **Apache License 2.0** (vollständige Lizenzdatei im Repo, auch im Podspec deklariert). Übersetzer in der Quelle **nicht namentlich genannt** — in `db_meta` des Packs ehrlich so vermerkt. Stichproben: echte publizierte Buchübersetzung, keine MT-Anzeichen | Gebaut 2026-12-29 |
| Adhkar-Übersetzung Russisch (`adhkar.ru`, 237/267 Items) | Wie fa (dieselbe MuslimData-Quelle, Apache-2.0); russische Fassung im Stil der gedruckten Ausgabe inkl. redaktioneller Fußnoten-Marker | Gebaut 2026-12-29 |
| Adhkar — geprüfte, NICHT verwendete Datensätze | quran-api-toon (18 Sprachen, Matching 97,4–98,1 %): **keine LICENSE-Datei**, nur pauschaler README-Verweis auf „individual source licenses", keine Herkunft/Übersetzer je Sprache → nicht sauber. adiman-dev/Hisnul-Muslim (ms/id): keinerlei Lizenzangabe → nicht sauber. ThelightHub/dua-api (bn): MIT nur im README behauptet, keine LICENSE-Datei, Daten nicht im Repo → nicht sauber. khalid-hussain/hisnulMuslimDB: README wörtlich „The rest of the repository has yet to be assigned a license." → nicht sauber. fitrahive/dua-dhikr (id, MIT sauber): nur Teilsammlung (26/267) → kein Buch-Bestand, kein Pack | Nicht verwendet (Lizenzklärung beim Inhaber von quran-api-toon wäre der einzige saubere Weg zu 12+ weiteren Sprachen) |
| Koran-Übersetzung Ukrainisch (`quran.uk`, Mychajlo Jakubowytsch, unter Aufsicht des Rowwad Translation Center, Version 1.0.2) | **QuranEnc.com** — „Terms of re-publishing: Contents of the translations can be downloaded and re-published" unter 6 Bedingungen: (1) unverändert, (2) Publisher + QuranEnc.com nennen, (3) Version nennen, (4) Hinweise an die Quelle melden, (5) auf neueste Version aktuell halten, (6) keine unangemessene Werbung. Im Pack erfüllt/dokumentiert (`db_meta`: source_edition, translator, publisher, source_version 1.0.2, license). Text wortgetreu übernommen — inkl. der Fußnoten-Marker `[n]` in 472 Ayahs (Fußnoten selbst sind ein separates QuranEnc-Feld ohne Platz im Basis-Schema; Bedingung 1 verbietet stilles Bereinigen) | Gebaut 2026-12-29 (6.236 Ayahs) |
| Koran-Übersetzung Polnisch (Józef Bielawski) | **Keine Weiterverbreitungs-Freigabe auffindbar:** Tanzil (`pl.bielawskiego`) erlaubt Übersetzungen nur „for non-commercial purposes only", sonst Erlaubnis von Übersetzer/Verlag; keine ausdrückliche Redistribution-Freigabe. QuranEnc führt kein Polnisch. quran.com-API (ID 42) ohne Datenlizenz (OAuth-Zugang ≠ Lizenz). GitHub-Spiegel (u. a. fawazahmed0/quran-api, Unlicense) leiten den Text aus Tanzil ab — eine Repo-Lizenz kann fremde Übersetzungsrechte nicht einräumen | **Offen — Lizenz-Blocker.** Wege: Rechteinhaber-Erlaubnis einholen oder Tanzil-Bedingung für das strikt nicht-kommerzielle, werbefreie LiveFlow bewusst akzeptieren (Bau dann technisch sofort möglich; Text-Echtheit stichprobenartig belegt) |
| Rezept-Beweis-Shards de/ar (nur Werkzeug-Beweis, KEINE veröffentlichten Inhalte) | Engine: Argos Translate (argostranslate 1.11.0, MIT) mit Sprachpaketen von argos-net, offline gelaufen. Die Shard-Ergebnisse sind nicht als Pack veröffentlicht und nicht Teil der App; sie belegen nur das Pipeline-Verfahren. Für die Massen-Generierung ist Argos für Arabisch ungeeignet (Platzhalter-Zerstörung, 36,1 % Copy-through) — Routen-Entscheid offen | Werkzeug-Beweis 2026-12-29, nichts veröffentlicht |

## Phase 4 (2026-12-30)

| Inhalt / Dienst | Quelle / Lizenz | Status |
|---|---|---|
| Offline-Stadtverzeichnis (`app/assets/data/cities.json`, 34.322 Städte, 244 Länder) | **GeoNames** (geonames.org, Dump `cities15000`: Orte ≥ 15.000 Einwohner oder Verwaltungssitze), **CC BY 4.0** — Attribution „GeoNames" in der Asset-Metadaten (`_meta`) und hier erfüllt. Generiert mit `tools/langpacks/build_cities_db.py` (nur Standardbibliothek) | Eingebunden (App-Asset, offline) |
| Wetter-Widget (optional, standardmäßig AUS) | **Open-Meteo** (api.open-meteo.com), schlüsselfreie öffentliche API; Nutzung nur bei aktiviertem Schalter und nur für die Gebets-Koordinaten; Cache-first mit Alterskennzeichnung | Eingebunden (Opt-in) |
| Wechselkurs-Refresh (optional, nur auf ausdrücklichen Tipp) | **Europäische Zentralbank**, tägliche Referenzdatei `eurofxref-daily.xml` (öffentlicher Referenz-Feed; Wiederverwendung der Referenzkurse mit Quellenangabe üblich/erlaubt). Es sind Referenzkurse, keine Live-Handelskurse — die UI sagt das ausdrücklich | Eingebunden (Opt-in) |
| Embedding-Pack für semantische Tagebuch-Suche | **Evaluiert, NICHT gebaut** (eigenes Change-Set später): `intfloat/multilingual-e5-small` (MIT, 384-dim, INT8 ~118 MB) wäre lizenz- und größensauber, aber es fehlt eine generische ONNX-Session-Brücke (nur Pipers interne Session existiert) und der SentencePiece-Tokenizer müsste in Dart nachgebaut + paritätsbewiesen werden; Qualitätsnachweis auf echten Tagebuchdaten fehlt. Vollständige Bewertung + 7-Schritte-Bauplan: `docs/phase4_evaluations.md` (E1). Die Tagebuch-Suche bleibt bis dahin ehrlich die N-Gramm-Suche (`liveflow-ngram-v1`) | Offen (dokumentiert) |
| Qibla-Kompass | Eigene Great-Circle-Berechnung (Kaaba 21,4225° N, 39,8262° O), Plattform-Sensorik (`TYPE_ROTATION_VECTOR`) + `GeomagneticField`-Deklination über den Geräte-Kanal — keine externe Komponente, keine API | Eingebunden |

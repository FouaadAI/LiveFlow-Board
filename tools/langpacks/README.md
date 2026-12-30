# tools/langpacks — Stufe-0-Sprachdaten-Werkzeuge

Eigenständige Daten-Werkzeuge: Sie lesen die Basis-DBs nur und schreiben
**neue, eigenständige Sprach-DBs** als Artefakte in ein Staging-Verzeichnis
(reiner Daten-/Pack-Vertrag; kein App-Code, kein Python-Kern betroffen).

Basis-DBs (Default-Pfade, per `--base-db` überschreibbar):

- Quran/Adhkar: `~/workspace/.scratch/i18n-audit/storage/sacred_islam.db`
- Kids: `~/workspace/.scratch/i18n-audit/storage/kids_learn.db`

Staging-Layout (Default `--staging-dir ~/workspace/liveflow-lang-staging`):

```
<staging>/quran.<lang>/quran.<lang>.db   + report.md (+ .verified-Marker)
<staging>/adhkar.<lang>/adhkar.<lang>.db + report.md
<staging>/kids.<lang>/kids.<lang>.db     + report.md
```

## build_quran_lang.py

```
python3 build_quran_lang.py --lang <code> --edition <alquran-cloud-edition-id>
                            [--base-db PATH] [--staging-dir PATH]
```

- **Eingabe:** Edition über `https://api.alquran.cloud/v1/quran/<edition>`
  (komplettes Quran-JSON, 6.236 Ayahs, Editions-Metadaten inkl. Übersetzer).
  Quran-Übersetzungen werden ausschließlich aus offenen Editionen
  beschafft, **niemals** maschinell erzeugt.
- **Strikte Prüfung:** (a) Die API fällt bei unbekannten Editions-IDs
  **still** (HTTP 200) auf die arabische Uthmani-Edition zurück — das
  Werkzeug bricht ab (Exit 5), wenn `edition.identifier`, `edition.language`
  oder `edition.type` nicht exakt zur Anfrage passen. (b) Jede der 6.236
  `ayah_key`s der Basis-DB muss genau einmal vorhanden sein, keine
  Leertexte (sonst Exit 3).
- **Ausgabe:** `quran_translations` mit exakt dem Basis-Schema
  (`id, ayah_key, lang_code, translator_name, text_translated, kind`,
  UNIQUE(ayah_key, lang_code, translator_name, kind)) plus `db_meta`
  (source_edition, translator, built_with, ayah_count, lang_code,
  source_url, edition_json_sha256). Danach `PRAGMA integrity_check`,
  Zeilenzählung, SHA-256 + Größe, Stichproben (25 feste Ayahs) in
  `report.md`.
- **Resume:** Existiert ein `.verified`-Marker mit passendem
  Editions-JSON-SHA-256, wird nicht neu gebaut (`RESUME-SKIP`).

## build_adhkar_lang.py

```
python3 build_adhkar_lang.py --lang <code> [--base-db PATH] [--staging-dir PATH]
```

- **Eingabe:** Hisn-al-Muslim-API
  `https://www.hisnmuslim.com/api/<lang>/husn_<lang>.json` (Kategorie-Index
  mit TEXT-URLs; Antworten mit BOM + Sprach-Top-Level-Key, robust geparst).
  Basis: 267 `adhkar_items` + 7 `adhkar_categories` der Basis-DB.
- **Matching:** Alle Kategorien der Quelle werden zu einem Pool vereint;
  Abgleich pro Basis-Item über normalisierten arabischen Text
  (Diakritika/Tatweel vereinheitlicht, Alef-/Ya-/Ta-Marbuta-Normalisierung,
  Dekor-Zeichen entfernt). Items ohne sicheren Match bleiben leer (keine
  Zeile) und werden im Report gezählt — kein stilles Daneben-Zuordnen.
- **Ausgabe:** `adhkar_translations(item_id PK, lang_code, text,
  transliteration)` + `adhkar_category_titles(category_id PK, lang_code,
  title)` (Titel aus `titles_json` der Basis-DB) + `db_meta`. Report mit
  Trefferquote. Exit 4, wenn die Quelle die Sprache nicht anbietet
  (HTTP 404). Stand 2026-12-28 bietet die API nur `ar` (Original) und
  `en` an; alle anderen geprüften Codes der 40er-Liste liefern 404.

## build_kids_lang.py

```
python3 build_kids_lang.py [--base-db PATH] [--staging-dir PATH]
                           [--data PATH] [--langs bg,bn,...]
```

- **Eingabe:** Basis-`kids_vocabulary` (73 Konzepte; vollständig nur
  ar/de/en/en-GB/tr) + kuratierte Tabelle
  `data/kids_missing_concepts.json`
  (concept_key → {lang: {word, article?, syllabified?, tts_text?}}).
  Fehlende Konzepte je Sprache werden aus der Basis-DB ermittelt
  (13 Konzepte: airplane, cloud, mountain, rain, sea, snow, four, five,
  six, seven, eight, nine, ten; es/fr nur 12 — airplane vorhanden).
  Artikel nur, wo die Basis-Konvention der Sprache sie führt (es/fr);
  `syllabified` = Wort (Basis-Konvention), `tts_text` = Artikel + Wort.
- **Ausgabe:** Pro betroffener Sprache eine DB mit dem vollständigen
  `kids_vocabulary`-Schema der Basis und **allen 73 Zeilen** dieser
  Sprache (Basis-Zeilen unverändert + ergänzte), `db_meta` mit
  `completed_by: tools/langpacks curated table`. Verifikation: 73/73,
  keine leeren Wörter, `integrity_check`, Report mit ergänzten Zeilen.

## Veröffentlichung der Stufe-0-Packs (Stand 2026-12-28)

Alle 44 gebauten Sprach-DBs sind als Pack-Archive verpackt und
verifiziert (je ein `tar.gz`, ein Member `<pack-id>.db`, Ziel
`databases/lang/<pack-id>.db`; Member-SHA-256 = DB-SHA-256,
`integrity_check` ok, Zeilenzählungen geprüft). Die Archive liegen im
Staging unter `~/workspace/liveflow-lang-staging/packs/` — sie gehören
**nicht** ins Git, sondern als Assets in die Familien-Releases:

| Bereich | Pack-ID | Release-Tag | Member-Ziel |
|---|---|---|---|
| Quran | `quran.<lang>` | `lang-quran-v1` | `databases/lang/quran.<lang>.db` |
| Adhkar | `adhkar.<lang>` | `lang-adhkar-v1` | `databases/lang/adhkar.<lang>.db` |
| Kids | `kids.<lang>` | `lang-kids-v1` | `databases/lang/kids.<lang>.db` |

**Verbleibende Schritte (in dieser Reihenfolge):**

1. Per GitHub-Web-UI die drei Releases `lang-quran-v1`,
   `lang-adhkar-v1`, `lang-kids-v1` anlegen und die 44 Archive als
   Assets hochladen (8 Quran + 1 Adhkar + 35 Kids; Dateinamen =
   `<pack-id>.tar.gz`). Exakte Asset-Liste mit Größen und
   Archiv-SHA-256: `packs-summary.json` im Staging bzw. Bericht
   `liveflow-sprachpacks-veroeffentlichung.md` (Goal-Ordner).
   Auf der Bau-VM gibt es dafür keine Route (Connector ohne
   Release-Schreibfunktionen, `gh` nicht authentifiziert) — deshalb
   Web-UI.
2. Danach die vorbereiteten Einträge ins echte Manifest übernehmen:
   `python3 tools/langpacks/apply_pack_entries.py`
   (44 Einträge aus `pack_entries.json`, idempotent;
   manifest_version → 2026.12.28.4, databases-Kanal → 1.1.0) und den
   Manifest-Commit pushen. **Nicht vorher** — die App darf keine
   Packs anzeigen, deren Downloads noch nicht existieren.
3. Verifizieren: `flutter analyze` + `flutter test`, danach in der
   App ein Pack installieren (z. B. `quran.fa`) und das Routing
   prüfen.

Die Einträge in `pack_entries.json` sind gegen den echten Dart-Parser
validiert (vorbereitetes Manifest mit 52 Packs parst fehlerfrei); ein
Installations-Smoke-Test mit den echten Archiven `quran.fa` und
`kids.bg` (echter PackInstaller + ContentRepository) war grün.

## Phase 3 (2026-12-29)

### build_adhkar_lang_muslimdata.py

```
python3 build_adhkar_lang_muslimdata.py --lang <fa|ru> [--base-db PATH] [--staging-dir PATH]
```

- **Eingabe:** MuslimData-DB `muslim_db_v2.5.1.db` (kosratdev/muslim-data-ios /
  -android, **Apache License 2.0**), Tabellen `azkar_item` /
  `azkar_item_translation`. Sprachen der Quelle: ar, ckb, ckb_BADINI, en, fa, ru —
  für die App gebaut: fa + ru (Hisn-API bleibt für en die bessere Quelle:
  260/267 vs. 237/267).
- **Matching/Ausgabe:** identischer Vertrag wie `build_adhkar_lang.py`
  (normalisierter arabischer Text; ungematchte Items ehrlich ohne Zeile;
  `adhkar_translations` + `adhkar_category_titles` + `db_meta` mit
  source/source_url/license/translator). Ergebnis fa + ru: je 237/267 (88,8 %);
  Kategorie-Titel 0/7 (Basis-`titles_json` führt nur ar/en/de — nichts erfunden).

### build_quran_quranenc.py

```
python3 build_quran_quranenc.py --lang uk [--base-db PATH] [--staging-dir PATH]
```

- **Eingabe:** QuranEnc-API (`quranenc.com/api/v1/translation/sura/<key>/<sura>`),
  Edition `ukrainian_yakubovych` (Jakubowytsch, Rowwad Translation Center,
  Version 1.0.2). QuranEnc erlaubt Download + Republication ausdrücklich unter
  6 Bedingungen (unverändert, Quellen-/Versionsnennung, Hinweise melden,
  aktuell halten, keine unangemessene Werbung) — in `db_meta` dokumentiert.
- **Ausgabe:** identischer Vertrag wie `build_quran_lang.py` (Basis-Schema,
  strikte 6.236-Prüfung, integrity_check, Report mit 25er-Stichprobe);
  Text wortgetreu inkl. der Fußnoten-Marker der Quelle.
- **Polnisch bewusst nicht gebaut:** QuranEnc führt kein Polnisch; alle
  anderen Bielawski-Quellen ohne Weiterverbreitungs-Freigabe (Tanzil:
  nur nicht-kommerziell, keine Redistribution). Siehe
  `docs/licenses_and_sources.md`, Abschnitt Phase 3.

### recipes/ — Stufe-1/2-Pipeline

Eigenes Unterverzeichnis mit README (`recipes/README.md`): Korpus-
Normalisierung/Dedup, Segment-Extraktion mit Platzhalter-Schutz,
Shard-Läufe à 2.500 (State/Resume/Quarantäne), Pack-Assemblierung,
Stichproben-Report. Beweis-Shards DE/AR mit Argos Translate gelaufen
(DE brauchbar, AR Engine-ungeeignet); Massen-Generierung wartet auf
den Routen-Entscheid. Kein `pack_entries_phase3_recipes.json` —
ein Shard ist kein Pack.

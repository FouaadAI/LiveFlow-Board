# Sprachinhalte — Fortschritt (40 Sprachen × 4 Bereiche)

Stand: 2026-12-29 (Stufe 0 + Veröffentlichung der Sprach-Packs:
Familien-Releases live, Einträge im echten Manifest; Phase 3:
Adhkar fa/ru + Quran uk als Packs gebaut, Release-Upload +
Manifest-Übernahme ausstehend). Quellen: Inventur
`liveflow-inhalts-sprachparitaet-inventur.md` (gemessene Bestände),
Stufe-0-Bau + Phase-3-Bau `tools/langpacks/` (Staging
`~/workspace/liveflow-lang-staging/`).

Legende: **Basis** = in den mitgelieferten Content-DBs vorhanden ·
**Pack gebaut** = Sprach-DB erzeugt, im Staging abgelegt, noch nicht im
Manifest/Release · **Pack verpackt** = Pack-Archiv (tar.gz) gebaut und
verifiziert, Manifest-Eintrag vorbereitet
(`tools/langpacks/pack_entries.json`), Release-Upload steht noch aus ·
**Veröffentlicht** = Pack-Archiv liegt im Familien-Release
(`lang-quran-v1` / `lang-adhkar-v1` / `lang-kids-v1`) und der Eintrag
steht im echten Manifest (`manifest_version` 2026.12.28.4) — in der
App sichtbar und installierbar ·
**offen** = Inhalt existiert (noch) nicht, kein stiller Englisch-Ersatz
in der App (Routing: Sprach-DB → Basis mit Sprachfilter → ehrlicher
Leerzustand).

## Stufe 0 (Code, alle Sprachen wirksam)

- Pack-Architektur: Manifest-Felder `lang` + `content_area`, Pack-IDs
  `<bereich>.<lang>`, Sprach-DBs unter `databases/lang/`, tar.gz-Install,
  Abhängigkeits-Schutz beim Löschen, Smart-Vorschlag (eigene Sprache +
  max. 2 begründete Begleiter, Bulk nur mit Speicherwarnung).
- Rezept-Sprachfilter (`lang_code`, Python-Parität) + Umschalter
  „Nur meine Sprache / Alle" + Alias-Lookup über `recipe_aliases`.
- Quran-Übersetzungen: `kind='translation'`-Filter + ehrliche
  Fallback-Kennzeichnung in der UI (Ergebnis-Objekt statt String).
- Kids: Sprachliste aus der DB (`SELECT DISTINCT lang_code`) statt
  hartcodierter Kandidatenliste — alle 40 DB-Sprachen sind erreichbar.
- Zahlen-Lokalisierung ohne `intl`: eigene Ziffernsätze für ar
  (U+0660), fa/ur (U+06F0), bn, ta, te, th; Dezimal-/Gruppentrenner je
  Sprache; alle übrigen Sprachen lateinische Ziffern (sprachüblich).

## Phase 3 (2026-12-29: Daten-Lücken & gestufte Inhalts-Packs)

- **Adhkar:** Hisn-API für alle 40 App-Codes + 80 Alternativcodes
  erneut geprüft — weiterhin nur ar/en. Neue saubere Quelle:
  **MuslimData** (Hisn-al-Muslim-Datenbank, **Apache-2.0**) → Packs
  `adhkar.fa` + `adhkar.ru` gebaut (je 237/267 = 88,8 % Matching;
  Kategorie-Titel ehrlich 0/7, weil die Basis nur ar/en/de führt).
  Weitere Datensätze (u. a. quran-api-toon mit 18 Sprachen ≥ 97 %
  Matching) wurden **nicht** verwendet: keine Lizenz/Herkunft belegt.
  Release-Upload (`lang-adhkar-v1`) + Manifest-Eintrag stehen aus —
  vorbereitete Einträge: `tools/langpacks/pack_entries_phase3_adhkar.json`.
- **Quran uk:** Quelle **QuranEnc** (`ukrainian_yakubovych`,
  Jakubowytsch, Version 1.0.2, Rowwad Translation Center) mit
  ausdrücklicher Republication-Lizenz → Pack `quran.uk` gebaut
  (6.236/6.236, Text wortgetreu inkl. der 472 Fußnoten-Marker der
  Quelle). Release-Upload (`lang-quran-v1`) + Manifest-Eintrag
  stehen aus — vorbereiteter Eintrag:
  `tools/langpacks/pack_entries_phase3_quran.json`.
- **Quran pl:** ehrlich offen — Lizenz-Blocker (Details unten).
- **Rezepte:** Die vollständige Stufe-1/2-**Pipeline** ist gebaut
  (`tools/langpacks/recipes/`: Korpus-Normalisierung/Dedup,
  Segment-Extraktion mit Platzhalter-Schutz für Mengen/Einheiten,
  Shard-Läufe à 2.500 mit State/Resume/Quarantäne, Pack-Assemblierung,
  Stichproben-Report). Korpus vermessen: 86.970 Rezepte, 1.773.469
  Segmente → 822.645 einzigartig (TM), ~18,7 Mio. Token Eingang;
  pro Zielsprache effektiv 822.187 einzigartige Segmente.
  **Beweis-Shards DE + AR** (je Shard 1, 2.500 en-Rezepte) mit der
  kostenlosen Offline-Engine Argos Translate gefahren: DE fertig
  (51.835/51.923 Segmente, Quarantäne 0,17 %); AR formal fertig,
  aber Argos zerstört im Arabischen systematisch die Platzhalter
  (Stichprobe 0/60 valide) und liefert 36,1 % Copy-through
  (unübersetztes Englisch) — **Argos ist als AR-Massen-Engine
  ungeeignet**. Kein einziges Segment mit falscher/verlorener Zahl
  ist in beiden Sprachen durchgerutscht (Validierung greift). Die
  Massen-Generierung wartet auf Fouaads Routen-Entscheid
  (Engine-Aufnahmetest: ≥ 98 % platzhalter-valide, ≤ 2 %
  Copy-through; Anschluss über die `CommandEngine`-Schnittstelle).
  Kein Rezept-Pack gebaut (ein Shard ist kein Pack).

## Fortschritts-Tabelle

| Sprache | Rezepte | Quran-Übersetzung | Adhkar | Kids-Vokabeln |
|---|---|---|---|---|
| en | Basis: 71.820 | Basis: 6.236 (100 %) | **Veröffentlicht:** 260/267 (97,4 %) | Basis: 73/73 |
| en-GB | — (0) | — (über en-Basis bedient) | — (über en-Pack bedient) | Basis: 73/73 |
| de | — (0) | Basis: 6.236 (100 %) | offen (Quelle: nur ar/en) | Basis: 73/73 |
| ar | — (0) | Originaltext (Basis) | Original (Basis, arabisch) | Basis: 73/73 |
| bg | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| bn | — (0) | **Veröffentlicht:** 6.236 | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| cs | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| da | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| el | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| es | — (0) | Basis: 6.236 (100 %) | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| fa | — (0) | **Veröffentlicht:** 6.236 | **Pack gebaut:** 237/267 (88,8 %), Quelle MuslimData (Apache-2.0); Upload + Manifest-Eintrag ausstehend | **Veröffentlicht:** 73/73 |
| fi | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| fr | — (0) | Basis: 6.236 (100 %) | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| he | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| hi | — (0) | **Veröffentlicht:** 6.236 | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| hr | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| hu | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| id | — (0) | **Veröffentlicht:** 6.236 | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| it | Basis: 5.935 | **Veröffentlicht:** 6.236 | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| ja | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| ko | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| ms | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| nl | — (0) | **Veröffentlicht:** 6.236 | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| no | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| pl | — (0) | **offen — Lizenz-Blocker** (Bielawski-Text existiert bei Tanzil, aber keine Weiterverbreitungs-Freigabe: Tanzil nur nicht-kommerziell ohne Redistribution; QuranEnc führt kein Polnisch; Phase-3-Prüfung 2026-12-29) | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| pt | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| ro | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| ru | — (0) | Basis: 6.236 (100 %) | **Pack gebaut:** 237/267 (88,8 %), Quelle MuslimData (Apache-2.0); Upload + Manifest-Eintrag ausstehend | **Veröffentlicht:** 73/73 |
| sk | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| sr | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| sv | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| sw | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| ta | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| te | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| th | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| tr | Basis: 9.215 | Basis: 6.236 (100 %) | offen (Quelle: nur ar/en) | Basis: 73/73 |
| uk | — (0) | **Pack gebaut:** 6.236 (100 %), Quelle QuranEnc (Jakubowytsch, Republication-Lizenz); Upload + Manifest-Eintrag ausstehend | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| ur | — (0) | **Veröffentlicht:** 6.236 | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| vi | — (0) | offen | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |
| zh | — (0) | **Veröffentlicht:** 6.236 | offen (Quelle: nur ar/en) | **Veröffentlicht:** 73/73 |

## Ehrliche Reste (Stufe 0)

- **Rezepte:** Inhalte existieren nur in en/tr/it (drei disjunkte
  Korpora, kein Gericht in zwei Sprachen). Alle anderen Sprachen sind
  Aufgabe der Stufe 1 (de/ar zuerst) und Stufe 2 — Erzeugung, nicht
  Beschaffung. Die App zeigt bis dahin ehrlich „keine Rezepte in
  dieser Sprache" statt Englisch zu unterschieben. Phase 3 hat die
  Erzeugungs-Pipeline + Beweis-Shards geliefert (s. o.); die
  Massen-Generierung wartet auf den Routen-Entscheid. Vor einem
  Massenlauf zusätzlich offen: Copy-through-Wächter im Shard-Lauf
  (Ziel == Quelle → Quarantäne) und eine einmalige Bereinigung der
  maschinell geparsten Zutaten-Basis (49.308 distinkte `unit`-Werte
  mit Wortfragmenten sind ein Quell-Artefakt).
- **Quran uk:** Pack aus QuranEnc gebaut (s. Phase 3), Upload +
  Manifest-Eintrag ausstehend. **Quran pl:** Keine Quelle mit
  Weiterverbreitungs-Freigabe für die Bielawski-Übersetzung —
  Tanzil führt sie, erlaubt aber nur nicht-kommerzielle Nutzung
  ohne Redistribution-Freigabe; QuranEnc führt kein Polnisch;
  quran.com-API ohne Datenlizenz; GitHub-Spiegel erben die
  Tanzil-Bedingung. Freigabe-Wege: Rechteinhaber-Erlaubnis oder
  bewusste Akzeptanz der Tanzil-Bedingung für das strikt
  nicht-kommerzielle LiveFlow. Keine Maschinenübersetzung als Ersatz.
- **Adhkar:** Die Hisn-al-Muslim-API liefert außer Arabisch nur
  Englisch (alle 40 App-Codes + 80 Alternativcodes geprüft: 404).
  7 von 267 englischen Items blieben ohne sichere Zuordnung ehrlich
  leer. Phase 3: fa + ru aus der lizenzsauberen MuslimData-Quelle
  (Apache-2.0) gebaut (je 237/267; Upload + Manifest-Eintrag
  ausstehend). 35 Sprachen bleiben offen — vorhandene Datensätze
  sind lizenz-/herkunftsseitig nicht sauber (u. a. quran-api-toon)
  oder existieren nicht.
- **Kids-Alphabet:** weiterhin nur 5/40 Sprachen (ar, de, en, es, fr)
  in der Basis-DB — nicht Teil der Stufe-0-Vervollständigung
  (dort nur Vokabeln 60/61 → 73).
- **Veröffentlichte Packs:** Alle 44 gebauten Sprach-DBs sind als
  tar.gz-Archive in den Familien-Releases `lang-quran-v1` (8 Assets),
  `lang-adhkar-v1` (1) und `lang-kids-v1` (35) veröffentlicht
  (Upload per GitHub-Web-UI, Größen auf den Release-Seiten geprüft)
  und mit `tools/langpacks/apply_pack_entries.py` ins echte Manifest
  übernommen (`manifest_version` 2026.12.28.4, databases-Kanal 1.1.0,
  52 Packs gesamt). Verifikation: echter Dart-Parser über alle
  52 Einträge fehlerfrei; Installations-Smoke-Test gegen die
  veröffentlichte Quelle (quran.fa von der Live-URL geladen,
  SHA-256/Größe = Manifest, über den echten PackInstaller
  installiert, ContentRepository routet 2:255 auf den Pack-Text —
  Ansarian, `actualLang=fa`, kein Fallback).
- **Surah-Namen** weiterhin nur ar + en/en_simple in der Basis-DB.

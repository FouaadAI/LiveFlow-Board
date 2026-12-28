# Sprachinhalte — Fortschritt (40 Sprachen × 4 Bereiche)

Stand: 2026-12-28 (Stufe 0 + Verpackung der Sprach-Packs). Quellen: Inventur
`liveflow-inhalts-sprachparitaet-inventur.md` (gemessene Bestände) und
Stufe-0-Bau `tools/langpacks/` (Staging `~/workspace/liveflow-lang-staging/`).

Legende: **Basis** = in den mitgelieferten Content-DBs vorhanden ·
**Pack gebaut** = Sprach-DB erzeugt, im Staging abgelegt, noch nicht im
Manifest/Release · **Pack verpackt** = Pack-Archiv (tar.gz) gebaut und
verifiziert, Manifest-Eintrag vorbereitet
(`tools/langpacks/pack_entries.json`), Release-Upload steht noch aus ·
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

## Fortschritts-Tabelle

| Sprache | Rezepte | Quran-Übersetzung | Adhkar | Kids-Vokabeln |
|---|---|---|---|---|
| en | Basis: 71.820 | Basis: 6.236 (100 %) | **Pack verpackt:** 260/267 (97,4 %) | Basis: 73/73 |
| en-GB | — (0) | — (über en-Basis bedient) | — (über en-Pack bedient) | Basis: 73/73 |
| de | — (0) | Basis: 6.236 (100 %) | offen (Quelle: nur ar/en) | Basis: 73/73 |
| ar | — (0) | Originaltext (Basis) | Original (Basis, arabisch) | Basis: 73/73 |
| bg | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| bn | — (0) | **Pack verpackt:** 6.236 | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| cs | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| da | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| el | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| es | — (0) | Basis: 6.236 (100 %) | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| fa | — (0) | **Pack verpackt:** 6.236 | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| fi | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| fr | — (0) | Basis: 6.236 (100 %) | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| he | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| hi | — (0) | **Pack verpackt:** 6.236 | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| hr | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| hu | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| id | — (0) | **Pack verpackt:** 6.236 | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| it | Basis: 5.935 | **Pack verpackt:** 6.236 | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| ja | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| ko | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| ms | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| nl | — (0) | **Pack verpackt:** 6.236 | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| no | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| pl | — (0) | **offen — keine offene Edition** (alquran.cloud fällt still auf die arabische Uthmani-Edition zurück; Beweis im Stufe-0-Bericht) | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| pt | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| ro | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| ru | — (0) | Basis: 6.236 (100 %) | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| sk | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| sr | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| sv | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| sw | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| ta | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| te | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| th | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| tr | Basis: 9.215 | Basis: 6.236 (100 %) | offen (Quelle: nur ar/en) | Basis: 73/73 |
| uk | — (0) | **offen — keine offene Edition** (alquran.cloud fällt still auf die arabische Uthmani-Edition zurück; Beweis im Stufe-0-Bericht) | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| ur | — (0) | **Pack verpackt:** 6.236 | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| vi | — (0) | offen | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |
| zh | — (0) | **Pack verpackt:** 6.236 | offen (Quelle: nur ar/en) | **Pack verpackt:** 73/73 |

## Ehrliche Reste (Stufe 0)

- **Rezepte:** Inhalte existieren nur in en/tr/it (drei disjunkte
  Korpora, kein Gericht in zwei Sprachen). Alle anderen Sprachen sind
  Aufgabe der Stufe 1 (de/ar zuerst) und Stufe 2 — Erzeugung, nicht
  Beschaffung. Die App zeigt bis dahin ehrlich „keine Rezepte in
  dieser Sprache" statt Englisch zu unterschieben.
- **Quran uk/pl:** Auf alquran.cloud existiert keine ukrainische oder
  polnische Übersetzungs-Edition (die API fällt still auf den
  arabischen Originaltext zurück — vom Werkzeug erkannt und verweigert).
  Offen, bis eine verifizierbare offene Edition eines anderen
  Anbieters freigegeben wird. Keine Maschinenübersetzung als Ersatz.
- **Adhkar:** Die Hisn-al-Muslim-API liefert außer Arabisch nur
  Englisch (alle anderen geprüften Codes: HTTP 404). 7 von 267
  englischen Items blieben ohne sichere Zuordnung ehrlich leer.
  Weitere Sprachen brauchen eine andere Quelle (Kategorie c).
- **Kids-Alphabet:** weiterhin nur 5/40 Sprachen (ar, de, en, es, fr)
  in der Basis-DB — nicht Teil der Stufe-0-Vervollständigung
  (dort nur Vokabeln 60/61 → 73).
- **Verpackte Packs:** Alle 44 gebauten Sprach-DBs sind als tar.gz-
  Archive gebaut und verifiziert (Staging `packs/`, Member-Hash =
  DB-Hash, integrity_check ok, Zeilenzählungen wie im Bau-Bericht).
  Die Manifest-Einträge sind fertig vorbereitet
  (`tools/langpacks/pack_entries.json`, 44 Einträge) und gegen den
  echten Dart-Parser validiert; ein Installations-Smoke-Test mit den
  echten Archiven (quran.fa, kids.bg) ist grün. **Noch nicht
  veröffentlicht:** Auf dieser VM existiert keine funktionierende
  Upload-Route für Release-Assets (der GitHub-Connector bietet keine
  Release-Erstellung/Asset-Uploads, `gh` ist nicht authentifiziert) —
  die drei Familien-Releases `lang-quran-v1`, `lang-adhkar-v1`,
  `lang-kids-v1` und die 44 Assets müssen per GitHub-Web-UI angelegt
  bzw. hochgeladen werden (exakte Liste: Bericht
  `liveflow-sprachpacks-veroeffentlichung.md` im Goal-Ordner +
  `tools/langpacks/README.md`). Erst danach werden die Einträge mit
  `tools/langpacks/apply_pack_entries.py` ins echte Manifest
  übernommen und als Commit gepusht — vorher zeigt die App keine
  Packs an, deren Downloads ins Leere laufen würden.
- **Surah-Namen** weiterhin nur ar + en/en_simple in der Basis-DB.

# 🧠 Preferences — Meine Arbeitsweise am LiveFlow Board

> Feststehende Präferenzen, aus der Praxis eines jeden großen Tasks gelernt. Neu gewonnene Präferenzen → unten anhängen. Diese Datei gilt **immer**, ohne dass sie erneut voll gelesen werden muss — verweise reicht.

## Kommunikation mit dem User

- Dokumente/Pläne für den User **auf Deutsch**; Code + Code-Kommentare auf Englisch.
- **Interaktiv bleiben:** bei Designdetails nachfragen, mit dem User planen, nicht nur Anweisungen abarbeiten (Muster aus dem v6-Task: „frage mich, bleib interaktiv").
- Ehrlich & kritisch: Komponenten hinterfragen, Alternativen rechnen, Kompromisse benennen — keine Aufblähung, jedes Detail muss begründen (slim, stabil, plan-tauglich).
- Kurze Antworten im Chat; gründliche Arbeit in Dateien/Beweisen.

## Verifikation & Beweise (aus M1–M8 gelernt)

- **Maße NIE aus Screenshots/Fotos nehmen** — nur DWG/STEP/Datenblatt (M1: 22 % daneben).
- Quellen-Klassifikation immer dabei: 🍀 verifiziert · 🟡 Annahme/Platzhalter · 🧮 berechnet · 📄 Dokument-Ref.
- Audit-Ergebnisse nur mit **exakten Koordinaten/Maßen + PNG-Beweis** (`enclosure/views/`) abhaken.
- CAD-Durchbrüche und Kollisionen per **Positionsexaktproben** (Zylinder-/Boxsonde am Punkt) prüfen — nicht Volumen-Intervalle (M6: OCC-Schein-Kollision).
- „Skript lief durch" ≠ Ziel erreicht: Zielzustand verifizieren, dann melden.

## FreeCAD / MCP-Handling

- Vor jedem `saveImage`/Ansicht-Export `FreeCAD.setActiveDocument(...)` setzen (sonst falsches Doc).
- `saveImage(file, w, h, background)` = 4 Argumente; `execute_code` GUI-Thread ~90 s → Ops splitten.
- STEP-Inhalt via `Part.Shape.read(path)` lesen, ohne das Doc zu schließen.
- MCP-Konfig: `.liveflow-mcp-servers.json`; mcp-printable braucht `mcp<2` (FastMCP).
- `.github/skills/` (~1400 Ordner) niemals grep/glob-en.

## Repo-Organisation

- Tests in `tests/`, pytest mit 80-%-Gate via `pyproject.toml`; bei Python-Änderungen klein starten (ein gezielter Test), nicht Full-Suite als Erstes.
- Konventionelle Commits (`feat:`/`fix:`/…) sobald git initialisiert ist; Co-authored-by-Trailer.
- Session-Speicher: Todos über SQL-Tabelle `todos`; große Tasks in Meilenstein-Todos zerlegen (38-Todos-Muster hat sich bewährt).
- **Milestone-Abchluss = Savepoint**: `SAVEPOINT_<datum>_<kontext>.md` im Repo-Root + Brain-Update (LEARNINGS append, PROJECT_STATE nachführen).

## Brain-Pflege (dieser Ordner)

- **Jede Brain-Datei ≤ 200 Zeilen** — danach: neue thematische Datei beginnen und im README-Index verlinken (Verteilungsprinzip, kein Monolith-Memory).
- Append-only: History wird nie gelöscht, nur nachgeführt.
- Neue Learnings/Präferenzen **anhängen** statt Datei neu schreiben; Nummern-Kohärenz (D#, M#) fortlaufend halten.
- Bei Sessionstart mit Arbeit am Repo: nur `PROJECT_STATE.md` + diesen Ordner-Index lesen, weiteres nach Bedarf via Links.

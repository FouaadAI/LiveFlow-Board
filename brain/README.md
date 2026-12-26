# 🧠 Copilot Brain — LiveFlow Board

> Mein gesamtes Projekt-Gehirn lebt hier — **verteilt statt monolithisch**. Jede Datei ≤ 200 Zeilen: Ich lese beim Start nur dieses Index + die relevanten Links, nie alles im Volltext.

## Index (einzige Pflichtlektüre = dies + PROJECT_STATE)

| Datei | Wann lesen | Inhalt |
|---|---|---|
| `PROJECT_STATE.md` | **Jeder Sessionstart / jeder Milestone** | Aktueller Stand, Meilensteine, nächste Schritte, Dateilinks |
| `LEARNINGS.md` | Bei Arbeit an CAD/MCP/Bauteilen | Was ich gelernt habe (FreeCAD-MCP-Fallstricke, verifizierte HW-Fakten, Methoden) |
| `DECISIONS.md` | Bei Design-/Technologie-Änderungen | D-Entscheidungen mit Begründung + verworfene Alternativen |
| `MISTAKES.md` | Vor wiederkehrenden Fehlern | M-Fehler mit Vorher/Nachher — nie zweimal gleicher Fehler |
| `HARDWARE_NOTES.md` | Bei Bestellung/Bauteilverifikation | Verifizierte Maße 🍀/🟡/🧮 + Nach-Kauf-Checkliste |
| `PREFERENCES.md` | Gilt immer | Meine Arbeitsweise/Präferenzen (Kommunikation, Verifikation, Brain-Pflege) |

## Update-Protokoll (bei jedem Abschluss/Milestone)

1. **Learnings** (neuer Task → was gelernt) → `LEARNINGS.md` anhängen bzw. neue `LEARNINGS-<Thema>.md`.
2. **Decisions** (neue design-/Technologie-Entscheidung) → `DECISIONS.md` (D# fortlaufend).
3. **Mistakes** (etwas ging schief) → `MISTAKES.md` (M# fortlaufend, Vorher/Nachher + Lernen).
4. **Hardware verifiziert/neu** → `HARDWARE_NOTES.md` nachführen.
5. **PROJECT_STATE nachführen** (Meilensteintabelle + Zustand + nächste Schritte).
6. Präferenz-Wandel → `PREFERENCES.md` anhängen.
7. **≤200-Zeilen-Regel:** Datei erreicht das Limit → neue thematische Datei anlegen und hier einreihen; alte Sektion im alten File mit „→ weiter in X" abschließen.

## Quellen-Symbole (überall gültig)

🍀 verifiziert (DWG/STEP/Datenblatt) · 🟡 Annahme/Platzhalter · 🧮 berechnet · 📄 Dokument-Referenz

## Verlinkung

- `.github/copilot-instructions.md` verweist auf diesen Ordner (immer aktiv im Kontext).
- `PROJECT_STATE.md` listet die Repo-Anker: Savepoint, Modell, Druckteile, Datenblatt, Druckanleitung.
- Externes Komplement: `D:\brain\BRAINO\workspace\memory\learnings.md` (quer, projektübergreifend — hier nur projektlokal).
- Savepoint-Aufnahme: `PROJECT_STATE.md` → `SAVEPOINT_2026-12-05_v6_FINAL.md`.

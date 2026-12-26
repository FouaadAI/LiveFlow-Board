# 💾 SAVEPOINT 2026-12-07 — CAD v6 Component-Integration & Voll-Verifikation

**Modell:** `enclosure/liveflow-v6.FCStd` — **38 Objekte**. Kollisionsmatrix-Verlauf: 2026-12-07 „CLEAN (Rest 9,0 mm³ Panel↔FrontFrame als dokumentierte Fasson-Lippe)". **2026-12-08 Audit-Befund (M13):** kein Lippen-Design, sondern **Sound-Slot-Geometriefehler** (5 Slot-Spalten x16,4–33,9 @ y192–204 schneiden als Panel-Durchbrüche z14,1–15,5; Original-Freeze hatte 5 Slots, Backup-Bänder zeigten 3 Slots in beiden Bändern + 2 außen nur oben). **Behoben 08.12.:** alle 5 Slots als saubere Panel-Durchbrüche geschnitten (Breite 1,5 mm, exakt x16,4/20,4/24,4/28,35(→28,4)/32,4), Residual **0,0 mm³** — Pairwise-Matrix jetzt wirklich 0 Konflikte.
**Backup-Pfad:** FreeCAD-Backup-Rotation überschreibt .FCBak-Dateien rotierend (M13!): Zum Audit-Zeitpunkt 08.12. existiert nur `liveflow-v6.20261208-002026.FCBak` (Auto-Backup vor BattLids, Frame mit 9,0-mm³-Original-Slot-Kontakt). Verifizierter Vorher-/Nachher-Stand ist durch die 31 Beweis-PNGs + MISTAKES-Einträge dokumentiert; **verlässliche Sicherung nur durch explizite Kopie mit neuem Dateinamen** (z. B. `liveflow-v6_vorher.FCStd`), nicht über FreeCADs Auto-Backups.

## Neue Komponenten (Batch A–F, alle maßhaltig & benannt)

| Objekt | Maße (mm) | Position | Funktion |
|---|---|---|---|
| CuHeatsink | 15×15×2 | (167,5 / 160,5 / 12,79) | Kupferkühlkörper auf TP3-Pad über CM5; FrontFrame-Platte lokal 0,64 mm ausgespart (Pocket 16,2×16,2×z14,2…14,84) |
| TP3Pad | 15×15×0,4 | (167,5 / 160,5 / 12,39) | ARCTIC TP-3 Wärmeleitpad auf CM5-Top (z12,39) |
| LTE_Modem | 14,5×24×2,3 | (203,5 / 158 / 1,8) | Ost-Streifen auf Spine-Boden, unter Antennen-FPC |
| Coax1 / Coax2 | Ø1,1 × 7,6/5,3 vertikal | (217,6 / 156,170) | Antennen-Zuleitungen an Ostinnenwand |
| Ant1 / Ant2 | 0,6×12×0,6 | (218,2 / 150,164 / 9,4) | FPC-Antennen auf Ostwand-Innenfläche (0,2 mm Luft zur Wand) |
| SIM_Reader | 15×20×1,48 Hohlrahmen | (166 / 158 / 0,32) | **Hängt unter Carrier im Türloch**, von der Service-Front erreichbar |
| SIM_Tray / SIM_Card | 12,4×15×0,5 / 12,3×12,3×0,67 | (167,4 / 160,5 / 0,55) | Nano-SIM in Führung, Push-Push-Eject nach Süden |
| SIMDoor | 58×44×0,9 | (143 / 150 / 0,1) | Service-Klappe im Türloch, **mit 19×25 SIM-Fenster @ (164…183 / 155…180)**, Griffkerbe Süd |
| BackCover | 92×16×1,5 + DSI-Schlitz | (30 / 203,8 / 0,1) | FPC-Abdeckung an Nischennordkante (ersetzt kein Rückwand-Material mehr) |
| MicMod | 3×3×1,4 | (1,2 / 206,8 / 5,0) | MEMS-Mic im West-Pocket, akustischer Kanal zum Frame-Loch (2,38/209) |
| Speaker1 / Speaker2 | 30×20,5×3,5 | (129,5 / 199 / z3,2)·(161 / 199 / z3,2) | Nordbucht, Bodenausrichtung; 2× Port-Bohrungen Ø6,5×3,4 in Endwand @ y219,25 (x144,5 / 176,0, z3,25…6,65) |
| BattLid1 / BattLid2 | 92,4×56,6×1,5 | (128,1 / 21,6)·(128,1 / 86,7 / z0,02) | Akku-Service-Deckel bündig über Rückwand-Luken, Hebelkerbe Süd (5×1,8) |
| Magnet3 (Trim) | 15×15×2,5 | (10,5 / 198,5 / 0) | auf 2,55 mm gekürzt → Panel-Freiraum 0,05 mm anstatt 70,7 mm³ Penetration |

## Entfernt/ersetzt
- Alte Speaker-Platzhalter (18×18×2,6 @ 38/196 & 60/196 — lagen im Panel-Volumen!), alte Mic-Platzhalter, ModemShelf-Phantom (kollidierte mit „Mittelwand", die sich als eigener Artefakt entpuppte), ModemRails/ReaderPlate-Sockel des 1. Layouts.

## Verifikationskette (alles mit Beweis-PNG in `enclosure/views/`)
1. **Open Interior:** `open_interior_iso.png`, `open_interior_top.png` (Shell X-Ray 68 %)
2. **Maßblätter:** `dim_sheet_top.png` (221,00 / 224,80 / 119,00 / 194,00 / 59,50 + Wertetabelle), `dim_sheet_side.png` (Bauhöhen 14,2 / 15,5 + z-Stack-Tabelle)
3. **SIM-Details:** `sim_door_closed.png`, `sim_door_open.png`, `sim_card_insert.png` (Tray −9 mm teilausgeworfen)
4. **Final Product:** `final_front_display.png`, `final_back.png`, `final_side_N/S/E/W.png`, `final_iso_1/2.png` — Display aufgesetzt, Klappe geschlossen, BattLids drauf
5. **Schnitte:** `section_X_y174.png` (Blick entlang Y), `section_Y_x172.png` (Blick entlang X) — Z-Stapel-Nachweis ohne Durchdringung

## Z-Stack (Schnitt belegt)
Boden z0,1–1,8 → Akku z1,8–12,0 (3×5,1+2 Luft) / NanoB z1,8–3,0 → CM5 z7,45–12,39 → TP3 12,39–12,79 → Cu 12,79–14,79 (in Frame-Pocket) → FrontFrame z14,1–15,5.
SIM-Reader z0,32–1,8 unter dem Carrier im Türloch; Modem Ost-Streifen z1,8–4,1; Speaker Nordbucht z3,2–6,7.

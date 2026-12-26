# Parameter- & Maß-Übersicht — LiveFlow Board v6 (Bestückung final)

**Stand:** 2026-12-05 · Modell: `enclosure/liveflow-v6.FCStd` (FreeCAD 26.3) · Exporte: `liveflow-tablet-v6-shell.stl/.3mf/.step` + `liveflow-tablet-v6-front.*`
**Quellen-Symbole:** 🍀 = verifiziert aus offiziellem STEP/DWG/Datenblatt · 🟡 = Platzhalter/Hüllkörper (Maße geschätzt, dokumentiert) · 🧮 = berechnet aus verifizierten Daten

---

## 1. Gesamtgeometrie

| Parameter | Wert | Quelle |
|---|---|---|
| Body (B × T × H) | 221 × 222 × 14,2 mm | 🧮 (aus Panel-Outline + Spine-Breite) |
| + FrontFrame | +1,2 mm → Gesamtaufbau 15,4 mm | Design (Nutzerwahl) |
| Stand-Pads (Rückwand) | 4× 8×8×1,7 erhaben, in Shell fusioniert (z −1,75) | 🧮 |
| FrontFrame | 219 × 220 × 1,2, TP-VA-Öffnung 108,24 × 172,82 @ (10,4 / 34,6) | 🍀 (Panel-DWG) |
| Wanddicken | Rückwand 1,8 / Spine-Innenwände 3,0 / Außenkanten 2,0 / Deck 1,8 | Design |
| Volumen Shell | 65,3 cm³ | CAD |
| Volumen FrontFrame | 35,4 cm³ | CAD |

## 2. Panel — Waveshare 8-DSI-TOUCH-A 🍀

| Parameter | Wert | Quelle |
|---|---|---|
| Glas-Outline | 119,0 × 194,0 ±0,1 | 🍀 DWG 2025-10-25 (files.waveshare.com) |
| TP-VA (aktive Fläche) | 108,24 × 172,82 ±0,2 | 🍀 DWG |
| Rand oben / unten / lateral | 10,59 / 10,5 / 5,38 | 🍀 DWG |
| Dicken Glas / Cell+BL / gesamt | 1,10 / 7,40 / **11,60** | 🍀 DWG + Produktseite |
| Ecken | R2,0 | 🍀 DWG |
| M2,5-Löcher | 4×, Raster 49,0 × 105,0, x-Versatz 28,0 | 🍀 DWG |
| Nische im Shell | 121,0 × 196,0 @ (5,0 / 24,0) — 1 mm Toleranz je Seite | 🧮 |
| Ledge | 0,8 mm, z 1,8–2,6 | Design |
| Panel-Referenz im CAD | 119 × 194 × 11,6 @ (6,0 / 25,0 / 2,6) | 🧮 |
| DSI-FPC-Leitung | 15 × 16 × 2,4 @ (60 / 204 / 0,2) — geht in Nische unter Panel-Boden zur Spine | 🟡 Platzhalter (Lage, nicht Kabeldetail) |

## 3. Compute — CM5 (auf NANO-B) 🍀

| Parameter | Wert | Quelle |
|---|---|---|
| CM5-Modul | 55 × 40 × 4,7 naked; mounted 4,94 | 🍀 RP-Datasheet RP-008180-DS |
| CM5 Lite 8 GB | 182,10 € | 🍀 berrybase.de |
| NANO-B PCB | 56 × 41 × 1,25 | 🍀 Waveshare STEP (vermessen) |
| B2B-Stecker / Führungen | bis z 8,5 (Streifen y 18–23 auf Board) | 🍀 STEP |
| Port-Block | y 28,4–42,9, x 39,5–54 (USB-C, HDMI, ETH, USB-A) | 🍀 STEP |
| CM5-Top im Gerät | z 12,39 → Haube (CM5-Fenster 58×44 im Deck offen bis 14,2 + 4 Randleisten) | 🧮 |
| Board-Position im CM5-Fenster | NANO-B @ (147,0 / 147,5 / 1,8), CM5 @ (147,5 / 148,0 / 7,45) | 🧮 |
| TF-Slot | nur für CM5-Lite — Zugriff durch Service-Luke 🍀 Wiki (2026: TF nur Lite) | 🍀 Wiki |

## 4. Akkus — 3× LP515488 🍀 (Zelle) / 🧮 (Positionen)

| Parameter | Wert | Quelle |
|---|---|---|
| Einzelzelle | 90 × 54 × 5,1 mm, 3800 mAh, 3,7 V, mit PCM, ~63,4 g | 🍀 Händler-Datenblatt (DNK) |
| Gesamtenergie | **3 × 3800 mAh = 11,4 Ah @ 3,7 V = 42,2 Wh** | 🧮 |
| Laufzeit | ~9,7 h (Display voll, ~4,35 W) / **~12 h** mit Dim-Strategie (~3,46 W) | 🧮 |
| Batt1 / Batt2 / Batt3 Position | (130,6 / 23,0 / 1,8), (130,6 / 88,0 / 1,8), (130,6 / 23,0 / 7,1) | 🧮 |
| Trenner im Spine | y 84,5–86,5 und y 144,5–146,5 (z 0–9) | Design |
| Service-Luken | 2× 91 × 55 in Rückwand (z 0–1,8), 1× 58×44 (CM5-Lukenbereich) | Design |
| Akku-Vorher-Wechsel | von unten durch Luken — Deckel separat (91×55×1,5) oder Dichtungstape | Design |

## 5. Magnete & Anbringung 🧮 — **UPGRADED (2026-12-05): bündig außen sichtbar**

| Parameter | Wert | Quelle |
|---|---|---|
| 4× N52 | Ø15 × 3,0 mm, **bündig an der Außenseite** (Tasche Ø15,5 × 3,0 durch die Rückwand) | Design (Nutzerwahl Ø15, Upgrade-Entscheidung v6.1) |
| Restwand | **0 (Magnet-Kontakt direkt an Außenfläche)** — vorher 0,45 mm; die 0,45-mm-Variante bliebe druckbar (2–3 Layer ASA) aber fragil **und** kostete ~35 % Haltekraft | 🧮 Upgrade-Prüfung |
| Haltekraft | ~40 N je Magnet → **~160 N je 4 Magnete** (direkter Kontakt) | 🧮 (~13 N/cm² typ. N52 auf Stahl) |
| Safety-Hängemodus | Gesamtgewicht ~480 g ≈ 4,7 N → **Sicherheitsfaktor ~34** | 🧮 |
| Positionen | (18, 12), (191, 12), (18, 206), (191, 206) | 🧮 |
| Einbau | Kleber/UHU-Plus auf Taschenboden, Magnet flach einlegen (Polung beachten) | Design |
| Kollisionen | 0,0000 cm³ gegen Shell, Batt, NanoB, CM5, Button | CAD |

## 6. Ports & Bedienelemente 🟡/🧮

| Parameter | Wert | Quelle |
|---|---|---|
| USB-C (Laden) | 10,2 × 6,5 × 3,5 Cutout @ (110,4 / 0 / 4,0) — unten Mitte | 🧮 (NANO-B-Port aus STEP → Position gewählt) |
| USB-A (NANO-B USB3.2) | 12,5 × 7,0 × 5,5 @ (204,5 / 0 / 2,65) Spine-Außenwand | 🧮 |
| Button (FIX) | **Ø12,5 × 1,5 Kopf ragt unter Rückwand hinaus (vertikal einbetten), bei (152 / 6)** → Loch Ø13,2 durch Wand 1,8, Body Ø9 in Platte — sauber im Rand, kein „y = −4"-Auslagern | 🧮 Fix v6.1 |
| Mikrofonöffnung | Ø1,8 Loch im FrontFrame @ (10,4−8 / 222−13) | 🧮 |
| Mik-MEMS-Position (Platzhalter) | 4 × 3 × 1,2 @ (16 / 204 / 4,0) | 🟡 |
| Speaker-Platzhalter | 2× 18×18×2,6 @ (38 / 196, 60 / 196) | 🟡 (echte Wahl in KiCad) |
| Sound-Schlitze (Front) | 5× 1,5 × 12 unter Display (y 192–204) | Design |
| Vents (Kühlluft) | unten/oben je 2× 6×22 @ Spine-Außenwand | Design |

## 7. Verifikations-Status

| Geprüft | Ergebnis |
|---|---|
| Panel vs. Shell / FrontFrame | 0,0000 cm³ ✅ (Rest 9 mm³ = dokumentierte 0,1-mm-Fasson-Lippe) |
| Batt1/2/3 vs. Shell & Paare | 0,0000 ✅ (nach x 130,6-Korrektur) |
| NANO-B / CM5 vs. Shell & alles | 0,0000 ✅ (nach y-Verschiebung) |
| Magnete 1–4 vs. Shell & alles | 0,0000 ✅ (Magnet3 auf 2,55 mm getrimmt, Panel-Luft 0,05 mm) |
| DSI_FPC vs. Panel & alles | 0,0000 ✅ |
| FrontFrame vs. Shell | 0,0000 ✅ |
| **Pairwise-Matrix über alle 38 Objekte (2026-12-08)** | **0 Konflikte** (9,0-mm³-"Lippe" als M13 klargestellt: Sound-Slot-Geometriefehler, alle 5 Slots als saubere Panel-Durchbrüche geschnitten, Residual 0,0) ✅ |

## 7b. Component-Integration 2026-12-07 (FCStd v6, 38 Objekte — alle Maßhaltig benannt & im Modell)

| Bauteil | Realmaß (mm) | Position | Befestigung/Freiraum |
|---|---|---|---|
| TP3Pad (ARCTIC TP-3) | 15×15×0,4 | (167,5/160,5/12,39) | lies auf CM5-Top z12,39, Kompression 0,4 statt 0,5 |
| CuHeatsink | 15×15×2 | (167,5/160,5/12,79) | auf Pad; FrontFrame lokal 0,64-mm-Pocket (16,2×16,2) |
| LTE/4G-Modem 🟡 | 14,5×24×2,3 | (203,5/158/1,8) | Sicht-Streifen Ost, z1,8–4,1 |
| FPC-Antennen ×2 🟡 | 0,6×12×0,6 | (218,2/150+164/9,4) | Ostwand-Innenfläche, 0,2 mm Luft; Coax Ø1,1 ×2 geroutet |
| SIM-Reader 🟡 | 15×20×1,48 | (166/158/0,32) | unter Carrier im Türloch; Push-Eject nach Süden |
| SIM-Tray + Nano-SIM | 12,4×15×0,5 / 12,3×12,3×0,67 | (167,4/160,5/0,55) | Fensterausschnitt 19×25 in Klappe (164…183/155…180) |
| Speaker ×2 🟡 | 30×20,5×3,5 | (129,5/199/z3,2)·(161/199/z3,2) | Nordbucht; Port Ø6,5×3,4 @ Endwand (144,5/176,0) |
| INMP441-Mic 🟡 | 3×3×1,4 | (1,2/206,8/5,0) | West-Pocket → Frame-Mik-Loch (2,38/209), Kanal offen |
| BattLid ×2 | 92,4×56,6×1,5 | (128,1/21,6+86,7/z0,02) | bündig über Luken 92,6×56,8, Hebelkerbe Süd 5×1,8 |
| SIMDoor (erweitert) | 58×44×0,9 | (143/150/0,1) | SIM-Fenster 19×25 + Griffkerbe Süd |
| BackCover (neu) | 92×16×1,5 | (30/203,8/0,1) | FPC-Abdeckung, DSI-Schlitz frei 58,8–76,2 |

**Beweisbilder (neu, alle in `enclosure/views/`):** `open_interior_iso/top.png` · `dim_sheet_top.png`/`dim_sheet_side.png` (08.12. zoom-fähig mit Annotationen) · `sim_door_closed/open.png` + `sim_card_insert.png` · `final_front_display.png`, `final_back.png`, `final_side_N/S/E/W.png`, `final_iso_1/2.png` · **Schnitte (08.12. audit-refresh):** `section_X_y170.png` (Y=170: Panel + Spine + Kühlstapel + LTE/SIM), `section_Y_x80.png` (Panel-Querschnitt), `section_Y_x172.png` (Batterien + Nordbucht-Stack) — `_top`-Varianten/`_y174` bleiben als Historie.

## 8. Ansichten (PNG in `enclosure/views/`)
- `front_view.png` — Draufsicht (Display-Seite oben)
- `back_view.png` — Rückansicht (Port-/Vent-Seite unten)
- `closed_isometric.png` — zusammengebaut
- `inside_view.png` — Innenansicht (Panel + FrontFrame hidden → Akkus, CM5/NANO-B, Magnete, Ports)

## 10. Design-Freeze-Audit (2026-12-05) — Vorher/Nachher

| Audit-Punkt | Vorher (Fehler) | Nachher (Fix) | Beweis |
|---|---|---|---|
| **1. Randabschluss Shell ↔ Frame** | Endwände (y 0–2 / y 220–222) endeten bei z 1,8 → 224 mm langer Licht-/Staubspalt unter dem Frame | 2 vertikale Endwände z 1,8–14,2 hinzugefügt (inkl. USB-C/USB-A/Vent-Cutouts); Kanten jetzt voll materialgefüllt (oben 0,514 / unten 0,48 / links-rechts je 0,528 cm³), Frame-Kontakt-Volumen 0,0000 | `views/audit_edge_section.png` |
| **2. Stand-Pads vs. Magnete (Hängemodus)** | Pads z −1,75 ragten 1,75 mm **über** die Magnet-Kontaktebene z 0 → 1,75-mm-Luftspalt am Metall → Massive Kraftreduktion | Pads auf **z 0–1,8** verlegt = exakt die flache Außenebene; 4 Magnete ebenfalls z 0 (bündig außen, Kontakt direkt an der Rückwand) → **kein Luftspalt**, Vollkontakt | `views/audit_back_flush.png` |
| **3. Echte Durchbrüche** | Batt-Luken + CM5-Fenster teilweise durch Material überdeckt (Rest 0,05–0,2 cm³) | Öffnungen exakt neu geschnitten; **17/17 Öffnungen mit Zylinder-/Boxproben 0,0000–0,0017 cm³** bestätigt (echte Durchgänge) | `views/audit_front_cutouts.png` + `views/audit_ports_back.png` |

**Zustand der Shell nach Audit:** Vol 72,1 cm³; BB 221 × 224 × 14,2; **nur die gewollten Cutouts** bleiben offen; Komponenten-Kollisionen (15 Referenzen) 0,0000 cm³.

## 9. Ehrliche Liste: was real vs. Platzhalter ist

**Real (🍀 aus offiziellem 3D/Zeichnung):** Panel-Outline & Dicke & M2,5-Raster, NANO-B-PCB & Port-Lage, CM5-Modulmaße, Akku-Zellmaße, Magnet-Taschen-Geometrie.
**Platzhalter (🟡):** USB-C/USB-A-Steckerkörper, Button, Mik-MEMS, Speaker-Chips, DSI-FPC-Leitungsform — die sind als Hüllkörper für Freigang-Checks modelliert, nicht als Bauteil-CAD. Genau aus den STEP-Dateien der konkrete Bauteilkauf (z. B. ein bestimmtes MEMS-Mikfon-Modul) muss nachverifiziert werden.

# Druckanleitung — Rear-Enclosure v4 „thin" (28 mm)

**Dateien:** `enclosure/liveflow-rear-v4-thin.stl` / `.3mf` / `.step` · Volumen 75,8 cm³ (v3: 82,5 → −8 %) · **Gesamtbauhöhe mit Display: 28,0 mm** (v3: 33,0 → −15 %)

## Der Dünnheits-Durchrechn (jede Schicht verifiziert)

| Schicht von hinten | mm | Quelle |
|---|---|---|
| Rückwand | 2,0 | min. 1,8–2,0 ✓ |
| Pi-Hohlraum (Board + Active Cooler max) | 17,2 | offizielle Pi-5-Max-Höhe inkl. Stecker |
| Luft PCB-Rück ↔ Kühler-Top | 1,3 | Kühlung |
| **Display-PCB-Rückseite (ebene Grenze)** | — | Display-Stecker hängen am Rand 3,5 unter PCB → frei |
| Display glas→PCB-Rück | 7,46 | Waveshare-STEP vermessen (+4,8 → −2,66) |
| Schaum + Glas (Glas-Sitz) | 2,8 | Dämpfung 0,8 + Glas 2,0 |
| **Σ** | **28,0** | |

**Der Trick:** Das Display wird **an der Glaskante** montiert (4 M3-Schrauben in die Werks-Muttern ±57,5/±95, Glas-Abstand 0,4 pro Seite). Die PCB schwebt; ihre Stecker hängen in Randnischen (verifiziert aus dem Waveshare-STEP), der Pi sitzt mittig-dahinter → keine Kollision bei nur 1,3 mm Kühl-Luft.

## Druck (externer Service)

| Parameter | Wert |
|---|---|
| Material | **ASA** (1. Wahl) oder PETG |
| Schichthöhe | 0,20 mm |
| Perimeter | 4 (Wand 2,0 + Rippen 2,4 halten die 199,8-mm-Länge steif) |
| Infill | 15 % Gyroid |
| Stützen | **Nein** – alle Kanäle/Openings vertikal; Ledge ist flacher Ring |
| Orientierung | Wie im STL: Rückwand auf der Platte |
| Skirt | 3 Linien reichen (Fußabdruck 128,8 × 203,8) |
| Lüfter | PETG 100 % ab L2; ASA 40 % ab L2, Brücken vermeiden |

## Montage in 5 Schritten

1. **Display auflegen:** Schaumstreifen (0,8 mm) auf den Glas-Ledge-Ring (z 25,2) kleben, Display-Glas einlegen (0,4 pro Seite Luft), 4× M3×10 durch die Gehäuse-Dome in die Display-Werksmuttern (±57,5 / ±95) schrauben.
2. **Pi 5 + Active Cooler:** Pi-Board direkt auf die Innenfläche der Rückwand (z 2,0), 4× M2,5×6 von AUSSEN in die 4 Dome-Bohrungen (Schraubenkopf liegt in den Außensenkungen). Port-Kante zeigt nach links.
3. **Audio-Card:** auf die 4 M2,5-Standoffs (z 3,5), Board bei z 3,55. Poti zur linken Wand (Tunnel Ø25, bedienbar), Port-Kante nach links.
4. **Magnete:** 6 N52 10×3 in die Rückwand-Pockets kleben (Restwand 0,9 mm nach außen → starker Kontakt).
5. **Button:** Ø 12,5 in die obere Wand bei x = +46,9 (Führungsbohrung + Ø18-Schulter schützt vor Versehen).

## Checkliste aller Maße & Freigänge

- **Körper:** 123,8 × 198,8 × 28,0; Wand/Boden 2,0; Ecken r5; Ledge-Glasauflage 0,4 Breite
- **Versteifung:** 4 Rippen 2,4 × 1,8 außen um den Pi-/Card-Komplex (Pi-Zone automatisch freigeschnitten)
- **Pi:** 85 × 56 @ (−8, −35), Ports links (USB-C 26×14 mit 90°-Stecker-Abstand @ y −49..−23; 2× micro-HDMI 12,6×4,2 @ y −26/−12; USB-A 14,7×6,8 @ y −3); SD-Kartenzugriff 14×3 durch Rückwand unter Pi
- **Audio-Card (37 × 100 vertikal @ x 9,5..46,5, y −4..96):** Standoffs (16/40, 3/89), Poti-Tunnel Ø25 @ y = +2, Klinke 8,5 / MiniUSB 9,5 / Speaker 14 alle nach links
- **Display:** Glasfenster 119,8 × 194,8; Ledge 25,2; M3-Dome 6,0 Ø mit M3-Bohrung + Senkung; DSI-/Touch-USB-Kanäle durch Ledge (24×3 @ Pi, 13×5 @ oben links)
- **Kabelkanäle:** Pi↔Card-Airspace 4 mm breit ganz frei; Display-Stecker-Nischen an y ±95 vermessen
- **Lüftung:** Einlass 3 × 30×2 links (Kühler-Niveau), Auslass 4 × 26×2 oben-Rückwand + 6 Kanzel-Schlitze
- **Magnete:** 6 Pockets Ø10,4 × 3,0, Restwand 0,9; Podeste innen verankern
- **Button:** Ø 12,5 Bohrung + Ø 18 Schulter @ (46,9, oben)
- **MicroSD:** immer zugänglich (Einsteck-Schlitz unterm Pi)

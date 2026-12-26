# Druckanleitung — LiveFlow Board Gehäuse

**Modelle:** `enclosure/liveflow-enclosure.stl` + `enclosure/liveflow-enclosure.3mf` (beide druckfertig; STEP auf Anfrage)

## Empfehlung Druckservice

| Parameter | Wert | Begründung |
|---|---|---|
| Material | **ASA** (1. Wahl) oder PETG | ASA: UV- + hitzebeständig (Display + Pi wärmen), matte Oberfläche. PETG: günstig, zäh, ausreichend für Innenbetrieb. |
| Schichthöhe | 0,20 mm | saubere Magnetsitz-Kanten |
| Wandstärke | 3 Perimeter (≈ 1,2 mm @ 0,4 Düse) + Modellwand 2,5 mm | |
| Infill | 15–20 % Gyroid | Magnetsitze brauchen kein Vollmaterial |
| Stützen | **Nein** (v1-Design ist stützenfrei: offene Rückseite, alle Ausschnitte vertikal) | |
| Orientierung | **Öffnung nach oben** — so wie das STL liegt | Front (Display-Ausschnitt) zeigt nach oben → keine Stützen im Fenster |
| Brim/Skirt | Skirt 3 Linien | |
| Kühllüfter | 100 % ab Layer 2 | ASA: 30–50 %, langsamere Bridges vermeiden |

## Wichtige Maße

- Außenmaß: **123 × 185 × 26 mm**
- Wände 2,5 mm, Boden 2,5 mm
- Display-Ausschnitt 108 × 166 mm (8″-IPS-Frontglas + Rand)
- Button-Loch Ø 12 mm (oben rechts, 12 mm vom Rand)
- USB-C 9,2 × 4 mm + Klinkenbuchse Ø 6,8 mm (Unterseite Frontwand)
- 4× Magnetsitz Ø 10,4 × 3,2 mm (N52 10×3 + Clearance 0,2 mm)
- 4× Pi 5-Standoffs Ø 6 × 5 mm (M2,5-Schrauben, Bohrung im Boden fräsen/bohren möglich)
- 6× Lüftungsschlitze 30 × 1,8 mm (Rückwand oben, hinter Pi)

## Nachbearbeitung

1. **Magnete N52 10×3 mm** mit Sekundenkleber (oder Heißkleber) in die Sitze — Polung prüfen! Alle 4 Pole müssen gleich zeigen (Haftfront).
2. Button: 12-mm-Taster (z. B. E-Switch TL3330) von hinten einsetzen, mit Mutter sichern.
3. Pi 5 + Waveshare USB-Audio-Codec auf Standoffs schrauben (M2,5×6).
4. Display (8″ DSI) mit Klebepad in den Fensterrahmen setzen, Flachkabel zum Pi führen.
5. Magnet-Polung: Gehäuse soll an metallischen Oberflächen (z. B. Magnetleiste) halten. Alternativ 4× flache Metallscheiben ins Pult kleben.

## Kosten-Schätzung (externer Druck, PETG)

- Materialbedarf: ≈ 38,5 cm³ × 1,25 g/cm³ ≈ **48 g** + Skirt ≈ 50 g
- Druckzeit (0,2 mm, 20 % Infill): ca. **2,5–3,5 h** @ 100 mm/s
- Servicepreis typisch: 8–15 € (Craftcloud/JLC3DP PETG)

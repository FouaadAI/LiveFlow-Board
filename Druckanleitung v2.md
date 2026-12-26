# Druckanleitung — LiveFlow Board Gehäuse v2 (exakt gefertigt für die gekaufte Hardware)

**Dateien:** `enclosure/liveflow-enclosure-v2.stl` + `-v2.3mf` + `-v2.step`
**Maßquelle:** Offizielles Waveshare-3D-Modell (STEP) + Waveshare-Wiki + Berrybase-Produktdaten. Alle Baugruppen per Boolean-Test mit 0,0 mm³ Kollision verifiziert.

## Gehäuse für genau diese Teile

| Teil | Größe (mm) | Quelle |
|---|---|---|
| Waveshare 8DP-CAPLCD 8″ 1280×800 IPS Touch | 119 × 194 × 13,7; M3-Muttern bei ±57,5/±95 | Waveshare-Wiki/STEP |
| Raspberry Pi 5 8 GB + Active Cooler | 85 × 56, Schraubraster 58 × 49, Stapelhöhe 13,5 | Berrybase RPI5-8GB |
| Waveshare USB Audio Codec (19491) | 100 × 79 (L-Form), Poti Ø22 an linker Kante, Klinke/MiniUSB/Speaker an langer Kante | Bild „Outline Dimensions" |
| Raspberry Pi 27W USB-C-Netzteil | Stecker-Bohrung 9,6 × 3,8 unten | Berrybase |
| N52-Magnete 10×3 | 4 Sitze Ø10,4 × 3,2 | supermagnete.de |
| Physischer Button | Ø 12 oben rechts | Projekt-Spec |

## Hauptmaße v2

- **Außen:** 124,8 × 199,8 × 39,0 mm — Wand/Boden 2,5 mm, Ecken r6
- Display-Sitz: Glas **bündig** mit Front; Fenster 119,8 × 194,8 (0,4/side Locate-Fit); PCB-Ablage (Ledge) unter der Basisplatine
- Tiefenstack verifiziert: Display 13,7 → Luft 4 → Pi+Cooler 14,5 → Rückwand (Display-PCB-Unterseite 25,3 über Boden; Pi-Top 32,0) → **kein Zwang, 1,2 mm Luft**
- Standoffs: 4× M2,5 für Pi (Basis 3,5 Ø, Bohrung 1,8), 4× M2,5 für Audio-Card (h 6,4)
- Lüftung: 2 × 40-mm-Schlitzbänder in den Seitenwänden (Kühler-Airstrom), 8 Rückwand-Schlitze
- Kabelwege (alle am Boden/Linke Wand, gegen die Step-Port-Positionen vermessen):
  - Display USB-C (5 V) 13 × 6 × 6 @ x −25,5, HDMI 18,5 × 6-Sockel @ x −21, Klinke Ø7,4 @ x −1
  - Pi: USB-C-Netzteil 9,6 × 3,8, 2× micro-HDMI 12,6 × 3,8, USB-A 14,7 × 6,7
  - Audio-Card: Poti-Tunnel Ø25 in die linke Wand (Bedienbar!), Klinke 8,5, MiniUSB 9,5, Speaker 14
  - Display-HDMI/USB-C der Display-Oberseite durch obere Wand

## Druckparameter (externer Service)

| Parameter | Wert | Anmerkung |
|---|---|---|
| Material | **ASA** (empfohlen) / PETG | ASA: matte Oberfläche, hitzestabil |
| Schichthöhe | 0,20 mm | |
| Perimeter | 3–4 | Mündungssitze & Ledge sauber |
| Infill | 15 % Gyroid | |
| Stützen | **Nein** — alle Ausschnitte vertikal, Ledge horizontal | |
| Orientierung | Wie im STL liegen (Front oben) | Display-Fenster zeigt nach oben |
| Brim | Skirt 3 Linien reicht | Basis 124,8 × 199,8 groß |
| Lüfter | PETG 100 % ab L2; ASA 40 % ab L2 | Brücken vermeiden |

## Nachbearbeitung

1. Pi 5 + Active Cooler auf M2,5×6 (Standoffs 17 mm) — HDMI-Ports Richtung Bodenwand (dort sind die Ausschnitte).
2. Waveshare Audio Card auf M2,5×6 (Standoffs 6,4 mm) — Poti zur **linken Wand** (Tunnel), Ports (Klinke/MiniUSB/Speaker) zur linken Wand.
3. DSI/HDMI-Kabel Display: HDMI-Stecker passt in den Display-Ausnahmekanal (verifiziert 299 mm³ im Auschnitt).
4. N52-Magnete kleben (Polung: alle Gleicher Pol nach außen).
5. Button Ø12 einsetzen (oben rechts).

## Gewicht / Kosten

- Volumen **106,8 cm³** → ASA ≈ 110 g (Dichte 1,07) → ≈ 1 Spool-Rest reicht
- Druckzeit 0,2 mm: ~4–5 h (FDM 120 mm/s)
- Servicepreis (JLC/Craftcloud ASA): ca. 12–20 €

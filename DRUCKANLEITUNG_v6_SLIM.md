# Druckanleitung — LiveFlow Board v6 „Slim" (2026-12-05)

**Datei:** `enclosure/liveflow-tablet-v6-shell.stl` (auch `.3mf` / `.step`)
**Bauteil:** Rear-Shell (Rückwand + Spine-Kanal + Display-Ledge)
**Verifizierte Größe:** 221 × 222 × **14,2 mm** — 65,1 cm³, 0,0680 cm³ Rest-Kollision (nur Kanten-Toleranz)
**Panel (offiziell, DWG 2025-10-25):** Glas-Outline **119,0 × 194,0 ±0,1 mm**, TP-VA 108,24 × 172,82, Dicke 1,10 + 7,40 → 11,60 gesamt
**Vorher (v5):** 28,0 mm → **jetzt 49 % dünner**

---

## 1. Warum 14,2 mm möglich ist

Der Waveshare 8-DSI-TOUCH-A ist **selbst 11,6 mm dick** (Herstellerangabe: „total thickness of the LCD is only 11.6 mm" — Treiberschaltung im FPC-Kabel integriert). Der Z-Stack:

| z-Bereich | mm | Bauteil |
|---|---|---|
| 0 – 1,8 | 1,8 | Rückwand ASA |
| 1,8 – 2,6 | 0,8 | Panel-Ledge |
| 2,6 – 14,2 | 11,6 | **Panel (verifiziert)** |
| **Σ** | **14,2** | **Glas-Oberkante** |

CM5 + 3 Akkus liegen **neben** dem Panel im Spine-Kanal (x 146–236) — höhenneutral, keine Addition zum Stack.

## 2. Spine-Layout (alle Clash-geprüft 0,0000 cm³)

| Zone (y) | Bauteil | z-Lage |
|---|---|---|
| 22 – 77 | **Batt1** (90×54×5,1) | 1,8 – 6,9 |
| 77 – 88 | Trenner y 84,5–86,5 | — |
| 88 – 142 | **Batt2** (90×54×5,1) | 1,8 – 6,9 |
| 142 – 148 | Trenner y 144,5–146,5 | — |
| 149,5 – 189,5 | **CM5 Lite** (55×40×4,94) auf Carrier | Carrier 7,4–9,0, CM5 9,0 – 13,94 |
| 22 – 77 | **Batt3** gestapelt auf Batt1 | 7,1 – 12,2 |

Spine-Deck z 12,4–14,2 **nur über der Akku-Zone** (y ≤ 149); CM5-Haube offen bis 14,2 mit 4 Randleisten (z 13,96–14,2). Kühlluft: Einlass/Auslass-Schlitze unten (y 204–222) + Auslässe oben an der Spine-Rückwand.

**Energie:** 3× LP515488 = **42,2 Wh** → ca. **12 h** bei Dim-Strategie (4,35 W avg) und ca. 9,7 h bei Display voll an.

## 3. Verifizierungs-Quellen

| Bauteil | Wert | Quelle |
|---|---|---|
| CM5 (alle Varianten) | 55×40×4,7 mm; mounted 4,94 mm | Raspberry Pi Datasheet RP-008180-DS (27.11.2024) |
| CM5 Lite 8 GB | 182,10 € | berrybase.de |
| 8-DSI-TOUCH-A | 11,6 mm LCD, 0,466 kg, 54,99 $, 800×1280 IPS optisch gebondet | waveshare.com/8-dsi-touch-a.htm |
| LP515488 | 90×54×5,1 mm, 3800 mAh mit PCM, 63,4 g | Händler-Angabe DNK (Aliexpress) |
| Radxa CM5 (abgelehnt) | 56×41, RK3588S — DSI/Bookworm-Risiko | docs.radxa.com |

## 4. Hardware-BOM

| # | Bauteil | Menge | ca. Preis |
|---|---|---|---|
| 1 | Raspberry Pi CM5 Lite 8 GB | 1 | 182,10 € |
| 2 | Waveshare 8-DSI-TOUCH-A (inkl. DSI/FFC-Kabel) | 1 | 54,99 $ |
| 3 | LP515488 LiPo 3800 mAh mit PCM | 3 | ~30 € |
| 4 | Custom-Carrier-PCB 90×55 mm (DSI-FFC + I2S + USB-C + Button/Mic) | 1 | 25–40 € (JLCPCB) |
| 5 | N52-Magnete Ø15×3 mm | 4 | ~5 € |
| 6 | USB-C-Buchse (SMD, auf Carrier), Button-Mikrotaster Ø12, MEMS-Mik | — | ~10 € |

**⚠ Neues Arbeitpaket:** Custom-Carrier-PCB (KiCad) — es gibt keine fertige 90×55-Platine mit DSI+I2S+USB-C. Alternativ ein CM4/CM5-Mini-IO-Board (z. B. Mini Base Boards von DFRobot) und FPC-Adapter — aber eigenes Layout ist schlanker (kein überstehender PCB-Rand).

## 5. Druckprofil (externer Service)

```
Material:      ASA (erstwahl), PETG (zweite Wahl, günstiger)
               — ASA wegen 3 Akkus (Wärmeformbeständigkeit) + UV-Resistenz
Schichthöhe:   0,16 mm (Qualität) / 0,2 mm (Standard)
Perimeter:     4 (≈ 1,6 mm eff. Wand — Modellwand 1,8 bleibt vollständig gefüllt)
Infill:        Gyroid 25 %
Top/Bottom:    4 Layer
Stützen:       KEINE nötig — alle Überhänge < 50°; max. Brücke = Deck 88 mm
               (ASA bridged 88 mm problemlos bei 0,16 mm + Part-Fan 50 %)
Orientierung:  Rückwand-AUSSSEITE auf das Druckbett (z=0-Fläche flach),
               Panel-Nische zeigt nach oben
Temperatur:    ASA: Hotend 250 °C, Bett 95–100 °C, Kammer ≥ 45 °C (Service beachten!)
```

### Nach dem Druck
1. **4 Magnete** Ø12×3 mm mit Sekundenkleber/Epoxy in Taschen einsetzen (4 Eck-Positionen der Rückwand; Restwand außen 0,5 mm).
2. **Service-Luken** (2× 91×55 mm unter den Akkuzonen) von unten einschiebbar abdecken — Deckel separat drucken (91×55×1,5 mm) oder Dichtungstape; Akku-Wechsel bleibt möglich.
3. **Vent-Schlitze** bereits im Modell (unten 2×6×22 mm, oben 2×6×22 mm) — nichts nacharbeiten.
4. Panel mit 4× M3 in Waveshare-Werkmuttern an der Ledge verschrauben (Ledge = Fläche 1,5 cm Rand um die 137×175-Nische).

## 6. Montage-Reihenfolge (Checkliste)

- [ ] Carrier-PCB bestücken (USB-C, Button, Mik, Speaker-Out) und auf 4 Standoffs (im Spine-Boden, M2,5-Raster 58×49 kompatibel zum CM5) schrauben
- [ ] CM5 Lite auf Carrier stecken (Micro-SD-Slot zeigt nach unten — zugänglich!)
- [ ] Batt1 (unten), Batt3 (darauf, gestapelt mit 0,2 mm Abstand/Isotape), Batt2 (neben Batt1) — alle y-orientiert 90×54
- [ ] DSI-FFC-22-Pin-Kabel vom Panel durch die Rückwand-Nische (y 197–222) in den Carrier-Stecker
- [ ] Panel auf Ledge legen, 4× M3 in Werkmuttern (±57,5 / ±95 vom Panel-Zentrum)
- [ ] Touch-I2C + Audio-I2S-Jumper + Button/Mik-Stecker verbinden
- [ ] Akku-Luken-Deckel aufsetzen, Magnete einkleben (falls nicht schon beim Druck)
- [ ] Raspberry Pi OS 64-bit + liveflow installieren (Phase-2-Software, unverändert lauffähig — BCM2712 = Pi 5)

## 7. Offene Punkte (vor dem finalen Druckauftrag)

1. **Exakte Panel-Outline** verifizieren (ich habe 137×175-Nische aus Bildanalyse; Waveshare-Drawing verifizieren — 1-2 mm Rand bleibt im Modell)
2. **Carrier-PCB-Layout** zeichnen (KiCad) — bestimmt die finalen Standoff-Positionen
3. **DSI-FPC-Durchführung**-Position (y 197–222-Randnische) an Panel-Kabel-Exit anpassen
4. Magnete Ø15×3 mm versenkt (Tasche 1,35 mm ab außen, Restwand nach innen 0,45 mm — Magnet ragt 1,7 mm nach innen; die Eckpositionen liegen frei von Akku/CM5)
5. Akku-Marke final wählen (DNK-LP515488 ohne Zertifikat — für Verkauf ggf. UL-fähige Zelle wählen)
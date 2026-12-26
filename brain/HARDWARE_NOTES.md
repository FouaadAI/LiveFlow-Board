# 🧠 Hardware Notes — Verifizierte Maße & Quellen

> Alle verifizierten Bauteilmaße des v6-Designs. Symbole: 🍀 verifiziert (DWG/STEP) · 🟡 Platzhalter/Annahme · 🧮 berechnet.

## Display

| Parameter | Wert | Quelle |
|---|---|---|
| Modell | Waveshare **8-DSI-TOUCH-A** (8" IPS, 800×1280) | 🍀 |
| Glas (aktives Bauteil) | 119,0 × 194,0 ± 0,1 mm | 🍀 Waveshare-DWG 25.10.2025 |
| TP-VA (Touch-Active-Area) | 108,24 × 172,82 mm | 🍀 DWG |
| Dicke | 1,10 (Glas) + 7,40 (Modul) = **11,60 mm** | 🍀 DWG |
| Front-Ausschnitt im Frame | TP-VA-basiert; **FrontFrame 221 × 222 × 1,4 mm** (z 14,1–15,5, 36,2 cm³, CAD-Verifikation 08.12.) | 🧮 CAD |
| Referenzbild | `enclosure/panel-outline-page.png` | 📄 |

## Compute

| Parameter | Wert | Quelle |
|---|---|---|
| Modul | Raspberry Pi **CM5 Lite 8 GB** (BCM2712) | 🍀 |
| Modul-Maße | 55 × 40 × 4,7 mm (mounted 4,94) | 🍀 |
| Carrier | WaveShare **CM5-NANO-B**: PCB 56 × 41 × 1,25 | 🍀 |
| Ports-Lage (NANO-B) | y 28–43; B2B z 8,5 | 🍀 |
| Preis | 182,10 € (CM5 Lite 8 GB) | 🍀 |
| Custom Carrier (Planzelle) | KiCad 90 × 55 | 🟡 offen |

## Energie

| Parameter | Wert | Quelle |
|---|---|---|
| Zelle | **LP515488** Pouch, 3800 mAh @ 3,7 V | 🍀 |
| Stückzahl | 3 (parallel) + PCM | 🧮 |
| Gesamtkapazität | **42,2 Wh** (11 400 mAh) | 🧮 (M2-Korrektur) |
| Laufzeit | 9,7 h Vollbetrieb / ~12 h dim | 🧮 |
| Sicherheit | UL2054-Zertifizierung beim Kauf fordern | 🟡 |

## Magnete & Montage

| Parameter | Wert | Quelle |
|---|---|---|
| Magnete | 4× N52 Neodym **Ø15 × 3 mm** | 🟡 Produktwahl |
| Taschen im Shell | Ø15,5 × 3,0 mm, bündig außen | 🧮 |
| Haltekraft (Gesamt) | ~160 N, Safety-Factor ≈ 34 | 🧮 |
| Stand-Pads | 4× auf z0–1,8 (gemeinsame Ebene mit Magneten) | 🧮 (M3-Korrektur) |
| Button | (152, 8), Loch Ø13,2, Kopf versenkt z0,3–1,8 | 🧮 |

## Ports & Audio

| Parameter | Wert | Quelle |
|---|---|---|
| Lade | USB-C 27 W, unten-seitlich, 90°-Stecker-Freiraum | 🧮 |
| USB-A | offen, Rückseite | 🧮 |
| Lautsprecher | 5× Slots 1,5 × 12 mm im Frame-Steg y209–217 | 🧮 |
| Position unter Display | unter TP-VA-Ende y = 207,42 | 🍀 (aus Panel-DWG) |
| Mikrofon | Ø1,8 mm im FrontFrame; konkrete MEMS-Pickups 🟡 | 🟡 |
| Lautsprecher-Chips | 🟡 Platzhalter (Hüllkörper) | 🟡 |

## 🟡 Nach-Kauf-Checkliste (Hüllkörper → echte STEP)

1. USB-C-Stecker (Lade) — konkrete Steckerform
2. USB-A-Steckerform
3. Button-Hüllkörper — realer Taster
4. Mik-MEMS-Modul
5. Lautsprecher-Chips (Modell + STEP)
6. DSI-FPC-Kabelverlauf
7. BMS/PCM-Platinenform

## Gehäuse (Kernmaße v6)

| Teil | Maße | Volumen |
|---|---|---|
| `ShellV6` | 221 × 224,8 × 14,2 | 71,9 cm³ |
| `FrontFrame` | 221 × 222 × 1,4 (z 14,1–15,5) | 36,2 cm³ |
| Gesamt | 14,2 mm (+Frame 15,5) | — |

## CAD-Integration Stand 2026-12-07 (liveflow-v6.FCStd, 38 Objekte, kollisionsfrei)

| Bauteil | Realmaß (mm) | Position (x/y/z) | Status |
|---|---|---|---|
| CuHeatsink (Kupfer) | 15×15×2 | 167,5/160,5/12,79 | Hüllkörper exakt auf TP3-Pad, Frame-Pocket 0,64 mm lokal geschnitten |
| TP3Pad (ARCTIC TP-3) | 15×15×0,4 | 167,5/160,5/12,39 | real (Datenblatt-Dicke 0,5, hier 0,4 als Montagekompression) |
| LTE/4G-Modem | 14,5×24×2,3 | 203,5/158/1,8 | Hüllkörper (echtes Modul z. B. SIM7600-Klasse nachkaufen) |
| FPC-Antennen ×2 | 0,6×12×0,6 | 218,2/150+164/9,4 | Ostwand-Innenfläche, 0,2 mm Luft; Coax Ø1,1 vertikal geroutet |
| SIM-Reader (Push-Push) | 15×20×1,48 | 166/158/0,32 | hängt unter Carrier im Service-Türloch, Eject nach Süden |
| SIM-Tray/Nano-SIM | 12,4×15×0,5 / 12,3×12,3×0,67 | 167,4/160,5/0,55 | Fenster 19×25 in Klappe @ (164…183/155…180) |
| Speaker ×2 | 30×20,5×3,5 | 129,5/199/z3,2 · 161/199/z3,2 | Nordbucht, Port-Bohrung Ø6,5×3,4 @ Endwand (144,5/176,0, z3,25–6,65) |
| MEMS-Mic (INMP441-Klasse) | 3×3×1,4 | 1,2/206,8/5,0 | West-Pocket, akust. Kanal → Frame-Loch (2,38/209) |
| BattLid ×2 | 92,4×56,6×1,5 | 128,1/21,6+86,7/z0,02 | bündig über Rückwand-Luken 92,6×56,8, Hebelkerbe Süd |
| SIMDoor (erweitert) | 58×44×0,9+Kerbe | 143/150/0,1 | SIM-Fenster 19×25, Griffkerbe Süd 3×3 |
| BackCover (neu) | 92×16×1,5+DSI-Schlitz | 30/203,8/0,1 | FPC-Abdeckung an Nischennordkante |

**Offen für Bestell-Verifizierung (🟡-Rest):** Modem-Step, FPC-Antennen-Step, Push-Push-Reader-Step, Speaker-Step (SH-1,25-4P-Anschlusslage), INMP441-Breakout-Step — vor KiCad-Freigabe gegen echte STEP-Dateien tauschen (siehe Checkliste oben).

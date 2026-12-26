# Slim-Redesign v5 — Tablet-Stil, 28 mm, 8-10 h Akku

**Dateien:** `enclosure/liveflow-tablet-v5-shell.stl/.3mf/.step` (67 cm³) + `liveflow-tablet-v5-powerpack.*` (15,7 cm³, Akkuaufnahme) — Boolean-Verifizierung: alle Bauteile 0,0 mm³ Kollision.

## 1. Compute-Empfehlung (recherchiert, Quellen im Report)

| Kandidat | Idle/Last (W) | Größe/Gewicht | Whisper tiny (10-s-Audio) | Kivy + Whisper + Piper gleichzeitig |
|---|---|---|---|---|
| **Pi 5 8GB (Gewinner)** | 3,0 / 8,8 | 85×56×17,2 (mit Active Cooler), 47 g | **~2–3 s** (whisper.cpp/faster-whisper) | ✅ ja (RAM frei) |
| Pi Zero 2 W | 0,6 / 1,4 | 65×30×5, 10 g | 6–12 s (ext., unbestätigt) | ❌ nein (512 MB: Stack 550–700 MB > RAM; Kivy allein 65 % CPU) |
| CM5 Lite + Mini-Carrier | ≈ Pi 5 | 55×40×4,7 Modul → **<10 mm möglich** | ≈ Pi 5 | ✅ ja — aber Custom-Carrier-Arbeit ($30–60 + FPC) |
| Orange/Radxa Zero 3W | 2 / 6,6 | kompakt | keine Benchmarks | unsicher (Panfrost/DSI-Bringup-Risiko) |

**Empfehlung: Raspberry Pi 5 8GB + Active Cooler** — der Plan trägt komfortabel; die Dicke wird vom Kühler bestimmt (17,2 mm Stack → Tablet 28 mm). Falls später <15 mm gewünscht: **CM5-Lite-Carrier-Upgrade als Pfad**, gleiche Software.

## 2. Energiebudget (Profil: Display an 12 min/h @30%, STT+TTS 2 min/h, Wi-Fi 1,5 min/h)

| Posten | Pi 5 | Zero 2 W (Referenz) |
|---|---|---|
| CPU idle 58 min × 3,0 W | 174 W·min | 34,8 |
| STT/TTS-Bursts | 5 | 1,2 |
| Display an | 24 | 24 |
| Display aus (0,3 W) | 14,4 | 14,4 |
| Wi-Fi | 0,45 | 0,45 |
| **Ø** | **≈3,7 W** | 1,27 W |

**Akku:** 10 h × 3,7 W ≈ 30 Wh / (90 % Wirkgrad × 20 % DoD-Reserve) → **≈9.500–10.500 mAh** ⇒ **2× LP805080 (3,7 V / 4000 mAh / 8×50×82,5 mm / ~72 g je)** parallel ⇒ **29,6 Wh ≈ 8–9 h real**, 10 h mit Stripping (Display 10 % statt 20 %).
**Laden:** TP4056+DW01-Klasse (26×17 mm, ~2 g, 1 A ≈ 4 h) oder BQ25896 + 9 V-PD (2 A ≈ 2,5 h) — im PowerPack.
**Thermik:** Akku-Band sitzt in der unteren Rückwand-Front, **1,5 mm Luft + Acrylgitter als Trenngitter** vom Kühler-Abgas (Kühler bleibt bei ≤45 °C im Idle, Fan läuft selten).

## 3. Slim-Prüfung je Komponente

| Komponente | Entscheidung (Slim) | Begründung |
|---|---|---|
| Display | Waveshare 8DP-CAPLCD (194×119×13,7, 406 g) montiert an 4 werksseitigen M3-Muttern; Glas auf 0,6 mm Schaum | Kein zusätzliche Rahmen; 100 % Waveshare-Vermaßung |
| Audio | **MAX98357A I2S-Amp (18×18×2,6) + 2× Mini-Lautsprecher 15×30×4 + MEMS-Mikro (INMP441-Klasse)** statt dem großen USB-Codec-Board | −40 g / −12 mm Dicke; 2×2,3 W reicht; Mikro an linker Wand (max. Abstand zum Kühler-Auslass) |
| Button | Ø 12,5 in obere Wand @ x+46,9; Ø-18-Schulter (2 mm Lippe) schützt vor Versehen | 1 Klick = Aufwecken + Listen |
| USB-C | 26×14-Ausschnitt unten-links (90°-Stecker berücksichtigt) + Ladeport im PowerPack | 1 Kabel für Laden, 1 für Netz |
| Magnete | 4 Pockets Ø10,4, Restwand 0,9 mm | 4 reichen (v3 hatte 6) |
| Kühlung | EINLASS 3× 26×1,8 links, AUSLASS 4× 24×1,8 oben; Fan läuft im Idle-Alltag meist nicht | Pi 5 ≤45 °C idle; +5–10 °C im geschlossenen Tablet |
| microSD | Zugriffs-Schlitz 14×3 unter dem Pi | tauschbar ohne Zerlegung |

## 4. Gehäuse-Konzept (Tablet-Stil)

- **Shell:** 123,8 × 198,8 × 28,0, Wand 1,8, Ecken r4,5; Front vollständig offen — Glas wird die Front (Schaum 0,6 dazwischen; kein Glas-Plastik-Kontakt); Display an M3-Dome; PCB-Standoff-Fenster an den 4 Ecken der Rückwand.
- **PowerPack:** separates 9,4 mm-Band unten am Rücken (Hohlbox 15,7 cm³): 2 LiPo + BMS + USB-C-Ladebuchse + Lüftungsschlitz (Kabel-Pass in der Shell).
- Gesamtgestalt **wie ein Tablet**: 28 mm Kern + 9,4 mm Akku-Keil unten; 4 Magnet-Pockets halten es an Metallflächen, Auflagefläche = PowerPack-Front.

## 5. Offene Annahmen (vor dem Druck zu fixieren)

1. **Display-Modell endgültig**: 8DP-CAPLCD (HDMI, 4 W, 406 g, onboard 2×2,3 W Speaker-Out!) vs. DSI-Variante `8-DSI-TOUCH-A` (kein Extra-5V-Kabel, slimmer). Die Speaker-Out-Schiene des HDMI-Modells könnte die MAX98357-Platine **komplett ersetzen** → spart nochmal 2 g/2,6 mm.
2. **Akkugröße bestätigen**: 2× 4000 mAh reichen 8–9 h; für garantierte 10 h → 10.000 mAh (+40 g) oder Profil-Stripping.
3. **Ladegeschwindigkeit**: TP4056 1 A (~4 h) vs. BQ25896 2 A (~2,5 h).
4. **Mic-Position** (links vorne vs. oben Mitte) — erst nach einem Geräusch-Test mit Ventilation final fixieren.
5. **Kivy vs. Leicht-GUI** auf dem Endsystem — bei 8-GB-Pi eine Form-Sache; bei Zero-Fallback relevant.
6. **USB-C-Mikro für Mikrofon-Ausweichlösung** (statt MEMS-I2S), falls EMV-Probleme auftreten.
7. **Ventil-Position** — erste Druckversion testen, dann fixieren.

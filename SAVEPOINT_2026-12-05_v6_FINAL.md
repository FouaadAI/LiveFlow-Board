# LiveFlow v6 — SAVEPOINT 2026-12-05 15:08 (druckfinal)

**Status: DESIGN-FREEZE REACHED ✅** — Modell druckfinal, alle Audits bestanden.
FCStd: `enclosure/liveflow-v6.FCStd` (99,8 KB, FreeCAD 26.3, Dokumente: `liveflow-v6` + `NanoBRef`)

---

## 1. Modellzustand (`liveflow-v6.FCStd`)

**Zu druckende Teile (2):**
| Objekt | Größe | Vol | Hinweis |
|---|---|---|---|
| ShellV6 | 221 × 224 × 14,2 mm | 72,1 cm³ | Rückwand + Spine + Endwände + alle Cutouts |
| FrontFrame | 221 × 222 × 1,2 mm (z 14,2–15,4) | ~35 cm³ | TP-VA-Öffnung + 5 Slots + Mik-Loch |

**Nur Referenzen (NICHT drucken, 15 Objekte):** Panel (119×194×11,6 @ z2,6), Batt1–3 (LP515488 88,4×54×5,1 @ x130,6, gestapelt y23 / y88), NanoB (56×41×1,25 @ y147,5), CM5 (55×40×4,94 @ y148/z7,45→top 12,39), Magnet1–4 (Ø15×3 bündig z0 @ (18,12)(191,12)(18,206)(191,206)), USB_C, USB_A, Button (versenkt z0,3–1,8 @ (152,8)), Speaker1–2, Mic, DSI_FPC.

## 2. Diese Session korrigierte Punkte (chronologisch)

1. **NANO-B statt fiktivem Geekworm-Board** — offizielles Wiki + STEP verifiziert (55×41 PCB, Ports y28–43 an x39–54). CM5-Top real 12,39 → CM5-Fenster im Deck offen bis 14,2 + Haube.
2. **Panel-Outline ECHT verifiziert** (offizielle Waveshare-DWG 2025-10-25): Glas 119×194 (vorher 137×175 falsch!), TP-VA 108,24×172,82, Dicke 1,10+7,40=11,60, M2,5-Raster 49/105. → Nische 121×196 @ (5,24), Body 221×222.
3. **USB-A-Bohrung** (13×5) in Spine-Außenwand ergänzt (Nutzerwunsch).
4. **FrontFrame** (Bezel B, 1,2 mm erhaben, Glasschutz für Screen-down).
5. **Stand-Pads** 4× 8×8 in Shell fusioniert.
6. **Bestückung komplettiert** (17 Komponenten) + Kollisions-Iterat­ionen bis **0,0000 cm³ überall** — u. a. Magnete 3/4 y196→206, Batt x130,6, NANO-B y147,5, DSI-FPC in Nische, Button-Lock-Umsetzung.
7. **Magnet-Upgrade auf „bündig außen"**: 0,45-mm-Restwand als fragil/−35 % Kraft bewertet → Tasche Ø15,5×3 durch, Kontaktfläche direkt an Metallebene, ~160 N gesamt (SF ≈ 34).
8. **Energie konsistent**: 3×3800 mAh = 11,4 Ah = **42,2 Wh** → ~9,7 h voll / ~12 h dim.
9. **Design-Freeze-Audit (3 Beweise):**
   - Endwände fehlten oben unten → 224-mm-Lichtspalt → 2 vertikale Endwände z1,8–14,2 mit Port/Vent-Cuts nachgerüstet
   - Pads z−1,75 vs Magnete z0 Hängemodus-Luftspalt → Pads auf z0–1,8 = flache Ebene, kein Spalt
   - 17/17 Durchbrüche per Exaktproben verifiziert (Batt-Luken + CM5-Fenster waren verdeckt → neu geschnitten)
10. **Pre-Print-Fixes:** Button versenkt (z0,3, XY(152,8), Kopf nicht außerhalb der Platte), 5 Sound-Slots von y192–204 (in VA-Zone) → **y209–217** (unterer Steg), alle echte Cuts (0,0003 pro Slot).

## 3. Dateien (druckreif)

- `enclosure/liveflow-tablet-v6-shell.stl/.3mf/.step` — **ShellV6 druckdatei**
- `enclosure/liveflow-tablet-v6-front.stl/.3mf/.step` — **FrontFrame druckdatei**
- `enclosure/liveflow-v6.FCStd` — Hauptmodell
- `enclosure/panel-outline-page.png` — Panel-DWG-Bild (Referenz)
- `enclosure/views/` — 10 PNGs: front/back/closed/inside + 4 audit_ beweise (edge_section, back_flush, front_cutouts, ports_back) + front_view/back_flush (final)
- `PARAMETER_UEBERSICHT_v6.md` — vollständiges Datenblatt m. Quellen 🍀/🟡/🧮 + Audit-Vorher/Nachher (Abschn. 10)
- `DRUCKANLEITUNG_v6_SLIM.md` — Druckprofil (ASA, 0,16/0,2, kein Support) + Montage-Checkliste

## 4. Was bleibt offen (nach Savepoint, bewusst verschoben)

- **Bestellung Hardware** (Nutzer: „Hardware noch nicht bereit"): CM5 Lite 8 GB 182,10 €, 8-DSI-TOUCH-A 54,99 $, 3× LP515488, N52 Ø15×3, NANO-B
- **KiCad Custom-Carrier** (Option A parallel zur NANO-B-Prototyp-Lösung)
- **Zertifizierte Akkuzelle** für Serienprodukt (Prototyp mit PCM-Variante)
- **Exakte Bauteil-CADs** (USB-C/USB-A/Button/ Mik/Speaker sind Hüllkörper 🟡 — nach STEP-Verifizierung des konkreten Bauteils austauschen)

## 5. Nächste sinnvolle Schritte (nach Savepoint)

1. Druckauftrag Shell + Front (Dateien sind vollständig)
2. Panel/NANO-B/Akku-Bestellung an diesem feststehenden Design
3. Prototyp-Aufbau nach `DRUCKANLEITUNG_v6_SLIM.md` Montage-Checkliste
4. Software-Phase 3/4 (OpenRouter + Wetter/Nachrichten-Intents) — Nahtstellen in `liveflow/intents.py` + `brain_openrouter.py` vorbereitet

---
*Savepoint automatisch erstellt — Workspace konsistent, alle Todos done (37/37).*

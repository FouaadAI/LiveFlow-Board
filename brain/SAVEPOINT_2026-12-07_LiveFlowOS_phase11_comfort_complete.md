# SAVEPOINT_2026-12-07_LiveFlowOS_phase11_comfort_complete

## Wiederaufnahme-Anchor (alles grün — danach folgt die FreeCAD-Session)

### Stand
- **Test-Status: 1138/1138 PASSED** (58,5 s, isolierte DBs, echte storage/*.db unberührt — verifiziert: checkpoints 0, diary 0, quick_check ok × 4, kein scribe_board.db im Prod-Storage)
- Phase 11 (Flexible Lautstärke- & Komfort-Steuerung) vollständig umgesetzt + alle Doku-Dateien synchron.

### Phase-11-Lieferumfang
| Baustein | Datei | Tests |
|---|---|---|
| Volume-Kern: relative Schritte (fine/coarse/strong), verlustfreies Mute, aktiver Kanal, adjust() | `audio/volume_profiles.py` | 28 (volume) |
| 9 Router-Intents + Parameter-Extraktion + Prioritätsdisambiguierung | `core/fast_router.py` | 33 (volume) |
| Ctrl+Alt+↑/↓ + F8-Shortcuts + TwoFingerGestures | `core/shortcuts.py` | 14 (volume) |
| 3 UI-Routen + Quick-Control-Schublade (Auto-Close, AJAX-only) + 2-Finger-Listener | `ui/server.py` | 22 (volume) |
| 14 i18n-Keys (volume.*) | `modules/i18n.py` | 13 (parity) |
| Doku (§5i Reference, Phase 11 Workflow, §7 ptompt, Overview, PROJECT_STATE, LEARNINGS) | 6 Dateien | — |

### Neue UI-Routen (Phase 11)
- `GET /api/volume` (Kanal-Zustände + aktiver Kanal + gesprochener Status)
- `POST /api/volume/adjust` (action set/up/down/mute/unmute/toggle, strength fine/coarse/strong, channel oder auto, media_active-Kontext)
- `POST /api/volume/channel` (op state/set/mute/unmute/toggle_mute — Whitelist)

### Bedienung (Phase 11, ohne Zusatz-Hardware-Tasten)
- **Sprache:** „lauter" / „leiser" / „ein bisschen lauter" (fine) / „deutlich leiser" (strong) / „Lautstärke auf X %" / „stumm"/„Ton aus" / „Ton wieder an" / „Koran lauter" / „Wecker lautlos" / „Zurück" / „Startseite" / „Display aus" / „Schrift größer/kleiner" / „Theme wechseln" / „Alles stoppen"
- **Touch:** 2-Finger-Wisch vertikal = Lautstärke ±, horizontal = Zurück; Quick-Control-Schublade via Topbar-Tip (Slider je Kanal + Stumm + Schnellaktionen), einklappend bei 6-s-Idle/Außen-Tap
- **Tastatur:** Ctrl+Alt+↑/↓, F8 (= Stumm-Toggle)

### Laufbefehle (Wiederaufnahme)
```powershell
Set-Location 'D:\brain\Documents\LiveFlow Board'
$env:PYTHONUTF8='1'
D:\anaconda3\python.exe -m pytest tests -q --basetemp=D:\lftmprun11 -p no:cacheprovider --no-cov
```
Erwartet: 1138 passed.

### NÄCHSTER SCHRITT: FreeCAD-Session (separater Design-Lauf)
1. Bauraumprüfung v6-Gehäuse inkl. SIM-/Modem-Layout (4G-Modul-Position, Push-Push-SIM-Zugang, Antennenfreifläche) — Software-Vertrag bereit (`core/modem_manager.py` + Diagnostics `modem_view`)
2. 🟡-Marken aus `setup/pi_image.py` gegen `brain/HARDWARE_NOTES.md` verifizieren
3. Mik-Modul-Variante (INMP441 vs. USB-Codec) festlegen
4. DSI-FPC-Routing, Magnete/Stand-Pads physisch prüfen

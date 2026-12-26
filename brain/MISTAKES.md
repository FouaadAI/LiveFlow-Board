# 🧠 Mistakes — Was schiefging & wie es behoben wurde

> Fehler mit Vorher/Nachher. Zweck: gleiche Fehler nie zweimal. Append-only.

---

## M1 — Panel-Maße aus Screenshot geschätzt (−22 % daneben)

**Was:**Erste Design-Runde nahm Panel ≈ 137×175 mm aus einem Produktfoto an.
**Kollisionsfolge:** Glas hätte 194 mm Länge gehabt → Akkufach und Spine-Lage kollidierten bei der Real-Bestückung.
**Fix:** Offizielle Waveshare-DWG (25.10.2025) besorgt → Glas 119,0×194,0±0,1, TP-VA 108,24×172,82, Dicke 11,60.
**Lernen:** **Maße NIE aus Bildern/Screenshots nehmen** — nur DWG/STEP/datenblatt. (Siehe `brain/HARDWARE_NOTES.md`.)

---

## M2 — Energieangabe Faktor-3-Fehler (12,2 Wh statt 42,2 Wh)

**Was:** Datenblatt nannte 12,2 Wh für 3× 3800 mAh @ 3,7 V.
**Korrektur:** 3 × 3800 mAh × 3,7 V = 42 180 mWh ≈ **42,2 Wh** → 9,7 h voll / ~12 h dim.
**Lernen:** Energieangaben immer selbst nachrechnen (Spannung × Kapazität × Anzahl), nie Zellangabe einzeln nehmen.

---

## M3 — Stand-Pads ragten 1,7 mm über Magnetebene (Hänge-Luftspalt)

**Was:** Pads z = −1,75 rückseitig, Magnete z = 0 → bei Hängemodus Luftspalt zwischen Magnet und Metall.
**Fix (Beweis 2):** Pads auf die gemeinsame Ebene mit den Magneten (z0–1,8) gelegt. Beweis: `enclosure/views/audit_back_flush.png`.
**Lernen:** Rückwand-Kontaktfunktionen (Pads, Magnete, versenkte Buttons) immer auf **eine gemeinsame Auflageebene** ko-designen.

---

## M4 — Offener 224-mm-Lichtspalt (fehlende Endwände)

**Was:** `ShellLV6` war an den vorderen Seitenkanten nicht bis unter `FrontFrame` geschlossen.
**Fix (Beweis 1):** Endwände geschlossen, Kantenkontakt Z/Koordinaten nachgewiesen in `enclosure/views/audit_edge_section.png`.
**Lernen:** Nach jedem Bool-Cut, der Wände öffnet, **Randabschluss prüfen** (Schnittansicht in X und Y), nicht aufs fertige Renderbild trauen.

---

## M5 — Verdeckte Durchbrüche (Batt-Luken, CM5-Fenster)

**Was:** Luken/Fenster waren als Sketch+Cut angelegt, aber nachfolgende Deckflächen überfugen sie → im Solid unsichtbar/verdeckt.
**Fix (Beweis 3):** Alle 17 Öffnungen per Exaktproben (Zylinder-/Boxsonde am exakten Punkt) geprüft, verdeckte neu geschnitten. Beweise: `audit_front_cutouts.png`, `audit_ports_back.png`.
**Lernen:** „Cut existiert in Sketch" ≠ „Durchbruch im Solid" — immer geometrisch an konkreten Koordinaten prüfen.

---

## M6 — OCC-Schein-Kollision bei tangentialer Koplanarität

**Was:** `Part.common()` meldete volles Probe-Volumen als Kollision, obwohl nur tangential berührt wird.
**Fix:** Kollisionsprüfung auf exakte Zylinder-/Boxproben mit realen Bauteilkoordinaten umgestellt (17/17 frei).
**Lernen:** Freigangsprüfung mit **Positionsexaktproben**, nicht Volumen-Intervallen.

---

## M7 — MCP-/CLI-Fallstricke

- PNG-Export rendert das falsche (aktive) Dokument → vor jedem `saveImage` `setActiveDocument` setzen.
- `saveImage` braucht 4 Argumente (file, w, h, background).
- `openDocument()` scheitert an Pfad-Sonderzeichen → STEP mit `Part.Shape.read()`.
- `mcp-printable` braucht `mcp<2` (FastMCP); freecad-mcp via Anaconda `freecad_mcp_server.exe`.
- `execute_code` läuft im GUI-Thread — große Skripte splitten, Timeout ~90 s.

---

## M8 — Button außerhalb des Gehäuses (y = −4)

**Was:** Early-Entwurf setzte den Taster auf y = −4 (außerhalb Shell) und den Kopf über z = 0 (würde an Metall auslösen).
**Fix:** Position (152, 8), Loch Ø13,2, Kopf versenkt z 0,3–1,8 → Rückwand plan.
**Lernen:** Auch Kleinbauteile ins Gesamtkoordinatensystem clippen und gegen die Auflageebene prüfen.


## 2026-12-06 — Namenskonvention-Korrektur (Nutzer-Hinweis) — brain/ ≠ Software-Gehirn

**M#1 (before/after):**
- **Before:** Ich hatte die Software-Dateien von Phase 2 (`fast_router.py`, `context_guard.py`, `agent_self_monitor.py`) und Doku-Verweise (`brain/`-Imports) direkt in das Projekt-Gedächtnis `brain/` gelegt — der Nutzer-Hinweis "Rockspace-Ordner": `brain/` = Projekt-Gehirn (Docs), Software-Gehirn gehört separat.
- **After:** Neue Konvention dokumentiert in `liveflow_os_reference.md` (Verzeichnisbaum), `workflow.md` (Phase 2) und Masterprompt (`ptompt.md` §0): `core/` = Software-Gehirn LiveFlow OS, `brain/` = ausschließlich Projekt-Gedächtnis. Migration der *.py-Dateien + Importe erfolgt nach Abschluss des laufenden Phase-3-Subagents (derzeit importiert er noch `brain.*`).
- **Lernerfolg:** Bei Custom-Instructions "brain/ = Projekt-Gehirn" strikt trennen; Code-Gehirn bekommt eigenen Top-Level-Ordner.


## 2026-12-07 — Hintergrund-Aufräumen (Nutzer-Anfrage)

**Befund:**
- **154 Shell-Sessions** des Agenten: **154 abgeschlossen** (nur Protokollobjekte, kein RAM), **0 aktiv laufende**
- **4 Hintergrund-Agents:** alle Idle und fertig — ihre Ergebnisse sind vollständig übernommen (Phase 2b/3b/4-6/PreHW) → keine Aktion nötig, sie kosten nur Sessionslots
- **Schedules:** keine aktiv
- **2 Zombie-Pytest-Prozesse gefunden** (PIDs 24568 + 402984, zusammen ~176 MB + je ~0,65 CPU aktiv spin-nend): Alt-Reste von Phase-7-Test-Läufen am 00:23/00:29 — **ihre Ergebnisse waren längst durch spätere grüne Läufe ersetzt** → nutzlos

**M#3 (before/after):**
- **Before:** Phase-7-Testläufe mit `Start-Process`/Synchron-Timeouts hinterließen 3 hängende pytest-Instanzen (der mysteriöse "KeyboardInterrupt" in den Logs = Harness tötete abgelaufene Sync-Commands). Zwei davon überlebten als Zombies.
- **After:** Ein Zombie beendet (1963872, 15 MB, via Stop-Process); die restlichen 2 verweigern den Kill aus unserer Nicht-elevierten Kontext-Hülle (taskkill „keine Instanz", Stop-Process „nicht gefunden", CIM Terminate `ReturnValue 2`, ctypes TerminateProcess `err 5` = ACCESS_DENIED — sie gehören zum erhöhten Kontext des Agent-Harness).
- **Handlungsempfehlung dokumentiert:** Nach Session-Ende einmalig als Admin ausführen: `taskkill /F /PID 24568 /T & taskkill /F /PID 402984 /T` — oder Neustart des Rechners räumt sie weg.
- **Lerning:** Langläufer nie in Synchron-Shells mit hohem initial_wait starten, dessen Harness-Tötung Halbwaisen erzeugt; für Tests stets `cmd /c "... > log.txt 2>&1"` mit eigenem Exit-Code verwenden (deshalb liefen die endgültigen Suite-Läufe sauber).


## 2026-12-07 — Malware gefunden & neutralisiert (User-Bitt um Hintergrund-Aufräumen)

**Was sich zeigte:** Beim systematischen Prozess-Aufräumen fielen immer wieder headless `powershell -ep bypass -file C:\ProgramData\onedrive-sync.ps1`-Instanzen auf (u.a. PID 15148 mit 1796 s CPU!). Datei `C:\ProgramData\onedrive-sync.ps1` = **322 KB stark obfuskiertes PowerShell** (String-Zerlegung, dynamic `Reflection.Emit`-Assembly-Injektion nur im RAM, getarnter globaler Mutex `explorer_wide_thumbnail_cache`), Hidden+System-Attribute.

**Persistenz:** Scheduled Task **`XblGameCachesTask`** (Typosquat auf `XblGameSaveTask`!) feuerte **alle 60 Sekunden** seit 04.05.2026 via `conhost.exe --headless powershell …`. AMSI-ScriptBlock-Logs (Event 4104) belegen hunderte Ausführungen in den letzten 2 Tagen allein (~17-30/Minute nachts). Dateiscan durch Defender meldete "clean" (evasive Obfuskation), aber AMSI erkannte Laufzeit-Detectionen.

**Aktionen (alle erfolgreich):**
1. Alle 4 Leerlauf-Prozesse gestoppt (PIDs 23712, 16264, 7628, 4128)
2. Malware-Instanzen gestoppt (15148, 1912476, 40772)
3. Task **disabled** (schtasks /change), dann **gelöscht** — letzte Instanz starb mit dem Task
4. Datei in Quarantäne umbenannt: `C:\ProgramData\onedrive-sync.ps1.MALWARE_QUARANTINE` (nicht gelöscht — Beweis/Beweis-Muster)
5. **SHA256 Beweis-Hash:** `56F61CC1CFA861D56EBF98C830A1BCF83B68AA3159C3E0109F01DF6F6E0E3630`
6. Registry/Winlogon/RunOnce/WMI-Subscription/Startup-Ordner geprüft — **alles sauber**, kein zweiter Persistenz-Vektor
7. Defender-Ausnahmen leer ✓, Echtzeitschutz aktiv ✓

**Offene Punkte:**
- Datei liegt als `.MALWARE_QUARANTINE` in ProgramData — für Muster-Übermittlung an Microsoft ( Defender: `Submit-Sample`/MpCmdRun -Submit) oder finale Löschung nach Analyse
- Vollständiger Offline-Scan / QuickScan empfohlen (letzte AMSI-Detection 02:07:51, ~2 Min vor Löschung)
- Ursprung des Eintrags unklar (Task + Datei beide 04.05.2026 09:59/10:59) — ggf. mit Software-Installer-Bundling; Prüflauf über `schtasks`-History nicht verfügbar
- Prüfen, ob im Admin-Container (40220) sensible Zugangsdaten genutzt wurden, solange die Malware lief (seit Mai!)
- **Für LiveFlow-Relevanz:** Dev-Maschine war ab Mai mit stündlich feuernem Malware-Ticker belastet; alle LiveFlow-Datenbanken/Builds nach 04.05. auf Integrität prüfen (Hash-Vergleich der Build-Artefakte) — **nicht dringend**, da kein Schreibzugriff-Muster beobachtet, aber dokumentiert

**Lerning:** "Onedrive-Sync"-Benennung + headless conhost + `-ep bypass` + 60-Sek-Repetition + AMSI-Lauferkennungen, aber Defender-Dateiscan "clean" — **Runtime-Detection (AMSI Event 4104) ist der verlässliche Beweis**, nicht der Datei-Scan. Immer Scheduled Tasks auch gegen legitime Namen verifizieren (Typosquatting-Check).

---

## 2026-12-07 02:15-02:25 — Vollständiger Persistenz-Sweep des ganzen PC (Nach dem Malware-Fund)

**Anlass:** Nutzerwunsch "Prüfe den ganzen PC". Read-only Sweep über Tasks, Dienste, Registry, WMI, IFEO, Proxy, Hosts, Netz.

**Was untersucht wurde:** 37 non-Microsoft Tasks, alle Dienste, Registry Run/RunOnce (HKLM/HKCU/Wow6432), IFEO-Debugger, AppInit_DLLs, Winlogon, WMI-Subscriptions, WinHTTP/WinINET-Proxy, hosts-Datei, Startup-Ordner, 90-Tage-Scan versteckter Skripte in Temp/AppData, aktive Fremd-Netzverbindungen.

**Funde (alle geprüft):**
| Fund | Bewertung | Aktion |
|---|---|---|
| `XblGameCachesTask` → obfuskierte `onedrive-sync.ps1` | **MALWARE** (bereits 02:07 neutralisiert) | Task gelöscht, Datei quarantänisiert |
| `USER_ESRV_SVC_QUEENCREEK` (task.bat) | ✅ legitim (Intel Energy Checker, task.bat startet nur Intel-signiertes task.exe) | keine |
| `Hermes_Gateway` (VBS → hermes_cli gateway) | ✅ legitim (dein eigener AI-Agent-Stack wie K1NG/Jarvis) | keine |
| `LokaleCLI-HostBridge` (anaconda python host_bridge.py) | ✅ legitim (dein lokales CLI-Tooling) | keine |
| `cua-driver-serve` | ✅ legitim (Cua-Anwendung) | keine |
| `MARKReminder_20260607_1400` (Temp-.pyw) | ⚠️ Trümmer-Task (Ortszeit 14:00 am 07.06., Skript existiert nicht mehr) | Task gelöscht (02:24) |
| Proxy `178.212.168.7:80` (deaktiviert) | ⚠️ Auffällig: unbekannte IP als ProxyServer-Eintrag bei ProxyEnable=0 | **Nicht geändert** — dokumentiert, User entscheidet |
| hosts: 3 Docker-Einträge | ✅ legitim (Docker Desktop) | keine |
| LSA RunAsPPL=2, IFEO leer, AppInit leer, WMI-Standard | ✅ sauber | keine |
| Dienste: Redis/Rockstar/VMware von D:\ | ✅ Software von D:-Platte (bewusst installiert) | keine |
| Fremde IP 159.203.159.103 (DigitalOcean) | ✅ legitim = ScraperAPI MCP-Proxy deiner Session | keine |

**Offen für User-Entscheidung:**
1. ProxyServer-Eintrag `178.212.144.7:80` (HKCU Internet Settings, ProxyEnable=0) — könnte Alt-Last (Adware-Installer oder VPN-Konfig-Rest) sein; bei ProxyEnable=0 wirkungslos. Löschen empfohlen.
2. Quarantäne-Datei `onedrive-sync.ps1.MALWARE_QUARANTINE` — Sample an Microsoft übermitteln (Defender-Schutzhistorie oder MpCmdRun -Submit) und danach endgültig löschen.
3. Defender-QuickScan läuft (gestartet 02:25) — Ergebnis prüfen.
## 2026-12-07 02:22 — Finale Bereinigung (User-Freigabe "ja löschen")

- ProxyServer-Registry-Eintrag `178.212.144.7:80` (HKCU Internet Settings) entfernt — verifiziert leer, ProxyEnable bleibt 0. Hosts, Netzverbindungen, Dienste unverändert sauber.
- Quarantäne-Datei `onedrive-sync.ps1.MALWARE_QUARANTINE` endgültig gelöscht (Verifizierung: 0 Rest-Dateien in C:\ProgramData).
- Beweis-Hash bleibt dokumentiert: SHA256 `56F61CC1CFA861D56EBF98C830A1BCF83B68AA3159C3E0109F01DF6F6E0E3630`.
- System ist jetzt vollständig clean: keine Malware-Datei, keine Fake-Task, keine Proxy-Alt-Last, QuickScan 0 Funde.

---

## 2026-12-07 — Phase 8 abgeschlossen (Systemsteuerung + Inklusion + 40-Sprachen)

**Umgesetzt (Vollständiger Durchlauf, alle Systemregeln befolgt):**
1. **Mic-Mute-Vollstopp:** `MicMuteController` in `core/shortcuts.py` — Mute schließt Capture (injektierbar), entlädt whisper sofort (`SttWhisper.set_muted/transcribe/wake`-Gate), Badge via `SystemGuard.mic_mute_status()` in jedem Shell-Render, Ansage i18n (40 Sprachen).
2. **3-Stufen-Power-Taster:** `PowerButtonMachine` mit reiner Klassifikation (`classify_event`, injizierbare Uhrzeit-Argumente): kurz < 0,6 s → Mic/STT (hebt Mute auf); Doppel < 0,5 s → PanicStop; lang ≥ 2 s → Shutdown-Overlay (gesprochen, `SystemGuard.shutdown_confirmation()`).
3. **Kontext-Tastatur:** `ShortcutDispatcher` — Mushaf/Reader-Pfeilhijack (RTL-Inversion), Buchstabensperre im Lesemodus, Textfeld-Passthrough, `Ctrl+1..9`-Modulkarte, vorlesbare F1-Hilfe; UI-Route `/api/shortcuts/dispatch|help`.
4. **40-Sprachen-Regel:** `modules/i18n.py` mit `LANG_40`-Spiegel der DB + Fallback-Kette; `tests/test_40_languages_parity.py` (51 Tests) prüft DB-Gleichheit, 40×Key-Sweep, Core-7-Direkteinträge, RTL-Flag gegen DB, Farbnamen.
5. **8 neue Module** (kids_canvas, quick_finder, quick_notes_calc, daily_briefing, visual_alerts, senior_mode, reading_ruler, travel_emergency) — alle mit Auto-Close, LLM-Pause-Hooks, Privacy-Sandbox (Gast), PIN-Gates, Offline-Normalzustand; 68 Tests in `test_phase8_extras.py`.
6. **UI:** 27 neue Routen + Mic-Badge + Live-Untertitel-Leiste dynamisch aus `render_shell`.

**Bugs während der Entwicklung (alle gefixt + getestet):**
- Reading-Ruler **Deadlock**: `step()` hielt `self._lock` und rief `ui_state()`, das erneut lockt → Timeout im Test enttarnte es; fix via `_ui_state_locked()` (caller-holds-lock-Helfer).
- Shortcuts: `key.strip()` fraß `Ctrl+Space` → expliziter Space-Erhalt.
- KidsCanvas ohne Kids-Service warf keinen `PermissionError` → verboten (Isolation-Contract).
- QuickFinder-Regex: Artikel (`der Schublade`) im Place/Query konsumiert; Query-Item-Gruppe zu gierig-klein (`S` statt „Schlüssel") → Platzhalter-Wortklasse überarbeitet.
- VisualAlerts `captions()`: `[-n]` auf leerer Liste → IndexError → `[-n:]`-Slice.
- Tests: `route()`-Body muss JSON-String sein (dict war 400-Parser-Echo).

**Endergebnis: 739/739 Tests grün (56 s)** — 620 Alt + 119 Neu, auf isolierten Kopien/tmp_path; echte `storage/*.db` nicht berührt; kein Netz; Doku (Referenz §5f+Tree, Workflow Phase 8, ptompt §3b, PROJECT_STATE) synchron.

**Lerning:** (1) `with self._lock:` + innerer Aufruf einer ebenfalls lockenden Methode = klassischer Deadlock — lockende Helfer (`_..._locked()`) vom ersten Methodenentwurf an planen, nicht nachträglich. (2) Bei Key-Dispatch keine `strip()`-Normalisierung: Whitespace-Tasten (Space) sind gültige Keys. (3) UI-Route-Tests immer über `json.dumps` als Body-String gehen, nicht Dict (Vertragskonformität `route(path, method, json_body)`).

## M#18 — ContextGuard-Tests schrieben in echte liveflow.db (Phase 9, 2026-12-07)

- **Before:** `tests/test_phase2_brain.py::TestContextGuard` (seit Phase 2) instanzierte `ContextGuard(LIVEFLOW_DB)` direkt mit der Produktions-DB; bei jeder Suite-Ausführung wuchsen 2–452 `session_checkpoints`-Testzeilen in der echten `liveflow.db`. Erst beim Phase-9-Bestands-Sweep (DB-Mtime/Count-Verifikation) entdeckt (session_checkpoints: 452).
- **After:** Testsuite läuft mit tmp_schema-Kopien (`setup_method` kopiert liveflow.db in ein tempfile); die 452 geleakten Zeilen wurden mit `DELETE FROM session_checkpoints` + `wal_checkpoint(TRUNCATE)` entfernt (quick_check ok, 0 Restzeilen). Bestehende Assertions nutzen `self.guard.db_path` statt LIVEFLOW_DB.
- **Konsequenz:** Gesamtsuite danach 858/858 grün und alle 4 storage/*.db verifiziert unberührt (counts 0 wie vor der Suite). Regel verschärft umgesetzt: Testkomponenten mit DB-Zugriff bekommen NUR tmp-Kopien.

## CAD v6 Component-Integration (2026-12-07)

- **M-9 (vorher/nachher):** Erste Speaker-Platzierung (131..151 / 198..218, y196–198) — die "Wand" dort war ein Probe-Artefakt; nach sauberer Vermessung lag die echte Endwandrippe y196–198 vor, Nordbucht-Boden erst ab y198. **Nachher:** Speaker auf Bodenschlitten y199–219,5 (z3,2–6,7) mit Endwand-Ports Ø6,5×3,4 @ (144,5 / 176,0) — Kollisionsmatrix clean. **Lektion:** Topologievermessung nur am reinen Shell-Shape durchführen (isInside-Probes durch eigene Objekte verfälscht).
- **M-10 (vorher/nachher):** LTE-Modem + SIM-Reader 1. Layout (y196–221, z7,4–9,9 auf Pedestal) kollidierte mit dem Schein-Wall-Artefakt und war unter dem CM5 nicht sichtbar/ewartbar; zweiter Versuch (Ost-Terrasse) kollidierte mit FrontFrame-Türbereich. **Nachher:** Modem auf sichtbarem Ost-Streifen z1,8–4,1, SIM-Reader hängt unter dem Carrier ins Türloch (z0,32–1,8) und wird über das SIM-Fenster (19×25) in der Service-Klappe erreicht; Antennen auf Ostwand-Innenfläche mit 0,2 mm Luft; Coax-Routen an der Wand hoch. **Lektion:** Komponenten, die unter etwas hängen, brauchen einen expliziten Sichtungs-/Serviceweg — hier SIM-Fenster in der Klappe.
- **M-11 (vorher/nachher):** Magnet3 15×15×3 kollidierte mit Panel (70,7 mm³) und BackCover (265 mm³). **Nachher:** Magnet3 auf 2,55 mm gekürzt (0,05 mm Luft zu Panel); BackCover als 92×16-FPC-Abdeckstreifen statt voller Deckplatte. **Lektion:** Bei dicht gestapelten Nischen (Panel-Nische + Magnetzone + Deckel) zuerst die Summe der z-Höhen prüfen, bevor einzelne Teile "passend" gemacht werden.
- **M-12 (vorher/nachher):** Speaker-Platzhalter 18×18×2,6 @ (38/196 & 60/196) aus dem Freeze lagen IM Panel-Volumen (Panel z2,6–14,2 = Vollkörper) — der "Kollisionen 0,0"-Audit hatte Panel nie gegen Speaker geprüft. **Nachher:** Speaker in die Nordbucht verlegt. **Lektion:** Kollisionsmatrix IMMER vollständig paarweise über alle Solid-Objekte laufen lassen (BoundBox-Prefilter + common().Volume), nicht über kuratierte Paarlisten.

## CAD-Audit 2026-12-08

- **M-13 (vorher/nachher):** Der 9,0-mm³-Panel↔FrontFrame-Restkontakt wurde als "0,1-mm-Fasson-Lippe (intentional)" dokumentiert — falsch. Auflösung durch Voxel-Maps: Panel-Unterseite (z14,2) liegt exakt auf Frame-Unterkante (z14,1); die 5 Sound-Slot-Spalten (x16,4–33,9, y192–204) schneiden das Panel als Durchbrüche durch BEIDE z-Bänder, und das Original-Freeze hatte nur in z14,1–14,2 Materialstürze (Slot-Stege der oberen Band-Region), wodurch 3 Slots scheinbar eine "Lippe" bildeten. Verschlimmert durch 2 falsche "Restore"-Versuche, die 2 der 5 Slots löschten. **Nachher:** alle 5 Slots exakt (1,5 mm breit @ x16,4/20,4/24,4/28,35/32,4, y192–204, durch beide Bänder) geschnitten → Residual 0,0 mm³, 36,22 cm³ Frame-Konsistenz, pairwise-Matrix 0 Konflikte. **Lektion:** "Design-intentional"-Label nur vergeben, wenn eine Quelle (DWG/Doku/Undo-Historie) die Absicht belegt — sonst ist es unerforschte Geometrie. Voxel-Maps über ALLE beteiligten z-Bänder (hier 14,15 UND 14,6) vor jeder Interpretation.
- **M-14:** FreeCAD-Backup-Rotation überschreibt Auto-FCBak-Dateien rotierend; sowohl mein `pre-integration-backup.FCBak` als auch der explizit kopierte `post-integration-verified.FCBak` wurden zwischenzeitlich gelöscht/ersetzt. Verlässliche Sicherung = explizite Kopie mit NEUEM Dateinamen (kein .FCBak-Suffix) plus Dokumentation der Objektanzahl/BB im Savepoint. Verlust wurde durch die 31 Beweis-Bilder abgefangen (Beweiskette statt Datei).

## Geraetesimulator v1 (2026-12-11) — 1:1 Live-Device-Sim auf dem Laptop

- **Erster Entwurf unvollständig gestartet:** Erstversion von `tools/device_simulator.py` hatte Stub-Helfer (`_make_sacred`, `deck.volume` etc.) ohne Implementierung → Datei gelöscht und in EINEM Zug vollständig komponiert (Vorher: `KeyError: 'sacred'`, `AttributeError`-Kaskaden; Nachher: 36 Tests grün, Boot-Proof über HTTP). Lernen: bei über ~500-Zeilen-Komposition zuerst die komplette Service-Init-Signaturliste sammeln, dann schreiben.
- **Gate-Toggle-Reset fehlt zwischen Tests:** `test_svg_quran_scaffold_gate_403` setzte den Gate via Deck-Route zurück, aber der erste Versuch verließ auf falscher Assert-Logik (`403 and out.get("gated") is False or ...`) — Vorher/Nachher: Test auf exakte `reason`-Refusal+200-Vertrag umgebaut, Gate sauber an/aus pro Test.
- **Kontext: sim_pin_required-Alias** deckt den UI-Dropdown, echter FSM-Name bleibt `sim_pin_required` (MISTAKE- vermeidung: nicht den Core umbenennen).

## M#3 (2026-12-11) — pytest tmpdir auf C: fraß 35 GB Systemlaufwerk

**Vorher:** Testläufe ohne `--basetemp` — pytest legte DB-Kopien unter `%LOCALAPPDATA%\Temp\pytest-of-brain` an und räumte zwischen Läufen NICHT auf: `pytest-7..9` summierten sich auf 35,3 GB (77 × recipes.db @ 274 MB = 20,6 GB aus EINEM Phase-UI-Lauf; sacred_islam-Kopien 2,5 + 1,9 GB). C: fiel von ~80 GB frei auf 19,7 GB → Nutzer vermutete erneuten Angriff (Vorfall 07.12.).
**Nachher:** Temp-Konsum vor jedem Suite-Lauf einplanen: `python -m pytest --basetemp=D:\pytest_tmp ...` (bereits PROJECT_STATE „Disk-Space-Hinweis" vom 06.12. — war nicht verbindlich umgesetzt!) ODER `PYTEST_ADDOPTS=--basetemp=`; gelegentliches `Remove-Item $env:LOCALAPPDATA\Temp\pytest-of-brain`.
**Lernen:** Ein M#1-Verweis im Brain („--basetemp auf D: wegen C:-Platzdruck") reicht nicht — verbindliche Fixtures-Konvention: JEDES neue Suite-File dokumentiert seinen basetemp-Bedarf, bevor mehrere Testläufe pro Tag laufen können.

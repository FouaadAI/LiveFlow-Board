# 🧠 Learnings — Copilot-Arbeit am LiveFlow Board

> Chronologisch geführte Sammlung dessen, was ich (Copilot) beim Bauen dieses Projekts gelernt habe.
> Symbole: 🍀 verifiziert · 🟡 Annahme/Platzhalter · 🧮 berechnet · 📄 Dokument-Referenz

---

## 1. LiveFlow Board — v6 Slim-Gehäuse (FreeCAD-Design-Task, 2026-12-05)

### 1.1 CAD / FreeCAD-MCP (harte Learnings)
- **`execute_code` läuft im GUI-Thread, Timeout ~90 s.** Große Operationen (17× Bool-Cut, Mesh-Export) in einzelne Calls aufteilen, nicht in einen Monster-Script.
- **PNG-Screenshots rendern das AKTIV aktive Dokument.** Vor jedem `saveImage`/`viewX` zwingend `FreeCAD.setActiveDocument("liveflow_v6")` setzen — sonst Beweisbild vom falschen Doc (Passiert: NanoBRef statt v6).
- **`saveImage(file, width, height, background)` = 4 Argumente** — 3-Argument-Aufruf wirft TypeError.
- **STEP-Import robust:** `Part.Shape.read(path)` statt `openDocument()` — letzteres scheitert an Sonderzeichen/UNC-Problemen im Pfad.
- **OCC-Schein-Kollision:** `Part.common()` meldet bei tangentialer Koplanarität das volle Probe-Volumen als "Kollision". Verlässliche Prüfung = exakte Zylinder-/Boxproben an konkreten Koordinaten (Beweis 3 des Audits), nicht Volumen-Intervall-Abfragen.
- **Echte Durchbrüche verifizieren:** Batt-Service-Luken und CM5-Fenster waren nach dem ersten Schnitt von Deckflächen verdeckt — erst die Exaktproben (Bohrsonde am Punkt) haben es gezeigt. Sketch auf Face + `Pad` erzeugt nur sichtbaren Cut, wenn die Face nicht später überschnitten wurde.

### 1.2 Hardware-Fakten (verifiziert gegen offizielle Quellen)
- **Panel 8-DSI-TOUCH-A:** Glas 119,0×194,0±0,1 mm, TP-VA 108,24×172,82, Dicke 1,10 (Glas) + 7,40 (Modul) = 11,60 mm. Quelle: offizielle Waveshare-DWG, 25.10.2025 🍀. → Meine anfängliche Bildschätzung 137×175 lag 22 % daneben: **nie aus Screenshots maßnehmen, immer DWG/STEP.**
- **CM5-NANO-B:** CM5 55×40×4,7 mm (mounted 4,94), BCM2712 = identischer SoC wie Pi 5 → Software unverändert lauffähig. 182,10 €. NANO-B PCB 56×41×1,25, Ports y28–43, B2B z8,5 🍀
- **Akku LP515488:** 90×54×5,1 mm, 3800 mAh @ 3,7 V, 3× = **42,2 Wh** (nicht 12,2! Erste Energieangabe war Faktor-3-Fehler) 🍀🧮
- **Spine-Architektur:** Panel 11,6 mm vorne + CM5/3 Akkus SEITLICH im Spine-Kanal = 14,2 mm Gesamt. Variante "hinter dem Panel" = 21,34 mm ✗ → die Seiten-/Spine-Platzierung allein macht das Slim-Design möglich.

### 1.3 Design-Entscheidungen (Kernzahlen)
- Shell `ShellLV6` 221×224×14,2 mm (72,1 cm³) · FrontFrame 221×222×1,2 (36,5 cm³)
- Magnete Ø15×3 **bündig außen**, Tasche Ø15,5×3,0 durch (vorher 0,45 mm Restwand = druckfragil + ca. −35 % Haltekraft) → ~160 N Gesamthalt, Safety-Factor ≈ 34 im Hängemodus
- Button bei (152, 8): Kopf versenkt z 0,3–1,8, Loch Ø13,2 → Rückwand plan, kein versehentliches Auslösen an Metall
- 5 Sound-Slots 1,5×12 im unteren Frame-Steg y209–217 (unter TP-VA-Ende 207,42)
- Stand-Pads z0–1,8 = gemeinsame flache Ebene mit Magneten → kein Hänge-Luftspalt (Beweis 2)
- Energie: 42,2 Wh → 9,7 h Vollbetrieb / ~12 h dim

### 1.4 Arbeitsweise, die funktioniert hat
- **Audit mit Beweispflicht:** jede Korrektur nur mit exakten Koordinaten + PNG-Beweis abhaken (`audit_edge_section`, `audit_back_flush`, `audit_front_cutouts`, `audit_ports_back`).
- **Quellenmarkierung im Datenblatt** (🍀/🟡/🧮/📄) von Anfang an — macht spätere Gegenprüfung trivial.
- **Vor dem Kauf simulieren:** alle Bauteile als Hüllkörper im CAD → Kollisions-/Freigangsprüfung mit exakten Proben statt Augenmaß.

### 1.5 Tooling im Repo
- MCP-Konfiguration: `.liveflow-mcp-servers.json` → kiln3d (Anaconda kiln.exe), mcp-3d-printer-server (npm), freecad-mcp (Anaconda freecad_mcp_server.exe), mcp-printable (`.venv-printable\Scripts\python.exe` + `.github/scripts/run_printable_mcp.py`; **braucht mcp<2 für FastMCP**).
- Python-Tooling: pytest mit `--cov-fail-under=80` in `pyproject.toml`; 75 Tests, Coverage 81,8 %.
- `.github/skills/` = ~1400 Skill-Ordner — **niemals grep/glob darüber**, Suchen auf Repo-Root + `.github/{agents,prompts,instructions,scripts}` beschränken.

### 1.6 Offene Punkte (🟡 nachverifizieren beim Kauf)
USB-C/USB-A-Steckerformen, Button-Hüllkörper, Mik-MEMS, Speaker-Chips, DSI-FPC-Form sind Platzhalter → gegen echte Bauteil-STEP tauschen. Hardware-BOM: CM5 Lite 8 GB, 8-DSI-TOUCH-A, 3× LP515488 (UL2054-zertifiziert), N52 Ø15×3, NANO-B.


## 2026-12-06 — Finale Learnings LiveFlow OS (Phasen 4-6 + Gesamtlauf)

- **L#1 Disk-Space-Realität:** Pytest-TMP-Akkumulation kann 115 falsch-positive Test-ERRORs erzeugen (WinError 112). Vor Gesamtlauf `pytest-*` in `%TEMP%` löschen. `tools/_raw/` (162 MB) ist Build-Cache, nicht Produkt.
- **L#2 UTF-8 auf Windows:** `PYTHONUTF8=1` nötig, sobald Testinhalte Arabisch/Emoji enthalten — bei CP1252-Hosts sonst Decoding-Fehler, die nichts mit Produktcode zu tun haben.
- **L#3 Subagent-Batch-Effizienz:** Phase 2b (72 Tests), Phase 3b (184), Phase 4-6 (114) via Hintergrund-Subagents = hoher Durcksatz, null Regressionen, wenn Constraints explizit sind (DB-Kopier-Regel, keine MD-Edits, Injections statt direkter Implementierungen).
- **L#4 Audio-DSP:** SoftLimiter braucht per-sample Hard-Guard zusätzlich zum Envelope (erster Sample kann sonst > ceiling); Earcons ohne Asset-Dateien reichen für Blinde-UX vollkommen.
- **L#5 Update-Sicherheit:** sqlite3-Backup-API statt Dateikopie + WAL-Checkpoint davor; Nutzerdaten-Vertrag (DATA_TABLES) muss in Tests bewiesen werden, nicht nur dokumentiert.

## Phase 9 (2026-12-07) — Notfall & Modem

- **Effective-Window-Muster:** Konfigurierbare Schwelle (min_presses 6..10) + Intervall-Obergrenze (1,2 s) KONFLIKTIEREN bei schneller Bedienung: 8 Drücke × 1,2 s = 8,4 s > Fenster 6,0 s. Lösung: `effective_window_s = max(spec_window, (min-1)*interval + eps)` — beide Schwellen gelten, ohne sich gegenseitig auszuschalten.
- **Float-Jitter an exakten Timeout-Grenzen:** `0.0 + 1.2*4 - 1.2*3 = 1.2000000000000002 > 1.2` → falsches interval_gap. Boundary-Vergleiche brauchen eine kleine Epsilon-Toleranz (10 ms), wenn echte Button-Timing an der Grenze liegt.
- **Doppelt genutzter Hook-Parameter:** `on_triggered` war anfangs Doppelt verwendet (externer Callback UND Kontakt-Hook) → separater `contact_hook`-Param; `reach()`-Ergebnisse normalisieren (`reached` + `ok`).
- **Test-Schreib-Geleak (wieder entdeckt):** `TestContextGuard` schrieb über die injizierende `ContextGuard(LIVEFLOW_DB)` 452 Checkpoint-Zeilen in die ECHTE liveflow.db. Regel: Tests instanziieren DB-nutzende Komponenten NUR mit tmp-Kopien — Regelmäßig `SELECT COUNT(*)`-Diff nach Testsuite gegen Prod-DBs.
- **Windows-Dateisystem-Quirk (erneut bestätigt):** Stale `__pycache__`-Files verfälschen frische Modul-Edits während interaktiver Debug-Loops — bei verdächtigem „Alter Code läuft noch"-Verhalten zuerst `.pyc` löschen.

## Phase 11 (2026-12-07) — Flexible Lautstärke- & Komfort-Steuerung

- **Acc-Fold-Reichweite:** `_acc` foldet über NFD nicht nur Umlaute (ö→o), sondern auch ß→ss — Compare-Strings für Sprach-Trigger müssen die GEFALTETEN Formen matchen („grosser“, nicht „großer“); am besten beide Formen listen.
- **Arabische Trigger brauchen Artikelvarianten:** „أعلى الصوت“ (mit AL-) vs. „أعلى صوت“ (ohne) — Umgangssprache nutzt beides; Regexe mit `(?:ال)?`-Optional-Gruppe abdecken.
- **Float-Toleranz in Intent-Disambiguierung:** Score-Unterschiede wie 0.9−0.85 = 0.050000000000000044 schlagen eine exakte <0.05-Prüfung — Prioritäts-Toleranz großzügig wählen (0.06).
- **Mute-Design verlustfrei:** Level bleibt in `_levels` gespeichert, `get_channel_level()` meldet 0 während Mute; Up-Step belebt den Ton (Nutzer meint „lauter“ → Sound soll hörbar werden). Up-Steps reviven, Down-Steps muten NICHT automatisch.
- **Quick-Drawer ohne Reload:** Schublade ändert nur ihr DOM (AJAX), niemals `location.reload()` — Modul-Zustand (scribe/sacred/reader) bleibt unangetastet; Auto-Einklappen per Idle-Timer + Outside-Click-Handler.
- **Prioritäts-Intent-Design:** Komfort-/System-Intents (Lautstärke/Panic/Display) schlagen Domain-Intents bei nahezu gleicher Konfidenz — „Koran lauter“ ist Lautstärke-Komfort, kein Mushaf-Befehl.

## Phase 12 (2026-12-07) — Setup-gated Afasy Learn & Sleep

- **Test-Fixtures effizient halten:** Das Manifest/Fixture darf NICHT alle 12.472 Segment-Dateien schreiben — Surabehaftete Seeding-Selektion (IN-Query, surahs=[112]) senkt die Suite von >4 min auf 5 s.
- **Word-Boundary in Regex-Triggern:** `\b(start)\b` matcht nicht „starten" (t→e = Wortzeichen); Verb-Stämme ohne `\b`-Suffix matchen — bei deutscher Verbflexion immer den Stamm matchen.
- **Umlaut/„ue"-Doppelstrategie:** `_acc` foldet Ü→U (NFD kombiniert Ü als U + combining diaeresis). Eingegebene Texte können aber auch bewusst „Uebersetzung" (ae/oe/ue statt ä/ö/ü) schreiben — Trigger-Muster brauchen daher ALLE Varianten (übersetzung|uebersetzung|ubersetzung). Plus: `_classify` matcht text UND norm — nur die gefaltete Variante reicht nicht.
- **RLock-Disziplin:** Interne Helfer (`_learning_progress` etc.) dürfen `self._lock` NICHT erneut akquirieren, wenn sie innerhalb eines bereits gehaltenen Lock-Blocks gerufen werden → Deadlock; Helfer dokumentieren „caller may hold the lock".
- **Strukturierte Verweigerungen statt Exceptions:** play_ayah für out-of-bounds Ayah → strukturiertes `ok:false` („segment_missing"), keine ValueError-Durchreichung — UI-Kontrakt bleibt 400/403/404/409 statt 500.
- **UI-Route-Bodies sind Strings:** `LiveFlowUI.route(method, body)` verlangt str/bytes-Body (JSON-dumps), nicht dict — Test-Fake-Calls entsprechend stricken.
- **Nächste-Position-Vertrag:** Beim Ablauf des Schlaf-Timers wird die exakte Position in die `sleep_resume`-Tabelle geschrieben, aber das Bookmark auf die NÄCHSTE Position gesetzt — so ist „am nächsten Tag genau dort weitermachen" garantiert, ohne denselben Vers in einer Schleife zu hören.

## Phase 13 (2026-12-07) — 100 % Offline-Vorinstallation

- **Zirkelimport durch Lazy-Imports aufgelöst:** `setup/preinstalled_afasy.py` wird von `modules/quran_afasy_mode.py` importiert; `SegmentStore`/`sha256_hex` deshalb funktional (in den Funktionen) importieren, nicht auf Modulebene — sonst `partially initialized module` beim ersten Modulimport.
- **Fixture-Scopes DB-treu halten:** Ein Test-Paket-Builder, der SURE-12-Ayah-Seeds schreibt, aber ein Manifest-Verify über ALLE 6236 Zeilen läuft, ist logisch inkonsistent → surahs-Parameter konsequent DURCHREICHEN (`build_manifest_from_source`, `ensure_preinstalled`, `preinstallation_status`, `load_segment_rows_source`). Gerät: surahs=None (ALL), Tests: surahs=[112].
- **Status-Checks brauchen kein Hash-Reread:** `preinstallation_status` nutzt Existenz+Größe (Sub-ms) statt SHA-256-Volllesung der 12 472 Segment-Dateien; `deep_verify` als explizite Audit-Option — sonst blockieren Status-Route/State-Route die Suite (und das Gerät) für Sekunden.
- **pytest --timeout=60 als Guard:** hängende Locks (wie der Phase-12-RLock-Deadlock) machten die Suite lautlos ewig; Timeout-Plugin zeigt die hängende Zeile sofort.
- **Test-Spy über Monkeypatch (QuranAfasyMode.download_surah/verify_surah + pytest.main in-Process)** lokalisiert strukturierte Refusals ohne Test-Datei-Edit-Rate.
- **Segmentdateien gehören in den RUNTIME-Store, nicht die Package-Quelle:** `test_verified_surah_shortcuts_download` schrieb erst in src_dir und verifizierte im Store → verify `False`. Manifest-Verify-Kontrakt = Store-Dateien + Manifest-Eintrag; Package-Quelle ist nur das Kopier-Template.

## Phase 14 (2026-12-07) — Visuelle Aufwertung + Gesunde Küche + 50+

- **Zirkular-Import-Lösung durch Mixin-Attach statt Klasse-Redefinition:** `class RecipesEngine(Mixin)` am Dateiende würde die echte Klasse überschatten (Konstruktor weg). Sauberer: Mixin-klasse in einer separaten Datei definieren und via `setattr(Cls, name, method)`-Loop an die bestehende Klasse anhängen — bit-identisches Verhalten, Konstruktor bleibt.
- **SQLite `NOT IN (.., NULL)`-Fallstrick:** `diet_tags NOT IN ('[]','', NULL)` liefert IMMER 0 Zeilen (NULL-Vergleich = UNKNOWN) — korrekt ist `diet_tags IS NOT NULL AND diet_tags NOT IN ('[]','')`. Klassischer SQL-NULL-Dreiwert-Logik-Fehler, der lautlos leere Resultate erzeugt.
- **Null-nutrition darf nicht ranken:** Estimator-0-Werte (Rezept ohne auswertbare Zutaten) bekamen durch `30 - kcal/25` den MAXIMAL-Bonus und verdrängten echte Kandidaten — Reward nur bei kcal>0, sonst Abstrafung (−15); honest: estimierbare Gewinn.
- **2-stufiges Ranking fürs CM5-Budget:** Pre-Score (billig, tags+minutes) über ALLE Kandidaten → Nutrition-Pass (je Rezept ein get()) nur auf den Top-400: 3,0 s → 0,84 s. Per-Schritt-`get()` über 2000 Rezepte wäre Gerätemurks.
- **Zutaten-Dirty-Daten (TheMealDB-Muster):** Namen wie `1 (400g) tin Chopped tomatoes` tragen die Menge IM Namen — Referenz-`_name_gram_hints`-Regex als Fallback (nur innerhalb des gekennzeichneten Schätzers).
- **Compound-Wörter im Trigger-Routing:** Deutsche Komposita („Hauptspeise", „zurück") matchen nicht über getrennte Wörter — eigene Alternativen im Regex (inkl. gefaltete „ue"-Variante, s. L#1 Phase 11).
- **`xmlns`-Namespace ist keine Netz-Referenz:** Offline-Contract-Tests dürfen `xmlns="http://www.w3.org/2000/svg"` ausnehmen, bevor http geprüft wird — die SVG-Std-Pflicht-Namespace-Kennung ist kein Fetch.

## CAD v6 Component-Integration (2026-12-07)

- **Probe-Kontamination erkannt:** Eine "Mittelwand y194–206" existierte nur scheinbar — frühere isInside-Probes liefen nach dem Anlegen eigener Objekte (ModemShelf/SIMDoor), die die Punktmengen färbten. Regel: Wandtopologie-Vermessung IMMER am unveränderten `ShellV6.Shape` bzw. mit dem `mat()`-Bool-Volumen (Box .cut(Shell)) statt nur Punktproben machen; Punktproben können von eigenen neuen Objekten verfälscht werden.
- **Kleinkasten-Boolean als Wahrheitsquelle:** `Part.makeBox(...).cut(Shell).Volume` über 2-mm-Boxen ist robust und schnell (~ms), während große Boolean-Flächen (270+ faces) Minuten brauchen — für jede Freigang-/Wand-Frage den Kleinkasten-Test bevorzugen.
- **Grille = echte Rippe:** Endwandoberkante y196–198 ist Material; der freie Nordbucht-Boden beginnt erst y198, d. h. Speaker (z3,2–6,7) mit Bockanschluss an Wand y219,25 sind kollisionsfrei, aber jede "Port an y196"-Idee war falsch — Ports wurden in die Endwand gebohrt (Ø6,5×3,4 @ x144,5/176,0, z3,25–6,65).
- **Immutability-Falle bei Shape.translate:** `obj.Shape.translate(v)` wirft `ReferenceError: This object is immutable` (FreeCAD-Property liefert konstantes Shape). Richtig: `s = obj.Shape.copy(); s.translate(v); obj.Shape = s`.
- **View-Steuerung:** `setViewDirection(Vector(0,0,1))` nach vorheriger Kamera-Manipulation ist unzuverlässig (kann iso bleiben); `v.viewTop() / v.viewFront() / v.viewRight()` sind stabil. Für einen echten Querschnitts-Beweisview: `viewFront` (X-Schnitt, Blick entlang Y) bzw. `viewRight` (Y-Schnitt, Blick entlang X).
- **Schnittansichten ohne temporäre Objekte:** Statt die Schnitt-Solid-Objekte im Dokument zu erzeugen (macht Restszene sichtbar), besser alles verstecken, SEC-Objekte erzeugen, rendern, löschen, alles wieder sichtbar machen.
- **Bemaßungen im 3D-View:** Draft.make_linear_dimension(p1, p2) erzeugt Auto-Label mit echter Länge (z. B. "221,00 mm"), FontSize/ArrowSize via ViewObject setzbar; Draft.make_text positioniert Wertetabellen — sauberer als eigene Texte zu bauen.
- **Sekundäre Renders brauchen Selection-Fit nicht immer:** "ViewSelection" + danach Selection.clearSelection() vor `saveImage` — sonst cyan-markierte Objekte im PNG (Selektions-Highlight bleibt hängen).

## CAD-Audit 2026-12-08 (Fortsetzung)

- **Voxel-Map vor Interpretation:** Bei mehrbandigen Geometrien (hier Frame 14,1–14,79 und 14,79–15,5) MUSS die Materialkarte für jedes z-Band separat aufgenommen werden — ein Band mit Materialsturz (Slot-Steg) im unteren Band erzeugt scheinbar eine "Lippe" am Übergang.
- **FreeCAD-Rotation der Auto-Backups:** `.FCBak`-Dateien rotieren; eigene .FCBak-Kopien werden mit überschrieben. Verlässliche Sicherung = Kopie mit NEUEM Namen (z. B. `..._vorher.FCStd`).
- **zoomIn-Fallback für Ortho-Shots:** Wenn `setViewDirection`+`ViewFit` winzig bleibt, sind mehrere `v.zoomIn()`-Aufrufe nach dem Fit ein verlässlicher Zoom-Weg für FreeCAD-GUI-Screenshots (Ortho).
- **Mehrzeilige Python-Tuples im `return` brechen:** `return 200, {...},\n"application/json"` liest Python als 2-Tuple + freistehenden String → HTTP-Handler kracht mit „not enough values to unpack (expected 3, got 2)". Umgebende Klammern `return (200, {...}, "...")` erzwingen den 3-Tuple (Gerätesimulator, 6 Stellen).
- **%-Format-Templates: einzelnes Literales `%` escapen:** Der Simulator-Shell-HTML nutzt `%(css)s`-Maps; ein literal `100%` im Caption-Text beendete den Format-String früh → `TypeError: not enough arguments`. `%%` im Template schreiben.
- **svg_visuals-Route-Kontrakt:** `/api/svg` reicht `theme/text_dir/font_scale` an ALLE 13 Generatoren; `alert_glyph`/`ruler_guide` mussten `font_scale` nachgerüstet bekommen — sonst 500 auf der Route (Phase-14-Tests prüften die Generator-Funktion direkt, nicht die Routen-Kw-Weiterleitung → Lücke).
- **Windows-Freier-Port ohne os.kill:** Socket-Bind-Probe (`sock.bind((host, port))` mit `port=0`-Fallback) statt Pid-Poken — `os.kill(pid, 0)` macht auf Windows harte Kills (bekannt aus Phase 7).
- **DB-Klone WAL-safe:** `source_conn.backup(backup_conn)` vom read-only geöffneten Original klont live-WAL-DBs korrekt; `shutil.copy2` auf eine DB mit -wal-Sidecar verliert committed Frames. Originals-Check bleibt `PRAGMA quick_check` read-only.
- **Test-Harness-Fehler-Semantik:** HTTP-Harness-Methode sollte 4xx als Rückgabe (`code, payload`) liefern statt Exception zu raisen — sonst verlangen Validationstests pytest.raises-Boilerplate und Gate-Assertions kippen.
- **SIM-State-FSM-Namen:** Der echte `core.modem_manager`-State heißt `sim_pin_required` (nicht `pin_required`); Deck-Alias-Mapping (`pin_required → sim_pin_required`) hält UI-Dropdown kurz und den Core-Vertrag exakt.

## Geraetesimulator (2026-12-11) — Festplatten-/Testabfall-Erkenntnisse

- **pytest-Of-Brain tmpdir ist stiller Speicherfresser:** Jeder Suite-Lauf kopiert recipes.db (274 MB) + sacred_islam.db (33 MB) pro Test in `%LOCALAPPDATA%\Temp\pytest-of-brain\pytest-N\`; ein 250-Test-Lauf = ~35 GB, pytest räumt VORHALTEN nicht ab. Fix entweder `--basetemp=D:\...` oder nach großen Läufen den Ordner löschen (Details M#3).
- **Windows-Größenverifikation schneller machen:** Ordner-Größe per `Measure-Object -Property Length -Sum` auf `Get-ChildItem -Recurse` ist ok; bei riesigen Bäumen (Temp/Docker) besser gezielt pro Unterordner gruppieren statt rekursiv 40-GB-Bäume mehrfach zu traversieren.
- **Sicherheitsverifikation bei Speicher-Anomalie PRIMA (nur danach Speicheranalyse):** Bei bekanntem Malware-Vorfall (XblGameCachesTask 07.12.) ist der Nutzer-Verdacht berechtigt; kurzer, gezielter Sweep (Fake-Task-Name + onedrive-sync.ps1-Name + Run-Keys + enc-Task-Scan) ist < 1 min und stellt die Ruhe zuerst her — hier: alles clean.

## First-Boot-Geraet mit Gemma 4 E2B (2026-12-12)

- **Gemma-Familie "denkt" zuerst:** llama-server mit gemma-4-E2B-it Q4_K_M liefert `reasoning_content` (Thinking Process) und leertes `content`, solange max_tokens zu klein (>300 versprochen wurden). Fix: `max_tokens=900` + Client-Strip (`_strip_thinking_text`) der Denkreste + Recovery aus reasoning_content, wenn content leer blieb. `chat_template_kwargs: {thinking:false}` half NICHT.
- **Latenz-Budget CPU:** 30-60 s pro Antwort auf Laptop-CPU (kein GPU). Timeout 240 s im Wrapper, HTTP-Tests mit 300 s. Auf dem CM5 gilt derselbe Kontrakt wie agent_self_monitor: 3 Threads, 2048 ctx.
- **sqlite3 cross-thread = ProgrammingError:** Der Wizard lebt auf EINER Connection, wird aber von ThreadingHTTPServer-Worker-Threads bedient → `check_same_thread=False` beim Connect setzen (plus wizard._lock); sonst 500 auf jeder Wizard-Route nach >1 Thread-Handler.
- **Port-Konflikt-Diagnose:** Ein alter Server-Prozess hielt Port 8725 und antwortete auf Probes mit ALTEM Zustand (flag=1) → Schein-Bug im neuen Code. Regel: vor End-to-End-Probes alle Prozesse mit dem Skriptnamen killen; `--port` fest gesetzt lassen statt freien Port wählen, damit veraltete Instanzen sichtbar fehlschlagen statt still daneben zu liegen.
- **first_boot_completed-Flag ist bereits im Schema:** `system_meta.first_boot_completed='0'|'1'` existiert seit Phase 1 (`tools/init_liveflow_db.py`) — der erste echte Nutznießer ist der First-Boot-Wizard (setup/first_boot.py); kein Schema-Upgrade nötig.
- **40-Sprachen-Parität für Wizard-Keys:** 11 neue `setup.*`-Keys + `offline.normal_hint` nach Core-7-Muster (de/en/en-GB/ar/fr/es/tr direkt, Rest en-Fallback); `tests/test_40_languages_parity.py` blieb 156/156 grün ohne Anpassung (Fallback-Konvention).

---

## 9. Echter OS-Startbildschirm + Wizard-Delivery (2026-12-12, Bugfix-Session)

- **Bug 1 — Wizard war nie sichtbar:** `_boot_wizard_html()` existierte, aber der Outer-Handler lieferte "/" immer an die Roh-Kiosk-Shell → leerer Screen (Nutzer-Screenshot). Fix: First-Boot-Gate in `_dispatch` liefert Wizard auf "/", nach `finish` die echte Shell. **Lektion: Jede generierte HTML-Seite braucht eine ausgelieferte Route — ohne Delivery-Route ist sie toter Code.**
- **Bug 2 — Kiosk-`<main id="content">` war Skelett:** die Phase-4-Shell definierte nie einen Home-Inhalt. Auf dem echten Tablet gehört dort die Kachel-Fläche. Fix: echtes Home in `ui/server.py` (`_home_screen_html`, 11 Modul-Kacheln, `/module/<key>`-Panels mit Live-API-Fetch). Panel-Karten konsumieren **nur echte Routen** (`/api/briefing`, `/api/diary/recent`, `/api/calendar/today`, `/api/diagnostics` ...) — keine Fake-Daten.
- **Bug 3 — `home_html` berechnet, aber nie in den Body eingebaut** (toter Wert) → Panels fehlten in der gerenderten HTML. Lektion: nach jeden Renderer-Wechsel sofort mit `id=`-Asserts prüfen, nicht nur Marker-Wörtern (CSS-Klassennamen matchen sonst fälschlich „module-panel").
- **Shell-Sprachquelle:** `/` ohne Query-Param weiß die UI-Sprache nicht. Fix: `services["profile_lang"]`-Hook (liest `user_profile.primary_lang` aus der Runtime-DB) — Query-Params winnnen weiterhin. Muster übertragbar auf Theme-/Schrift-Hooks.
- **i18n-Core-7-Regel** für 17 neue Keys (`home.*`, `module.*`): de/en/en-GB/ar/fr/es/tr direkt, Rest via en-Fallback; Parität 40/40 geprüft.
- **Windows-DB-Lock:** EmergencyCard hält `emergency.db` offen — `TemporaryDirectory()` ohne `ignore_cleanup_errors=True` wirft `PermissionError` beim Aufräumen; Test-Harness nutzt deshalb explizite Runtime-Dirs (M#3-Konvention `--basetemp=D:\pytest_tmp`).
- **Test-Realismus:** `test_kiosk_shell_renders` erwartete Kiosk-Shell im First-Boot-Zustand — der war nie der echte Erstkontakt. Neuer Contract: Erstkontakt = Wizard, nach `finish` = Home-Grid. Suite 45→52 Tests.

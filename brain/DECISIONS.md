# 🧠 Decisions — Design- & Technologie-Entscheidungen

> Jede Entscheidung mit Datum, Begründung und verworfenen Alternativen. Append-only.

---

## D1 — Compute-Plattform: CM5-NANO-B statt Raspberry Pi 5 (2026-12-05)

**Entscheidung:** CM5 Lite 8 GB auf WaveShare NANO-B Carrier.

**Begründung:**
- BCM2712 = exakt derselbe SoC wie Pi 5 → alle Software-Pläne (Whisper.cpp, Piper, Touch-UI) unverändert lauffähig 🍀
- Nur 4,7 mm hoch (Pi 5 + Active Cooler ≈ 14+ mm) — entscheidender Faktor für das 14,2-mm-Slim-Ziel
- Kein Lüfter nötig → passiv gekühlt, leiser, weniger Energie (Lüfter ~1 W entfällt)

**Verworfen:**
- Pi 5 (8 GB): zu dick (Active Cooler), zu hungrig für 8–10 h Akku 🧮
- Pi Zero 2 W: leistungsmäßig zu knapp für Whisper + Piper + UI gleichzeitig
- CM4 Lite: ältere Generation, kein BCM2712, Software-Port nötig

**Folge:** Custom-Carrier später möglich (KiCad 90×55), NANO-B zunächst als Verifikationsträger.

---

## D2 — Spine-Architektur: Komponenten seitlich, nicht hinter dem Panel (2026-12-05)

**Entscheidung:** Panel (11,6 mm) ist die Front; Akkus (3× LP515488), CM5+NANO-B liegen SEITLICH im Spine-Kanal; Gesamt 14,2 mm.

**Begründung:** „Hinter-Panel"-Variante rechnet sich zu 21,34 mm auf (Panel 11,6 + Akku 5,1 + PCB 1,25 + Luft/Spiel) 🧮. Nur die Spine-Platzierung erreicht das „halb so slim"-Ziel aus dem Plan.

**Verworfen:** hinteres Akkufach (zu dick), um 90° gekippte Akkus (Kantenkonflikt an 194-mm-Glaslänge).

---

## D3 — Magnete bündig außen statt Tasche mit Restwand (2026-12-05)

**Entscheidung:** 4× N52 Ø15×3 mm durchgehende Taschen Ø15,5×3,0, Magnete von außen bündig.

**Begründung:** Erstvarianten-0,45-mm-Restwand hinter einem Ø15-Loch ist im FDM-Druck fragil UND verliert ca. 35 % Haltekraft (Luftspalt) 🧮. Bündige Auflage → ~160 N Gesamthalt, SF ≈ 34 🧮.

---

## D4 — Energiebasis: 3× LP515488 + PCM, 42,2 Wh (2026-12-05)

**Entscheidung:** 3 parallele Pouch-Zellen 3800 mAh @ 3,7 V + PCM, thermisch getrennt von CM5.

**Begründung:** 42,2 Wh → 9,7 h Vollbetrieb / ~12 h gedimmt 🧮 — Zielband 8–10 h erreicht ohne Zellenstapel in Z-Dicke. Pouch = flachster Energiedichte-Kompromiss.

⚠️ Beim Kauf: UL2054-zertifizierte Zelle wählen (Sicherheit, keine No-Name-Pouches).

---

## D5 — Rückwand komplett plan (Stand-Pads = Magnetebene) (2026-12-05)

**Entscheidung:** Alle Rückwand-Kontakte auf z0–1,8: 4 Stand-Pads + 4 bündige Magnete; Buttonkopf versenkt (z 0,3–1,8).

**Begründung:** Hängemodus braucht magnetisch plan aufliegende Fläche (Hänge-Luftspalt durch 1,7-mm-Pads wäre −Haltekraft-Beweis im Design-Freeze-Audit). Button versenkt verhindert versehentliches Auslösen am Metall.

---

## D6 — Ports & Bedienelemente (2026-12-05)

**Entscheidung:** USB-C (27 W Lade) unten-seitlich mit 90°-Winkelstecker-Freiraum; USB-A offen (Peripherie/Audio-Option); 1 physischer Button (152, 8) Ø13,2 Loch; Mik-Ø1,8 im FrontFrame; 5 Sound-Slots im unteren Frame-Steg.

**Begründung:** Kabelfreigänge für Stecker statt Abknicken; Slots unter TP-VA-Ende (y207,42) im y209–217-Steg = echte Durchbrüche im Solid, nicht im Displaybereich.

---

## Offen (noch keine finale Entscheidung)
- Custom-Carrier (KiCad) vs. NANO-B dauerhaft → nach Prototyp-Treffen
- Lautsprecher-Chips + Mik-MEMS konkrete Modelle (🟡 Platzhalter)
- Front-Display: direkte Glasauflage vs. 0,3-mm-Dämmstreifen → beim Zusammenbau testen

---

## D7 — Geraetesimulator-Architektur (2026-12-11)

**Entscheidung:** Der Laptop-Simulator bettet das ECHTE LiveFlowUI/eche Services ein (gleiche Klassen wie auf dem Gerät, In-Process-Komposition in `compose_runtime`), NICHT eine HTML-Mockup-Nachbildung. DB-Isolation über sqlite3-Backup-Klone in `.sim_runtime/`; Hardware-Surface (Akku/Temp/SIM/Notfall-Taster) als injizierte Probe-Fns auf die realen Manager (ModemManager/PowerManager/AgentSelfMonitor/EmergencyTrigger), exakt der Gerät-Runtime-Injections-Schnittstelle.

**Verworfene Alternative:** Reines HTML/JS-Mockup (schneller, aber 0 API-Parität, Tests würden Fake-Routen validieren) oder VNC/VM (zu schwer, keine Laptop-Mikro-Bridge).

**Audio-Vereinbarung:** Piper-TTS läuft im Simulator als Dry-Hook (Untertitel + Earcon-Struktur bleiben live); echte Piper-Stimme bleibt Geräte-Pflicht (kein 2,33-GB-Modell-Doppel auf dem Laptop).

---

## D8 — Echtes First-Boot-Geraet statt Simulator-Deck (2026-12-12)

**Entscheidung:** Der Laptop startet ab jetzt wie ein neu gekauftes v6-Tablet: reiner `800×1280` Kiosk (`LiveFlowUI`) im randlosen Edge/Chrome-`--app`-Fenster, kompletter First-Boot-Wizard (`setup/first_boot.py`) über die echte `system_meta.first_boot_completed`-Flag-Semantik, echte Services (Wizard → AccessibilityVoiceEngine, i18n-40, EmergencyGoalStore, RuntimeSetupGate für Mushaf/Afasy). Die Laptop-KI läuft lokal über `llama-server.exe` + `gemma-4-E2B-it Q4_K_M` (2,96 GB, `models/llm/`, n_ctx 2048, 3 Threads, Thinking per Client-Strip ab) — FastRouter bleibt der 0-ms-Pfad für alle festen Intents, das LLM ist nur für freie Sprache zuständig.

**Verworfene Alternativen:** Simulator-Deck (verworfen: keine echte Gerätesicht), Whisper/Piper-Dry ohne echte Binaries (verworfen: piper-tts pip + echte ONNX-Stimmen unter `models/piper/` sind bereits installiert und werden benutzt), Cloud GLM als Erstkontakt (verworfen: First-Boot muss 100 % offline funktionieren), llama-cpp-python (verworfen: CPU-Wheel ohne CUDA-Vorteile, llama-server ist der offizielle Phase-6-Kontrakt).

**Geräte-Übertragbarkeit:** `core/llm_gemma.py` benutzt exakt die Phase-6-Fahnen (`--ctx-size 2048 --threads 3`) und das `LLM_RAM_BUDGET_MB=2500`-Budget (GGUF 2,96 GB File + KV bei 2048 ctx passt in 8 GB CM5 neben Whisper/Piper/Kiosk). Die Datei `start_liveflow.bat` startet ohne Argumente immer auf "Neu gekauft" (Runtime-Reset), mit `--keep-runtime` wird eine begonnene Einrichtung fortgesetzt.

---

## D9 — Kiosk-Home = echte Modul-Kacheln + Wizard-Delivery (2026-12-12)

**Entscheidung:** Die leere Kiosk-Shell (`<main id="content">`) war kein Design-Zustand, sondern ein Bug. Echter Startbildschirm jetzt in `ui/server.py` selbst (läuft später identisch auf dem CM5):
- `/` = Kachel-Grid der echten Module (Mushaf, Al-Afasy, Briefing, Rezepte, Scribe, Tagebuch, Listen/Kalender, Kids, Gesundheit 50+, Notfall, System) — i18n-40 (`module.*`/`home.*`, core-7 direkt + en-Fallback), RTL folgt `user_profile.primary_lang` via `profile_lang`-Hook.
- `/module/<key>` = Live-Panel, das die echte Modul-API konsumiert (`_HOME_PANELS`-Map, kein Fake): Briefing, Rezept-Suche, Tagebuch-Recent, Kalender-Today, Senior-50, Notfall-Status, Diagnose, Mushaf-Seite, Afasy-Status.
- First-Boot-Gate im Outer-Handler: solange `first_boot_completed='0'` liefert `/` den echten 8-Schritte-Wizard (mit Web-Speech-Mik-Bridge und Piper-/SpeechSynthesis-TTS-Brücke `/api/boot/tts`); nach `finish` die echte Home-Shell.

**Verworfene Alternativen:** Wizard nur als separate URL (`/setup`) — verworfen, weil der Erstkontakt-Nutzer niemals eine URL kennt (Gerät startet immer auf `/`); Home als `first_boot_device.py`-Overlay — verworfen, weil der Startbildschirm zur echten OS-Shell gehört und so auf dem CM5 identisch läuft.

**Konsequenz:** Phase-4-Shell-Contract erweitert (Tile-Panel + `data-action="open-module"`), `tests/test_first_boot_device.py` 52 Tests, `TestKioskHome`-Klasse deckt RTL-Arabisch am echten Home ab.

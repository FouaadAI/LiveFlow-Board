# LiveFlow Desktop-Daemon — Protokoll-Vertrag & Architektur-Ausnahme

Stand: 2027-01-01 · Status: **Phase 2 umgesetzt** (Lane A Kamera +
Lane B Bildschirm/ROI; Phase 1: Desktop-Gerüst + Daemon-Skelett),
auf Basis des genehmigten Architektur-Plans
(`liveflow-desktop-architektur-plan.md` im Goal-Arbeitsbereich) und
Fouaads GO vom 2027-01-01 inkl. der Entscheidungen D1–D5.

---

## 1. Architektur-Ausnahme (ausdrücklich dokumentiert)

Die bisherige Repo-Regel (`docs/flutter_app_architecture.md` §1) lautet:
*„Keine Datei unter `app/` importiert Python-Code zur Laufzeit."*

Für die Windows-Desktop-Schicht gilt ab sofort die folgende, von Fouaad
mit dem GO vom 2027-01-01 genehmigte **Ausnahme**:

- `desktop_daemon/` ist eine **eigene Komponente** auf Repo-Ebene —
  kein Teil von `app/`, kein Teil des Python-Kerns (`core/`, `modules/`,
  `tests/` bleiben unverändert und unberührt).
- Die App **importiert weiterhin keinen Python-Code**. Sie spricht mit
  dem Daemon ausschließlich über das Loopback-Protokoll dieses Dokuments
  (HTTP/JSON, `127.0.0.1`, Session-Token). Der Daemon importiert
  umgekehrt nichts aus `app/` und kennt keine LiveFlow-Datenbanken
  (Ausnahme ab Phase 4: sein eigener Lane-C-Index).
- Das LLM bleibt in der App (Entscheidung D2, zentraler
  `ResourceArbiter`); der Daemon macht Vision (Lanes), OCR/YOLO und —
  ab Phase 3 — Tools hinter dem Policy-Gate. Keine Cloud-Anbindung,
  keine Telemetrie, keine Drittanbieter-APIs (LiveFlow-Regel).
- Es wird **kein Code** aus `Mark-XXXIX-OR-Assistant` übernommen
  (keine LICENSE-Datei, CC-BY-NC-Anspruch — Clean-Room-Neuschreibung
  der Muster). `OpenJarvis` (Apache-2.0) dient nur als Muster-Referenz
  für Registry/Policy; kein Framework-Code wird eingebunden.

## 2. Komponenten

| Seite | Baustein | Ort |
|---|---|---|
| App | `DaemonSupervisor` (Spawn, Heartbeat, Neustart, Orphan, Shutdown) | `app/lib/core/daemon/daemon_supervisor.dart` |
| App | `DaemonClient` / `HttpDaemonClient` (REST, Token, Fehler-Mapping) | `app/lib/core/daemon/daemon_client.dart` |
| App | `DaemonEvent` + `DaemonDomain` (Event-Hülle mit Domain-Tag) | `app/lib/core/daemon/daemon_event.dart` |
| App | Prozess-Abstraktion (`DaemonProcessLauncher`, `DaemonRuntimeInfo`) | `app/lib/core/daemon/daemon_process.dart` |
| App | Windows-Shell (Tray, Close-to-Tray, Hotkey, Supervisor-Start) | `app/lib/features/desktop/desktop_shell.dart` |
| App | Single-Instance-Mutex im Runner | `app/windows/runner/main.cpp` |
| Daemon | Entry + Bind + Laufzeit-Datei | `desktop_daemon/src/liveflow_daemon/main.py` |
| Daemon | HTTP-API + Auth | `desktop_daemon/src/liveflow_daemon/api/server.py` |
| Daemon | Config/Lifecycle/Events | `desktop_daemon/src/liveflow_daemon/runtime/` |
| Vertrag | Kanonische JSON-Schemas | `desktop_daemon/contracts/` |

Verdrahtung in der App: `AppServices.daemonSupervisor` (nullable —
auf Android und in Tests immer `null`), gesetzt nur von der
Desktop-Shell. `AppServices.panicStopAll()` registriert den Supervisor
als PanicStop-Komponente `daemon`, sobald er existiert (Regel D4).

## 3. Transport & Sicherheit

- Bind: ausschließlich `127.0.0.1`, Port `0` (ephemer, OS-vergeben).
  Ein `LIVEFLOW_DAEMON_HOST` ≠ `127.0.0.1` beendet den Daemon-Start
  mit Fehler (fail-closed). Es ist **keine** Firewall-Regel nötig.
- Session-Token: 256 Bit (64 Hex-Zeichen), von der App pro
  Daemon-Start erzeugt, Übergabe nur über die Umgebungsvariable
  `LIVEFLOW_DAEMON_TOKEN` beim Prozessstart — nie als CLI-Argument,
  nie in Dateien, nie in Logs. Authentifizierung per
  `Authorization: Bearer <token>` (konstantzeitiger Vergleich).
- Ohne/mit falschem Token antwortet der Daemon ausschließlich `401` —
  auch auf `/v1/health`.
- Jede Antwort ist JSON und trägt eine `request_id` (vom Client per
  `X-Request-Id` gesetzt oder vom Daemon erzeugt). Fehler sind
  strukturiert: `{"error": {"code": "...", "message": "..."},
  "request_id": "..."}`.
- Versionierung über den Pfad-Präfix `/v1/` und das Feld `protocol`
  in der Health-Antwort.

## 4. Laufzeit-Datei (`daemon.json`)

Der Daemon schreibt nach dem Bind atomar (Temp-Datei + Replace) eine
Entdeckungs-Datei ins Runtime-Verzeichnis
(App-Datenordner, Unterordner `daemon/`):

```json
{
  "pid": 12345,
  "port": 51234,
  "started_at": "2027-01-01T00:00:00.000+00:00",
  "started_epoch": 1798761600.0,
  "protocol": 1,
  "version": "0.1.0"
}
```

Sie enthält **kein Token**. Beim sauberen Beenden entfernt der Daemon
die Datei selbst; der Supervisor entfernt sie nach einem Crash-Pfad,
wenn die PID zu seinem Prozess gehört.

## 5. Endpunkte (Phase 1)

| Route | Antwort (Pflichtfelder) | Schema |
|---|---|---|
| `GET /v1/health` | `{status: "ok", protocol, version, uptime_s, request_id}` | `contracts/health_response.schema.json` |
| `GET /v1/status` | `{status, request_id, daemon{version,pid,started_at,uptime_s}, degradation_level (0–3), domains[], capabilities{lanes[], tools[]}}` | `contracts/status_response.schema.json` |
| `POST /v1/shutdown` | `{status: "shutting_down", request_id}`; der Daemon beendet sich danach selbst | — |

Phase 1 meldet ehrlich `capabilities: {lanes: [], tools: []}` — Lanes
kommen in Phase 2/4, die Tool-Registry in Phase 3. Unbekannte Routen
antworten mit strukturiertem `404` (`code: "not_found"`).

### Phase 2 (Lane A + Lane B)

| Route | Zweck | Schema |
|---|---|---|
| `POST /v1/lanes/a/start` | Lane A starten (Kamera **nur** auf diesen expliziten Befehl, D4); `503 lane_unavailable` mit ehrlichem Grund, wenn Adapter/Modell fehlen | `contracts/lane_a_state.schema.json` |
| `POST /v1/lanes/a/stop` | Lane A stoppen (idempotent) | `contracts/lane_a_state.schema.json` |
| `POST /v1/screen/query` | Lane-B-Analyse: Body = `screen.query` (Modus `fullscreen`\|`roi`, optionale Frage); Antwort: Cache → OCR → (VLM deaktiviert) mit `source`-Angabe | `contracts/screen_query_request.schema.json`, `contracts/screen_query_response.schema.json` |
| `POST /v1/panic` | PanicStop: stoppt beide Lanes sofort, der Daemon selbst bleibt laufen | — |
| `GET /v1/events` | WebSocket-Upgrade (nach Bearer-Auth): Event-Hüllen (§6) als Text-Frames; Heartbeat `system.heartbeat` alle 2 s | `contracts/event_envelope.schema.json`, `contracts/camera_detection.schema.json` |

`GET /v1/status` trägt ab Phase 2 zusätzlich das optionale Feld
`lanes` mit den Detail-Zuständen beider Lanes (`lane_a_state` /
`lane_b_state`); `capabilities.lanes` listet nur tatsächlich
verfügbare Lanes. Fehlen die optionalen Vision-Abhängigkeiten
(OpenCV/OpenVINO/mss/RapidOCR), startet der Daemon trotzdem und
meldet die Lanes ehrlich als `unavailable` mit Grund — nie einen
Crash, nie eine falsche Verfügbarkeit.

### Phase 3 (Tool-Registry + Policy-Gate)

| Route | Zweck | Schema |
|---|---|---|
| `GET /v1/tools` | Registry-Listing: pro Tool der kanonische Eintrag plus Live-Verfügbarkeit (`available`, `unavailable_reason`) | `contracts/tools_list_response.schema.json`, `contracts/tool_registry_entry.schema.json` |
| `POST /v1/tools/{name}/invoke` | Ein Aufruf durch das Policy-Gate: Schema-Prüfung → Pfad-Policy → Risikoklasse. `read_only` läuft direkt (begrenzter Worker-Pool, `timeout_ms` des Eintrags), `side_effect_confirm` erzeugt nur eine offene Bestätigung und antwortet `confirmation_required`, `blocked` wird sichtbar abgelehnt | `contracts/tool_invoke_request.schema.json`, `contracts/tool_result.schema.json` |
| `POST /v1/confirmations/{id}` | Entscheidung der App (`approve`/`deny`, ein einziges Mal gültig). Approve führt das Tool einmal aus und antwortet mit seinem Ergebnis; abgelaufene Bestätigung → `410 confirmation_expired`, es läuft nichts | `contracts/confirmation_decision.schema.json`, `contracts/confirmation.schema.json` |
| `GET /v1/tools/audit?limit=N` | Letzte Einträge des Audit-Logs (`tools_audit.jsonl` im Runtime-Verzeichnis): Tool, Aktion, Ergebnis, SHA-256 der Parameter — niemals Parameterwerte | `contracts/audit_entry.schema.json` |

Regeln des Gates (Plan §7.4/§9, Entscheidung D3):

- **Fail-closed bei Dateien:** Parameter, deren Input-Schema
  `"format": "path"` trägt, müssen innerhalb der `allowed_roots`
  des Eintrags auflösen; leere Roots = jeder Pfad abgelehnt.
  Sensible Orte (`.ssh`, `.aws`, Schlüsseldateien, `.env`,
  Credentials) sind auch innerhalb einer Root gesperrt. Die Roots
  kommen aus `LIVEFLOW_DAEMON_TOOL_ROOTS` (OS-Pfadliste).
- **60-Sekunden-Fenster:** Eine Bestätigung ist asynchroner Zustand
  (kein blockierter Worker). Ablauf = Ablehnung; Entscheidungen
  sind einmalig. Die App zeigt die Bestätigungs-Karte im neuen
  Desktop-Design (Aurora Glass) mit Countdown.
- **Events:** `confirmation.requested` / `confirmation.resolved`
  (Domain `tools`) gehen über denselben WebSocket-Kanal an die App.
- **PanicStop:** `POST /v1/panic` löscht zusätzlich alle offenen
  Bestätigungen und verwirft wartende Tool-Aufrufe. Bereits
  laufende Handler-Threads kann Python nicht töten; ihre
  Ergebnisse werden verworfen, die Zahl läuft im Panic-Ergebnis
  als `running_at_panic` ehrlich mit.
- **Aktiv in Phase 3:** read_only `system_info`, `calculator`
  (AST-Auswerter), `window_list`, `dir_list`, `file_read`;
  side_effect_confirm nur `window_focus` (D3-Empfehlung des Plans:
  Mechanik vollständig, Aktivierung minimal); blocked
  `shell_exec`, `code_exec` (ohne Handler registriert, damit
  Anfragen sichtbar abgelehnt und auditiert werden).
  `app_launch`, `file_write`, `volume_set` bleiben unregistriert,
  bis der Phase-3-Audit-Stand gesichtet ist.

**Lane A** (Plan §5.1): Capture-Thread → Drop-oldest-Ringpuffer
(nur RAM) → Inferenz-Thread (YOLO-n/s-ONNX über OpenVINO, Fallback
ONNX Runtime; Modell = Download-Asset aus `models/manifest.json`,
**nicht** im Repo) → IoU-Tracker (ByteTrack-Prinzip, stabile
`track_id`s) → `camera.detection`-Events mit Richtung
(`left|center|right`, Hysterese), Distanzband (`near|mid|far` aus
der Box-Fläche; `distance_m` bleibt `null`, bis eine Kalibrierung
existiert) und 5-s-Cooldown pro Track. Frames werden **niemals**
auf Disk geschrieben (per Test bewiesen); eine Metadaten-Historie
existiert nur hinter dem Opt-in `LIVEFLOW_DAEMON_METADATA_HISTORY=1`
(Default aus) und speichert ausschließlich JSON-Zeilen ohne
Bilddaten.

**Lane B** (Plan §5.2): Einzel-Worker, ein wartender Slot,
Latest-wins (neue Anfrage ersetzt eine wartende → ehrliche
`busy`-Antwort). Pipeline: SHA-256-Perceptual-Key über das
herunterskalierte Raster → SQLite-Cache (LRU 500, TTL 30 Tage,
Ziel: Treffer < 50 ms; der Cache speichert **Ergebnisse**, nie
Bilddaten) → OCR. OCR-Auswahl (Plan-Kriterien Offline/Tempo/
Sprachen): **RapidOCR-ONNX** ist der Default (offline, ONNX,
mehrsprachig); die Windows-OCR-Engine wäre der schnellste Pfad,
ist aber ohne WinRT-Bridge aus Python nicht erreichbar — der
Adapter meldet das ehrlich als `unavailable` statt zu raten
(erzwungen testbar via `LIVEFLOW_DAEMON_OCR_ENGINE`). Die
VLM-Stufe ist ein **deaktivierter Stub** (D5: kein VLM vor dem
Laptop-Benchmark) mit hartem 20-s-Timeout-Konstantenwert; Lane B
antwortet dann mit `notes: ["vlm_disabled"]`.

**Benchmark:** `desktop_daemon/tools/bench_lanes.py` misst auf dem
Laptop Lane-A-FPS @640, Lane-B-OCR-Latenz, Cache-Treffer-Latenz und
RAM (`--fake` prüft nur die Harness-Mechanik deterministisch).
Die echten Zahlen sind Laptop-Schritte; ohne Vision-Extra meldet
das Skript die Lanes ehrlich als nicht verfügbar.

### Phase 4 (Lane C: Bildschirm-Scanner + Ressourcen-Wächter)

| Route | Zweck | Schema |
|---|---|---|
| `POST /v1/lanes/c/start` | Lane-C-Hintergrund-Schleife starten (Scanner ist **Default aus**; der manuelle Snapshot unten braucht die Schleife nicht); `503 lane_unavailable` mit ehrlichem Grund, wenn Capture/OCR fehlen | `contracts/lane_c_state.schema.json` |
| `POST /v1/lanes/c/stop` | Lane-C-Schleife stoppen (idempotent) | `contracts/lane_c_state.schema.json` |
| `POST /v1/screen/scan` | Manueller Vollbild-Scan (Snapshot): läuft auch ohne gestartete Schleife; `503 lane_unavailable` / `503 scan_timeout` | `contracts/screen_scan_response.schema.json` |
| `GET /v1/screen/index/search?q=…&limit=N` | Volltextsuche im Lane-C-Index (FTS5, neueste Treffer zuerst; `q` Pflicht → sonst `400`; `limit` Default 20, Max 100) | `contracts/screen_search_response.schema.json` |

`GET /v1/status` trägt ab Phase 4 zusätzlich `lanes.lane_c`
(`lane_c_state`) und das optionale Feld `resources`
(`{cpu_percent, ram_percent, gpu_percent, level, level_since,
sampler}`); `degradation_level` ist jetzt die echte Stufe des
Ressourcen-Wächters statt des Platzhalters 0.

**Lane C** (Plan §6.3): Diff-Gate alle 0,5 s — ein
320-px-Graustufen-Thumbnail wird per dHash (64 Bit) und
Pixel-Diff-Anteil mit dem letzten **gescannten** Frame verglichen;
Scan nur bei Hamming-Distanz ≥ 6 **oder** > 2 % geänderter Pixel.
Ein ruhender Desktop erzeugt **null** Scans (Zähler `quiet_ticks`
im Status). Der Scan zerlegt das Vollbild in 512×512-Tiles
(Überlappung 32 px; 1920×1080 = 12 Tiles), OCR-verarbeitet aber
nur Tiles, die sich gegen den Vorgänger-Scan geändert haben
(Tempo-Deckel: max. 2 Tiles pro 250 ms; unveränderte Tiles
übernehmen ihren Index-Eintrag). Zwischen den Tiles gewinnt
Lane B jederzeit (Pause-Check). Findings sind ausgewiesene
**Schlüsselwort-Heuristiken** über dem OCR-Text
(`error` > `dialog` > `input` > `text`) — kein
Oberflächen-Verständnis. Jeder Scan schreibt seine Tile-Texte in
den daemon-eigenen SQLite-Index (`lane_c_index.sqlite3`, FTS5,
WAL) und publiziert ein `screen.scan`-Event (Domain `vision`).
Der Index rotiert bei 1 GB (älteste Scans werden gelöscht);
gespeichert werden ausschließlich OCR-Texte und Metadaten —
**keine Bilddaten** (gleiche Privacy-Konstruktionsregel wie
Lane A). `POST /v1/panic` stoppt auch Lane C.

**Ressourcen-Wächter** (Plan §6.5): Ein Sampler misst alle 2 s
(Env `LIVEFLOW_DAEMON_GUARD_INTERVAL_S`) CPU/RAM (POSIX:
`/proc`; Windows: ctypes) — die iGPU ist aus dem Daemon heraus
nicht messbar und wird ehrlich als `null` geführt, nie geschätzt.
Stufen über ein ≥10-s-Fenster: **1** = CPU > 75 % oder RAM > 80 %
→ Lane C pausiert; **2** = CPU > 90 % → zusätzlich Lane-A-FPS auf
5 gedrosselt (Override, wird beim Abklingen automatisch
aufgehoben); **3** = RAM > 92 % → Lane A wird gestoppt (bewusst
**ohne** Auto-Neustart — die Kamera schaltet der Nutzer wieder
ein). Deeskalation: eine Stufe pro erfülltem Leer-Fenster (kein
Flattern). Jeder Stufenwechsel geht als `daemon.status`-Event
(Domain `system`) an die App und wird dort angezeigt —
Degradation ist nie still.

**Soak-Test:** `desktop_daemon/tools/soak_test.py` fährt den
echten Server auf Fake-Adaptern (Lane A + C laufend, Guard mit
Skript-Sampler inkl. Hochlast-Phase), pollt Health/Status,
wechselt Szenen und misst RSS-Verlauf, Zähler und Rest-Threads
nach API-Shutdown; JSON-Report, Exit 0 nur bei RSS-Wachstum
< 5 %, 0 Fehlern und keinem verwaisten Thread.

## 6. Event-Hülle (Domain-Tag)

Alle Events (ab Phase 2 per WebSocket, app-seitig schon heute für die
Supervisor-Lifecycle-Events) nutzen die Hülle
`contracts/event_envelope.schema.json`:

```json
{"type": "camera.detection", "domain": "vision",
 "ts": "2027-01-01T00:00:00.000Z", "payload": { }}
```

`domain` ist eines von `quran`, `health`, `kids`, `notes`, `calendar`,
`live_show`, `vision`, `tools`, `system` (Lebenszyklus von
Daemon/Supervisor selbst). Jede Domain hat eigene Grenzen/Warteschlangen;
ein Fehler in einer Domain darf keine andere mitreißen. Zusätzliche
Top-Level-Felder sind verboten (`additionalProperties: false`).

Die Schemas in `desktop_daemon/contracts/` sind die **einzige**
Wahrheitsquelle für das Drahtformat: Die pytest-Suite des Daemons und
die Dart-Contract-Tests (`app/test/core/daemon/daemon_contract_test.dart`)
lesen dieselben Dateien.

## 7. Lebenszyklus (Supervisor, Plan §5.2)

1. **Start:** Orphan-Prüfung → Token erzeugen → Prozess mit Token in
   der Umgebung spawnen → Laufzeit-Datei abwarten (PID muss zum
   gespawnten Prozess passen) → `/v1/health` pollen (Timeout 10 s).
2. **Heartbeat:** alle 2 s `/v1/health`. 2 Fehlschläge → Zustand
   `unreachable` (UI/Tray zeigt „keine Antwort“), 3 → Neustart.
3. **Neustart:** Backoff 1 s / 4 s / 16 s, **maximal 3 Neustarts**,
   danach Zustand `failed` mit ehrlicher Fehlermeldung — keine
   Endlosschleife.
4. **Sauberes Beenden:** `POST /v1/shutdown` → max. 5 s auf das
   Prozessende warten → erst dann Prozessbaum beenden
   (`taskkill /PID <pid> /T /F`). Nach dem Beenden der App läuft kein
   Daemon weiter.
5. **Orphan-Behandlung:** Existiert beim Start eine `daemon.json`,
   probt der Supervisor den Port mit einem bewusst falschen Token.
   Antwortet ein LiveFlow-Daemon mit seinem strukturierten `401`, wird
   der verwaiste Vorgänger per PID beendet und frisch gestartet.
   Antwortet nichts (stale Datei) oder ein fremdes Programm (Antwort
   ist nicht unser Protokoll), wird **nichts** beendet — nur die Datei
   ersetzt. Restrisiko PID-Wiederverwendung: durch die
   Protokoll-Probe praktisch ausgeschlossen, hier der Vollständigkeit
   halber benannt.

## 8. Privacy-Regeln (D4, bindend)

- Lane A (Kamera) ist standardmäßig **aus**; Aktivierung nur explizit
  in der App. Dauer-Indikator in App und Tray, solange die Kamera läuft.
- Frames werden **nie** auf Platte geschrieben und verlassen den
  Rechner nicht (der Daemon hat keinen Netzwerk-Codepfad außer
  Loopback). Persistiert werden nur Detection-Metadaten — und auch die
  nur bei aktiviertem Verlauf (Opt-in).
- `PanicStop` stoppt Daemon und (ab Phase 2) alle Lanes sofort; der
  Daemon ist als Komponente `daemon` im app-weiten PanicStop verdrahtet.

## 9. Entwicklungsmodus & Verteilung (D1)

Phase 1–3 laufen im **Dev-Modus**: Der Supervisor startet den Daemon
mit dem System-Python (`LIVEFLOW_PYTHON`, Default `python`) als Modul
`liveflow_daemon` aus dem Repo-Checkout (`LIVEFLOW_DAEMON_DIR`,
Default `<Repo>/desktop_daemon`). Der Daemon braucht **keine**
installierten Pakete (Python ≥ 3.11, nur Standardbibliothek; einzige
Dev-Abhängigkeit: `pytest==8.3.4`, exakt gepinnt). Die Auslieferung
als PyInstaller-Paket ersetzt später nur die `DaemonLaunchConfig` —
Supervisor, Protokoll und Tests bleiben gleich.

## 10. Verifikationsstand Phase 1

- Daemon: pytest-Suite (Auth, Loopback-Bind, Config, Lifecycle
  inkl. „kein verwaister Prozess nach Shutdown“, Schema-Verträge).
- App: Dart-Tests für Client (Auth-Header, Fehler-Mapping), Supervisor
  (Start/Idempotenz, Heartbeat-Zustände, Neustart-Zählung,
  Budget-Erschöpfung, Orphan/Stale, sauberes + erzwungenes Beenden),
  Event-Hülle und die Schema-Verträge beidseitig.
- **Nicht** auf der Linux-VM verifizierbar (Laptop-Schritt): der
  Windows-Build selbst (Runner-Kompilierung, Mutex, Tray, Hotkey,
  Close-to-Tray) und der Prozesslisten-Beweis „kein Daemon nach
  App-Beenden“ unter Windows. Die CI baut weiterhin nur Android
  (`.github/workflows/android-build.yml`: analyze, test, APK) — ein
  Windows-CI-Build ist ein eigener, späterer Schritt.

## 11. Verifikationsstand Phase 2

- Daemon: pytest-Suite erweitert um Vision-Units (Ringpuffer, NMS,
  Tracker inkl. Richtung/Bänder/Cooldown, Hash-Cache), Lane A/B
  gegen die deterministischen Fakes (Start/Stopp, Events,
  Busy-Verhalten, Cache-Treffer), WebSocket-Event-Kanal (Handshake,
  Auth-Ablehnung, Heartbeat) und den Beweis „keine Datei unter dem
  Daemon-Arbeitsverzeichnis nach einem Lane-Lauf“ (keine
  Frame-Persistenz).
- App: Client-Tests für die Lane-Fläche (Status-Parsing mit
  `lanes`-Block, Lane-Start, Screen-Query-Body/Antwort,
  `lane_unavailable`-Mapping, Panic-Route, echter WebSocket-Event-
  Empfang), Supervisor-Test „PanicStop schneidet die Lanes VOR dem
  Daemon-Shutdown“, Contract-Tests für alle Phase-2-Schemas,
  Widget-Test des Vision-Panels (Indikator folgt dem Daemon-Zustand).
- **Nicht** auf der Linux-VM verifizierbar (Laptop-Schritte): echte
  Kamera-/Bildschirm-Pfade (OpenCV/mss), OpenVINO-/ONNX-Inferenz mit
  dem echten YOLO-Modell, RapidOCR auf echten Screenshots, alle
  Performance-Zahlen (FPS, OCR-Latenz, Cache-Treffer, RAM) — dafür
  liegt `tools/bench_lanes.py` bereit. Der Windows-Build-Beweis aus
  Phase 1 (`flutter run -d windows`) steht weiterhin aus.

## 12. Verifikationsstand Phase 3

- Daemon: Registry-/Policy-/Executor-Units (Einträge gegen das
  §7.4-Schema validiert, Pfade ausserhalb der Roots abgelehnt,
  sensible Pfade auch innerhalb gesperrt, fail-closed ohne Roots,
  Blocked-Tools ohne Handler, Dry-Run-Regeln, Rechner-AST lehnt
  Code ab) und der komplette Bestätigungsfluss gegen einen
  Fake-Window-Backend (Approve führt aus, Deny/Ablauf/Panic führen
  nichts aus, Entscheidungen sind einmalig, Audit enthält jede
  Transition ohne Parameterwerte). HTTP-Ebene: alle vier neuen
  Routen inkl. Auth, Fehlerformen, `410` bei Ablauf, Timeout-Beweis
  (langsames Tool blockiert die API nicht) und Contract-Tests für
  alle neuen Schemas.
- App: Client-Tests für die Tool-Fläche (Listing-Parsing,
  `confirmation_required`-Antwort, Entscheidungs-Route,
  `410 → isConfirmationExpired`), Contract-Tests für die
  Phase-3-Schemas gegen dieselben kanonischen Dateien,
  Widget-Tests der Bestätigungs-Karte (Countdown, Ablauf-Sperre,
  Busy-Sperre) und des Tools-Panels (Registry-Anzeige,
  Read-only-Direktlauf, window_focus erst nach „Ausführen“).
- Design: Das Panel und die Bestätigungs-Karte sind die ersten
  Flächen der neuen Desktop-Designsprache **Aurora Glass**
  (eigene Sprache statt Mobile-Port, Fouaad-Direktive 2027-01-02)
  inkl. `SpeakerAvatar` (Aurora-Orb mit Zuständen
  idle/listening/thinking/speaking).
- **Nicht** auf der Linux-VM verifizierbar (Laptop-Schritte):
  der echte Win32-Backend (`EnumWindows`/`SetForegroundWindow`)
  gegen reale Fenster, der Windows-Build der App
  (`flutter run -d windows` / Release-Build) mit dem neuen Panel
  und die Bestätigungs-Karte gegen den echten Daemon unter
  Windows. Auf Nicht-Windows meldet der Daemon die Fenster-Tools
  ehrlich als `unavailable`.

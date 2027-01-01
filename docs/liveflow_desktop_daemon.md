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

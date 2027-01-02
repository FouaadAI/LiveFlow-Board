# LiveFlow Desktop Daemon

Eigenständige Komponente der LiveFlow-Windows-Desktop-Schicht — **kein**
Teil von `app/` und **kein** Teil des Python-Kerns. Die Flutter-App
spricht mit dem Daemon ausschließlich über das Loopback-Protokoll in
[`docs/liveflow_desktop_daemon.md`](../docs/liveflow_desktop_daemon.md)
(dort steht auch die dokumentierte Architektur-Ausnahme).

**Phase 3 (dieser Stand):** Tool-Registry + Policy-Gate auf dem
Phase-2-Stand — Routen `/v1/tools`, `/v1/tools/{name}/invoke`,
`/v1/confirmations/{id}`, `/v1/tools/audit`. Jedes Tool ist
klassifiziert (`read_only` / `side_effect_confirm` / `blocked`);
Side-Effect-Tools laufen **nur** nach App-seitiger Bestätigung
(60 s, Ablauf = Ablehnung, D3). Aktiv: `system_info`, `calculator`,
`window_list`, `dir_list`, `file_read` (read_only), `window_focus`
(einziges Confirm-Tool), `shell_exec`/`code_exec` (blocked, ohne
Handler). Datei-Tools sind fail-closed: ohne konfigurierte
`LIVEFLOW_DAEMON_TOOL_ROOTS` (OS-Pfadliste) wird jeder Pfad
abgelehnt; sensible Orte (Schlüssel, Credentials, `.env`) sind
immer gesperrt. Jeder Aufruf und jede Ablehnung landet im
Audit-Log (`tools_audit.jsonl` im Runtime-Verzeichnis — nur
SHA-256 der Parameter, nie Werte). PanicStop löscht zusätzlich
alle offenen Bestätigungen und die Tool-Warteschlange.

**Phase 2:** Lane A (Kamera) + Lane B (Bildschirm/ROI) — Routen
`/v1/lanes/a/start|stop`, `/v1/screen/query`, `/v1/panic`,
WebSocket-Event-Kanal `/v1/events`, Lane-Detail im `/v1/status`.
Die Vision-Abhängigkeiten sind ein **optionales** Extra
(`pip install -e ".[vision]"`, exakt gepinnt): Ohne sie startet
der Daemon normal und meldet die Lanes ehrlich als `unavailable`
mit Grund. Das YOLO-Modell ist ein Download-Asset
(`models/manifest.json`), **nicht** Teil des Repos.
Benchmark-Harness: `tools/bench_lanes.py` (echte Zahlen = Laptop).

## Sicherheitsmodell (nicht verhandelbar)

- Bind ausschließlich an `127.0.0.1`, Port `0` (ephemer, vom OS gewählt).
  Ein `LIVEFLOW_DAEMON_HOST` ≠ `127.0.0.1` beendet den Start mit Fehler.
- Session-Token (256 Bit, von der App pro Start erzeugt) kommt **nur**
  über die Umgebungsvariable `LIVEFLOW_DAEMON_TOKEN` in den Prozess —
  nie als CLI-Argument, nie in einer Datei, nie im Log.
- Jede Anfrage ohne/mit falschem Token erhält `401` — auch `/v1/health`.
- Die Laufzeit-Datei `daemon.json` enthält nur PID, Port, Startzeit,
  Protokoll- und Versionsnummer — **kein Token**.
- Fehler sind strukturiert (`{"error": {"code", "message"}}`), jede
  Antwort trägt eine `request_id`.

## Start (Entwicklungsmodus, Entscheidung D1)

Voraussetzung: Python ≥ 3.11 auf dem Laptop. Kein virtuelles
Environment und keine Pakete nötig — der Daemon läuft mit der reinen
Standardbibliothek.

PowerShell (aus diesem Ordner):

```powershell
.\run_dev.ps1
```

Das Skript erzeugt ein frisches Token, setzt die Umgebungsvariablen nur
für seine eigene Session und startet den Daemon im Vordergrund. Die
ausgegebene `daemon.ready`-Zeile zeigt Port und PID; die App findet
denselben Port über `daemon.json` im Runtime-Verzeichnis
(`%LOCALAPPDATA%\LiveFlow\daemon`).

Manuell (jede Shell):

```text
LIVEFLOW_DAEMON_TOKEN=<64+ Zeichen>  LIVEFLOW_DAEMON_RUNTIME_DIR=<Verzeichnis>
PYTHONPATH=src  python -m liveflow_daemon
```

Beenden: `POST /v1/shutdown` mit Token (Normalweg der App) oder
Strg+C/SIGTERM. Der Daemon entfernt seine `daemon.json` beim sauberen
Beenden selbst.

## Protokoll (Auszug)

| Route | Zweck |
|---|---|
| `GET /v1/health` | Liveness: `{status, protocol, version, uptime_s, request_id}` |
| `GET /v1/status` | Zustand: Daemon-Infos, Degradations-Stufe 0–3, Domains, Fähigkeiten, Lane-Details (Phase 2) |
| `POST /v1/lanes/a/start` / `stop` | Lane A (Kamera) explizit starten/stoppen — Default aus (D4) |
| `POST /v1/screen/query` | Lane B: Bildschirm/ROI analysieren (Cache → OCR; VLM deaktiviert, D5) |
| `POST /v1/panic` | PanicStop: beide Lanes sofort stoppen, offene Tool-Bestätigungen löschen, Daemon läuft weiter |
| `GET /v1/tools` | Tool-Registry: Einträge (Schema `tool_registry_entry`) + Live-Verfügbarkeit |
| `POST /v1/tools/{name}/invoke` | Tool durch das Policy-Gate aufrufen; Confirm-Tools antworten `confirmation_required` und führen nichts aus |
| `POST /v1/confirmations/{id}` | Bestätigung annehmen/ablehnen (`{decision}`); Ablauf (60 s) = Ablehnung, Antwort `410` |
| `GET /v1/tools/audit` | Letzte Audit-Einträge (nur Parameter-Hashes) |
| `GET /v1/events` | WebSocket: Event-Hüllen (Domain `vision`/`system`/`tools`) nach Bearer-Auth |
| `POST /v1/shutdown` | Sauberes Selbst-Beenden |

Die verbindlichen JSON-Schemas liegen in [`contracts/`](contracts/) und
werden von beiden Seiten getestet (pytest hier, Dart-Tests in
`app/test/core/daemon/` lesen dieselben Dateien).

## Tests

```text
python -m pip install -e ".[dev]"   # nur pytest, exakt gepinnt
python -m pytest
```

## Dependency-Disziplin

Der Daemon-Kern bleibt **stdlib-only** — auch in Phase 2. Die
Vision-Adapter (OpenCV, OpenVINO, ONNX Runtime, mss, RapidOCR)
sind ein exakt gepinntes optionales Extra (`vision` in
`pyproject.toml`) und werden **lazy** importiert: Fehlen sie, sind
die Lanes `unavailable` (Status mit Grund), der Daemon startet und
alle Kern-Tests laufen weiter. Kamera-Frames werden nie auf Disk
geschrieben; der Lane-B-Cache speichert nur OCR-Ergebnisse.
Ungeprüfte Binaries sind verboten; das YOLO-Modell kommt als
geprüfter Download nach `models/manifest.json` (SHA-256 wird beim
ersten Laptop-Lauf fest verdrahtet).

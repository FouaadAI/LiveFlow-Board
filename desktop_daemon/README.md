# LiveFlow Desktop Daemon

Eigenständige Komponente der LiveFlow-Windows-Desktop-Schicht — **kein**
Teil von `app/` und **kein** Teil des Python-Kerns. Die Flutter-App
spricht mit dem Daemon ausschließlich über das Loopback-Protokoll in
[`docs/liveflow_desktop_daemon.md`](../docs/liveflow_desktop_daemon.md)
(dort steht auch die dokumentierte Architektur-Ausnahme).

**Phase 1 (dieser Stand):** Lebenszyklus + Sicherheitsskelett —
Loopback-Bind, Session-Token-Auth, `/v1/health`, `/v1/status`,
`/v1/shutdown`, Laufzeit-Datei. Vision-Lanes folgen in Phase 2/4, die
Tool-Registry in Phase 3. `/v1/status` meldet ehrlich
`capabilities: {lanes: [], tools: []}`.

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
| `GET /v1/status` | Zustand: Daemon-Infos, Degradations-Stufe 0–3, Domains, Fähigkeiten |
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

Phase 1 hat **null Laufzeit-Abhängigkeiten** (nur stdlib) — bewusst:
`http.server` trägt die drei Phase-1-Routen, und jede zusätzliche
Abhängigkeit wäre Angriffs- und Wartungsfläche ohne Gegenwert
(Plan-Regel K8). Künftige Laufzeit-Abhängigkeiten werden in
`pyproject.toml` **exakt gepinnt** und vor dem Merge per Lockfile
eingefroren; ungeprüfte Binaries sind verboten. Die einzige
Dev-Abhängigkeit (`pytest==8.3.4`) ist exakt gepinnt.

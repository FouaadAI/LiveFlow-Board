/// Windows desktop shell (desktop expansion, Phase 1): window
/// behaviour, system tray, one global hotkey and the daemon lifecycle.
///
/// This is the ONLY place that touches the desktop plugin packages
/// (window_manager / tray_manager / hotkey_manager); it is created
/// exclusively on Windows from `main.dart`. Android never imports its
/// behaviour — the rest of the app only sees the [DaemonSupervisor] it
/// registers in [AppServices].
///
/// Honest scaffolding notes:
/// - The tray labels are German constants for the Phase 1 scaffold
///   (the assignment named them: Öffnen / PanicStop / Beenden). They
///   become regular i18n keys in a later phase, through the same
///   40-language parity process as every other UI string.
/// - The hotkey (Ctrl+Alt+L) currently shows the window and refreshes
///   the daemon status in the tray; the Lane B ROI trigger takes over
///   this registration in Phase 2.
/// - Every plugin call is failure-isolated: a broken tray or a taken
///   hotkey never blocks the app start; the shell records what did not
///   work in [DesktopShell.statusNote] instead of pretending.
library;

import 'dart:async';
import 'dart:convert' show base64Decode;
import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter/services.dart' show PhysicalKeyboardKey, rootBundle;
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:path/path.dart' as p;
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/daemon/daemon_process.dart';
import '../../core/daemon/daemon_supervisor.dart';
import '../../core/services/app_services.dart';

class DesktopShell with WindowListener, TrayListener {
  DesktopShell._(this.services, {required this.daemonDir});

  final AppServices services;
  final String daemonDir;

  DaemonSupervisor? _supervisor;
  StreamSubscription<DaemonSupervisorState>? _stateSubscription;

  /// Phase 2: the daemon-reported camera state for the tray (D4 —
  /// the permanent camera indicator). Null until the first successful
  /// status read; refreshed by [_cameraRefreshTimer] while the shell
  /// runs and after every tray action that touches Lane A.
  bool? _cameraOn;
  Timer? _cameraRefreshTimer;

  /// Human-readable note about shell pieces that failed to initialise
  /// (tray icon missing, hotkey already taken, …). Empty = all well.
  String statusNote = '';

  /// The one global hotkey of Phase 1: Ctrl+Alt+L.
  static final HotKey phase1HotKey = HotKey(
    key: PhysicalKeyboardKey.keyL,
    modifiers: const [HotKeyModifier.control, HotKeyModifier.alt],
    scope: HotKeyScope.system,
  );

  /// Creates the shell, wires window/tray/hotkey and starts the daemon
  /// supervisor. Never throws for plugin failures — the app must start
  /// even if e.g. the tray is unavailable.
  static Future<DesktopShell> initialize({
    required AppServices services,
    required String dataRoot,
  }) async {
    final daemonDir = Platform.environment['LIVEFLOW_DAEMON_DIR'] ??
        p.normalize(p.join(Directory.current.path, '..', 'desktop_daemon'));
    final shell = DesktopShell._(services, daemonDir: daemonDir);
    await shell._initWindow();
    shell._initSupervisor(dataRoot);
    await shell._initTray(dataRoot);
    await shell._initHotkey();
    return shell;
  }

  DaemonSupervisor? get supervisor => _supervisor;

  // -- window ---------------------------------------------------------------

  Future<void> _initWindow() async {
    await windowManager.ensureInitialized();
    const options = WindowOptions(
      size: Size(1280, 800),
      center: true,
      title: 'LiveFlow',
      minimumSize: Size(900, 600),
    );
    await windowManager.waitUntilReadyToShow(options, () async {
      // Close button hides into the tray; real exit is the tray menu's
      // "Beenden" (which runs the clean daemon shutdown first).
      await windowManager.setPreventClose(true);
      await windowManager.show();
      await windowManager.focus();
    });
    windowManager.addListener(this);
  }

  @override
  void onWindowClose() {
    // Close-to-tray: the daemon and the tray status stay alive; the
    // user was told by the tray's continued presence (no silent
    // background existence without an indicator).
    unawaited(windowManager.hide());
  }

  // -- daemon supervisor ------------------------------------------------------

  void _initSupervisor(String dataRoot) {
    final runtimeDir = Directory(p.join(dataRoot, 'daemon'));
    final supervisor = DaemonSupervisor(
      launchConfig: DaemonLaunchConfig.devMode(
        daemonDir: daemonDir,
        pythonExecutable:
            Platform.environment['LIVEFLOW_PYTHON'] ?? 'python',
      ),
      runtimeDir: runtimeDir,
    );
    _supervisor = supervisor;
    services.daemonSupervisor = supervisor;
    _stateSubscription = supervisor.stateChanges.listen((_) {
      unawaited(_refreshTrayStatus());
    });
    unawaited(supervisor.start());
  }

  // -- tray -------------------------------------------------------------------

  /// Resolves the tray icon to a real file path, or null (with a
  /// [statusNote]) when it cannot be produced.
  ///
  /// The icon ships as a base64 TEXT asset
  /// (`assets/desktop/tray_icon.ico.b64`): the repository tooling
  /// transports UTF-8 text only, so the binary .ico cannot travel as
  /// a repo file yet — and a binary asset declared in pubspec.yaml
  /// but absent from a checkout fails the whole asset bundle (CI run
  /// #47 proved exactly that). The decoded icon is written once into
  /// the app data directory because tray_manager needs a file path.
  /// The Windows runner's own `app_icon.ico` (exe/window icon) is a
  /// separate file that still arrives via a binary upload.
  Future<String?> _resolveTrayIconPath(String dataRoot) async {
    try {
      final encoded =
          await rootBundle.loadString('assets/desktop/tray_icon.ico.b64');
      final bytes = base64Decode(encoded.replaceAll(RegExp(r'\s'), ''));
      final isIco = bytes.length >= 6 &&
          bytes[0] == 0 &&
          bytes[1] == 0 &&
          bytes[2] == 1 &&
          bytes[3] == 0;
      if (!isIco) {
        statusNote = 'Tray-Icon beschädigt (kein ICO-Format)';
        return null;
      }
      final target = File(p.join(dataRoot, 'tray_icon.ico'));
      if (!await target.exists() || await target.length() != bytes.length) {
        await target.writeAsBytes(bytes, flush: true);
      }
      return target.path;
    } catch (error) {
      statusNote = 'Tray-Icon nicht verfügbar: $error';
      return null;
    }
  }

  String get _daemonStatusLabel {
    final state = _supervisor?.state;
    return switch (state) {
      DaemonSupervisorState.running => 'Daemon: läuft',
      DaemonSupervisorState.starting => 'Daemon: startet …',
      DaemonSupervisorState.restarting => 'Daemon: Neustart …',
      DaemonSupervisorState.unreachable => 'Daemon: keine Antwort',
      DaemonSupervisorState.failed =>
        'Daemon: Fehler — ${_supervisor?.lastError ?? 'unbekannt'}',
      DaemonSupervisorState.stopping => 'Daemon: wird beendet …',
      DaemonSupervisorState.stopped => 'Daemon: gestoppt',
      null => 'Daemon: nicht gestartet',
    };
  }

  Future<void> _initTray(String dataRoot) async {
    trayManager.addListener(this);
    // Phase 2: poll the daemon status so the tray's camera indicator
    // (D4) follows the real Lane A state even while the app window is
    // hidden in the tray.
    _cameraRefreshTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(_refreshCameraState()),
    );
    try {
      final iconPath = await _resolveTrayIconPath(dataRoot);
      if (iconPath == null) {
        return; // statusNote already set by the resolver
      }
      await trayManager.setIcon(iconPath);
      await _refreshTrayStatus();
    } catch (error) {
      statusNote = 'Tray nicht verfügbar: $error';
    }
  }

  String get _cameraStatusLabel => switch (_cameraOn) {
        true => 'Kamera: AN (Lane A läuft)',
        false => 'Kamera: aus',
        null => 'Kamera: Status unbekannt',
      };

  /// Reads the daemon-reported camera state (never local optimism)
  /// and refreshes the tray when it changed.
  Future<void> _refreshCameraState() async {
    final client = _supervisor?.client;
    if (client == null) return;
    try {
      final status = await client.status();
      final cameraOn = status.laneStates?.laneA.cameraOn;
      if (cameraOn != null && cameraOn != _cameraOn) {
        _cameraOn = cameraOn;
        await _refreshTrayStatus();
      }
    } catch (_) {
      // Daemon unreachable: the daemon status line already shows it;
      // the camera state stays at its last known value.
    }
  }

  Future<void> _refreshTrayStatus() async {
    try {
      await trayManager.setToolTip('LiveFlow — $_daemonStatusLabel');
      await trayManager.setContextMenu(Menu(items: [
        MenuItem(key: 'status', label: _daemonStatusLabel, disabled: true),
        MenuItem(
            key: 'camera', label: _cameraStatusLabel, disabled: true),
        MenuItem(
          key: 'camera_stop',
          label: 'Kamera stoppen',
          disabled: _cameraOn != true,
        ),
        MenuItem.separator(),
        MenuItem(key: 'show', label: 'Öffnen'),
        MenuItem(key: 'panic', label: 'PanicStop'),
        MenuItem.separator(),
        MenuItem(key: 'quit', label: 'Beenden'),
      ]));
    } catch (_) {
      // Tray went away (explorer restart etc.): Phase 2 re-registers on
      // tray events; a failed refresh must never crash the shell.
    }
  }

  @override
  void onTrayIconMouseDown() {
    unawaited(_showWindow());
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'show':
        unawaited(_showWindow());
      case 'camera_stop':
        unawaited(_stopCameraFromTray());
      case 'panic':
        unawaited(_panic());
      case 'quit':
        unawaited(_quit());
    }
  }

  /// Tray shortcut: stop Lane A immediately (the camera goes dark
  /// without opening the app) and reflect the new state in the tray.
  Future<void> _stopCameraFromTray() async {
    try {
      final state = await _supervisor?.client?.stopLaneA();
      if (state != null) _cameraOn = state.cameraOn;
    } catch (_) {
      // Daemon unreachable — the panic item remains the hard stop.
    }
    await _refreshTrayStatus();
  }

  Future<void> _showWindow() async {
    await windowManager.show();
    await windowManager.focus();
  }

  /// Tray PanicStop = the app-wide panic sweep (which already includes
  /// the daemon via [AppServices.panicStopAll]) — one semantics, no
  /// second stop path.
  Future<void> _panic() async {
    await services.panicStopAll();
    await _refreshTrayStatus();
  }

  /// Real exit: clean daemon shutdown first (supervisor asks the
  /// daemon over its API, waits, force-kills only as the last step),
  /// then destroy the window despite prevent-close.
  Future<void> _quit() async {
    _cameraRefreshTimer?.cancel();
    await _supervisor?.stop();
    await _stateSubscription?.cancel();
    trayManager.removeListener(this);
    windowManager.removeListener(this);
    await windowManager.destroy();
  }

  // -- hotkey -----------------------------------------------------------------

  Future<void> _initHotkey() async {
    try {
      await hotKeyManager.unregisterAll();
      await hotKeyManager.register(
        phase1HotKey,
        keyDownHandler: (_) {
          unawaited(_showWindow());
          unawaited(_refreshTrayStatus());
        },
      );
    } catch (error) {
      // Hotkey already taken by another app: report honestly, the app
      // keeps working without it.
      statusNote = 'Globaler Hotkey nicht registriert: $error';
    }
  }
}

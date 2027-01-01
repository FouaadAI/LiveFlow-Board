/// Process spawning/killing for the desktop daemon, behind an
/// abstraction so the supervisor's lifecycle logic is testable with
/// fakes. The production implementation uses `dart:io` and is only ever
/// exercised on Windows desktop (dev mode, decision D1); the class is
/// platform-neutral Dart apart from the two OS commands it shells to
/// (`tasklist`/`taskkill` on Windows, `kill` on POSIX).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'daemon_client.dart';

/// The parsed `daemon.json` discovery file the daemon writes after it
/// bound its ephemeral port. It never contains the session token.
class DaemonRuntimeInfo {
  const DaemonRuntimeInfo({
    required this.pid,
    required this.port,
    required this.startedAt,
    required this.startedEpoch,
    required this.protocol,
    required this.version,
  });

  factory DaemonRuntimeInfo.fromJson(Map<String, dynamic> json) {
    return DaemonRuntimeInfo(
      pid: (json['pid'] as num).toInt(),
      port: (json['port'] as num).toInt(),
      startedAt: '${json['started_at']}',
      startedEpoch: (json['started_epoch'] as num).toDouble(),
      protocol: (json['protocol'] as num).toInt(),
      version: '${json['version']}',
    );
  }

  final int pid;
  final int port;
  final String startedAt;
  final double startedEpoch;
  final int protocol;
  final String version;

  Uri get baseUri => Uri(scheme: 'http', host: '127.0.0.1', port: port);
}

/// How the daemon process is launched. Dev mode (D1) runs the repo's
/// `desktop_daemon/` with the system Python; a PyInstaller package
/// later only replaces this config, never the supervisor.
class DaemonLaunchConfig {
  const DaemonLaunchConfig({
    required this.executable,
    required this.arguments,
    this.workingDirectory,
    this.environment = const <String, String>{},
  });

  /// Dev-mode launch of the in-repo daemon sources.
  factory DaemonLaunchConfig.devMode({
    required String daemonDir,
    String pythonExecutable = 'python',
  }) {
    final src = daemonDir.replaceAll('\\', '/');
    return DaemonLaunchConfig(
      executable: pythonExecutable,
      arguments: const ['-m', 'liveflow_daemon'],
      workingDirectory: daemonDir,
      environment: <String, String>{'PYTHONPATH': '$src/src'},
    );
  }

  final String executable;
  final List<String> arguments;
  final String? workingDirectory;
  final Map<String, String> environment;
}

abstract class DaemonProcessHandle {
  int get pid;

  /// Combined stdout/stderr lines (the daemon's ready line + logs).
  Stream<String> get output;

  Future<int> get exitCode;

  /// Ask this one process to end (last resort is the launcher's
  /// [DaemonProcessLauncher.killProcessTree]).
  void kill();
}

abstract class DaemonProcessLauncher {
  Future<DaemonProcessHandle> spawn(
    DaemonLaunchConfig config, {
    required Map<String, String> environment,
  });

  Future<bool> isProcessAlive(int pid);

  /// Force-end a process and its children (Windows: `taskkill /T /F`).
  Future<void> killProcessTree(int pid);
}

class _IoProcessHandle implements DaemonProcessHandle {
  _IoProcessHandle(this._process) {
    _output = StreamController<String>.broadcast();
    _process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_output.add, onError: _output.addError);
    _process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_output.add, onError: _output.addError);
  }

  final Process _process;
  late final StreamController<String> _output;

  @override
  int get pid => _process.pid;

  @override
  Stream<String> get output => _output.stream;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  void kill() => _process.kill(ProcessSignal.sigkill);
}

class IoDaemonProcessLauncher implements DaemonProcessLauncher {
  const IoDaemonProcessLauncher();

  @override
  Future<DaemonProcessHandle> spawn(
    DaemonLaunchConfig config, {
    required Map<String, String> environment,
  }) async {
    final process = await Process.start(
      config.executable,
      config.arguments,
      workingDirectory: config.workingDirectory,
      environment: environment,
      includeParentEnvironment: true,
    );
    return _IoProcessHandle(process);
  }

  @override
  Future<bool> isProcessAlive(int pid) async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run(
          'tasklist',
          ['/FI', 'PID eq $pid', '/NH'],
        );
        return '${result.stdout}'.contains('$pid');
      }
      final result = await Process.run('kill', ['-0', '$pid']);
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> killProcessTree(int pid) async {
    try {
      if (Platform.isWindows) {
        await Process.run('taskkill', ['/PID', '$pid', '/T', '/F']);
      } else {
        Process.killPid(pid, ProcessSignal.sigkill);
      }
    } catch (_) {
      // Best effort: the supervisor verifies via isProcessAlive and the
      // exit future, and reports honestly if the process survives.
    }
  }
}

/// Builds a client for a probe: used by the supervisor's orphan check,
/// where the token is deliberately wrong (a live daemon must answer
/// with its structured 401, proving it is a LiveFlow daemon and not a
/// random process that reused the port).
DaemonClient probeClient(Uri baseUri) => HttpDaemonClient(
      baseUri: baseUri,
      token: 'orphan-probe-not-a-real-token-00000000000000000000',
    );

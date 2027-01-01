import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'app.dart';
import 'core/services/app_services.dart';
import 'features/desktop/desktop_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final documents = await getApplicationDocumentsDirectory();
    final dataRoot = p.join(documents.path, 'liveflow');
    final isWindows = Platform.isWindows;
    if (isWindows) {
      // Windows has no platform sqflite plugin: the databases run
      // through the FFI factory (desktop expansion, Phase 1). Android
      // keeps its platform path untouched.
      sqfliteFfiInit();
    }
    final services = await AppServices.bootstrap(
      dataRoot: dataRoot,
      dbFactory: isWindows ? databaseFactoryFfi : null,
    );
    if (isWindows) {
      // Tray, close-to-tray, the global hotkey and the daemon
      // supervisor live in the desktop shell; it never throws for
      // plugin failures, so the app starts regardless.
      await DesktopShell.initialize(services: services, dataRoot: dataRoot);
    }
    runApp(LiveFlowApp(services: services));
  } catch (error, stack) {
    runApp(_BootstrapErrorApp(error: error, stack: stack));
  }
}

class _BootstrapErrorApp extends StatelessWidget {
  const _BootstrapErrorApp({required this.error, required this.stack});

  final Object error;
  final StackTrace stack;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.error_outline, size: 48),
                const SizedBox(height: 12),
                const Text(
                  'LiveFlow could not start.',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text('$error'),
                const SizedBox(height: 12),
                Expanded(
                  child: SingleChildScrollView(
                    child: Text('$stack', style: const TextStyle(fontSize: 11)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

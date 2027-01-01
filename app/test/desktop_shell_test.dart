import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:liveflow/features/desktop/desktop_shell.dart';

/// The desktop shell itself is Windows-only and plugin-backed, so its
/// runtime behaviour is verified on the laptop (Phase 1 report). What
/// is testable everywhere — the Phase 1 hotkey contract — is pinned
/// here so a later phase cannot silently change the registration.
void main() {
  test('phase 1 hotkey is Ctrl+Alt+L with system scope', () {
    final hotKey = DesktopShell.phase1HotKey;
    expect(hotKey.key, PhysicalKeyboardKey.keyL);
    expect(
      hotKey.modifiers,
      unorderedEquals([HotKeyModifier.control, HotKeyModifier.alt]),
    );
    expect(hotKey.scope, HotKeyScope.system);
  });
}

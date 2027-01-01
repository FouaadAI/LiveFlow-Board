import 'dart:convert';
import 'dart:io';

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

  group('tray icon asset', () {
    // The icon ships base64-encoded (see desktop_shell.dart): the pin
    // below proves the encoded asset really is the multi-size ICO and
    // that pubspec declares the text form — CI run #47 failed because
    // the binary asset was declared but absent from the checkout.
    test('the .b64 asset decodes to a 7-image ICO', () {
      final encoded =
          File('assets/desktop/tray_icon.ico.b64').readAsStringSync();
      final bytes = base64Decode(encoded.replaceAll(RegExp(r'\s'), ''));
      expect(bytes.length, greaterThan(6));
      expect(bytes.sublist(0, 4), [0, 0, 1, 0], reason: 'ICO magic');
      final imageCount = bytes[4] | (bytes[5] << 8);
      expect(imageCount, 7);
    });

    test('pubspec declares the text asset, not the binary', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('assets/desktop/tray_icon.ico.b64'));
      expect(pubspec, isNot(contains('- assets/desktop/tray_icon.ico\n')));
    });
  });
}

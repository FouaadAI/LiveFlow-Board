import 'package:flutter/material.dart';

/// The NEW LiveFlow desktop design language ("Aurora Glass") —
/// design directive by Fouaad (2027-01-02): the Windows desktop app
/// gets a genuinely modern design of its own, NOT a port of the
/// mobile look. Phase 3 introduces it where the phase touches UI
/// (the tool confirmation flow and the AI speaker's presence); later
/// phases grow the rest of the shell in this language.
///
/// The idea in one paragraph: deep slate-blue surfaces with a soft
/// aurora gradient (teal → violet) reserved for accents and the
/// speaker, generous radii (20 px cards), hairline borders instead
/// of shadows, and calm, readable type. Colour carries MEANING, not
/// decoration: teal = calm/ready, amber = attention/confirmation,
/// red = danger/stop. The confirmation card is amber by design — a
/// side effect waits for the user, and the design says so before a
/// single word is read.
abstract final class AuroraGlass {
  /// Outer backdrop gradient of a desktop surface.
  static const List<Color> backdropGradient = [
    Color(0xFF0B1220),
    Color(0xFF101A2E),
    Color(0xFF0D1526),
  ];

  /// Card surface (used over the backdrop gradient).
  static const Color surface = Color(0xFF16233C);
  static const Color surfaceRaised = Color(0xFF1C2C49);
  static const Color hairline = Color(0x2EFFFFFF);

  static const Color textPrimary = Color(0xFFF2F6FC);
  static const Color textSecondary = Color(0xFFA9BAD3);
  static const Color textMuted = Color(0xFF7186A3);

  /// The aurora accent gradient (speaker orb, highlights, primary
  /// actions): teal into violet.
  static const List<Color> auroraGradient = [
    Color(0xFF2DD4BF),
    Color(0xFF38BDF8),
    Color(0xFFA78BFA),
  ];

  static const Color accent = Color(0xFF2DD4BF);
  static const Color attention = Color(0xFFFBBF24);
  static const Color danger = Color(0xFFF87171);
  static const Color ok = Color(0xFF34D399);

  static const double cardRadius = 20;
  static const double chipRadius = 999;

  static BoxDecoration cardDecoration({Color? fill}) {
    return BoxDecoration(
      color: fill ?? surface,
      borderRadius: BorderRadius.circular(cardRadius),
      border: Border.all(color: hairline),
    );
  }

  /// A small pill that states a classification (risk level, state)
  /// in one word, coloured by meaning.
  static Widget badge(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(chipRadius),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
        ),
      ),
    );
  }

  /// Colour semantics for the daemon's tool risk levels.
  static Color riskColor(String riskLevel) {
    switch (riskLevel) {
      case 'side_effect_confirm':
        return attention;
      case 'blocked':
        return danger;
      case 'read_only':
      default:
        return ok;
    }
  }

  static String riskLabel(String riskLevel) {
    switch (riskLevel) {
      case 'side_effect_confirm':
        return 'BESTÄTIGUNG NÖTIG';
      case 'blocked':
        return 'BLOCKIERT';
      case 'read_only':
      default:
        return 'NUR LESEN';
    }
  }
}

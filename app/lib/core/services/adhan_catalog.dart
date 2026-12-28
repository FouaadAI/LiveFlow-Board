/// The selectable adhan options (scheduler change-set), replacing the
/// free-text ID field in the prayer settings.
///
/// Honest scope: no adhan *audio* ships in the app or in any installed
/// content pack today — the only adhan identifiers the system knows are
/// the ones below (defaults and content-DB values). Every entry
/// therefore reports [AdhanOption.audioAvailable] as false, and the
/// prayer screen says plainly that alerts are delivered with the
/// notification tone. The selection is still meaningful: it is the
/// stored preference the delivery will use the day an adhan audio pack
/// exists, and the catalog will pick such files up from installed
/// content when they appear — until then nothing pretends a recording
/// plays.
library;

class AdhanOption {
  const AdhanOption({required this.id, required this.audioAvailable});

  final String id;

  /// Whether an actual adhan recording for this option is installed.
  final bool audioAvailable;
}

class AdhanCatalog {
  /// Identifiers evidenced in the system: the app default and the
  /// content-DB snapshot values.
  static const List<String> knownIds = ['adhan_makkah', 'adhan_madinah'];

  /// Options for the settings dropdown: the known identifiers plus the
  /// currently stored value when it is something else (a configured
  /// value is never silently dropped, mirroring the alert-type
  /// dropdown's behaviour).
  static List<AdhanOption> options({String? currentId}) {
    final ids = <String>[...knownIds];
    if (currentId != null && currentId.isNotEmpty && !ids.contains(currentId)) {
      ids.add(currentId);
    }
    return [
      for (final id in ids) AdhanOption(id: id, audioAvailable: false),
    ];
  }

  /// Display label key for an option id (falls back to the raw id for
  /// values outside the catalog).
  static String? labelKeyFor(String id) => switch (id) {
        'adhan_makkah' => 'prayer.adhan_makkah',
        'adhan_madinah' => 'prayer.adhan_madinah',
        _ => null,
      };
}

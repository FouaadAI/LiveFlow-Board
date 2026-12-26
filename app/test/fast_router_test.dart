import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/runtime/fast_router.dart';

void main() {
  late FastRouter router;

  setUpAll(() {
    final raw = jsonDecode(File('assets/data/intents.json').readAsStringSync());
    router = FastRouter.fromJson(raw as Map<String, dynamic>);
  });

  test('loads the exported Python intent table', () {
    expect(router.intentCount, 38);
    expect(router.patternCount, 105);
    expect(router.minConfidence, 0.5);
  });

  test('routes German commands without any LLM', () {
    expect(router.route('Timer 5 Minuten').intent, 'timer_set');
    expect(router.route('Öffne Sure 2:255').intent, 'quran_open');
    expect(router.route('Gebetszeit Fajr').intent, 'prayer_times');
    expect(router.route('Schrift größer').intent, 'comfort_font');
    expect(router.route('Ton aus').intent, 'volume_mute');
    expect(router.route('lauter').intent, 'volume_up');
    expect(router.route('Kinder Modus Deutsch').intent, 'kids_open');
  });

  test('routes English commands', () {
    expect(router.route('Set a timer for 3 minutes').intent, 'timer_set');
    expect(router.route('open the quran surah 36').intent, 'quran_open');
    expect(router.route('prayer times for fajr').intent, 'prayer_times');
    expect(router.route('mute the sound').intent, 'volume_mute');
    expect(router.route('switch theme').intent, 'comfort_theme');
    expect(router.route('kids mode English').intent, 'kids_open');
  });

  test('routes Arabic commands with Unicode word boundaries', () {
    expect(router.route('مؤقت 5 دقائق').intent, 'timer_set');
    final quran = router.route('سورة البقرة آية 255');
    expect(quran.intent, 'quran_open');
    expect(quran.params['surah'], 2);
    expect(quran.params['ayah'], 255);
    expect(router.route('صلاة الفجر').intent, 'prayer_times');
  });

  test('extracts timer and sleep timer parameters', () {
    expect(router.route('Timer 5 Minuten').params['duration_sec'], 300);
    expect(router.route('Timer für 2 Stunden').params['duration_sec'], 7200);
    expect(router.route('timer 90 seconds').params['duration_sec'], 90);
    expect(router.route('Timer eine Stunde').params['duration_sec'], 3600);

    final sleep = router.route('Sleep timer 20 Minuten');
    expect(sleep.intent, 'sleep_timer');
    expect(sleep.params['minutes'], 20);
    expect(router.route('sleep timer thirty minutes').params['minutes'], 30);
  });

  test('extracts quran references by number, name and page', () {
    final numeric = router.route('Sure 2:255');
    expect(numeric.intent, 'quran_open');
    expect(numeric.params['surah'], 2);
    expect(numeric.params['ayah'], 255);

    expect(FastRouter.parseQuranRef('surah 36'), {'surah': 36});
    // Parity with core/fast_router.py: "verse" does not match the ayah marker
    // (only "vers"/"ayah"/"آية"), so the name fallback yields surah only.
    expect(FastRouter.parseQuranRef('al-kahf verse 10'), {'surah': 18});
    expect(FastRouter.parseQuranRef('al-kahf ayah 10'), {'surah': 18, 'ayah': 10});
    expect(FastRouter.parseQuranRef('سورة ياسين'), {'surah': 36});
    expect(router.route('open quran page 604').params['page'], 604);
  });

  test('extracts volume percent, strength and channel', () {
    final set = router.route('Lautstärke auf 50%');
    expect(set.intent, 'volume_set');
    expect(set.params['percent'], 50);

    final fine = router.route('ein bisschen lauter');
    expect(fine.intent, 'volume_up');
    expect(fine.params['strength'], 'fine');

    final strong = router.route('deutlich lauter');
    expect(strong.intent, 'volume_up');
    expect(strong.params['strength'], 'strong');

    expect(router.route('leiser').params['strength'], 'coarse');
    expect(router.route('Lautstärke für den Wecker auf 40%').params['channel'], 'alarm_prayer');
    expect(FastRouter.parseVolumeStrength('a bit louder'), 'fine');
    expect(FastRouter.parseVolumeStrength('much louder'), 'strong');
  });

  test('extracts list items with amount and unit', () {
    final de = router.route('Schreibe 2 kg Mehl auf die Einkaufsliste');
    expect(de.intent, 'lists_add');
    expect(de.params['title'], 'Mehl');
    expect(de.params['amount'], 2.0);
    expect(de.params['unit'], 'kg');

    final en = router.route('add 3 kg flour to the shopping list');
    expect(en.intent, 'lists_add');
    expect(en.params['title'], 'flour');
    expect(en.params['amount'], 3.0);
    expect(en.params['unit'], 'kg');

    final simple = router.route('Schreibe Milch auf die Einkaufsliste');
    expect(simple.intent, 'lists_add');
    expect(simple.params['title'], 'Milch');
    expect(simple.params['amount'], isNull);

    // Parity with core/fast_router.py: "notier" triggers the intent pattern
    // but is not a list-item trigger, so no params are extracted.
    final notier = router.route('notier Milch auf die Einkaufsliste');
    expect(notier.intent, 'lists_add');
    expect(notier.params, isEmpty);
  });

  test('extracts recipe servings and sanitized query', () {
    final decision = router.route('Rezept für 4 Personen Pasta');
    expect(decision.intent, 'recipes_search');
    expect(decision.params['servings'], 4);
    expect(decision.params['query'], contains('Pasta'));

    final en = router.route('recipe for 2 people soup');
    expect(en.intent, 'recipes_search');
    expect(en.params['servings'], 2);
  });

  test('extracts prayer name, font direction and kids language', () {
    expect(router.route('Gebetszeit Fajr').params['prayer'], 'fajr');
    expect(router.route('prayer time maghrib').params['prayer'], 'maghrib');
    expect(router.route('Schrift größer').params['direction'], 'up');
    expect(router.route('font smaller').params['direction'], 'down');
    // Language names ("Deutsch") are not mapped to codes (parity with Python).
    expect(router.route('Kinder Modus Deutsch').params['lang_code'], isNull);
    expect(router.route('Kinder Modus de').params['lang_code'], 'de');
    expect(router.route('kids mode arabic ar').params['lang_code'], 'ar');
  });

  test('returns unknown for small talk so the caller can escalate to LLM', () {
    final decision = router.route('Wie ist das Wetter morgen?');
    expect(decision.intent, 'unknown');
    expect(decision.confidence, lessThan(0.5));
    expect(decision.params, isEmpty);
    expect(decision.isUnknown, isTrue);
  });

  test('accent folding normalizes Latin diacritics only', () {
    expect(foldAccents('für'), 'fur');
    expect(foldAccents('Café'), 'Cafe');
    expect(foldAccents('سورة'), 'سورة');
  });

  test('confidence is rounded to 3 decimals and latency is measured', () {
    final decision = router.route('Timer 5 Minuten');
    // Two timer patterns match -> weight 0.85 + 0.05 bonus (same as Python).
    expect(decision.confidence, 0.9);
    expect(decision.latencyMs, greaterThanOrEqualTo(0));
  });
}

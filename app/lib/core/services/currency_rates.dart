/// Optional exchange-rate refresh for the calculator (Phase 4).
///
/// The calculator's factors are user data (see [CurrencyRates]).
/// Phase 4 adds an explicitly user-triggered refresh: ONE tap fetches
/// the European Central Bank's daily reference file
/// (`eurofxref-daily.xml`, keyless, published for reuse) and stores
/// the values as the user's factors, stamped with the fetch date and
/// source 'ecb'. Nothing is fetched in the background or at startup,
/// a failed refresh changes nothing, and the UI keeps saying
/// "reference rates — not live rates": the ECB file is a once-a-day
/// reference, not a trading feed. This is the currency case of the
/// internet uses Fouaad's Phase-4 work order explicitly allows
/// (optionally cached rates WITH a timestamp, manual fallback).
library;

import 'package:http/http.dart' as http;

import 'quick_notes_calc.dart';

/// Port for the reference-rate fetch (fakeable in tests).
abstract class ExchangeRatePort {
  /// Units per 1 EUR for all of [CurrencyRates.currencies], or null
  /// when the fetch or the parse failed (offline, provider error,
  /// incomplete file). EUR is always 1.0 (the pivot).
  Future<Map<String, double>?> fetchPerEur();
}

/// Parses the ECB daily reference XML: rows look like
/// `<Cube currency='USD' rate='1.0834'/>` inside a dated Cube. Pure
/// and defensive: any missing or non-positive rate for one of the
/// app's currencies makes the whole parse fail (null) — a partial
/// refresh would silently mix two days' rates.
Map<String, double>? parseEcbDailyXml(String xml) {
  final pattern = RegExp(r"""currency=['"]([A-Z]{3})['"]\s+rate=['"]([0-9.]+)['"]""");
  final found = <String, double>{};
  for (final match in pattern.allMatches(xml)) {
    final code = match.group(1)!;
    final value = double.tryParse(match.group(2)!);
    if (value != null && value > 0) found[code] = value;
  }
  final result = <String, double>{'EUR': 1.0};
  for (final code in CurrencyRates.currencies) {
    if (code == 'EUR') continue;
    final value = found[code];
    if (value == null) return null;
    result[code] = value;
  }
  return result;
}

/// ECB implementation (keyless GET of the daily reference file).
class EcbExchangeRatePort implements ExchangeRatePort {
  EcbExchangeRatePort({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;

  static final Uri endpoint = Uri.parse(
    'https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml',
  );

  @override
  Future<Map<String, double>?> fetchPerEur() async {
    try {
      final response = await _client
          .get(endpoint)
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return null;
      return parseEcbDailyXml(response.body);
    } catch (_) {
      return null;
    }
  }
}

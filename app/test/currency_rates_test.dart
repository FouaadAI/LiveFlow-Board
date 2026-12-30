import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/currency_rates.dart';
import 'package:liveflow/core/services/quick_notes_calc.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase 4 currency refresh: the ECB daily-reference parse (complete
/// or nothing), the port's failure shapes, and the source stamping of
/// saved factors (seed / manual / ecb) through the real KV store.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;

  const ecbXml = '''
<?xml version="1.0" encoding="UTF-8"?>
<gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
  <Cube>
    <Cube time='2026-12-29'>
      <Cube currency='USD' rate='1.0834'/>
      <Cube currency='GBP' rate='0.8412'/>
      <Cube currency='CHF' rate='0.9345'/>
      <Cube currency='TRY' rate='47.21'/>
      <Cube currency='AED' rate='3.9789'/>
      <Cube currency='SAR' rate='4.0628'/>
      <Cube currency='EGP' rate='52.94'/>
      <Cube currency='JPY' rate='169.12'/>
      <Cube currency='CNY' rate='7.8123'/>
      <Cube currency='SEK' rate='11.204'/>
    </Cube>
  </Cube>
</gesmes:Envelope>
''';

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_fx_');
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('parseEcbDailyXml extracts all ten currencies, EUR pivot 1.0', () {
    final rates = parseEcbDailyXml(ecbXml);
    expect(rates, isNotNull);
    expect(rates!.keys.toSet(), CurrencyRates.currencies.toSet());
    expect(rates['EUR'], 1.0);
    expect(rates['USD'], 1.0834);
    expect(rates['JPY'], 169.12);
  });

  test('parseEcbDailyXml fails whole on a missing currency (no mixed '
      'days)', () {
    final incomplete = ecbXml.replaceAll(
      "<Cube currency='EGP' rate='52.94'/>",
      '',
    );
    expect(parseEcbDailyXml(incomplete), isNull);
    expect(parseEcbDailyXml('not xml at all'), isNull);
    expect(parseEcbDailyXml(''), isNull);
  });

  test('EcbExchangeRatePort maps HTTP errors to null', () async {
    final port = EcbExchangeRatePort(
      client: MockClient((request) async {
        expect(request.url.host, 'www.ecb.europa.eu');
        return http.Response(ecbXml, 200);
      }),
    );
    expect((await port.fetchPerEur())?['CHF'], 0.9345);
    final failing = EcbExchangeRatePort(
      client: MockClient((_) async => http.Response('down', 503)),
    );
    expect(await failing.fetchPerEur(), isNull);
  });

  test('source stamping: seed default, manual save, ecb save, legacy '
      'documents read as manual', () async {
    final db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    final service = QuickNotesCalcService(db);
    expect(CurrencyRates.seed.source, 'seed');
    expect((await service.loadRates()).source, 'seed');

    final manual = await service.saveRates({'USD': 1.10});
    expect(manual.source, 'manual');
    expect((await service.loadRates()).source, 'manual');

    final ecb = await service.saveRates(
      parseEcbDailyXml(ecbXml)!,
      source: 'ecb',
    );
    expect(ecb.source, 'ecb');
    final reloaded = await service.loadRates();
    expect(reloaded.source, 'ecb');
    expect(reloaded.rateFor('USD'), 1.0834);
    expect(reloaded.isSeed, isFalse);

    // A pre-source document (rates + updated_at only) reads as manual.
    final legacy = CurrencyRates.fromJson(
      '{"rates": {"USD": 1.2}, "updated_at": "2026-01-01T00:00:00Z"}',
    );
    expect(legacy.source, 'manual');
    expect(legacy.rateFor('USD'), 1.2);
    await db.close();
  });
}

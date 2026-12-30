import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/services/city_directory.dart';

/// Phase 4: the offline GeoNames city directory — fold parity with
/// the Python generator, prefix-before-substring ranking, population
/// order, and the real bundled asset's integrity.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  CityDirectory fixture() => CityDirectory.fromJson({
        'countries': {'DE': 'Germany', 'SY': 'Syria', 'US': 'United States'},
        'cities': [
          ['Berlin', 'DE', 52.5244, 13.4105, 3426354, 'berlin'],
          ['Bernau', 'DE', 52.6798, 13.5903, 36468, 'bernau'],
          ['New Berlin', 'US', 42.9764, -88.1084, 40000, 'new berlin'],
          ['Damascus', 'SY', 33.5102, 36.2913, 1569394, 'damascus'],
          ['München', 'DE', 48.1372, 11.5755, 1471508, 'munchen'],
        ],
      });

  test('fold strips diacritics and special letters like the generator', () {
    expect(foldCityQuery('München'), 'munchen');
    expect(foldCityQuery('  BERLIN '), 'berlin');
    expect(foldCityQuery('Straßfurt'), 'strassfurt');
    expect(foldCityQuery('Łódź'), 'lodz');
    expect(foldCityQuery(''), '');
  });

  test('prefix matches rank before substring matches, population order '
      'inside a group', () {
    final dir = fixture();
    final berlin = dir.search('berlin');
    expect(
      berlin.map((c) => c.name),
      ['Berlin', 'New Berlin'], // prefix hit first, then the substring hit
    );
    final ber = dir.search('ber');
    expect(ber.first.name, 'Berlin'); // larger prefix hit first
    expect(ber.map((c) => c.name), contains('Bernau'));
  });

  test('diacritic-free queries find diacritic names via the folded key', () {
    final dir = fixture();
    expect(dir.search('munchen').single.name, 'München');
    expect(dir.search('münchen').single.name, 'München');
  });

  test('labels carry the country name; blank queries find nothing', () {
    final dir = fixture();
    expect(dir.search('damascus').single.label, 'Damascus, Syria');
    expect(dir.search(''), isEmpty);
    expect(dir.search('   '), isEmpty);
    expect(dir.search('zzzz'), isEmpty);
    expect(dir.search('berlin', limit: 1), hasLength(1));
  });

  test('the bundled asset parses and holds the full excerpt', () async {
    final dir = await CityDirectory.load();
    expect(dir.length, greaterThan(30000));
    final berlin = dir.search('Berlin');
    expect(berlin.first.name, 'Berlin');
    expect(berlin.first.countryCode, 'DE');
    expect(berlin.first.latitude, closeTo(52.5244, 0.01));
    expect(dir.countries['SY'], 'Syria');
  });
}

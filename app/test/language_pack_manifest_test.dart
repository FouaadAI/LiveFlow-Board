import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/download/pack_manifest.dart';

Map<String, dynamic> _packJson({
  String id = 'pack.test',
  String? lang,
  String? contentArea,
  List<String> requires = const [],
}) {
  return {
    'id': id,
    'type': 'database',
    'channel': 'databases',
    'version': '1.0.0',
    'title': 'Test pack',
    'description': 'test',
    'size_bytes': 1024,
    'min_free_storage_mb': 1,
    'min_free_ram_mb': 0,
    'changelog': 'test',
    'bundled': false,
    'requires': requires,
    'archives': <Map<String, dynamic>>[],
    'files': <Map<String, dynamic>>[],
    'lang': ?lang,
    'content_area': ?contentArea,
  };
}

void main() {
  group('language pack manifest fields', () {
    test('a valid language pack parses and round-trips', () {
      final pack = Pack.fromJson(
          _packJson(id: 'quran.fa', lang: 'fa', contentArea: 'quran'));
      expect(pack.isLanguagePack, isTrue);
      expect(pack.lang, 'fa');
      expect(pack.contentArea, 'quran');
      final json = pack.toJson();
      expect(json['lang'], 'fa');
      expect(json['content_area'], 'quran');
      final reparsed = Pack.fromJson(json);
      expect(reparsed.id, 'quran.fa');
      expect(reparsed.isLanguagePack, isTrue);
    });

    test('regional language codes are accepted (en-gb)', () {
      final pack = Pack.fromJson(
          _packJson(id: 'kids.en-gb', lang: 'en-gb', contentArea: 'kids'));
      expect(pack.lang, 'en-gb');
    });

    test('a plain pack without lang/content_area stays valid and omits them',
        () {
      final pack = Pack.fromJson(_packJson());
      expect(pack.isLanguagePack, isFalse);
      expect(pack.toJson().containsKey('lang'), isFalse);
      expect(pack.toJson().containsKey('content_area'), isFalse);
    });

    test('id must equal <content_area>.<lang>', () {
      expect(
        () => Pack.fromJson(
            _packJson(id: 'quran.xx', lang: 'fa', contentArea: 'quran')),
        throwsA(isA<PackManifestException>()),
      );
      expect(
        () => Pack.fromJson(
            _packJson(id: 'recipes.fa', lang: 'fa', contentArea: 'quran')),
        throwsA(isA<PackManifestException>()),
      );
    });

    test('lang without content_area is rejected', () {
      expect(
        () => Pack.fromJson(_packJson(id: 'pack.test', lang: 'fa')),
        throwsA(isA<PackManifestException>()),
      );
    });

    test('content_area without a valid lang is rejected', () {
      expect(
        () => Pack.fromJson(_packJson(id: 'quran.fa', contentArea: 'quran')),
        throwsA(isA<PackManifestException>()),
      );
      expect(
        () => Pack.fromJson(
            _packJson(id: 'quran.xx', lang: 'xx', contentArea: 'quran')),
        throwsA(isA<PackManifestException>()),
      );
    });

    test('unknown content_area is rejected', () {
      expect(
        () => Pack.fromJson(
            _packJson(id: 'music.fa', lang: 'fa', contentArea: 'music')),
        throwsA(isA<PackManifestException>()),
      );
    });

    test('all four content areas are accepted', () {
      for (final area in ['recipes', 'quran', 'adhkar', 'kids']) {
        final pack = Pack.fromJson(
            _packJson(id: '$area.de', lang: 'de', contentArea: area));
        expect(pack.contentArea, area);
      }
    });
  });
}

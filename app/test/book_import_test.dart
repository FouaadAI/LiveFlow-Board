import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/services/book_import.dart';

/// Change-set 7: book file import (TXT/MD/EPUB). The EPUB fixture is a
/// real, minimal EPUB 2 built in-memory: container.xml → OPF with
/// Dublin Core metadata, a 2-chapter spine, a stylesheet and a script
/// (both must not leak into the text), HTML entities in the body.
List<int> _buildEpubFixture() {
  final archive = Archive();
  void add(String name, String content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('mimetype', 'application/epub+zip');
  add('META-INF/container.xml', '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''');
  add('OEBPS/content.opf', '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Testbuch der Anden</dc:title>
    <dc:creator>Ada Autorin</dc:creator>
    <dc:language>de</dc:language>
    <dc:identifier id="bookid">urn:uuid:test</dc:identifier>
  </metadata>
  <manifest>
    <item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="Text/ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="css" href="Styles/style.css" media-type="text/css"/>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>''');
  add('OEBPS/Styles/style.css', 'body { color: red; }');
  add('OEBPS/Text/ch1.xhtml', '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Erstes Kapitel</title><style>p { margin: 0; }</style></head>
<body>
<h1>Kapitel Eins</h1>
<p>Tom &amp; Jerry &#8211; ein Test.</p>
<p>M&uuml;ller sagt: &bdquo;Hallo&nbsp;Welt!&ldquo;</p>
<script>var geheim = "nicht vorlesen";</script>
</body>
</html>''');
  add('OEBPS/Text/ch2.xhtml', '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Zweites Kapitel</title></head>
<body>
<h2>Zweiter Teil</h2>
<p>Noch ein Satz. Und noch einer!</p>
</body>
</html>''');
  return ZipEncoder().encode(archive);
}

void main() {
  group('EPUB', () {
    test('extracts metadata and both spine chapters as clean text', () {
      final book = BookImport.parse('testbuch.epub', _buildEpubFixture());
      expect(book.format, 'epub');
      expect(book.title, 'Testbuch der Anden');
      expect(book.author, 'Ada Autorin');
      expect(book.langCode, 'de');
      expect(book.chapters, hasLength(2));

      expect(book.chapters[0].title, 'Kapitel Eins');
      expect(book.chapters[0].text, contains('Tom & Jerry – ein Test.'));
      expect(book.chapters[0].text, contains('Müller sagt: „Hallo Welt!“'));
      expect(book.chapters[0].text, isNot(contains('nicht vorlesen')));
      expect(book.chapters[0].text, isNot(contains('color: red')));
      expect(book.chapters[0].text, isNot(contains('<')));

      expect(book.chapters[1].title, 'Zweiter Teil');
      expect(book.chapters[1].text, contains('Noch ein Satz. Und noch einer!'));
    });

    test('rejects non-EPUB bytes and textless EPUBs', () {
      expect(
        () => BookImport.parse('kaputt.epub', utf8.encode('kein zip')),
        throwsFormatException,
      );
      final empty = Archive();
      final container = utf8.encode('''<?xml version="1.0"?>
<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="content.opf"/></rootfiles>
</container>''');
      empty.addFile(ArchiveFile('META-INF/container.xml', container.length, container));
      final opf = utf8.encode('''<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:title>Leer</dc:title></metadata><manifest></manifest><spine></spine></package>''');
      empty.addFile(ArchiveFile('content.opf', opf.length, opf));
      expect(
        () => BookImport.parse('leer.epub', ZipEncoder().encode(empty)),
        throwsFormatException,
      );
    });
  });

  group('TXT / MD', () {
    test('txt: BOM stripped, file name becomes the title', () {
      final bytes = utf8.encode('\uFEFFErster Satz. Zweiter Satz!');
      final book = BookImport.parse('notizen.txt', bytes);
      expect(book.format, 'txt');
      expect(book.title, 'notizen');
      expect(book.chapters.single.text, 'Erster Satz. Zweiter Satz!');
    });

    test('md: ATX heading markers are dropped, text stays', () {
      final book = BookImport.parse(
        'kapitel.md',
        utf8.encode('# Die Reise\n\nSie ging los. Dann kam der Regen.'),
      );
      expect(book.format, 'md');
      expect(book.chapters.single.text, startsWith('Die Reise'));
      expect(book.chapters.single.text, isNot(contains('#')));
    });

    test('empty text and pdf are rejected honestly', () {
      expect(
        () => BookImport.parse('leer.txt', utf8.encode('   \n ')),
        throwsFormatException,
      );
      expect(
        () => BookImport.parse('buch.pdf', utf8.encode('%PDF-1.4 fake')),
        throwsFormatException,
      );
      expect(BookImport.supportedExtensions, ['txt', 'epub', 'md']);
    });
  });

  group('entities', () {
    test('numeric and named entities decode; unknown ones survive', () {
      expect(BookImport.decodeEntities('&#65;&#x42; &amp; &uuml; &foo;'),
          'AB & ü &foo;');
    });
  });
}

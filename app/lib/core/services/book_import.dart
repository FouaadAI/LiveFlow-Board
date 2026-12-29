/// File import for the reader (change-set 7): turns a picked TXT, MD or
/// EPUB file into chapters of plain text that [ReaderService] stores
/// through its normal addBook/importSentences path — so imported books
/// behave exactly like pasted-text books (persisted position, read
/// aloud, clips).
///
/// EPUB structure (container.xml → OPF metadata/manifest/spine) is read
/// with a real XML parser (`package:xml`); the chapter XHTML bodies go
/// through the app's own XHTML-to-text converter below, because real
/// EPUB bodies are routinely not well-formed XML (HTML entities,
/// unclosed tags) and a strict parser would reject readable books.
///
/// PDF is deliberately NOT supported: the only offline-capable PDF text
/// extractor that fits this project is the commercial
/// `syncfusion_flutter_pdf` (proven in the owner's other app), and
/// adopting it is a licensing decision for the project owner — see
/// `docs/licenses_and_sources.md`. Until that decision exists,
/// `ReaderService.bookFormats` honestly lists only txt/epub/md.
library;

import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// One imported chapter: its title (from the document's own heading, may
/// be empty) and its plain text. Only the chapter split is persisted by
/// the reader (its tables have no chapter-title column).
class ImportedChapter {
  const ImportedChapter({required this.title, required this.text});

  final String title;
  final String text;
}

/// A parsed book file, ready for `ReaderService.importBook`.
class ImportedBookData {
  const ImportedBookData({
    required this.title,
    required this.format,
    required this.chapters,
    this.author,
    this.langCode,
  });

  final String title;
  final String? author;
  final String? langCode;

  /// 'txt', 'md' or 'epub'.
  final String format;
  final List<ImportedChapter> chapters;
}

/// Parses book files into [ImportedBookData]. All methods throw
/// [FormatException] with a readable message when the file cannot be
/// imported — never a half-filled book.
class BookImport {
  BookImport._();

  static const List<String> supportedExtensions = ['txt', 'epub', 'md'];

  static String extensionOf(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot < 0 || dot == fileName.length - 1) return '';
    return fileName.substring(dot + 1).toLowerCase();
  }

  static String _baseName(String fileName) {
    var name = fileName.replaceAll('\\', '/');
    name = name.substring(name.lastIndexOf('/') + 1);
    final dot = name.lastIndexOf('.');
    if (dot > 0) name = name.substring(0, dot);
    return name.trim();
  }

  /// Dispatches on the file extension of [fileName].
  static ImportedBookData parse(String fileName, List<int> bytes) {
    switch (extensionOf(fileName)) {
      case 'txt':
        return _fromText(fileName, _decodeText(bytes), 'txt');
      case 'md':
        return _fromText(fileName, _markdownToText(_decodeText(bytes)), 'md');
      case 'epub':
        return _fromEpub(fileName, bytes);
      default:
        throw FormatException(
          'Unsupported file type ".${extensionOf(fileName)}" '
          '(supported: ${supportedExtensions.join(', ')})',
        );
    }
  }

  static String _decodeText(List<int> bytes) {
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    return text;
  }

  static ImportedBookData _fromText(
    String fileName,
    String text,
    String format,
  ) {
    final cleaned = _normalizeText(text);
    if (cleaned.isEmpty) {
      throw const FormatException('The file contains no readable text.');
    }
    final title = _baseName(fileName);
    return ImportedBookData(
      title: title.isEmpty ? 'Book' : title,
      format: format,
      chapters: [ImportedChapter(title: title, text: cleaned)],
    );
  }

  /// Minimal, deterministic Markdown cleanup: ATX heading markers are
  /// dropped (the heading text stays as its own line). Everything else
  /// is read as written — no further interpretation is invented.
  static String _markdownToText(String markdown) {
    final heading = RegExp(r'^\s{0,3}#{1,6}\s+', multiLine: true);
    return markdown.replaceAll(heading, '');
  }

  // --- EPUB ------------------------------------------------------------

  static ImportedBookData _fromEpub(String fileName, List<int> bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('The file is not a readable EPUB (ZIP).');
    }
    final files = <String, List<int>>{};
    for (final entry in archive) {
      if (!entry.isFile) continue;
      final data = entry.readBytes();
      if (data == null) continue;
      files[_normalizePath(entry.name)] = data;
    }

    final containerBytes = files['META-INF/container.xml'];
    if (containerBytes == null) {
      throw const FormatException('EPUB without META-INF/container.xml.');
    }
    final container = XmlDocument.parse(_decodeText(containerBytes));
    String? opfPath;
    for (final element in _byLocalName(container, 'rootfile')) {
      opfPath = element.getAttribute('full-path');
      if (opfPath != null && opfPath.isNotEmpty) break;
    }
    if (opfPath == null) {
      throw const FormatException('EPUB container names no package file.');
    }
    opfPath = _normalizePath(Uri.decodeFull(opfPath));
    final opfBytes = files[opfPath];
    if (opfBytes == null) {
      throw FormatException('EPUB package file "$opfPath" is missing.');
    }
    final opf = XmlDocument.parse(_decodeText(opfBytes));
    final opfDir = opfPath.contains('/')
        ? opfPath.substring(0, opfPath.lastIndexOf('/') + 1)
        : '';

    String? metadata(String localName) {
      for (final element in _byLocalName(opf, localName)) {
        final text = element.innerText.trim();
        if (text.isNotEmpty) return text;
      }
      return null;
    }

    final manifest = <String, ({String href, String mediaType})>{};
    for (final element in _byLocalName(opf, 'item')) {
      final id = element.getAttribute('id');
      final href = element.getAttribute('href');
      if (id == null || href == null) continue;
      manifest[id] = (
        href: href,
        mediaType: element.getAttribute('media-type') ?? '',
      );
    }
    final spineIds = <String>[];
    for (final element in _byLocalName(opf, 'itemref')) {
      if (element.getAttribute('linear') == 'no') continue;
      final idref = element.getAttribute('idref');
      if (idref != null) spineIds.add(idref);
    }

    final chapters = <ImportedChapter>[];
    for (final id in spineIds) {
      final item = manifest[id];
      if (item == null) continue;
      if (item.mediaType != 'application/xhtml+xml' &&
          item.mediaType != 'application/xml' &&
          !item.href.toLowerCase().endsWith('.xhtml') &&
          !item.href.toLowerCase().endsWith('.html') &&
          !item.href.toLowerCase().endsWith('.htm')) {
        continue;
      }
      final path = _normalizePath('$opfDir${Uri.decodeFull(item.href)}');
      final chapterBytes = files[path];
      if (chapterBytes == null) continue;
      final chapter = xhtmlToChapter(_decodeText(chapterBytes));
      if (chapter.text.isEmpty) continue;
      chapters.add(chapter);
    }
    if (chapters.isEmpty) {
      throw const FormatException('The EPUB contains no readable text.');
    }

    final fallbackTitle = _baseName(fileName);
    return ImportedBookData(
      title: metadata('title') ?? (fallbackTitle.isEmpty ? 'Book' : fallbackTitle),
      author: metadata('creator'),
      langCode: metadata('language')?.toLowerCase(),
      format: 'epub',
      chapters: chapters,
    );
  }

  /// All elements of [doc] with the given local name — OPF metadata is
  /// namespaced (`dc:title`), the manifest/spine usually is not, so the
  /// qualified name is not a reliable match.
  static Iterable<XmlElement> _byLocalName(XmlDocument doc, String local) =>
      doc.descendants
          .whereType<XmlElement>()
          .where((element) => element.name.local == local);

  /// Resolves `.`/`..` segments and duplicate slashes in a ZIP path.
  static String _normalizePath(String path) {
    final out = <String>[];
    for (final segment in path.replaceAll('\\', '/').split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (out.isNotEmpty) out.removeLast();
        continue;
      }
      out.add(segment);
    }
    return out.join('/');
  }

  // --- XHTML → text ------------------------------------------------------

  /// Converts one XHTML chapter document to a chapter of plain text:
  /// head/script/style are dropped, block elements become line breaks,
  /// all other tags are stripped and entities are decoded. The chapter
  /// title is the document's first heading (or its `<title>`).
  static ImportedChapter xhtmlToChapter(String xhtml) {
    var work = xhtml;
    work = work.replaceAll(
      RegExp(r'<(head|script|style)\b[^>]*>.*?</\1\s*>',
          caseSensitive: false, dotAll: true),
      ' ',
    );
    var title = '';
    final titleMatch = RegExp(
      r'<(h1|h2|title)\b[^>]*>(.*?)</\1\s*>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(work);
    if (titleMatch != null) {
      title = _normalizeText(decodeEntities(_stripTags(titleMatch.group(2)!)));
    }
    work = work.replaceAll(
      RegExp(
        r'</(p|div|h[1-6]|li|ul|ol|tr|table|section|article|blockquote|pre|chapter)\s*>|<br\s*/?>',
        caseSensitive: false,
      ),
      '\n',
    );
    final text = _normalizeText(decodeEntities(_stripTags(work)));
    return ImportedChapter(title: title, text: text);
  }

  static String _stripTags(String html) =>
      html.replaceAll(RegExp(r'<[^>]*>'), ' ');

  /// Collapses runs of blank lines, trims every line and the whole text.
  static String _normalizeText(String text) {
    final lines = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .toList();
    final out = <String>[];
    var blankRun = 0;
    for (final line in lines) {
      if (line.isEmpty) {
        blankRun++;
        if (blankRun > 1) continue;
      } else {
        blankRun = 0;
      }
      out.add(line);
    }
    return out.join('\n').trim();
  }

  /// Decodes numeric entities and the common named HTML entities.
  /// Unknown entities are left untouched.
  static String decodeEntities(String text) {
    if (!text.contains('&')) return text;
    return text.replaceAllMapped(
      RegExp(r'&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z][a-zA-Z0-9]+);'),
      (match) {
        final body = match.group(1)!;
        if (body.startsWith('#x') || body.startsWith('#X')) {
          final code = int.tryParse(body.substring(2), radix: 16);
          return code == null ? match.group(0)! : String.fromCharCode(code);
        }
        if (body.startsWith('#')) {
          final code = int.tryParse(body.substring(1));
          return code == null ? match.group(0)! : String.fromCharCode(code);
        }
        return _namedEntities[body] ?? match.group(0)!;
      },
    );
  }

  static const Map<String, String> _namedEntities = {
    'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'",
    'nbsp': ' ', 'iexcl': '¡', 'cent': '¢', 'pound': '£', 'curren': '¤',
    'yen': '¥', 'brvbar': '¦', 'sect': '§', 'uml': '¨', 'copy': '©',
    'ordf': 'ª', 'laquo': '«', 'not': '¬', 'shy': '', 'reg': '®',
    'macr': '¯', 'deg': '°', 'plusmn': '±', 'sup2': '²', 'sup3': '³',
    'acute': '´', 'micro': 'µ', 'para': '¶', 'middot': '·', 'cedil': '¸',
    'sup1': '¹', 'ordm': 'º', 'raquo': '»', 'frac14': '¼', 'frac12': '½',
    'frac34': '¾', 'iquest': '¿', 'Agrave': 'À', 'Aacute': 'Á',
    'Acirc': 'Â', 'Atilde': 'Ã', 'Auml': 'Ä', 'Aring': 'Å', 'AElig': 'Æ',
    'Ccedil': 'Ç', 'Egrave': 'È', 'Eacute': 'É', 'Ecirc': 'Ê',
    'Euml': 'Ë', 'Igrave': 'Ì', 'Iacute': 'Í', 'Icirc': 'Î', 'Iuml': 'Ï',
    'ETH': 'Ð', 'Ntilde': 'Ñ', 'Ograve': 'Ò', 'Oacute': 'Ó',
    'Ocirc': 'Ô', 'Otilde': 'Õ', 'Ouml': 'Ö', 'times': '×',
    'Oslash': 'Ø', 'Ugrave': 'Ù', 'Uacute': 'Ú', 'Ucirc': 'Û',
    'Uuml': 'Ü', 'Yacute': 'Ý', 'THORN': 'Þ', 'szlig': 'ß',
    'agrave': 'à', 'aacute': 'á', 'acirc': 'â', 'atilde': 'ã',
    'auml': 'ä', 'aring': 'å', 'aelig': 'æ', 'ccedil': 'ç',
    'egrave': 'è', 'eacute': 'é', 'ecirc': 'ê', 'euml': 'ë',
    'igrave': 'ì', 'iacute': 'í', 'icirc': 'î', 'iuml': 'ï',
    'eth': 'ð', 'ntilde': 'ñ', 'ograve': 'ò', 'oacute': 'ó',
    'ocirc': 'ô', 'otilde': 'õ', 'ouml': 'ö', 'divide': '÷',
    'oslash': 'ø', 'ugrave': 'ù', 'uacute': 'ú', 'ucirc': 'û',
    'uuml': 'ü', 'yacute': 'ý', 'thorn': 'þ', 'yuml': 'ÿ',
    'ndash': '–', 'mdash': '—', 'lsquo': '‘', 'rsquo': '’',
    'sbquo': '‚', 'ldquo': '“', 'rdquo': '”', 'bdquo': '„',
    'dagger': '†', 'Dagger': '‡', 'bull': '•', 'hellip': '…',
    'permil': '‰', 'prime': '′', 'Prime': '″', 'lsaquo': '‹',
    'rsaquo': '›', 'oline': '‾', 'frasl': '⁄', 'euro': '€',
    'trade': '™', 'larr': '←', 'uarr': '↑', 'rarr': '→', 'darr': '↓',
    'harr': '↔', 'minus': '−', 'lowast': '∗', 'radic': '√',
    'infin': '∞', 'cap': '∩', 'cup': '∪', 'ne': '≠', 'equiv': '≡',
    'le': '≤', 'ge': '≥', 'Alpha': 'Α', 'Beta': 'Β', 'Gamma': 'Γ',
    'Delta': 'Δ', 'Omega': 'Ω', 'alpha': 'α', 'beta': 'β',
    'gamma': 'γ', 'delta': 'δ', 'lambda': 'λ', 'mu': 'μ', 'pi': 'π',
    'sigma': 'σ', 'omega': 'ω',
  };
}

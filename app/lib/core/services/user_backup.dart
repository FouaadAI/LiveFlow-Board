/// User-data backup: export and import of the writable user database
/// (`liveflow.db`) as ONE self-describing file (change-set 8).
///
/// The Python concept knew updater snapshots (`take_pre_snapshot` /
/// `db_snapshot`, docs/LIVEFLOW_OS_COMPLETE_OVERVIEW.md §2.6); the app
/// had no way to move a user's data to a new device at all. This service
/// closes that: it exports the user-owned tables — diary, lists,
/// bookmarks, chat history, settings, progress, health, books, scribe
/// notes/pins, the emergency card, the KV state documents — into a ZIP:
///
///   manifest.json        format id, format version, creation time,
///                        app schema version, and per table the row
///                        count + SHA-256 of the table payload
///   tables/<table>.json  the rows of one table as a JSON array
///
/// BLOB values (the diary embedding vectors) travel as
/// `{"__blob_b64__": "<base64>"}` objects and are restored as blobs.
///
/// Deliberately NOT exported (and guarded by a test that fails when a
/// future table is neither exported nor listed here):
///  * `installed_packs` — installation state for files on disk;
///    restoring the rows without the files would invent installs.
///    Packs/models are re-downloadable, they are not user data.
///  * `download_tasks` — transient transfer state.
///  * `runtime_events`, `system_telemetry`, `session_checkpoints` —
///    logs/diagnostics, not user content.
///  * `system_meta` — derived bookkeeping (the schema seed), recreated
///    by the app itself.
///  * `android_metadata` — created by sqflite on Android, not ours.
///
/// Import validates BEFORE it touches anything: ZIP shape, manifest,
/// format version (a backup from a NEWER format is rejected, never
/// half-interpreted), and every table payload's SHA-256 + row count.
/// Applying a backup is one transaction — it lands completely or not
/// at all. Two modes, chosen by the user in the UI:
///  * merge: INSERT OR IGNORE per row — existing rows win, nothing is
///    overwritten; the report counts added vs. already-present rows.
///  * replace: the exported tables are cleared and refilled from the
///    backup. The UI demands a double confirmation for this; nothing
///    is replaced silently, ever.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import '../db/app_database.dart';

/// Why a backup file was rejected. The settings UI maps each value to
/// its own honest message.
enum BackupError {
  /// Not a ZIP archive at all.
  notArchive,

  /// ZIP without a readable/valid manifest, or a table payload that is
  /// not a JSON row array.
  badManifest,

  /// The backup's format version is newer than this app understands.
  unsupportedVersion,

  /// A table payload is missing from the archive.
  missingTableData,

  /// A table payload's SHA-256 or row count differs from the manifest.
  checksumMismatch,
}

class BackupException implements Exception {
  const BackupException(this.error, this.detail);

  final BackupError error;
  final String detail;

  @override
  String toString() => 'BackupException(${error.name}: $detail)';
}

enum BackupImportMode { merge, replace }

/// What [UserBackupService.inspect] verified about a backup file,
/// shown to the user before they choose an import mode.
class BackupInspection {
  const BackupInspection({
    required this.createdAt,
    required this.appSchemaVersion,
    required this.rowCounts,
  });

  final DateTime? createdAt;
  final int appSchemaVersion;
  final Map<String, int> rowCounts;

  int get totalRows => rowCounts.values.fold(0, (sum, n) => sum + n);
  int get tableCount => rowCounts.length;
}

/// Per-table outcome of an import.
class BackupTableReport {
  const BackupTableReport({
    required this.table,
    required this.backupRows,
    required this.insertedRows,
    required this.skippedRows,
  });

  final String table;

  /// Rows the backup carried for this table.
  final int backupRows;

  /// Rows actually written (merge: newly added; replace: all).
  final int insertedRows;

  /// Rows not written (merge: already present; replace: always 0).
  final int skippedRows;
}

class BackupImportReport {
  const BackupImportReport({
    required this.mode,
    required this.tables,
    required this.unknownTables,
  });

  final BackupImportMode mode;
  final List<BackupTableReport> tables;

  /// Tables the backup carried that this app no longer has (possible
  /// when importing a backup from an older app version). They are
  /// skipped, never invented.
  final List<String> unknownTables;

  int get insertedRows =>
      tables.fold(0, (sum, t) => sum + t.insertedRows);
  int get skippedRows => tables.fold(0, (sum, t) => sum + t.skippedRows);
}

/// A parsed + verified backup, ready to apply.
class ParsedBackup {
  const ParsedBackup({required this.inspection, required this.rows});

  final BackupInspection inspection;

  /// Table name -> decoded rows (blobs already restored to bytes).
  final Map<String, List<Map<String, Object?>>> rows;
}

class UserBackupService {
  UserBackupService(this._db);

  final AppDatabase _db;

  static const String formatId = 'liveflow-user-backup';
  static const int formatVersion = 1;
  static const String manifestName = 'manifest.json';
  static const String tablesPrefix = 'tables/';

  /// JSON object key marking a base64-encoded BLOB value.
  static const String blobKey = '__blob_b64__';

  /// Tables that exist in the user DB but are NOT part of a backup,
  /// with the reason recorded in the library doc above. A test asserts
  /// every table in the schema is either exported or listed here.
  static const Set<String> excludedTables = {
    'installed_packs',
    'download_tasks',
    'runtime_events',
    'system_telemetry',
    'session_checkpoints',
    'system_meta',
    'android_metadata',
  };

  Database get _raw => _db.db;

  /// The tables a backup covers in THIS database: every real table
  /// except SQLite internals and the documented exclusions, sorted for
  /// a deterministic archive layout.
  Future<List<String>> backupTables() async {
    final rows = await _raw.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name NOT LIKE 'sqlite_%' ORDER BY name",
    );
    return [
      for (final row in rows)
        if (!excludedTables.contains(row['name'] as String))
          row['name'] as String,
    ];
  }

  // ---------------------------------------------------------------------
  // Export
  // ---------------------------------------------------------------------

  /// Builds the backup ZIP bytes from the current database content.
  Future<Uint8List> buildArchive({DateTime? createdAt}) async {
    final tables = await backupTables();
    final archive = Archive();
    final manifestTables = <String, Object?>{};
    for (final table in tables) {
      final rows = await _raw.query(table);
      final payload = utf8.encode(jsonEncode([
        for (final row in rows) _encodeRow(row),
      ]));
      archive.addFile(ArchiveFile(
        '$tablesPrefix$table.json',
        payload.length,
        payload,
      ));
      manifestTables[table] = {
        'rows': rows.length,
        'sha256': sha256.convert(payload).toString(),
      };
    }
    final manifest = utf8.encode(jsonEncode({
      'format': formatId,
      'format_version': formatVersion,
      'created_at': (createdAt ?? DateTime.now().toUtc()).toIso8601String(),
      'app_schema_version': AppDatabase.schemaVersion,
      'tables': manifestTables,
    }));
    archive.addFile(ArchiveFile(manifestName, manifest.length, manifest));
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  Map<String, Object?> _encodeRow(Map<String, Object?> row) => {
        for (final entry in row.entries)
          entry.key: entry.value is Uint8List
              ? {blobKey: base64Encode(entry.value as Uint8List)}
              : entry.value,
      };

  // ---------------------------------------------------------------------
  // Inspect / parse (validation only — never writes)
  // ---------------------------------------------------------------------

  /// Parses and fully verifies a backup file: archive shape, manifest,
  /// format version, and every payload's checksum + row count. Throws
  /// [BackupException] with the precise reason on any problem.
  ParsedBackup parse(Uint8List bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (error) {
      throw BackupException(BackupError.notArchive, '$error');
    }
    final manifestFile = archive.findFile(manifestName);
    if (manifestFile == null) {
      throw const BackupException(
        BackupError.badManifest,
        'manifest.json missing',
      );
    }
    final Map<String, dynamic> manifest;
    try {
      manifest = jsonDecode(utf8.decode(manifestFile.content))
          as Map<String, dynamic>;
    } catch (error) {
      throw BackupException(BackupError.badManifest, 'manifest: $error');
    }
    if (manifest['format'] != formatId) {
      throw const BackupException(
        BackupError.badManifest,
        'format id mismatch',
      );
    }
    final version = (manifest['format_version'] as num?)?.toInt();
    if (version == null) {
      throw const BackupException(
        BackupError.badManifest,
        'format_version missing',
      );
    }
    if (version > formatVersion) {
      throw BackupException(
        BackupError.unsupportedVersion,
        'format_version $version > $formatVersion',
      );
    }
    final tablesMeta = manifest['tables'];
    if (tablesMeta is! Map) {
      throw const BackupException(
        BackupError.badManifest,
        'tables section missing',
      );
    }
    final rowCounts = <String, int>{};
    final rows = <String, List<Map<String, Object?>>>{};
    for (final entry in tablesMeta.entries) {
      final table = entry.key as String;
      final meta = entry.value;
      if (meta is! Map) {
        throw BackupException(
          BackupError.badManifest,
          'table meta for $table is not an object',
        );
      }
      final file = archive.findFile('$tablesPrefix$table.json');
      if (file == null) {
        throw BackupException(
          BackupError.missingTableData,
          'tables/$table.json missing',
        );
      }
      final payload = file.content;
      final expectedHash = meta['sha256'] as String?;
      if (expectedHash == null ||
          sha256.convert(payload).toString() != expectedHash) {
        throw BackupException(
          BackupError.checksumMismatch,
          'sha256 mismatch for $table',
        );
      }
      final List<dynamic> decoded;
      try {
        decoded = jsonDecode(utf8.decode(payload)) as List<dynamic>;
      } catch (error) {
        throw BackupException(
          BackupError.badManifest,
          'payload of $table: $error',
        );
      }
      final expectedRows = (meta['rows'] as num?)?.toInt();
      if (expectedRows == null || decoded.length != expectedRows) {
        throw BackupException(
          BackupError.checksumMismatch,
          'row count mismatch for $table',
        );
      }
      rowCounts[table] = decoded.length;
      rows[table] = [
        for (final row in decoded)
          if (row is Map)
            _decodeRow(row.cast<String, dynamic>())
          else
            throw BackupException(
              BackupError.badManifest,
              'row of $table is not an object',
            ),
      ];
    }
    return ParsedBackup(
      inspection: BackupInspection(
        createdAt: DateTime.tryParse(
          (manifest['created_at'] as String?) ?? '',
        ),
        appSchemaVersion:
            (manifest['app_schema_version'] as num?)?.toInt() ?? 0,
        rowCounts: rowCounts,
      ),
      rows: rows,
    );
  }

  /// Verifies a backup file and reports what it contains, without
  /// importing anything.
  BackupInspection inspect(Uint8List bytes) => parse(bytes).inspection;

  Map<String, Object?> _decodeRow(Map<String, dynamic> row) => {
        for (final entry in row.entries)
          entry.key: _decodeValue(entry.value),
      };

  Object? _decodeValue(Object? value) {
    if (value is Map &&
        value.length == 1 &&
        value[blobKey] is String) {
      return base64Decode(value[blobKey] as String);
    }
    return value;
  }

  // ---------------------------------------------------------------------
  // Import (one transaction: everything lands or nothing does)
  // ---------------------------------------------------------------------

  /// Tables that other tables reference via FOREIGN KEY. Inserts run
  /// parents-first (and replace-mode deletes in the reverse order), so
  /// the enforced foreign keys hold at every step of the transaction.
  static const List<String> _parentTables = [
    'books_library',
    'flashcard_decks',
    'diary_entries',
  ];

  Future<BackupImportReport> import(
    Uint8List bytes, {
    required BackupImportMode mode,
  }) async {
    final parsed = parse(bytes);
    final currentTables = (await backupTables()).toSet();
    final reports = <BackupTableReport>[];
    final unknown = <String>[];
    final insertOrder = <String>[
      for (final table in _parentTables)
        if (parsed.rows.containsKey(table)) table,
      for (final table in parsed.rows.keys.toList()..sort())
        if (!_parentTables.contains(table)) table,
    ];
    await _raw.transaction((txn) async {
      if (mode == BackupImportMode.replace) {
        // Clear children before their parents (reverse insert order).
        for (final table in insertOrder.reversed) {
          if (currentTables.contains(table)) await txn.delete(table);
        }
      }
      for (final table in insertOrder) {
        final backupRows = parsed.rows[table]!;
        if (!currentTables.contains(table)) {
          unknown.add(table);
          reports.add(BackupTableReport(
            table: table,
            backupRows: backupRows.length,
            insertedRows: 0,
            skippedRows: backupRows.length,
          ));
          continue;
        }
        if (mode == BackupImportMode.replace) {
          for (final row in backupRows) {
            await txn.insert(table, row);
          }
          reports.add(BackupTableReport(
            table: table,
            backupRows: backupRows.length,
            insertedRows: backupRows.length,
            skippedRows: 0,
          ));
        } else {
          final before = await _countRows(txn, table);
          for (final row in backupRows) {
            await txn.insert(
              table,
              row,
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
          }
          final after = await _countRows(txn, table);
          final inserted = after - before;
          reports.add(BackupTableReport(
            table: table,
            backupRows: backupRows.length,
            insertedRows: inserted,
            skippedRows: backupRows.length - inserted,
          ));
        }
      }
    });
    return BackupImportReport(
      mode: mode,
      tables: reports,
      unknownTables: unknown,
    );
  }

  Future<int> _countRows(DatabaseExecutor db, String table) async {
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM "$table"');
    return (rows.first['c'] as num).toInt();
  }
}

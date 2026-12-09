import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/scan_record.dart';

/// Result returned when persisting a scanned document with daily deduplication.
class InsertScanResult {
  const InsertScanResult({
    required this.record,
    required this.isDuplicateToday,
  });

  final ScanRecord record;
  final bool isDuplicateToday;
}

class DatabaseService {
  DatabaseService._();
  static final DatabaseService instance = DatabaseService._();

  static const String _dbName = 'vietsage_scan.db';
  static const int _dbVersion = 2;
  static const String _table = 'scan_records';

  Database? _db;
  Future<Database>? _dbOpening;
  Future<void> _writeLock = Future<void>.value();

  Future<Database> get database async {
    if (_db != null) return _db!;
    _dbOpening ??= _openDatabase();
    try {
      _db = await _dbOpening!;
      return _db!;
    } catch (_) {
      _dbOpening = null;
      rethrow;
    }
  }

  Future<Database> _openDatabase() async {
    final dbDir = await getDatabasesPath();
    final dbPath = p.join(dbDir, _dbName);
    return openDatabase(
      dbPath,
      version: _dbVersion,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE $_table (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            document_type TEXT NOT NULL,
            scan_source TEXT NOT NULL,
            document_number TEXT NOT NULL,
            old_id_number TEXT NOT NULL DEFAULT '',
            full_name TEXT NOT NULL,
            date_of_birth TEXT NOT NULL DEFAULT '',
            gender TEXT NOT NULL DEFAULT '',
            nationality TEXT NOT NULL DEFAULT '',
            issuing_country TEXT NOT NULL DEFAULT '',
            address TEXT NOT NULL DEFAULT '',
            issue_date TEXT NOT NULL DEFAULT '',
            expiry_date TEXT NOT NULL DEFAULT '',
            note TEXT NOT NULL DEFAULT '',
            raw_data TEXT NOT NULL DEFAULT '',
            scan_status TEXT NOT NULL DEFAULT 'success',
            status_message TEXT NOT NULL DEFAULT '',
            image_path TEXT NOT NULL DEFAULT '',
            scanned_at TEXT NOT NULL,
            sync_status TEXT NOT NULL DEFAULT 'pending',
            synced_at TEXT
          )
        ''');
        await db.execute(
          'CREATE INDEX idx_scan_records_scanned_at ON $_table(scanned_at DESC)',
        );
        await db.execute(
          'CREATE INDEX idx_scan_records_doc_num ON $_table(document_number)',
        );
        await db.execute(
          'CREATE INDEX idx_scan_records_status ON $_table(scan_status)',
        );
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          final cols = await db.rawQuery('PRAGMA table_info($_table)');
          final existing = cols.map((c) => (c['name'] ?? '').toString()).toSet();
          if (!existing.contains('scan_status')) {
            await db.execute(
              "ALTER TABLE $_table ADD COLUMN scan_status TEXT NOT NULL DEFAULT 'success'",
            );
          }
          if (!existing.contains('status_message')) {
            await db.execute(
              "ALTER TABLE $_table ADD COLUMN status_message TEXT NOT NULL DEFAULT ''",
            );
          }
          if (!existing.contains('image_path')) {
            await db.execute(
              "ALTER TABLE $_table ADD COLUMN image_path TEXT NOT NULL DEFAULT ''",
            );
          }
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_scan_records_status ON $_table(scan_status)',
          );
        }
      },
      onOpen: (db) async {
        await _deduplicateExistingDailyRecords(db);
      },
    );
  }

  /// Pure helper selecting which record IDs are redundant same-day duplicates.
  /// Only deduplicates `ScanStatus.success` records so logged `duplicate` and
  /// `failed` history events are always preserved.
  static List<int> findRedundantDailyDuplicateIds(List<ScanRecord> records) {
    final groups = <String, List<ScanRecord>>{};
    for (final r in records) {
      if (r.id == null || r.scanStatus != ScanStatus.success) continue;
      final d = r.scannedAt;
      final dayKey =
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final groupKey = '$dayKey|${normalizedIdentityKey(r)}';
      groups.putIfAbsent(groupKey, () => []).add(r);
    }

    final toDelete = <int>[];
    for (final group in groups.values) {
      if (group.length <= 1) continue;
      group.sort((a, b) {
        final aHasNote = a.note.trim().isNotEmpty ? 1 : 0;
        final bHasNote = b.note.trim().isNotEmpty ? 1 : 0;
        if (aHasNote != bHasNote) return bHasNote.compareTo(aHasNote);

        final aHasName = a.fullName.trim().isNotEmpty ? 1 : 0;
        final bHasName = b.fullName.trim().isNotEmpty ? 1 : 0;
        if (aHasName != bHasName) return bHasName.compareTo(aHasName);

        final timeCmp = a.scannedAt.compareTo(b.scannedAt);
        if (timeCmp != 0) return timeCmp;
        return (a.id ?? 0).compareTo(b.id ?? 0);
      });
      for (int i = 1; i < group.length; i++) {
        toDelete.add(group[i].id!);
      }
    }
    return toDelete;
  }

  Future<void> _deduplicateExistingDailyRecords(Database db) async {
    final rows = await db.query(_table, orderBy: 'scanned_at ASC');
    if (rows.length <= 1) return;
    final records = rows.map(ScanRecord.fromDbMap).toList();
    final duplicateIds = findRedundantDailyDuplicateIds(records);
    if (duplicateIds.isEmpty) return;

    await db.transaction((txn) async {
      for (final id in duplicateIds) {
        await txn.delete(_table, where: 'id = ?', whereArgs: [id]);
      }
    });
  }

  /// Returns the local calendar-day bounds `[startOfDay, nextDay)` for [dt].
  static (DateTime startOfDay, DateTime nextDay) dayBoundsFor(DateTime dt) {
    final start = DateTime(dt.year, dt.month, dt.day);
    return (start, start.add(const Duration(days: 1)));
  }

  /// Normalized identity key for deduplicating scans of the same document.
  static String normalizedIdentityKey(ScanRecord record) {
    final docNum = record.documentNumber.trim().toUpperCase();
    if (docNum.isNotEmpty) {
      return 'doc:$docNum';
    }
    return '${record.documentType.code}:raw:${record.rawData.trim()}';
  }

  /// Checks whether the exact same document has already been scanned on the
  /// same calendar day as [record.scannedAt]. Returns the existing record if
  /// found, or `null` otherwise.
  Future<ScanRecord?> findDuplicateOnDay(ScanRecord record) async {
    final db = await database;
    final (startOfDay, nextDay) = dayBoundsFor(record.scannedAt);
    final trimmedDoc = record.documentNumber.trim();

    final List<Map<String, Object?>> rows;
    if (trimmedDoc.isNotEmpty) {
      rows = await db.query(
        _table,
        where:
            "scan_status = 'success' AND UPPER(TRIM(document_number)) = ? AND scanned_at >= ? AND scanned_at < ?",
        whereArgs: [
          trimmedDoc.toUpperCase(),
          startOfDay.toIso8601String(),
          nextDay.toIso8601String(),
        ],
        orderBy: 'scanned_at ASC',
        limit: 1,
      );
    } else {
      rows = await db.query(
        _table,
        where:
            "scan_status = 'success' AND document_type = ? AND TRIM(raw_data) = ? AND scanned_at >= ? AND scanned_at < ?",
        whereArgs: [
          record.documentType.code,
          record.rawData.trim(),
          startOfDay.toIso8601String(),
          nextDay.toIso8601String(),
        ],
        orderBy: 'scanned_at ASC',
        limit: 1,
      );
    }

    if (rows.isEmpty) return null;
    return ScanRecord.fromDbMap(rows.first);
  }

  /// Inserts a non-deduplicated history event (used to log `ScanStatus.failed`
  /// and `ScanStatus.duplicate` attempts so users can audit every scan outcome).
  Future<ScanRecord> insertStatusLog(ScanRecord record) {
    final next = _writeLock.then((_) async {
      final db = await database;
      final id = await db.insert(_table, record.toDbMap());
      return record.copyWith(id: id);
    });
    _writeLock = next.then((_) {}, onError: (_) {});
    return next;
  }

  /// Inserts [record] only if the same document has NOT already been scanned
  /// successfully on that calendar day. Calls are serialized to prevent
  /// race-condition duplicates.
  ///
  /// If a duplicate exists today, returns the existing successful record with
  /// `isDuplicateToday: true`. When [logDuplicateAttempt] is `true`, also logs
  /// an explicit `ScanStatus.duplicate` history entry with the timestamp.
  Future<InsertScanResult> insertIfNotDuplicateToday(
    ScanRecord record, {
    bool logDuplicateAttempt = false,
    String duplicateReason = 'Đã quét trùng trong ngày',
    String duplicateImagePath = '',
  }) {
    final next = _writeLock.then((_) async {
      final existing = await findDuplicateOnDay(record);
      if (existing != null) {
        if (logDuplicateAttempt) {
          final db = await database;
          final dupLog = record.copyWith(
            id: null,
            scanStatus: ScanStatus.duplicate,
            statusMessage: duplicateReason,
            imagePath: duplicateImagePath.isNotEmpty
                ? duplicateImagePath
                : record.imagePath,
          );
          await db.insert(_table, dupLog.toDbMap());
        }
        return InsertScanResult(record: existing, isDuplicateToday: true);
      }
      final db = await database;
      final toInsert = record.copyWith(scanStatus: ScanStatus.success);
      final id = await db.insert(_table, toInsert.toDbMap());
      return InsertScanResult(
        record: toInsert.copyWith(id: id),
        isDuplicateToday: false,
      );
    });
    _writeLock = next.then((_) {}, onError: (_) {});
    return next;
  }

  Future<ScanRecord> insert(ScanRecord record) async {
    final result = await insertIfNotDuplicateToday(record);
    return result.record;
  }

  Future<void> update(ScanRecord record) async {
    if (record.id == null) return;
    final db = await database;
    await db.update(
      _table,
      record.toDbMap(),
      where: 'id = ?',
      whereArgs: [record.id],
    );
  }

  Future<void> delete(int id) async {
    final db = await database;
    await db.delete(_table, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> deleteAll() async {
    final db = await database;
    await db.delete(_table);
  }

  Future<List<ScanRecord>> getAll({
    String query = '',
    DocumentType? documentType,
    ScanStatus? scanStatus,
    DateTime? fromDate,
    DateTime? toDateExclusive,
  }) async {
    final db = await database;
    final whereClauses = <String>[];
    final whereArgs = <Object?>[];

    if (documentType != null) {
      whereClauses.add('document_type = ?');
      whereArgs.add(documentType.code);
    }

    if (scanStatus != null) {
      whereClauses.add('scan_status = ?');
      whereArgs.add(scanStatus.code);
    }

    if (fromDate != null) {
      whereClauses.add('scanned_at >= ?');
      whereArgs.add(fromDate.toIso8601String());
    }

    if (toDateExclusive != null) {
      whereClauses.add('scanned_at < ?');
      whereArgs.add(toDateExclusive.toIso8601String());
    }

    final trimmed = query.trim();
    if (trimmed.isNotEmpty) {
      whereClauses.add(
        '(full_name LIKE ? OR document_number LIKE ? OR old_id_number LIKE ? OR address LIKE ? OR note LIKE ? OR status_message LIKE ?)',
      );
      final pattern = '%$trimmed%';
      whereArgs.addAll([pattern, pattern, pattern, pattern, pattern, pattern]);
    }

    final rows = await db.query(
      _table,
      where: whereClauses.isEmpty ? null : whereClauses.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
      orderBy: 'scanned_at DESC',
    );
    return rows.map(ScanRecord.fromDbMap).toList();
  }

  Future<List<ScanRecord>> getRecent({int limit = 30}) async {
    final db = await database;
    final rows = await db.query(
      _table,
      orderBy: 'scanned_at DESC',
      limit: limit,
    );
    return rows.map(ScanRecord.fromDbMap).toList();
  }
}

import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'local_store_types.dart';
import 'offline_rows.dart';

/// Native (Android/Windows/macOS/Linux) local store: a small SQLite database
/// with a last-known-payload cache and the offline write queue.
///
///  * `cache`      — last-known server payload per key (e.g. "dashboard",
///                   "customers", "reports_sales"), so every screen opens
///                   instantly with the previous data even with no network.
///  * `sync_queue` — every write made while offline, in order, replayed FIFO
///                   by `SyncManager.flush` when connectivity returns.
///
/// Plain sqflite (pure-Dart API) keeps this platform-folder-free and works
/// with the CI-generated Android scaffold out of the box.
class LocalStore implements RowSink {
  LocalStore._();
  static final LocalStore instance = LocalStore._();

  // Kept as-is (not renamed with the brand) so queued writes left by older
  // installs are still found and uploaded instead of being orphaned.
  static const _dbName = 'hesabatak_local.db';
  Database? _db;

  Future<Database> get db async {
    final existing = _db;
    if (existing != null && existing.isOpen) return existing;
    final databasesPath = await getDatabasesPath();
    _db = await openDatabase(
      p.join(databasesPath, _dbName),
      version: 2,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE cache (
            cache_key TEXT PRIMARY KEY,
            payload   TEXT NOT NULL,
            saved_at  TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE sync_queue (
            id        INTEGER PRIMARY KEY AUTOINCREMENT,
            endpoint  TEXT NOT NULL,
            params    TEXT NOT NULL,
            created_at TEXT NOT NULL
          )
        ''');
        await _createSyncTables(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        // v2 = قاعدة محلية للصفوف + مؤشر المزامنة (Offline Phase B).
        if (oldVersion < 2) await _createSyncTables(db);
      },
    );
    return _db!;
  }

  // ---------------------------------------------------------------- cache
  Future<void> saveCache(String key, Map<String, dynamic> payload) async {
    final database = await db;
    await database.insert(
      'cache',
      {
        'cache_key': key,
        'payload': jsonEncode(payload),
        'saved_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Map<String, dynamic>?> readCache(String key) async {
    final database = await db;
    final rows = await database.query('cache',
        where: 'cache_key = ?', whereArgs: [key], limit: 1);
    if (rows.isEmpty) return null;
    try {
      return jsonDecode(rows.first['payload'] as String) as Map<String, dynamic>;
    } catch (_) {
      return null; // corrupted row → behave as a cache miss
    }
  }

  // ----------------------------------------------------------- sync queue
  /// Enqueue one offline write. Returns the queue length after inserting.
  Future<int> enqueue(String endpoint, Map<String, String> params) async {
    final database = await db;
    await database.insert('sync_queue', {
      'endpoint': endpoint,
      'params': jsonEncode(params),
      'created_at': DateTime.now().toIso8601String(),
    });
    final row = await database.rawQuery('SELECT COUNT(*) AS n FROM sync_queue');
    return (row.first['n'] as int?) ?? 1;
  }

  Future<int> queueLength() async {
    final database = await db;
    final row = await database.rawQuery('SELECT COUNT(*) AS n FROM sync_queue');
    return (row.first['n'] as int?) ?? 0;
  }

  Future<List<QueuedWrite>> pendingWrites() async {
    final database = await db;
    final rows = await database.query('sync_queue', orderBy: 'id ASC');
    return rows.map((r) {
      Map<String, String> params = const {};
      try {
        params = (jsonDecode(r['params'] as String) as Map<String, dynamic>)
            .map((k, v) => MapEntry(k, v.toString()));
      } catch (_) {}
      return QueuedWrite(
        id: r['id'] as int,
        endpoint: r['endpoint'] as String,
        params: params,
      );
    }).toList();
  }

  Future<void> deleteQueued(int id) async {
    final database = await db;
    await database.delete('sync_queue', where: 'id = ?', whereArgs: [id]);
  }

  // ------------------------------------------------- Phase B: offline rows
  static Future<void> _createSyncTables(Database db) async {
    await db.execute('''
      CREATE TABLE sync_rows (
        entity  TEXT NOT NULL,
        row_id  INTEGER NOT NULL,
        payload TEXT NOT NULL,
        PRIMARY KEY (entity, row_id)
      )
    ''');
    await db.execute('''
      CREATE TABLE sync_meta (
        meta_key   TEXT PRIMARY KEY,
        meta_value TEXT NOT NULL
      )
    ''');
  }

  @override
  Future<void> upsertRows(String entity, List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    final database = await db;
    final batch = database.batch();
    for (final row in rows) {
      final id = row['id'];
      if (id is! int) continue;
      batch.insert(
        'sync_rows',
        {'entity': entity, 'row_id': id, 'payload': jsonEncode(row)},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> readRows(String entity) async {
    final database = await db;
    final rows = await database.query('sync_rows',
        where: 'entity = ?', whereArgs: [entity], orderBy: 'row_id ASC');
    final result = <Map<String, dynamic>>[];
    for (final row in rows) {
      try {
        result.add(jsonDecode(row['payload'] as String) as Map<String, dynamic>);
      } catch (_) {
        // صف تالف = نتجاهله بدل ما نكسر الشاشة.
      }
    }
    return result;
  }

  @override
  Future<void> saveSnapshots(Map<String, dynamic> snapshots) async {
    for (final entry in snapshots.entries) {
      final value = entry.value;
      if (value is Map<String, dynamic>) {
        await saveCache('sync:${entry.key}', value);
      }
    }
  }

  @override
  Future<String?> readMeta(String key) async {
    final database = await db;
    final rows = await database.query('sync_meta',
        where: 'meta_key = ?', whereArgs: [key], limit: 1);
    return rows.isEmpty ? null : rows.first['meta_value'] as String;
  }

  @override
  Future<void> saveMeta(String key, String value) async {
    final database = await db;
    await database.insert(
      'sync_meta',
      {'meta_key': key, 'meta_value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}

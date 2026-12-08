import 'dart:convert';

import 'package:web/web.dart' as web;

import 'local_store_types.dart';
import 'offline_rows.dart';

/// Browser local store: IndexedDB is not needed for the few kilobytes these
/// payloads weigh, so `localStorage` keeps the offline behaviour dependency-free
/// and (unlike sqflite) actually works in the browser.
///
/// Same API as the native implementation so every caller is platform-agnostic:
///  * cache   — last-known server payload per key,
///  * queue   — writes made with no connection, replayed by SyncManager.
class LocalStore implements RowSink {
  LocalStore._();
  static final LocalStore instance = LocalStore._();

  static const _cachePrefix = 'darayby.cache.';
  static const _queueKey = 'darayby.queue';

  /// Kept for API parity with the native store ([main] awaits it once).
  Future<void> get db async {}

  web.Storage get _storage => web.window.localStorage;

  // ---------------------------------------------------------------- cache
  Future<void> saveCache(String key, Map<String, dynamic> payload) async {
    try {
      _storage.setItem('$_cachePrefix$key', jsonEncode(payload));
    } catch (_) {
      // Quota exceeded / private mode: caching is best-effort only.
    }
  }

  Future<Map<String, dynamic>?> readCache(String key) async {
    try {
      final raw = _storage.getItem('$_cachePrefix$key');
      if (raw == null || raw.isEmpty) return null;
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  // ----------------------------------------------------------- sync queue
  List<QueuedWrite> _readQueue() {
    try {
      final raw = _storage.getItem(_queueKey);
      if (raw == null || raw.isEmpty) return <QueuedWrite>[];
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) => QueuedWrite.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return <QueuedWrite>[];
    }
  }

  void _writeQueue(List<QueuedWrite> writes) {
    _storage.setItem(
        _queueKey, jsonEncode(writes.map((w) => w.toJson()).toList()));
  }

  Future<int> enqueue(String endpoint, Map<String, String> params) async {
    final writes = _readQueue();
    final nextId = writes.isEmpty
        ? 1
        : writes.map((w) => w.id).reduce((a, b) => a > b ? a : b) + 1;
    writes.add(QueuedWrite(id: nextId, endpoint: endpoint, params: params));
    _writeQueue(writes);
    return writes.length;
  }

  Future<int> queueLength() async => _readQueue().length;

  Future<List<QueuedWrite>> pendingWrites() async => _readQueue();

  Future<void> deleteQueued(int id) async {
    final writes = _readQueue()..removeWhere((w) => w.id == id);
    _writeQueue(writes);
  }

  // ------------------------------------------------- Phase B: offline rows
  static const _rowsPrefix = 'darayby.rows.';
  static const _metaPrefix = 'darayby.meta.';

  Map<String, dynamic> _readRowMap(String entity) {
    try {
      final raw = _storage.getItem('$_rowsPrefix$entity');
      if (raw == null || raw.isEmpty) return <String, dynamic>{};
      return (jsonDecode(raw) as Map).map((k, v) => MapEntry(k.toString(), v));
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  @override
  Future<void> upsertRows(String entity, List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    // أي فشل تخزين (quota/private mode) بيطلع للمتصل: المزامنة ما بتقدّمش
    // المؤشر غير بعد كتابة ناجحة، فالاستثناء هنا مقصود.
    final stored = _readRowMap(entity);
    for (final row in rows) {
      final id = row['id'];
      if (id is! int) continue;
      stored['$id'] = row;
    }
    _storage.setItem('$_rowsPrefix$entity', jsonEncode(stored));
  }

  Future<List<Map<String, dynamic>>> readRows(String entity) async {
    final stored = _readRowMap(entity);
    final ids = stored.keys.map(int.tryParse).whereType<int>().toList()..sort();
    return [
      for (final id in ids)
        if (stored['$id'] is Map)
          (stored['$id'] as Map).map((k, v) => MapEntry(k.toString(), v)),
    ];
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
    try {
      return _storage.getItem('$_metaPrefix$key');
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> saveMeta(String key, String value) async {
    _storage.setItem('$_metaPrefix$key', value);
  }
}

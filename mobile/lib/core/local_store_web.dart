import 'dart:convert';

import 'package:web/web.dart' as web;

import 'local_store_types.dart';

/// Browser local store: IndexedDB is not needed for the few kilobytes these
/// payloads weigh, so `localStorage` keeps the offline behaviour dependency-free
/// and (unlike sqflite) actually works in the browser.
///
/// Same API as the native implementation so every caller is platform-agnostic:
///  * cache   — last-known server payload per key,
///  * queue   — writes made with no connection, replayed by SyncManager.
class LocalStore {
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
}

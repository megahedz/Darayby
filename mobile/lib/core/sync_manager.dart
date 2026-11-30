import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'app_config.dart';
import 'local_store.dart';

/// Offline-first sync between the device and the server.
///
/// Every write made with no connection is stored locally (see [LocalStore])
/// and replayed in order the moment connectivity returns — automatically on
/// reconnect and on a short retry timer, or on demand from the status banner.
/// Reads keep working offline from the last-known payload cache.
class SyncManager extends ChangeNotifier {
  SyncManager._();
  static final SyncManager instance = SyncManager._();

  final LocalStore _store = LocalStore.instance;
  StreamSubscription<List<ConnectivityResult>>? _sub;
  Timer? _retryTimer;
  bool _online = true;
  int _pending = 0;
  bool _flushing = false;

  bool get isOnline => _online;
  int get pendingCount => _pending;

  /// Called once from main() after session restore.
  Future<void> start() async {
    try {
      _sub = Connectivity().onConnectivityChanged.listen((results) {
        final hasNetwork = results.any((r) => r != ConnectivityResult.none);
        if (_online != hasNetwork) {
          _online = hasNetwork;
          notifyListeners();
          if (hasNetwork) flush();
        }
      });
    } catch (_) {
      // Plugin unavailable: assume online; writes follow their own path.
      _online = true;
    }
    await _refreshPending();
    if (_pending > 0) unawaited(flush());
    // While anything is waiting, keep retrying: connectivity events are not
    // emitted on every network that comes back (wifi reconnects, VPNs…).
    _retryTimer ??= Timer.periodic(const Duration(seconds: 20), (_) {
      if (_pending > 0 && _online && !_flushing) flush();
    });
  }

  Future<void> _refreshPending() async {
    try {
      _pending = await _store.queueLength();
    } catch (_) {
      _pending = 0;
    }
    notifyListeners();
  }

  /// Queues one write that could not reach the server. Returns queue length.
  Future<int> enqueueOfflineWrite(
      String endpoint, Map<String, String> params) async {
    int length = 0;
    try {
      length = await _store.enqueue(endpoint, params);
    } catch (_) {
      // Storage unavailable (private mode, full disk): nothing else we can do.
    }
    _pending = length;
    notifyListeners();
    return length;
  }

  /// Uploads queued writes FIFO. 4xx responses are dropped (the operation can
  /// never succeed), network failures stop the drain and retry later.
  Future<void> flush() async {
    if (_flushing) return;
    await _refreshPending();
    if (_pending == 0) return;
    _flushing = true;
    try {
      final writes = await _store.pendingWrites();
      final api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
      for (final w in writes) {
        try {
          await api.sendQueued(w.endpoint, w.params, allowQueue: false);
          await _store.deleteQueued(w.id);
        } on ApiNetworkException {
          break; // still offline — the retry timer / next reconnect resumes
        } on ApiException catch (e) {
          if (e.statusCode == 401) break; // session lost: wait for a new login
          await _store.deleteQueued(w.id); // invalid operation: never retry
        } catch (_) {
          break;
        }
      }
    } finally {
      _flushing = false;
      await _refreshPending();
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _retryTimer?.cancel();
    super.dispose();
  }
}

import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'app_config.dart';
import 'local_store.dart';
import 'offline_rows.dart';
import 'session.dart';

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

  /// حالة تنزيل القاعدة المحلية (Offline Phase B).
  bool _syncing = false;
  DateTime? _lastSyncAt;
  bool get isSyncing => _syncing;
  DateTime? get lastSyncAt => _lastSyncAt;

  /// Called once from main() after session restore.
  Future<void> start() async {
    // Establish the real initial state instead of assuming online: if the app
    // opens while offline, `_online` must reflect that, otherwise the first
    // "came back online" event is treated as "no change" and the queued
    // writes never get flushed automatically.
    try {
      final initial = await Connectivity().checkConnectivity();
      _online = initial.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      _online = true;
    }
    try {
      _sub = Connectivity().onConnectivityChanged.listen((results) {
        final hasNetwork = results.any((r) => r != ConnectivityResult.none);
        if (_online != hasNetwork) {
          _online = hasNetwork;
          notifyListeners();
          if (hasNetwork) {
            _retryPendingLogout();
            flush();
          }
        } else if (hasNetwork && _pending > 0) {
          // Already believed online but the network may have just returned
          // after a silent drop — make sure queued writes get a chance.
          flush();
        }
      });
    } catch (_) {
      // Plugin unavailable: assume online; writes follow their own path.
      _online = true;
    }
    // خروج لسه ما وصلش السيرفر (اتسجّل أوفلاين): نبعته أول ما النت يرجع.
    if (_online) _retryPendingLogout();
    await _refreshPending();
    if (_pending > 0) unawaited(flush());
    // أول فتحة أونلاين: نزّل الدلتا في الخلفية — الشاشات مش بتستناها.
    if (_online) unawaited(refresh());
    // While anything is waiting, keep retrying: connectivity events are not
    // emitted on every network that comes back (wifi reconnects, VPNs…).
    _retryTimer ??= Timer.periodic(const Duration(seconds: 20), (_) {
      if (_online) _retryPendingLogout();
      if (_pending > 0 && _online && !_flushing) flush();
    });
  }

  /// إلغاء جلسة خرج معلّق (الـ refresh token القديم) — best-effort، ما
  /// بيرميش ولا بيعطّل حاجة. آمن وهو متسجّل دخول برضه (مفيش طلب معلّق).
  void _retryPendingLogout() {
    unawaited(AppSession.instance.retryPendingLogout());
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
          // 4xx = the operation can never succeed (bad data) → drop it.
          // 5xx = transient server error → stop and retry later.
          if (e.statusCode >= 500) break;
          await _store.deleteQueued(w.id);
        } catch (_) {
          break;
        }
      }
    } finally {
      _flushing = false;
      await _refreshPending();
    }
  }

  /// تنزيل أولي/دلتا للصفوف في القاعدة المحلية (Offline Phase B).
  ///
  /// `full: true` يعيد التنزيل من الصفر (بعد تغيير الشركة أو فشل مؤكد)؛
  /// غير كده بيكمّل من المؤشر المحفوظ. بترجع `null` لو مفيش شركة/شبكة أو
  /// لو فيه مزامنة شغالة بالفعل.
  Future<SyncResult?> refresh({bool full = false}) async {
    final companyId = AppSession.instance.companyId;
    if (companyId == null || !_online || _syncing) return null;
    _syncing = true;
    notifyListeners();
    try {
      final api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
      final engine = OfflineSync(
        fetch: (cid, cursor, limit) async => SyncPage.fromResponse(
          await api.syncPull(cid, cursor: cursor, limit: limit),
        ),
        sink: _store,
      );
      final result = await engine.pull(companyId, full: full);
      _lastSyncAt = DateTime.now();
      return result;
    } catch (_) {
      // شبكة/تخزين: المؤشر اتحفظ لآخر صفحة اتكتبت فعلًا، فنعيد المحاولة
      // في الدورة أو الفتحة الجاية بدون أي فقد.
      return null;
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _retryTimer?.cancel();
    super.dispose();
  }
}

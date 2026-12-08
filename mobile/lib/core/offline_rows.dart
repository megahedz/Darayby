/// Offline Phase B — تنزيل أولي + دلتا إلى قاعدة محلية.
///
/// السيرفر (Patch 12 Phase A) بيعرض `GET /companies/{id}/sync/pull`:
/// كل صف اتغيّر بعد `cursor`، مع أطفاله المتداخلين، و`has_more` لما الصفحة
/// تكون مليانة. هنا الجزء اللي على الجهاز:
///
///   * [SyncPage] — تحليل رد السيرفر بدون أي HTTP (قابل للاختبار)،
///   * [RowSink] — المكان اللي بنكتب فيه (تنفيذه في LocalStore)،
///   * [OfflineSync] — حلقة الصفحات: تكتب الصفوف ثم المؤشر، فلو الاتصال قطع
///     في نص التنزيل المرة الجاية تكمّل من آخر صفحة اتكتبت بالفعل.
///
/// **قاعدة أمان:** المؤشر بيتحفظ بعد كتابة صفحته بس. لو الكتابة فشلت (مساحة
/// ممتلئة/قاعدة مقفولة) المؤشر ما بيتقدّرش، فمفيش صفحة «اتخطّت» وضاعت.
library;

/// صف واحد من المزامنة: الكيان + المعرّف + الحمولة كما وصلت من السيرفر.
class OfflineRow {
  const OfflineRow({required this.entity, required this.id, required this.payload});

  final String entity;
  final int id;
  final Map<String, dynamic> payload;

  static OfflineRow? fromPayload(String entity, Map<String, dynamic> payload) {
    final id = payload['id'];
    if (id is! int) return null;
    return OfflineRow(entity: entity, id: id, payload: payload);
  }

  bool get isDeleted =>
      payload['deleted_at'] != null ||
      payload['status'] == 'cancelled' ||
      payload['is_deleted'] == true;
}

/// صفحة واحدة من `/sync/pull`.
class SyncPage {
  const SyncPage({
    required this.cursor,
    required this.nextCursor,
    required this.hasMore,
    required this.role,
    required this.entities,
    required this.snapshots,
    required this.lookups,
  });

  /// المؤشر اللي الصفحة دي بدأت منه (للسجل فقط).
  final String cursor;
  final String nextCursor;
  final bool hasMore;
  final String role;

  /// اسم الكيان → صفوفه. صفوف محذوفة (tombstones) بتيجي عادية بـ`deleted_at`.
  final Map<String, List<Map<String, dynamic>>> entities;
  final Map<String, dynamic> snapshots;
  final Map<String, dynamic>? lookups;

  factory SyncPage.fromResponse(Map<String, dynamic> body) {
    final entities = <String, List<Map<String, dynamic>>>{};
    final rawEntities = body['entities'];
    if (rawEntities is Map) {
      rawEntities.forEach((key, value) {
        if (value is! List) return;
        final rows = <Map<String, dynamic>>[];
        for (final row in value) {
          if (row is Map) {
            rows.add(row.map((k, v) => MapEntry(k.toString(), v)));
          }
        }
        if (rows.isNotEmpty) entities[key.toString()] = rows;
      });
    }
    final rawSnapshots = body['snapshots'];
    final rawLookups = body['lookups'];
    return SyncPage(
      cursor: '${body['cursor'] ?? '0'}',
      nextCursor: '${body['next_cursor'] ?? body['cursor'] ?? '0'}',
      hasMore: body['has_more'] == true,
      role: '${body['role'] ?? 'owner'}',
      entities: entities,
      snapshots: rawSnapshots is Map
          ? rawSnapshots.map((k, v) => MapEntry(k.toString(), v))
          : const {},
      lookups: rawLookups is Map
          ? rawLookups.map((k, v) => MapEntry(k.toString(), v))
          : null,
    );
  }

  /// كل الصفوف في الصفحة (للعدّ/السجل).
  Iterable<OfflineRow> get rows sync* {
    for (final entry in entities.entries) {
      for (final payload in entry.value) {
        final row = OfflineRow.fromPayload(entry.key, payload);
        if (row != null) yield row;
      }
    }
  }
}

/// المكان اللي المزامنة بتكتب فيه. تنفيذه الحقيقي في `LocalStore`.
abstract class RowSink {
  Future<void> upsertRows(String entity, List<Map<String, dynamic>> rows);
  Future<void> saveSnapshots(Map<String, dynamic> snapshots);
  Future<String?> readMeta(String key);
  Future<void> saveMeta(String key, String value);
}

class OfflineSyncException implements Exception {
  OfflineSyncException(this.message);
  final String message;
  @override
  String toString() => message;
}

class SyncResult {
  const SyncResult({
    required this.pages,
    required this.rows,
    required this.cursor,
  });

  final int pages;
  final int rows;
  final String cursor;

  @override
  String toString() => 'SyncResult(pages=$pages, rows=$rows, cursor=$cursor)';
}

/// حلقة تنزيل كاملة (أولى أو دلتا) فوق أي [RowSink].
class OfflineSync {
  OfflineSync({
    required this.fetch,
    required this.sink,
    this.limit = 100,
    this.maxPages = 200,
  });

  /// (companyId, cursor, limit) → صفحة. الاختبارات بتحقن نسخة وهمية.
  final Future<SyncPage> Function(int companyId, String cursor, int limit) fetch;
  final RowSink sink;
  final int limit;
  final int maxPages;

  static String cursorKey(int companyId) => 'sync.cursor.$companyId';

  /// تنزيل من مؤشر الشركة المحفوظ، أو من الصفر لو [full] = true.
  Future<SyncResult> pull(int companyId, {bool full = false}) async {
    var cursor =
        full ? '0' : (await sink.readMeta(cursorKey(companyId)) ?? '0');
    var pages = 0;
    var rows = 0;
    while (true) {
      final page = await fetch(companyId, cursor, limit);
      for (final entry in page.entities.entries) {
        await sink.upsertRows(entry.key, entry.value);
        rows += entry.value.length;
      }
      if (page.snapshots.isNotEmpty) {
        await sink.saveSnapshots(page.snapshots);
      }
      // المؤشر بعد الكتابة: لو upsert رمى، المؤشر يفضل مكانه ونعيد الصفحة.
      await sink.saveMeta(cursorKey(companyId), page.nextCursor);
      cursor = page.nextCursor;
      pages++;
      if (!page.hasMore) break;
      if (pages >= maxPages) {
        throw OfflineSyncException(
          'المزامنة طالت أكثر من $maxPages صفحة — أعد المحاولة لاحقًا.',
        );
      }
    }
    return SyncResult(pages: pages, rows: rows, cursor: cursor);
  }
}

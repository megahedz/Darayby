import 'package:flutter_test/flutter_test.dart';
import 'package:hesabatak/core/offline_rows.dart';

/// مخزن في الذاكرة — نفس عقد RowSink اللي LocalStore بينفّذه.
class _MemorySink implements RowSink {
  final Map<String, Map<int, Map<String, dynamic>>> rows = {};
  final Map<String, String> meta = {};
  final Map<String, dynamic> snapshots = {};
  bool failOnEntity = false;
  String? failOn;

  @override
  Future<void> upsertRows(String entity, List<Map<String, dynamic>> items) async {
    if (failOnEntity && entity == failOn) {
      throw StateError('disk full');
    }
    final store = rows.putIfAbsent(entity, () => {});
    for (final row in items) {
      final id = row['id'];
      if (id is int) store[id] = row;
    }
  }

  @override
  Future<void> saveSnapshots(Map<String, dynamic> incoming) async {
    snapshots.addAll(incoming);
  }

  @override
  Future<String?> readMeta(String key) async => meta[key];

  @override
  Future<void> saveMeta(String key, String value) async => meta[key] = value;
}

Map<String, dynamic> _page({
  required String cursor,
  required String next,
  bool hasMore = false,
  Map<String, dynamic>? entities,
  Map<String, dynamic>? snapshots,
}) =>
    {
      'server_time': '2026-01-01T00:00:00Z',
      'cursor': cursor,
      'next_cursor': next,
      'has_more': hasMore,
      'role': 'owner',
      'entities': entities ?? const {},
      'snapshots': snapshots ?? const {},
      if (cursor == '0') 'lookups': {'currencies': <String>[]},
    };

void main() {
  group('SyncPage', () {
    test('يحلّل الصفوف والأطفال المتداخلين ويحتفظ بالـtombstones', () {
      final page = SyncPage.fromResponse(_page(
        cursor: '0',
        next: '42',
        hasMore: true,
        entities: {
          'customers': [
            {'id': 7, 'name': 'عميل', 'change_seq': 10},
            {'id': 8, 'name': 'محذوف', 'deleted_at': '2026-01-01T00:00:00Z'},
          ],
          'sales_invoices': [
            {
              'id': 3,
              'customer_id': 7,
              'items': [
                {'id': 30, 'amount': '100.00'},
              ],
            },
          ],
        },
        snapshots: {'notifications': {'unread': 2}},
      ));

      expect(page.cursor, '0');
      expect(page.nextCursor, '42');
      expect(page.hasMore, isTrue);
      expect(page.role, 'owner');
      expect(page.entities['customers'], hasLength(2));
      expect(page.entities['sales_invoices']!.first['items'], hasLength(1));
      expect(page.snapshots['notifications'], {'unread': 2});
      expect(page.lookups, isNotNull);
      expect(page.rows.map((r) => r.id), containsAll(<int>[7, 8, 3]));
      expect(page.rows.firstWhere((r) => r.id == 8).isDeleted, isTrue);
      expect(page.rows.firstWhere((r) => r.id == 3).isDeleted, isFalse);
    });

    test('يتجاهل الكيانات غير القائمة والصفوف بلا id رقمي', () {
      final page = SyncPage.fromResponse({
        'entities': {
          'customers': [
            {'id': 1},
            {'id': 'not-a-number'},
            'garbage',
          ],
          'broken': 'not-a-list',
        },
        'next_cursor': '5',
      });
      expect(page.entities.keys, ['customers']);
      // الحمولات بتوصل كما هي؛ الفلترة على مستوى الصف في `page.rows`
      // وفي `upsertRows` (كل صف مالوش id رقمي بيتخطّى).
      expect(page.entities['customers'], hasLength(2));
      expect(page.rows.map((r) => r.id), [1]);
      expect(page.nextCursor, '5');
      expect(page.hasMore, isFalse);
    });
  });

  group('OfflineSync', () {
    test('التنزيل الأول يمشي على كل الصفحات ويحفظ آخر مؤشر', () async {
      final sink = _MemorySink();
      final calls = <String>[];
      final pages = {
        '0': _page(
          cursor: '0',
          next: '2',
          hasMore: true,
          entities: {
            'customers': [
              {'id': 1, 'name': 'أ'},
            ],
          },
          snapshots: {'notifications': {'unread': 1}},
        ),
        '2': _page(
          cursor: '2',
          next: '9',
          entities: {
            'customers': [
              {'id': 2, 'name': 'ب'},
            ],
            'suppliers': [
              {'id': 5, 'name': 'مورد'},
            ],
          },
        ),
      };
      final engine = OfflineSync(
        limit: 2,
        fetch: (companyId, cursor, limit) async {
          calls.add(cursor);
          expect(companyId, 4);
          expect(limit, 2);
          return SyncPage.fromResponse(pages[cursor]!);
        },
        sink: sink,
      );

      final result = await engine.pull(4);

      expect(calls, ['0', '2']);
      expect(result.pages, 2);
      expect(result.rows, 3);
      expect(result.cursor, '9');
      expect(sink.meta[OfflineSync.cursorKey(4)], '9');
      expect(sink.rows['customers']!.keys, containsAll(<int>[1, 2]));
      expect(sink.rows['suppliers']![5]!['name'], 'مورد');
      expect(sink.snapshots['notifications'], {'unread': 1});
    });

    test('الفتحة التانية تكمّل من المؤشر المحفوظ', () async {
      final sink = _MemorySink()
        ..meta[OfflineSync.cursorKey(4)] = '9';
      final started = <String>[];
      final engine = OfflineSync(
        fetch: (companyId, cursor, limit) async {
          started.add(cursor);
          return SyncPage.fromResponse(_page(cursor: cursor, next: '10'));
        },
        sink: sink,
      );

      await engine.pull(4);
      expect(started, ['9']);
      expect(sink.meta[OfflineSync.cursorKey(4)], '10');
    });

    test('full يعيد التنزيل من الصفر رغم وجود مؤشر', () async {
      final sink = _MemorySink()
        ..meta[OfflineSync.cursorKey(4)] = '99';
      final started = <String>[];
      final engine = OfflineSync(
        fetch: (companyId, cursor, limit) async {
          started.add(cursor);
          return SyncPage.fromResponse(_page(cursor: cursor, next: '1'));
        },
        sink: sink,
      );

      await engine.pull(4, full: true);
      expect(started, ['0']);
    });

    test('لو الكتابة فشلت المؤشر ما بيتقدّمش (مفيش صفحة تضيع)', () async {
      final sink = _MemorySink();
      var pageNo = 0;
      final engine = OfflineSync(
        fetch: (companyId, cursor, limit) async {
          pageNo += 1;
          if (pageNo == 1) {
            return SyncPage.fromResponse(_page(
              cursor: cursor,
              next: '3',
              hasMore: true,
              entities: {
                'customers': [
                  {'id': 1},
                ],
              },
            ));
          }
          sink.failOnEntity = true;
          sink.failOn = 'customers';
          return SyncPage.fromResponse(_page(
            cursor: cursor,
            next: '4',
            entities: {
              'customers': [
                {'id': 2},
              ],
            },
          ));
        },
        sink: sink,
      );

      await expectLater(engine.pull(4), throwsA(isA<StateError>()));
      expect(sink.meta[OfflineSync.cursorKey(4)], '3',
          reason: 'المؤشر يفضل على آخر صفحة اتكتبت فعلًا');
      expect(sink.rows['customers']!.keys, [1]);
    });

    test('صفحة فاضية ما بتغيّرش المؤشر', () async {
      final sink = _MemorySink()
        ..meta[OfflineSync.cursorKey(4)] = '77';
      final engine = OfflineSync(
        fetch: (companyId, cursor, limit) async =>
            SyncPage.fromResponse(_page(cursor: cursor, next: '77')),
        sink: sink,
      );

      final result = await engine.pull(4);
      expect(result.rows, 0);
      expect(result.pages, 1);
      expect(sink.meta[OfflineSync.cursorKey(4)], '77');
    });

    test('حماية من حلقة لا نهائية في has_more', () async {
      final sink = _MemorySink();
      final engine = OfflineSync(
        maxPages: 3,
        fetch: (companyId, cursor, limit) async => SyncPage.fromResponse(
          _page(cursor: cursor, next: cursor, hasMore: true),
        ),
        sink: sink,
      );

      await expectLater(engine.pull(4), throwsA(isA<OfflineSyncException>()));
    });
  });
}

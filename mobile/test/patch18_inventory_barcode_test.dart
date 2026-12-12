// البند 18 — المخزون والباركود في الشاشة:
//  1) الباركود يظهر في قائمة الأصناف.
//  2) البحث بالباركود/الاسم والفلتر «تحت حد الطلب» يقلّلوا النتائج.
//  3) إضافة صنف بباركود تبعت الباركود للسيرفر.
//  4) تعديل صنف يبعت PATCH بالباركود الجديد.
//
// البيانات وهمية من MockClient — الغرض سلوك الشاشة مش الحسابات.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/app_config.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/inventory/inventory_screen.dart';
import 'package:hesabatak/ui/app_theme_scope.dart';
import 'package:hesabatak/ui/theme.dart';

const _companyId = 31;

Map<String, dynamic> _product({
  required int id,
  required String name,
  String? sku,
  String? barcode,
  String stock = '10',
  String minimum = '0',
}) =>
    {
      'id': id,
      'name': name,
      'sku': sku,
      'barcode': barcode,
      'unit': 'قطعة',
      'description': null,
      'purchase_price': '5.00',
      'selling_price': '10.00',
      'current_stock': stock,
      'minimum_stock': minimum,
    };

http.Client _fakeServer(
  List<Map<String, dynamic>> products, {
  void Function(Map<String, String> query)? onCreate,
  void Function(String body)? onPatch,
}) =>
    MockClient((request) async {
      final path = request.url.path;
      if (request.method == 'POST' && path.endsWith('/products')) {
        onCreate?.call(request.url.queryParameters);
        return http.Response(jsonEncode({'id': 99, 'name': 'جديد'}), 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      if (request.method == 'PATCH') {
        onPatch?.call(request.body);
        return http.Response(
            jsonEncode(products.first), 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      if (path.endsWith('/settings')) {
        return http.Response('{"catalog_mode":false}', 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      return http.Response(jsonEncode(products), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });

Widget _host() => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      builder: (context, child) =>
          AppThemeScope(child: child ?? const SizedBox.shrink()),
      locale: const Locale('ar', 'EG'),
      home: const Directionality(
        textDirection: TextDirection.rtl,
        child: InventoryScreen(),
      ),
    );

Future<void> _run(
  WidgetTester tester,
  List<Map<String, dynamic>> products, {
  void Function(Map<String, String> query)? onCreate,
  void Function(String body)? onPatch,
  required Future<void> Function() body,
}) async {
  tester.view.physicalSize = const Size(1000, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await http.runWithClient(() async {
    await tester.pumpWidget(_host());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    await body();
  }, () => _fakeServer(products, onCreate: onCreate, onPatch: onPatch));
}

List<Map<String, dynamic>> _twoProducts() => [
      _product(id: 1, name: 'قهوة', sku: 'COF-1', barcode: '700001',
          stock: '10', minimum: '2'),
      _product(id: 2, name: 'سكر', sku: 'SUG-1', barcode: '700002',
          stock: '1', minimum: '3'),
    ];

void main() {
  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    final session = AppSession.instance;
    if (session.companyId == null) {
      try {
        await session.setActiveCompany(id: _companyId, name: 'شركة المخزون');
      } catch (_) {}
    }
    expect(AppConfig.companyId, _companyId);
  });

  testWidgets('الباركود ظاهر والبحث بالباركود يفلتر', (tester) async {
    await _run(tester, _twoProducts(), body: () async {
      expect(find.textContaining('باركود: 700001'), findsOneWidget);
      expect(find.textContaining('باركود: 700002'), findsOneWidget);

      await tester.enterText(
          find.byKey(const Key('inventory-search')), '700002');
      await tester.pumpAndSettle();

      expect(find.text('قهوة'), findsNothing);
      expect(find.text('سكر'), findsOneWidget);
      expect(find.text('1 من 2'), findsOneWidget);
    });
  });

  testWidgets('فلتر «تحت حد الطلب» يعرض الناقص فقط', (tester) async {
    await _run(tester, _twoProducts(), body: () async {
      await tester.tap(find.byKey(const Key('inventory-low-filter')));
      await tester.pumpAndSettle();

      expect(find.text('قهوة'), findsNothing);
      expect(find.text('سكر'), findsOneWidget);
    });
  });

  testWidgets('إضافة صنف بباركود تبعت الباركود للسيرفر', (tester) async {
    Map<String, String>? sent;
    await _run(tester, _twoProducts(), onCreate: (q) => sent = q,
        body: () async {
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();

      final nameField = find
          .ancestor(
              of: find.text('اسم الصنف *'), matching: find.byType(TextField))
          .first;
      await tester.enterText(nameField, 'شاي');
      await tester.enterText(
          find.byKey(const Key('product-barcode-field')), '6221031088421');
      await tester.tap(find.text('حفظ الصنف'));
      await tester.pumpAndSettle();

      expect(sent?['barcode'], '6221031088421');
      expect(sent?['name'], 'شاي');
    });
  });

  testWidgets('تعديل الصنف يبعت PATCH بالباركود الجديد', (tester) async {
    String? patchBody;
    await _run(tester, _twoProducts(), onPatch: (b) => patchBody = b,
        body: () async {
      await tester.tap(find.byKey(const Key('product-tile-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('product-edit-barcode')), findsOneWidget);

      await tester.enterText(
          find.byKey(const Key('product-edit-barcode')), '888888');
      await tester.tap(find.byKey(const Key('product-edit-save')));
      await tester.pumpAndSettle();

      expect(patchBody, isNotNull);
      expect(jsonDecode(patchBody!)['barcode'], '888888');
    });
  });
}

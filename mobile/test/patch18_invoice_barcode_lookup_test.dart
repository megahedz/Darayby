// البند 18 — باركود مش موجود في الأصناف المحمّلة:
// فاتورتا البيع والشراء لازم تسألا السيرفر `/products/by-barcode/{code}`
// قبل ما تعتبرا الكود صنفًا جديدًا، وتاخدا الاسم والسعر من الرد.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/app_config.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/invoices/purchase_invoice_screen.dart';
import 'package:hesabatak/features/invoices/sales_invoice_screen.dart';
import 'package:hesabatak/ui/app_theme_scope.dart';
import 'package:hesabatak/ui/theme.dart';

const _companyId = 41;
const _barcode = '6221031088421';

final _localProduct = {
  'id': 1,
  'name': 'صنف محمّل',
  'sku': null,
  'barcode': '1111',
  'unit': 'قطعة',
  'description': null,
  'purchase_price': '5',
  'selling_price': '10',
  'current_stock': '3',
  'minimum_stock': '0',
};

final _serverProduct = {
  'id': 7,
  'name': 'صنف من السيرفر',
  'sku': null,
  'barcode': _barcode,
  'unit': 'كرتونة',
  'description': null,
  'purchase_price': '20',
  'selling_price': '30',
  'current_stock': '9',
  'minimum_stock': '1',
};

http.Client _fakeServer(List<String> barcodePaths) => MockClient((request) async {
      final path = request.url.path;
      String body = '{}';
      if (path.contains('/products/by-barcode/')) {
        barcodePaths.add(path);
        final code = path.split('/').last;
        body = jsonEncode(code == _barcode ? _serverProduct : null);
        if (code != _barcode) {
          return http.Response('{"detail":"لا يوجد صنف بالباركود ده."}', 404,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }
      } else if (path.endsWith('/products')) {
        body = jsonEncode([_localProduct]);
      } else if (path.endsWith('/customers') ||
          path.endsWith('/suppliers')) {
        body = '[]';
      }
      return http.Response(body, 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });

Widget _host(Widget screen) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      builder: (context, child) =>
          AppThemeScope(child: child ?? const SizedBox.shrink()),
      locale: const Locale('ar', 'EG'),
      home: Directionality(textDirection: TextDirection.rtl, child: screen),
    );

Future<void> _runInvoice(
  WidgetTester tester,
  Widget screen, {
  required List<String> barcodePaths,
  required Future<void> Function() body,
}) async {
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await http.runWithClient(() async {
    await tester.pumpWidget(_host(screen));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    await body();
  }, () => _fakeServer(barcodePaths));
}

Future<void> _enterBarcode(WidgetTester tester) async {
  await tester.enterText(find.byKey(const Key('invoice-item-name')), _barcode);
  // 400ms مؤقت ثم الطلب، ثم تحديث الحقل من رد السيرفر.
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pumpAndSettle();
}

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
        await session.setActiveCompany(id: _companyId, name: 'شركة الفواتير');
      } catch (_) {}
    }
    expect(AppConfig.companyId, _companyId);
  });

  testWidgets('فاتورة البيع تطلب الباركود من السيرفر وتاخد الصنف',
      (tester) async {
    final paths = <String>[];
    await _runInvoice(tester, const SalesInvoiceScreen(),
        barcodePaths: paths, body: () async {
      await _enterBarcode(tester);

      expect(paths,
          contains('/companies/$_companyId/products/by-barcode/$_barcode'));
      final field =
          tester.widget<TextField>(find.byKey(const Key('invoice-item-name')));
      expect(field.controller?.text, 'صنف من السيرفر');
      expect(find.text('صنف من السيرفر'), findsWidgets);
    });
  });

  testWidgets('فاتورة الشراء تطلب الباركود من السيرفر وتاخد الصنف',
      (tester) async {
    final paths = <String>[];
    await _runInvoice(tester, const PurchaseInvoiceScreen(),
        barcodePaths: paths, body: () async {
      await _enterBarcode(tester);

      expect(paths,
          contains('/companies/$_companyId/products/by-barcode/$_barcode'));
      final field =
          tester.widget<TextField>(find.byKey(const Key('invoice-item-name')));
      expect(field.controller?.text, 'صنف من السيرفر');
    });
  });

  testWidgets('الباركود الموجود محليًا ما يبعتش طلب للسيرفر', (tester) async {
    final paths = <String>[];
    await _runInvoice(tester, const SalesInvoiceScreen(),
        barcodePaths: paths, body: () async {
      await tester.enterText(
          find.byKey(const Key('invoice-item-name')), '1111');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();

      expect(paths, isEmpty);
    });
  });
}

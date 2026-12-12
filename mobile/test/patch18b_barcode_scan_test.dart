// البند 18-B — المسح: منطق المسح المتتابع، وتحويل الكود لصنف موجود أو جديد.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/app_config.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/inventory/barcode_scan.dart';
import 'package:hesabatak/features/inventory/inventory_screen.dart';
import 'package:hesabatak/ui/app_theme_scope.dart';
import 'package:hesabatak/ui/theme.dart';

const _companyId = 61;

Map<String, dynamic> _product(int id, String name, String barcode) => {
      'id': id,
      'name': name,
      'sku': null,
      'barcode': barcode,
      'unit': 'قطعة',
      'description': '',
      'purchase_price': '10.00',
      'selling_price': '15.00',
      'current_stock': '5.000',
      'minimum_stock': '0.000',
    };

Future<void> _run(
  WidgetTester tester, {
  required Future<List<String>> Function() scanner,
  required Future<void> Function() body,
}) async {
  tester.view.physicalSize = const Size(1000, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await http.runWithClient(() async {
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      builder: (context, child) =>
          AppThemeScope(child: child ?? const SizedBox.shrink()),
      locale: const Locale('ar', 'EG'),
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: InventoryScreen(scanner: scanner),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    await body();
  }, () => MockClient((request) async {
    if (request.url.path.endsWith('/products')) {
      return http.Response(
          jsonEncode([_product(1, 'ورق A4', '6221031088421')]), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }
    return http.Response(jsonEncode({'catalog_mode': false}), 200,
        headers: {'content-type': 'application/json; charset=utf-8'});
  }));
}

void main() {
  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    try {
      await AppSession.instance.setActiveCompany(id: _companyId, name: 'شركة المسح');
    } catch (_) {}
    expect(AppConfig.companyId, _companyId);
  });

  test('المسح المتتابع: نفس الكود مرة واحدة، وكود تاني ينضاف', () {
    var now = DateTime(2026, 1, 1, 12);
    final buffer = ScanBuffer(now: () => now);

    expect(buffer.add('6221031088421'), isTrue);
    expect(buffer.add('6221031088421'), isFalse, reason: 'نفس الكود بسرعة');
    expect(buffer.codes, ['6221031088421']);

    expect(buffer.add('111222333'), isTrue);
    expect(buffer.codes.length, 2);

    // بعد نافذة التهدئة نفس الكود يتقبل تاني (مسح متتابع جديد).
    now = now.add(const Duration(seconds: 3));
    expect(buffer.add('6221031088421'), isTrue);
    expect(buffer.codes.length, 3);

    buffer.remove('111222333');
    expect(buffer.codes.contains('111222333'), isFalse);
  });

  test('التحقق من شكل الكود زي السيرفر', () {
    expect(isValidBarcode('6221031088421'), isTrue);
    expect(isValidBarcode('ABC-123'), isTrue);
    expect(isValidBarcode(' 6221031088421 '), isTrue);
    expect(isValidBarcode('12'), isFalse);
    expect(isValidBarcode('باركود'), isFalse);
    expect(isValidBarcode(''), isFalse);
  });

  testWidgets('كود معروف يفتح تعديل الصنف', (tester) async {
    await _run(tester, scanner: () async => ['6221031088421'], body: () async {
      await tester.tap(find.byKey(const Key('inventory-scan')));
      await tester.pumpAndSettle();
      expect(find.text('تعديل صنف'), findsOneWidget);
    });
  });

  testWidgets('كود غير معروف يفتح صنف جديد بالباركود جاهزًا', (tester) async {
    await _run(tester, scanner: () async => ['999888777666'], body: () async {
      await tester.tap(find.byKey(const Key('inventory-scan')));
      await tester.pumpAndSettle();

      expect(find.text('صنف جديد من الباركود'), findsOneWidget);
      final field = tester.widget<TextField>(
          find.byKey(const Key('product-barcode-field')));
      expect(field.controller?.text, '999888777666');
      expect(find.textContaining('مش مسجّل'), findsOneWidget);
    });
  });
}

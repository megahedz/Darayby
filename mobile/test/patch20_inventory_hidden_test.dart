// البند 20-5: إيقاف المخزون يخفي الكميات وتقارير المخزون من الشاشات.
//
// البيانات وهمية من MockClient — الغرض إثبات الإخفاء في الواجهة،
// واختبار الـ backend (test_inventory_hidden_patch20) بيثبت أن القيود
// والأرصدة ما اتأثرتش.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/app_config.dart';
import 'package:hesabatak/core/company_features.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/inventory/inventory_screen.dart';
import 'package:hesabatak/features/reports/reports_screen.dart';
import 'package:hesabatak/ui/app_theme_scope.dart';
import 'package:hesabatak/ui/theme.dart';

const _companyId = 77;

Map<String, dynamic> _settings({required bool catalog}) => {
      'id': _companyId,
      'name': 'شركة الإخفاء',
      'catalog_mode': catalog,
      'inventory_enabled': !catalog,
      'vat_registered': false,
      'vat_enabled': false,
      'vat_rate': '0',
      'inventory_value': '2000.00',
    };

final _products = [
  {
    'id': 1,
    'name': 'محرك مياه',
    'unit': 'قطعة',
    'sku': 'ENG-1',
    'barcode': '',
    'description': '',
    'purchase_price': '2000.00',
    'selling_price': '3000.00',
    'current_stock': '7.000',
    'minimum_stock': '2.000',
  },
];

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  required bool catalog,
}) async {
  tester.view.physicalSize = const Size(390, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await http.runWithClient(() async {
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      builder: (context, inner) =>
          AppThemeScope(child: inner ?? const SizedBox.shrink()),
      locale: const Locale('ar', 'EG'),
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: child,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
  }, () => MockClient((request) async {
    final path = request.url.path;
    if (path.endsWith('/settings')) {
      return http.Response(jsonEncode(_settings(catalog: catalog)), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }
    if (path.endsWith('/products')) {
      return http.Response(jsonEncode(_products), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }
    return http.Response(jsonEncode({'rows': [], 'totals': {'total': '0.00', 'stock_value': '0.00'}}), 200,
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
      await AppSession.instance.setActiveCompany(id: _companyId, name: 'شركة الإخفاء');
    } catch (_) {}
    expect(AppConfig.companyId, _companyId);
  });

  tearDown(() => CompanyFeatures.instance.reset());

  testWidgets('المخزون متوقف: مفيش كميات ولا جرد ولا حركة مخزون في الأصناف',
      (tester) async {
    CompanyFeatures.instance.reset(inventoryEnabled: false, catalogMode: true);
    await _pump(tester, const InventoryScreen(), catalog: true);

    expect(find.text('تعريف فقط — بدون جرد كميات'), findsOneWidget);
    // الكميات وقيمة المخزون مش ظاهرة في صف الصنف.
    expect(find.textContaining('الرصيد:'), findsNothing);
    expect(find.textContaining('القيمة:'), findsNothing);
    // أزرار الجرد وحركة المخزون وفلتر حد الطلب اتخفوا.
    expect(find.byKey(const Key('inventory-stocktake')), findsNothing);
    expect(find.byKey(const Key('inventory-movements')), findsNothing);
    expect(find.byKey(const Key('inventory-low-filter')), findsNothing);
    // الصنف نفسه لسه ظاهر (تعريف فقط).
    expect(find.text('محرك مياه'), findsOneWidget);
  });

  testWidgets('المخزون شغّال: الكميات والأزرار بترجع', (tester) async {
    await _pump(tester, const InventoryScreen(), catalog: false);

    expect(find.textContaining('الرصيد:'), findsOneWidget);
    expect(find.byKey(const Key('inventory-stocktake')), findsOneWidget);
    expect(find.byKey(const Key('inventory-movements')), findsOneWidget);
    expect(find.byKey(const Key('inventory-low-filter')), findsOneWidget);
  });

  testWidgets('تبويب الأصناف في التقارير بيتخفي مع المخزون', (tester) async {
    CompanyFeatures.instance.reset(inventoryEnabled: false, catalogMode: true);
    await _pump(tester, const ReportsScreen(), catalog: true);
    expect(find.text('المبيعات'), findsOneWidget);
    expect(find.text('الأصناف'), findsNothing);

    // رجوع المخزون يرجّع التبويب.
    CompanyFeatures.instance.reset(inventoryEnabled: true, catalogMode: false);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('الأصناف'), findsOneWidget);
    // التقارير بتؤجل الجلب لفة واحدة — نسيبها تخلص قبل نهاية الاختبار.
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
  });
}

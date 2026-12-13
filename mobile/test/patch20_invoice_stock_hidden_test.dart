// البند 20-5: كميات المخزون ومفتاح «يدخل المخزون» بيختفوا من الفواتير
// لما المخزون يتوقف.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/app_config.dart';
import 'package:hesabatak/core/company_features.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/invoices/sales_invoice_screen.dart';
import 'package:hesabatak/features/operations/quick_actions_sheet.dart';
import 'package:hesabatak/ui/app_theme_scope.dart';
import 'package:hesabatak/ui/theme.dart';

const _companyId = 78;

final _products = [
  {
    'id': 1,
    'name': 'محرك مياه',
    'unit': 'قطعة',
    'sku': 'ENG-1',
    'barcode': '',
    'purchase_price': '2000.00',
    'selling_price': '3000.00',
    'current_stock': '7.000',
    'minimum_stock': '2.000',
  },
];

Map<String, dynamic> _settings({required bool catalog}) => {
      'id': _companyId,
      'name': 'شركة الفواتير',
      'catalog_mode': catalog,
      'inventory_enabled': !catalog,
      'vat_registered': false,
      'vat_enabled': false,
      'vat_rate': '0',
    };

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  required bool catalog,
}) async {
  tester.view.physicalSize = const Size(900, 1400);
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
      home: Directionality(textDirection: TextDirection.rtl, child: child),
    ));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }, () => MockClient((request) async {
    final path = request.url.path;
    Object body;
    if (path.endsWith('/settings')) {
      body = _settings(catalog: catalog);
    } else if (path.endsWith('/products')) {
      body = _products;
    } else if (path.endsWith('/customers') || path.endsWith('/suppliers')) {
      body = [];
    } else {
      body = {'id': 1, 'invoice_number': 'INV-1'};
    }
    return http.Response(jsonEncode(body), 200,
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
      await AppSession.instance.setActiveCompany(id: _companyId, name: 'شركة الفواتير');
    } catch (_) {}
    expect(AppConfig.companyId, _companyId);
  });

  tearDown(() => CompanyFeatures.instance.reset());

  testWidgets('فاتورة البيع: رصيد الصنف ظاهر والمخزون شغّال', (tester) async {
    await _pump(tester, const SalesInvoiceScreen(), catalog: false);
    await tester.enterText(
        find.byKey(const Key('invoice-item-name')).first, 'محرك مياه');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('الرصيد:'), findsWidgets);
  });

  testWidgets('فاتورة البيع: رصيد الصنف بيتخفي والمخزون متوقف', (tester) async {
    CompanyFeatures.instance.reset(inventoryEnabled: false, catalogMode: true);
    await _pump(tester, const SalesInvoiceScreen(), catalog: true);
    await tester.enterText(
        find.byKey(const Key('invoice-item-name')).first, 'محرك مياه');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('الرصيد:'), findsNothing);
  });

  testWidgets('شراء سريع: مفتاح «يدخل المخزون» ظاهر والمخزون شغّال',
      (tester) async {
    await _pump(tester, const _QuickPurchaseHost(), catalog: false);
    await tester.tap(find.byKey(const Key('open-quick-purchase')));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(find.byKey(const Key('quick-goes-to-inventory')), findsOneWidget);
  });

  testWidgets('شراء سريع: مفتاح «يدخل المخزون» بيتخفي والمخزون متوقف',
      (tester) async {
    CompanyFeatures.instance.reset(inventoryEnabled: false, catalogMode: true);
    await _pump(tester, const _QuickPurchaseHost(), catalog: true);
    await tester.tap(find.byKey(const Key('open-quick-purchase')));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(find.byKey(const Key('quick-goes-to-inventory')), findsNothing);
    expect(find.text('بضاعة تُضاف إلى رصيد الأصناف'), findsNothing);
  });
}

class _QuickPurchaseHost extends StatelessWidget {
  const _QuickPurchaseHost();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          key: const Key('open-quick-purchase'),
          onPressed: () => showQuickActionSheet(
            context,
            action: 'شراء',
            onDone: () {},
          ),
          child: const Text('شراء'),
        ),
      ),
    );
  }
}

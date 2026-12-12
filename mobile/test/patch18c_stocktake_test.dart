// البند 18-C — الجرد بالباركود، المطابقة مع الأستاذ، وحركة المخزون.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/app_config.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/inventory/stock_movements_screen.dart';
import 'package:hesabatak/features/inventory/stocktake_screen.dart';
import 'package:hesabatak/ui/app_theme_scope.dart';
import 'package:hesabatak/ui/theme.dart';

const _companyId = 71;

Map<String, dynamic> _product() => {
      'id': 7,
      'name': 'ورق A4',
      'sku': null,
      'barcode': '6221031088421',
      'unit': 'قطعة',
      'description': '',
      'purchase_price': '10.00',
      'selling_price': '15.00',
      'current_stock': '10.000',
      'minimum_stock': '0.000',
    };

Map<String, dynamic> _recon({String difference = '0.00'}) => {
      'ledger_value': '100.00',
      'stock_value': '100.00',
      'difference': difference,
      'items': [],
    };

Future<void> _run(
  WidgetTester tester,
  Widget screen, {
  String? postBody,
  void Function(Map<String, dynamic> body)? onPost,
  String difference = '0.00',
  required Future<void> Function() body,
}) async {
  tester.view.physicalSize = const Size(1000, 1800);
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
      home: Directionality(textDirection: TextDirection.rtl, child: screen),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    await body();
  }, () => MockClient((request) async {
    final path = request.url.path;
    if (request.method == 'POST' && path.endsWith('/stocktake')) {
      final decoded = {
        'items_json': request.url.queryParameters['items_json'] ?? '[]',
      };
      onPost?.call(decoded);
      return http.Response(
          jsonEncode({
            'adjusted': 1,
            'unchanged': 0,
            'gain_value': '0.00',
            'loss_value': '20.00',
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }
    if (path.endsWith('/stock/reconciliation')) {
      return http.Response(jsonEncode(_recon(difference: difference)), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }
    if (path.endsWith('/reports/stock-movements')) {
      return http.Response(
          jsonEncode({
            'rows': [
              {
                'id': 2,
                'date': '2026-12-12',
                'product_id': 7,
                'name': 'ورق A4',
                'unit': 'قطعة',
                'kind': 'adjustment',
                'kind_label': 'تسوية جرد',
                'quantity': '3.000',
                'unit_cost': '10.00',
                'value': '30.00',
                'reference_type': 'stocktake',
              }
            ]
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }
    if (path.endsWith('/products')) {
      return http.Response(jsonEncode([_product()]), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }
    return http.Response('{}', 200,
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
      await AppSession.instance.setActiveCompany(id: _companyId, name: 'شركة الجرد');
    } catch (_) {}
    expect(AppConfig.companyId, _companyId);
  });

  testWidgets('الجرد: مسح كود يضيف الصنف والفرق يتطبق على السيرفر',
      (tester) async {
    Map<String, dynamic>? posted;
    await _run(
      tester,
      StocktakeScreen(scanner: () async => ['6221031088421']),
      onPost: (body) => posted = body,
      body: () async {
        expect(find.text('الرصيدين متطابقين'), findsOneWidget);
        expect(find.text('قيمة الأستاذ'), findsOneWidget);

        await tester.tap(find.byKey(const Key('stocktake-scan')));
        await tester.pumpAndSettle();
        expect(find.text('ورق A4'), findsOneWidget);

        await tester.enterText(
            find.byKey(const Key('stocktake-count-7')), '8');
        await tester.pumpAndSettle();
        expect(find.textContaining('الفرق -2'), findsOneWidget);

        await tester.tap(find.byKey(const Key('stocktake-apply')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('stocktake-confirm')));
        await tester.pumpAndSettle();

        expect(posted, isNotNull);
        final items = jsonDecode(posted!['items_json'] as String) as List;
        expect(items.single['product_id'], 7);
        expect(items.single['counted_qty'], '8.0');
      },
    );
  });

  testWidgets('فرق المطابقة يظهر باللون والرسالة', (tester) async {
    await _run(tester, const StocktakeScreen(), difference: '15.00',
        body: () async {
      expect(find.textContaining('فرق 15'), findsOneWidget);
    });
  });

  testWidgets('حركة المخزون تعرض التسوية بالاسم والكمية', (tester) async {
    await _run(tester, const StockMovementsScreen(), body: () async {
      expect(find.text('ورق A4'), findsOneWidget);
      expect(find.text('تسوية جرد'), findsOneWidget);
      expect(find.textContaining('30 ج.م'), findsOneWidget);
    });
  });
}

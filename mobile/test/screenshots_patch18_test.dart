// لقطات البند 18: شاشة الجرد (بعد مسح صنفين وكتابة كمية) وشاشة حركة المخزون.
//
// التشغيل: flutter test test/screenshots_patch18_test.dart --update-goldens
// الصور في test/goldens/ وتُستخدم في تقرير التغييرات.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/inventory/inventory_screen.dart';
import 'package:hesabatak/features/inventory/stock_movements_screen.dart';
import 'package:hesabatak/features/inventory/stocktake_screen.dart';
import 'package:hesabatak/ui/app_palette.dart';
import 'package:hesabatak/ui/app_theme_scope.dart';
import 'package:hesabatak/ui/theme.dart';

Future<void> _loadFont(String family, List<String> files) async {
  final loader = FontLoader(family);
  var added = false;
  for (final file in files) {
    if (!File(file).existsSync()) continue;
    loader.addFont(
        Future.value(ByteData.sublistView(File(file).readAsBytesSync())));
    added = true;
  }
  if (added) await loader.load();
}

Future<void> _loadFonts() async {
  await _loadFont('PlexArabic', const [
    'assets/fonts/ibm-plex-sans-arabic-regular.ttf',
    'assets/fonts/ibm-plex-sans-arabic-semibold.ttf',
    'assets/fonts/ibm-plex-sans-arabic-bold.ttf',
  ]);
  await _loadFont('PhosphorRegular', ['assets/fonts/phosphor/phosphor-regular.ttf']);
  await _loadFont('PhosphorDuotone', ['assets/fonts/phosphor/phosphor-duotone.ttf']);
  await _loadFont('PhosphorFill', ['assets/fonts/phosphor/phosphor-fill.ttf']);
}

Map<String, dynamic> _p(int id, String name, String barcode, String stock) => {
      'id': id,
      'name': name,
      'sku': null,
      'barcode': barcode,
      'unit': 'قطعة',
      'description': '',
      'purchase_price': '10.00',
      'selling_price': '15.00',
      'current_stock': stock,
      'minimum_stock': '3.000',
    };

http.Client _server() => MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/stock/reconciliation')) {
        return http.Response(
            jsonEncode({
              'ledger_value': '100.00',
              'stock_value': '85.00',
              'difference': '15.00',
              'items': [],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      if (path.endsWith('/reports/stock-movements')) {
        return http.Response(
            jsonEncode({
              'rows': [
                {
                  'id': 3, 'date': '2026-12-12', 'product_id': 2,
                  'name': 'حبر أسود', 'unit': 'قطعة', 'kind': 'adjustment',
                  'kind_label': 'تسوية جرد', 'quantity': '2.000',
                  'unit_cost': '25.00', 'value': '50.00',
                  'reference_type': 'stocktake',
                },
                {
                  'id': 2, 'date': '2026-12-11', 'product_id': 1,
                  'name': 'ورق A4', 'unit': 'قطعة', 'kind': 'purchase_in',
                  'kind_label': 'شراء', 'quantity': '10.000',
                  'unit_cost': '10.00', 'value': '100.00',
                  'reference_type': 'purchase',
                },
                {
                  'id': 1, 'date': '2026-12-10', 'product_id': 1,
                  'name': 'ورق A4', 'unit': 'قطعة', 'kind': 'sale_out',
                  'kind_label': 'بيع', 'quantity': '3.000',
                  'unit_cost': '10.00', 'value': '30.00',
                  'reference_type': 'sale',
                },
              ]
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      if (path.endsWith('/settings')) {
        return http.Response(jsonEncode({'catalog_mode': false}), 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      if (path.endsWith('/products')) {
        return http.Response(
            jsonEncode([
              _p(1, 'ورق A4', '6221031088421', '10.000'),
              _p(2, 'حبر أسود', '6221031088438', '4.000'),
            ]),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      return http.Response('{}', 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });

Future<void> _pump(WidgetTester tester, Widget child) async {
  AppColors.apply(AppPalette.light);
  if (AppSession.instance.companyId == null) {
    AppSession.instance.setActiveCompany(id: 1, name: 'شركة تجريبية');
  }
  tester.view.physicalSize = const Size(1000, 1100);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.light,
    builder: (context, child) =>
        AppThemeScope(child: child ?? const SizedBox.shrink()),
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: child,
    ),
  ));
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  setUpAll(() async {
    await _loadFonts();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
  });

  testWidgets('stocktake shot', (tester) async {
    await http.runWithClient(() async {
      await _pump(
          tester,
          StocktakeScreen(
              scanner: () async => ['6221031088421', '6221031088438']));
      await tester.pumpAndSettle();
      expect(find.text('قيمة الأستاذ'), findsOneWidget);
      await tester.tap(find.byKey(const Key('stocktake-scan')));
      await tester.pumpAndSettle();
      expect(find.text('ورق A4'), findsWidgets);
      expect(find.byKey(const Key('stocktake-count-1')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('stocktake-count-1')), '8');
      await tester.enterText(find.byKey(const Key('stocktake-count-2')), '6');
      await tester.pumpAndSettle();
      await expectLater(find.byType(StocktakeScreen),
          matchesGoldenFile('goldens/stocktake.png'));
    }, _server);
  });

  testWidgets('inventory shot', (tester) async {
    await http.runWithClient(() async {
      await _pump(tester, const InventoryScreen());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('inventory-scan')), findsOneWidget);
      await expectLater(find.byType(InventoryScreen),
          matchesGoldenFile('goldens/inventory-barcode.png'));
    }, _server);
  });

  testWidgets('movements shot', (tester) async {
    await http.runWithClient(() async {
      await _pump(tester, const StockMovementsScreen());
      await tester.pumpAndSettle();
      await expectLater(find.byType(StockMovementsScreen),
          matchesGoldenFile('goldens/stock-movements.png'));
    }, _server);
  });
}

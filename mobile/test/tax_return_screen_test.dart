// البند 20-4 تصحيح — TaxReturnScreen لا يرمي ParentData assertion
// (Expanded داخل SizedBox) عند عرض نموذج 41 على الموبايل.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/app_config.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/taxes/taxes_screen.dart';
import 'package:hesabatak/ui/app_theme_scope.dart';
import 'package:hesabatak/ui/theme.dart';

const _companyId = 11;

Map<String, dynamic> _preview() => {
      'return_key': 'wht-41',
      'label': 'نموذج 41 — الخصم والإضافة',
      'period': '2026-12',
      'columns': [
        {'code': 'SERIAL', 'label': 'المسلسل'},
        {'code': 'TAX_REGI_NUM', 'label': 'رقم التسجيل الضريبي'},
        {'code': 'TRNS_VAL', 'label': 'القيمة الاجمالية للتعامل'},
        {'code': 'WTHLD_AMT', 'label': 'المحصل لحساب الضريبة'},
      ],
      'rows': [
        ['', '987654321', '1000.00', '10.00'],
        ['', '123456789', '4500.00', '45.00'],
      ],
      'validations': <Map<String, dynamic>>[],
      'blocking': 0,
      'totals': {
        'rows': 2,
        'gross': '5500.00',
        'tax': '55.00',
        'withheld': '55.00',
      },
      'locked': false,
    };

void main() {
  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    await AppSession.instance.setActiveCompany(id: _companyId, name: 'شركة تجريبية');
  });

  for (final dark in [false, true]) {
    testWidgets('TaxReturnScreen wht-41 ${dark ? "dark" : "light"} — بدون exception',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dark ? AppTheme.dark : AppTheme.light,
          builder: (context, child) =>
              AppThemeScope(child: child ?? const SizedBox.shrink()),
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: TaxReturnScreen(
              returnKey: 'wht-41',
              label: 'نموذج 41 — الخصم والإضافة',
              period: '2026-12',
            ),
          ),
        ));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);
      }, () => MockClient((request) async {
        if (request.url.path.contains('/preview')) {
          return http.Response(jsonEncode(_preview()), 200,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }
        if (request.url.path.contains('/tax-returns')) {
          return http.Response(
              jsonEncode({'period': '2026-12', 'returns': <dynamic>[]}), 200,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }
        return http.Response('{}', 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }));
    });
  }
}

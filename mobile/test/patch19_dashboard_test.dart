// البند 19 — لوحة التحكم: حركة المبيعات، أفضل الأصناف، وتنبيه حد الطلب.
//
// البيانات وهمية من MockClient — الغرض قواعد الشاشة: إن الرسم والجداول
// بتظهر من حقول السيرفر الجديدة، والتنبيه ما يظهرش لو مفيش صنف تحت الحد.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/app_config.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/dashboard/dashboard_screen.dart';
import 'package:hesabatak/ui/app_theme_scope.dart';
import 'package:hesabatak/ui/page_layout.dart';
import 'package:hesabatak/ui/theme.dart';

const _companyId = 51;

Map<String, dynamic> _dashboard({
  List<Map<String, dynamic>> top = const [],
  Map<String, dynamic>? low,
}) =>
    {
      'رصيد_الخزينة': '1000.00',
      'رصيد_البنك': '500.00',
      'لدى_العملاء': '0.00',
      'للموردين': '0.00',
      'مبيعات_الفترة': '300.00',
      'المشتريات': '0.00',
      'المصروفات': '0.00',
      'صافي_الربح': '300.00',
      'العملة': 'ج.م',
      'مبيعات_آخر_6أشهر': [
        {'label': 'يناير', 'value': '100.00'},
        {'label': 'فبراير', 'value': '200.00'},
      ],
      'أفضل_الأصناف': top,
      'أصناف_تحت_الحد': low ?? {'count': 0, 'items': []},
      'الضريبة_المستحقة': '0.00',
      'آخر_العمليات': [],
    };

Future<void> _run(
  WidgetTester tester,
  Map<String, dynamic> payload, {
  required Future<void> Function(List<String> paths) body,
}) async {
  final paths = <String>[];
  tester.view.physicalSize = const Size(1280, 2000);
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
      home: const Directionality(
        textDirection: TextDirection.rtl,
        child: PageLayoutScope(
          reservedWidth: 264,
          child: DashboardScreen(),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    await body(paths);
  }, () => MockClient((request) async {
    if (request.url.path.contains('/dashboard')) paths.add(request.url.path);
    return http.Response(jsonEncode(payload), 200,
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
      await AppSession.instance.setActiveCompany(id: _companyId, name: 'شركة اللوحة');
    } catch (_) {}
    expect(AppConfig.companyId, _companyId);
  });

  testWidgets('الرسم وأفضل الأصناف وتنبيه حد الطلب بيظهروا من السيرفر',
      (tester) async {
    await _run(
      tester,
      _dashboard(
        top: [
          {'name': 'ورق A4', 'quantity': '3.000', 'total': '60.00'},
        ],
        low: {
          'count': 2,
          'items': [
            {'id': 1, 'name': 'حبر أسود', 'current_stock': '0.000', 'minimum_stock': '5.000'},
          ],
        },
      ),
      body: (paths) async {
        // طلب اللوحة راح بشركة الجلسة.
        expect(paths, isNotEmpty);
        expect(paths.first, contains('/companies/$_companyId/dashboard'));

        expect(find.text('حركة المبيعات'), findsOneWidget);
        expect(find.text('فبراير'), findsOneWidget); // تسمية شهر في الرسم
        expect(find.text('أفضل الأصناف'), findsOneWidget);
        expect(find.text('ورق A4'), findsOneWidget);
        expect(find.text('الكمية 3'), findsOneWidget);
        expect(find.textContaining('2 صنف وصل لحد الطلب'), findsOneWidget);
        expect(find.text('حبر أسود'), findsOneWidget);
      },
    );
  });

  testWidgets('بطاقة الربح بتعرض تكلفة البيع والمشتريات اللي في المخزون',
      (tester) async {
    await _run(
      tester,
      {
        ..._dashboard(),
        'مبيعات_الفترة': '10000.00',
        'تكلفة_المبيعات': '2000.00',
        'صافي_الربح': '8000.00',
        'مشتريات_المخزون': '500.00',
        'أصناف_بدون_تكلفة': [
          {'id': 9, 'name': 'محرك مياه', 'quantity': '1'},
        ],
      },
      body: (_) async {
        expect(find.text('تكلفة البيع'), findsOneWidget);
        // «المشتريات» ما بقتش تظهر كأنها بتتخصم من الربح.
        expect(find.text('المشتريات'), findsNothing);
        expect(find.textContaining('مشتريات (مخزون)'), findsOneWidget);
        expect(find.textContaining('مش ضمن الربح'), findsOneWidget);
        expect(find.textContaining('أصناف بيعت بدون تكلفة'), findsOneWidget);
        expect(find.byKey(const Key('zero-cost-warning')), findsOneWidget);
      },
    );
  });

  testWidgets('من غير مبيعات أصناف ولا أصناف تحت الحد مفيش تنبيه',
      (tester) async {
    await _run(tester, _dashboard(), body: (_) async {
      expect(find.text('لا توجد مبيعات أصناف في هذه الفترة.'), findsOneWidget);
      expect(find.textContaining('صنف وصل لحد الطلب'), findsNothing);
    });
  });
}

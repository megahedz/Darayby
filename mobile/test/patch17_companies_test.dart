// البند 17 — شاشة «شركاتي»: قائمة الشركات، التبديل، وإنشاء شركة سريع.
//
// البيانات وهمية من MockClient — الغرض قواعد الشاشة: العد من 5، تعطيل
// «شركة جديدة» عند الحد، وإرسال اسم الشركة للسيرفر.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/app_config.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/companies/companies_screen.dart';
import 'package:hesabatak/features/home/home_shell.dart';
import 'package:hesabatak/ui/app_theme_scope.dart';
import 'package:hesabatak/ui/page_layout.dart';
import 'package:hesabatak/ui/theme.dart';
import 'package:hesabatak/ui/widgets.dart';

const _companyId = 21;

List<Map<String, dynamic>> _companies(int count) => [
      for (var i = 0; i < count; i++)
        {'id': _companyId + i, 'name': 'شركة ${i + 1}', 'role': 'owner'},
    ];

http.Client _fakeServer(List<Map<String, dynamic>> companies,
        {void Function(String name)? onCreate}) =>
    MockClient((request) async {
      if (request.method == 'POST') {
        final name = request.url.queryParameters['name'] ?? '';
        onCreate?.call(name);
        return http.Response(
            jsonEncode({'id': 33, 'name': name}), 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      return http.Response(jsonEncode(companies), 200,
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
        child: CompaniesScreen(),
      ),
    );

/// يشغّل الشاشة والتفاعل كله داخل نفس نطاق MockClient — لو خرجنا من
/// `runWithClient` الطلبات بتضيع على HttpClient الحقيقي.
Future<void> _run(
  WidgetTester tester,
  List<Map<String, dynamic>> companies, {
  void Function(String name)? onCreate,
  required Future<void> Function() body,
}) async {
  tester.view.physicalSize = const Size(1000, 2200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await http.runWithClient(() async {
    await tester.pumpWidget(_host());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    await body();
  }, () => _fakeServer(companies, onCreate: onCreate));
}

void main() {
  setUpAll(() async {
    // التخزين الآمن مش متاح في اختبار الويدجت: نرد بقيم فارغة بدل الفشل.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    final session = AppSession.instance;
    if (session.companyId == null) {
      try {
        await session.setActiveCompany(id: _companyId, name: 'شركة 1');
      } catch (_) {}
    }
    expect(AppConfig.companyId, _companyId);
  });

  testWidgets('بتعرض الشركات والعدد من 5 والشركة النشطة', (tester) async {
    await _run(tester, _companies(2), body: () async {
      expect(find.text('شركة 1'), findsWidgets);
      expect(find.text('شركة 2'), findsOneWidget);
      expect(find.text('2 من 5'), findsOneWidget);
      expect(find.text('النشطة'), findsOneWidget);
      expect(find.byKey(const Key('company-new')), findsOneWidget);
    });
  });

  testWidgets('عند 5 شركات زر «شركة جديدة» بيتعطّل مع رسالة الحد',
      (tester) async {
    await _run(tester, _companies(5), body: () async {
      expect(find.text('5 من 5'), findsOneWidget);
      final button =
          tester.widget<GradientButton>(find.byKey(const Key('company-new')));
      expect(button.onPressed, isNull);
      expect(find.byKey(const Key('company-limit-note')), findsOneWidget);
    });
  });

  testWidgets('الإنشاء السريع بيبعت الاسم ويحوّل الشركة النشطة',
      (tester) async {
    String? sentName;
    await _run(tester, _companies(2), onCreate: (name) => sentName = name,
        body: () async {
      await tester.tap(find.byKey(const Key('company-new')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('company-create-sheet')), findsOneWidget);

      await tester.enterText(
          find.byKey(const Key('company-name-field')), 'مشروعي الجديد');
      await tester.tap(find.byKey(const Key('company-create-submit')));
      await tester.pumpAndSettle();

      expect(sentName, 'مشروعي الجديد');
      expect(AppSession.instance.companyId, 33);
    });
  });

  testWidgets('تبديل الشركة يعيد تحميل القسم الحالي بالـcompanyId الجديد',
      (tester) async {
    final dashboardPaths = <String>[];
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await http.runWithClient(() async {
      try {
        await AppSession.instance
            .setActiveCompany(id: _companyId, name: 'شركة 1');
      } catch (_) {}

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
            child: HomeShell(),
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 50));

      // القسم الحالي (الرئيسية) حمّل بشركة الاختبار الحالية.
      expect(dashboardPaths.any((p) => p.contains('/companies/$_companyId/')),
          isTrue, reason: 'dashboard must load for the first company');

      // نفس الضغطة اللي بتعملها شاشة «شركاتي» عند التبديل.
      try {
        await AppSession.instance.setActiveCompany(id: 33, name: 'شركة 2');
      } catch (_) {}
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // الطلب اللي بعده راح بالـcompanyId الجديد من غير ما يخرج للرئيسية يدويًا.
      expect(dashboardPaths.any((p) => p.contains('/companies/33/')), isTrue,
          reason: 'current section must reload with the new company id');
    }, () => MockClient((request) async {
      if (request.url.path.contains('/dashboard')) {
        dashboardPaths.add(request.url.path);
      }
      return http.Response('{}', 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
  });

  testWidgets('اسم فاضي ما يتبعتش للسيرفر', (tester) async {
    String? sentName;
    await _run(tester, _companies(1), onCreate: (name) => sentName = name,
        body: () async {
      await tester.tap(find.byKey(const Key('company-new')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('company-create-submit')));
      await tester.pumpAndSettle();

      expect(sentName, isNull);
      expect(find.text('اكتب اسم الشركة الأول.'), findsOneWidget);
    });
  });
}

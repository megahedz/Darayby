// اختبار الوضع الداكن:
//  1) الثيم الفاتح والداكن يتبنوا من غير أخطاء، وكل الشاشات الأساسية ترسم
//     في الوضعين من غير overflow.
//  2) تباين ألوان النص ≥ 4.5:1 (WCAG AA) في الوضعين.
//  3) لقطات شاشة للوحة التحكم والفواتير والمرتبات والإقرارات في الوضعين
//     (تتحفظ في artifacts/screens في جذر المشروع).
//
// البيانات في اللقطات وهمية من MockClient (بدون سيرفر) — الغرض مراجعة
// الألوان والتباين، مش التحقق من منطق الحسابات.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/app_config.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/dashboard/dashboard_screen.dart';
import 'package:hesabatak/features/invoices/sales_invoice_screen.dart';
import 'package:hesabatak/features/payroll/payroll_screen.dart';
import 'package:hesabatak/features/taxes/taxes_screen.dart';
import 'package:hesabatak/ui/app_palette.dart';
import 'package:hesabatak/ui/app_theme_scope.dart';
import 'package:hesabatak/ui/theme.dart';

const _companyId = 11;

String _json(String path) {
  if (path.contains('/dashboard')) {
    return '''
{"رصيد_الخزينة":"-3200","رصيد_البنك":"41850.5","لدى_العملاء":"12400",
 "للموردين":"7300","مبيعات_الفترة":"98400","المشتريات":"51200",
 "المصروفات":"12850","صافي_الربح":"34350","العملة":"ج.م",
 "الضريبة_المستحقة":"6420",
 "مبيعات_آخر_6أشهر":[{"label":"مايو","value":"12000"},{"label":"يونيو","value":"18400"},
   {"label":"يوليو","value":"15200"},{"label":"أغسطس","value":"21300"},
   {"label":"سبتمبر","value":"19800"},{"label":"أكتوبر","value":"24100"}],
 "آخر_العمليات":[{"id":1,"date":"2026-12-09","description":"فاتورة مبيعات #118",
   "amount":"5400","kind_label":"مبيعات","status":"مرحّل"},
  {"id":2,"date":"2026-12-08","description":"فاتورة مشتريات #64",
   "amount":"2100","kind_label":"مشتريات","status":"مرحّل"}]}''';
  }
  if (path.contains('/tax-returns')) {
    return '''
{"period":"2026-12","returns":[
 {"return_key":"vat-sales","label":"ض.ق.م المبيعات","status":"جاهز",
  "rows":26,"figures":["98400.00","13776.00"],"warnings":0},
 {"return_key":"vat-purchases","label":"ض.ق.م المشتريات","status":"فيه ملاحظات",
  "rows":18,"figures":["51200.00","7168.00"],"warnings":2},
 {"return_key":"wht-41","label":"نموذج 41 — الخصم والإضافة","status":"جاهز",
  "rows":9,"figures":["22100.00","663.00"],"warnings":0},
 {"return_key":"payroll","label":"إقرار المرتبات","status":"تم التقديم",
  "rows":7,"figures":["41800.00","1240.00"],"warnings":0}]}''';
  }
  if (path.contains('/employees')) {
    return '''
[{"id":1,"name":"محمد أحمد","job_title":"محاسب","basic_salary":"9000",
  "active":true,"hire_date":"2024-03-01"},
 {"id":2,"name":"سارة علي","job_title":"مدير مبيعات","basic_salary":"12500",
  "active":true,"hire_date":"2023-11-15"}]''';
  }
  if (path.contains('/payroll/runs')) return '[]';
  if (path.contains('/payroll/settings')) {
    return '{"year":2026,"confirmed_at":"2026-01-04","si_employee_rate":"11",'
        '"si_employer_rate":"18.75","min_wage":"6000"}';
  }
  if (path.contains('/products')) return '[]';
  if (path.contains('/customers')) return '[]';
  if (path.contains('/settings')) {
    return '{"name":"شركة النور","vat_registered":true,"vat_enabled":true,'
        '"vat_rate":"14","inventory_enabled":false,"fiscal_year_start_month":1}';
  }
  return '{}';
}

http.Client _fakeServer() => MockClient((request) async {
      final path = request.url.path;
      if (path.contains('/auth/')) {
        return http.Response('{"access_token":"t","refresh_token":"r"}', 200);
      }
      return http.Response(_json(path), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });

Future<void> _loadArabicFont() async {
  final loader = FontLoader('PlexArabic');
  for (final asset in const [
    'assets/fonts/ibm-plex-sans-arabic-regular.ttf',
    'assets/fonts/ibm-plex-sans-arabic-semibold.ttf',
    'assets/fonts/ibm-plex-sans-arabic-bold.ttf',
  ]) {
    loader.addFont(rootBundle.load(asset));
  }
  await loader.load();
  // خط أيقونات Material موجود في حزمة الإطار — تحميله يخلّي اللقطات\)
  // تعرض الأيقونات بدل مربّعات، ولو مش متاح الاختبار يفضل شغّال.
  try {
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  } catch (_) {}
}

Future<void> _prepareSession() async {
  final session = AppSession.instance;
  if (session.companyId == null) {
    try {
      // التخزين الآمن غير متاح في الاختبار — القيم تتضبط في الذاكرة أولًا.
      await session.setActiveCompany(id: _companyId, name: 'شركة النور');
    } catch (_) {}
  }
  expect(AppConfig.companyId, _companyId);
}

/// نسبة التباين حسب WCAG 2.1.
double _contrast(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final hi = l1 > l2 ? l1 : l2;
  final lo = l1 > l2 ? l2 : l1;
  return (hi + 0.05) / (lo + 0.05);
}

Future<void> _renderAt(
  WidgetTester tester,
  Widget screen, {
  double width = 1280,
  double height = 1000,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(screen);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 400));
}

Widget _host(Widget child, ThemeData theme, GlobalKey boundaryKey) {
  return RepaintBoundary(
    key: boundaryKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      // نفس الربط اللي في التطبيق: الألوان تيجي من الـtheme.
      builder: (context, child) =>
          AppThemeScope(child: child ?? const SizedBox.shrink()),
      locale: const Locale('ar', 'EG'),
      home: Directionality(textDirection: TextDirection.rtl, child: child),
    ),
  );
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String path) async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await boundary.toImage(pixelRatio: 1.4);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes!.buffer.asUint8List());
}

void main() {
  setUpAll(() async {
    await _loadArabicFont();
    await _prepareSession();
  });

  testWidgets('الثيم الفاتح والداكن يتبنوا من غير أخطاء', (tester) async {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: Scaffold(
          appBar: AppBar(title: const Text('اختبار')),
          body: Column(
            children: [
              Text('نص أساسي', style: TextStyle(color: theme.colorScheme.onSurface)),
              FilledButton(onPressed: () {}, child: const Text('زر أساسي')),
              OutlinedButton(onPressed: () {}, child: const Text('زر ثانوي')),
              const TextField(decoration: InputDecoration(labelText: 'حقل')),
              const Card(child: ListTile(title: Text('بطاقة'), subtitle: Text('وصف'))),
              const Switch(value: true, onChanged: null),
              const Checkbox(value: true, onChanged: null),
            ],
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final palette = theme.extension<AppPaletteTheme>();
      expect(palette, isNotNull);
      expect(theme.brightness, palette!.palette.brightness);
      expect(theme.colorScheme.brightness, palette.palette.brightness);
      expect(theme.scaffoldBackgroundColor, palette.palette.bg);
    }
  });

  test('تباين النصوص ≥ 4.5:1 في الوضعين (WCAG AA)', () {
    for (final p in [AppPalette.light, AppPalette.dark]) {
      final pairs = <(String, Color, Color)>[
        ('text/bg', p.text, p.bg),
        ('text/surface', p.text, p.surface),
        ('text2/surface', p.text2, p.surface),
        ('muted/surface', p.muted, p.surface),
        ('muted/bg', p.muted, p.bg),
        ('accent/surface', p.accent, p.surface),
        ('accent/bg', p.accent, p.bg),
        ('accent/accentSoft', p.accent, p.accentSoft),
        ('onAccent/accentFill', p.onAccent, p.accentFill),
        ('danger/surface', p.danger, p.surface),
        ('okFg/okBg', p.okFg, p.okBg),
        ('warnFg/warnBg', p.warnFg, p.warnBg),
        ('neutralFg/neutralBg', p.neutralFg, p.neutralBg),
        ('text/greyTint', p.text, p.greyTint),
        ('blue/blueTint', p.blue, p.blueTint),
        ('purple/purpleTint', p.purple, p.purpleTint),
        ('greenDark/greenTint', p.greenDark, p.greenTint),
      ];
      for (final (name, fg, bg) in pairs) {
        final ratio = _contrast(fg, bg);
        expect(ratio, greaterThanOrEqualTo(4.5),
            reason: '${p.brightness.name}: $name = ${ratio.toStringAsFixed(2)}:1');
      }
    }
  });

  final screens = <String, Widget>{
    'dashboard': const DashboardScreen(),
    'invoices': const SalesInvoiceScreen(),
    'payroll': const PayrollScreen(),
    'taxes': const TaxesScreen(),
  };

  for (final entry in screens.entries) {
    for (final dark in [false, true]) {
      final suffix = dark ? 'dark' : 'light';
      testWidgets('${entry.key} — $suffix — يترسم من غير أخطاء',
          (tester) async {
        final boundaryKey = GlobalKey();
        // الطلبات في الاختبار بتتحوّل لردود ثابتة (مفيش سيرفر).
        await http.runWithClient(() async {
          await _renderAt(
            tester,
            _host(entry.value, dark ? AppTheme.dark : AppTheme.light, boundaryKey),
          );
          expect(tester.takeException(), isNull);
          // toImage يحتاج وقتًا حقيقيًا خارج ساعة الاختبار الوهمية.
          await tester.runAsync(() => _capture(tester, boundaryKey,
              '../artifacts/screens/${entry.key}_$suffix.png'));
        }, _fakeServer);
      });
    }
  }
}

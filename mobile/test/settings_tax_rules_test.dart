// قواعد شاشة الإعدادات — قسم «الضرائب»:
//  1) مفتاح «الشركة مسجلة في ض.ق.م» فعّال: التفعيل بيظهر النسبة (14%)
//     ويشغّل ض.ق.م، والإلغاء بيسأل تأكيد.
//  2) تفعيل التسهيلات لشركة مسجلة بيفعّل «إقرار ض.ق.م ربع سنوي» تلقائيًا.
//  3) نموذج 8 بيعطّل الخصم والإضافة ونظام الدفعات.
//  4) نظام الدفعات بيقفل مفتاح التسهيلات، والعكس.
//  5) الشركة غير المسجلة ما بتشوفش خيار الربع سنوي.
//
// البيانات وهمية من MockClient — الغرض اختبار حالة المفاتيح مش الحسابات.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/app_config.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/settings/settings_screen.dart';
import 'package:hesabatak/ui/app_theme_scope.dart';
import 'package:hesabatak/ui/theme.dart';

const _companyId = 11;

http.Client _fakeServer(Map<String, dynamic> settings) => MockClient(
      (request) async {
        final path = request.url.path;
        String body;
        if (path.contains('/team/me')) {
          body = '{"role":"owner","permissions":["manage_settings"]}';
        } else if (path.contains('/settings')) {
          body = _encode(settings);
        } else {
          body = '{}';
        }
        return http.Response(body, 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      },
    );

String _encode(Map<String, dynamic> values) {
  final pairs = values.entries.map((e) {
    final value = e.value;
    // الأرقام والبوليان تطلع JSON حقيقية — الشاشة بتعمل cast لـ num/bool.
    if (value is bool || value is num) return '"${e.key}":$value';
    final escaped = '$value'.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
    return '"${e.key}":"$escaped"';
  });
  return '{${pairs.join(',')}}';
}

Map<String, dynamic> _settings({
  bool registered = true,
  bool vatEnabled = true,
  bool withholding = false,
  bool amendments = false,
  bool form8 = false,
  bool advance = false,
  String frequency = 'monthly',
}) =>
    {
      'name': 'شركة النور',
      'business_type': 'تجارة',
      'vat_registered': registered,
      'vat_enabled': vatEnabled,
      'vat_rate': '14',
      'inventory_enabled': false,
      'fiscal_year_start_month': 1,
      'tax_card_no': '',
      'withholding_enabled': withholding,
      'vat_filing_frequency': frequency,
      'income_tax_amendments_2025': amendments,
      'facilitation_form8_obtained': form8,
      'facilitation_form8_no': '',
      'facilitation_form8_date': '',
      'advance_payments_regime': advance,
    };

Widget _host() => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      builder: (context, child) =>
          AppThemeScope(child: child ?? const SizedBox.shrink()),
      locale: const Locale('ar', 'EG'),
      home: const Directionality(
        textDirection: TextDirection.rtl,
        child: SettingsScreen(),
      ),
    );

Finder _tile(String title) => find
    .ancestor(of: find.text(title), matching: find.byType(SwitchListTile))
    .first;

SwitchListTile _switchOf(WidgetTester tester, String title) =>
    tester.widget<SwitchListTile>(_tile(title));

Future<void> _tapSwitch(WidgetTester tester, String title) async {
  await tester.tap(
      find.descendant(of: _tile(title), matching: find.byType(Switch)));
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, Map<String, dynamic> settings) async {
  tester.view.physicalSize = const Size(1100, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await http.runWithClient(() async {
    await tester.pumpWidget(_host());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
  }, () => _fakeServer(settings));
}

void main() {
  setUpAll(() async {
    final session = AppSession.instance;
    if (session.companyId == null) {
      try {
        await session.setActiveCompany(id: _companyId, name: 'شركة النور');
      } catch (_) {}
    }
    expect(AppConfig.companyId, _companyId);
  });

  testWidgets('التسجيل في ض.ق.م: التفعيل يظهر النسبة، والإلغاء بيسأل الأول',
      (tester) async {
    await _open(tester, _settings(registered: false, vatEnabled: false));

    expect(_switchOf(tester, 'الشركة مسجلة في ضريبة القيمة المضافة').value,
        isFalse);
    expect(find.text('نسبة الضريبة %'), findsNothing);

    await _tapSwitch(tester, 'الشركة مسجلة في ضريبة القيمة المضافة');
    expect(_switchOf(tester, 'الشركة مسجلة في ضريبة القيمة المضافة').value,
        isTrue);
    expect(_switchOf(tester, 'تفعيل ضريبة القيمة المضافة').value, isTrue);
    expect(find.text('نسبة الضريبة %'), findsOneWidget);
    final rate = tester.widget<TextField>(find
        .ancestor(
            of: find.text('نسبة الضريبة %'), matching: find.byType(TextField))
        .first);
    expect(rate.controller?.text, '14');

    // الإلغاء: تأكيد مطلوب، والرجوع ما بيغيّرش حاجة.
    await _tapSwitch(tester, 'الشركة مسجلة في ضريبة القيمة المضافة');
    expect(find.textContaining('هتتوقف ضريبة القيمة المضافة'), findsOneWidget);
    await tester.tap(find.text('رجوع'));
    await tester.pumpAndSettle();
    expect(_switchOf(tester, 'الشركة مسجلة في ضريبة القيمة المضافة').value,
        isTrue);

    await _tapSwitch(tester, 'الشركة مسجلة في ضريبة القيمة المضافة');
    await tester.tap(find.text('إلغاء التسجيل'));
    await tester.pumpAndSettle();
    expect(_switchOf(tester, 'الشركة مسجلة في ضريبة القيمة المضافة').value,
        isFalse);
    expect(find.text('نسبة الضريبة %'), findsNothing);
  });

  testWidgets('تفعيل التسهيلات بيفعّل الربع سنوي تلقائيًا', (tester) async {
    await _open(tester, _settings());
    expect(find.text('إقرار ض.ق.م ربع سنوي'), findsNothing);

    await _tapSwitch(tester, 'مشترك في نظام التسهيلات الضريبية (التيسيرات)');
    expect(find.text('إقرار ض.ق.م ربع سنوي'), findsOneWidget);
    expect(_switchOf(tester, 'إقرار ض.ق.م ربع سنوي').value, isTrue);
    // المستخدم يقدر يلغيه يدويًا.
    expect(_switchOf(tester, 'إقرار ض.ق.م ربع سنوي').onChanged, isNotNull);
  });

  testWidgets('نموذج 8 بيعطّل الخصم ونظام الدفعات', (tester) async {
    await _open(tester,
        _settings(amendments: true, withholding: true, frequency: 'quarterly'));

    expect(_switchOf(tester, 'تفعيل ضريبة الخصم').onChanged, isNotNull);
    // التسهيلات نفسها بتقفل نظام الدفعات من قبل نموذج 8.
    expect(_switchOf(tester, 'مطبّق نظام الدفعات').onChanged, isNull);

    await _tapSwitch(tester, 'استخرجت نموذج 8 تيسيرات');
    // البند 15: نموذج 8 بيمنع تغيير المفتاح لكن ما بيطفيش الخصم —
    // سداد الموردين بيفضل بيخصم عادي.
    final withholding = _switchOf(tester, 'تفعيل ضريبة الخصم');
    expect(withholding.value, isTrue);
    // المفتاح بيفضل قابل للتغيير: بيوقف الخصم كله لو المستخدم عايز.
    expect(withholding.onChanged, isNotNull);
    expect(find.textContaining('سداد الموردين بيفضل بيخصم عادي'), findsWidgets);
    final advance = _switchOf(tester, 'مطبّق نظام الدفعات');
    expect(advance.value, isFalse);
    expect(advance.onChanged, isNull);
    expect(find.textContaining('لا ينطبق لأنك استخرجت نموذج 8'), findsOneWidget);
  });

  testWidgets('نظام الدفعات بيقفل مفتاح التسهيلات', (tester) async {
    await _open(tester, _settings(advance: true));

    final facilitation =
        _switchOf(tester, 'مشترك في نظام التسهيلات الضريبية (التيسيرات)');
    expect(facilitation.value, isFalse);
    expect(facilitation.onChanged, isNull);
    expect(find.textContaining('نظام الدفعات مطبّق'), findsWidgets);
  });

  testWidgets('شركة غير مسجلة ما بتشوفش الربع سنوي حتى مع التسهيلات',
      (tester) async {
    await _open(tester,
        _settings(registered: false, vatEnabled: false, amendments: true));

    expect(find.text('إقرار ض.ق.م ربع سنوي'), findsNothing);
    expect(find.textContaining('الإقرار الربع سنوي مش متاح'), findsOneWidget);
  });
}

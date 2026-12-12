import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/assets/fixed_assets_screen.dart';
import 'package:hesabatak/features/capital/capital_screen.dart';
import 'package:hesabatak/ui/theme.dart';

/// البند 16 — شاشة الأرصدة الافتتاحية الموحدة وسجل الأصول المتعدد.
Future<void> _pump(WidgetTester tester, Widget child, {double width = 390}) async {
  if (AppSession.instance.companyId == null) {
    AppSession.instance.setActiveCompany(id: 1, name: 'شركة تجريبية');
  }
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light,
    home: Directionality(textDirection: TextDirection.rtl, child: child),
  ));
  await tester.pump(const Duration(milliseconds: 150));
}

void main() {
  testWidgets('شاشة الأرصدة الافتتاحية بها كل الأقسام ورأس مال تلقائي',
      (tester) async {
    await _pump(tester, const CapitalScreen());

    expect(find.text('الأرصدة الافتتاحية'), findsOneWidget);
    expect(find.text('بداية العمل على البرنامج'), findsOneWidget);
    expect(find.text('الأصول في أول المدة'), findsOneWidget);
    expect(find.text('الخصوم وحقوق الملكية'), findsOneWidget);
    expect(find.text('المعاينة'), findsOneWidget);

    // التلقائي مفعّل افتراضيًا: حقل رأس المال اليدوي مخفي.
    final toggle = tester.widget<SwitchListTile>(
        find.byKey(const Key('opening-auto-capital')));
    expect(toggle.value, isTrue);
    expect(find.text('رأس المال التلقائي'), findsOneWidget);
    expect(find.text('رأس المال (يدوي)'), findsNothing);

    // إيقاف التلقائي يظهر الحقل اليدوي.
    await tester.tap(find.byKey(const Key('opening-auto-capital')));
    await tester.pump();
    expect(find.text('رأس المال (يدوي)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('الفرق يُعرض كربح مرحّل والقيد يفضل متوازنًا', (tester) async {
    await _pump(tester, const CapitalScreen());
    await tester.tap(find.byKey(const Key('opening-auto-capital')));
    await tester.pump();

    await tester.enterText(
        find.widgetWithText(TextField, 'الخزينة'), '5000');
    await tester.pump();

    expect(find.text('ربح مرحّل'), findsOneWidget);
    expect(find.text('القيد متوازن — الفرق 0.00 ج.م'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('سجل الأصول يعرض الحالة الفارغة وزر الإضافة', (tester) async {
    await _pump(tester, const FixedAssetsScreen());

    expect(find.text('الأصول الثابتة'), findsOneWidget);
    expect(find.byKey(const Key('fixed-asset-add')), findsOneWidget);
    // مفيش سيرفر في الاختبار: الشاشة إما تعرض السجل الفاضي أو حالة «تعذر
    // التحميل» مع زر المحاولة — الاتنين مقبولين، المهم مفيش استثناء واجهة.
    final listed = find.text('سجل الأصول').evaluate().isNotEmpty;
    final errored =
        find.textContaining('تعذر تحميل الأصول').evaluate().isNotEmpty;
    expect(listed || errored, isTrue);
    expect(tester.takeException(), isNull);
  });
}

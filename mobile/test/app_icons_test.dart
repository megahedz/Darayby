import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabatak/ui/app_icon_badge.dart';
import 'package:hesabatak/ui/app_icons.dart';
import 'package:hesabatak/ui/phosphor_glyphs.dart';
import 'package:hesabatak/ui/theme.dart';
import 'package:hesabatak/ui/widgets.dart';

/// طقم الأيقونات الموحد (البند: Phosphor + AppIcons).
///
/// الاختبار الأول بيفشل لو أي شاشة رجعت تستخدم `Icons.*` من Material
/// مباشرة — الأيقونات كلها بتمر من AppIcons.

final _materialIcon = RegExp(r'(?<![A-Za-z])Icons\.[a-z]');

void main() {
  test('لا يوجد Icons.* مباشر في lib/features أو lib/ui', () {
    final offenders = <String>[];
    for (final dir in ['lib/features', 'lib/ui']) {
      for (final entity in Directory(dir).listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        if (entity.path.endsWith('app_icons.dart')) continue;
        final lines = entity.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          if (_materialIcon.hasMatch(lines[i])) {
            offenders.add('${entity.path}:${i + 1}: ${lines[i].trim()}');
          }
        }
      }
    }
    expect(offenders, isEmpty,
        reason: 'استخدم AppIcons بدل Icons.*:\n${offenders.join('\n')}');
  });

  test('الأحجام الثابتة: 20 للقوائم و24 للأزرار و32 للحالات الفاضية', () {
    expect(AppIconSize.nav, 20);
    expect(AppIconSize.action, 24);
    expect(AppIconSize.empty, 32);
  });

  test('الأنماط: عادي، مزدوج للنشط، ممتلئ للمحدد', () {
    final regular = AppIcons.sales;
    final fill = AppIcons.fill(regular);
    expect(fill, isNot(regular));
    // الأيقونة العادية لها نسختان مزدوجتان (أساسية + خلفية باهتة).
    expect(duotonePrimary(regular), isNotNull);
    expect(duotoneSecondary(regular), isNotNull);
    expect(duotoneSecondary(regular), isNot(duotonePrimary(regular)));
    // غير المحدد يرجع للأيقونة العادية.
    expect(AppIcons.nav(regular, selected: false), regular);
    expect(AppIcons.nav(regular, selected: true), fill);
  });

  test('أسماء دلالية أساسية موجودة', () {
    final names = {
      'المبيعات': AppIcons.sales,
      'المشتريات': AppIcons.purchases,
      'المصروفات': AppIcons.expenses,
      'الخزنة والبنك': AppIcons.cashBank,
      'العملاء': AppIcons.customers,
      'الموردون': AppIcons.suppliers,
      'الإقرارات الضريبية': AppIcons.taxReturns,
      'المرتبات': AppIcons.payroll,
      'التقارير': AppIcons.reports,
      'الإعدادات': AppIcons.settings,
      'تواصل معنا': AppIcons.contactUs,
      'التثبيت': AppIcons.install,
      'التحذير': AppIcons.alert,
      'التقويم': AppIcons.calendar,
      'الإضافة': AppIcons.add,
      'الباركود': AppIcons.barcode,
      'المخزون': AppIcons.inventory,
      'الأصول': AppIcons.assets,
    };
    for (final entry in names.entries) {
      // ignore: unnecessary_type_check
      expect(entry.value is IconData, isTrue, reason: entry.key);
    }
  });

  testWidgets('AppIconBadge يستخدم النمط المزدوج وخلفية شفافة خفيفة',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      home: Scaffold(
        body: AppIconBadge(icon: AppIcons.sales, tone: AppColors.green),
      ),
    ));
    // الأيقونة المزدوجة = طبقتان: خلفية باهتة + الأساسية.
    expect(find.byType(Icon), findsNWidgets(2));
    final icons = tester.widgetList<Icon>(find.byType(Icon)).toList();
    expect(icons.map((i) => i.icon), contains(duotoneSecondary(AppIcons.sales)));
    expect(icons.map((i) => i.icon), contains(duotonePrimary(AppIcons.sales)));
    expect(icons.every((i) => i.size == AppIconBadgeSize.list * 0.5), isTrue);
  });

  testWidgets('PressScale يتصغّر عند الضغط ويحترم تقليل الحركة',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      home: const Scaffold(
        body: Center(
          child: PressScale(child: Icon(AppIcons.sales, size: 24)),
        ),
      ),
    ));

    final gesture = await tester.startGesture(
        tester.getCenter(find.byType(PressScale)));
    await tester.pump(const Duration(milliseconds: 60));
    var scale = tester.widget<AnimatedScale>(find.byType(AnimatedScale));
    expect(scale.scale, lessThan(1));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 200));
    scale = tester.widget<AnimatedScale>(find.byType(AnimatedScale));
    expect(scale.scale, 1);

    // تقليل الحركة من النظام: مفيش تصغير ولا مدة.
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: const Scaffold(
          body: Center(
            child: PressScale(child: Icon(AppIcons.sales, size: 24)),
          ),
        ),
      ),
    ));
    final reducedGesture = await tester.startGesture(
        tester.getCenter(find.byType(PressScale)));
    await tester.pump(const Duration(milliseconds: 60));
    final reduced = tester.widget<AnimatedScale>(find.byType(AnimatedScale));
    expect(reduced.scale, 1);
    expect(reduced.duration, Duration.zero);
    await reducedGesture.up();
  });
}

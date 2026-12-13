// لقطات جدول نموذج 41 على الموبايل بعد الإصلاح (20-4): فاتح وداكن.
// التشغيل: flutter test test/screenshots_tax_table_test.dart --update-goldens
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:hesabatak/features/taxes/taxes_screen.dart';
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
}

const _labels = <String>[
  'المسلسل',
  'رقم التسجيل الضريبي',
  'اسم الممول',
  'تاريخ التعامل',
  'القيمة الاجمالية للتعامل',
  'المحصل لحساب الضريبة',
];

const _rows = <List<String>>[
  ['1', '987654321', 'مورد تجربة', '2026/12/03', '1000.00', '10.00'],
  ['2', '123456789', 'شركة النور', '2026/12/11', '4500.00', '45.00'],
  ['3', '555666777', 'مؤسسة الدلتا', '2026/12/19', '2200.00', '66.00'],
];

Future<void> _pump(WidgetTester tester, {required bool dark}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: dark ? AppTheme.dark : AppTheme.light,
    builder: (context, child) =>
        AppThemeScope(child: child ?? const SizedBox.shrink()),
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: AppColors.bg,
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: const [
            ReportTable(labels: _labels, rows: _rows),
          ],
        ),
      ),
    ),
  ));
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  setUpAll(_loadFonts);

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';
    testWidgets('نموذج 41 جدول $mode', (tester) async {
      await _pump(tester, dark: dark);
      await expectLater(
        find.byType(ReportTable),
        matchesGoldenFile('goldens/tax-table-$mode.png'),
      );
    });
  }
}

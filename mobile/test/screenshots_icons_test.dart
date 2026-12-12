import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/dashboard/dashboard_screen.dart';
import 'package:hesabatak/features/home/home_shell.dart';
import 'package:hesabatak/features/invoices/sales_invoice_screen.dart';
import 'package:hesabatak/ui/app_palette.dart';
import 'package:hesabatak/ui/page_layout.dart';
import 'package:hesabatak/ui/theme.dart';

/// لقطات المقارنة قبل/بعد تغيير طقم الأيقونات.
///
/// التشغيل: `flutter test test/screenshots_icons_test.dart --update-goldens`
/// يكتب الصور في `test/goldens/`. الصور دي للتوثيق والمقارنة البصرية،
/// مش اختبار انحدار إجباري على كل تشغيل.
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

String get _flutterRoot =>
    Platform.environment['FLUTTER_ROOT'] ?? '/tmp/fl/flutter';

Future<void> _loadFonts() async {
  await _loadFont('PlexArabic', const [
    'assets/fonts/ibm-plex-sans-arabic-regular.ttf',
    'assets/fonts/ibm-plex-sans-arabic-semibold.ttf',
    'assets/fonts/ibm-plex-sans-arabic-bold.ttf',
  ]);
  // أيقونة Material ناقلة للصور قبل التغيير، وPhosphor بعده — الاتنين
  // بيتحملوا عشان المقارنة البصرية تعرض الأشكال الحقيقية مش مربّعات.
  await _loadFont('MaterialIcons', [
    '$_flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  ]);
  await _loadFont('PhosphorRegular', [
    'assets/fonts/phosphor/phosphor-regular.ttf',
  ]);
  await _loadFont('PhosphorDuotone', [
    'assets/fonts/phosphor/phosphor-duotone.ttf',
  ]);
  await _loadFont('PhosphorFill', [
    'assets/fonts/phosphor/phosphor-fill.ttf',
  ]);
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  required bool dark,
  double width = 1280,
  double height = 900,
}) async {
  AppColors.apply(dark ? AppPalette.dark : AppPalette.light);
  if (AppSession.instance.companyId == null) {
    AppSession.instance.setActiveCompany(id: 1, name: 'شركة تجريبية');
  }
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: dark ? AppTheme.dark : AppTheme.light,
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: PageLayoutScope(
        reservedWidth: width >= AppBreakpoints.desktopMin
            ? AppBreakpoints.sidebarWidth
            : 0,
        child: child,
      ),
    ),
  ));
  await tester.pump(const Duration(milliseconds: 250));
}

void main() {
  setUpAll(() async {
    await _loadFonts();
    // جلسة الجهاز مش متاحة في اختبار الويدجت: نرد على قناة التخزين الآمن
    // بقيم فارغة بدل ما الاختبار يفشل بـ MissingPluginException.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => call.method == 'read' ? null : null,
    );
  });

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';

    testWidgets('shell $mode', (tester) async {
      await _pump(tester, const HomeShell(), dark: dark);
      await expectLater(find.byType(HomeShell),
          matchesGoldenFile('goldens/shell-$mode.png'));
    });

    testWidgets('dashboard $mode', (tester) async {
      await _pump(tester, const DashboardScreen(), dark: dark);
      await expectLater(find.byType(DashboardScreen),
          matchesGoldenFile('goldens/dashboard-$mode.png'));
    });

    testWidgets('sales invoice $mode', (tester) async {
      await _pump(tester, const SalesInvoiceScreen(), dark: dark);
      await expectLater(find.byType(SalesInvoiceScreen),
          matchesGoldenFile('goldens/invoices-$mode.png'));
    });
  }
}

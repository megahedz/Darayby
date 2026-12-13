// لقطات القسم 19 (الخيار أ): الشريط السفلي الزجاجي، كروت الرئيسية الجديدة،
// وشاشة «المزيد» ببلاطات التدرّج.
//
// التشغيل: flutter test test/screenshots_ui_test.dart --update-goldens
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/home/home_shell.dart';
import 'package:hesabatak/features/more/more_screen.dart';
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

Map<String, dynamic> _dashboard() => {
      'رصيد_الخزينة': '12500',
      'رصيد_البنك': '8400',
      'لدى_العملاء': '3200',
      'للموردين': '1750',
      'مبيعات_الفترة': '48600',
      'المشتريات': '21300',
      'المصروفات': '7200',
      'صافي_الربح': '20100',
      'الضريبة_المستحقة': '2350',
      'العملة': 'ج.م',
      'مبيعات_آخر_6أشهر': [
        {'label': 'يوليو', 'value': '6200'},
        {'label': 'أغسطس', 'value': '7400'},
        {'label': 'سبتمبر', 'value': '5800'},
        {'label': 'أكتوبر', 'value': '9300'},
        {'label': 'نوفمبر', 'value': '8100'},
        {'label': 'ديسمبر', 'value': '11800'},
      ],
      'أفضل_الأصناف': [
        {'name': 'ورق A4', 'quantity': '120', 'total': '1800'},
        {'name': 'حبر أسود', 'quantity': '48', 'total': '1440'},
      ],
      'أصناف_تحت_الحد': {'count': 1, 'items': []},
      'آخر_العمليات': [
        {
          'id': 1,
          'date': '2026-12-12',
          'description': 'فاتورة بيع — عميل نقدي',
          'amount': '1500',
          'kind_label': 'بيع',
          'status': 'مرحّل',
        }
      ],
    };

http.Client _server() => MockClient((request) async {
      if (request.url.path.endsWith('/dashboard')) {
        return http.Response(jsonEncode(_dashboard()), 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      return http.Response('[]', 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });

Future<void> _pump(WidgetTester tester, Widget child) async {
  AppColors.apply(AppPalette.light);
  if (AppSession.instance.companyId == null) {
    AppSession.instance.setActiveCompany(id: 1, name: 'شركة تجريبية');
  }
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.light,
    builder: (context, child) =>
        AppThemeScope(child: child ?? const SizedBox.shrink()),
    home: Directionality(textDirection: TextDirection.rtl, child: child),
  ));
  // النقط بتلف على طول فـ pumpAndSettle مش مناسب؛ بنقدّم الزمن على دفعات
  // عشان كروت الـ Reveal والعداد يخلصوا.
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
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

  testWidgets('shell mobile', (tester) async {
    await http.runWithClient(() async {
      await _pump(tester, const HomeShell());
      await expectLater(find.byType(HomeShell),
          matchesGoldenFile('goldens/shell-mobile.png'));
    }, _server);
  });

  testWidgets('more mobile', (tester) async {
    await http.runWithClient(() async {
      await _pump(tester, MoreScreen(onOpenSection: (_) {}));
      await expectLater(find.byType(MoreScreen),
          matchesGoldenFile('goldens/more-mobile.png'));
    }, _server);
  });
}

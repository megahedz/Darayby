import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabatak/features/customers/customers_screen.dart';
import 'package:hesabatak/features/dashboard/dashboard_screen.dart';
import 'package:hesabatak/features/home/home_shell.dart';
import 'package:hesabatak/features/invoices/sales_invoice_screen.dart';
import 'package:hesabatak/features/more/more_screen.dart';
import 'package:hesabatak/features/settings/settings_screen.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/features/taxes/taxes_screen.dart';
import 'package:hesabatak/ui/page_layout.dart';
import 'package:hesabatak/ui/theme.dart';
import 'package:hesabatak/ui/widgets.dart';

/// Patch 14 — تخطيط واحد متسق للموبايل والتابلت والديسكتوب.
///
/// الاختبارات دي بتتحقق من: عرض عمود المحتوى عند كل عرض شاشة مطلوب
/// (390 / 768 / 1280 / 1440 / 1920)، وأن القائمة الجانبية موجودة على
/// الديسكتوب بس، والشريط السفلي على الموبايل بس، وإن مفيش overflow أفقي.
const _widths = <double>[390, 768, 1280, 1440, 1920];

Future<void> _pumpAt(
  WidgetTester tester,
  double width,
  Widget child, {
  double height = 900,
}) async {
  // جلسة وهمية: الشاشات بتقرا الشركة والاسم من AppSession. القيمة تتضبط
  // في الذاكرة فورًا؛ كتابة التخزين الآمن مش متاحة في بيئة الاختبار فمش
  // بنستناها.
  if (AppSession.instance.companyId == null) {
    AppSession.instance.setActiveCompany(id: 1, name: 'شركة تجريبية');
  }
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: child,
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  group('PageContainer — عمود محتوى واحد لكل الشاشات', () {
    for (final width in _widths) {
      testWidgets('النموذج 720 والداشبورد 1120 عند عرض $width', (tester) async {
        await _pumpAt(
          tester,
          width,
          Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: PageContainer(
                    width: PageWidth.form,
                    child: Container(key: const Key('form-body')),
                  ),
                ),
                Expanded(
                  child: PageContainer(
                    width: PageWidth.wide,
                    child: Container(key: const Key('wide-body')),
                  ),
                ),
              ],
            ),
          ),
        );

        final formWidth = tester.getSize(find.byKey(const Key('form-body'))).width;
        final wideWidth = tester.getSize(find.byKey(const Key('wide-body'))).width;

        expect(formWidth, lessThanOrEqualTo(PageWidth.form.maxWidth));
        expect(wideWidth, lessThanOrEqualTo(PageWidth.wide.maxWidth));
        // المحتوى ملزوق في الحاوية (مفيش امتداد للنافذة): العرض الأقصى
        // ناقص الهامش الجانبي (16 موبايل / 24 ديسكتوب).
        final gutter = width < AppBreakpoints.mobileMax ? 16.0 : 24.0;
        expect(formWidth,
            (width >= PageWidth.form.maxWidth
                    ? PageWidth.form.maxWidth
                    : width) -
                gutter * 2);
        expect(wideWidth,
            (width >= PageWidth.wide.maxWidth
                    ? PageWidth.wide.maxWidth
                    : width) -
                gutter * 2);
      });
    }

    testWidgets('هامش القائمة بيحسب المساحة بعد القائمة الجانبية', (tester) async {
      late EdgeInsets insideShell;
      late EdgeInsets fullWindow;
      await _pumpAt(
        tester,
        1440,
        PageLayoutScope(
          reservedWidth: AppBreakpoints.sidebarWidth,
          child: Builder(builder: (context) {
            insideShell = PageContainer.allOf(context);
            return const SizedBox.shrink();
          }),
        ),
      );
      // 1440 − 264 = 1176، والباقي بعد عمود 1120 يتوزّع على الجانبين.
      expect(insideShell.left, 28);
      expect(insideShell.right, 28);

      await _pumpAt(
        tester,
        1440,
        Builder(builder: (context) {
          fullWindow = PageContainer.allOf(context);
          return const SizedBox.shrink();
        }),
      );
      expect(fullWindow.left, 160);
      // نفس العمود في العرضين: 1120 بالضبط.
      expect(1440 - fullWindow.left - fullWindow.right, PageWidth.wide.maxWidth);
    });
  });

  group('الهيكل الانتقالي', () {
    for (final width in _widths) {
      testWidgets('عناصر الهيكل الصحيحة عند عرض $width', (tester) async {
        await _pumpAt(tester, width, const HomeShell());

        final desktop = width >= AppBreakpoints.desktopMin;
        final mobile = width < AppBreakpoints.mobileMax;

        expect(find.byKey(const Key('app-sidebar')),
            desktop ? findsOneWidget : findsNothing);
        expect(find.byKey(const Key('app-rail')),
            (!desktop && !mobile) ? findsOneWidget : findsNothing);
        expect(find.byKey(const Key('app-bottom-bar')),
            mobile ? findsOneWidget : findsNothing);

        // الهمبرجر مكرر مع القائمة الثابتة — مش بيظهر على الديسكتوب.
        expect(find.byTooltip('القائمة الجانبية'), desktop ? findsNothing : findsOneWidget);

        // شريط أدوات الديسكتوب: عنوان الصفحة + الجرس + قائمة المستخدم.
        expect(
            find.descendant(
                of: find.byType(AppBar), matching: find.text('ضرايبي')),
            findsOneWidget);
        expect(find.byTooltip('التنبيهات'), findsOneWidget);
        expect(find.byTooltip('حسابي'),
            desktop ? findsOneWidget : findsNothing);

        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('تواصل معنا عنصر في القائمة الجانبية وفي «المزيد» بلا زر عائم',
        (tester) async {
      await _pumpAt(tester, 1440, const HomeShell());
      expect(
          find.descendant(
              of: find.byKey(const Key('app-sidebar')),
              matching: find.text('تواصل معنا')),
          findsOneWidget);

      await _pumpAt(tester, 390, const HomeShell());
      expect(find.byType(FloatingActionButton), findsNothing);

      await _pumpAt(tester, 390, MoreScreen(onOpenSection: (_) {}));
      await tester.scrollUntilVisible(find.text('تواصل معنا'), 240,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('تواصل معنا'), findsOneWidget);
    });
  });

  group('الأزرار والصفوف على الشاشات العريضة', () {
    testWidgets('زر الحفظ بالديسكتوب بعرض 160–320 وليس شريطًا', (tester) async {
      await _pumpAt(
        tester,
        1280,
        Scaffold(
          body: ListView(
            children: [
              GradientButton(
                onPressed: () {},
                child: const Text('حفظ الإعدادات'),
              ),
            ],
          ),
        ),
      );
      final size = tester.getSize(find.descendant(
          of: find.byType(GradientButton),
          matching: find.byType(GestureDetector)));
      expect(size.width, greaterThanOrEqualTo(160));
      expect(size.width, lessThanOrEqualTo(320));
    });

    testWidgets('زر الحفظ على الموبايل زي ما هو (ممتد)', (tester) async {
      await _pumpAt(
        tester,
        390,
        Scaffold(
          body: ListView(
            children: [
              GradientButton(
                onPressed: () {},
                child: const Text('حفظ الإعدادات'),
              ),
            ],
          ),
        ),
      );
      expect(tester.getSize(find.byType(GradientButton)).width, 390);
    });
  });

  group('الشاشات المطلوبة — بدون overflow عند أي عرض', () {
    final screens = <String, Widget>{
      'الرئيسية': const DashboardScreen(),
      'الإعدادات': const SettingsScreen(),
      'عميل جديد/فاتورة مبيعات': const SalesInvoiceScreen(),
      'العملاء': const CustomersScreen(),
      'الإقرارات الضريبية': const TaxesScreen(),
    };

    for (final entry in screens.entries) {
      for (final width in _widths) {
        testWidgets('${entry.key} — $width', (tester) async {
          await _pumpAt(
            tester,
            width,
            PageLayoutScope(
              reservedWidth: width >= AppBreakpoints.desktopMin
                  ? AppBreakpoints.sidebarWidth
                  : (width >= AppBreakpoints.mobileMax
                      ? AppBreakpoints.railWidth
                      : 0),
              child: entry.value,
            ),
          );
          // نستنى أول نتيجة (بيانات أو حالة تحميل) — الاستثناءات بتفشل
          // الاختبار تلقائيًا لو فيه overflow.
          await tester.pump(const Duration(milliseconds: 100));
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('شاشة الإعدادات على الديسكتوب جوه عمود 720', (tester) async {
      await _pumpAt(
        tester,
        1440,
        const PageLayoutScope(
          reservedWidth: AppBreakpoints.sidebarWidth,
          child: SettingsScreen(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // المحتوى محصور: أي TextField في الشاشة عرضه ≤ 720.
      final fields = find.byType(TextField);
      if (fields.evaluate().isNotEmpty) {
        for (final element in fields.evaluate()) {
          final size = element.size!;
          expect(size.width, lessThanOrEqualTo(PageWidth.form.maxWidth));
        }
      }
      expect(tester.takeException(), isNull);
    });
  });
}

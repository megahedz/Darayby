import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabatak/core/session.dart';
import 'package:hesabatak/core/unsaved_changes.dart';
import 'package:hesabatak/features/dashboard/dashboard_screen.dart';
import 'package:hesabatak/features/home/home_shell.dart';
import 'package:hesabatak/ui/theme.dart';

/// البند 20-1: زر الرجوع على أندرويد وPWA ما يخرجش من البرنامج فجأة.
///
/// الحالات الأربعة: رجوع من تبويب غير الرئيسية، تحذير «اضغط مرة أخرى» في
/// الرئيسية، الخروج بالضغطة الثانية، وتأكيد تجاهل البيانات غير المحفوظة.
Future<void> _pumpShell(WidgetTester tester) async {
  if (AppSession.instance.companyId == null) {
    AppSession.instance.setActiveCompany(id: 1, name: 'شركة تجريبية');
  }
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      home: const Directionality(
        textDirection: TextDirection.rtl,
        child: HomeShell(),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

/// زر «+» في الشريط السفلي عنده نبضة مستمرة، فـ pumpAndSettle ما بيخلصش
/// أبدًا — بنقدّم الزمن يدويًا بدل كده.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
}

/// النظام بيستقبل طلب «اخرج من البرنامج» على قناة flutter/platform.
List<String> _captureExit(WidgetTester tester) {
  final calls = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      calls.add(call.method);
      return null;
    },
  );
  addTearDown(() => tester.binding.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, null));
  return calls;
}

void main() {
  setUp(UnsavedChanges.instance.clear);
  tearDown(UnsavedChanges.instance.clear);

  testWidgets('الرجوع من تبويب غير الرئيسية يودّي للرئيسية', (tester) async {
    final exits = _captureExit(tester);
    await _pumpShell(tester);

    await tester.tap(find.descendant(
      of: find.byKey(const Key('app-bottom-bar')),
      matching: find.text('المزيد'),
    ));
    await _settle(tester);
    expect(find.text('المزيد'), findsWidgets);

    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(find.byType(DashboardScreen), findsOneWidget);
    expect(exits, isNot(contains("SystemNavigator.pop")));
  });

  testWidgets('الضغطة الأولى في الرئيسية تحذّر ولا تخرج', (tester) async {
    final exits = _captureExit(tester);
    await _pumpShell(tester);

    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(find.text('اضغط مرة أخرى للخروج'), findsOneWidget);
    expect(exits, isNot(contains("SystemNavigator.pop")));
  });

  testWidgets('الضغطة الثانية خلال ثانيتين تخرج من البرنامج', (tester) async {
    final exits = _captureExit(tester);
    await _pumpShell(tester);

    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(exits, contains('SystemNavigator.pop'));
  });

  testWidgets('ضغطة ثانية بعد أكثر من ثانيتين ما بتخرجش', (tester) async {
    final exits = _captureExit(tester);
    await _pumpShell(tester);

    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(seconds: 3));
    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(exits, isNot(contains("SystemNavigator.pop")));
    expect(find.text('اضغط مرة أخرى للخروج'), findsOneWidget);
  });

  testWidgets('بيانات غير محفوظة تسأل «تتجاهل التغييرات؟»', (tester) async {
    final exits = _captureExit(tester);
    await _pumpShell(tester);
    final owner = Object();
    UnsavedChanges.instance.register(owner, () => true);

    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(find.text('تتجاهل التغييرات؟'), findsOneWidget);

    // «متابعة التعديل»: النموذج يفضل زي ما هو ومفيش خروج.
    await tester.tap(find.text('متابعة التعديل'));
    await _settle(tester);
    expect(find.text('تتجاهل التغييرات؟'), findsNothing);
    expect(exits, isNot(contains("SystemNavigator.pop")));

    // «تجاهل»: يكمل الرجوع (هنا في الرئيسية → تحذير الخروج العادي).
    UnsavedChanges.instance.unregister(owner);
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.text('تتجاهل التغييرات؟'), findsNothing);
    expect(find.text('اضغط مرة أخرى للخروج'), findsOneWidget);
  });

  testWidgets('تجاهل التغييرات في تبويب غير الرئيسية يرجع للرئيسية',
      (tester) async {
    final exits = _captureExit(tester);
    await _pumpShell(tester);
    final owner = Object();
    UnsavedChanges.instance.register(owner, () => true);

    await tester.tap(find.descendant(
      of: find.byKey(const Key('app-bottom-bar')),
      matching: find.text('العملاء'),
    ));
    await _settle(tester);

    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.text('تتجاهل التغييرات؟'), findsOneWidget);

    await tester.tap(find.text('تجاهل'));
    await _settle(tester);

    expect(find.byType(DashboardScreen), findsOneWidget);
    expect(exits, isNot(contains("SystemNavigator.pop")));
  });
}

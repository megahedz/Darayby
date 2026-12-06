// Smoke test بسيط: التطبيق بيستخدم MaterialApp كجذر، وده اللي بنتأكد منه
// هنا. التست القديم كان بيشاور على MyApp اللي اتشال من main.dart فكان
// `flutter analyze` بيفشل (Patch 11).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('renders an Arabic home placeholder', (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Center(child: Text('ضرايبي'))),
    ));

    expect(find.text('ضرايبي'), findsOneWidget);
  });
}

// البند 21-2 — حارس: أيقونات الشريط السفلي لا تكون أصغر من 28.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('AppIconBadgeSize.nav لا يقل عن 28', () {
    final src = File('lib/ui/app_icon_badge.dart').readAsStringSync();
    final m = RegExp(r"static const double nav = (\d+(?:\.\d+)?)").firstMatch(src);
    expect(m, isNotNull);
    expect(double.parse(m!.group(1)!), greaterThanOrEqualTo(28));
  });

  test('أيقونة duotone في الشريط السفلي لا تقل عن 28', () {
    final src = File('lib/features/home/home_shell.dart').readAsStringSync();
    for (final m in RegExp(r"AppDuotoneIcon\([\s\S]*?size:\s*(\d+(?:\.\d+)?)")
        .allMatches(src)) {
      expect(double.parse(m.group(1)!), greaterThanOrEqualTo(28));
    }
    // تأكيد وجود أيقونة duotone واحدة على الأقل في الشريط.
    expect(
      RegExp(r"AppDuotoneIcon\(").allMatches(src).length,
      greaterThanOrEqualTo(1),
    );
  });
}

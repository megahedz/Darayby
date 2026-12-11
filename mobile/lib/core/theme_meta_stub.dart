import 'package:flutter/services.dart';

import '../ui/app_palette.dart';

/// الموبايل/الديسكتوب: ألوان شريط الحالة والنظام تتبع وضع العرض.
void applyThemeMeta(AppPalette palette) {
  // الدالة ممكن تتنادى قبل أول إطار (load) — الحماية تمنع أي استثناء.
  try {
    SystemChrome.setSystemUIOverlayStyle(
      SystemUiOverlayStyle(
        statusBarColor: palette.surface,
        statusBarIconBrightness:
            palette.isDark ? Brightness.light : Brightness.dark,
        statusBarBrightness:
            palette.isDark ? Brightness.dark : Brightness.light,
        systemNavigationBarColor: palette.surface,
        systemNavigationBarIconBrightness:
            palette.isDark ? Brightness.light : Brightness.dark,
      ),
    );
  } catch (_) {}
}

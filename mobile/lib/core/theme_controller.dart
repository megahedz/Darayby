import 'package:flutter/material.dart';

import '../ui/app_palette.dart';
import '../ui/theme.dart';
import 'local_store.dart';
import 'theme_meta.dart';

/// وضع العرض: تلقائي (يتبع الجهاز) / فاتح / داكن — يتحفظ محليًا ويفضل بعد
/// إعادة التشغيل. الافتراضي «تلقائي».
class ThemeController extends ChangeNotifier with WidgetsBindingObserver {
  ThemeController._() {
    WidgetsBinding.instance.addObserver(this);
  }

  static final ThemeController instance = ThemeController._();

  /// نفس مفتاح `LocalStore.readMeta/saveMeta` (على الويب بيبقى
  /// `localStorage['darayby.meta.theme_mode']`، وده اللي index.html بيقراه
  /// قبل بناء التطبيق عشان meta theme-color).
  static const String storeKey = 'theme_mode';

  ThemeMode _mode = ThemeMode.system;
  bool _systemDark = false;

  ThemeMode get mode => _mode;

  bool get isDark => switch (_mode) {
        ThemeMode.dark => true,
        ThemeMode.light => false,
        ThemeMode.system => _systemDark,
      };

  Brightness get brightness => isDark ? Brightness.dark : Brightness.light;

  /// يستعيد الاختيار المحفوظ. الفشل لا يمنع الفتح — يرجع «تلقائي».
  Future<void> load() async {
    _systemDark = _platformIsDark;
    try {
      _mode = parse(await LocalStore.instance.readMeta(storeKey));
    } catch (_) {
      _mode = ThemeMode.system;
    }
    _syncPalette();
    notifyListeners();
  }

  Future<void> setMode(ThemeMode mode) async {
    if (_mode == mode) return;
    _mode = mode;
    _syncPalette();
    notifyListeners();
    try {
      await LocalStore.instance.saveMeta(storeKey, nameOf(mode));
    } catch (_) {
      // التخزين المحلي اختياري: الاختيار يشتغل في الجلسة الحالية على الأقل.
    }
  }

  @override
  void didChangePlatformBrightness() {
    final dark = _platformIsDark;
    if (dark == _systemDark) return;
    _systemDark = dark;
    if (_mode == ThemeMode.system) {
      _syncPalette();
      notifyListeners();
    }
  }

  bool get _platformIsDark =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness ==
      Brightness.dark;

  /// يطبّق الـpalette على الألوان العامة وعلى الـtheme_color في المتصفح.
  void _syncPalette() {
    final palette = isDark ? AppPalette.dark : AppPalette.light;
    AppColors.apply(palette);
    ThemeMeta.apply(palette);
  }

  static ThemeMode parse(String? raw) => switch (raw) {
        'dark' => ThemeMode.dark,
        'light' => ThemeMode.light,
        _ => ThemeMode.system,
      };

  static String nameOf(ThemeMode mode) => switch (mode) {
        ThemeMode.dark => 'dark',
        ThemeMode.light => 'light',
        ThemeMode.system => 'system',
      };
}

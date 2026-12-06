/// "Install the app on this device" support.
///
/// Web: the browser fires `beforeinstallprompt`; index.html keeps it and this
/// facade triggers it from the Flutter UI. Native: nothing to install.
library;

import 'app_installer_stub.dart'
    if (dart.library.js_interop) 'app_installer_web.dart' as platform;

class AppInstaller {
  /// True only when the browser has already offered an install prompt, i.e.
  /// the app is installable and not installed yet.
  static bool get canInstall => platform.platformCanPrompt;

  /// True while running inside an installed window / standalone display,
  /// or after the browser fired `appinstalled` (persisted flag).
  static bool get isInstalled => platform.platformIsInstalled;

  /// «مش دلوقتي» مضغوط خلال آخر 7 أيام.
  static bool get installSnoozed => platform.platformInstallSnoozed;

  /// iOS Safari: مفيش beforeinstallprompt، فبنعرض خطوات الإضافة يدويًا.
  static bool get isIosSafari => platform.platformIsIosSafari;

  /// إخفاء شريط التثبيت 7 أيام مع تذكر الاختيار.
  static void snoozeInstall([int days = 7]) => platform.snoozeInstall(days);

  /// Shows the real browser install dialog. Returns false when unavailable
  /// (iOS Safari, already installed, or no user gesture) — callers then show
  /// the manual "add to home screen" instructions.
  static Future<bool> install() => platform.promptInstall();
}

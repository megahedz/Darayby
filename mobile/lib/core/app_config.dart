import 'dart:async';

import 'package:package_info_plus/package_info_plus.dart';

import 'session.dart';

/// Central place for environment config.
///
/// 10.0.2.2 is the special alias the Android emulator uses to reach
/// "localhost" on the host machine it's running on. On a real device,
/// change this to your computer's LAN IP (e.g. http://192.168.1.20:8000)
/// with both devices on the same Wi-Fi.
class AppConfig {
  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:8000',
  );

  /// إصدار التطبيق كما هو مبني فعلًا — يُقرأ وقت الإقلاع من الحزمة نفسها:
  /// على الويب من `version.json` الذي يولّده البناء، وعلى أندرويد/سطح
  /// المكتب من بيانات الحزمة (المأخوذة بدورها من `version:` في pubspec).
  /// لا يُكتب رقم هنا يدويًا حتى لا يتخلّف عن pubspec بعد أي بناء جديد.
  static String appVersion = '';

  /// يقرأ رقم الإصدار مرة واحدة عند بدء التطبيق. لا يفشل أبدًا: لو تعذّرت
  /// القراءة (مثلًا أول فتح بدون إنترنت) يبقى الرقم فارغًا وتُخفى أماكن
  /// عرضه بدل أن تعرض رقمًا قديمًا مضلّلًا.
  static Future<void> loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform().timeout(const Duration(seconds: 5));
      appVersion = info.version;
    } catch (_) {
      appVersion = '';
    }
  }

  /// The company every screen operates on. Delegates to AppSession, which
  /// is set once after login — no screen needs to change now that auth
  /// picks the company at runtime instead of this being a hardcoded constant.
  static int get companyId {
    final id = AppSession.instance.companyId;
    assert(id != null, 'AppConfig.companyId read before a company was selected');
    return id ?? -1;
  }
}

/// الدخول السريع بالبصمة/الوجه — واجهة واحدة، والتنفيذ بيتغيّر حسب المنصة:
/// الأجهزة بتستخدم نافذة النظام (biometric_auth_io.dart)، والويب ما بيدعمش
/// (biometric_auth_stub.dart).
library;

import 'biometric_auth_stub.dart'
    if (dart.library.io) 'biometric_auth_io.dart' as platform;

class BiometricAuth {
  BiometricAuth._();

  /// الجهاز فيه بصمة أو وجه متسجّلة.
  static Future<bool> isAvailable() => platform.platformBiometricsAvailable();

  /// اسم الحماية على الجهاز: «البصمة» أو «الوجه».
  static Future<String?> label() => platform.platformBiometricLabel();

  /// نافذة التأكيد. ترجع true لو المستخدم اتأكد.
  static Future<bool> authenticate({required String reason}) =>
      platform.platformAuthenticateBiometric(reason: reason);
}

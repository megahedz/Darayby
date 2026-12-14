/// تنفيذ الأجهزة (أندرويد/iOS): بصمة الإصبع أو التعرف على الوجه من خلال
/// نافذة النظام نفسها (local_auth).
///
/// التطبيق ما بيشوفش ولا بيخزّن أي بصمة — النظام هو اللي بيتحقق، والتطبيق
/// بياخد «آه/لأ» بس.
library;

import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart';

final LocalAuthentication _auth = LocalAuthentication();

/// نصوص نافذة البصمة على أندرويد بالعربي بدل الافتراضي الإنجليزي.
/// (العنوان والزر بس — نص السبب بييجي من [platformAuthenticateBiometric].)
const List<AndroidAuthMessages> _androidMessages = <AndroidAuthMessages>[
  AndroidAuthMessages(
    signInTitle: 'الدخول السريع',
    signInHint: 'المس مستشعر البصمة',
    cancelButton: 'إلغاء',
  ),
];

/// هل الجهاز فيه بصمة/وجه متسجّلة فعلًا؟ (جهاز بيقفل بـPIN بس = مش مدعوم،
/// لأن الدخول السريع المطلوب بصمة/وجه.)
Future<bool> platformBiometricsAvailable() async {
  try {
    if (!await _auth.isDeviceSupported()) return false;
    final enrolled = await _auth.getAvailableBiometrics();
    return enrolled.isNotEmpty;
  } catch (_) {
    // جهاز قديم أو بدون قفل شاشة: نتعامل معاه كغير مدعوم بدل ما نكسر الشاشة.
    return false;
  }
}

/// اسم الحماية المتاحة على الجهاز لعرضه للمستخدم: «البصمة» / «الوجه».
Future<String?> platformBiometricLabel() async {
  try {
    final types = await _auth.getAvailableBiometrics();
    final face = types.contains(BiometricType.face);
    final finger = types.contains(BiometricType.fingerprint);
    if (face && finger) return 'البصمة أو الوجه';
    if (face) return 'الوجه';
    if (finger) return 'البصمة';
    if (types.isNotEmpty) return 'بصمة الجهاز';
  } catch (_) {}
  return null;
}

/// بتفتح نافذة البصمة/الوجه. ترجع true لو المستخدم اتأكد.
Future<bool> platformAuthenticateBiometric({required String reason}) async {
  try {
    return await _auth.authenticate(
      localizedReason: reason,
      authMessages: _androidMessages,
      // false: لو البصمة ما اشتغلتش، النظام يسمح بقفل الشاشة (PIN/نمط) كبديل
      // تاني غير كلمة مرور التطبيق.
      biometricOnly: false,
      // لو المستخدم راح لتطبيق تاني أثناء النافذة، نكمل التأكيد لما يرجع.
      persistAcrossBackgrounding: true,
    );
  } catch (_) {
    // مفيش بصمة متسجّلة، أو المستخدم قفل المحاولات، أو الجهاز مش داعم —
    // كلها معناها «ما اتفتحش»، والشاشة بتعرض طريق كلمة المرور.
    return false;
  }
}

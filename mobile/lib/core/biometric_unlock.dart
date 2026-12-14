import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'biometric_auth.dart';
import 'session.dart';

/// «الدخول السريع»: بعد أول دخول بكلمة المرور، التطبيق بيفتح ببصمة الجهاز
/// (أو التعرف على الوجه) بدل كتابة كلمة المرور كل مرة.
///
/// الجلسة نفسها محفوظة أصلًا في [AppSession]؛ اللي هنا مفتاح واحد بس:
/// «هل نطلب البصمة قبل ما نفتح الجلسة المحفوظة؟». مفيش أي سر بيتخزّن هنا،
/// والبصمة بتتحقق منها نافذة النظام — التطبيق ما بيشوفش ولا بيحفظ بصمة.
class BiometricUnlock extends ChangeNotifier {
  BiometricUnlock._();
  static final BiometricUnlock instance = BiometricUnlock._();

  static const _storage = FlutterSecureStorage();
  static const _kEnabled = 'hesabatak_biometric_unlock';
  static const _kLabel = 'hesabatak_biometric_label';

  bool _enabled = false;
  bool _locked = false;
  bool _supported = false;
  bool _prompting = false;
  String? _label;

  /// المستخدم فعّل الدخول السريع على الجهاز ده.
  bool get enabled => _enabled;

  /// التطبيق مقفول ومستنّي البصمة.
  bool get locked => _locked;

  /// الجهاز فيه بصمة/وجه متسجّلة (بتتحسب عند فتح التطبيق).
  bool get supported => _supported;

  /// نافذة البصمة مفتوحة دلوقتي — الأزرار بتتعطّل عشان ما تتفتحش مرتين.
  bool get prompting => _prompting;

  /// اسم الحماية على الجهاز، بيتكتب في الرسائل: «افتح بالبصمة».
  String get label => _label ?? 'البصمة';

  /// تُنادى مرة واحدة في main() قبل أول إطار: هل الجهاز بيدعم؟ هل مفعّل؟
  /// وهل نبدأ مقفولين؟
  Future<void> load() async {
    _supported = await BiometricAuth.isAvailable();
    try {
      _enabled = (await _storage.read(key: _kEnabled)) == '1';
      _label = await _storage.read(key: _kLabel);
    } catch (_) {
      _enabled = false;
    }
    // بصمة اتشالت من الجهاز: الدخول السريع مابقاش ممكن، بنسيبه متوقف.
    if (!_supported) _enabled = false;
    _locked = _enabled && AppSession.instance.isLoggedIn;
    notifyListeners();
  }

  /// تفعيل: نتأكد إن فيه بصمة متسجّلة، وبعدين نطلب تأكيد واحد فعلي —
  /// عشان ما نفعّلش حاجة مش شغالة.
  Future<bool> enable() async {
    if (!await BiometricAuth.isAvailable()) return false;
    _supported = true;
    _label = (await BiometricAuth.label()) ?? _label;
    final ok = await _authenticate('تأكيد تفعيل الدخول السريع');
    if (!ok) {
      notifyListeners();
      return false;
    }
    _enabled = true;
    _locked = false;
    notifyListeners();
    try {
      await _storage.write(key: _kEnabled, value: '1');
      if (_label != null) await _storage.write(key: _kLabel, value: _label);
    } catch (_) {
      // التخزين وقع: بنسيب الحالة في الذاكرة زي ما هي لهذه الجلسة.
    }
    return true;
  }

  /// إيقاف: التطبيق هيرجع يسأل كلمة المرور عند أول فتح زي الأول.
  Future<void> disable() async {
    _enabled = false;
    _locked = false;
    notifyListeners();
    try {
      await _storage.delete(key: _kEnabled);
    } catch (_) {}
  }

  /// محاولة فتح بالبصمة/الوجه. ترجع true لو التطبيق اتفتح.
  Future<bool> unlock() async {
    if (!_locked) return true;
    final ok = await _authenticate('افتح ضرايبي');
    if (ok) {
      _locked = false;
      notifyListeners();
    }
    return ok;
  }

  /// بعد دخول ناجح بكلمة المرور: التطبيق مفتوح خلاص، مفيش داعي لقفل.
  void markUnlocked() {
    if (!_locked) return;
    _locked = false;
    notifyListeners();
  }

  Future<bool> _authenticate(String reason) async {
    if (_prompting) return false;
    _prompting = true;
    notifyListeners();
    try {
      return await BiometricAuth.authenticate(reason: reason);
    } finally {
      _prompting = false;
      notifyListeners();
    }
  }
}

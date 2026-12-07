import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'app_config.dart';

/// Holds the logged-in user's token and which company is "active" right
/// now. A ChangeNotifier so main.dart can rebuild (login screen <-> app)
/// the moment auth state changes, without any state-management package.
///
/// Phase 5: the session now SURVIVES app restarts. Token, company and user
/// name are stored in flutter_secure_storage (Android Keystore-backed), and
/// restored once at startup by [restore] before the first frame renders.
/// A stale token simply gets a 401 on the next API call, which logs out —
/// no extra validation round-trip at startup.
class AppSession extends ChangeNotifier {
  AppSession._();
  static final AppSession instance = AppSession._();

  static const _storage = FlutterSecureStorage();
  static const _kToken = 'hesabatak_token';
  // Patch 11: refresh token (30 يوم) بيتخزّن مشفّرًا في نفس المخزن الآمن،
  // والـ access token القصير (30 دقيقة) بيتجدّد منه بصمت.
  static const _kRefreshToken = 'hesabatak_refresh_token';
  static const _kCompanyId = 'hesabatak_company_id';
  static const _kCompanyName = 'hesabatak_company_name';
  static const _kUserName = 'hesabatak_user_name';
  static const _kUserEmail = 'hesabatak_user_email';
  static const _kUserPhone = 'hesabatak_user_phone';
  static const _kEmailVerified = 'hesabatak_email_verified';
  // Patch 11: طلب إلغاء خرج لسه ما وصلش السيرفر (الشبكة قطعت أثناء الخروج).
  // بيتخزّن لوحده بعد مسح الجلسة، وبيتبعت عند أول اتصال.
  static const _kPendingLogout = 'hesabatak_pending_logout_token';
  static const _logoutTimeout = Duration(seconds: 10);

  String? _token;
  String? _refreshToken;
  int? _companyId;
  String? _companyName;
  String? _userName;
  String? _userEmail;
  String? _userPhone;
  bool _isPlatformAdmin = false;
  bool _emailVerified = false;

  String? get token => _token;
  String? get refreshToken => _refreshToken;
  int? get companyId => _companyId;
  String? get companyName => _companyName;
  String? get userName => _userName;
  String? get userEmail => _userEmail;
  String? get userPhone => _userPhone;

  /// هل الحساب ده أدمن منصة؟ السيرفر هو اللي بيقولها في /auth/me —
  /// ما بنخمّنهاش محليًا ولا من الاسم (Patch 7).
  bool get isPlatformAdmin => _isPlatformAdmin;

  /// هل الإيميل متأكد؟ لو لأ، «المزيد» بيعرض "أكّد إيميلك» عشان يفتح مكان
  /// يكتب فيه الكود — ولازم الإيميل يبقى متأكد لدخول لوحة الإدارة.
  bool get emailVerified => _emailVerified;
  bool get isLoggedIn => _token != null;
  bool get hasActiveCompany => _companyId != null;

  Future<void> setAuth({required String token, String? refreshToken,
                        String? userName, String? userEmail,
                        String? userPhone}) async {
    _token = token;
    _refreshToken = refreshToken;
    // حساب جديد أو حساب تاني: حالة التوثيق تُقرأ من /auth/me بعد الدخول.
    _emailVerified = false;
    _userName = _cleanName(userName);
    _userEmail = userEmail;
    _userPhone = userPhone;
    notifyListeners();
    await _storage.write(key: _kToken, value: token);
    if (refreshToken != null && refreshToken.isNotEmpty) {
      await _storage.write(key: _kRefreshToken, value: refreshToken);
    } else {
      await _storage.delete(key: _kRefreshToken);
    }
    final cleanedName = _cleanName(userName);
    if (cleanedName != null && cleanedName.isNotEmpty) {
      await _storage.write(key: _kUserName, value: cleanedName);
    } else {
      await _storage.delete(key: _kUserName);
    }
    if (userEmail != null) {
      await _storage.write(key: _kUserEmail, value: userEmail);
    }
    if (userPhone != null) {
      await _storage.write(key: _kUserPhone, value: userPhone);
    }
  }

  /// تحديث الإيميل/الموبايل من السيرفر (/auth/me) — للحسابات القديمة
  /// وللتعبئة المسبقة لنموذج «تواصل معنا».
  /// توكن جديد لنفس المستخدم (بعد تغيير كلمة المرور أو الخروج من كل
  /// الأجهزة) — من غير ما نلمس الاسم/الشركة/حالة التوثيق.
  Future<void> updateToken(String token) async {
    _token = token;
    notifyListeners();
    try {
      await _storage.write(key: _kToken, value: token);
    } catch (_) {}
  }

  /// Patch 11: بعد تدوير الـ refresh token (أو تغيير كلمة المرور/الخروج من
  /// كل الأجهزة) بنحدّث الاتنين مع بعض — ما بنلمسش الاسم/الشركة.
  Future<void> updateSession({required String access, String? refreshToken}) async {
    _token = access;
    if (refreshToken != null) _refreshToken = refreshToken;
    notifyListeners();
    try {
      await _storage.write(key: _kToken, value: access);
      if (refreshToken != null && refreshToken.isNotEmpty) {
        await _storage.write(key: _kRefreshToken, value: refreshToken);
      }
    } catch (_) {}
  }

  /// تحديث اسم المستخدم من /auth/me. يُستخدم بعد الدخول وعند كل start.
  /// لا نضع أبدًا رقم الموبايل أو الإيميل كاسم.
  Future<void> setUserName(String? name) async {
    final cleaned = _cleanName(name);
    if (cleaned == _userName) return;
    _userName = cleaned;
    notifyListeners();
    try {
      if (cleaned != null && cleaned.isNotEmpty) {
        await _storage.write(key: _kUserName, value: cleaned);
      } else {
        await _storage.delete(key: _kUserName);
      }
    } catch (_) {}
  }

  /// تنظيف الاسم: إذا كان فارغًا أو يشبه إيميل/موبايل، نرجع null.
  static String? _cleanName(String? raw) {
    if (raw == null) return null;
    final s = raw.trim();
    if (s.isEmpty) return null;
    // لا نقبل إيميل أو رقم موبايل كاسم
    if (s.contains('@')) return null;
    if (RegExp(r'^01[0-5]\d{8}$').hasMatch(s)) return null;
    if (RegExp(r'^\+?\d{7,}$').hasMatch(s)) return null;
    return s;
  }

  Future<void> setProfile({String? email, String? phone}) async {
    var changed = false;
    if (email != null && email.isNotEmpty && email != _userEmail) {
      _userEmail = email;
      await _storage.write(key: _kUserEmail, value: email);
      changed = true;
    }
    if (phone != null && phone.isNotEmpty && phone != _userPhone) {
      _userPhone = phone;
      await _storage.write(key: _kUserPhone, value: phone);
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// تُضبط من استجابة /auth/me — ما بنستنتجش التوثيق بنفسنا.
  Future<void> setEmailVerified(bool value) async {
    if (_emailVerified == value) return;
    _emailVerified = value;
    notifyListeners();
    try {
      await _storage.write(key: _kEmailVerified, value: value ? '1' : '0');
    } catch (_) {}
  }

  /// تُضبط من استجابة /auth/me — التطبيق ما بيستنتجش صلاحية الأدمن بنفسه.
  void setPlatformAdmin(bool value) {
    if (_isPlatformAdmin == value) return;
    _isPlatformAdmin = value;
    notifyListeners();
  }

  Future<void> setActiveCompany({required int id, required String name}) async {
    _companyId = id;
    _companyName = name;
    notifyListeners();
    await _storage.write(key: _kCompanyId, value: id.toString());
    await _storage.write(key: _kCompanyName, value: name);
  }

  /// Call once in main() before runApp. Restores the previous session, if
  /// any, so a returning user lands directly in their company.
  Future<void> restore() async {
    try {
      final token = await _storage.read(key: _kToken);
      if (token == null) return;
      _token = token;
      _refreshToken = await _storage.read(key: _kRefreshToken);
      final storedName = await _storage.read(key: _kUserName);
      _userName = _cleanName(storedName);
      _userEmail = await _storage.read(key: _kUserEmail);
      _userPhone = await _storage.read(key: _kUserPhone);
      _emailVerified =
          (await _storage.read(key: _kEmailVerified)) == '1';
      final companyIdStr = await _storage.read(key: _kCompanyId);
      if (companyIdStr != null) {
        _companyId = int.tryParse(companyIdStr);
        _companyName = await _storage.read(key: _kCompanyName);
      }
      notifyListeners();
    } catch (_) {
      // Corrupted or unreadable storage → treat as signed out; the login
      // screen is always the safe fallback. Never crash the app on restore.
      await logout();
    }
  }

  /// تسجيل خروج: إبلاغ السيرفر أولًا (إلغاء عائلة الـ refresh token) ثم
  /// مسح الجلسة المحلية — والخروج نفسه ما بيتوقفش أبدًا على الشبكة.
  ///
  /// لو النداء فشل بسبب الشبكة: بنخزّن الـ refresh token كطلب معلّق
  /// ([_kPendingLogout]) وبيتبعت عند أول اتصال (شوف [retryPendingLogout]).
  Future<void> logout() async {
    final refresh = _refreshToken;
    // النداء بيبدأ قبل مسح الجلسة، لكن ما بنستناهوش قبل مسحها: المستخدم
    // بيخرج فورًا حتى لو الشبكة مقطوعة أو السيرفر مش بيرد.
    final revoke = (refresh != null && refresh.isNotEmpty)
        ? _sendLogout(refresh)
        : Future<bool>.value(true);

    _token = null;
    _refreshToken = null;
    _companyId = null;
    _companyName = null;
    _userName = null;
    _userEmail = null;
    _userPhone = null;
    _isPlatformAdmin = false;
    _emailVerified = false;
    notifyListeners();
    try {
      await _storage.deleteAll();
    } catch (_) {
      // Storage already unusable — nothing more we can do here.
    }

    // بعد المسح: لو السيرفر ما اتلغاش عنده (شبكة/مهلة/5xx) نخزّن الطلب
    // المعلّق. الـ4xx معناه التوكن مرفوض/منتهي أصلًا فلا داعي لإعادته.
    if (!await revoke && refresh != null && refresh.isNotEmpty) {
      try {
        await _storage.write(key: _kPendingLogout, value: refresh);
      } catch (_) {
        // Best-effort: الخروج المحلي تم على أي حال.
      }
    }
  }

  /// POST /auth/logout — بيرجع true لو الإلغاء وصل (أو التوكن مرفوض أصلًا).
  Future<bool> _sendLogout(String refresh) async {
    try {
      final res = await http
          .post(
            Uri.parse('${AppConfig.apiBaseUrl}/auth/logout'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'refresh_token': refresh}),
          )
          .timeout(_logoutTimeout);
      return res.statusCode < 500;
    } catch (_) {
      return false; // شبكة/مهلة: الطلب يبقى معلّق ويتكرر عند أول اتصال
    }
  }

  /// إرسال طلب خروج معلّق (لو موجود). بيتنادى من SyncManager عند عودة
  /// الشبكة وعند كل محاولة دورية — idempotent وآمن لو مفيش طلب معلّق.
  Future<void> retryPendingLogout() async {
    String? pending;
    try {
      pending = await _storage.read(key: _kPendingLogout);
    } catch (_) {
      return;
    }
    if (pending == null || pending.isEmpty) return;
    if (await _sendLogout(pending)) {
      try {
        await _storage.delete(key: _kPendingLogout);
      } catch (_) {}
    }
  }
}

import 'dart:convert';

import 'package:flutter/material.dart';
import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/biometric_auth.dart';
import '../../core/biometric_unlock.dart';
import '../../core/session.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'verify_email_sheet.dart';
import '../../ui/app_icons.dart';

/// نتيجة نموذج تأسيس الشركة: الاسم + مكوّنات رأس المال
/// (نقدية + أصول مُنفقة على الشركة) — تُعرض في رسالة ما بعد الإنشاء.
class _CompanySetup {
  const _CompanySetup({
    required this.name,
    required this.cash,
    required this.assets,
    this.businessType = '',
    this.vatRegistered = false,
    this.vatRate = 14,
    this.taxCard = '',
  });
  final String name;
  final double cash;
  final double assets;

  /// إعدادات الشركة اللي تُحفظ فور إنشائها (نشاط + قيمة مضافة + بطاقة ضريبية).
  final String businessType;
  final bool vatRegistered;
  final double vatRate;
  final String taxCard;
  double get total => cash + assets;
}

/// شاشة الدخول — نفس لغة التصميم المرجعي: خلفية فاتحة بلمسات زرقاء ناعمة،
/// شعار ضرايبي في الأعلى، ثم بطاقة بيضاء بها الحقول وزر أزرق «تسجيل الدخول».
/// تتعامل مع الدخول وإنشاء الحساب الأول معًا (spec §56/§57).
///
/// ملاحظات ثبات الواجهة:
///  * عرض المحتوى محدود بـ 480 لوجيكًا حتى لا تتمدد البطاقة على الأجهزة
///    العريضة/التابلت، وكل الأبناء stretch حتى لا يعتمد التخطيط على عرض النص.
///  * التسميات قصيرة، وقواعد كلمة المرور في helperText حتى لا تفيض الحقول.
///  * أسفل الشاشة يظهر رقم الإصدار دائمًا — أسهل طريقة للتأكد أن الجهاز
///    يعمل على آخر APK.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _phoneController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isRegisterMode = false;
  bool _rememberMe = true;
  bool _loading = false;
  bool _obscure = true;
  String? _error;
  bool _isNetworkError = false;
  // Patch 7: الموافقة على سياسة الخصوصية إلزامية قبل إنشاء الحساب.
  bool _privacyAccepted = false;

  /// بعد 12 ثانية من الانتظار نعرض رسالة «السيرفر يستيقظ» حتى لا يظن المستخدم
  /// أن التطبيق تعلّق (الخطة المجانية على Render تستيقظ حتى ~45 ثانية).
  bool _wakingServer = false;
  late final Stopwatch _sw = Stopwatch()..start();

  void _checkWaking() {
    if (_loading && !_wakingServer && _sw.elapsedMilliseconds > 12000) {
      if (mounted) setState(() => _wakingServer = true);
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _phoneController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  /// تحقق محلي من صيغة البريد — نفس القاعدة المطبقة على السيرفر.
  static final RegExp _emailRe = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  /// مؤشر قوة كلمة المرور (0..3): طول 8+ وحرف ورقم.
  int get _passwordStrength {
    final p = _passwordController.text;
    if (p.isEmpty) return 0;
    var score = 0;
    if (p.length >= 8) score++;
    if (p.contains(RegExp(r'[A-Za-z]'))) score++;
    if (p.contains(RegExp(r'\d'))) score++;
    return score;
  }

  /// رسالة عربية مفهومة من رد الخطأ القادم من السيرفر ({"detail": "..."}) —
  /// أخطاء التسجيل (بريد مكرر/غير صالح، كلمة مرور ضعيفة) قابلة للإصلاح من
  /// المستخدم فنعرضها كما هي، وغير ذلك نعرض رسالة عامة.
  String _friendlyRegisterError(ApiException e) {
    if (e.statusCode == 422) {
      return 'هذه النسخة من التطبيق قديمة.\nحدّث التطبيق إلى آخر إصدار ثم أعد المحاولة.';
    }
    try {
      final detail = (jsonDecode(e.body) as Map<String, dynamic>)['detail'];
      if (detail is String && detail.isNotEmpty) return detail;
    } catch (_) {}
    return 'تعذر إنشاء الحساب. تأكد من البيانات وحاول مرة أخرى.';
  }

  /// قراءة /auth/me: هي اللي تحدد is_platform_admin وإيميل/موبايل الحساب.
  Future<void> _refreshProfile() async {
    try {
      final me = await _api.me();
      final email = me['email'] as String?;
      final phone = me['phone'] as String?;
      final fullName = me['full_name'] as String?;
      await AppSession.instance.setProfile(email: email, phone: phone);
      await AppSession.instance.setUserName(fullName);
      AppSession.instance.setPlatformAdmin(me['is_platform_admin'] == true);
      final verified = me['email_verified'] == true;
      await AppSession.instance.setEmailVerified(verified);
      // إيميل لسه مش متأكد (حساب قديم مثلًا): نفتح حوار الكود على طول —
      // ده بيمنع قفل لوحة الإدارة على صاحب حساب موجود بالفعل.
      if (!verified && email != null && email.trim().isNotEmpty) {
        await _askVerifyEmail(email);
      }
      // حساب قديم بدون إيميل: نطلبه مرة واحدة هنا (من غير ما نقفله).
      if (email == null || email.trim().isEmpty) {
        await _askCompleteProfile();
      }
    } catch (_) {
      // لو السيرفر ما ردّش، الدخول يكمل عادي — ما نمنعش المستخدم.
    }
  }

  /// حساب قديم (قبل Patch 7) بدون إيميل/موبايل: شاشة واحدة لإكمالهم.
  Future<void> _askCompleteProfile() async {
    final emailController = TextEditingController(text: _emailController.text.trim());
    final phoneController = TextEditingController(text: _phoneController.text.trim());
    String? error;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text('كمّل بيانات حسابك'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'محتاجين إيميلك ورقم موبايلك عشان نقدر نتواصل معاك. مرة واحدة بس.',
                style: TextStyle(fontSize: 12.5, height: 1.5),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: emailController,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'البريد الإلكتروني'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: phoneController,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'رقم الموبايل'),
              ),
              if (error != null) ...[
                const SizedBox(height: 10),
                Text(error!, style: TextStyle(color: AppColors.red, fontSize: 12)),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('لسه بعدين'),
            ),
            GradientButton(
              height: 40,
              compact: true,
              onPressed: () async {
                try {
                  await _api.completeProfile(
                    email: emailController.text.trim(),
                    phone: phoneController.text.trim(),
                  );
                  await _api.me().then((me) async {
                    await AppSession.instance.setProfile(
                        email: me['email'] as String?, phone: me['phone'] as String?);
                    await AppSession.instance.setUserName(me['full_name'] as String?);
                  });
                  if (ctx.mounted) Navigator.of(ctx).pop();
                } catch (e) {
                  setDialogState(() =>
                      error = 'تعذر الحفظ. تأكد من الإيميل والموبايل وحاول تاني.');
                }
              },
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
  }

  /// تأكيد الإيميل بعد التسجيل — الحوار نفسه مستخدم في «المزيد» كمان.
  Future<void> _askVerifyEmail(String email) async {
    await showVerifyEmailDialog(context, email: email);
  }

  /// عرض الدخول السريع بعد أول دخول بكلمة المرور على جهاز بيدعم البصمة.
  /// بيتسأل مرة واحدة بس (لو مفعّل خلاص مش بنسأل تاني)، وأي فشل هنا ما
  /// بيمنعش الدخول — الدخول تم خلاص بنجاح.
  Future<void> _offerBiometricUnlock() async {
    try {
      final unlock = BiometricUnlock.instance;
      if (unlock.enabled) return;
      if (!await BiometricAuth.isAvailable()) return;
      final label = (await BiometricAuth.label()) ?? 'البصمة';
      if (!mounted) return;
      final accept = await showDialog<bool>(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Text('الدخول السريع'),
            content: Text(
              'تحب المرة الجاية تفتح التطبيق بـ$label بدل ما تكتب كلمة المرور؟\n\n'
              'كلمة المرور هتفضل شغالة كطريقة بديلة، وتقدر تقفل الدخول السريع '
              'في أي وقت من «حسابي».',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('مش دلوقتي'),
              ),
              GradientButton(
                compact: true,
                height: 40,
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('فعّلها'),
              ),
            ],
          ),
        ),
      );
      if (accept != true) return;
      await unlock.enable();
    } catch (_) {
      // اقتراح اختياري — ما يوقفش الدخول لو حصلت مشكلة.
    }
  }

  Future<void> _submit() async {
    if (_loading) return; // حماية من الضغط المزدوج
    final phone = _phoneController.text.trim();
    final password = _passwordController.text;
    final email = _emailController.text.trim();

    // تحقق محلي قبل أي طلب شبكة — رسائل فورية وواضحة.
    if (_isRegisterMode && _nameController.text.trim().isEmpty) {
      setState(() => _error = 'من فضلك أكمل كل البيانات المطلوبة');
      return;
    }
    if (_isRegisterMode && !_emailRe.hasMatch(email)) {
      setState(() => _error = 'من فضلك أدخل بريدًا إلكترونيًا صحيحًا\nمثال: name@example.com');
      return;
    }
    if (_isRegisterMode &&
        (password.length < 8 || !password.contains(RegExp(r'[A-Za-z]')) || !password.contains(RegExp(r'\d')))) {
      setState(() => _error = 'كلمة المرور يجب أن تكون 8 أحرف على الأقل\nوتحتوي على حرف ورقم واحد على الأقل');
      return;
    }
    if (phone.isEmpty || password.isEmpty) {
      setState(() => _error = 'من فضلك أكمل كل البيانات المطلوبة');
      return;
    }
    // رقم الموبايل المصري: 11 رقم يبدأ بـ 010/011/012/015 — نفس قاعدة السيرفر.
    if (_isRegisterMode && !RegExp(r'^01[0-5]\d{8}$').hasMatch(phone)) {
      setState(() => _error = 'رقم الموبايل لازم يكون 11 رقم ويبدأ بـ 010 أو 011 أو 012 أو 015\nمثال: 01012345678');
      return;
    }
    // في الدخول: رقم الموبايل (11 رقم) أو الإيميل المسجّل — غير كده رسالة فورية.
    if (!_isRegisterMode &&
        (phone.contains('@')
            ? !_emailRe.hasMatch(phone)
            : !RegExp(r'^01[0-5]\d{8}$').hasMatch(phone))) {
      setState(() => _error =
          'اكتب رقم الموبايل (11 رقم يبدأ بـ 010/011/012/015)\nأو الإيميل اللي سجّلت بيه\nمثال: 01012345678 أو name@example.com');
      return;
    }
    if (_isRegisterMode && !_privacyAccepted) {
      setState(() => _error = 'لازم توافق على سياسة الخصوصية عشان تكمّل');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
      _isNetworkError = false;
      _wakingServer = false;
      _sw.reset();
    });
    // مؤقّت خفيف: بعد 12 ثانية من الانتظار نعرض رسالة استيقاظ السيرفر.
    Future.delayed(const Duration(seconds: 12), () => _checkWaking());
    try {
      final result = _isRegisterMode
          ? await _api.registerLong(
              fullName: _nameController.text.trim(),
              phone: phone,
              email: email,
              password: password,
              privacyAccepted: _privacyAccepted)
          : await _api.login(phone: phone, password: password);

      // أول دخول ناجح بكلمة المرور على جهاز فيه بصمة: نعرض عليه الدخول
      // السريع مرة واحدة — الاختيار ما بيمنعش الدخول لو حصلت مشكلة.
      if (!_isRegisterMode) {
        await _offerBiometricUnlock();
      }

      // دخل بكلمة المرور بنفسه: التطبيق مفتوح، مفيش داعي لقفل البصمة.
      // (قبل setAuth عشان شاشة القفل ما تلمحش ولو لإطار واحد.)
      BiometricUnlock.instance.markUnlocked();

      AppSession.instance.setAuth(
        token: result['access_token'] as String,
        refreshToken: result['refresh_token'] as String?,
        userName: _isRegisterMode ? _nameController.text.trim() : null,
        userEmail: _isRegisterMode ? email : (result['email'] as String?),
        userPhone: phone,
      );

      await _resolveActiveCompany();
      // الصلاحيات والحقول المؤكدة من السيرفر — مش من الاسم ولا التخمين.
      await _refreshProfile();
      if (_isRegisterMode) {
        await _askVerifyEmail(email);
      }
    } on ApiException catch (e) {
      setState(() {
        if (_isRegisterMode) {
          _error = _friendlyRegisterError(e);
        } else if (e.statusCode == 401) {
          _error = 'رقم الهاتف أو كلمة المرور غير صحيحة';
        } else {
          _error = 'تعذر تسجيل الدخول. حاول مرة أخرى.';
        }
      });
    } on ApiNetworkException {
      // spec §49: never show raw socket/DNS details to the user. errno = 7
      // ("No address associated with hostname") means the phone's network
      // couldn't resolve the server's name — usually a mobile-network DNS
      // hiccup, Private DNS, or a VPN/ad-blocker app. Point the user at the
      // practical fixes instead of the exception text.
      setState(() {
        _isNetworkError = true;
        // الخطة المجانية للسيرفر بتنام بعد 15 دقيقة خمول. لو الطلب أخد وقت
        // طويل وفشل، الأغلب إنه كان بيصحى — فمنوجّهش المستخدم لإعدادات
        // الشبكة من غير داعي.
        final waking = _sw.elapsed >= const Duration(seconds: 30);
        _error = 'تعذر الاتصال بالسيرفر، حاول تاني';
      });
    } catch (e) {
      setState(() => _error = _isRegisterMode
          ? 'تعذر إنشاء الحساب. جرّب مرة أخرى.'
          : 'تعذر تسجيل الدخول. حاول مرة أخرى.');
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _wakingServer = false;
        });
      }
    }
  }

  /// After login: use the user's first company if they have one, otherwise
  /// prompt them to create their first company right here (spec §56/§57's
  /// onboarding — "ابدأ الآن" → إنشاء الشركة — folded into the login flow
  /// so a brand-new user doesn't hit a dead end after registering).
  /// بعد الإنشاء مباشرة تظهر رسالة تأسيس فيها مقدار رأس المال ووصفه
  /// (نقدية في الخزينة + أصول مُنفقة على الشركة) ويُقيَّد على السيرفر.
  Future<void> _resolveActiveCompany() async {
    try {
      final companies = await _api.listMyCompanies();
      if (companies.isNotEmpty) {
        final first = companies.first as Map<String, dynamic>;
        AppSession.instance.setActiveCompany(id: first['id'] as int, name: first['name'] as String);
        return;
      }
      if (!mounted) return;
      final setup = await _promptForCompanySetup();
      if (setup == null || setup.name.isEmpty) return;
      final created = await _api.createCompany(
          name: setup.name,
          businessType: setup.businessType.isEmpty ? 'عام' : setup.businessType);
      final companyId = created['id'] as int;
      AppSession.instance.setActiveCompany(id: companyId, name: created['name'] as String);

      // إعدادات الضريبة اللي اختارها اللي بيعمل الشركة — تُحفظ فور الإنشاء
      // بدل ما يفتح الإعدادات ويلاقيها فاضية. الفشل هنا لا يوقف الإنشاء.
      try {
        await _api.updateSettings(
          companyId,
          businessType: setup.businessType.isEmpty ? null : setup.businessType,
          vatRegistered: setup.vatRegistered,
          vatEnabled: setup.vatRegistered,
          vatRate: setup.vatRegistered ? setup.vatRate : null,
          taxCardNo: setup.taxCard.isEmpty ? null : setup.taxCard,
        );
      } catch (_) {
        // تُعدّل لاحقًا من «الإعدادات» — الحساب نفسه اتعمل خلاص.
      }

      // رسالة التأسيس: نقيّد رأس المال (نقدية + أصول) ثم نعرض الملخّص.
      var capitalPosted = false;
      if (setup.total > 0) {
        try {
          await _api.postCapital(
            companyId: companyId,
            amount: setup.cash,
            method: 'cash',
            assetsAmount: setup.assets,
          );
          capitalPosted = true;
        } catch (_) {
          capitalPosted = false; // تُعرض رسالة «أضفه لاحقًا» بدل فشل التسجيل
        }
      }
      if (!mounted) return;
      await _showCompanyCreated(created['name'] as String, setup,
          capitalPosted: capitalPosted);
    } on ApiNetworkException {
      if (mounted) {
        setState(() => _error = 'تعذر الاتصال بالسيرفر. تأكد من اتصالك بالإنترنت وحاول مرة أخرى.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'تعذر تجهيز الشركة. حاول مرة أخرى.');
      }
    }
  }

  /// نموذج تأسيس الشركة: الاسم + مكوّنات رأس المال المطلوب عرضها في رسالة
  /// ما بعد الإنشاء. القيم اختيارية (0 = بدون رأس مال الآن).
  Future<_CompanySetup?> _promptForCompanySetup() {
    final nameController = TextEditingController();
    final businessController = TextEditingController();
    final taxCardController = TextEditingController();
    final vatRateController = TextEditingController(text: '14');
    final cashController = TextEditingController();
    final assetsController = TextEditingController();
    var vatRegistered = true;
    return showDialog<_CompanySetup>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Text('أهلاً بك في ضرايبي'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('تابع شغلك واعرف مكسبك بسهولة. ابدأ بإدخال اسم مشروعك:'),
                  const SizedBox(height: 12),
                  TextField(
                    controller: nameController,
                    autofocus: true,
                    decoration: const InputDecoration(labelText: 'اسم المشروع أو المحل'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: businessController,
                    decoration: const InputDecoration(
                        labelText: 'نشاط المشروع (اختياري)',
                        hintText: 'محل / ورشة / مقاولات…'),
                  ),
                  const SizedBox(height: 16),
                  Text('إعدادات الضريبة',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: AppColors.navy)),
                  const SizedBox(height: 4),
                  Text(
                    'الإجابات دي بتضبط حساب الضريبة من أول يوم — وتقدر تعدّلها بعدين من «الإعدادات».',
                    style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                  ),
                  SwitchListTile(
                    value: vatRegistered,
                    onChanged: (v) => setDialogState(() => vatRegistered = v),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('الشركة مسجلة في القيمة المضافة',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                    subtitle: Text('لو مش مسجلة: التطبيق هيخفي حقول الضريبة',
                        style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary)),
                  ),
                  if (vatRegistered) ...[
                    TextField(
                      controller: vatRateController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                          labelText: 'نسبة ض.ق.م %', suffixText: '%'),
                    ),
                    const SizedBox(height: 10),
                  ],
                  TextField(
                    controller: taxCardController,
                    decoration: const InputDecoration(
                      labelText: 'رقم البطاقة الضريبية (اختياري)',
                      hintText: 'الرقم اللي بيظهر في إقرارات الضريبة',
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text('رأس المال (اختياري)',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: AppColors.navy)),
                  const SizedBox(height: 4),
                  Text(
                    'اكتب مقدار رأس المال وتوزيعه: النقدي في الخزينة، وقيمة الأصول التي صرفتها على الشركة (معدات/أثاث/بضاعة).',
                    style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: cashController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'نقدية في الخزينة', suffixText: 'ج.م'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: assetsController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'أصول (ما تم صرفه على الشركة)',
                      hintText: 'معدات، أثاث، بضاعة…',
                      suffixText: 'ج.م',
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              GradientButton(
                onPressed: () => Navigator.of(ctx).pop(_CompanySetup(
                  name: nameController.text.trim(),
                  cash: _nonNegative(cashController.text),
                  assets: _nonNegative(assetsController.text),
                  businessType: businessController.text.trim(),
                  vatRegistered: vatRegistered,
                  vatRate: double.tryParse(vatRateController.text.trim()) ?? 14,
                  taxCard: taxCardController.text.trim(),
                )),
                compact: true,
                height: 40,
                child: const Text('ابدأ الآن'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static double _nonNegative(String raw) {
    final v = double.tryParse(raw.trim()) ?? 0;
    return v > 0 ? v : 0;
  }

  /// رسالة ما بعد إنشاء الشركة: مقدار رأس المال ووصفه (نقدية + أصول).
  Future<void> _showCompanyCreated(String companyName, _CompanySetup setup,
      {required bool capitalPosted}) async {
    final total = setup.total;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text('تم إنشاء شركتك ✓'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('الشركة: $companyName',
                  style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.navy)),
              const SizedBox(height: 12),
              if (total > 0) ...[
                Text('مقدار رأس المال: ${AppFmt.money(total)}',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.navy)),
                const SizedBox(height: 8),
                _capitalLine('نقدية في الخزينة', setup.cash),
                const SizedBox(height: 4),
                _capitalLine('أصول (ما تم صرفه على الشركة)', setup.assets),
                const SizedBox(height: 10),
                Text(
                  capitalPosted
                      ? 'سُجِّل رأس المال قيدًا محاسبيًا: نقدية/أصول مدين — رأس المال دائن.'
                      : 'تعذر تسجيل رأس المال الآن — أضِفه لاحقًا من «إيداع رأس مال».',
                  style: TextStyle(
                      fontSize: 12,
                      color: capitalPosted ? AppColors.greenDark : AppColors.red),
                ),
              ] else
                Text('لم تُدخل رأس مالًا الآن — يمكنك إضافته لاحقًا من «إيداع رأس مال».',
                    style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
            ],
          ),
          actions: [
            GradientButton(
              onPressed: () => Navigator.of(ctx).pop(),
              compact: true,
              height: 40,
              child: const Text('ابدأ'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _capitalLine(String label, double value) => Row(
        children: [
          Icon(AppIcons.dot, size: 20, color: AppColors.primary),
          const SizedBox(width: 8),
          Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
          Text(AppFmt.money(value),
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.navy)),
        ],
      );

  /// الدخول بجوجل: الربط مع السيرفر (OAuth) لم يكتمل بعد — نوضح للمستخدم
  /// ماذا سيتاح قريبًا بدل زر صامت لا يفعل شيئًا.
  void _showGooglePendingInfo() {
    showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text('الدخول بحساب Google'),
          content: const Text(
            'تسجيل الدخول بجوجل قيد التهيئة على السيرفر وسيصاح قريبًا.\n\n'
            'حتى ذلك الحين: سجّل ببريدك ورقم هاتفك وكلمة مرور — كلمة المرور محفوظة مشفرة (bcrypt) ولا يستطيع أحد قراءتها.',
          ),
          actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('حسنًا'))],
        ),
      ),
    );
  }

  /// «نسيت كلمة المرور؟» — لا يوجد بعد endpoint لاستعادة كلمة المرور، فنشرح
  /// ذلك بصراحة بدل الزر المضلل الذي كان يبدّل لوضع التسجيل فقط.
  void _showForgotPasswordDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text('استعادة كلمة المرور'),
          content: const Text(
            'استعادة كلمة المرور تلقائيًا غير متاحة بعد.\n\n'
            'تواصل مع مالك المشروع لإعادة تعيينها، أو أنشئ حسابًا جديدًا برقم هاتف مختلف.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('حسنًا')),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        // نفس تدرّج الصفحة في الوضعين: لمحة أخضر أعلى ثم خلفية التطبيق.
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [AppColors.accentSoft, AppColors.bg, AppColors.bg],
          ),
        ),
        child: SafeArea(
          child: Center(
            // ConstraintBox يمنع تمدد البطاقة على الشاشات العريضة، و
            // SingleChildScrollView يسمح بالتمرير عند فتح لوحة المفاتيح.
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // زر التثبيت فوق أول ما الموقع يفتح (ويب فقط).
                    const InstallTopBanner(),
                    const SizedBox(height: 12),
                    // شعار داخل بلاطة بيضاء أنيقة
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(24),
                          boxShadow: AppShadows.card,
                        ),
                        child: const HesabatakLogo(size: 76),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      _isRegisterMode ? 'أنشئ حسابك' : 'أهلاً بعودتك',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 25,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.6,
                          color: AppColors.navy),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _isRegisterMode
                          ? 'دقيقة واحدة وتبدأ في تسجيل حسابات مشروعك'
                          : 'سجّل الدخول لمتابعة حساباتك ومبيعاتك',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13.5, height: 1.5, color: AppColors.textSecondary),
                    ),
                    const SizedBox(height: 10),
                    // طمأنة صريحة: كلمة المرور مشفرة دائمًا على السيرفر.
                    Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: AppColors.greenTint,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(AppIcons.lock, size: 20, color: AppColors.greenDark),
                            SizedBox(width: 5),
                            Text('كلمة المرور محفوظة مشفرة (bcrypt)',
                                style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.greenDark)),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    SectionCard(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_isRegisterMode) ...[
                            TextField(
                              controller: _nameController,
                              textInputAction: TextInputAction.next,
                              decoration: const InputDecoration(
                                labelText: 'الاسم',
                                prefixIcon: Icon(AppIcons.user),
                              ),
                            ),
                            const SizedBox(height: 14),
                            TextField(
                              controller: _emailController,
                              keyboardType: TextInputType.emailAddress,
                              autocorrect: false,
                              textInputAction: TextInputAction.next,
                              decoration: const InputDecoration(
                                labelText: 'البريد الإلكتروني',
                                hintText: 'name@example.com',
                                prefixIcon: Icon(AppIcons.emailAlt),
                              ),
                            ),
                            const SizedBox(height: 14),
                          ],
                          TextField(
                            controller: _phoneController,
                            // السيرفر بيقبل رقم الموبايل أو الإيميل اللي سجّلت
                            // بيه — مفيش اسم مستخدم منفصل.
                            keyboardType: TextInputType.emailAddress,
                            autocorrect: false,
                            enableSuggestions: false,
                            textInputAction: TextInputAction.next,
                            decoration: InputDecoration(
                              // في التسجيل: رقم الموبايل بس. في الدخول: رقم أو إيميل.
                              labelText: _isRegisterMode
                                  ? 'رقم الموبايل'
                                  : 'رقم الموبايل أو الإيميل',
                              hintText: _isRegisterMode
                                  ? '01xxxxxxxxx'
                                  : '01xxxxxxxxx أو name@example.com',
                              prefixIcon: Icon(_isRegisterMode
                                  ? AppIcons.device
                                  : AppIcons.user),
                            ),
                          ),
                          const SizedBox(height: 14),
                          TextField(
                            controller: _passwordController,
                            obscureText: _obscure,
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              labelText: 'كلمة المرور',
                              helperText: _isRegisterMode ? '8 أحرف على الأقل مع رقم' : null,
                              prefixIcon: const Icon(AppIcons.lock),
                              suffixIcon: IconButton(
                                tooltip: _obscure
                                    ? 'إظهار كلمة المرور'
                                    : 'إخفاء كلمة المرور',
                                icon: Icon(_obscure
                                    ? AppIcons.visibility
                                    : AppIcons.visibilityOff),
                                onPressed: () => setState(() => _obscure = !_obscure),
                              ),
                            ),
                          ),
                          if (_isRegisterMode && _passwordController.text.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                for (var i = 0; i < 3; i++)
                                  Expanded(
                                    child: Container(
                                      height: 4,
                                      margin: EdgeInsetsDirectional.only(end: i == 2 ? 0 : 6),
                                      decoration: BoxDecoration(
                                        color: i < _passwordStrength
                                            ? (_passwordStrength == 1
                                                ? AppColors.red
                                                : _passwordStrength == 2
                                                    ? AppColors.amber
                                                    : AppColors.greenDark)
                                            : AppColors.greyTint,
                                        borderRadius: BorderRadius.circular(2),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _passwordStrength < 2 ? 'كلمة مرور ضعيفة' : 'كلمة مرور جيدة',
                              style: TextStyle(
                                fontSize: 11,
                                color: _passwordStrength < 2 ? AppColors.red : AppColors.greenDark,
                              ),
                            ),
                          ],
                          if (_error != null) ...[
                            const SizedBox(height: 12),
                            SelectableText(_error!,
                                style: TextStyle(color: AppColors.red, fontSize: 13),
                                textAlign: TextAlign.center),
                          ],
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  SizedBox(
                                    height: 22,
                                    width: 22,
                                    child: Checkbox(
                                      value: _rememberMe,
                                      activeColor: AppColors.primary,
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                                      onChanged: _loading ? null : (v) => setState(() => _rememberMe = v ?? true),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text('تذكّني', style: TextStyle(fontSize: 13.5, color: AppColors.navy)),
                                ],
                              ),
                              TextButton(
                                onPressed: _loading
                                    ? null
                                    : () {
                                        if (_isRegisterMode) {
                                          setState(() => _isRegisterMode = false);
                                        } else {
                                          _showForgotPasswordDialog();
                                        }
                                      },
                                child: Text(
                                  _isRegisterMode ? 'لديك حساب؟ سجّل الدخول' : 'نسيت كلمة المرور؟',
                                  style: TextStyle(fontSize: 13, color: AppColors.primary),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          // السيرفر على الخطة المجانية قد يكون نائمًا؛ أول عملية
                          // تسجيل بعد فترة خمول قد تستغرق حتى دقيقة — نوضح ذلك
                          // للمستخدم حتى لا يظن أن الزر معلّق.
                          if (_isRegisterMode && !_loading) ...[
                            Text(
                              'ملاحظة: أول تسجيل بعد فترة راحة قد يستغرق حتى دقيقة.',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary.withOpacity(0.9)),
                            ),
                            const SizedBox(height: 6),
                          ],
                          if (_isRegisterMode) ...[
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: AppColors.greyTint,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const Text(
                                'بنحتفظ بإسم شركتك وإيميلك ورقم موبايلك للتواصل معاك وتحسين الخدمة. '
                                'المالك ما بيشوفش أي بيانات مالية أو فواتير أو عملاء أو موردين أو مرتبات عندك، '
                                'وبياناتك مشفّرة ومعزولة عن باقي الشركات.',
                                style: TextStyle(fontSize: 11, height: 1.6),
                              ),
                            ),
                            Row(
                              children: [
                                SizedBox(
                                  height: 22,
                                  width: 22,
                                  child: Checkbox(
                                    value: _privacyAccepted,
                                    activeColor: AppColors.primary,
                                    shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(6)),
                                    onChanged: _loading
                                        ? null
                                        : (v) => setState(() => _privacyAccepted = v ?? false),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                const Expanded(
                                  child: Text('موافق على الشروط وسياسة الخصوصية',
                                      style: TextStyle(fontSize: 12.5)),
                                ),
                              ],
                            ),
                          ],
                          GradientButton(
                            onPressed: _loading ? null : _submit,
                            child: _loading
                                ? Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      const SizedBox(
                                          height: 18,
                                          width: 18,
                                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
                                      const SizedBox(width: 10),
                                      Flexible(
                                        child: Text(
                                            _wakingServer
                                                ? 'السيرفر يستيقظ — لحظات ويتم الدخول…'
                                                : _isRegisterMode
                                                    ? 'جارٍ إنشاء الحساب…'
                                                    : 'جارٍ تسجيل الدخول…',
                                            overflow: TextOverflow.ellipsis),
                                      ),
                                    ],
                                  )
                                : Text(_isRegisterMode ? 'إنشاء حساب' : 'تسجيل الدخول'),
                          ),
                          if (_wakingServer) ...[
                            const SizedBox(height: 8),
                            Text(
                              'الخطة المجانية للسيرفر تحتاج حتى دقيقة للاستيقاظ بعد فترة خمول — المحاولة مستمرة تلقائيًا.',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 11.5, color: AppColors.greenDark),
                            ),
                          ],
                          if (_isNetworkError && !_loading) ...[
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed: _submit,
                              icon: const Icon(AppIcons.refresh),
                              label: const Text('إعادة المحاولة'),
                            ),
                          ],
                          if (!_isRegisterMode) ...[
                            const SizedBox(height: 4),
                            TextButton(
                              onPressed: _loading ? null : () => setState(() => _isRegisterMode = true),
                              child: Text('حساب جديد؟ أنشئ حسابًا',
                                  style: TextStyle(color: AppColors.textSecondary)),
                            ),
                          ],
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              const Expanded(child: Divider()),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                                child: Text('أو',
                                    style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                              ),
                              const Expanded(child: Divider()),
                            ],
                          ),
                          const SizedBox(height: 6),
                          // الدخول بجوجل: يتطلب ربط حساب جوجل بحسابك على
                          // السيرفر (OAuth) — التهيئة موثقة في CI؛ حتى اكتمال
                          // الربط يظهر تنبيه واضح بدل الفشل الصامت.
                          OutlinedButton.icon(
                            onPressed: _loading ? null : _showGooglePendingInfo,
                            icon: const Icon(AppIcons.device, size: 24),
                            label: const Text('المتابعة بحساب Google'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.navy,
                              side: BorderSide(color: AppColors.greyTint),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    // رقم الإصدار ظاهر دائمًا في شاشة الدخول — للتأكد فورًا أن
                    // الجهاز يعمل على آخر APK بعد التحديث.
                    Text(
                      AppConfig.appVersion.isEmpty
                          ? 'ضرايبي'
                          : 'ضرايبي • إصدار ${AppConfig.appVersion}',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

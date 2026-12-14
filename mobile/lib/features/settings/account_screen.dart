import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/biometric_unlock.dart';
import '../../core/session.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import 'theme_mode_section.dart';
import 'two_factor_screen.dart';
import '../../ui/app_icons.dart';
import '../../ui/fancy.dart';

/// «حسابي» — Patch 10.
///
/// «اسم المستخدم» هنا = اسم العرض (full_name)؛ الدخول يفضل بالموبايل أو
/// الإيميل. المتاح: تعديل الاسم، تغيير كلمة المرور، المصادقة الثنائية،
/// الخروج من كل الأجهزة. الإيميل/الموبايل للعرض فقط.
class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key});

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _nameController = TextEditingController();
  final _currentPassword = TextEditingController();
  final _newPassword = TextEditingController();
  final _confirmPassword = TextEditingController();

  bool _loading = true;
  bool _savingName = false;
  bool _savingPassword = false;
  bool _offline = false;
  bool _showCurrent = false;
  bool _showNew = false;
  bool _showConfirm = false;

  String? _email;
  String? _phone;
  bool _emailVerified = false;
  bool _totpEnabled = false;
  // الدخول السريع بالبصمة/الوجه (أندرويد/iOS فقط — الويب ما بيدعمهاش).
  bool _biometricEnabled = BiometricUnlock.instance.enabled;
  bool _savingBiometric = false;
  int _recoveryRemaining = 0;
  DateTime? _createdAt;

  @override
  void initState() {
    super.initState();
    _nameController.text = AppSession.instance.userName ?? '';
    _load();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _currentPassword.dispose();
    _newPassword.dispose();
    _confirmPassword.dispose();
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  String _message(Object error) {
    if (error is ApiNetworkException) {
      return 'محتاج نت لتعديل بياناتك. اتأكد من الاتصال وحاول تاني.';
    }
    if (error is ApiException) {
      return error.serverMessage ?? 'تعذر تنفيذ العملية. حاول تاني.';
    }
    return 'تعذر تنفيذ العملية. حاول تاني.';
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _offline = false;
    });
    try {
      final me = await _api.me();
      if (!mounted) return;
      final name = me['full_name']?.toString();
      await AppSession.instance.setUserName(name);
      await AppSession.instance.setProfile(
        email: me['email']?.toString(),
        phone: me['phone']?.toString(),
      );
      await AppSession.instance.setEmailVerified(me['email_verified'] == true);
      if (!mounted) return;
      setState(() {
        _email = me['email']?.toString();
        _phone = me['phone']?.toString();
        _emailVerified = me['email_verified'] == true;
        _totpEnabled = me['totp_enabled'] == true;
        _recoveryRemaining =
            (me['recovery_codes_remaining'] as num?)?.toInt() ?? 0;
        _createdAt = DateTime.tryParse(me['created_at']?.toString() ?? '');
        if (!_savingName) _nameController.text = name ?? '';
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _offline = error is ApiNetworkException;
      });
      // أوفلاين: بنعرض الاسم المخزّن محليًا — ما بنفقدش الشاشة.
      _nameController.text = AppSession.instance.userName ?? _nameController.text;
    }
  }

  Future<void> _toggleBiometric(bool value) async {
    if (value) {
      setState(() => _savingBiometric = true);
      final ok = await BiometricUnlock.instance.enable();
      if (!mounted) return;
      setState(() {
        _savingBiometric = false;
        _biometricEnabled = BiometricUnlock.instance.enabled;
      });
      if (!ok) {
        _snack('ما قدرناش نتأكد من البصمة. اتأكد إنها متسجّلة على الجهاز وجرّب تاني.');
      }
      return;
    }
    await BiometricUnlock.instance.disable();
    if (!mounted) return;
    setState(() => _biometricEnabled = false);
    _snack('اتقفل الدخول السريع. التطبيق هيسأل كلمة المرور عند أول فتح.');
  }

  Future<void> _saveName() async {
    final name = _nameController.text.trim();
    if (name.length < 2) {
      _snack('الاسم لازم يكون حرفين على الأقل.');
      return;
    }
    setState(() => _savingName = true);
    try {
      final body = await _api.updateProfile(name);
      await AppSession.instance.setUserName(body['full_name']?.toString());
      if (mounted) _nameController.text = body['full_name']?.toString() ?? name;
      _snack('تم حفظ الاسم.');
    } catch (error) {
      _snack(_message(error));
    } finally {
      if (mounted) setState(() => _savingName = false);
    }
  }

  Future<void> _changePassword() async {
    final current = _currentPassword.text;
    final next = _newPassword.text;
    if (current.isEmpty || next.isEmpty) {
      _snack('اكتب كلمة المرور الحالية والجديدة.');
      return;
    }
    if (next != _confirmPassword.text) {
      _snack('تأكيد كلمة المرور مش مطابق.');
      return;
    }
    setState(() => _savingPassword = true);
    try {
      final body = await _api.changePassword(
          currentPassword: current, newPassword: next);
      final token = body['access_token']?.toString();
      if (token != null && token.isNotEmpty) {
        await AppSession.instance.updateSession(
            access: token, refreshToken: body['refresh_token']?.toString());
      }
      _currentPassword.clear();
      _newPassword.clear();
      _confirmPassword.clear();
      _snack('تم تغيير كلمة المرور.');
    } catch (error) {
      _snack(_message(error));
    } finally {
      if (mounted) setState(() => _savingPassword = false);
    }
  }

  Future<void> _logoutAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تسجيل الخروج من كل الأجهزة'),
          content: const Text(
              'هيتم الخروج من كل الأجهزة التانية، والجهاز ده هيفضل داخل.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('تأكيد')),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    try {
      final body = await _api.logoutAll();
      final token = body['access_token']?.toString();
      if (token != null && token.isNotEmpty) {
        await AppSession.instance.updateSession(
            access: token, refreshToken: body['refresh_token']?.toString());
      }
      _snack('تم تسجيل الخروج من كل الأجهزة التانية.');
    } catch (error) {
      _snack(_message(error));
    }
  }

  Future<void> _openTwoFactor() async {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => TwoFactorScreen(
            initiallyEnabled: _totpEnabled,
            recoveryRemaining: _recoveryRemaining)));
    if (mounted) _load();
  }

  static String _strengthHint(String password) {
    if (password.isEmpty) return '8 أحرف على الأقل، وفيها حرف ورقم.';
    if (password.length < 8) return 'كلمة المرور قصيرة — 8 أحرف على الأقل.';
    final hasLetter = RegExp(r'[A-Za-z]').hasMatch(password);
    final hasDigit = RegExp(r'\d').hasMatch(password);
    if (!hasLetter || !hasDigit) return 'لازم تحتوي على حرف ورقم واحد على الأقل.';
    if (password.length >= 12) return 'كلمة مرور قوية ✓';
    return 'كلمة مرور مقبولة — الأطول أقوى.';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: const AppHeader(title: 'حسابي', showBack: true),
      body: _loading
          ? const Center(child: AppLoader())
          : ListView(
              padding: PageContainer.paddingOf(context, width: PageWidth.form, top: 16, bottom: 28),
              children: [
                if (_offline) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.amberTint,
                      borderRadius: BorderRadius.circular(AppRadius.card),
                    ),
                    child: Text(
                      'أوفلاين — بتشوف آخر بيانات محفوظة. تعديل الاسم أو كلمة '
                      'المرور محتاج نت.',
                      style: TextStyle(fontSize: 12.5, color: AppColors.warnFg),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                const SectionHeader('بياناتي'),
                SectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _nameController,
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(labelText: 'اسم العرض'),
                      ),
                      const SizedBox(height: 10),
                      GradientButton.icon(
                        onPressed: _savingName ? null : _saveName,
                        icon: const Icon(AppIcons.save, size: 20),
                        label: Text(_savingName ? 'جاري الحفظ…' : 'حفظ الاسم'),
                      ),
                      const SizedBox(height: 18),
                      _ReadOnlyRow(
                        label: 'البريد الإلكتروني',
                        value: (_email?.isNotEmpty ?? false) ? _email! : 'غير مسجّل',
                        trailing: (_email?.isNotEmpty ?? false)
                            ? StatusPill(_emailVerified ? 'موثّق' : 'غير موثّق',
                                tone: _emailVerified
                                    ? PillTone.ok
                                    : PillTone.warn)
                            : null,
                      ),
                      const SizedBox(height: 12),
                      _ReadOnlyRow(
                        label: 'رقم الموبايل',
                        value: (_phone?.isNotEmpty ?? false) ? _phone! : 'غير مسجّل',
                      ),
                      const SizedBox(height: 12),
                      _ReadOnlyRow(
                        label: 'تاريخ التسجيل',
                        value: _createdAt == null
                            ? '—'
                            : '${_createdAt!.year}-${_createdAt!.month.toString().padLeft(2, '0')}-${_createdAt!.day.toString().padLeft(2, '0')}',
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'لتغيير الإيميل أو الموبايل تواصل معنا.',
                        style: TextStyle(fontSize: 12, color: AppColors.muted),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                const SectionHeader('المظهر'),
                const ThemeModeSection(),
                const SizedBox(height: 18),
                const SectionHeader('كلمة المرور'),
                SectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _PasswordField(
                        controller: _currentPassword,
                        label: 'كلمة المرور الحالية',
                        visible: _showCurrent,
                        onToggle: () => setState(() => _showCurrent = !_showCurrent),
                      ),
                      const SizedBox(height: 10),
                      _PasswordField(
                        controller: _newPassword,
                        label: 'كلمة المرور الجديدة',
                        visible: _showNew,
                        onToggle: () => setState(() => _showNew = !_showNew),
                        onChanged: (_) => setState(() {}),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _strengthHint(_newPassword.text),
                        style: TextStyle(fontSize: 11.5, color: AppColors.muted),
                      ),
                      const SizedBox(height: 10),
                      _PasswordField(
                        controller: _confirmPassword,
                        label: 'تأكيد كلمة المرور الجديدة',
                        visible: _showConfirm,
                        onToggle: () => setState(() => _showConfirm = !_showConfirm),
                      ),
                      const SizedBox(height: 14),
                      GradientButton.icon(
                        onPressed: _savingPassword || _offline ? null : _changePassword,
                        icon: const Icon(AppIcons.passwordReset, size: 20),
                        label: Text(
                            _savingPassword ? 'جاري التغيير…' : 'تغيير كلمة المرور'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                const SectionHeader('الأمان'),
                SectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // الدخول السريع: بيظهر بس على جهاز فيه بصمة/وجه متسجّلة.
                      if (BiometricUnlock.instance.supported) ...[
                        SwitchListTile(
                          key: const Key('account-biometric-toggle'),
                          contentPadding: EdgeInsets.zero,
                          value: _biometricEnabled,
                          onChanged: _savingBiometric ? null : _toggleBiometric,
                          title: Text(
                            'الدخول السريع بـ${BiometricUnlock.instance.label}',
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: AppColors.text),
                          ),
                          subtitle: Text(
                            _biometricEnabled
                                ? 'التطبيق بيفتح بـ${BiometricUnlock.instance.label} '
                                    'بدل كلمة المرور، وكلمة المرور تفضل بديل.'
                                : 'أول دخول بكلمة المرور، وبعد كده تفتح التطبيق '
                                    'بالبصمة من غير كتابة.',
                            style: TextStyle(
                                fontSize: 12, color: AppColors.textSecondary),
                          ),
                        ),
                        const Divider(height: 18),
                      ],
                      Row(
                        children: [
                          Expanded(
                            child: Text('المصادقة الثنائية (2FA)',
                                style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.text)),
                          ),
                          StatusPill(_totpEnabled ? 'مفعّلة' : 'متوقفة',
                              tone: _totpEnabled ? PillTone.ok : PillTone.warn),
                        ],
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _openTwoFactor,
                        icon: const Icon(AppIcons.security, size: 20),
                        label: Text(_totpEnabled ? 'إدارة المصادقة الثنائية' : 'تفعيل المصادقة الثنائية'),
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: _offline ? null : _logoutAll,
                        icon: const Icon(AppIcons.logout, size: 20),
                        label: const Text('تسجيل الخروج من كل الأجهزة'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                const SectionHeader('الخصوصية'),
                SectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'المنصة بتشوف عن حسابك: الاسم، الإيميل، الموبايل، وتاريخ '
                        'آخر استخدام — لخدمة الحساب والدعم فقط. بياناتك المالية '
                        'وفواتيرك وأرصدة عملائك لا يطّلع عليها أحد خارج شركتك.',
                        style: TextStyle(
                            fontSize: 12.5, height: 1.7, color: AppColors.text2),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

class _ReadOnlyRow extends StatelessWidget {
  const _ReadOnlyRow({required this.label, required this.value, this.trailing});

  final String label;
  final String value;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
              const SizedBox(height: 2),
              Text(value,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.text)),
            ],
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }
}

class _PasswordField extends StatelessWidget {
  const _PasswordField({
    required this.controller,
    required this.label,
    required this.visible,
    required this.onToggle,
    this.onChanged,
  });

  final TextEditingController controller;
  final String label;
  final bool visible;
  final VoidCallback onToggle;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      obscureText: !visible,
      onChanged: onChanged,
      decoration: InputDecoration(
        labelText: label,
        suffixIcon: IconButton(
          tooltip: visible ? 'إخفاء' : 'إظهار',
          onPressed: onToggle,
          icon: Icon(
            visible ? AppIcons.visibilityOff : AppIcons.visibility,
            size: 20,
          ),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';

/// «المصادقة الثنائية (2FA)» — Patch 10.
///
/// التفعيل إجباري لأدمن المنصة قبل فتح لوحة الإدارة. الشاشة بتعرض QR
/// (otpauth_uri) + السر كنص مع نسخ، وتطلب كود 6 أرقام للتأكيد. الإيقاف
/// بيتطلب كلمة المرور.
class TwoFactorScreen extends StatefulWidget {
  const TwoFactorScreen({
    super.key,
    required this.initiallyEnabled,
    this.recoveryRemaining,
  });

  final bool initiallyEnabled;

  /// Patch 13: كام كود استرداد لسه متاح (من /auth/me) — بيتحدّث بعد
  /// التفعيل أو إعادة التوليد.
  final int? recoveryRemaining;

  @override
  State<TwoFactorScreen> createState() => _TwoFactorScreenState();
}

class _TwoFactorScreenState extends State<TwoFactorScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _codeController = TextEditingController();

  late bool _enabled = widget.initiallyEnabled;
  late int _remaining = widget.recoveryRemaining ?? 0;
  bool _busy = false;
  String? _secret;
  String? _otpauthUri;

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  String _message(Object error) {
    if (error is ApiNetworkException) {
      return 'محتاج نت لإعداد المصادقة الثنائية. اتأكد من الاتصال وحاول تاني.';
    }
    if (error is ApiException) {
      // رسالة السيرفر العربية الحقيقية («كود المصادقة غير صحيح.» …) أولًا —
      // الرسالة العامة بتضيّع السبب الحقيقي وقت التفعيل.
      final server = error.serverMessage?.trim();
      if (server != null && server.isNotEmpty) return server;
      // 422 = صيغة الطلب نفسها مرفوضة (خطأ في التطبيق مش في الكود المُدخل).
      if (error.statusCode == 422) {
        return 'السيرفر رفض صيغة الطلب (422). حدّث التطبيق لآخر إصدار وحاول تاني.';
      }
      return 'تعذر تنفيذ العملية (${error.statusCode}). حاول تاني.';
    }
    return 'تعذر تنفيذ العملية. حاول تاني.';
  }

  Future<void> _startSetup() async {
    setState(() => _busy = true);
    try {
      final body = await _api.setup2fa();
      if (!mounted) return;
      setState(() {
        _secret = body['secret']?.toString();
        _otpauthUri = body['otpauth_uri']?.toString();
      });
    } catch (error) {
      _snack(_message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _enable() async {
    final code = _codeController.text.trim();
    if (code.length != 6 || int.tryParse(code) == null) {
      _snack('اكتب كود 6 أرقام من تطبيق المصادقة.');
      return;
    }
    setState(() => _busy = true);
    try {
      final body = await _api.enable2fa(code);
      final codes = (body['recovery_codes'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const <String>[];
      if (!mounted) return;
      setState(() {
        _enabled = true;
        _secret = null;
        _otpauthUri = null;
        _remaining = codes.isEmpty ? 0 : codes.length;
        _codeController.clear();
      });
      _snack('تم تفعيل المصادقة الثنائية.');
      // الأكواد بتتعرض مرة واحدة فقط — قبل ما المستخدم يقفل الشاشة.
      if (codes.isNotEmpty) await _showCodes(codes);
    } catch (error) {
      _snack(_message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _codesText(List<String> codes) =>
      'أكواد استرداد حسابي في ضرايبي (كل كود بيشتغل مرة واحدة):\n'
      '${codes.join('\n')}';

  /// عرض الأكواد مرة واحدة مع نسخ/مشاركة، وإجباري على تأكيد الحفظ.
  Future<void> _showCodes(List<String> codes) async {
    var confirmed = false;
    final done = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('أكواد الاسترداد'),
            content: SizedBox(
              width: 380,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'احفظ الأكواد دي في مكان آمن. كل كود بيشتغل مرة واحدة بدل '
                      'كود المصادقة لو الموبايل ضاع، ومش هتتعرض تاني.',
                      style: TextStyle(fontSize: 12.5, height: 1.6),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.greyTint,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: SelectableText(
                        codes.join('\n'),
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 14,
                            height: 1.7,
                            letterSpacing: 1.1),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        TextButton.icon(
                          onPressed: () async {
                            await Clipboard.setData(
                                ClipboardData(text: _codesText(codes)));
                            if (!mounted) return;
                            _snack('تم نسخ الأكواد.');
                          },
                          icon: const Icon(Icons.copy_rounded, size: 18),
                          label: const Text('نسخ'),
                        ),
                        TextButton.icon(
                          onPressed: () async {
                            await SharePlus.instance.share(
                                ShareParams(text: _codesText(codes)));
                          },
                          icon: const Icon(Icons.share_rounded, size: 18),
                          label: const Text('مشاركة'),
                        ),
                      ],
                    ),
                    CheckboxListTile(
                      value: confirmed,
                      onChanged: (value) =>
                          setDialogState(() => confirmed = value == true),
                      title: const Text('حفظت الأكواد في مكان آمن',
                          style: TextStyle(fontSize: 13)),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed:
                    confirmed ? () => Navigator.pop(ctx, true) : null,
                child: const Text('تم'),
              ),
            ],
          ),
        ),
      ),
    );
    if (done == true && mounted) setState(() => _remaining = codes.length);
  }

  Future<void> _regenerate() async {
    final password = await _askPassword();
    if (password == null || password.isEmpty) return;
    final code = await _askTotpCode();
    if (code == null || code.isEmpty) return;
    setState(() => _busy = true);
    try {
      final body = await _api.regenerateRecoveryCodes(
          password: password, code: code);
      final codes = (body['recovery_codes'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const <String>[];
      if (!mounted) return;
      setState(() => _remaining = codes.isEmpty ? 0 : codes.length);
      _snack('اتولّدت أكواد جديدة، والقديمة اتلغت.');
      if (codes.isNotEmpty) await _showCodes(codes);
    } catch (error) {
      _snack(_message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _askTotpCode() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('كود المصادقة الحالي'),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            maxLength: 6,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(
                labelText: 'كود 6 أرقام', counterText: ''),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('تأكيد'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _disable() async {
    final password = await _askPassword();
    if (password == null || password.isEmpty) return;
    setState(() => _busy = true);
    try {
      await _api.disable2fa(password);
      if (!mounted) return;
      setState(() => _enabled = false);
      _snack('تم إيقاف المصادقة الثنائية.');
    } catch (error) {
      _snack(_message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _askPassword() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تأكيد كلمة المرور'),
          content: TextField(
            controller: controller,
            obscureText: true,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'كلمة المرور الحالية'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text),
              child: const Text('تأكيد'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: const AppHeader(title: 'المصادقة الثنائية', showBack: true),
      body: ListView(
        padding: PageContainer.paddingOf(context, width: PageWidth.form, top: 16, bottom: 24),
        children: [
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    IconTile(
                      icon: _enabled ? Icons.verified_user_rounded : Icons.security_rounded,
                      background: _enabled ? AppColors.okBg : AppColors.amberTint,
                      color: _enabled ? AppColors.okFg : AppColors.amber,
                      size: 40,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _enabled ? 'المصادقة الثنائية مفعّلة' : 'المصادقة الثنائية متوقفة',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: AppColors.navy),
                      ),
                    ),
                    StatusPill(_enabled ? 'مفعّلة' : 'موقوفة'),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'المصادقة الثنائية بتحمي حسابك بكود متغيّر كل 30 ثانية من تطبيق '
                  'زي Google Authenticator أو Authy. إلزامية لأدمن المنصة قبل فتح '
                  'لوحة الإدارة.',
                  style: TextStyle(fontSize: 12.5, height: 1.6, color: AppColors.text2),
                ),
                const SizedBox(height: 14),
                if (_enabled) ...[
                  // Patch 13: أكواد الاسترداد المتبقية + إعادة التوليد.
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: AppColors.greyTint,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.key_rounded,
                            size: 18, color: AppColors.text2),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'أكواد الاسترداد المتبقية: $_remaining',
                            style: TextStyle(
                                fontSize: 12.5, color: AppColors.text2),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _regenerate,
                    icon: const Icon(Icons.refresh_rounded, size: 19),
                    label: const Text('توليد أكواد استرداد جديدة'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _disable,
                    icon: const Icon(Icons.lock_open_rounded, size: 19),
                    label: const Text('إيقاف المصادقة الثنائية'),
                    style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
                  ),
                ]
                else if (_otpauthUri == null)
                  GradientButton.icon(
                    onPressed: _busy ? null : _startSetup,
                    icon: const Icon(Icons.qr_code_2_rounded, size: 20),
                    label: Text(_busy ? 'جاري التجهيز…' : 'ابدأ الإعداد'),
                  ),
              ],
            ),
          ),
          if (_otpauthUri != null && !_enabled) ...[
            const SizedBox(height: 16),
            SectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SectionHeader('١. امسح الكود'),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      // أبيض دايمًا: قارئ الكود لازم يلاقي مربّعًا أبيض
                      // بحدود غامقة، حتى في الوضع الداكن.
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.line),
                      ),
                      child: QrImageView(
                        data: _otpauthUri!,
                        size: 190,
                        backgroundColor: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text('أو اكتب السر يدويًا في التطبيق:',
                      style: TextStyle(fontSize: 12.5, color: AppColors.text2)),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: AppColors.greyTint,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: SelectableText(
                            _secret ?? '',
                            textDirection: TextDirection.ltr,
                            style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 13,
                                letterSpacing: 1.2,
                                color: AppColors.text),
                          ),
                        ),
                        IconButton(
                          tooltip: 'نسخ السر',
                          onPressed: () async {
                            await Clipboard.setData(ClipboardData(text: _secret ?? ''));
                            _snack('تم نسخ السر.');
                          },
                          icon: const Icon(Icons.copy_rounded, size: 19),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            SectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SectionHeader('٢. أكّد الكود'),
                  TextField(
                    controller: _codeController,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(
                      labelText: 'كود 6 أرقام',
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 12),
                  GradientButton.icon(
                    onPressed: _busy ? null : _enable,
                    icon: const Icon(Icons.check_rounded, size: 20),
                    label: Text(_busy ? 'جاري التفعيل…' : 'تفعيل'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

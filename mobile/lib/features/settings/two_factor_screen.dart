import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';

/// «المصادقة الثنائية (2FA)» — Patch 10.
///
/// التفعيل إجباري لأدمن المنصة قبل فتح لوحة الإدارة. الشاشة بتعرض QR
/// (otpauth_uri) + السر كنص مع نسخ، وتطلب كود 6 أرقام للتأكيد. الإيقاف
/// بيتطلب كلمة المرور.
class TwoFactorScreen extends StatefulWidget {
  const TwoFactorScreen({super.key, required this.initiallyEnabled});

  final bool initiallyEnabled;

  @override
  State<TwoFactorScreen> createState() => _TwoFactorScreenState();
}

class _TwoFactorScreenState extends State<TwoFactorScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _codeController = TextEditingController();

  late bool _enabled = widget.initiallyEnabled;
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
      await _api.enable2fa(code);
      if (!mounted) return;
      setState(() {
        _enabled = true;
        _secret = null;
        _otpauthUri = null;
        _codeController.clear();
      });
      _snack('تم تفعيل المصادقة الثنائية.');
    } catch (error) {
      _snack(_message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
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
                        style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: AppColors.navy),
                      ),
                    ),
                    StatusPill(_enabled ? 'مفعّلة' : 'موقوفة'),
                  ],
                ),
                const SizedBox(height: 10),
                const Text(
                  'المصادقة الثنائية بتحمي حسابك بكود متغيّر كل 30 ثانية من تطبيق '
                  'زي Google Authenticator أو Authy. إلزامية لأدمن المنصة قبل فتح '
                  'لوحة الإدارة.',
                  style: TextStyle(fontSize: 12.5, height: 1.6, color: AppColors.text2),
                ),
                const SizedBox(height: 14),
                if (_enabled)
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _disable,
                    icon: const Icon(Icons.lock_open_rounded, size: 19),
                    label: const Text('إيقاف المصادقة الثنائية'),
                    style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
                  )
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
                  const Text('أو اكتب السر يدويًا في التطبيق:',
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
                            style: const TextStyle(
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

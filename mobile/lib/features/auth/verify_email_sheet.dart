import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/session.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';

/// تأكيد الإيميل بكود 6 أرقام — حوار مشترك بين التسجيل و«المزيد».
///
/// قبل كده الحوار كان جوه شاشة الدخول، فبيظهر بعد التسجيل بس؛ أي حساب
/// قديم موجود مالقاش مكان يكتب فيه الكود. دلوقتي شاشة «المزيد» بتفتحه
/// لنفس الحساب، والحوار بيحدّث الجلسة بالأدمن لو الإيميل بقى موثّق.
///
/// بيرجع true لو الإيميل اتأكد فعلًا.
Future<bool> showVerifyEmailDialog(BuildContext context,
    {required String email}) async {
  final api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final codeController = TextEditingController();
  String? hint;
  var verified = false;

  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        Future<void> sendCode() async {
          try {
            await api.resendVerification(email);
            setDialogState(() => hint = 'بعتنا كود جديد على $email.');
          } catch (e) {
            setDialogState(() => hint = _detailOf(e) ?? 'تعذر إرسال الكود. حاول تاني.');
          }
        }

        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text('أكّد إيميلك'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('بعتنالك كود 6 أرقام على $email. صالح 15 دقيقة.',
                  style: const TextStyle(fontSize: 12.5, height: 1.5)),
              const SizedBox(height: 12),
              TextField(
                controller: codeController,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: const InputDecoration(labelText: 'كود التحقق'),
              ),
              if (hint != null)
                Text(hint!,
                    style: const TextStyle(
                        color: AppColors.muted, fontSize: 12)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: sendCode,
              child: const Text('إعادة الإرسال'),
            ),
            GradientButton(
              height: 40,
              compact: true,
              onPressed: () async {
                try {
                  await api.verifyEmail(
                      email: email, code: codeController.text.trim());
                  await _refreshIdentity(api);
                  verified = true;
                  if (ctx.mounted) Navigator.of(ctx).pop();
                } catch (e) {
                  setDialogState(() => hint = _detailOf(e) ??
                      'الكود غير صحيح أو انتهت صلاحيته.');
                }
              },
              child: const Text('تأكيد'),
            ),
          ],
        );
      },
    ),
  );
  return verified;
}

/// بعد التأكيد: قراءة /auth/me من جديد — هي اللي بتقول إيميل متحقق وأدمن.
Future<void> _refreshIdentity(ApiClient api) async {
  AppSession.instance.setEmailVerified(true);
  try {
    final me = await api.me();
    AppSession.instance.setEmailVerified(me['email_verified'] == true);
    AppSession.instance.setPlatformAdmin(me['is_platform_admin'] == true);
  } catch (_) {
    // السيرفر ما ردّش: نكمل بالإيميل المتحقق — اللوحة هتظهر بعد الدخول.
  }
}

/// رسالة الخطأ من السيرفر (detail) لو موجودة، عشان الرسالة تبان مفيدة.
String? _detailOf(Object error) {
  if (error is! ApiException) return null;
  try {
    final decoded = jsonDecode(error.body);
    if (decoded is Map && decoded['detail'] is String) {
      return decoded['detail'] as String;
    }
  } catch (_) {}
  return null;
}

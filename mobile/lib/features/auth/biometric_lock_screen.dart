import 'package:flutter/material.dart';

import '../../core/biometric_unlock.dart';
import '../../core/session.dart';
import '../../ui/app_icons.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';

/// شاشة القفل: لما التطبيق يفتح والجلسة محفوظة والدخول السريع مفعّل، بنعرض
/// الشاشة دي بدل ما ندخل على طول. البصمة/الوجه بتتأكد من نافذة النظام نفسها.
///
/// لو البصمة ما اشتغلتش (اتلغت من الجهاز، أو المستخدم مش عايز)، فيه طريق
/// واضح: «الدخول بكلمة المرور» بيمسح الجلسة المحفوظة ويرجّعه لشاشة الدخول.
class BiometricLockScreen extends StatefulWidget {
  const BiometricLockScreen({super.key});

  @override
  State<BiometricLockScreen> createState() => _BiometricLockScreenState();
}

class _BiometricLockScreenState extends State<BiometricLockScreen> {
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // بنطلب البصمة أول ما الشاشة تظهر — من غير ما المستخدم يدوس حاجة.
    WidgetsBinding.instance.addPostFrameCallback((_) => _unlock());
  }

  Future<void> _unlock() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final ok = await BiometricUnlock.instance.unlock();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (!ok) {
        _error = 'ما قدرناش نتأكد من ${BiometricUnlock.instance.label}. '
            'جرّب تاني، أو ادخل بكلمة المرور.';
      }
    });
  }

  Future<void> _usePassword() async {
    // مسح الجلسة المحفوظة والرجوع لشاشة الدخول بكلمة المرور.
    await AppSession.instance.logout();
  }

  @override
  Widget build(BuildContext context) {
    final label = BiometricUnlock.instance.label;
    return Scaffold(
      body: Container(
        // نفس تدرّج شاشة الدخول: لمحة لون أعلى ثم خلفية التطبيق.
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [AppColors.accentSoft, AppColors.bg, AppColors.bg],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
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
                      'التطبيق مقفول',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 25,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.6,
                          color: AppColors.navy),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'افتح بـ$label عشان تكمّل شغلك.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 13.5,
                          height: 1.5,
                          color: AppColors.textSecondary),
                    ),
                    const SizedBox(height: 22),
                    if (_error != null) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: AppColors.redTint,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          _error!,
                          style: TextStyle(fontSize: 12.5, color: AppColors.red),
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],
                    GradientButton.icon(
                      onPressed: _busy ? null : _unlock,
                      icon: const Icon(AppIcons.security, size: 20),
                      label: Text(_busy ? 'جاري التأكيد…' : 'افتح بـ$label'),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: _busy ? null : _usePassword,
                      child: const Text('الدخول بكلمة المرور'),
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

import 'package:flutter/material.dart';

import 'app_icons.dart';
import 'widgets.dart';

/// أحجام الشارة الموحدة للأيقونات.
class AppIconBadgeSize {
  AppIconBadgeSize._();

  /// صفوف القوائم.
  static const double list = 40;

  /// الكروت الكبيرة (شبكة «عملية جديدة»).
  static const double card = 56;

  /// الشريط السفلي.
  static const double nav = 32;
}

/// الشارة الوحيدة المسموح بها لعرض أيقونة داخل مربع/دائرة ملوّنة.
///
/// الشكل: خلفية مستديرة بلون الدلالة بشفافية خفيفة (16%) وأيقونة duotone
/// بلون الدلالة الكامل — نفس النمط في الوضع الفاتح والداكن، بلا تدرّجات
/// ولا ظلال. اللون يجي من [AppIconTone] فقط، فالأيقونة نفسها ليها نفس اللون
/// في كل شاشة.
class AppIconBadge extends StatelessWidget {
  const AppIconBadge({
    super.key,
    required this.icon,
    required this.tone,
    this.size = AppIconBadgeSize.list,
    this.filled = false,
    this.pill = false,
  });

  /// نسبة تلوين الخلفية.
  static const double tintAlpha = 0.16;

  final IconData icon;
  final Color tone;
  final double size;

  /// أيقونة ممتلئة (حالة «محدد») بدل duotone.
  final bool filled;

  /// كبسولة أفقية بدل مربع (عنصر الشريط السفلي المحدد).
  final bool pill;

  @override
  Widget build(BuildContext context) {
    final glyphSize = size * 0.5;
    return Container(
      width: pill ? size * 1.65 : size,
      height: size,
      decoration: BoxDecoration(
        color: tone.withValues(alpha: tintAlpha),
        borderRadius: BorderRadius.circular(pill ? size / 2 : size * 0.33),
      ),
      child: Center(
        child: filled
            ? Icon(AppIcons.fill(icon), size: glyphSize, color: tone)
            : AppDuotoneIcon(icon: icon, size: glyphSize, color: tone),
      ),
    );
  }
}

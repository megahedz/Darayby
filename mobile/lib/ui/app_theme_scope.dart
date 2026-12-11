import 'package:flutter/material.dart';

import 'app_palette.dart';
import 'theme.dart';

/// يربط ألوان [AppColors] بالـtheme الفعلي (فاتح/داكن) قبل بناء أي شاشة.
///
/// الشاشات بتقرأ `AppColors.x` بدل لون ثابت، والربط هنا يضمن إنها دايمًا
/// مطابقة للوضع الحالي — حتى لو اتغيّر الوضع أثناء التشغيل.
class AppThemeScope extends StatelessWidget {
  const AppThemeScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    // تعيين مباشر من غير setState: القيمة تُقرأ في نفس الإطار وقبل بناء
    // الشاشات اللي تحت.
    AppColors.apply(palette);
    return child;
  }
}

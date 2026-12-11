import 'package:flutter/material.dart';

import '../../core/theme_controller.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';

/// اختيار وضع العرض: تلقائي (يتبع الجهاز) / فاتح / داكن.
/// الاختيار يتحفظ محليًا ويفضل بعد إعادة التشغيل.
class ThemeModeSection extends StatelessWidget {
  const ThemeModeSection({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = ThemeController.instance;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return SectionCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconTile(
                    icon: Icons.brightness_6_rounded,
                    background: AppColors.purpleTint,
                    color: AppColors.purple,
                    size: 40,
                  ),
                  SizedBox(width: 10),
                  Text('المظهر',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: AppColors.navy)),
                ],
              ),
              const SizedBox(height: 12),
              SegmentedButton<ThemeMode>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.system,
                    icon: Icon(Icons.settings_suggest_rounded, size: 18),
                    label: Text('تلقائي'),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    icon: Icon(Icons.light_mode_rounded, size: 18),
                    label: Text('فاتح'),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    icon: Icon(Icons.dark_mode_rounded, size: 18),
                    label: Text('داكن'),
                  ),
                ],
                selected: {controller.mode},
                onSelectionChanged: (value) =>
                    controller.setMode(value.first),
                style: SegmentedButton.styleFrom(
                  foregroundColor: AppColors.text2,
                  selectedForegroundColor: AppColors.onAccent,
                  selectedBackgroundColor: AppColors.accentFill,
                  side: BorderSide(color: AppColors.inputBorder),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                switch (controller.mode) {
                  ThemeMode.system =>
                    'تلقائي: التطبيق يتبع وضع الجهاز (فاتح أو داكن).',
                  ThemeMode.light => 'فاتح: خلفية بيضاء ونص داكن.',
                  ThemeMode.dark => 'داكن: خلفية داكنة بالأخضر الزمردي.',
                },
                style: TextStyle(fontSize: 12, color: AppColors.muted),
              ),
            ],
          ),
        );
      },
    );
  }
}

import 'package:flutter/material.dart';

/// مجموعة الألوان الكاملة للتطبيق — نسخة فاتحة ونسخة داكنة من نفس الهوية
/// (الأخضر الزمردي). كل شاشة تقرأ الألوان من هنا فقط (عن طريق [AppColors])
/// أو من `Theme.of(context)`، وممنوع لون ثابت داخل الشاشة.
@immutable
class AppPalette {
  const AppPalette({
    required this.brightness,
    required this.bg,
    required this.surface,
    required this.line,
    required this.lineSoft,
    required this.text,
    required this.text2,
    required this.muted,
    required this.accent,
    required this.accentFill,
    required this.onAccent,
    required this.accentSoft,
    required this.amber,
    required this.amberSoft,
    required this.okBg,
    required this.okFg,
    required this.warnBg,
    required this.warnFg,
    required this.neutralBg,
    required this.neutralFg,
    required this.danger,
    required this.inputBorder,
    required this.navy,
    required this.ink,
    required this.teal,
    required this.green,
    required this.greenDark,
    required this.purple,
    required this.blue,
    required this.blueTint,
    required this.greenTint,
    required this.redTint,
    required this.amberTint,
    required this.purpleTint,
    required this.tealTint,
    required this.greyTint,
    required this.logoInk,
    required this.logoLight,
    required this.logoGold,
  });

  final Brightness brightness;

  /// خلفية الصفحة، وخلفية البطاقات والحقول.
  final Color bg;
  final Color surface;
  final Color line;
  final Color lineSoft;

  /// نص أساسي، نص ثانوي، ونص خفيف (تسميات ومفاتيح).
  final Color text;
  final Color text2;
  final Color muted;

  /// الأخضر الأساسي في دوره كنص/أيقونة/تمييز على الخلفية.
  final Color accent;

  /// الأخضر في دوره كخلفية زر مملوء — والنص فوقه [onAccent].
  /// في الوضع الفاتح هو نفسه [accent]، وفي الداكن أغمق منه.
  final Color accentFill;
  final Color onAccent;

  /// خلفية تمييز خفيفة (زر مختار، شارة، خلفية التاب النشط).
  final Color accentSoft;

  final Color amber;
  final Color amberSoft;
  final Color okBg;
  final Color okFg;
  final Color warnBg;
  final Color warnFg;
  final Color neutralBg;
  final Color neutralFg;
  final Color danger;
  final Color inputBorder;

  /// أسماء قديمة تستخدمها الشاشات.
  final Color navy;
  final Color ink;
  final Color teal;
  final Color green;
  final Color greenDark;
  final Color purple;
  final Color blue;

  final Color blueTint;
  final Color greenTint;
  final Color redTint;
  final Color amberTint;
  final Color purpleTint;
  final Color tealTint;
  final Color greyTint;

  /// الشعار: مربّع داكن، علامة صح ذهبية، وشرطة/حلقة فاتحة.
  final Color logoInk;
  final Color logoLight;
  final Color logoGold;

  bool get isDark => brightness == Brightness.dark;

  /// اللون الفاتح — «واجهة فاتحة وهادئة»: صفحة رمادية فاتحة وبطاقات بيضاء.
  static const AppPalette light = AppPalette(
    brightness: Brightness.light,
    bg: Color(0xFFF6F7F9),
    surface: Color(0xFFFFFFFF),
    line: Color(0xFFE6E9EE),
    lineSoft: Color(0xFFF0F2F5),
    text: Color(0xFF1B2430),
    text2: Color(0xFF3B4553),
    muted: Color(0xFF5B6573),
    accent: Color(0xFF0F6E5C),
    accentFill: Color(0xFF0F6E5C),
    onAccent: Color(0xFFFFFFFF),
    accentSoft: Color(0xFFE3F3EF),
    amber: Color(0xFFB7791F),
    amberSoft: Color(0xFFE3A23B),
    okBg: Color(0xFFDDF3E6),
    okFg: Color(0xFF0B5B33),
    warnBg: Color(0xFFFFE3B0),
    warnFg: Color(0xFF7A4300),
    neutralBg: Color(0xFFE6E9EE),
    neutralFg: Color(0xFF3B4553),
    danger: Color(0xFF9B2C2C),
    inputBorder: Color(0xFFD5DAE1),
    navy: Color(0xFF1B2430),
    ink: Color(0xFF14202B),
    teal: Color(0xFF0B7A66),
    green: Color(0xFF12B76A),
    greenDark: Color(0xFF0B5B33),
    purple: Color(0xFF5B4B9E),
    blue: Color(0xFF2B6CB0),
    blueTint: Color(0xFFEAF1F8),
    greenTint: Color(0xFFE3F3EF),
    redTint: Color(0xFFFBEBEA),
    amberTint: Color(0xFFFBF1DE),
    purpleTint: Color(0xFFEFEDF7),
    tealTint: Color(0xFFE6F4F1),
    greyTint: Color(0xFFF0F2F5),
    logoInk: Color(0xFF162C4A),
    logoLight: Color(0xFFFFFFFF),
    logoGold: Color(0xFFC9A227),
  );

  /// الوضع الداكن — نفس الأخضر الزمردي، لكن الأخضر الفاتح للنص والأيقونات
  /// (تباين AA+ على الخلفية الداكنة) والأخضر الغامق للأزرار المملوءة حيث
  /// يبقى النص أبيض ومقروء.
  static const AppPalette dark = AppPalette(
    brightness: Brightness.dark,
    bg: Color(0xFF0E1316),
    surface: Color(0xFF161E23),
    line: Color(0xFF25313A),
    lineSoft: Color(0xFF1C262D),
    text: Color(0xFFE8EEF2),
    text2: Color(0xFFC4D0D8),
    muted: Color(0xFF9AA8B3),
    accent: Color(0xFF46D6B0),
    accentFill: Color(0xFF0B4C40),
    onAccent: Color(0xFFFFFFFF),
    accentSoft: Color(0xFF123A32),
    amber: Color(0xFFE7B96A),
    amberSoft: Color(0xFFA87C34),
    okBg: Color(0xFF13382A),
    okFg: Color(0xFF6EE3A6),
    warnBg: Color(0xFF3A2E14),
    warnFg: Color(0xFFF4C97E),
    neutralBg: Color(0xFF222D35),
    neutralFg: Color(0xFFCAD6DE),
    danger: Color(0xFFFF8F86),
    inputBorder: Color(0xFF33434E),
    navy: Color(0xFFE8EEF2),
    ink: Color(0xFF060B0E),
    teal: Color(0xFF5AD7CB),
    green: Color(0xFF4ADE9B),
    greenDark: Color(0xFF7FE3AE),
    purple: Color(0xFFBCAAF7),
    blue: Color(0xFF7FB4F0),
    blueTint: Color(0xFF16283B),
    greenTint: Color(0xFF12352A),
    redTint: Color(0xFF3B1E1E),
    amberTint: Color(0xFF3A2E17),
    purpleTint: Color(0xFF272144),
    tealTint: Color(0xFF12322F),
    greyTint: Color(0xFF202A31),
    logoInk: Color(0xFF0B1B2A),
    logoLight: Color(0xFFE8EEF2),
    logoGold: Color(0xFFE3B93F),
  );

  static AppPalette of(BuildContext context) {
    final theme = Theme.of(context);
    final ext = theme.extension<AppPaletteTheme>();
    if (ext != null) return ext.palette;
    return theme.brightness == Brightness.dark ? dark : light;
  }
}

/// يخلّي الـpalette متاح جوه الـTheme نفسها، فأي شاشة تقدر تقرأ
/// `AppPalette.of(context)` وتتبع الوضع الحالي.
@immutable
class AppPaletteTheme extends ThemeExtension<AppPaletteTheme> {
  const AppPaletteTheme(this.palette);
  final AppPalette palette;

  @override
  AppPaletteTheme copyWith({AppPalette? palette}) =>
      AppPaletteTheme(palette ?? this.palette);

  @override
  AppPaletteTheme lerp(ThemeExtension<AppPaletteTheme>? other, double t) =>
      t < 0.5 ? this : (other as AppPaletteTheme? ?? this);
}

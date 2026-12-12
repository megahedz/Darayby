import 'package:flutter/material.dart';

import 'app_palette.dart';

/// اسم الألوان اللي بتستخدمه الشاشات. القيمة بتيجي من [AppPalette] الحالية
/// (فاتحة أو داكنة)، فالوضع بيتغيّر من مكان واحد ومفيش لون ثابت في الشاشات.
class AppColors {
  AppColors._();

  static AppPalette _palette = AppPalette.light;

  /// الـpalette الحالية — بيتغيّر من `ThemeController` قبل بناء الشجرة.
  static AppPalette get palette => _palette;

  static void apply(AppPalette palette) => _palette = palette;

  // ===== ألوان المواصفة =====
  static Color get bg => _palette.bg;
  static Color get surface => _palette.surface;
  static Color get line => _palette.line;
  static Color get lineSoft => _palette.lineSoft;
  static Color get text => _palette.text;
  static Color get text2 => _palette.text2;
  static Color get muted => _palette.muted;
  static Color get accent => _palette.accent;
  static Color get accentFill => _palette.accentFill;
  static Color get onAccent => _palette.onAccent;
  static Color get accentSoft => _palette.accentSoft;
  static Color get amber => _palette.amber;
  static Color get amberSoft => _palette.amberSoft;
  static Color get okBg => _palette.okBg;
  static Color get okFg => _palette.okFg;
  static Color get warnBg => _palette.warnBg;
  static Color get warnFg => _palette.warnFg;
  static Color get neutralBg => _palette.neutralBg;
  static Color get neutralFg => _palette.neutralFg;
  static Color get danger => _palette.danger;
  static Color get inputBorder => _palette.inputBorder;

  // ===== أسماء قديمة تستخدمها الشاشات (نفس النظام اللوني) =====
  static Color get primary => _palette.accent;
  static Color get navy => _palette.navy;
  static Color get ink => _palette.ink;
  static Color get teal => _palette.teal;
  static Color get green => _palette.green;
  static Color get greenDark => _palette.greenDark;
  static Color get red => _palette.danger;
  static Color get purple => _palette.purple;
  static Color get background => _palette.bg;
  static Color get textSecondary => _palette.muted;
  static Color get border => _palette.line;
  static Color get borderStrong => _palette.inputBorder;

  static Color get blue => _palette.blue;
  static Color get blueTint => _palette.blueTint;
  static Color get greenTint => _palette.greenTint;
  static Color get redTint => _palette.redTint;
  static Color get amberTint => _palette.amberTint;
  static Color get purpleTint => _palette.purpleTint;
  static Color get tealTint => _palette.tealTint;
  static Color get greyTint => _palette.greyTint;

  // ===== الشعار =====
  static Color get logoInk => _palette.logoInk;
  static Color get logoLight => _palette.logoLight;
  static Color get logoGold => _palette.logoGold;
}

/// لا تدرّجات في هذه الواجهة: الألوان مسطحة، والاسم باقٍ لأن الأزرار
/// القديمة تستدعيه. الأخضر هنا ثابت في الوضعين — النص الأبيض فوقه مقروء.
class AppGradients {
  AppGradients._();

  static const List<Color> button = [Color(0xFF0F6E5C), Color(0xFF0F6E5C)];
  static const List<Color> danger = [Color(0xFF9B2C2C), Color(0xFF9B2C2C)];
  static const List<Color> brand = [Color(0xFF0F6E5C), Color(0xFF0F6E5C)];

  static const LinearGradient buttonGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: button,
  );

  static const LinearGradient brandGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: brand,
  );

  static List<BoxShadow> buttonGlow = [
    BoxShadow(
      color: const Color(0xFF0F6E5C).withOpacity(0.22),
      blurRadius: 18,
      offset: const Offset(0, 8),
    ),
  ];
}

class AppRadius {
  AppRadius._();
  static const double card = 16;
  static const double ctl = 10;
  static const double btn = 12;
  static const double xs = 10;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 16;
  static const double xl = 24;
}

class AppSpace {
  AppSpace._();
  static const double xs = 6;
  static const double sm = 10;
  static const double md = 14;
  static const double lg = 18;
  static const double xl = 24;
}

/// بطاقات مسطحة بحدود ناعمة — الظل يكاد لا يُرى. في الداكن يبقى ظلًا خفيفًا
/// أسود فلا يظهر خط رمادي حول البطاقة.
class AppShadows {
  AppShadows._();

  static List<BoxShadow> get card => [
        BoxShadow(
          color: const Color(0xFF1B2430)
              .withOpacity(AppColors.palette.isDark ? 0.30 : 0.04),
          blurRadius: 18,
          offset: const Offset(0, 6),
        ),
      ];

  static List<BoxShadow> get soft => [
        BoxShadow(
          color: const Color(0xFF1B2430)
              .withOpacity(AppColors.palette.isDark ? 0.22 : 0.03),
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ];
}

class AppTheme {
  AppTheme._();

  static ThemeData get light => _build(AppPalette.light);
  static ThemeData get dark => _build(AppPalette.dark);

  static ThemeData _build(AppPalette p) {
    final isDark = p.isDark;
    final scheme = ColorScheme.fromSeed(
      seedColor: p.accent,
      brightness: p.brightness,
    ).copyWith(
      primary: p.accent,
      onPrimary: p.onAccent,
      secondary: p.teal,
      onSecondary: p.onAccent,
      primaryContainer: p.accentSoft,
      onPrimaryContainer: p.text,
      surface: p.surface,
      onSurface: p.text,
      onSurfaceVariant: p.muted,
      error: p.danger,
      onError: p.surface,
      surfaceContainerHighest: p.surface,
      outline: p.inputBorder,
      outlineVariant: p.line,
    );

    final title = TextStyle(
      color: p.text,
      fontFamily: 'PlexArabic',
      fontSize: 17,
      fontWeight: FontWeight.w700,
      height: 1.25,
    );

    return ThemeData(
      useMaterial3: true,
      fontFamily: 'PlexArabic',
      brightness: p.brightness,
      colorScheme: scheme,
      extensions: [AppPaletteTheme(p)],
      scaffoldBackgroundColor: p.bg,
      // DropdownButton/قوائم منبثقة بتآخد canvasColor — من غيره بتطلع شريط
      // رمادي غير مقروء بدل قائمة بنفس لون سطح التطبيق.
      canvasColor: p.surface,
      splashFactory: InkSparkle.splashFactory,
      // الحجم الافتراضي لأي أيقونة: 24 (أزرار وكروت). القوائم 20
      // والحالات الفاضية 32 — في AppIconSize.
      iconTheme: IconThemeData(color: p.text, size: 24),
      textTheme: Typography.material2021(colorScheme: scheme).black.apply(
            bodyColor: p.text,
            displayColor: p.text,
            fontFamily: 'PlexArabic',
          ),
      appBarTheme: AppBarTheme(
        centerTitle: true,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: p.text,
        // الحجم الافتراضي لأي أيقونة: 24 (أزرار وكروت). القوائم 20
      // والحالات الفاضية 32 — في AppIconSize.
      iconTheme: IconThemeData(color: p.text, size: 24),
        titleTextStyle: title,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.card),
          side: BorderSide(color: p.line),
        ),
        margin: EdgeInsets.zero,
      ),
      // حقول محدودة بحدّ رفيع 1px (حسب المواصفة) بدل الحقول المعبّأة.
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surface,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        constraints: const BoxConstraints(minHeight: 46),
        prefixIconColor: p.muted,
        suffixIconColor: p.muted,
        labelStyle: TextStyle(color: p.muted, fontSize: 13),
        floatingLabelStyle:
            TextStyle(color: p.accent, fontWeight: FontWeight.w600, fontSize: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.ctl),
          borderSide: BorderSide(color: p.inputBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.ctl),
          borderSide: BorderSide(color: p.inputBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.ctl),
          borderSide: BorderSide(color: p.accent, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.ctl),
          borderSide: BorderSide(color: p.danger, width: 1.2),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.ctl),
          borderSide: BorderSide(color: p.danger, width: 1.6),
        ),
        hintStyle: TextStyle(color: p.muted, fontSize: 13.5),
        // نص الحقل نفسه — من غيره يرث الأسود الافتراضي فيظهر على سطح داكن.
        errorStyle: TextStyle(color: p.danger, fontSize: 12),
      ),
      // الأزرار المملوءة: خلفية خضراء غامقة والنص أبيض في الوضعين (AA).
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          elevation: 0,
          backgroundColor: p.accentFill,
          foregroundColor: p.onAccent,
          disabledBackgroundColor: p.line,
          disabledForegroundColor: p.muted,
          iconColor: p.onAccent,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
          minimumSize: const Size(0, 50),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.btn)),
          // خط النص لازم يتحدد هنا: أي TextStyle في الـtheme بيحل محل
          // نمط النص الافتراضي بالكامل، فبدون fontFamily الأزرار بتطلع
          // مربّعات فاضية بدل الحروف العربية.
          textStyle: const TextStyle(
              fontFamily: 'PlexArabic', fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          elevation: 0,
          backgroundColor: p.accentFill,
          foregroundColor: p.onAccent,
          disabledBackgroundColor: p.line,
          disabledForegroundColor: p.muted,
          minimumSize: const Size(0, 48),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.btn)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: p.accent,
          backgroundColor: p.surface,
          disabledForegroundColor: p.muted,
          minimumSize: const Size(0, 50),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          side: BorderSide(color: p.accent, width: 1.5),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.btn)),
          textStyle: const TextStyle(
              fontFamily: 'PlexArabic', fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: p.accent,
          disabledForegroundColor: p.muted,
          textStyle: const TextStyle(
              fontFamily: 'PlexArabic', fontSize: 14, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.ctl)),
        ),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: p.accent,
        selectionColor: p.accent.withOpacity(0.28),
        selectionHandleColor: p.accent,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.card)),
        titleTextStyle: TextStyle(
            fontFamily: 'PlexArabic',
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: p.text),
        contentTextStyle: TextStyle(
            fontFamily: 'PlexArabic',
            fontSize: 14,
            height: 1.6,
            color: p.text2),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: p.surface,
        elevation: 0,
        showDragHandle: true,
        dragHandleColor: p.inputBorder,
        shape: RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.xl)),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: p.accentSoft,
        elevation: 0,
        labelTextStyle: WidgetStatePropertyAll(
          TextStyle(
              fontFamily: 'PlexArabic',
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: p.text),
        ),
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 22,
            color: states.contains(WidgetState.selected) ? p.accent : p.muted,
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: p.greyTint,
        selectedColor: p.accentSoft,
        side: BorderSide.none,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.ctl)),
        labelStyle: TextStyle(
            fontFamily: 'PlexArabic',
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: p.text),
      ),
      tabBarTheme: TabBarThemeData(
        indicatorSize: TabBarIndicatorSize.tab,
        dividerColor: Colors.transparent,
        indicator: BoxDecoration(
          color: p.accentSoft,
          borderRadius: BorderRadius.circular(AppRadius.ctl),
        ),
        labelColor: p.accent,
        unselectedLabelColor: p.muted,
        labelStyle: const TextStyle(
            fontFamily: 'PlexArabic', fontSize: 13.5, fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(
            fontFamily: 'PlexArabic', fontSize: 13.5, fontWeight: FontWeight.w500),
      ),
      // علامة الاختيار بيضاء، فالخلفية لازم تكون غامقة في الوضعين.
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
        side: BorderSide(color: p.inputBorder, width: 1.4),
        fillColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? p.accentFill : null,
        ),
        checkColor: WidgetStatePropertyAll(p.onAccent),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? p.accentFill : p.muted,
        ),
      ),
      dividerTheme: DividerThemeData(color: p.line, thickness: 1, space: 1),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: p.ink,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.ctl)),
        contentTextStyle: TextStyle(
            fontFamily: 'PlexArabic',
            fontSize: 13.5,
            color: p.onAccent,
            height: 1.4),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: p.accent,
        linearTrackColor: p.lineSoft,
        circularTrackColor: p.lineSoft,
      ),
      listTileTheme: ListTileThemeData(
        iconColor: p.text,
        textColor: p.text,
        titleTextStyle: TextStyle(
            fontFamily: 'PlexArabic',
            fontSize: 14.5,
            fontWeight: FontWeight.w600,
            color: p.text),
        subtitleTextStyle:
            TextStyle(fontFamily: 'PlexArabic', fontSize: 12, color: p.muted),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        width: 288,
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: p.accent,
        inactiveTrackColor: p.line,
        thumbColor: p.accent,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStatePropertyAll(p.onAccent),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? p.accentFill : p.inputBorder,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? p.accentFill : p.inputBorder,
        ),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: p.ink,
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle:
            TextStyle(fontFamily: 'PlexArabic', color: p.onAccent, fontSize: 12),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: p.surface,
        surfaceTintColor: Colors.transparent,
        textStyle:
            TextStyle(fontFamily: 'PlexArabic', color: p.text, fontSize: 13.5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.ctl)),
      ),
      datePickerTheme: DatePickerThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        headerBackgroundColor: p.accentFill,
        headerForegroundColor: p.onAccent,
      ),
      timePickerTheme: TimePickerThemeData(
        backgroundColor: p.surface,
        dialBackgroundColor: p.lineSoft,
        hourMinuteColor: p.lineSoft,
        dayPeriodColor: p.accentSoft,
      ),
      expansionTileTheme: ExpansionTileThemeData(
        iconColor: p.text2,
        collapsedIconColor: p.text2,
        textColor: p.text,
        collapsedTextColor: p.text,
      ),
      // خطوط الأيقونات على سطح داكن تحتاج لون فاتح بدل الأسود الافتراضي.
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(foregroundColor: p.text2),
      ),
      dividerColor: p.line,
      hintColor: p.muted,
      disabledColor: p.muted.withOpacity(0.5),
      shadowColor: isDark ? Colors.black : const Color(0xFF1B2430),
    );
  }
}

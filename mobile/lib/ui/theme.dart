import 'package:flutter/material.dart';

/// ضرايبي design system — «واجهة فاتحة وهادئة» حسب مواصفة الواجهة.
///
/// الاتجاه: صفحة رمادية فاتحة، بطاقات بيضاء، حدود ناعمة، أخضر زمردي واحد
/// للتمييز. لا تدرّجات ولا ظلال ثقيلة؛ التمييز من المساحة والوزن الطباعي.
class AppColors {
  AppColors._();

  // ===== ألوان المواصفة =====
  static const Color bg = Color(0xFFF6F7F9);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color line = Color(0xFFE6E9EE);
  static const Color lineSoft = Color(0xFFF0F2F5);
  static const Color text = Color(0xFF1B2430);
  static const Color text2 = Color(0xFF3B4553);
  static const Color muted = Color(0xFF5B6573);
  static const Color accent = Color(0xFF0F6E5C);
  static const Color accentSoft = Color(0xFFE3F3EF);
  static const Color amber = Color(0xFFB7791F);
  static const Color amberSoft = Color(0xFFE3A23B);
  static const Color okBg = Color(0xFFDDF3E6);
  static const Color okFg = Color(0xFF0B5B33);
  static const Color warnBg = Color(0xFFFFE3B0);
  static const Color warnFg = Color(0xFF7A4300);
  static const Color neutralBg = Color(0xFFE6E9EE);
  static const Color neutralFg = Color(0xFF3B4553);
  static const Color danger = Color(0xFF9B2C2C);
  static const Color inputBorder = Color(0xFFD5DAE1);

  // ===== أسماء قديمة تستخدمها الشاشات (نفس النظام اللوني) =====
  static const Color primary = accent;
  static const Color navy = text;
  static const Color ink = Color(0xFF14202B);
  static const Color teal = Color(0xFF0B7A66);
  static const Color green = Color(0xFF12B76A);
  static const Color greenDark = okFg;
  static const Color red = danger;
  static const Color purple = Color(0xFF5B4B9E);
  static const Color background = bg;
  static const Color textSecondary = muted;
  static const Color border = line;
  static const Color borderStrong = inputBorder;

  static const Color blue = Color(0xFF2B6CB0);
  static const Color blueTint = Color(0xFFEAF1F8);
  static const Color greenTint = accentSoft;
  static const Color redTint = Color(0xFFFBEBEA);
  static const Color amberTint = Color(0xFFFBF1DE);
  static const Color purpleTint = Color(0xFFEFEDF7);
  static const Color tealTint = Color(0xFFE6F4F1);
  static const Color greyTint = Color(0xFFF0F2F5);
}

/// لا تدرّجات في هذه الواجهة: الألوان مسطحة، والاسم باقٍ لأن الأزرار
/// القديمة تستدعيه.
class AppGradients {
  AppGradients._();

  static const List<Color> button = [AppColors.accent, AppColors.accent];
  static const List<Color> danger = [AppColors.danger, AppColors.danger];
  static const List<Color> brand = [AppColors.accent, AppColors.accent];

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
      color: AppColors.accent.withOpacity(0.22),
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

/// بطاقات مسطحة بحدود ناعمة — الظل يكاد لا يُرى.
class AppShadows {
  AppShadows._();

  static List<BoxShadow> get card => [
        BoxShadow(
          color: const Color(0xFF1B2430).withOpacity(0.04),
          blurRadius: 18,
          offset: const Offset(0, 6),
        ),
      ];

  static List<BoxShadow> get soft => [
        BoxShadow(
          color: const Color(0xFF1B2430).withOpacity(0.03),
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ];
}

class AppTheme {
  AppTheme._();

  static const TextStyle _title = TextStyle(
    color: AppColors.text,
    fontSize: 17,
    fontWeight: FontWeight.w700,
    height: 1.25,
  );

  static ThemeData get light {
    final base = ThemeData(
      useMaterial3: true,
      fontFamily: 'PlexArabic',
      colorScheme: ColorScheme.fromSeed(
        seedColor: AppColors.accent,
        brightness: Brightness.light,
      ).copyWith(
        primary: AppColors.accent,
        secondary: AppColors.teal,
        surface: AppColors.surface,
        error: AppColors.danger,
        onSurface: AppColors.text,
      ),
      scaffoldBackgroundColor: AppColors.bg,
      // DropdownButton/قوائم منبثقة بتآخد canvasColor — من غيره بتطلع شريط
      // رمادي غير مقروء بدل قائمة بيضاء زي باقي التطبيق.
      canvasColor: AppColors.surface,
      iconTheme: const IconThemeData(color: AppColors.text, size: 22),
      appBarTheme: const AppBarTheme(
        centerTitle: true,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: AppColors.text,
        iconTheme: IconThemeData(color: AppColors.text, size: 22),
        titleTextStyle: _title,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.card),
          side: const BorderSide(color: AppColors.line),
        ),
        margin: EdgeInsets.zero,
      ),
      // حقول محدودة بحدّ رفيع 1px (حسب المواصفة) بدل الحقول المعبّأة.
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surface,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        constraints: const BoxConstraints(minHeight: 46),
        prefixIconColor: AppColors.muted,
        suffixIconColor: AppColors.muted,
        labelStyle: const TextStyle(color: AppColors.muted, fontSize: 13),
        floatingLabelStyle: const TextStyle(
            color: AppColors.accent, fontWeight: FontWeight.w600, fontSize: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.ctl),
          borderSide: const BorderSide(color: AppColors.inputBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.ctl),
          borderSide: const BorderSide(color: AppColors.inputBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.ctl),
          borderSide: const BorderSide(color: AppColors.accent, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.ctl),
          borderSide: const BorderSide(color: AppColors.danger, width: 1.2),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.ctl),
          borderSide: const BorderSide(color: AppColors.danger, width: 1.6),
        ),
        hintStyle: const TextStyle(color: AppColors.muted, fontSize: 13.5),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          elevation: 0,
          backgroundColor: AppColors.accent,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
          minimumSize: const Size(0, 50),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.btn)),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.accent,
          backgroundColor: AppColors.surface,
          minimumSize: const Size(0, 50),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          side: const BorderSide(color: AppColors.accent, width: 1.5),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.btn)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.accent,
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.ctl)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.card)),
        titleTextStyle: const TextStyle(
            fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.text),
        contentTextStyle:
            const TextStyle(fontSize: 14, height: 1.6, color: AppColors.text2),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        showDragHandle: true,
        dragHandleColor: AppColors.inputBorder,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl)),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: AppColors.accentSoft,
        elevation: 0,
        labelTextStyle: const WidgetStatePropertyAll(
          TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.text),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: AppColors.greyTint,
        selectedColor: AppColors.accentSoft,
        side: BorderSide.none,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.ctl)),
        labelStyle:
            const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.text),
      ),
      tabBarTheme: TabBarThemeData(
        indicatorSize: TabBarIndicatorSize.tab,
        dividerColor: Colors.transparent,
        indicator: BoxDecoration(
          color: AppColors.accentSoft,
          borderRadius: BorderRadius.circular(AppRadius.ctl),
        ),
        labelColor: AppColors.accent,
        unselectedLabelColor: AppColors.muted,
        labelStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
        side: const BorderSide(color: AppColors.inputBorder, width: 1.4),
        fillColor: const WidgetStatePropertyAll(AppColors.accent),
      ),
      radioTheme: const RadioThemeData(
        fillColor: WidgetStatePropertyAll(AppColors.accent),
      ),
      dividerTheme: const DividerThemeData(color: AppColors.line, thickness: 1, space: 1),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppColors.text,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.ctl)),
        contentTextStyle: const TextStyle(fontSize: 13.5, color: Colors.white, height: 1.4),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.accent,
        linearTrackColor: AppColors.lineSoft,
      ),
      listTileTheme: const ListTileThemeData(
        iconColor: AppColors.text,
        textColor: AppColors.text,
        titleTextStyle:
            TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: AppColors.text),
        subtitleTextStyle: TextStyle(fontSize: 12, color: AppColors.muted),
      ),
      drawerTheme: const DrawerThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        width: 288,
      ),
      sliderTheme: const SliderThemeData(
        activeTrackColor: AppColors.accent,
        thumbColor: AppColors.accent,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: const WidgetStatePropertyAll(Colors.white),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? AppColors.accent
              : AppColors.inputBorder,
        ),
      ),
    );
    return base;
  }
}

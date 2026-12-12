import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_icons.dart';
import 'theme.dart';
import 'widgets.dart';

/// نقاط القطع (Patch 14): موبايل < 720، تابلت 720–1099، ديسكتوب ≥ 1100.
class AppBreakpoints {
  AppBreakpoints._();

  static const double mobileMax = 720;
  static const double desktopMin = 1100;

  /// عرض شريط الأيقونات (تابلت) والقائمة الجانبية الثابتة (ديسكتوب).
  static const double railWidth = 72;
  static const double sidebarWidth = 264;

  static bool isMobile(BuildContext context) =>
      MediaQuery.sizeOf(context).width < mobileMax;

  static bool isTablet(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    return w >= mobileMax && w < desktopMin;
  }

  static bool isDesktop(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= desktopMin;
}

/// عرض المحتوى المسموح به داخل [PageContainer].
enum PageWidth {
  /// لوحات المعلومات والقوائم والجداول.
  wide(1120),

  /// النماذج والإعدادات.
  form(720);

  const PageWidth(this.maxWidth);
  final double maxWidth;
}

/// يعلن الهيكل الرئيسي عرض القائمة الجانبية/شريط الأيقونات، فتحسب الشاشات
/// المدمجة هامشها من المساحة الفعلية للمحتوى. الشاشات المدفوعة (بدون هذا
/// النطاق) تستخدم عرض النافذة كاملًا.
class PageLayoutScope extends InheritedWidget {
  const PageLayoutScope({
    super.key,
    required this.reservedWidth,
    required super.child,
  });

  final double reservedWidth;

  @override
  bool updateShouldNotify(PageLayoutScope old) =>
      old.reservedWidth != reservedWidth;
}

/// حسابات المساحة والهوامش المشتركة للقوائم والنماذج — نفس منطق
/// [PageContainer] لكن للـ ListView اللي بتملأ الشاشة بنفسها.
class PageLayout {
  PageLayout._();

  static double availableWidth(BuildContext context) {
    final reserved = context
            .dependOnInheritedWidgetOfExactType<PageLayoutScope>()
            ?.reservedWidth ??
        0;
    return math.max(0, MediaQuery.sizeOf(context).width - reserved);
  }

  /// هامش جانبي يوسّط عمود المحتوى داخل [width.maxWidth].
  static double horizontal(BuildContext context, {PageWidth width = PageWidth.wide}) {
    final available = availableWidth(context);
    final free = available - width.maxWidth;
    if (free <= 0) return available < AppBreakpoints.mobileMax ? 16 : 24;
    return free / 2;
  }

  static EdgeInsets all(
    BuildContext context, {
    PageWidth width = PageWidth.wide,
    double vertical = 16,
  }) {
    final side = horizontal(context, width: width);
    return EdgeInsets.symmetric(horizontal: side, vertical: vertical);
  }

  static EdgeInsets padding(
    BuildContext context, {
    PageWidth width = PageWidth.wide,
    double top = 16,
    double bottom = 16,
  }) {
    final side = horizontal(context, width: width);
    return EdgeInsets.fromLTRB(side, top, side, bottom);
  }
}

/// الحاوية المشتركة لكل الشاشات — بديل العروض العشوائية.
///
/// بتوسّط المحتوى بعرض أقصى ثابت ([PageWidth]) وهامش جانبي 16 على الموبايل
/// و24 على التابلت/الديسكتوب، فكل الشاشات بتصطف على نفس العمود، وصفوف
/// الإعدادات وأزرارها ما بتمتدّش لعرض النافذة.
class PageContainer extends StatelessWidget {
  const PageContainer({
    super.key,
    this.width = PageWidth.wide,
    this.gutter,
    required this.child,
  });

  final PageWidth width;
  final double? gutter;
  final Widget child;

  /// نفس حساب [PageContainer] لكن بیرجّع هامشًا لِـ ListView بدل ما يلفّها.
  static double horizontalOf(
    BuildContext context, {
    PageWidth width = PageWidth.wide,
  }) =>
      PageLayout.horizontal(context, width: width);

  static EdgeInsets allOf(
    BuildContext context, {
    PageWidth width = PageWidth.wide,
    double vertical = 16,
  }) =>
      PageLayout.all(context, width: width, vertical: vertical);

  static EdgeInsets paddingOf(
    BuildContext context, {
    PageWidth width = PageWidth.wide,
    double top = 16,
    double bottom = 16,
  }) =>
      PageLayout.padding(context, width: width, top: top, bottom: bottom);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth;
        final maxWidth = width.maxWidth;
        final side = gutter ??
            (available < AppBreakpoints.mobileMax ? 16.0 : 24.0);
        final w = math.min(available, maxWidth);
        // ارتفاع مضبوط (مش loose) عشان الأعمدة اللي فيها Expanded تشتغل.
        return Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: w,
            height: constraints.maxHeight.isFinite ? constraints.maxHeight : null,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: side),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

/// شبكة حقول بسيطة: عمودين على الديسكتوب، عمود واحد على الموبايل.
class FormGrid extends StatelessWidget {
  const FormGrid({super.key, required this.children, this.spacing = 12});

  final List<Widget> children;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    if (!AppBreakpoints.isDesktop(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) SizedBox(height: spacing),
            children[i],
          ],
        ],
      );
    }
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i += 2) {
      final left = children[i];
      final right = i + 1 < children.length ? children[i + 1] : null;
      rows.add(Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: left),
          SizedBox(width: spacing),
          Expanded(
            child: right ?? const SizedBox.shrink(),
          ),
        ],
      ));
      if (i + 2 < children.length) rows.add(SizedBox(height: spacing));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }
}

/// عنصر قائمة جانبية (يُستخدم في الشريط الكامل وفي شريط الأيقونات).
class SideNavItem extends StatelessWidget {
  const SideNavItem({
    super.key,
    required this.title,
    required this.icon,
    required this.active,
    required this.onTap,
    this.compact = false,
  });

  final String title;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accent;
    final row = Container(
      height: 44,
      padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 10),
      decoration: BoxDecoration(
        color: active ? AppColors.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.ctl),
      ),
      child: Row(
        mainAxisAlignment:
            compact ? MainAxisAlignment.center : MainAxisAlignment.start,
        children: [
          PressScale(
            child: Icon(
              AppIcons.nav(icon, selected: active),
              size: AppIconSize.nav,
              color: active ? accent : AppColors.text2,
            ),
          ),
          if (!compact) ...[
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active ? accent : AppColors.text2,
                ),
              ),
            ),
          ],
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Tooltip(
        message: compact ? title : '',
        waitDuration: const Duration(milliseconds: 400),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.ctl),
            hoverColor: AppColors.lineSoft,
            focusColor: AppColors.accentSoft,
            onTap: onTap,
            child: row,
          ),
        ),
      ),
    );
  }
}

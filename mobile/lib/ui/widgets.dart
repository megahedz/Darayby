import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
// show NumberFormat: بدون هذا، TextDirection الخاص بـ intl يطغى على TextDirection
// الخاص بـ Flutter (المطلوب في SalesBarChart).
import 'package:intl/intl.dart' show NumberFormat;
import '../core/app_config.dart';
import '../core/app_installer.dart';
import 'app_icons.dart';
import 'fancy.dart';
import 'motion.dart';
import 'phosphor_glyphs.dart';
import 'page_layout.dart';
import 'theme.dart';
import 'app_icons.dart';

/// تنسيق الأرقام بفواصل الآلاف وأرقام لاتينية (كما في التصميم المرجعي).
class AppFmt {
  AppFmt._();
  static final NumberFormat _fmt = NumberFormat('#,##0.##', 'en');

  /// المعلمة Object? عمدًا: اسم الدالة نفسه (num) يحجب النوع المدمج `num`
  /// داخل هذا الكلاس، فلا يمكن ذكر النوع نصًا هنا.
  static String num(Object? value) {
    if (value is int) return _fmt.format(value);
    if (value is double) return _fmt.format(value);
    return _fmt.format(0);
  }

  static String money(Object? value, {String currency = 'ج.م'}) {
    if (value is int) return '${_fmt.format(value)} $currency';
    if (value is double) return '${_fmt.format(value)} $currency';
    return '0 $currency';
  }
}

/// زر عصري بتدرّج بنفسجي → أزرق → سيان حول نواة كحلية داكنة (نمط Uiverse).
/// على الويب/الديسكتوب تختفي النواة عند مرور الماوس فيظهر التدرّج كاملًا،
/// والضغط يصغّر الزر قليلًا — نفس إحساس الـ CSS المرجعي.
class GradientButton extends StatefulWidget {
  const GradientButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.icon,
    this.loading = false,
    this.expand = false,
    this.height = 52,
    this.colors = AppGradients.button,
    this.compact = false,
  });

  const GradientButton.icon({
    super.key,
    required this.onPressed,
    required Widget this.icon,
    required Widget label,
    this.loading = false,
    this.expand = false,
    this.height = 52,
    this.colors = AppGradients.button,
    this.compact = false,
  }) : child = label;

  final VoidCallback? onPressed;
  final Widget child;
  final Widget? icon;
  final bool loading;
  final bool expand;
  final double height;
  final List<Color> colors;
  final bool compact;

  @override
  State<GradientButton> createState() => _GradientButtonState();
}

class _GradientButtonState extends State<GradientButton> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null && !widget.loading;
    final radius = widget.compact ? 12.0 : 14.0;

    // Wrap بدل Row: لا يحتاج عرضًا محددًا (يعمل داخل نوافذ الحوار والصفوف
    // والأعمدة الممتدة على حد سواء) ويلف النص الطويل بدل أن يفيض.
    final content = Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: widget.compact ? 6 : 9,
      runSpacing: 4,
      children: [
        if (widget.loading)
          const SizedBox(
            width: 17,
            height: 17,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
          )
        else if (widget.icon != null)
          IconTheme.merge(
            data: IconThemeData(color: Colors.white, size: widget.compact ? 17 : 20),
            child: widget.icon!,
          ),
        DefaultTextStyle.merge(
          style: TextStyle(
            color: Colors.white,
            fontSize: widget.compact ? 13 : 15.5,
            fontWeight: FontWeight.w800,
            height: 1.2,
          ),
          child: IconTheme.merge(
            data: const IconThemeData(color: Colors.white),
            child: widget.child,
          ),
        ),
      ],
    );

    // سطح واحد متدرّج بلون غامق كفاية (زمردي): الأبيض عليه 4.6:1 أو أفضل،
    // فما احتجاناش لطبقة كحلية داخلية. التفاعل يظهر بطبقة بيضاء 8% عند الهوفر
    // وبطبقة داكنة 12% مع تصغير خفيف عند الضغط — بدون أي تغيير في التباين.
    Widget body = AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      constraints: BoxConstraints(minHeight: widget.height),
      padding: EdgeInsets.symmetric(
        horizontal: widget.compact ? 16 : 22,
        vertical: widget.compact ? 4 : 8,
      ),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.centerRight,
          end: Alignment.centerLeft,
          colors: _pressed && enabled
              ? widget.colors.map((c) => Color.lerp(c, Colors.black, 0.12)!).toList()
              : widget.colors,
        ),
        borderRadius: BorderRadius.circular(radius),
        boxShadow: widget.colors == AppGradients.button && enabled
            ? AppGradients.buttonGlow
            : null,
      ),
      // Center بعوامل 1 يلفّ المحتوى بحجمه الطبيعي (بدل التمدد لعرض الحاوية)
      // مع توسيطه رأسيًا داخل minHeight — فأزرار الحوار تبقى بعرض نصّها لا
      // بعرض النافذة، والأزرار الممتدة يحددها expand.
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _hover && enabled ? 1 : 0,
                  duration: const Duration(milliseconds: 160),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.10),
                      borderRadius: BorderRadius.circular(radius),
                    ),
                  ),
                ),
              ),
            ),
            content,
          ],
        ),
      ),
    );

    body = AnimatedScale(
      scale: _pressed ? 0.98 : 1,
      duration: const Duration(milliseconds: 110),
      // التحميل يخفض الشفافية قليلًا فقط: النص «جارٍ تسجيل الدخول…» يبقى مقروءًا.
      child: Opacity(
        opacity: enabled ? 1 : (widget.loading ? 0.9 : 0.5),
        child: body,
      ),
    );

    body = Semantics(
      button: true,
      enabled: enabled,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() {
          _hover = false;
          _pressed = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
          onTap: enabled ? widget.onPressed : null,
          child: body,
        ),
      ),
    );

    if (widget.expand) return SizedBox(width: double.infinity, child: body);
    // Patch 14: على الديسكتوب الإجراء الأساسي بعرض محتواه (160–320) ومصطف
    // لنهاية النموذج بدل ما يبقى شريطًا بعرض النافذة. الحوارات والأعمدة
    // الضيقة تفضل زي ما هي.
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 520 ||
            MediaQuery.sizeOf(context).width < AppBreakpoints.desktopMin) {
          return body;
        }
        return Align(
          alignment: AlignmentDirectional.centerEnd,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 160, maxWidth: 320),
            child: body,
          ),
        );
      },
    );
  }
}

/// شعار ضرايبي — نفس علامة أيقونة التطبيق، مرسومة مباشرة بـ Canvas بدل
/// تحميل صورة: بلاطة كحلية مستديرة، علامة صح ذهبية، شرطة بيضاء مائلة،
/// وحلقة نسبة مئوية بيضاء.
class HesabatakLogo extends StatelessWidget {
  const HesabatakLogo({super.key, this.size = 64});
  final double size;

  @override
  Widget build(BuildContext context) {
    final radius = size * 0.225;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: AppColors.navy.withOpacity(0.18),
            blurRadius: size * 0.22,
            offset: Offset(0, size * 0.07),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: CustomPaint(size: Size.square(size), painter: _LogoPainter(radius)),
      ),
    );
  }
}

class _LogoPainter extends CustomPainter {
  _LogoPainter(this.radius);
  final double radius;

  // الرسم موصوف على شبكة 1024 ثم يُقاس على المقاس المطلوب.
  static const double _grid = 1024;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / _grid;
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );

    canvas.drawRRect(rrect, Paint()..color = AppColors.logoInk);
    canvas.save();
    canvas.clipRRect(rrect);

    Paint stroke(Color color, double width) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width * s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // علامة الصح الذهبية
    final check = Path()
      ..moveTo(286 * s, 500 * s)
      ..lineTo(386 * s, 604 * s)
      ..lineTo(536 * s, 404 * s);
    canvas.drawPath(check, stroke(AppColors.logoGold, 78));

    // الشرطة البيضاء المائلة
    canvas.drawLine(
      Offset(432 * s, 812 * s),
      Offset(704 * s, 300 * s),
      stroke(AppColors.logoLight, 86),
    );

    // حلقة النسبة المئوية
    final center = Offset(706 * s, 700 * s);
    canvas.drawCircle(center, 150 * s, Paint()..color = AppColors.logoLight);
    canvas.drawCircle(center, 58 * s, Paint()..color = AppColors.logoInk);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LogoPainter old) => old.radius != radius;
}

/// أيقونة داخل مربع ملون (نظام الأيقونات الموحد بالمرجع).
/// أيقونة بالنمط المزدوج: طبقة خلفية باهتة (20%) + طبقة أساسية.
/// لو الأيقونة ملهاش نسخة مزدوجة، ترجع عادية — من غير كسر.
class AppDuotoneIcon extends StatelessWidget {
  const AppDuotoneIcon({
    super.key,
    required this.icon,
    required this.color,
    this.size = AppIconSize.action,
  });

  final IconData icon;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final secondary = duotoneSecondary(icon);
    final primary = duotonePrimary(icon) ?? icon;
    if (secondary == null) return Icon(primary, color: color, size: size);
    return Stack(
      alignment: Alignment.center,
      children: [
        Icon(secondary, size: size, color: color.withValues(alpha: 0.20)),
        Icon(primary, size: size, color: color),
      ],
    );
  }
}

/// حركة ضغط خفيفة جدًا للأيقونة النشطة: 0.92 → 1.
/// بتقف تمامًا لما النظام يطلب «تقليل الحركة» (disableAnimations).
class PressScale extends StatefulWidget {
  const PressScale({super.key, required this.child, this.scale = 0.92});

  final Widget child;
  final double scale;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.of(context).disableAnimations;
    return Listener(
      onPointerDown: (_) => setState(() => _pressed = true),
      onPointerUp: (_) => setState(() => _pressed = false),
      onPointerCancel: (_) => setState(() => _pressed = false),
      child: AnimatedScale(
        scale: _pressed && !reduceMotion ? widget.scale : 1,
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

class IconTile extends StatelessWidget {
  const IconTile({
    super.key,
    required this.icon,
    required this.background,
    required this.color,
    this.size = 44,
    this.radius = 13,
  });
  final IconData icon;
  final Color background;
  final Color color;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(radius),
      ),
      // الكروت بتستخدم النمط المزدوج: طبقة ثانية باهتة بنفس اللون.
      child: PressScale(
        // البلاطة الكبيرة (56+) حالة فاضية/رسالة كبيرة: 32.
        child: AppDuotoneIcon(
          icon: icon,
          color: color,
          size: size >= 56 ? AppIconSize.empty : AppIconSize.action,
        ),
      ),
    );
  }
}

/// بطاقة إحصائية للوحة الرئيسية (خلفية ملونة هادئة + أيقونة + قيمة).
class StatCard extends StatelessWidget {
  const StatCard({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.background,
    required this.iconColor,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color background;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    // بطاقة بيضاء نظيفة: اللون يبقى في بلاطة الأيقونة فقط، فيظل الجدول الرقمي
    // هادئًا وقروءًا، ويُقرأ الرقم قبل الزينة.
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 13),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconTile(icon: icon, background: background, color: iconColor, size: 32, radius: 10),
            ],
          ),
          const SizedBox(height: 12),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
                color: AppColors.navy,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// عنوان قسم داخل الشاشة.
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.trailing});
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            child: Text(
              title,
              style: TextStyle(
                fontSize:
                    MediaQuery.sizeOf(context).width >= AppBreakpoints.desktopMin
                        ? 18
                        : 15,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
                color: AppColors.navy,
              ),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// بطاقة بيضاء بحواف دائرية وظل ناعم — الحاوية القياسية لكل الأقسام.
class SectionCard extends StatelessWidget {
  const SectionCard({super.key, required this.child, this.padding});
  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: padding ?? const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: AppColors.line),
      ),
      child: child,
    );
  }
}

/// شريط «تثبيت» فوق أول ما الموقع يفتح — على المتصفح فقط.
///
/// يظهر لما المتصفح يكون عارض التثبيت فعلًا (beforeinstallprompt) ولسه
/// التطبيق مش مثبت، ويختفي نهائيًا بعد «إغلاق» أو بعد التثبيت.
class InstallTopBanner extends StatefulWidget {
  const InstallTopBanner({super.key});

  @override
  State<InstallTopBanner> createState() => _InstallTopBannerState();
}

class _InstallTopBannerState extends State<InstallTopBanner> {
  bool _dismissed = false;

  /// «مش دلوقتي»: إخفاء 7 أيام مع تذكر الاختيار (Patch 9 §2).
  void _notNow() {
    AppInstaller.snoozeInstall();
    setState(() => _dismissed = true);
  }

  Future<void> _install(BuildContext context) async {
    final started = await AppInstaller.install();
    if (started || !context.mounted) return;
    if (AppInstaller.isIosSafari) {
      await _showIosSheet(context);
    } else {
      await _showManualDialog(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb ||
        _dismissed ||
        AppInstaller.isInstalled ||
        AppInstaller.installSnoozed) {
      return const SizedBox.shrink();
    }
    // Patch 14: على التابلت/الديسكتوب شريط مدمج بعرض 720 في وسط المحتوى —
    // مش صف ممتدّ بعرض النافذة. الموبايل كما هو.
    if (MediaQuery.sizeOf(context).width >= AppBreakpoints.mobileMax) {
      return Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(24, 12, 24, 0),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _bar(context),
          ),
        ),
      );
    }
    return _bar(context);
  }

  Widget _bar(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: AppColors.line),
      ),
      child: Row(
        children: [
          Icon(AppIcons.install,
              size: 20, color: AppColors.primary),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'ثبّت «ضرايبي» على جهازك — يفتح من أيقونة ويعمل من غير إنترنت.',
              style: TextStyle(fontSize: 12, height: 1.4, color: AppColors.text),
            ),
          ),
          TextButton(
            onPressed: () => _install(context),
            child: Text('تثبيت'),
          ),
          TextButton(
            onPressed: _notNow,
            style: TextButton.styleFrom(
              foregroundColor: AppColors.muted,
              visualDensity: VisualDensity.compact,
            ),
            child: Text('مش دلوقتي', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }
}

/// iOS Safari: خطوات الإضافة للشاشة الرئيسية (مفيش beforeinstallprompt).
Future<void> _showIosSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    backgroundColor: AppColors.surface,
    builder: (ctx) => Directionality(
      textDirection: TextDirection.rtl,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('إضافة «ضرايبي» للشاشة الرئيسية',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: AppColors.navy)),
              SizedBox(height: 14),
              _IosStep(
                number: '١',
                icon: AppIcons.share,
                text: 'اضغط زر «مشاركة» في سفاري (المربّع اللي فيه سهم لفوق).',
              ),
              SizedBox(height: 12),
              _IosStep(
                number: '٢',
                icon: AppIcons.addSquare,
                text: 'اختر «إضافة إلى الشاشة الرئيسية».',
              ),
              SizedBox(height: 12),
              _IosStep(
                number: '٣',
                icon: AppIcons.checkCircleOutline,
                text: 'اضغط «إضافة» — التطبيق هيبقى أيقونة زي أي تطبيق تاني.',
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _IosStep extends StatelessWidget {
  _IosStep({required this.number, required this.icon, required this.text});

  final String number;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: AppColors.accentSoft,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(icon, size: 20, color: AppColors.accent),
        ),
        SizedBox(width: 12),
        Expanded(
          child: Text(text,
              style: TextStyle(
                  fontSize: 13, height: 1.6, color: AppColors.text2)),
        ),
      ],
    );
  }
}

/// باقي المتصفحات: تثبيت من قائمة المتصفح.
Future<void> _showManualDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Text('تثبيت التطبيق من المتصفح'),
        content: Text(
            'افتح قائمة المتصفح (⋮) واختر «تثبيت التطبيق» أو «إضافة إلى الشاشة الرئيسية».'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text('حسنًا')),
        ],
      ),
    ),
  );
}

/// بطاقة «تثبيت التطبيق على الجهاز» — على المتصفح فقط.
///
/// تستخدم حدث التثبيت الحقيقي الذي يلتقطه index.html (beforeinstallprompt)،
/// ولو المتصفح مش عارض التثبيت (سفاري على الآيفون مثلًا) تعرض خطوات الإضافة
/// من قائمة المتصفح بدل ما تسيب المستخدم حاير.
class InstallAppCard extends StatelessWidget {
  InstallAppCard({super.key});

  @override
  Widget build(BuildContext context) {
    // داخل APK/EXE التطبيق مثبّت أصلًا — البطاقة مالهاش معنى هناك.
    if (!kIsWeb) return SizedBox.shrink();
    if (AppInstaller.isInstalled) {
      return SectionCard(
        child: Row(
          children: [
            IconTile(
              icon: AppIcons.checkCircle,
              background: AppColors.greenTint,
              color: AppColors.greenDark,
              size: 40,
            ),
            SizedBox(width: 10),
            Expanded(
              child: Text('التطبيق مثبّت ✓',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: AppColors.navy)),
            ),
          ],
        ),
      );
    }
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconTile(
                icon: AppIcons.install,
                background: AppColors.greenTint,
                color: AppColors.greenDark,
                size: 40,
              ),
              SizedBox(width: 10),
              Expanded(
                child: Text('تثبيت التطبيق على الجهاز',
                    style: TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.navy)),
              ),
            ],
          ),
          SizedBox(height: 8),
          Text(
            'ثبّت «ضرايبي» كتطبيق على الموبايل أو الكمبيوتر: يفتح من أيقونة زي أي برنامج '
            'ويعمل من غير إنترنت — وأي عملية تعملها بدون نت تتزامن لوحدها أول ما النت يرجع.',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary, height: 1.5),
          ),
          SizedBox(height: 12),
          GradientButton.icon(
            onPressed: () => _install(context),
            icon: Icon(AppIcons.download, size: 20),
            label: Text('تثبيت الآن'),
          ),
        ],
      ),
    );
  }

  Future<void> _install(BuildContext context) async {
    // الزر بيفضل ظاهر حتى لو المتصفح مش جاهز فورًا؛ بنحاول تاني بنفس الجستة.
    final started = await AppInstaller.install();
    if (!context.mounted) return;
    if (started) return; // نافذة المتصفح هي اللي بتكمّل التثبيت
    await showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text('تثبيت التطبيق من المتصفح'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('كروم / إيدج على الأندرويد أو الكمبيوتر:',
                  style: TextStyle(fontWeight: FontWeight.w700)),
              SizedBox(height: 4),
              Text('افتح قائمة المتصفح (⋮) واختر «تثبيت التطبيق» أو «Install app».'),
              SizedBox(height: 12),
              Text('سفاري على الآيفون:', style: TextStyle(fontWeight: FontWeight.w700)),
              SizedBox(height: 4),
              Text('زر المشاركة (□↑) ثم «إضافة إلى الشاشة الرئيسية».'),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text('تمام')),
          ],
        ),
      ),
    );
  }
}

/// رسم بياني أعمدة بسيط للمبيعات (بدون حزم خارجية) — كالمرجع تمامًا:
/// أعمدة زرقاء فوق خط شبكة أفقي مع قيم على المحور.
class SalesBarChart extends StatelessWidget {
  SalesBarChart({super.key, required this.data});
  /// [(تسمية الشهر، القيمة)]
  final List<(String, double)> data;

  @override
  Widget build(BuildContext context) {
    final maxValue = data.fold<double>(1, (m, d) => m > d.$2 ? m : d.$2);
    // خطوات المحور: قيمة قريبة من العدد الجميل الأعلى.
    final step = _niceCeil(maxValue / 3);
    final steps = <double>[step, step * 2, step * 3];
    final top = steps.last;

    // المحور والأعمدة باتجاه LTR كالمرجع (الأشهر من اليسار لليمين).
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 140,
          child: Stack(
            children: [
              // خطوط الشبكة + قيمها
              Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: steps.reversed
                    .map((s) => Row(
                          children: [
                            SizedBox(
                              width: 44,
                              child: Text(
                                AppFmt.num(s),
                                textAlign: TextAlign.left,
                                style: TextStyle(fontSize: 9, color: AppColors.textSecondary),
                              ),
                            ),
                            Expanded(child: Container(height: 1, color: AppColors.border)),
                          ],
                        ))
                    .toList(),
              ),
              // الأعمدة
              PositionedDirectional(
                start: 52,
                end: 0,
                top: 0,
                bottom: 0,
                // الأعمدة بتطلع من تحت واحد ورا التاني.
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: MediaQuery.of(context).disableAnimations
                      ? Duration.zero
                      : const Duration(milliseconds: 1100),
                  builder: (context, t, _) => Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: data.indexed.map((e) {
                    final d = e.$2;
                    final start = 0.4 * e.$1 / data.length;
                    final grow = Curves.easeOutBack.transform(
                        ((t - start) / 0.6).clamp(0.0, 1.0));
                    final ratio = top == 0 ? 0.0 : (d.$2 / top).clamp(0.02, 1.0);
                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 5),
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: FractionallySizedBox(
                            heightFactor: (ratio * grow).clamp(0.0, 1.0),
                            child: Container(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [Color(0xFF5B9BEA), Color(0xFF1565C0)],
                                ),
                                borderRadius: BorderRadius.vertical(top: Radius.circular(6)),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: 6),
        Row(
          children: [
            SizedBox(width: 52),
            Expanded(
              child: Row(
                children: data
                    .map((d) => Expanded(
                          child: Text(
                            d.$1,
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 10, color: AppColors.textSecondary),
                          ),
                        ))
                    .toList(),
              ),
            ),
          ],
        ),
      ],
      ),
    );
  }

  double _niceCeil(double v) {
    if (v <= 0) return 1;
    final mag = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
    final norm = v / mag;
    final nice = norm <= 1 ? 1.0 : (norm <= 2 ? 2.0 : (norm <= 5 ? 5.0 : 10.0));
    return nice * mag;
  }
}

/// جدول بسيط للديسكتوب: رؤوس أعمدة واضحة، صفوف بارتفاع ثابت، خط فاصل
/// وتأثير مرور — بدل بطاقات ممتدة بعرض النافذة.
class AppDataTable extends StatelessWidget {
  AppDataTable({
    super.key,
    required this.columns,
    required this.rows,
    this.onTap,
  });

  /// (عنوان العمود، مرونة العرض)
  final List<(String, int)> columns;
  final List<List<Widget>> rows;
  final void Function(int index)? onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: AppColors.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Container(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            color: AppColors.lineSoft,
            child: Row(
              children: [
                for (final (label, flex) in columns)
                  Expanded(
                    flex: flex,
                    child: Text(
                      label,
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.text2),
                    ),
                  ),
              ],
            ),
          ),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 1, color: AppColors.lineSoft),
            Material(
              color: AppColors.surface,
              child: InkWell(
                hoverColor: AppColors.background,
                onTap: onTap == null ? null : () => onTap!(i),
                child: Container(
                  constraints: BoxConstraints(minHeight: 54),
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    children: [
                      for (var c = 0; c < columns.length; c++)
                        Expanded(
                          flex: columns[c].$2,
                          child: c < rows[i].length
                              ? Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: rows[i][c],
                                )
                              : SizedBox.shrink(),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// صف قائمة قياسي (أيقونة + عنوان + سطر فرعي + رصيد + سهم).
class AppListTile extends StatelessWidget {
  AppListTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trailingLabel,
    this.trailingColor,
    this.iconColor,
    this.iconBackground,
    this.onTap,
    this.trailingChevron = true,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? trailingLabel;
  final Color? trailingColor;
  final Color? iconColor;
  final Color? iconBackground;
  final VoidCallback? onTap;
  final bool trailingChevron;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      hoverColor: AppColors.background,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Row(
          children: [
            IconTile(
              icon: icon,
              background: iconBackground ?? AppColors.greenTint,
              color: iconColor ?? AppColors.primary,
              size: 44,
              radius: 14,
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                          color: AppColors.navy)),
                  const SizedBox(height: 3),
                  Text(subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                ],
              ),
            ),
            if (trailingLabel != null) ...[
              const SizedBox(width: 8),
              Text(
                trailingLabel!,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.2,
                  color: trailingColor ?? AppColors.navy,
                ),
              ),
            ],
            if (trailingChevron) ...[
              const SizedBox(width: 4),
              Icon(AppIcons.chevronLeft, size: 20, color: AppColors.textSecondary),
            ],
          ],
        ),
      ),
    );
  }
}

/// غلاف تفاعلي: يصغّر المحتوى عند الضغط ويكبر قليلًا عند مرور الماوس —
/// حركة خفيفة تجعل البلاطات تحس كأزرار حقيقية بدل صور ثابتة.
class PressableScale extends StatefulWidget {
  const PressableScale({
    super.key,
    required this.child,
    this.onTap,
    this.borderRadius = 18,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double borderRadius;

  @override
  State<PressableScale> createState() => _PressableScaleState();
}

class _PressableScaleState extends State<PressableScale> {
  bool _pressed = false;
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? 0.94 : (_hover ? 1.04 : 1),
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          child: widget.child,
        ),
      ),
    );
  }
}

/// صف داخل جدول البنود.
class ItemRow extends StatelessWidget {
  const ItemRow({
    super.key,
    required this.onDelete,
    required this.child,
  });
  final VoidCallback onDelete;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // في RTL تظهر أيقونة الحذف في بداية الصف (يمين) كالمرجع.
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(AppIcons.delete, color: AppColors.red, size: 20),
            onPressed: onDelete,
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// صف ملخص (تسمية + قيمة) يُستخدم في الفواتير والتقارير.
class SummaryRow extends StatelessWidget {
  const SummaryRow({
    super.key,
    required this.label,
    required this.value,
    this.emphasized = false,
    this.valueColor,
  });
  final String label;
  final String value;
  final bool emphasized;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final style = emphasized
        ? TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.navy)
        : TextStyle(fontSize: 13.5, color: AppColors.textSecondary);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: style),
          Text(value,
              style: TextStyle(
                fontSize: emphasized ? 16 : 14,
                fontWeight: FontWeight.w800,
                color: valueColor ?? AppColors.navy,
              )),
        ],
      ),
    );
  }
}

/// شارة حالة نصية دائمًا (لا لون وحده): مرحّل/مسدد أخضر، مسودة/مستحق كهرماني،
/// ومحايد لأي وسم آخر — حسب مواصفة الواجهة.
class StatusPill extends StatelessWidget {
  const StatusPill(this.label, {super.key, this.tone = PillTone.neutral});

  final String label;
  final PillTone tone;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (tone) {
      PillTone.ok => (AppColors.okBg, AppColors.okFg),
      PillTone.warn => (AppColors.warnBg, AppColors.warnFg),
      PillTone.neutral => (AppColors.neutralBg, AppColors.neutralFg),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Text(
        label,
        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: fg),
      ),
    );
  }
}

enum PillTone { ok, warn, neutral }

/// بطاقة رقم مختصرة للوحة التحكم: تسمية صغيرة فوق قيمة كبيرة.
class KpiTile extends StatelessWidget {
  const KpiTile({
    super.key,
    required this.label,
    required this.value,
    this.icon,
    this.hint,
    this.onTap,
    this.valueColor,
    this.hintColor,
    this.tone = TileColors.emerald,
  });

  final Color tone;
  final String label;
  final String value;
  final IconData? icon;
  final String? hint;
  final VoidCallback? onTap;
  final Color? valueColor;
  final Color? hintColor;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.card),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(AppRadius.card),
          border: Border.all(color: AppColors.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (icon != null) ...[
              GradientIconTile(icon: AppIcons.fill(icon!), color: tone, size: 34),
              const SizedBox(height: 10),
            ],
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 12, height: 1.35, color: AppColors.muted),
            ),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: CountUpText(
                value,
                textDirection: TextDirection.ltr,
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                  color: valueColor ?? AppColors.text,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            if (hint != null) ...[
              const SizedBox(height: 3),
              Text(hint!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 10.5, color: hintColor ?? AppColors.muted)),
            ],
          ],
        ),
      ),
    );
  }
}

/// مجموعة أقسام في القائمة الجانبية (عنوان المجموعة + أقسامها).
class AppDrawerGroup {
  const AppDrawerGroup(this.title, this.items);
  final String title;
  final List<(String, IconData)> items;
}

/// القائمة الجانبية (RTL) — شعار + الأقسام مقسّمة مجموعات + الملف الشخصي.
class AppDrawer extends StatelessWidget {
  const AppDrawer({
    super.key,
    required this.groups,
    required this.current,
    required this.onSelect,
    required this.userName,
    required this.companyName,
    required this.onLogout,
  });

  /// مجموعات الأقسام، كل قسم: (عنوان، أيقونة)
  final List<AppDrawerGroup> groups;
  final String current;
  final ValueChanged<String> onSelect;
  final String userName;
  final String companyName;
  final VoidCallback onLogout;

  @override
  Widget build(BuildContext context) {
    return Drawer(
      backgroundColor: AppColors.surface,
      // In RTL the drawer opens from the end (visually left), so the rounded
      // edge faces the screen's left side and the hinge stays flat.
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(left: Radius.circular(AppRadius.xl)),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ===== هوية المشروع =====
            Container(
              margin: const EdgeInsets.fromLTRB(10, 10, 10, 4),
              padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
              decoration: BoxDecoration(
                gradient: AppGradients.brandGradient,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.primary.withOpacity(0.24),
                    blurRadius: 24,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const HesabatakLogo(size: 38),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('ضرايبي',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 18, fontWeight: FontWeight.w800, color: Colors.white)),
                            const SizedBox(height: 2),
                            Text(
                              companyName.isEmpty ? 'حسابات مشروعك' : companyName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, color: Colors.white.withOpacity(0.78)),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      if (AppConfig.appVersion.isNotEmpty) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            'إصدار ${AppConfig.appVersion}',
                            style: const TextStyle(
                                fontSize: 10.5, fontWeight: FontWeight.w700, color: Colors.white),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Text(userName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white.withOpacity(0.9))),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
                children: [
                  for (var g = 0; g < groups.length; g++) ...[
                    Padding(
                      padding: EdgeInsets.fromLTRB(10, g == 0 ? 2 : 10, 10, 4),
                      child: Text(
                        groups[g].title,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.3,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                    for (final (title, icon) in groups[g].items)
                      _DrawerItem(
                        title: title,
                        icon: icon,
                        color: _colorFor(title),
                        active: title == current,
                        onTap: () {
                          Navigator.of(context).pop();
                          onSelect(title);
                        },
                      ),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: Container(
                decoration: BoxDecoration(
                  color: AppColors.background,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: AppColors.border),
                ),
                child: ListTile(
                  dense: true,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
                  leading: CircleAvatar(
                    radius: 17,
                    backgroundColor: AppColors.greenTint,
                    child: Icon(AppIcons.user, size: 20, color: AppColors.primary),
                  ),
                  title: Text(userName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  subtitle: const Text('تسجيل الخروج من الحساب', style: TextStyle(fontSize: 11)),
                  trailing: IconButton(
                    tooltip: 'تسجيل الخروج',
                    icon: Icon(AppIcons.logout, size: 20, color: AppColors.red),
                    onPressed: onLogout,
                  ),
                  onTap: onLogout,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DrawerItem extends StatelessWidget {
  const _DrawerItem({
    required this.title,
    required this.icon,
    required this.color,
    required this.active,
    required this.onTap,
  });
  final String title;
  final IconData icon;
  final Color color;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      margin: const EdgeInsets.symmetric(vertical: 1),
      decoration: BoxDecoration(
        color: active ? AppColors.accentFill : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.md),
        boxShadow: active
            ? [
                BoxShadow(
                  color: AppColors.accentFill.withOpacity(0.22),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          child: Row(
            children: [
              _DrawerIcon(icon: icon, color: color, active: active),
              const SizedBox(width: 12),
              Expanded(
                child: AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 180),
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                    color: active ? AppColors.onAccent : AppColors.navy,
                  ),
                  child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
              if (active)
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// أيقونة القائمة الجانبية بنفس هوية البلاطات السريعة في الرئيسية:
/// تدرّج خفيف من لون القسم للأبيض، حدّ رفيع بلونه، وظلّ ملوّن ناعم.
class _DrawerIcon extends StatelessWidget {
  const _DrawerIcon({required this.icon, required this.color, required this.active});

  final IconData icon;
  final Color color;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: active ? Colors.white.withOpacity(0.16) : color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, size: 20, color: active ? Colors.white : color),
    );
  }
}

/// لون كل قسم في القائمة الجانبية (نظام الأيقونات الملون).
Color _colorFor(String section) {
  // لون واحد لكل مجموعة منطقية: أموال داخلة (أخضر)، خارجة (أحمر)،
  // أطراف (أزرق/بنفسجي)، وبنية تحتية (رمادي) — بدل عشوائية الألوان.
  switch (section) {
    case 'الرئيسية':
      return AppColors.primary;
    case 'المبيعات':
      return AppColors.greenDark;
    case 'المشتريات':
      return AppColors.purple;
    case 'المصروفات':
      return AppColors.red;
    case 'العملاء':
      return const Color(0xFF1E6FD9);
    case 'الموردون':
      return AppColors.purple;
    case 'البنوك':
      return const Color(0xFF1E6FD9);
    case 'الأصناف':
      return AppColors.amber;
    case 'الخزنة والبنك':
      return const Color(0xFF1E6FD9);
    case 'الأصول الثابتة':
      return AppColors.teal;
    case 'التقارير':
      return AppColors.primary;
    case 'الإعدادات':
      return AppColors.textSecondary;
    default:
      return AppColors.primary;
  }
}

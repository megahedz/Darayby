import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;

bool _still(BuildContext context) => MediaQuery.of(context).disableAnimations;

/// دخول متتابع: العنصر يطلع من تحت وهو بيظهر، وكل [index] يتأخر شوية.
class Reveal extends StatelessWidget {
  const Reveal({super.key, required this.child, this.index = 0});

  final Widget child;
  final int index;

  @override
  Widget build(BuildContext context) {
    if (_still(context)) return child;
    final delay = index * 90;
    final total = delay + 450;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: total),
      curve: Interval(delay / total, 1, curve: Curves.easeOutCubic),
      child: child,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 24 * (1 - t)),
          child: Transform.scale(scale: 0.96 + 0.04 * t, child: child),
        ),
      ),
    );
  }
}

/// رقم بيعدّ من الصفر لقيمته. بياخد النص المنسّق («3,800» أو «10,000 ج.م»)
/// وبيرجع في الآخر لنفس النص بالظبط.
class CountUpText extends StatelessWidget {
  const CountUpText(this.text, {super.key, this.style, this.textDirection});

  final String text;
  final TextStyle? style;
  final TextDirection? textDirection;

  static final _number = RegExp(r'\d[\d,]*(\.\d+)?');

  @override
  Widget build(BuildContext context) {
    final match = _number.firstMatch(text);
    if (match == null || _still(context)) {
      return Text(text, style: style, textDirection: textDirection);
    }
    final raw = match.group(0)!;
    final target = double.parse(raw.replaceAll(',', ''));
    final decimals = match.group(1) == null ? 0 : match.group(1)!.length - 1;
    final format = NumberFormat.decimalPatternDigits(
        locale: 'en', decimalDigits: decimals);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: target),
      duration: const Duration(milliseconds: 900),
      curve: Curves.easeOutCubic,
      builder: (context, value, _) => Text(
        value == target
            ? text
            : text.replaceRange(match.start, match.end, format.format(value)),
        style: style,
        textDirection: textDirection,
      ),
    );
  }
}

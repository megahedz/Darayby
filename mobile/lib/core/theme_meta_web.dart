import 'package:flutter/material.dart' show Color;
import 'package:web/web.dart' as web;

import '../ui/app_palette.dart';

/// المتصفح: `meta[name=theme-color]` (لون شريط المتصفح في PWA) يتبع الوضع.
void applyThemeMeta(AppPalette palette) {
  try {
    final content = _hex(palette.isDark ? palette.bg : palette.surface);
    final tag = web.document.querySelector('meta[name="theme-color"]');
    if (tag != null) tag.setAttribute('content', content);
    final root = web.document.querySelector('html');
    if (root != null) root.setAttribute('style', 'background-color:$content');
  } catch (_) {
    // الويب القديم/وضع خاص: تحديث اللون تحسين شكلي فقط.
  }
}

String _hex(Color color) =>
    '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';

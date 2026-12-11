/// تحديث `meta[name=theme-color]` (الويب) وألوان شريط الحالة (الموبايل)
/// عند تغيير وضع العرض — من غير ما تدخل الشاشات في تفاصيل المنصة.
import '../ui/app_palette.dart';
import 'theme_meta_stub.dart'
    if (dart.library.js_interop) 'theme_meta_web.dart' as impl;

class ThemeMeta {
  ThemeMeta._();
  static void apply(AppPalette palette) => impl.applyThemeMeta(palette);
}

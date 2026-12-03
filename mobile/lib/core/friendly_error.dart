import 'api_client.dart';

/// رسالة عربية واحدة لفشل تحميل قائمة في قائمة منسدلة (موردين/عملاء).
///
/// الشاشات كانت تبتلع الخطأ بـ `catch (_) {}` فتبدو القائمة كأنها فارغة
/// («مفيش موردين») حتى لو السبب انقطاع اتصال أو خطأ سيرفر — وهذا ما كان
/// يخفي تعطّل الأصناف ويظهر كخطأ 500 عند الحفظ. الآن كل شاشة تُظهر سبب
/// الشاشة الحقيقي مع زر «إعادة المحاولة».
String loadErrorMessage(Object error, String what) {
  if (error is ApiException) {
    if (error.statusCode == 401) return 'انتهت الجلسة، سجّل الدخول مرة أخرى';
    if (error.statusCode == 403) return 'ليس لديك صلاحية عرض $what';
    return 'تعذر تحميل $what (كود ${error.statusCode})';
  }
  return 'تعذر تحميل $what — تأكد من الاتصال';
}

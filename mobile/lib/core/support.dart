import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

/// رقم الدعم كما يُعرض للمستخدم (بالصيغة المحلية).
const String supportPhoneDisplay = '01272474918';

/// نفس الرقم بالصيغة الدولية التي يطلبها رابط واتساب.
const String _supportPhoneIntl = '201272474918';

/// رابط محادثة واتساب مع الدعم، مع رسالة جاهزة توفّر على المستخدم الكتابة.
Uri whatsAppSupportUri({String? message}) {
  final text = message ?? 'السلام عليكم، محتاج مساعدة في تطبيق ضرايبي.';
  return Uri.parse(
      'https://wa.me/$_supportPhoneIntl?text=${Uri.encodeComponent(text)}');
}

/// يفتح محادثة واتساب مع الدعم. يرجّع false لو الجهاز ما قدرش يفتح الرابط
/// (واتساب غير مثبّت ومفيش متصفح) — وساعتها الشاشة تعرض الرقم نفسه بدل
/// ما العملية تفشل بصمت.
Future<bool> openWhatsAppSupport({String? message}) async {
  final text = message ?? 'السلام عليكم، محتاج مساعدة في تطبيق ضرايبي.';
  final candidates = <Uri>[
    // أندرويد: نجرّب تطبيق واتساب مباشرة أولًا…
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
      Uri.parse('whatsapp://send?phone=$_supportPhoneIntl'
          '&text=${Uri.encodeComponent(text)}'),
    // …ثم الرابط العام الذي يفتح التطبيق أو المتصفح على أي جهاز.
    whatsAppSupportUri(message: text),
  ];
  for (final uri in candidates) {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return true;
    } catch (_) {
      // رابط واحد فشل لا يمنع تجربة التالي.
    }
  }
  return false;
}

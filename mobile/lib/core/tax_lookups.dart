/// أكواد دليل المصلحة (نموذج 41 وغيره) بتيجي من السيرفر، واسم الكود ممكن
/// يكون لسه مكان مؤقت: «كود 3 — راجع موقع المصلحة» لحد ما الاسم الرسمي
/// يتسجل. في الحالة دي نعرض الكود لوحده بدل ما نعرض تحذير طويل جوه كل قائمة.
///
/// الشاشات كلها بتستخدم الدالة دي، فأي اسم رسمي يتسجل في قاعدة البيانات
/// يظهر تلقائيًا في فاتورة الشراء وفي سند الصرف بنفس الشكل.
String taxLookupLabel(Object? entry) {
  if (entry is Map) {
    final code = entry['code'];
    final name = (entry['name_ar'] as String? ?? '').trim();
    final codeText = code?.toString() ?? '';
    if (name.isEmpty) return codeText;
    if (name.startsWith('كود ') && name.contains('راجع موقع المصلحة')) {
      return codeText.isEmpty ? name : codeText;
    }
    if (codeText.isEmpty) return name;
    return '$codeText — $name';
  }
  return entry?.toString() ?? '';
}

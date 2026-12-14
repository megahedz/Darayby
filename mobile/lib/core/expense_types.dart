/// أنواع المصروف — قائمة واحدة يستخدمها الإدخال السريع («مصروف») وشاشة
/// المصروفات، عشان الأنواع ما تختلفش بين الشاشتين (كان فيه قائمتين:
/// 8 أنواع في الإدخال السريع و7 في الشاشة).
///
/// الأكواد هي حسابات المصروفات الجاهزة في دليل الحسابات (6900 = أخرى بدون
/// تصنيف). الأيقونات والألوان مكانها الشاشة نفسها، لأنها عرض مش بيانات.
class ExpenseType {
  const ExpenseType(this.code, this.name);

  final String code;
  final String name;
}

const List<ExpenseType> expenseTypes = <ExpenseType>[
  ExpenseType('6100', 'إيجار'),
  ExpenseType('6200', 'كهرباء ومياه'),
  ExpenseType('6300', 'مرتبات'),
  ExpenseType('6400', 'مواصلات'),
  ExpenseType('6500', 'صيانة'),
  ExpenseType('6600', 'تسويق'),
  ExpenseType('6900', 'مصروفات أخرى'),
];

/// «مصروف مخصص»: المستخدم يكتب اسمه بنفسه، فيترحّل على حساب «أخرى».
const String customExpenseCode = 'custom';

/// النوع الافتراضي لما ما فيش اختيار.
const String defaultExpenseCode = '6900';

/// تعريف بنك/حساب بنكي للشركة — الحساب 1200 في دليل الحسابات يبقى مصدر
/// الرصيد المحاسبي، وهذا السجل يعرّف البنوك وأرقام حساباتها للاستخدام
/// في التعاملات والكشوف.
class BankAccountSummary {
  BankAccountSummary({
    required this.id,
    required this.name,
    this.accountNumber,
    this.iban,
    this.branch,
    this.notes,
  });

  final int id;
  final String name;
  final String? accountNumber;
  final String? iban;
  final String? branch;
  final String? notes;

  /// سطر فرعي: رقم الحساب ثم الآيبان ثم الفرع.
  String get detailLine {
    final parts = [accountNumber, iban, branch]
        .where((v) => v != null && v.trim().isNotEmpty)
        .cast<String>();
    return parts.isEmpty ? 'بدون بيانات حساب' : parts.join(' · ');
  }

  factory BankAccountSummary.fromJson(Map<String, dynamic> json) => BankAccountSummary(
        id: json['id'] as int,
        name: json['name'] as String,
        accountNumber: json['account_number'] as String?,
        iban: json['iban'] as String?,
        branch: json['branch'] as String?,
        notes: json['notes'] as String?,
      );
}

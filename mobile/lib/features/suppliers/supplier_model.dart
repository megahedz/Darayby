class SupplierSummary {
  SupplierSummary({
    required this.id,
    required this.name,
    this.phone,
    this.address,
    this.country,
    this.taxId,
    this.notes,
    this.supplierKind = 'registered',
    this.appliesAdvancePayments = false,
    this.hasForm8 = false,
  });

  final int id;
  final String name;
  final String? phone;
  final String? address;
  final String? country;
  final String? taxId;
  final String? notes;
  final String supplierKind;
  final bool appliesAdvancePayments;
  final bool hasForm8;

  /// مورد بدون فاتورة ضريبية — مشترياته مصروف غير مؤيد بمستندات.
  bool get noInvoice => supplierKind == 'no_invoice';

  /// استثناء من الخصم والإضافة (دفعات مقدمة أو نموذج 8).
  bool get withholdingExempt => appliesAdvancePayments || hasForm8;

  /// سطر فرعي للقائمة: الهاتف ثم البلد/العنوان — أول معلومة متاحة.
  String get contactLine {
    final parts = [phone, country, address]
        .where((v) => v != null && v.trim().isNotEmpty)
        .cast<String>();
    return parts.isEmpty ? '—' : parts.join(' · ');
  }

  factory SupplierSummary.fromJson(Map<String, dynamic> json) => SupplierSummary(
        id: json['id'] as int,
        name: json['name'] as String,
        phone: json['phone'] as String?,
        address: json['address'] as String?,
        country: json['country'] as String?,
        taxId: json['tax_id'] as String?,
        notes: json['notes'] as String?,
        supplierKind: (json['supplier_kind'] as String?) ?? 'registered',
        appliesAdvancePayments: json['applies_advance_payments'] == true,
        hasForm8: json['has_form8'] == true,
      );
}

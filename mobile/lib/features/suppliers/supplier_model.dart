class SupplierSummary {
  SupplierSummary({
    required this.id,
    required this.name,
    this.phone,
    this.address,
    this.country,
    this.taxId,
    this.notes,
  });

  final int id;
  final String name;
  final String? phone;
  final String? address;
  final String? country;
  final String? taxId;
  final String? notes;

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
      );
}

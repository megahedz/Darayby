/// Maps 1:1 to GET /companies/{id}/dashboard.
class DashboardData {
  DashboardData({
    required this.cashBalance,
    required this.bankBalance,
    required this.receivableFromCustomers,
    required this.payableToSuppliers,
    required this.periodSales,
    required this.periodPurchases,
    required this.periodExpenses,
    required this.netProfit,
    required this.currencyLabel,
    required this.salesSeries,
    required this.vatDue,
    required this.recentOperations,
  });

  final double cashBalance;
  final double bankBalance;
  final double receivableFromCustomers;
  final double payableToSuppliers;
  final double periodSales;
  final double periodPurchases;
  final double periodExpenses;
  final double netProfit;
  final String currencyLabel;

  /// [(تسمية الشهر، قيمة المبيعات)] آخر 6 أشهر، الأقدم أولًا.
  final List<(String, double)> salesSeries;

  /// صافي ض.ق.م المستحق (مخرجات − مدخلات).
  final double vatDue;

  /// آخر القيود اليومية للعرض في الرئيسية.
  final List<RecentOperation> recentOperations;

  double get liquidity => cashBalance + bankBalance;

  factory DashboardData.fromJson(Map<String, dynamic> json) {
    double parse(String key) {
      final value = json[key];
      if (value is num) return value.toDouble();
      return double.tryParse(value?.toString() ?? '') ?? 0;
    }

    final series = (json['مبيعات_آخر_6أشهر'] as List<dynamic>? ?? const [])
        .map((e) => (
              (e as Map<String, dynamic>)['label'] as String,
              double.parse(e['value'] as String),
            ))
        .toList();
    return DashboardData(
      cashBalance: parse('رصيد_الخزينة'),
      bankBalance: parse('رصيد_البنك'),
      receivableFromCustomers: parse('لدى_العملاء'),
      payableToSuppliers: parse('للموردين'),
      periodSales: parse('مبيعات_الفترة'),
      periodPurchases: parse('المشتريات'),
      periodExpenses: parse('المصروفات'),
      netProfit: parse('صافي_الربح'),
      currencyLabel: json['العملة'] as String? ?? 'ج.م',
      salesSeries: series,
      vatDue: parse('الضريبة_المستحقة'),
      recentOperations: (json['آخر_العمليات'] as List<dynamic>? ?? const [])
          .map((e) => RecentOperation.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class RecentOperation {
  const RecentOperation({
    required this.id,
    required this.date,
    required this.description,
    required this.amount,
    required this.kindLabel,
    required this.status,
  });

  final int id;
  final String date;
  final String description;
  final double amount;
  final String kindLabel;
  final String status;

  factory RecentOperation.fromJson(Map<String, dynamic> json) => RecentOperation(
        id: (json['id'] as num?)?.toInt() ?? 0,
        date: json['date'] as String? ?? '',
        description: json['description'] as String? ?? '',
        amount: double.tryParse(json['amount']?.toString() ?? '') ?? 0,
        kindLabel: json['kind_label'] as String? ?? 'قيد',
        status: json['status'] as String? ?? 'مرحّل',
      );
}

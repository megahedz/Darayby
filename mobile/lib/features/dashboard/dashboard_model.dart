/// Maps 1:1 to GET /companies/{id}/dashboard.
class DashboardData {
  DashboardData({
    required this.cashBalance,
    required this.bankBalance,
    required this.receivableFromCustomers,
    required this.payableToSuppliers,
    required this.periodSales,
    required this.periodPurchases,
    required this.periodCogs,
    required this.inventoryPurchases,
    required this.zeroCostItems,
    required this.periodExpenses,
    required this.netProfit,
    required this.currencyLabel,
    required this.salesSeries,
    required this.topProducts,
    required this.lowStock,
    required this.vatDue,
    required this.recentOperations,
  });

  final double cashBalance;
  final double bankBalance;
  final double receivableFromCustomers;
  final double payableToSuppliers;
  final double periodSales;
  final double periodPurchases;

  /// تكلفة البضاعة المباعة — بتتخصم فعلاً من الربح (البند 20-6).
  final double periodCogs;

  /// مشتريات لسه في المخزون — أصل، مش مصروف.
  final double inventoryPurchases;

  /// أصناف اتباعت وتكلفتها صفر (اسم + كمية).
  final List<ZeroCostItem> zeroCostItems;
  final double periodExpenses;
  final double netProfit;
  final String currencyLabel;

  /// [(تسمية الشهر، قيمة المبيعات)] آخر 6 أشهر، الأقدم أولًا.
  final List<(String, double)> salesSeries;

  /// أفضل الأصناف مبيعًا في الفترة (حتى 5).
  final List<TopProduct> topProducts;

  /// الأصناف التي وصلت لحد الطلب أو أقل.
  final LowStock lowStock;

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
      periodCogs: parse('تكلفة_المبيعات'),
      inventoryPurchases: parse('مشتريات_المخزون'),
      zeroCostItems: (json['أصناف_بدون_تكلفة'] as List<dynamic>? ?? const [])
          .map((e) => ZeroCostItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      periodExpenses: parse('المصروفات'),
      netProfit: parse('صافي_الربح'),
      currencyLabel: json['العملة'] as String? ?? 'ج.م',
      salesSeries: series,
      topProducts: (json['أفضل_الأصناف'] as List<dynamic>? ?? const [])
          .map((e) => TopProduct.fromJson(e as Map<String, dynamic>))
          .toList(),
      lowStock: LowStock.fromJson(
          (json['أصناف_تحت_الحد'] as Map<String, dynamic>?) ?? const {}),
      vatDue: parse('الضريبة_المستحقة'),
      recentOperations: (json['آخر_العمليات'] as List<dynamic>? ?? const [])
          .map((e) => RecentOperation.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

/// صنف اتباع وتكلفته صفر — بيخلي الربح مبالغ فيه لحد ما تتسجل تكلفته.
class ZeroCostItem {
  const ZeroCostItem({required this.id, required this.name, required this.quantity});

  final int id;
  final String name;
  final double quantity;

  factory ZeroCostItem.fromJson(Map<String, dynamic> json) => ZeroCostItem(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: json['name'] as String? ?? '-',
        quantity: double.tryParse(json['quantity']?.toString() ?? '') ?? 0,
      );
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

/// صنف من قائمة «أفضل الأصناف» في الرئيسية.
class TopProduct {
  const TopProduct({
    required this.name,
    required this.quantity,
    required this.total,
  });

  final String name;
  final double quantity;
  final double total;

  factory TopProduct.fromJson(Map<String, dynamic> json) => TopProduct(
        name: json['name'] as String? ?? '-',
        quantity: double.tryParse(json['quantity']?.toString() ?? '') ?? 0,
        total: double.tryParse(json['total']?.toString() ?? '') ?? 0,
      );
}

/// عدّاد الأصناف تحت حد الطلب وأول أصناف منها.
class LowStock {
  const LowStock({required this.count, required this.items});

  final int count;
  final List<LowStockItem> items;

  factory LowStock.fromJson(Map<String, dynamic> json) => LowStock(
        count: (json['count'] as num?)?.toInt() ?? 0,
        items: (json['items'] as List<dynamic>? ?? const [])
            .map((e) => LowStockItem.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

class LowStockItem {
  const LowStockItem({
    required this.name,
    required this.currentStock,
    required this.minimumStock,
  });

  final String name;
  final double currentStock;
  final double minimumStock;

  factory LowStockItem.fromJson(Map<String, dynamic> json) => LowStockItem(
        name: json['name'] as String? ?? '-',
        currentStock: double.tryParse(json['current_stock']?.toString() ?? '') ?? 0,
        minimumStock: double.tryParse(json['minimum_stock']?.toString() ?? '') ?? 0,
      );
}

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../reports/export_service.dart';

/// تقرير داخلي (مش إقرار): المصروفات غير المؤيدة بمستندات — مشتريات
/// الموردين من نوع «بدون فاتورة». تُخصم من الربح المحاسبي، وغير قابلة
/// للخصم ضريبيًا، فتُضاف لصافي الربح عند حساب ضريبة الدخل.
class UndocumentedExpensesScreen extends StatefulWidget {
  const UndocumentedExpensesScreen({super.key});

  @override
  State<UndocumentedExpensesScreen> createState() => _UndocumentedExpensesScreenState();
}

class _UndocumentedExpensesScreenState extends State<UndocumentedExpensesScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month, 1);
  Map<String, dynamic>? _data;
  bool _loading = true;
  String? _error;

  String get _period => DateFormat('yyyy-MM').format(_month);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _api.getUndocumentedExpenses(AppConfig.companyId, period: _period);
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'تعذر تحميل التقرير. تأكد من الاتصال وحاول مرة أخرى.';
      });
    }
  }

  void _shiftMonth(int delta) {
    setState(() => _month = DateTime(_month.year, _month.month + delta, 1));
    _load();
  }

  Future<void> _export() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final file = await _api.downloadUndocumentedExpenses(period: _period);
      if (!mounted) return;
      final ok = await shareFile(context, file.bytes, file.fileName);
      if (!ok) messenger.showSnackBar(const SnackBar(content: Text('تعذر مشاركة الملف.')));
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text('تعذر تجهيز ملف Excel.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = (_data?['rows'] as List<dynamic>?) ?? const [];
    final bySupplier = (_data?['by_supplier'] as List<dynamic>?) ?? const [];
    final total = _data?['total'] as String? ?? '0';
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppHeader(
        title: 'المصروفات غير المؤيدة',
        showBack: true,
        actions: [
          IconButton(
            tooltip: 'تصدير Excel',
            onPressed: _data == null ? null : _export,
            icon: const Icon(Icons.file_download_outlined, color: AppColors.navy),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: PageContainer.paddingOf(context, top: 14, bottom: 28),
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(AppRadius.ctl),
                border: Border.all(color: AppColors.line),
              ),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => _shiftMonth(-1),
                    icon: const Icon(Icons.chevron_right_rounded),
                    tooltip: 'الشهر السابق',
                  ),
                  Expanded(
                    child: Text(
                      DateFormat('MM / yyyy').format(_month),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text),
                    ),
                  ),
                  IconButton(
                    onPressed: () => _shiftMonth(1),
                    icon: const Icon(Icons.chevron_left_rounded),
                    tooltip: 'الشهر التالي',
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (_loading)
              const Padding(
                padding: EdgeInsets.only(top: 40),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              SectionCard(child: Text(_error!, style: const TextStyle(color: AppColors.red))),
            if (!_loading && _error == null) ...[
              SectionCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('إجمالي المصروفات غير القابلة للخصم',
                        style: TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.muted)),
                    const SizedBox(height: 6),
                    Text(AppFmt.money(double.tryParse(total) ?? 0),
                        style: const TextStyle(
                            fontSize: 22, fontWeight: FontWeight.w800, color: AppColors.red)),
                    const SizedBox(height: 6),
                    const Text(
                      'تُضاف لصافي الربح عند حساب ضريبة الدخل — الحساب 625030.',
                      style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (rows.isEmpty)
                const SectionCard(
                  child: Text('مفيش مصروفات غير مؤيدة في الشهر ده.',
                      style: TextStyle(color: AppColors.textSecondary)),
                )
              else ...[
                for (final row in rows) ...[
                  SectionCard(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    child: AppListTile(
                      icon: Icons.receipt_long_outlined,
                      title: (row['supplier'] as String?)?.isNotEmpty == true
                          ? row['supplier'] as String
                          : '—',
                      subtitle: '${row['date']} · ${row['description']} · ${row['paid_from']}',
                      trailingLabel: AppFmt.money(double.tryParse('${row['amount']}') ?? 0),
                      trailingColor: AppColors.red,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                const SizedBox(height: 6),
                if (bySupplier.isNotEmpty)
                  SectionCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text('الإجمالي حسب المورد',
                            style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w800,
                                color: AppColors.navy)),
                        const SizedBox(height: 8),
                        for (final s in bySupplier)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                    child: Text('${s['name']}',
                                        style: const TextStyle(fontSize: 13))),
                                Text(
                                  AppFmt.money(double.tryParse('${s['amount']}') ?? 0),
                                  style: const TextStyle(
                                      fontSize: 13, fontWeight: FontWeight.w700),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

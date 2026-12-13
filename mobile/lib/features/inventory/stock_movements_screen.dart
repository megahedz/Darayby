import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/app_icons.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../../ui/fancy.dart';

/// البند 18-C: حركات المخزون — شراء/بيع/تسوية بالباركود أو الجرد.
class StockMovementsScreen extends StatefulWidget {
  const StockMovementsScreen({super.key});

  @override
  State<StockMovementsScreen> createState() => _StockMovementsScreenState();
}

class _StockMovementsScreenState extends State<StockMovementsScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  List<dynamic> _rows = const [];
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final rows = await _api.getStockMovements(AppConfig.companyId);
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  double _d(Object? v) => double.tryParse(v?.toString() ?? '') ?? 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: const AppHeader(title: 'حركة المخزون', showBack: true),
      body: _loading
          ? const Center(child: AppLoader())
          : _failed
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('تعذر تحميل حركات المخزون. تأكد من الاتصال.',
                          style: TextStyle(color: AppColors.textSecondary)),
                      const SizedBox(height: 12),
                      GradientButton(
                          onPressed: _load,
                          child: const Text('إعادة المحاولة')),
                    ],
                  ),
                )
              : RefreshIndicator(
                  color: AppColors.accent,
                  onRefresh: _load,
                  child: ListView(
                    padding: PageContainer.paddingOf(context, top: 16, bottom: 40),
                    children: [
                      if (_rows.isEmpty)
                        SectionCard(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 22),
                            child: Column(
                              children: [
                                Icon(AppIcons.receipt,
                                    size: 32, color: AppColors.muted),
                                const SizedBox(height: 8),
                                Text('لا توجد حركات مخزون بعد.',
                                    style: TextStyle(
                                        fontSize: 12.5,
                                        color: AppColors.textSecondary)),
                              ],
                            ),
                          ),
                        )
                      else
                        SectionCard(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          child: Column(
                            children: [
                              for (var i = 0; i < _rows.length; i++) ...[
                                if (i > 0)
                                  Divider(height: 16, color: AppColors.lineSoft),
                                _tile(_rows[i] as Map<String, dynamic>),
                              ],
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
    );
  }

  Widget _tile(Map<String, dynamic> m) {
    final gain = m['kind'] == 'purchase_in';
    final loss = m['kind'] == 'sale_out';
    final color = gain
        ? AppColors.accent
        : loss
            ? AppColors.red
            : AppColors.amber;
    final qty = _d(m['quantity']);
    return Row(
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: AppColors.lineSoft,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            gain
                ? AppIcons.download
                : loss
                    ? AppIcons.trendingUp
                    : AppIcons.inventory,
            size: 20,
            color: color,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(m['name'] as String? ?? '-',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w600)),
              Row(
                children: [
                  Text(m['date'] as String? ?? '',
                      textDirection: TextDirection.ltr,
                      style:
                          TextStyle(fontSize: 10.5, color: AppColors.muted)),
                  const SizedBox(width: 6),
                  StatusPill(m['kind_label'] as String? ?? 'حركة'),
                ],
              ),
            ],
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text('${gain ? '+' : loss ? '−' : ''}${AppFmt.num(qty)} ${m['unit'] ?? ''}',
                style: TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w700, color: color)),
            Text(AppFmt.money(_d(m['value'])),
                textDirection: TextDirection.ltr,
                style: TextStyle(fontSize: 10.5, color: AppColors.muted)),
          ],
        ),
      ],
    );
  }
}

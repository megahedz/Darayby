import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/company_features.dart';
import '../../ui/app_icon_badge.dart';
import '../../ui/app_icons.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import 'barcode_scan_screen.dart';
import '../../ui/fancy.dart';

/// صف جرد لصنف واحد: الرصيد من النظام + الكمية المعدودة.
class _CountRow {
  _CountRow(this.product) : counted = TextEditingController();

  final Map<String, dynamic> product;
  final TextEditingController counted;

  int get id => product['id'] as int;
  String get name => product['name'] as String? ?? '-';
  String get unit => product['unit'] as String? ?? '';
  double get system =>
      double.tryParse(product['current_stock']?.toString() ?? '') ?? 0;

  /// فاضي = لسه ما اتعدهوش، فالفرق صفر.
  double? get countedQty {
    final text = counted.text.trim();
    if (text.isEmpty) return null;
    return double.tryParse(text);
  }

  double get diff => (countedQty ?? system) - system;

  void dispose() => counted.dispose();
}

/// البند 18-C: الجرد بالباركود — امسح الأصناف، اكتب الكمية المعدودة،
/// والسيرفر يسوّي الرصيد ويرحّل فرق الجرد على حسابه في الأستاذ.
class StocktakeScreen extends StatefulWidget {
  const StocktakeScreen({super.key, this.scanner});

  /// مصدر الأكواد — الاختبارات تمرر دالة ثابتة بدل الكاميرا.
  final Future<List<String>> Function()? scanner;

  @override
  State<StocktakeScreen> createState() => _StocktakeScreenState();
}

class _StocktakeScreenState extends State<StocktakeScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  List<Map<String, dynamic>> _products = const [];
  final List<_CountRow> _rows = [];
  Map<String, dynamic>? _recon;
  bool _loading = true;
  bool _failed = false;
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final row in _rows) {
      row.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final results = await Future.wait([
        _api.getProducts(AppConfig.companyId),
        _api.getStockReconciliation(AppConfig.companyId),
      ]);
      if (!mounted) return;
      setState(() {
        _products = (results[0] as List<dynamic>)
            .map((e) => e as Map<String, dynamic>)
            .toList();
        _recon = results[1] as Map<String, dynamic>;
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

  Map<String, dynamic>? _findProduct(String text) {
    final key = text.trim().toLowerCase();
    if (key.isEmpty) return null;
    for (final p in _products) {
      if ((p['barcode'] as String? ?? '').trim().toLowerCase() == key ||
          (p['name'] as String? ?? '').trim() == text.trim()) {
        return p;
      }
    }
    return null;
  }

  void _addProduct(Map<String, dynamic> product) {
    if (_rows.any((r) => r.id == product['id'])) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('«${product['name']}» موجود في الجرد بالفعل.')));
      return;
    }
    setState(() => _rows.add(_CountRow(product)));
  }

  Future<void> _scan() async {
    final custom = widget.scanner;
    final codes = custom != null
        ? await custom()
        : await Navigator.of(context).push<List<String>>(
            MaterialPageRoute(builder: (_) => const BarcodeScanScreen()),
          );
    if (!mounted || codes == null || codes.isEmpty) return;
    final unknown = <String>[];
    for (final code in codes) {
      final product = _findProduct(code);
      if (product == null) {
        unknown.add(code);
      } else {
        _addProduct(product);
      }
    }
    if (unknown.isNotEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              'باركود غير مسجّل: ${unknown.first} — أضف الصنف من شاشة الأصناف أولًا.')));
    }
  }

  Future<void> _apply() async {
    final counts = <Map<String, dynamic>>[];
    for (final row in _rows) {
      final counted = row.countedQty;
      if (counted == null) continue;
      if (counted < 0) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('كمية «${row.name}» لا تكون سالبة.')));
        return;
      }
      counts.add({'product_id': row.id, 'counted_qty': counted.toString()});
    }
    if (counts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('اكتب الكمية المعدودة لصنف واحد على الأقل.')));
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تطبيق الجرد'),
          content: const Text(
              'الرصيد هيتسوّى على الكمية المعدودة، وفرق الجرد هيتسجل قيدًا في الأستاذ. مش هينفع التراجع من الشاشة.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('إلغاء')),
            FilledButton(
                key: const Key('stocktake-confirm'),
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('تطبيق')),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _applying = true);
    try {
      final result =
          await _api.postStocktake(AppConfig.companyId, counts);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              'تم الجرد: ${result['adjusted']} صنف اتسوّى — زيادة ${result['gain_value']} ونقص ${result['loss_value']}.')));
      for (final row in _rows) {
        row.dispose();
      }
      _rows.clear();
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.serverMessage ?? 'تعذر تطبيق الجرد.')));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر تطبيق الجرد. حاول مرة أخرى.')));
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // المخزون متوقف → مفيش جرد. الشاشة مش في القوائم، ودي حماية لو اتفتحت
    // من لينك قديم أو من مسح باركود (البند 20-5).
    if (CompanyFeatures.instance.stockHidden) {
      return Scaffold(
        backgroundColor: AppColors.background,
        appBar: const AppHeader(title: 'الجرد بالباركود', showBack: true),
        body: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            'المخزون متوقف من إعدادات الشركة — الجرد مش متاح. '
            'فعّل المخزون الأول؛ القيود والأرصدة القديمة زي ما هي.',
            style: TextStyle(fontSize: 13.5, height: 1.6, color: AppColors.textSecondary),
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: const AppHeader(title: 'الجرد بالباركود', showBack: true),
      body: _loading
          ? const Center(child: AppLoader())
          : _failed
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('تعذر تحميل بيانات الجرد. تأكد من الاتصال.',
                          style: TextStyle(color: AppColors.textSecondary)),
                      const SizedBox(height: 12),
                      GradientButton(
                          onPressed: _load,
                          child: const Text('إعادة المحاولة')),
                    ],
                  ),
                )
              : ListView(
                  padding: PageContainer.paddingOf(context, top: 16, bottom: 90),
                  children: [
                    _reconciliationCard(),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: GradientButton(
                            key: const Key('stocktake-scan'),
                            onPressed: _scan,
                            child: const Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(AppIcons.scan, size: 20),
                                SizedBox(width: 6),
                                Text('امسح الأصناف'),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('stocktake-pick'),
                            onPressed: _pickProduct,
                            icon: const Icon(AppIcons.add, size: 20),
                            label: const Text('أضف صنفًا'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (_rows.isEmpty)
                      SectionCard(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 22),
                          child: Column(
                            children: [
                              Icon(AppIcons.scan, size: 32, color: AppColors.muted),
                              const SizedBox(height: 8),
                              Text(
                                'امسح باركود الأصناف أو أضفها، وبعدها اكتب الكمية المعدودة.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    fontSize: 12.5, color: AppColors.textSecondary),
                              ),
                            ],
                          ),
                        ),
                      )
                    else
                      SectionCard(
                        child: Column(
                          children: [
                            for (var i = 0; i < _rows.length; i++) ...[
                              if (i > 0)
                                Divider(height: 18, color: AppColors.lineSoft),
                              _rowTile(_rows[i]),
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
      bottomNavigationBar: _rows.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: GradientButton(
                  key: const Key('stocktake-apply'),
                  onPressed: _applying ? null : _apply,
                  child: _applying
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Text('تطبيق الجرد (${_rows.length})'),
                ),
              ),
            ),
    );
  }

  Widget _reconciliationCard() {
    final recon = _recon;
    if (recon == null) return const SizedBox.shrink();
    final difference = _d(recon['difference']);
    final matched = difference.abs() < 0.01;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AppIconBadge(
                  icon: AppIcons.reportsLine, tone: AppIconTone.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('مطابقة المخزون مع الأستاذ',
                        style: TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w800)),
                    Text(
                      matched
                          ? 'الرصيدين متطابقين'
                          : 'فرق ${AppFmt.money(difference)} — راجع الحركات',
                      key: const Key('stocktake-recon-status'),
                      style: TextStyle(
                          fontSize: 12,
                          color: matched ? AppColors.accent : AppColors.red),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _metric('قيمة الأستاذ', _d(recon['ledger_value'])),
              const SizedBox(width: 10),
              _metric('قيمة الأصناف', _d(recon['stock_value'])),
            ],
          ),
        ],
      ),
    );
  }

  Widget _metric(String label, double value) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.lineSoft,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style:
                      TextStyle(fontSize: 10.5, color: AppColors.textSecondary)),
              const SizedBox(height: 2),
              Text(AppFmt.money(value),
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      );

  Widget _rowTile(_CountRow row) {
    final diff = row.countedQty == null ? 0.0 : row.diff;
    final hasDiff = diff.abs() > 0.0001;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(row.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600)),
                Text(
                  'الرصيد ${AppFmt.num(row.system)} ${row.unit}'
                  '${hasDiff ? ' — الفرق ${diff > 0 ? '+' : ''}${AppFmt.num(diff)}' : ''}',
                  key: Key('stocktake-diff-${row.id}'),
                  style: TextStyle(
                      fontSize: 11,
                      color: hasDiff
                          ? (diff > 0 ? AppColors.accent : AppColors.red)
                          : AppColors.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 90,
            child: TextField(
              key: Key('stocktake-count-${row.id}'),
              controller: row.counted,
              textDirection: TextDirection.ltr,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              textAlign: TextAlign.center,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                isDense: true,
                hintText: 'العدد',
                contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              ),
            ),
          ),
          IconButton(
            tooltip: 'حذف من الجرد',
            onPressed: () => setState(() {
              row.dispose();
              _rows.remove(row);
            }),
            icon: Icon(AppIcons.close, size: 20),
          ),
        ],
      ),
    );
  }

  Future<void> _pickProduct() async {
    final picked = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.6,
          child: Column(
            children: [
              const Padding(
                padding: EdgeInsets.all(14),
                child: Text('أضف صنفًا للجرد',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
              Expanded(
                child: ListView(
                  children: [
                    for (final p in _products)
                      ListTile(
                        dense: true,
                        title: Text(p['name'] as String? ?? '-'),
                        subtitle: Text(
                            'الرصيد ${p['current_stock'] ?? '0'} ${p['unit'] ?? ''}'),
                        onTap: () => Navigator.of(ctx).pop(p),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked != null && mounted) _addProduct(picked);
  }
}

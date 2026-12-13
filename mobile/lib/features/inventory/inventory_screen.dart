import 'package:flutter/material.dart';
import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../../ui/app_icon_badge.dart';
import '../../ui/app_icons.dart';
import 'barcode_scan_screen.dart';
import 'stock_movements_screen.dart';
import 'stocktake_screen.dart';
import '../../ui/fancy.dart';

/// الأصناف — كتالوج تعريفي بالأصناف/الخدمات اللي بتبيعها: الاسم، الوحدة،
/// الوصف الحر، سعر الشراء والبيع. في وضع الأصناف (catalog_mode) لا يوجد
/// جرد كميات — وكل صنف جاهز يُختار مباشرة في فاتورة البيع أو الشراء.
class InventoryScreen extends StatefulWidget {
  const InventoryScreen({super.key, this.scanner});

  /// مصدر الأكواد الممسوحة — الافتراضي شاشة الكاميرا، والاختبارات بتمرر
  /// دالة بترجع أكواد جاهزة بدل الكاميرا.
  final Future<List<String>> Function()? scanner;

  @override
  State<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends State<InventoryScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _search = TextEditingController();
  List<dynamic> _products = const [];
  bool _loading = true;
  bool _failed = false;
  bool _catalogMode = false; // وضع الأصناف — من إعدادات الشركة
  bool _lowOnly = false; // فلتر «تحت حد الطلب»

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// البند 18: بحث محلي بالاسم أو الكود أو الباركود + فلتر حد الطلب.
  List<dynamic> get _visibleProducts {
    final q = _search.text.trim().toLowerCase();
    return _products.where((row) {
      final p = row as Map<String, dynamic>;
      if (_lowOnly) {
        final stock = _d(p['current_stock'] as String?);
        final min = _d(p['minimum_stock'] as String?);
        if (!(min > 0 && stock <= min)) return false;
      }
      if (q.isEmpty) return true;
      return (p['name'] as String? ?? '').toLowerCase().contains(q) ||
          (p['sku'] as String? ?? '').toLowerCase().contains(q) ||
          (p['barcode'] as String? ?? '').toLowerCase().contains(q);
    }).toList();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final results = await Future.wait([
        _api.getProducts(AppConfig.companyId),
        _api.getSettings(AppConfig.companyId),
      ]);
      if (!mounted) return;
      setState(() {
        _products = results[0] as List<dynamic>;
        _catalogMode = (results[1] as Map<String, dynamic>)['catalog_mode'] == true;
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

  double _d(String? v) => double.tryParse(v ?? '') ?? 0;

  /// يفتح الكاميرا/القارئ ويرجع الأكواد. تستخدمه الأزرار والاختبارات.
  Future<List<String>> _scanCodes() async {
    final custom = widget.scanner;
    if (custom != null) return custom();
    final codes = await Navigator.of(context).push<List<String>>(
      MaterialPageRoute(builder: (_) => const BarcodeScanScreen()),
    );
    return codes ?? const [];
  }

  /// البند 18-B: كود ممسوح → صنف موجود يتفتح للتعديل، وكود غير معروف
  /// يفتح «إضافة صنف» بالباركود جاهزًا. عدة أكواد في مسح متتابع.
  Future<void> _scanForProducts() async {
    final codes = await _scanCodes();
    if (!mounted || codes.isEmpty) return;
    final unknown = <String>[];
    for (final code in codes) {
      final key = code.trim().toLowerCase();
      Map<String, dynamic>? match;
      for (final row in _products) {
        final p = row as Map<String, dynamic>;
        if ((p['barcode'] as String? ?? '').trim().toLowerCase() == key) {
          match = p;
          break;
        }
      }
      if (match != null) {
        await _editProduct(match);
      } else {
        unknown.add(code);
      }
    }
    if (unknown.isNotEmpty && mounted) {
      // أول كود غير معروف يفتح صنفًا جديدًا، والباقي يظهر في رسالة.
      await _addProduct(barcode: unknown.first, isNewBarcode: true);
      if (unknown.length > 1 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('${unknown.length - 1} باركود آخر غير مسجّل — أضفه من زر المسح.')));
      }
    }
  }

  Future<void> _addProduct({String? barcode, bool isNewBarcode = false}) async {
    final name = TextEditingController();
    final sku = TextEditingController();
    final barcodeField = TextEditingController(text: barcode ?? '');
    final unit = TextEditingController(text: 'قطعة');
    final description = TextEditingController();
    final purchase = TextEditingController();
    final selling = TextEditingController();
    final opening = TextEditingController();
    final minimum = TextEditingController();
    bool saving = false;
    final catalog = _catalogMode;

    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) => Padding(
          padding: EdgeInsets.only(
            left: 20, right: 20, top: 20,
            bottom: MediaQuery.of(sheetCtx).viewInsets.bottom + 20,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(isNewBarcode ? 'صنف جديد من الباركود' : 'إضافة صنف',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.navy)),
                if (isNewBarcode) ...[
                  const SizedBox(height: 4),
                  Text('الباركود $barcode مش مسجّل — كمّل اسم الصنف والأسعار.',
                      style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                ],
                const SizedBox(height: 14),
                TextField(
                  controller: name,
                  autofocus: true,
                  decoration: const InputDecoration(labelText: 'اسم الصنف *'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: description,
                  decoration: const InputDecoration(
                    labelText: 'وصف الصنف (اختياري)',
                    hintText: 'يُعبّى تلقائيًا في وصف بند الفاتورة عند اختياره',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('product-barcode-field'),
                  controller: barcodeField,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(
                    labelText: 'الباركود (اختياري)',
                    hintText: 'مثال: 6221031088421',
                    prefixIcon: Icon(AppIcons.barcode, size: 20),
                    helperText: 'أرقام أو حروف إنجليزية وشرطة — فريد داخل الشركة',
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: sku,
                        decoration: const InputDecoration(labelText: 'كود الصنف (اختياري)'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: unit,
                        decoration: const InputDecoration(labelText: 'الوحدة'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: purchase,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'سعر الشراء', suffixText: 'ج.م'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: selling,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'سعر البيع', suffixText: 'ج.م'),
                      ),
                    ),
                  ],
                ),
                if (!catalog) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: opening,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'كمية افتتاحية'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: minimum,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'حد الطلب الأدنى'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'لو أدخلت كمية افتتاحية سيُسجَّل رصيدها كمساهمة من رأس المال (تحتاج سعر شراء).',
                    style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                  ),
                ] else ...[
                  const SizedBox(height: 6),
                  Text(
                    'وضع الأصناف: تعريف فقط بدون جرد كميات — البيع والشراء لا يتأثران برصيد.',
                    style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                  ),
                ],
                const SizedBox(height: 14),
                GradientButton(
                  onPressed: saving
                      ? null
                      : () async {
                          final n = name.text.trim();
                          if (n.isEmpty) {
                            ScaffoldMessenger.of(context)
                                .showSnackBar(const SnackBar(content: Text('اسم الصنف مطلوب')));
                            return;
                          }
                          setSheetState(() => saving = true);
                          try {
                            await _api.createProduct(
                              AppConfig.companyId,
                              name: n,
                              sku: sku.text.trim(),
                              barcode: barcodeField.text.trim(),
                              unit: unit.text.trim().isEmpty ? 'قطعة' : unit.text.trim(),
                              description: description.text.trim(),
                              purchasePrice: double.tryParse(purchase.text.trim()) ?? 0,
                              sellingPrice: double.tryParse(selling.text.trim()) ?? 0,
                              openingStockQty: catalog ? 0 : (double.tryParse(opening.text.trim()) ?? 0),
                              minimumStock: double.tryParse(minimum.text.trim()) ?? 0,
                            );
                            if (sheetCtx.mounted) Navigator.of(sheetCtx).pop(true);
                          } on ApiException catch (e) {
                            if (sheetCtx.mounted) {
                              // رسالة السيرفر العربية (باركود مكرر/غير صالح) أولًا.
                              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                                  content: Text(e.serverMessage ??
                                      (e.statusCode == 400
                                          ? 'تحقق من البيانات — الكمية الافتتاحية تحتاج سعر شراء صحيح'
                                          : 'تعذر إضافة الصنف'))));
                            }
                          } catch (_) {
                            if (sheetCtx.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('تعذر إضافة الصنف. حاول مرة أخرى.')));
                            }
                          } finally {
                            setSheetState(() => saving = false);
                          }
                        },
                  child: saving
                      ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('حفظ الصنف'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (ok == true) _load();
  }

  /// تعديل صنف موجود: الاسم، الباركود، الأسعار، حد الطلب، الوحدة.
  /// الباركود المكرر يترفض من السيرفر برسالة عربية تظهر كما هي.
  Future<void> _editProduct(Map<String, dynamic> p) async {
    final name = TextEditingController(text: p['name'] as String? ?? '');
    final barcode =
        TextEditingController(text: p['barcode'] as String? ?? '');
    final unit = TextEditingController(text: p['unit'] as String? ?? 'قطعة');
    final purchase =
        TextEditingController(text: p['purchase_price'] as String? ?? '0');
    final selling =
        TextEditingController(text: p['selling_price'] as String? ?? '0');
    final minimum =
        TextEditingController(text: p['minimum_stock'] as String? ?? '0');
    bool saving = false;

    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) => Padding(
          padding: EdgeInsets.only(
            left: 20, right: 20, top: 20,
            bottom: MediaQuery.of(sheetCtx).viewInsets.bottom + 20,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('تعديل صنف',
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: AppColors.navy)),
                const SizedBox(height: 14),
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'اسم الصنف *'),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('product-edit-barcode'),
                  controller: barcode,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(
                    labelText: 'الباركود',
                    hintText: 'سيبه فاضي لو مفيش باركود',
                    prefixIcon: Icon(AppIcons.barcode, size: 20),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: unit,
                  decoration: const InputDecoration(labelText: 'الوحدة'),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: purchase,
                        keyboardType:
                            const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(
                            labelText: 'سعر الشراء', suffixText: 'ج.م'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: selling,
                        keyboardType:
                            const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(
                            labelText: 'سعر البيع', suffixText: 'ج.م'),
                      ),
                    ),
                  ],
                ),
                if (!_catalogMode) ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: minimum,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration:
                        const InputDecoration(labelText: 'حد الطلب الأدنى'),
                  ),
                ],
                const SizedBox(height: 14),
                GradientButton(
                  key: const Key('product-edit-save'),
                  onPressed: saving
                      ? null
                      : () async {
                          final n = name.text.trim();
                          if (n.isEmpty) {
                            ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                    content: Text('اسم الصنف مطلوب')));
                            return;
                          }
                          setSheetState(() => saving = true);
                          try {
                            await _api.updateProduct(
                              AppConfig.companyId,
                              p['id'] as int,
                              name: n,
                              barcode: barcode.text.trim(),
                              unit: unit.text.trim().isEmpty
                                  ? 'قطعة'
                                  : unit.text.trim(),
                              purchasePrice:
                                  double.tryParse(purchase.text.trim()) ?? 0,
                              sellingPrice:
                                  double.tryParse(selling.text.trim()) ?? 0,
                              minimumStock:
                                  double.tryParse(minimum.text.trim()) ?? 0,
                            );
                            if (sheetCtx.mounted) Navigator.of(sheetCtx).pop(true);
                          } on ApiException catch (e) {
                            if (sheetCtx.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                      content: Text(e.serverMessage ??
                                          'تعذر تعديل الصنف')));
                            }
                          } catch (_) {
                            if (sheetCtx.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                      content: Text(
                                          'تعذر تعديل الصنف. حاول مرة أخرى.')));
                            }
                          } finally {
                            setSheetState(() => saving = false);
                          }
                        },
                  child: saving
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('حفظ التعديل'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (ok == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final lowCount = _products.where((p) {
      final stock = _d(p['current_stock'] as String?);
      final min = _d(p['minimum_stock'] as String?);
      return min > 0 && stock <= min;
    }).length;
    final visible = _visibleProducts;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppHeader(title: 'الأصناف', showBack: true),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.accentFill,
        foregroundColor: AppColors.onAccent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        onPressed: _addProduct,
        icon: const Icon(AppIcons.add),
        label: const Text('إضافة صنف'),
      ),
      body: _loading
          ? const Center(child: AppLoader())
          : _failed
              ? _ErrorState(onRetry: _load)
              : RefreshIndicator(
                  color: AppColors.primary,
                  onRefresh: () async => _load(),
                  child: ListView(
                    padding: PageContainer.paddingOf(context, top: 16, bottom: 90),
                    children: [
                      SectionCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                AppIconBadge(
                                    icon: AppIcons.inventory,
                                    tone: AppIconTone.stock),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text('${_products.length} صنف',
                                          style: TextStyle(
                                              fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.navy)),
                                      Text(
                                        _catalogMode
                                            ? 'تعريف فقط — بدون جرد كميات'
                                            : lowCount > 0
                                                ? '$lowCount صنف تحت حد الطلب'
                                                : 'كل الأصناف متوفرة',
                                        style: TextStyle(
                                            fontSize: 12,
                                            color: !_catalogMode && lowCount > 0
                                                ? AppColors.red
                                                : AppColors.textSecondary),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      // البند 18: بحث بالاسم/الكود/الباركود + فلتر حد الطلب.
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const Key('inventory-search'),
                              controller: _search,
                              decoration: InputDecoration(
                                hintText: 'ابحث بالاسم أو الكود أو امسح الباركود…',
                                prefixIcon: Icon(AppIcons.search, size: 20),
                                suffixIcon: _search.text.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: 'مسح البحث',
                                        onPressed: _search.clear,
                                        icon: Icon(AppIcons.close, size: 20),
                                      ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filledTonal(
                            key: const Key('inventory-scan'),
                            tooltip: 'مسح الباركود بالكاميرا',
                            onPressed: _scanForProducts,
                            icon: const Icon(AppIcons.scan, size: 24),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          // كميات المخزون متخفية في وضع الأصناف (البند 20-5).
                          if (!_catalogMode) ...[
                            FilterChip(
                              key: const Key('inventory-low-filter'),
                              selected: _lowOnly,
                              onSelected: (v) => setState(() => _lowOnly = v),
                              label: Text('تحت حد الطلب ($lowCount)'),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Text(
                            '${visible.length} من ${_products.length}',
                            style: TextStyle(
                                fontSize: 12, color: AppColors.textSecondary),
                          ),
                        ],
                      ),
                      if (!_catalogMode) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                key: const Key('inventory-stocktake'),
                                onPressed: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                      builder: (_) => const StocktakeScreen()),
                                ),
                                icon: const Icon(AppIcons.scan, size: 20),
                                label: const Text('جرد بالباركود'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: OutlinedButton.icon(
                                key: const Key('inventory-movements'),
                                onPressed: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                      builder: (_) =>
                                          const StockMovementsScreen()),
                                ),
                                icon: const Icon(AppIcons.receipt, size: 20),
                                label: const Text('حركة المخزون'),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 10),
                      if (_products.isEmpty)
                        SectionCard(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Column(
                              children: [
                                Text('لا توجد أصناف بعد',
                                    style: TextStyle(color: AppColors.textSecondary)),
                                const SizedBox(height: 12),
                                GradientButton.icon(
                                  onPressed: _addProduct,
                                  icon: const Icon(AppIcons.add, size: 20),
                                  label: const Text('إضافة أول صنف'),
                                ),
                              ],
                            ),
                          ),
                        )
                      else if (visible.isEmpty)
                        SectionCard(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Center(
                              child: Text('مفيش أصناف مطابقة للبحث',
                                  style: TextStyle(
                                      color: AppColors.textSecondary)),
                            ),
                          ),
                        )
                      else
                        SectionCard(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                          child: Column(
                            children: [
                              for (final row in visible)
                                Builder(builder: (context) {
                                  final p = row as Map<String, dynamic>;
                                  final barcode =
                                      (p['barcode'] as String?)?.trim() ?? '';
                                  return AppListTile(
                                    key: Key('product-tile-${p['id']}'),
                                    icon: AppIcons.inventory,
                                    title: p['name'] as String,
                                    subtitle: '${_catalogMode ? _catalogSubtitle(p) : 'الرصيد: ${AppFmt.num(_d(p['current_stock'] as String?))} ${p['unit'] ?? ''}'
                                          ' — القيمة: ${AppFmt.money(_d(p['current_stock'] as String?) * _d(p['purchase_price'] as String?))}'}'
                                        '${barcode.isEmpty ? '' : ' — باركود: $barcode'}',
                                    trailingLabel:
                                        _catalogMode ? null : _statusLabel(p),
                                    trailingColor:
                                        _catalogMode ? null : _statusColor(p),
                                    trailingChevron: true,
                                    onTap: () => _editProduct(p),
                                  );
                                }),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
    );
  }

  String _catalogSubtitle(Map<String, dynamic> p) {
    final desc = (p['description'] as String?)?.trim() ?? '';
    final sell = _d(p['selling_price'] as String?);
    final unit = (p['unit'] as String?) ?? '';
    if (desc.isNotEmpty) return desc;
    if (sell > 0) return 'سعر البيع: ${AppFmt.money(sell)}${unit.isEmpty ? '' : ' / $unit'}';
    return 'سعر البيع: 0.00';
  }

  String? _statusLabel(Map<String, dynamic> p) {
    final stock = _d(p['current_stock'] as String?);
    final min = _d(p['minimum_stock'] as String?);
    if (min <= 0) return null;
    if (stock <= 0) return 'نفد';
    if (stock <= min) return 'منخفض';
    return null;
  }

  Color? _statusColor(Map<String, dynamic> p) {
    final stock = _d(p['current_stock'] as String?);
    final min = _d(p['minimum_stock'] as String?);
    if (min <= 0) return null;
    return stock <= 0 ? AppColors.red : AppColors.amber;
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('تعذر تحميل الأصناف. تأكد من الاتصال وحاول مرة أخرى.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary)),
          const SizedBox(height: 12),
          GradientButton(onPressed: onRetry, child: const Text('إعادة المحاولة')),
        ],
      ),
    );
  }
}

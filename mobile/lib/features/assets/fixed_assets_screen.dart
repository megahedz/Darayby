import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../../ui/app_icon_badge.dart';
import '../../ui/app_icons.dart';
import '../../ui/fancy.dart';

/// فئات الأصول المعروضة — الاسم ← دور الحساب (system_role) اللي السيرفر
/// بيستخدمه لجلب حساب الأصل ومجمع الإهلاك. مفيش أكواد حسابات هنا.
const _categories = <String, String>{
  'FA_BUILDINGS': 'مباني وإنشاءات',
  'FA_MACHINERY': 'آلات ومعدات',
  'FA_VEHICLES': 'وسائل نقل وانتقال',
  'FA_FURNITURE': 'أثاث ومفروشات',
  'FA_IT': 'أجهزة حاسب آلي',
  'FA_TOOLS': 'عدد وأدوات',
  'FA_LEASEHOLD': 'تحسينات في أماكن مستأجرة',
  'FA_ROU': 'أصول حق الانتفاع',
  'FA_LAND': 'أراضي (لا تُستهلك)',
  'FA_CWIP': 'مشروعات تحت التنفيذ (لا تُستهلك)',
};

const _nonDepreciable = {'FA_LAND', 'FA_CWIP'};

/// الأصول الثابتة — سجل متعدد: كل أصل بفئته وتكلفته وعمره ومجمع إهلاكه.
/// الشراء من الخزينة/البنك يُرحَّل قيد واحد (أصل مدين / نقدية دائن)، والإهلاك
/// بالقسط الثابت يُرحَّل من السجل (مصروف الإهلاك / مجمع الإهلاك).
class FixedAssetsScreen extends StatefulWidget {
  const FixedAssetsScreen({super.key});

  @override
  State<FixedAssetsScreen> createState() => _FixedAssetsScreenState();
}

class _FixedAssetsScreenState extends State<FixedAssetsScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);

  List<Map<String, dynamic>> _assets = const [];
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
      final rows = await _api.getFixedAssets(AppConfig.companyId);
      if (!mounted) return;
      setState(() {
        _assets = rows.cast<Map<String, dynamic>>();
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

  double _num(dynamic v) => double.tryParse(v?.toString() ?? '') ?? 0;

  double get _totalCost => _assets.fold(0.0, (s, a) => s + _num(a['cost']));
  double get _totalAccum =>
      _assets.fold(0.0, (s, a) => s + _num(a['accumulated_depreciation']));

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _addAsset() async {
    final name = TextEditingController();
    final cost = TextEditingController();
    final life = TextEditingController(text: '5');
    final salvage = TextEditingController(text: '0');
    DateTime date = DateTime.now();
    String category = 'FA_MACHINERY';
    String source = 'cash';
    bool opening = false;
    bool saving = false;
    final paidNow = TextEditingController();
    String paySource = 'cash';
    bool priceIncludesVat = false;

    // مورد (آجل) الضريبة: قائمة الموردين وإعدادات الشركة لازم تكون جاهزة
    // قبل فتح الورقة، وإلا المستخدم مايشوفش الاختيار الجديد (البند 20-3).
    var suppliers = <Map<String, dynamic>>[];
    int? supplierId;
    double vatRate = 0;
    try {
      final rows = await _api.getSuppliers(AppConfig.companyId);
      suppliers = rows.cast<Map<String, dynamic>>();
    } catch (_) {}
    try {
      final settings = await _api.getSettings(AppConfig.companyId);
      if (settings['vat_registered'] == true && settings['vat_enabled'] == true) {
        vatRate = double.tryParse(settings['vat_rate']?.toString() ?? '') ?? 0;
      }
    } catch (_) {}
    if (!mounted) return;
    if (suppliers.isNotEmpty) supplierId = suppliers.first['id'] as int?;

    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final depreciable = !_nonDepreciable.contains(category);
          return Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 20,
              bottom: MediaQuery.of(sheetCtx).viewInsets.bottom + 20,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('إضافة أصل ثابت',
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: AppColors.ink)),
                  const SizedBox(height: 6),
                  Text(
                    'الأصل الجديد يُسجَّل بقيد شراء من الخزينة أو البنك أو مورد '
                    'بالآجل. الأصل الافتتاحي يُسجَّل في السجل فقط لأن قيد الأرصدة يغطيه.',
                    style: TextStyle(fontSize: 11.5, color: AppColors.text2),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: name,
                    autofocus: true,
                    decoration: const InputDecoration(
                        labelText: 'وصف الأصل (مثال: ثلاجة عرض)'),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: category,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'الفئة'),
                    items: [
                      for (final e in _categories.entries)
                        DropdownMenuItem(value: e.key, child: Text(e.value)),
                    ],
                    onChanged: (v) => setSheetState(() => category = v ?? category),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: cost,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                        labelText: 'التكلفة', suffixText: 'ج.م'),
                  ),
                  const SizedBox(height: 10),
                  InkWell(
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: sheetCtx,
                        initialDate: date,
                        firstDate: DateTime(2000),
                        lastDate: DateTime(2100),
                      );
                      if (picked != null) setSheetState(() => date = picked);
                    },
                    child: InputDecorator(
                      decoration: const InputDecoration(labelText: 'تاريخ الحيازة'),
                      child: Text(date.toIso8601String().substring(0, 10),
                          textDirection: TextDirection.ltr),
                    ),
                  ),
                  if (depreciable) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: life,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                                labelText: 'العمر (سنين)'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: salvage,
                            keyboardType: const TextInputType.numberWithOptions(
                                decimal: true),
                            decoration: const InputDecoration(
                                labelText: 'قيمة الإنقاذ', suffixText: 'ج.م'),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: opening,
                    onChanged: (v) => setSheetState(() => opening = v),
                    title: Text('أصل افتتاحي (بدون قيد شراء)',
                        style: TextStyle(fontSize: 13.5, color: AppColors.text2)),
                  ),
                  if (!opening) ...[
                    const SizedBox(height: 4),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'cash', label: Text('من الخزينة')),
                        ButtonSegment(value: 'bank', label: Text('من البنك')),
                        ButtonSegment(value: 'supplier', label: Text('من مورد (آجل)')),
                      ],
                      showSelectedIcon: false,
                      selected: {source},
                      onSelectionChanged: (s) =>
                          setSheetState(() => source = s.first),
                    ),
                    if (source == 'supplier') ...[
                      const SizedBox(height: 10),
                      DropdownButtonFormField<int>(
                        initialValue: supplierId,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'المورد'),
                        hint: const Text('اختر المورد'),
                        items: [
                          for (final s in suppliers)
                            DropdownMenuItem(
                              value: s['id'] as int,
                              child: Text(s['name'] as String? ?? '',
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ),
                        ],
                        onChanged: (v) => setSheetState(() => supplierId = v),
                      ),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          key: const Key('fixed-asset-new-supplier'),
                          onPressed: () async {
                            final newName = TextEditingController();
                            final created = await showDialog<Map<String, dynamic>>(
                              context: sheetCtx,
                              builder: (dCtx) => AlertDialog(
                                title: const Text('مورد جديد'),
                                content: TextField(
                                  controller: newName,
                                  autofocus: true,
                                  decoration: const InputDecoration(
                                      labelText: 'اسم المورد'),
                                ),
                                actions: [
                                  TextButton(
                                      onPressed: () => Navigator.of(dCtx).pop(),
                                      child: const Text('إلغاء')),
                                  FilledButton(
                                    onPressed: () async {
                                      final n = newName.text.trim();
                                      if (n.isEmpty) return;
                                      try {
                                        final row = await _api.createSupplier(
                                            companyId: AppConfig.companyId,
                                            name: n);
                                        if (dCtx.mounted) {
                                          Navigator.of(dCtx).pop(row);
                                        }
                                      } on ApiException catch (e) {
                                        _snack(e.serverMessage ??
                                            'تعذر إضافة المورد.');
                                      } on ApiNetworkException {
                                        _snack(
                                            'تعذر الاتصال بالسيرفر. حاول مرة أخرى.');
                                      }
                                    },
                                    child: const Text('إضافة'),
                                  ),
                                ],
                              ),
                            );
                            newName.dispose();
                            if (created != null && sheetCtx.mounted) {
                              setSheetState(() {
                                suppliers = [...suppliers, created];
                                supplierId = created['id'] as int?;
                              });
                            }
                          },
                          icon: const Icon(AppIcons.add, size: 16),
                          label: const Text('مورد جديد'),
                        ),
                      ),
                      const SizedBox(height: 4),
                      TextField(
                        controller: paidNow,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'المدفوع الآن (اختياري)',
                          suffixText: 'ج.م',
                          helperText: 'الباقي يتسجل على المورد في كشف حسابه',
                        ),
                      ),
                      if (_num(paidNow.text.trim()) > 0) ...[
                        const SizedBox(height: 8),
                        SegmentedButton<String>(
                          segments: const [
                            ButtonSegment(
                                value: 'cash', label: Text('الدفع من الخزينة')),
                            ButtonSegment(
                                value: 'bank', label: Text('الدفع من البنك')),
                          ],
                          showSelectedIcon: false,
                          selected: {paySource},
                          onSelectionChanged: (s) =>
                              setSheetState(() => paySource = s.first),
                        ),
                      ],
                    ],
                    if (!opening && vatRate > 0) ...[
                      const SizedBox(height: 6),
                      SwitchListTile(
                        key: const Key('fixed-asset-vat-included'),
                        contentPadding: EdgeInsets.zero,
                        value: priceIncludesVat,
                        onChanged: (v) =>
                            setSheetState(() => priceIncludesVat = v),
                        title: Text('السعر شامل ضريبة القيمة المضافة',
                            style: TextStyle(
                                fontSize: 13.5, color: AppColors.text2)),
                        subtitle: Text(
                          'ض.ق.م ${vatRate.toStringAsFixed(vatRate == vatRate.roundToDouble() ? 0 : 2)}٪ '
                          'تتسجل ضريبة مدخلات على الأصل',
                          style: TextStyle(fontSize: 11.5, color: AppColors.muted),
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 16),
                  GradientButton(
                    onPressed: saving
                        ? null
                        : () async {
                            final amount = _num(cost.text.trim());
                            if (name.text.trim().isEmpty || amount <= 0) {
                              _snack('أدخل وصف الأصل وتكلفة صحيحة');
                              return;
                            }
                            final years = int.tryParse(life.text.trim());
                            if (depreciable && (years == null || years <= 0)) {
                              _snack('حدد العمر الافتراضي بالسنين لهذا الأصل');
                              return;
                            }
                            if (!opening && source == 'supplier' &&
                                supplierId == null) {
                              _snack('اختر المورد اللي اشتريت منه الأصل');
                              return;
                            }
                            final paid = _num(paidNow.text.trim());
                            setSheetState(() => saving = true);
                            try {
                              await _api.createFixedAsset(
                                companyId: AppConfig.companyId,
                                name: name.text.trim(),
                                cost: amount,
                                category: category,
                                acquisitionDate:
                                    date.toIso8601String().substring(0, 10),
                                source: source,
                                usefulLifeYears: depreciable ? years : null,
                                salvageValue: _num(salvage.text.trim()),
                                isOpening: opening,
                                supplierId:
                                    source == 'supplier' ? supplierId : null,
                                paidNow: paid,
                                paymentSource: paySource,
                                vatRate: vatRate,
                                priceIncludesVat: priceIncludesVat,
                              );
                              if (sheetCtx.mounted) Navigator.of(sheetCtx).pop(true);
                            } on ApiException catch (e) {
                              _snack(e.serverMessage ??
                                  'تعذر تسجيل الأصل — راجع البيانات والمبلغ.');
                            } on ApiNetworkException {
                              _snack('تعذر الاتصال بالسيرفر. حاول مرة أخرى.');
                            } finally {
                              if (sheetCtx.mounted) {
                                setSheetState(() => saving = false);
                              }
                            }
                          },
                    child: saving
                        ? const SizedBox(
                            height: 18,
                            width: 18,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('حفظ الأصل'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    name.dispose();
    cost.dispose();
    life.dispose();
    salvage.dispose();
    paidNow.dispose();
    if (ok == true) {
      _load();
      HomeShell.refreshCurrent();
    }
  }

  Future<void> _depreciate(Map<String, dynamic> asset) async {
    if (asset['depreciable'] != true) {
      _snack('هذا الأصل لا يُستهلك — حدد العمر الافتراضي أو فئة أخرى.');
      return;
    }
    final remaining = _num(asset['book_value']) - _num(asset['salvage_value']);
    if (remaining <= 0) {
      _snack('الأصل مهلوك بالكامل — مفيش إهلاك إضافي.');
      return;
    }
    int months = 1;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('ترحيل إهلاك — ${asset['name']}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('الإهلاك الشهري: ${AppFmt.money(_num(asset['monthly_depreciation']))} ج.م',
                  style: TextStyle(fontSize: 13, color: AppColors.text2)),
              Text('المتبقي القابل للإهلاك: ${AppFmt.money(remaining)} ج.م',
                  style: TextStyle(fontSize: 13, color: AppColors.text2)),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                initialValue: months,
                decoration: const InputDecoration(labelText: 'عدد الشهور'),
                items: const [
                  DropdownMenuItem(value: 1, child: Text('شهر')),
                  DropdownMenuItem(value: 3, child: Text('3 شهور')),
                  DropdownMenuItem(value: 6, child: Text('6 شهور')),
                  DropdownMenuItem(value: 12, child: Text('سنة')),
                ],
                onChanged: (v) => setLocal(() => months = v ?? 1),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('إلغاء')),
            FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('ترحيل الإهلاك')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      final res = await _api.depreciateFixedAsset(
        companyId: AppConfig.companyId,
        assetId: asset['id'] as int,
        months: months,
      );
      _snack('تم ترحيل إهلاك ${AppFmt.money(_num(res['amount']))} ج.م');
      _load();
      HomeShell.refreshCurrent();
    } on ApiException catch (e) {
      _snack(e.serverMessage ?? 'تعذر ترحيل الإهلاك. حاول مرة أخرى.');
    } on ApiNetworkException {
      _snack('تعذر الاتصال بالسيرفر. حاول مرة أخرى.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final fmt = NumberFormat('#,##0.##', 'en');
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: const AppHeader(title: 'الأصول الثابتة', showBack: true),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('fixed-asset-add'),
        backgroundColor: AppColors.accentFill,
        foregroundColor: AppColors.onAccent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        onPressed: _addAsset,
        icon: const Icon(AppIcons.add),
        label: const Text('إضافة أصل'),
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
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                AppIconBadge(
                                    icon: AppIcons.company, tone: AppIconTone.sales),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text('القيمة الدفترية للأصول',
                                      style: TextStyle(
                                          fontSize: 14,
                                          color: AppColors.textSecondary)),
                                ),
                                Text(
                                    AppFmt.money(_totalCost - _totalAccum),
                                    style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w800,
                                        color: AppColors.navy)),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Divider(height: 1, color: AppColors.lineSoft),
                            const SizedBox(height: 10),
                            _summaryRow('التكلفة', _totalCost),
                            const SizedBox(height: 4),
                            _summaryRow('مجمع الإهلاك', _totalAccum),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      SectionCard(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 6),
                              child: SectionHeader('سجل الأصول'),
                            ),
                            if (_assets.isEmpty)
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 18),
                                child: Text(
                                    'لا توجد أصول مسجلة بعد — اضغط «إضافة أصل» للبدء',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                        color: AppColors.textSecondary,
                                        fontSize: 13)),
                              )
                            else
                              for (final asset in _assets)
                                _assetRow(asset, fmt),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }

  Widget _summaryRow(String label, double value) {
    return Row(
      children: [
        Expanded(
            child: Text(label,
                style: TextStyle(fontSize: 12.5, color: AppColors.text2))),
        Text(AppFmt.money(value),
            textDirection: TextDirection.ltr,
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.text)),
      ],
    );
  }

  Widget _assetRow(Map<String, dynamic> asset, NumberFormat fmt) {
    final cost = _num(asset['cost']);
    final accum = _num(asset['accumulated_depreciation']);
    final book = _num(asset['book_value']);
    final monthly = _num(asset['monthly_depreciation']);
    return InkWell(
      key: Key('fixed-asset-${asset['id']}'),
      onTap: () => _depreciate(asset),
      borderRadius: BorderRadius.circular(AppRadius.ctl),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(asset['name'] as String? ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: AppColors.navy)),
                      ),
                      if (asset['is_opening'] == true) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppColors.neutralBg,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text('افتتاحي',
                              style: TextStyle(
                                  fontSize: 10, color: AppColors.neutralFg)),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${asset['category_label']} · ${asset['acquisition_date']}',
                    style:
                        TextStyle(fontSize: 11, color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'تكلفة ${fmt.format(cost)} · إهلاك ${fmt.format(accum)}'
                    '${monthly > 0 ? ' · شهري ${fmt.format(monthly)}' : ''}',
                    style:
                        TextStyle(fontSize: 11, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(fmt.format(book),
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: AppColors.greenDark)),
                Text('القيمة الدفترية',
                    style:
                        TextStyle(fontSize: 9.5, color: AppColors.muted)),
              ],
            ),
          ],
        ),
      ),
    );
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
          Text('تعذر تحميل الأصول. تأكد من الاتصال وحاول مرة أخرى.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary)),
          const SizedBox(height: 12),
          GradientButton(onPressed: onRetry, child: const Text('إعادة المحاولة')),
        ],
      ),
    );
  }
}

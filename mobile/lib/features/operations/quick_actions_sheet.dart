import 'package:flutter/material.dart';
import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/company_features.dart';
import '../../core/expense_types.dart';
import '../../core/friendly_error.dart';
import '../../core/tax_lookups.dart';
import '../../ui/attachment_field.dart';
import '../../ui/theme.dart';
import '../customers/customer_model.dart';
import '../customers/customers_screen.dart' show AddCustomerSheet;
import '../suppliers/supplier_model.dart';
import '../../ui/widgets.dart';
import '../../ui/app_icons.dart';
import '../../ui/fancy.dart';
import '../../ui/pickers.dart';

/// Opens the right quick-entry form for a dashboard action. All eight
/// operations from the spec are wired to real backend calls now:
/// بيع، شراء، قبض من عميل، دفع لمورد، مصروف، إيداع رأس مال، سحب شخصي، تحويل.
void showQuickActionSheet(BuildContext context, {required String action, required VoidCallback onDone}) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) {
      final form = _buildFormFor(action, onDone);
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: form,
      );
    },
  );
}

Widget _buildFormFor(String action, VoidCallback onDone) {
  switch (action) {
    case 'بيع':
      return _InvoiceForm(kind: _InvoiceKind.sale, title: 'بيع', onDone: onDone);
    case 'شراء':
      return _InvoiceForm(kind: _InvoiceKind.purchase, title: 'شراء', onDone: onDone);
    case 'قبض من عميل':
      return _PartyPaymentForm(kind: _PaymentKind.fromCustomer, title: 'قبض من عميل', onDone: onDone);
    case 'دفع لمورد':
      return _PartyPaymentForm(kind: _PaymentKind.toSupplier, title: 'دفع لمورد', onDone: onDone);
    case 'مصروف':
      return _SimpleAmountForm(kind: _SimpleKind.expense, title: 'مصروف', onDone: onDone);
    case 'إيداع رأس مال':
      return _SimpleAmountForm(kind: _SimpleKind.capital, title: 'إيداع رأس مال', onDone: onDone);
    case 'سحب شخصي':
      return _SimpleAmountForm(kind: _SimpleKind.withdrawal, title: 'سحب شخصي', onDone: onDone);
    case 'تحويل بين الحسابات':
      return _TransferForm(onDone: onDone);
    default:
      return const Padding(padding: EdgeInsets.all(24), child: Text('عملية غير معروفة'));
  }
}

// ============================================================ shared bits
const _sheetPaddingBuilder = EdgeInsets.only(left: 20, right: 20, top: 20);

Widget _sheetWrapper(BuildContext context, Widget child) => Padding(
      padding: EdgeInsets.only(
        left: 20, right: 20, top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: child,
    );

// ============================================================ بيع / شراء
enum _InvoiceKind { sale, purchase }

class _InvoiceForm extends StatefulWidget {
  const _InvoiceForm({required this.kind, required this.title, required this.onDone});
  final _InvoiceKind kind;
  final String title;
  final VoidCallback onDone;

  @override
  State<_InvoiceForm> createState() => _InvoiceFormState();
}

class _InvoiceFormState extends State<_InvoiceForm> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _amountController = TextEditingController();
  bool _isCredit = false;
  String _method = 'cash';
  int? _selectedPartyId;
  bool _goesToInventory = false;
  bool _saving = false;
  List<dynamic> _parties = [];
  bool _loadingParties = false;
  // سبب فشل تحميل الطرف الآخر — يظهر بدل ما القائمة تبدو فاضية.
  String? _partiesError;

  // المرفقات: بعد نجاح الحفظ نجمع id الفاتورة ونحوّل النموذج لوضع الإرفاق.
  int? _savedDocId;
  String get _savedOwnerKind => _isSale ? 'sale' : 'purchase';

  bool get _isSale => widget.kind == _InvoiceKind.sale;

  Future<void> _loadPartiesIfNeeded({bool force = false}) async {
    if (!_isCredit) return;
    if (!force && _parties.isNotEmpty) return;
    setState(() {
      _loadingParties = true;
      _partiesError = null;
    });
    try {
      final list = _isSale
          ? await _api.getCustomers(AppConfig.companyId)
          : await _api.getSuppliers(AppConfig.companyId);
      if (!mounted) return;
      setState(() => _parties = list);
    } catch (e) {
      // الخطأ لا يفضّي القائمة المحمّلة قبل كده ولا يُخفى: يظهر سببه.
      if (!mounted) return;
      setState(() => _partiesError = loadErrorMessage(e, _isSale ? 'العملاء' : 'الموردين'));
    } finally {
      if (mounted) setState(() => _loadingParties = false);
    }
  }

  Future<void> _save() async {
    final amount = double.tryParse(_amountController.text.trim());
    if (amount == null || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('من فضلك أدخل مبلغًا صحيحًا')));
      return;
    }
    if (_isCredit && _selectedPartyId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_isSale ? 'اختر العميل للبيع الآجل' : 'اختر المورد للشراء الآجل')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      Map<String, dynamic> res;
      if (_isSale) {
        res = await _api.postSale(
          companyId: AppConfig.companyId, amount: amount, isCredit: _isCredit,
          method: _method, customerId: _isCredit ? _selectedPartyId : null,
        );
      } else {
        res = await _api.postPurchase(
          companyId: AppConfig.companyId, amount: amount, isCredit: _isCredit,
          method: _method, supplierId: _isCredit ? _selectedPartyId : null,
          // مفيش رصيد أصناف يتحرك والمخزون متوقف (البند 20-5).
          goesToInventory:
              _goesToInventory && !CompanyFeatures.instance.stockHidden,
        );
      }
      final savedId = res['invoice_id'] as int?;
      if (mounted && savedId != null) {
        setState(() { _savedDocId = savedId; _saving = false; });
        return; // يبقى النموذج مفتوحًا في وضع الإرفاق
      }
      if (mounted) {
        Navigator.of(context).pop();
        widget.onDone();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تعذر حفظ العملية. حاول مرة أخرى.')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // وضع ما بعد الحفظ: إرفاق صورة/مستند على الفاتورة المحفوظة.
    if (_savedDocId != null) {
      return _sheetWrapper(
        context,
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${widget.title} — تم الحفظ ✓',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.greenDark)),
            const SizedBox(height: 12),
            AttachmentField(ownerKind: _savedOwnerKind, ownerId: _savedDocId!),
            const SizedBox(height: 12),
            GradientButton(
              onPressed: () {
                Navigator.of(context).pop();
                widget.onDone();
              },
              child: const Text('تم'),
            ),
          ],
        ),
      );
    }
    return _sheetWrapper(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.title, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.navy)),
          const SizedBox(height: 16),
          TextField(
            controller: _amountController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            autofocus: true,
            decoration: const InputDecoration(labelText: 'المبلغ', suffixText: 'ج.م', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 16),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('نقدي')),
              ButtonSegment(value: true, label: Text('آجل')),
            ],
            selected: {_isCredit},
            onSelectionChanged: (s) {
              setState(() => _isCredit = s.first);
              _loadPartiesIfNeeded();
            },
          ),
          if (_isCredit) ...[
            const SizedBox(height: 12),
            if (_loadingParties)
              const Center(child: Padding(padding: EdgeInsets.all(8), child: AppLoader()))
            else if (_partiesError != null)
              Row(
                children: [
                  Expanded(
                    child: Text(_partiesError!,
                        style: TextStyle(color: AppColors.danger, fontSize: 12.5)),
                  ),
                  TextButton(
                    onPressed: () => _loadPartiesIfNeeded(force: true),
                    child: const Text('إعادة المحاولة'),
                  ),
                ],
              )
            else if (_parties.isEmpty)
              Text(_isSale ? 'لا يوجد عملاء بعد — أضف عميلًا أولًا من شاشة العملاء' : 'لا يوجد موردون بعد — أضف موردًا أولًا من شاشة الموردين',
                  style: const TextStyle(color: Colors.redAccent))
            else
              PartyPickerField(
                value: _selectedPartyId,
                hint: _isSale ? 'اختر العميل' : 'اختر المورد',
                sheetTitle: _isSale ? 'العميل' : 'المورد',
                prefixIcon: _isSale ? AppIcons.user : AppIcons.store,
                options: PartyPickerField.optionsFrom(_parties),
                onChanged: (v) => setState(() => _selectedPartyId = v),
              ),
          ],
          if (!_isSale && !CompanyFeatures.instance.stockHidden) ...[
            const SizedBox(height: 12),
            CheckboxListTile(
              key: const Key('quick-goes-to-inventory'),
              value: _goesToInventory,
              onChanged: (v) => setState(() => _goesToInventory = v ?? false),
              title: const Text('بضاعة تُضاف إلى رصيد الأصناف'),
              subtitle: const Text('اتركها فارغة إذا كان الشراء مصروفًا تشغيليًا وليس بضاعة للبيع'),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
            ),
          ],
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'cash', label: Text('خزينة')),
              ButtonSegment(value: 'bank', label: Text('بنك')),
            ],
            selected: {_method},
            onSelectionChanged: (s) => setState(() => _method = s.first),
          ),
          const SizedBox(height: 20),
          GradientButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('حفظ'),
          ),
        ],
      ),
    );
  }
}

// ============================================================ قبض / دفع
enum _PaymentKind { fromCustomer, toSupplier }

class _PartyPaymentForm extends StatefulWidget {
  const _PartyPaymentForm({required this.kind, required this.title, required this.onDone});
  final _PaymentKind kind;
  final String title;
  final VoidCallback onDone;

  @override
  State<_PartyPaymentForm> createState() => _PartyPaymentFormState();
}

class _PartyPaymentFormState extends State<_PartyPaymentForm> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _amountController = TextEditingController();
  final _rateController = TextEditingController();
  // الصافي قبل ض.ق.م — الأساس اللي الخصم والإضافة بيتحسب عليه (مش شامل الضريبة).
  final _baseController = TextEditingController();
  String _method = 'cash';
  int? _selectedPartyId;
  bool _saving = false;
  List<dynamic> _parties = [];
  bool _loadingParties = true;
  // سبب فشل التحميل — يظهر مع «إعادة المحاولة» بدل قائمة فاضية مضللة.
  String? _partiesError;

  // الخصم والإضافة (البند 5): النوع هو اللي بيحدد النسبة، والنسبة قابلة
  // للتعديل (بسبب). ولو فلاج الاستثناءات شغال، الكارت بيتشال خالص.
  String? _withholdingKind;
  bool _whtAllowed = true;
  String _whtBlocked = '';
  List<dynamic> _whtNatures = const [];
  List<dynamic> _whtDeductionTypes = const [];
  int? _whtNatureCode;
  int? _whtDeductionTypeCode;
  static const _whRates = {'supply': 1.0, 'service': 3.0, 'consult': 5.0};

  // المرفقات: بعد نجاح الحفظ نجمع id الدفعة ونحوّل النموذج لوضع الإرفاق.
  int? _savedPaymentId;

  bool get _isCustomer => widget.kind == _PaymentKind.fromCustomer;

  @override
  void initState() {
    super.initState();
    _loadParties();
    _loadTaxLookups();
  }

  @override
  void dispose() {
    _amountController.dispose();
    _rateController.dispose();
    _baseController.dispose();
    super.dispose();
  }

  /// نسب الخصم وأكواد نموذج 41 من السيرفر (مش مكتوبة في الشاشة)، وهل
  /// الخصم مسموح أصلًا للشركة (البند 5).
  Future<void> _loadTaxLookups() async {
    try {
      final lookups = await _api.getTaxLookups(AppConfig.companyId);
      if (!mounted) return;
      setState(() {
        // الاستثناءات (الدفعات/نموذج 8) بتوقف الخصم على المبيعات فقط؛
        // سداد الموردين بيفضل بيخصم عادي.
        final allowedKey = _isCustomer
            ? 'withholding_allowed_sales'
            : 'withholding_allowed_purchases';
        final allowed = lookups[allowedKey];
        _whtAllowed = allowed is bool
            ? allowed
            : lookups['withholding_allowed'] != false;
        final reasonKey = _isCustomer
            ? 'withholding_blocked_reason'
            : 'withholding_blocked_reason_purchases';
        _whtBlocked = lookups[reasonKey] as String? ?? '';
        _whtNatures = lookups['wht_natures'] as List<dynamic>? ?? const [];
        _whtDeductionTypes =
            lookups['wht_deduction_types'] as List<dynamic>? ?? const [];
      });
    } catch (_) {
      // فشل القائمة مش بيمنع الحفظ — الخصم يفضل اختياري والسربر يتحقق.
    }
  }

  /// الصافي قبل ض.ق.م: المبلغ المكتوب في خانة الأساس، وإلا المبلغ المحصَّل.
  double get _withholdingBase {
    final base = double.tryParse(_baseController.text.trim());
    if (base != null && base > 0) return base;
    return double.tryParse(_amountController.text.trim()) ?? 0;
  }

  double get _withholding {
    if (_withholdingKind == null) return 0;
    final base = _withholdingBase;
    final rate = double.tryParse(_rateController.text.trim()) ??
        (_whRates[_withholdingKind] ?? 0);
    return double.parse((base * rate / 100).toStringAsFixed(2));
  }

  /// «إضافة عميل» من سند القبض — نفس نافذة شاشة العملاء (البند 3).
  Future<void> _addCustomer() async {
    final before = _parties.map((p) => (p as Map<String, dynamic>)['id']).toSet();
    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => const AddCustomerSheet(),
    );
    if (created != true || !mounted) return;
    await _loadParties();
    if (!mounted) return;
    final added =
        _parties.cast<Map<String, dynamic>>().where((p) => !before.contains(p['id']));
    if (added.isNotEmpty) setState(() => _selectedPartyId = added.last['id'] as int);
  }

  Future<void> _loadParties() async {
    if (mounted) {
      setState(() {
        _loadingParties = true;
        _partiesError = null;
      });
    }
    try {
      final list = _isCustomer
          ? await _api.getCustomers(AppConfig.companyId)
          : await _api.getSuppliers(AppConfig.companyId);
      if (mounted) setState(() => _parties = list);
    } catch (e) {
      if (!mounted) return;
      setState(() => _partiesError =
          loadErrorMessage(e, _isCustomer ? 'العملاء' : 'الموردين'));
    } finally {
      if (mounted) setState(() => _loadingParties = false);
    }
  }

  Future<void> _save() async {
    final amount = double.tryParse(_amountController.text.trim());
    if (amount == null || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('من فضلك أدخل مبلغًا صحيحًا')));
      return;
    }
    if (_selectedPartyId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_isCustomer ? 'اختر العميل' : 'اختر المورد')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      Map<String, dynamic> res;
      if (_isCustomer) {
        res = await _api.postCustomerPayment(
          companyId: AppConfig.companyId, amount: amount, customerId: _selectedPartyId!,
          method: _method,
          withholdingKind: _withholdingKind,
          withholdingRate: _withholdingKind == null
              ? null
              : double.tryParse(_rateController.text.trim()),
          withholdingBase: _withholdingKind == null ? null : _withholdingBase,
        );
      } else {
        res = await _api.postSupplierPayment(
          companyId: AppConfig.companyId, amount: amount, supplierId: _selectedPartyId!,
          method: _method,
          withholdingKind: _withholdingKind,
          withholdingRate: _withholdingKind == null
              ? null
              : double.tryParse(_rateController.text.trim()),
          withholdingBase: _withholdingKind == null ? null : _withholdingBase,
          whtNatureCode: _withholdingKind == null ? null : _whtNatureCode,
          whtDeductionTypeCode: _withholdingKind == null ? null : _whtDeductionTypeCode,
        );
      }
      final savedId = res['payment_id'] as int?;
      if (mounted && savedId != null) {
        setState(() { _savedPaymentId = savedId; _saving = false; });
        return; // يبقى النموذج مفتوحًا في وضع الإرفاق
      }
      if (mounted) {
        Navigator.of(context).pop();
        widget.onDone();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تعذر حفظ العملية. حاول مرة أخرى.')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // وضع ما بعد الحفظ: إرفاق صورة/مستند على سند القبض/الدفع.
    if (_savedPaymentId != null) {
      return _sheetWrapper(
        context,
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${widget.title} — تم الحفظ ✓',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.greenDark)),
            const SizedBox(height: 12),
            AttachmentField(ownerKind: 'payment', ownerId: _savedPaymentId!),
            const SizedBox(height: 12),
            GradientButton(
              onPressed: () {
                Navigator.of(context).pop();
                widget.onDone();
              },
              child: const Text('تم'),
            ),
          ],
        ),
      );
    }
    return _sheetWrapper(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.title, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.navy)),
          const SizedBox(height: 16),
          if (_loadingParties)
            const Center(child: Padding(padding: EdgeInsets.all(8), child: AppLoader()))
          else if (_partiesError != null)
            Row(
              children: [
                Expanded(
                  child: Text(_partiesError!,
                      style: TextStyle(color: AppColors.danger, fontSize: 12.5)),
                ),
                TextButton(
                  onPressed: _loadParties,
                  child: const Text('إعادة المحاولة'),
                ),
              ],
            )
          else if (_parties.isEmpty)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                    _isCustomer
                        ? 'لا يوجد عملاء بعد — أضف عميلًا أولًا'
                        : 'لا يوجد موردون بعد — أضف موردًا أولًا من شاشة الموردين',
                    style: const TextStyle(color: Colors.redAccent)),
                if (_isCustomer)
                  TextButton.icon(
                    onPressed: _addCustomer,
                    icon: const Icon(AppIcons.userAdd, size: 20),
                    label: const Text('مفيش عملاء، أضف عميل جديد'),
                  ),
              ],
            )
          else
            Row(
              children: [
                Expanded(
                  child: PartyPickerField(
                    value: _selectedPartyId,
                    hint: _isCustomer ? 'اختر العميل' : 'اختر المورد',
                    sheetTitle: _isCustomer ? 'العميل' : 'المورد',
                    prefixIcon: _isCustomer ? AppIcons.user : AppIcons.store,
                    options: PartyPickerField.optionsFrom(_parties),
                    onChanged: (v) => setState(() => _selectedPartyId = v),
                  ),
                ),
                if (_isCustomer)
                  IconButton(
                    onPressed: _addCustomer,
                    tooltip: 'عميل جديد',
                    icon: Icon(AppIcons.userAdd,
                        color: AppColors.primary),
                  ),
              ],
            ),
          const SizedBox(height: 12),
          TextField(
            controller: _amountController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
                labelText: 'المبلغ', suffixText: 'ج.م', border: OutlineInputBorder()),
          ),
          // الخصم والإضافة (البند 5): بيتحسب هنا وقت التحصيل/السداد، مش وقت
          // الفاتورة. الكارت بيتشال خالص لو الاستثناءات شغالة.
          if (_whtAllowed) ...[
            const SizedBox(height: 12),
            AppDropdown<String>(
              value: _withholdingKind,
              label: 'خصم وإضافة (اختياري)',
              helperText: 'بيتحسب وقت التحصيل/السداد على الصافي قبل ض.ق.م',
              prefixIcon: AppIcons.bank,
              hint: 'مطفأة',
              items: const [
                DropdownMenuItem(value: 'supply', child: Text('توريدات 1%')),
                DropdownMenuItem(value: 'service', child: Text('خدمات 3%')),
                DropdownMenuItem(value: 'consult', child: Text('استشارات 5%')),
              ],
              onChanged: (v) => setState(() {
                _withholdingKind = v;
                _rateController.text =
                    v == null ? '' : AppFmt.num(_whRates[v] ?? 0);
                // الأساس الافتراضي = المبلغ المحصَّل؛ عدّله للصافي قبل ض.ق.م
                // لو المبلغ شامل الضريبة.
                if (v != null && _baseController.text.trim().isEmpty) {
                  _baseController.text = _amountController.text.trim();
                }
              }),
            ),
            if (_withholdingKind != null) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _baseController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'الصافي قبل ض.ق.م (أساس الخصم)',
                  helperText: 'الخصم بيتحسب على الصافي ده مش على المبلغ شامل الضريبة',
                  suffixText: 'ج.م',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _rateController,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                          labelText: 'النسبة %', suffixText: '%'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'المحصوم: ${AppFmt.money(_withholding)} ج.م',
                      style: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
              if (!_isCustomer) ...[
                const SizedBox(height: 12),
                AppDropdown<int>(
                  value: _whtNatureCode,
                  label: 'طبيعة المعاملة (نموذج 41) *',
                  hint: 'اختر',
                  items: [
                    for (final n in _whtNatures)
                      DropdownMenuItem(
                          value: (n as Map<String, dynamic>)['code'] as int,
                          child: Text(taxLookupLabel(n))),
                  ],
                  onChanged: (v) => setState(() => _whtNatureCode = v),
                ),
                const SizedBox(height: 12),
                AppDropdown<int>(
                  value: _whtDeductionTypeCode,
                  label: 'نوع الخصم (نموذج 41) *',
                  hint: 'اختر',
                  items: [
                    for (final t in _whtDeductionTypes)
                      DropdownMenuItem(
                          value: (t as Map<String, dynamic>)['code'] as int,
                          child: Text(taxLookupLabel(t))),
                  ],
                  onChanged: (v) => setState(() => _whtDeductionTypeCode = v),
                ),
              ],
            ],
          ] else if (_whtBlocked.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              '$_whtBlocked — الخصم والإضافة موقوف، والسند يتسجل بدون خصم.',
              style: TextStyle(fontSize: 12, color: AppColors.amber),
            ),
          ],
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'cash', label: Text('خزينة')),
              ButtonSegment(value: 'bank', label: Text('بنك')),
            ],
            selected: {_method},
            onSelectionChanged: (s) => setState(() => _method = s.first),
          ),
          const SizedBox(height: 20),
          GradientButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('حفظ'),
          ),
        ],
      ),
    );
  }
}

// ============================================================ مصروف / رأس مال / سحب
enum _SimpleKind { expense, capital, withdrawal }

class _SimpleAmountForm extends StatefulWidget {
  const _SimpleAmountForm({required this.kind, required this.title, required this.onDone});
  final _SimpleKind kind;
  final String title;
  final VoidCallback onDone;

  @override
  State<_SimpleAmountForm> createState() => _SimpleAmountFormState();
}

class _SimpleAmountFormState extends State<_SimpleAmountForm> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _amountController = TextEditingController();
  String _method = 'cash';
  bool _saving = false;

  // قائمة أنواع المصروفات (نفس شاشة المصروفات) + «مصروف مخصص» باسم حر
  // يكتبه المستخدم — السيرفر ينشئ حسابًا دائمًا به.
  String _expenseType = defaultExpenseCode;
  final _customNameController = TextEditingController();

  bool get _isExpense => widget.kind == _SimpleKind.expense;
  bool get _isCustomExpense =>
      _isExpense && _expenseType == customExpenseCode;

  @override
  void dispose() {
    _amountController.dispose();
    _customNameController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final amount = double.tryParse(_amountController.text.trim());
    if (amount == null || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('من فضلك أدخل مبلغًا صحيحًا')));
      return;
    }
    if (_isCustomExpense && _customNameController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('اكتب اسم المصروف المخصص')));
      return;
    }
    setState(() => _saving = true);
    try {
      switch (widget.kind) {
        case _SimpleKind.expense:
          await _api.postExpense(
            companyId: AppConfig.companyId,
            amount: amount,
            method: _method,
            // الجاهز يُرحَّل على حسابه المعروف؛ والمخصص ينشئ حسابًا باسمه الحر.
            expenseAccountCode: _isCustomExpense ? null : _expenseType,
            customLabel: _isCustomExpense ? _customNameController.text.trim() : null,
          );
          break;
        case _SimpleKind.capital:
          await _api.postCapital(companyId: AppConfig.companyId, amount: amount, method: _method);
          break;
        case _SimpleKind.withdrawal:
          await _api.postOwnerWithdrawal(companyId: AppConfig.companyId, amount: amount, method: _method);
          break;
      }
      if (mounted) {
        Navigator.of(context).pop();
        widget.onDone();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تعذر حفظ العملية. حاول مرة أخرى.')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _sheetWrapper(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.title, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.navy)),
          const SizedBox(height: 16),
          TextField(
            controller: _amountController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            autofocus: true,
            decoration: const InputDecoration(labelText: 'المبلغ', suffixText: 'ج.م', border: OutlineInputBorder()),
          ),
          if (_isExpense) ...[
            const SizedBox(height: 12),
            // قائمة أنواع المصروف: كهرباء ومياه، إيجار… أو اسم مكتوب باليد.
            AppDropdown<String>(
              value: _expenseType,
              label: 'نوع المصروف',
              prefixIcon: AppIcons.category,
              items: [
                for (final type in expenseTypes)
                  DropdownMenuItem(value: type.code, child: Text(type.name)),
                const DropdownMenuItem(
                    value: customExpenseCode,
                    child: Text('مصروف مخصص (اكتب الاسم)')),
              ],
              onChanged: (v) =>
                  setState(() => _expenseType = v ?? defaultExpenseCode),
            ),
            if (_isCustomExpense) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _customNameController,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'اسم المصروف *',
                  hintText: 'مثال: اشتراكات إنترنت، شحن طلبات، ضيافة…',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ],
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'cash', label: Text('خزينة')),
              ButtonSegment(value: 'bank', label: Text('بنك')),
            ],
            selected: {_method},
            onSelectionChanged: (s) => setState(() => _method = s.first),
          ),
          const SizedBox(height: 20),
          GradientButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('حفظ'),
          ),
        ],
      ),
    );
  }
}

// ============================================================ تحويل بين الحسابات
class _TransferForm extends StatefulWidget {
  const _TransferForm({required this.onDone});
  final VoidCallback onDone;

  @override
  State<_TransferForm> createState() => _TransferFormState();
}

class _TransferFormState extends State<_TransferForm> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _amountController = TextEditingController();
  String _fromCode = '1100'; // الخزينة
  String _toCode = '1200'; // البنك
  bool _saving = false;

  static const _accounts = {'1100': 'الخزينة', '1200': 'البنك'};

  Future<void> _save() async {
    final amount = double.tryParse(_amountController.text.trim());
    if (amount == null || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('من فضلك أدخل مبلغًا صحيحًا')));
      return;
    }
    if (_fromCode == _toCode) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('اختر حسابين مختلفين')));
      return;
    }
    if (!_accounts.containsKey(_fromCode) || !_accounts.containsKey(_toCode)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('التحويل مسموح بين الخزينة والبنك فقط — الأصل الثابت والمصروف لا يصلحان كوجهة.')));
      return;
    }
    setState(() => _saving = true);
    try {
      await _api.postTransfer(companyId: AppConfig.companyId, amount: amount, fromCode: _fromCode, toCode: _toCode);
      if (mounted) {
        Navigator.of(context).pop();
        widget.onDone();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تعذر حفظ العملية. حاول مرة أخرى.')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _sheetWrapper(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('تحويل بين الحسابات', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.navy)),
          const SizedBox(height: 16),
          AppDropdown<String>(
            value: _fromCode,
            label: 'من',
            items: _accounts.entries
                .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                .toList(),
            onChanged: (v) => setState(() => _fromCode = v ?? _fromCode),
          ),
          const SizedBox(height: 12),
          AppDropdown<String>(
            value: _toCode,
            label: 'إلى',
            items: _accounts.entries
                .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                .toList(),
            onChanged: (v) => setState(() => _toCode = v ?? _toCode),
          ),
          const SizedBox(height: 8),
          Text(
            'التحويل مسموح بين الخزينة والبنك فقط. الأصل الثابت أو المصروف لا يصلح كوجهة.',
            style: TextStyle(fontSize: 11.5, height: 1.5, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _amountController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'المبلغ', suffixText: 'ج.م', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 20),
          GradientButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('حفظ'),
          ),
        ],
      ),
    );
  }
}

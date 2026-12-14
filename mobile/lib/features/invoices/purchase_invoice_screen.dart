import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/api_client.dart';
import '../../core/tax_lookups.dart';
import '../../core/app_config.dart';
import '../../core/friendly_error.dart';
import '../../core/session.dart';
import '../../core/unsaved_changes.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/pickers.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../reports/export_service.dart';
import '../suppliers/suppliers_screen.dart';
import 'cancel_invoice_sheet.dart';
import '../../ui/app_icons.dart';
import '../inventory/barcode_scan_screen.dart';

/// فاتورة مشتريات — نفس تصميم فاتورة المبيعات (نظام موحد) مع المورد بدل
/// العميل، والأسعار شرائية (تدخل المخزون بالمتوسط المرجح تلقائيًا).
///
/// ضريبة الخصم (قانون 91 لسنة 2005): 1% توريدات / 3% خدمات / 5% استشارات —
/// نخصمها من المورد عند السداد ونُسلّمه «شهادة خصم» PDF بعد الحفظ.
class PurchaseInvoiceScreen extends StatefulWidget {
  const PurchaseInvoiceScreen({super.key});

  @override
  State<PurchaseInvoiceScreen> createState() => _PurchaseInvoiceScreenState();
}

class _Item {
  int? productId; // null = صنف جديد مكتوب يدويًا (يُضاف للأصناف عند الحفظ)
  String name = '';
  String description = '';
  double quantity = 1;
  double unitCost = 0;
  double discount = 0;   // خصم البند — يُطرح من (كمية × سعر الوحدة)
  final TextEditingController nameController = TextEditingController();
  final FocusNode nameFocus = FocusNode();
  final TextEditingController costController = TextEditingController();
  final TextEditingController descController = TextEditingController();

  void dispose() {
    nameController.dispose();
    nameFocus.dispose();
    costController.dispose();
    descController.dispose();
  }

  /// التكلفة الفعلية بعد خصم خصم البند — هذا ما يُرسل للسيرفر لأنه يتحقق
  /// أن مجموع البنود يساوي إجمالي الفاتورة (نفس نهج شاشة البيع).
  double get effectiveCost {
    if (quantity <= 0) return unitCost;
    final net = (quantity * unitCost - discount).clamp(0, double.infinity);
    return double.parse((net / quantity).toStringAsFixed(2));
  }

  double get lineTotal {
    if (quantity <= 0) return 0;
    return double.parse((quantity * effectiveCost).toStringAsFixed(2));
  }
}

class _PurchaseInvoiceScreenState extends State<PurchaseInvoiceScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _dateController = TextEditingController();
  // رقم فاتورة المورد الأصلية (اختياري) — يُحفظ مع الفاتورة.
  final _supplierInvoiceController = TextEditingController();
  DateTime _date = DateTime.now();
  List<dynamic> _suppliers = const [];
  // حالة تحميل الموردين: «مفيش موردين» تظهر فقط بعد نجاح الطلب بقائمة فاضية.
  bool _suppliersLoading = false;
  bool _suppliersLoaded = false;
  String? _suppliersError;
  List<dynamic> _products = const [];
  int? _supplierId;
  bool _isCredit = false;
  // null = «آجل» مختارة: طريقة الدفع ملغية (مش نقدي ولا بنك).
  String? _method = 'cash';
  // الدفع بالبنك: شيك وللا تحويل + رقم المرجع (رقم الشيك/التحويل).
  String? _bankKind;
  String _bankRef = '';
  double _vatRate = 0;
  bool _vatRegistered = true;
  // «تطبيق ضريبة القيمة المضافة؟» (البند 1) — الافتراضي من إعدادات الشركة.
  // لما تتقفل: الضريبة = صفر، مفيش سطر VAT_INPUT، والفاتورة مش هتدخل
  // إقرار مشتريات ض.ق.م.
  bool _applyVat = true;
  // بيانات الإقرار الضريبي (مستندات المشتريات + نموذج 41).
  int _taxDocType = 1;
  int _statementType = 1;
  int? _whtNatureCode;
  int? _whtDeductionTypeCode;
  // أكواد نموذج 41 من السيرفر — نفس مصدر سند الصرف، بدل أرقام 1..20 و1..6
  // كانت بتتعرض لوحدها من غير أي اسم.
  List<dynamic> _whtNatures = const [];
  List<dynamic> _whtDeductionTypes = const [];
  final List<_Item> _items = [_Item()];
  // البند 18: باركود خارج الأصناف المحمّلة يُسأل عنه السيرفر مرة واحدة.
  Timer? _barcodeTimer;
  final Set<String> _lookedUpBarcodes = {};
  static final RegExp _barcodePattern = RegExp(r'^[A-Za-z0-9\-]{4,50}$');
  double _paid = 0;
  bool _saving = false;
  // ضريبة الخصم (قانون 91/2005): null = مطفأة، وإلا 'supply'|'service'|'consult'
  String? _withholdingKind;
  bool _withholdingEnabled = false;
  static const _whLabels = {'supply': 'توريدات 1%', 'service': 'خدمات 3%', 'consult': 'استشارات 5%'};
  static const _whRates = {'supply': 1.0, 'service': 3.0, 'consult': 5.0};

  /// بصمة بيانات النموذج — نفس منطق فاتورة المبيعات (البند 20-1).
  String _formSignature() => [
        _supplierId,
        _paid,
        _isCredit,
        _method,
        for (final i in _items)
          '${i.nameController.text}|${i.quantity}|${i.unitCost}|${i.discount}',
      ].join('~');

  String _cleanSignature = '';
  bool get _hasUnsavedData => _formSignature() != _cleanSignature;

  @override
  void initState() {
    super.initState();
    _dateController.text = DateFormat('yyyy/MM/dd').format(_date);
    _cleanSignature = _formSignature();
    UnsavedChanges.instance.register(this, () => _hasUnsavedData);
    _load();
  }

  @override
  void dispose() {
    UnsavedChanges.instance.unregister(this);
    _barcodeTimer?.cancel();
    _dateController.dispose();
    _supplierInvoiceController.dispose();
    for (final i in _items) {
      i.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    // كل طلب لوحده: فشل الأصناف أو الإعدادات ما لازمش يمنع قائمة الموردين من
    // الظهور. وفشل الموردين نفسه لا يُخفى — سبب عربي واضح + «إعادة المحاولة».
    await _refreshSuppliers();
    List<dynamic>? products;
    Map<String, dynamic>? settings;
    try {
      products = await _api.getProducts(AppConfig.companyId);
    } catch (_) {}
    try {
      settings = await _api.getSettings(AppConfig.companyId);
    } catch (_) {}
    List<dynamic> natures = const [];
    List<dynamic> deductionTypes = const [];
    try {
      final lookups = await _api.getTaxLookups(AppConfig.companyId);
      natures = lookups['wht_natures'] as List<dynamic>? ?? const [];
      deductionTypes =
          lookups['wht_deduction_types'] as List<dynamic>? ?? const [];
    } catch (_) {
      // فشل دليل المصلحة مش بيمنع الفاتورة — الحقول تفضل زي ما هي.
    }
    if (!mounted) return;
    setState(() {
      _whtNatures = natures;
      _whtDeductionTypes = deductionTypes;
      if (products != null) _products = products;
      if (settings != null) {
        _vatRegistered = settings['vat_registered'] == true;
        _vatRate = settings['vat_enabled'] == true && settings['vat_registered'] == true
            ? double.parse(settings['vat_rate'] as String)
            : 0.0;
        // سداد المورد: الخصم شغال عادي حتى مع نظام الدفعات/نموذج 8.
        _withholdingEnabled = settings['withholding_enabled'] == true &&
            settings['withholding_allowed_purchases'] != false;
        // VAT behavior driven by company setting only (vat_registered).
        _applyVat = settings['vat_registered'] == true && settings['vat_enabled'] == true;
      }
    });
  }

  /// المورد المختار من نوع «بدون فاتورة»؟ مشترياته مصروف غير مؤيد بمستندات:
  /// لا ض.ق.م ولا بيانات إقرار ولا دخول في أي إقرار ضريبي.
  bool get _isNoInvoiceSupplier {
    if (_supplierId == null) return false;
    for (final s in _suppliers) {
      if ((s as Map<String, dynamic>)['id'] == _supplierId) {
        return (s['supplier_kind'] as String?) == 'no_invoice';
      }
    }
    return false;
  }

  /// توحيد الاسم للمقارنة: المسافات والألف/الياء/التاء المربوطة/التطويل —
  /// عشان «أحمد» و«احمد» و«احمد ة» يتحسبوا نفس الصنف وممنوع التكرار.
  static String _norm(String s) {
    var v = s.trim().replaceAll('\u0640', '');
    v = v.replaceAll(RegExp(r'\s+'), ' ');
    v = v.replaceAll(RegExp('[أإآٱ]'), 'ا').replaceAll('ى', 'ي').replaceAll('ة', 'ه');
    return v.toLowerCase();
  }

  List<String> get _productNames =>
      _products.map((p) => (p as Map<String, dynamic>)['name'] as String).toList();

  /// الصنف الموجود المطابق للاسم المكتوب (بعد التوحيد) أو للباركود — أو
  /// null لو جديد. البند 18: كتابة الباركود/مسحه تختار الصنف على طول.
  Map<String, dynamic>? _findProduct(String text) {
    final key = _norm(text);
    if (key.isEmpty) return null;
    for (final p in _products) {
      final m = p as Map<String, dynamic>;
      final barcode = (m['barcode'] as String? ?? '').trim().toLowerCase();
      if (_norm(m['name'] as String? ?? '') == key ||
          (barcode.isNotEmpty && barcode == key)) {
        return m;
      }
    }
    return null;
  }

  /// باركود مش موجود في الأصناف المحمّلة → نسأل السيرفر بعد توقف الكتابة
  /// (`/products/by-barcode`) قبل ما نعتبره صنفًا جديدًا.
  /// البند 18-B: زر الكاميرا في بند الفاتورة.
  Future<void> _scanForItem(_Item item) async {
    final codes = await Navigator.of(context).push<List<String>>(
      MaterialPageRoute(builder: (_) => const BarcodeScanScreen()),
    );
    if (!mounted || codes == null || codes.isEmpty) return;
    final code = codes.first;
    _bindProduct(item, code);
    item.nameController.text = code;
    item.nameController.selection =
        TextSelection.collapsed(offset: code.length);
    _maybeFetchBarcode(item, code);
    setState(() {});
  }

  void _maybeFetchBarcode(_Item item, String text) {
    final code = text.trim();
    if (!_barcodePattern.hasMatch(code)) return;
    if (_findProduct(code) != null) return;
    if (_lookedUpBarcodes.contains(code)) return;
    _barcodeTimer?.cancel();
    _barcodeTimer = Timer(const Duration(milliseconds: 400), () async {
      if (!mounted || item.nameController.text.trim() != code) return;
      _lookedUpBarcodes.add(code);
      try {
        final product =
            await _api.getProductByBarcode(AppConfig.companyId, code);
        if (!mounted || item.nameController.text.trim() != code) return;
        if (!_products.any(
            (p) => (p as Map<String, dynamic>)['id'] == product['id'])) {
          setState(() => _products = [..._products, product]);
        }
        _bindProduct(item, product['name'] as String, forcePrice: true);
        item.nameController.text = item.name;
        item.nameController.selection =
            TextSelection.collapsed(offset: item.name.length);
      } on ApiException {
        // 404: مش موجود فعلًا — يفضل صنفًا جديدًا كتبه المستخدم.
      } catch (_) {
        // مشكلة شبكة: نسمح بمحاولة تانية لو الكود اتكتب من جديد.
        _lookedUpBarcodes.remove(code);
      }
    });
  }

  /// اقتراحات البند: الاسم أو الباركود يحتوي المكتوب (بحث سريع بالباركود).
  List<String> _productOptions(String input) {
    final q = _norm(input);
    return _products
        .where((p) {
          final m = p as Map<String, dynamic>;
          final name = _norm(m['name'] as String? ?? '');
          final barcode = (m['barcode'] as String? ?? '').toLowerCase();
          return q.isEmpty || name.contains(q) || barcode.contains(q);
        })
        .map((p) => (p as Map<String, dynamic>)['name'] as String)
        .take(12)
        .toList();
  }

  /// اسم البند المكتوب يدويًا: مطابق لصنف موجود → يتستخدم من غير تكرار،
  /// وغير موجود → يفضل جديد ويُضاف لدليل الأصناف عند الحفظ.
  void _bindProduct(_Item item, String text, {bool forcePrice = false}) {
    final match = _findProduct(text);
    setState(() {
      if (match != null) {
        item.productId = match['id'] as int;
        item.name = match['name'] as String;
        final price = double.tryParse(match['purchase_price'] as String) ?? 0;
        if (forcePrice || item.unitCost == 0) {
          item.unitCost = price;
          item.costController.text = price == 0 ? '' : AppFmt.num(price);
        }
      } else {
        item.productId = null;
        item.name = text.trim();
      }
    });
  }

  /// إعادة تحميل الموردين — عشان المورد الجديد يظهر فورًا، وسبب أي فشل
  /// (انقطاع/401/5xx) يظهر تحت الحقل بدل ما القائمة تبدو فاضية.
  Future<void> _refreshSuppliers() async {
    if (mounted) {
      setState(() {
        _suppliersLoading = true;
        _suppliersError = null;
      });
    }
    try {
      final list = await _api.getSuppliers(AppConfig.companyId);
      if (!mounted) return;
      setState(() {
        _suppliers = list;
        _suppliersLoaded = true;
        _suppliersLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        // القائمة القديمة (الكاش) تبقى كما هي — الخطأ ما يفضّيهاش.
        _suppliersError = loadErrorMessage(e, 'الموردين');
        _suppliersLoading = false;
      });
      if (e is ApiException && e.statusCode == 401) {
        AppSession.instance.logout();
      }
    }
  }

  Future<void> _addSupplier() async {
    final before = _suppliers.map((s) => (s as Map<String, dynamic>)['id']).toSet();
    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => const AddSupplierSheet(),
    );
    if (created != true || !mounted) return;
    await _refreshSuppliers();
    if (!mounted) return;
    final added = _suppliers.cast<Map<String, dynamic>>().where((s) => !before.contains(s['id']));
    if (added.isNotEmpty) setState(() => _supplierId = added.last['id'] as int);
  }

  double get _subtotal => double.parse(_items.fold<double>(0, (s, i) => s + i.lineTotal).toStringAsFixed(2));
  double get _vat =>
      (_isNoInvoiceSupplier || !_applyVat) ? 0 : _subtotal * _vatRate / 100;
  double get _withholding =>
      _withholdingKind == null ? 0 : _subtotal * (_whRates[_withholdingKind] ?? 0) / 100;
  double get _total => _subtotal + _vat;
  double get _remaining => (_total - _paid).clamp(0, double.infinity);

  /// سبب الرفض كما قاله السيرفر (رسالة عربية) بدل «تعذر حفظ الفاتورة» المبهمة.
  String _serverMessage(ApiException e) {
    try {
      final body = jsonDecode(e.body);
      if (body is Map && body['detail'] is String) {
        final detail = (body['detail'] as String).trim();
        if (detail.isNotEmpty) return detail;
      }
    } catch (_) {}
    if (e.statusCode == 401) return 'انتهت الجلسة — سجّل الدخول من جديد';
    if (e.statusCode == 403) return 'ليس لديك صلاحية تسجيل الفواتير';
    if (e.statusCode == 400) return 'تحقق من بيانات الفاتورة — تأكد من البنود والإجمالي';
    return 'تعذر حفظ الفاتورة (كود ${e.statusCode})';
  }

  /// الدفع بالبنك: نسأل شيك وللا تحويل ثم نكتب رقم الشيك/التحويل كمرجع.
  Future<void> _pickBankDetails() async {
    final ref = TextEditingController(text: _bankRef);
    var kind = _bankKind ?? 'transfer';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: AppColors.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text('الدفع بالبنك',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.navy)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('طريقة السداد',
                  style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _SegmentChip(
                        label: 'شيك',
                        selected: kind == 'cheque',
                        onTap: () => setLocal(() => kind = 'cheque')),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _SegmentChip(
                        label: 'تحويل',
                        selected: kind == 'transfer',
                        onTap: () => setLocal(() => kind = 'transfer')),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ref,
                autofocus: true,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: kind == 'cheque' ? 'رقم الشيك' : 'رقم التحويل',
                  hintText: kind == 'cheque' ? 'مثال: 123456' : 'مثال: TRX-4471',
                ),
                onChanged: (_) => setLocal(() {}),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('إلغاء')),
            TextButton(
              onPressed: ref.text.trim().isEmpty
                  ? null
                  : () => Navigator.of(ctx).pop(true),
              child: const Text('تأكيد'),
            ),
          ],
        ),
      ),
    );
    final typedRef = ref.text.trim();
    ref.dispose();
    if (ok != true || !mounted) return;
    setState(() {
      _bankKind = kind;
      _bankRef = typedRef;
      _method = 'bank';
    });
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() {
      _date = picked;
      _dateController.text = DateFormat('yyyy/MM/dd').format(picked);
    });
  }

  Future<void> _save() async {
    final total = _total;
    if (total <= 0) {
      _toast('أضف بندًا واحدًا على الأقل بقيمة أكبر من صفر');
      return;
    }
    if (_isCredit && _supplierId == null) {
      _toast('الفاتورة الآجلة تحتاج اختيار مورد');
      return;
    }
          // كل بند لازم يبقى له اسم صنف مكتوب (وصف الشراء اختياري).
    for (final i in _items) {
      final typed = i.nameController.text.trim();
      if (i.lineTotal > 0 &&
          i.productId == null &&
          typed.isEmpty &&
          i.description.trim().isEmpty) {
        _toast('اكتب اسم الصنف في كل بند');
        return;
      }
      // الاسم المكتوب مطابق لصنف موجود → نستخدمه من غير ما يتضاف تاني.
      if (i.productId == null && typed.isNotEmpty) {
        final existing = _findProduct(typed);
        if (existing != null) {
          i.productId = existing['id'] as int;
          i.name = existing['name'] as String;
        } else {
          i.name = typed;
        }
      }
    }
    // السماح ببنود مكررة — لو نفس الصنف ظهر مرتين، ندمج الكميات تلقائيًا.
    final mergedItems = <_Item>[];
    final seenIds = <int>{};
    for (final i in _items) {
      if (i.lineTotal <= 0) continue;
      if (i.productId != null && seenIds.contains(i.productId!)) {
        // الصنف دا موجود تاني — نزود كميته للبند الأول.
        final existing = mergedItems.where((item) => item.productId == i.productId).first;
        existing.quantity = existing.quantity + i.quantity;
        existing.descController.text = '${existing.description} + ${i.description}';
        continue;
      }
      if (i.productId == null && i.name.trim().isEmpty) continue;
      mergedItems.add(i);
      if (i.productId != null) seenIds.add(i.productId!);
    }
    setState(() => _saving = true);
    try {
      // الأصناف الجديدة (المكتوبة يدويًا وغير الموجودة) تُضاف لدليل الأصناف
      // مرة واحدة قبل ترحيل الفاتورة — مورد «بدون فاتورة» بدون أصناف.
      if (!_isNoInvoiceSupplier) {
        final created =
            mergedItems.where((i) => i.lineTotal > 0 && i.productId == null && i.name.trim().isNotEmpty).toList();
        for (final i in created) {
          final res = await _api.createProduct(
            AppConfig.companyId,
            name: i.name.trim(),
            purchasePrice: i.effectiveCost,
            sellingPrice: 0,
          );
          final createdId = res['id'] as int?;
          if (createdId == null) {
            // الطلب اتخزن في طابور الرفع (السيرفر نائم/الاتصال وقع) — بدون
            // رقم صنف ما ينفعش نرحّل الفاتورة، فنطلب إعادة المحاولة.
            _toast('تعذر إضافة الصنف الجديد — تحقق من الاتصال وحاول مرة أخرى');
            return;
          }
          i.productId = createdId;
          _products = [
            ..._products,
            {
              'id': res['id'],
              'name': i.name.trim(),
              'sku': null,
              'barcode': null,
              'unit': 'قطعة',
              'description': null,
              'purchase_price': i.effectiveCost.toString(),
              'selling_price': '0',
              'current_stock': '0',
              'minimum_stock': '0',
            },
          ];
        }
        if (created.isNotEmpty && mounted) setState(() {});
      }
      // بنود بأصناف محددة → مبلغ الفاتورة = مجموع البنود، والمخزون يستلم
      // تلقائيًا (سعر الشراء/الكمية). بدون بنود → شراء مباشر للمصروف/المخزون.
      final items = mergedItems
          .where((i) =>
              i.lineTotal > 0 &&
              (i.productId != null ||
                  i.description.trim().isNotEmpty ||
                  i.name.trim().isNotEmpty))
          .map((i) => {
                'product_id': i.productId,
                'quantity': i.quantity,
                // التكلفة بعد خصم البند — الخصم مطبَّق بالفعل في السعر.
                'unit_price': i.effectiveCost,
                // بند بدون صنف (بدون فاتورة) → الاسم المكتوب هو البيان.
                if (i.description.trim().isNotEmpty || i.name.trim().isNotEmpty)
                  'description': i.description.trim().isNotEmpty
                      ? i.description.trim()
                      : i.name.trim(),
                'commodity_type_code': '3',
                'statement_type': _isNoInvoiceSupplier ? 1 : _statementType,
                'tax_rate': (_isNoInvoiceSupplier || !_applyVat) ? 0 : _vatRate,
              })
          .toList();
      final res = await _api.postPurchase(
        companyId: AppConfig.companyId,
        amount: double.parse(_subtotal.toStringAsFixed(2)),
        isCredit: _isCredit,
        method: _method ?? 'cash',
        reference: _method == 'bank' && _bankRef.isNotEmpty ? _bankRef : null,
        supplierId: _supplierId,
        vatAmount: double.parse(_vat.toStringAsFixed(2)),
        goesToInventory: items.isNotEmpty && !_isNoInvoiceSupplier,
        items: items.isEmpty ? null : items,
        withholdingKind: _withholdingKind,
        withholdingRate: _withholdingKind == null ? null : _whRates[_withholdingKind!],
        supplierInvoiceNo: _supplierInvoiceController.text.trim().isEmpty
            ? null
            : _supplierInvoiceController.text.trim(),
        taxDocType: _taxDocType,
        statementType: _statementType,
        whtNatureCode: _whtNatureCode,
        whtDeductionTypeCode: _whtDeductionTypeCode,
      );
      final num = res['invoice_number'];
      final invoiceId = res['invoice_id'] as int?;
      if (!mounted) return;
      Navigator.of(context).maybePop();
      _toast(num == null ? 'تم الحفظ وسيُرفع تلقائيًا عند عودة الاتصال' : 'تم حفظ الفاتورة رقم $num');
      _cleanSignature = _formSignature();
      // نخصمنا الضريبة من المورد → شارك «شهادة الخصم» فورًا بعد الحفظ.
      if (invoiceId != null && _withholdingKind != null && _withholding > 0) {
        await _shareWithholdingCertificate(invoiceId);
      }
    } on ApiException catch (e) {
      _toast(_serverMessage(e));
    } catch (_) {
      _toast('تعذر حفظ الفاتورة. تأكد من الاتصال وحاول مرة أخرى.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _noInvoiceNotice() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.amberTint,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: AppColors.amber),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(AppIcons.info, color: AppColors.amber, size: 20),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'مشتريات بدون فاتورة: بتتسجل مصروف غير مؤيد ومش هتدخل أي '
              'إقرار ضريبي. اكتب البيان والمبلغ وطريقة الدفع.',
              style: TextStyle(fontSize: 12.5, color: AppColors.amber, height: 1.5),
            ),
          ),
        ],
      ),
    );
  }

  /// بيانات الإقرار الضريبي: سطر مطوي بملخص، وبيانات نموذج 41 جواه.
  /// «نوع المستند» و«نوع البيان» و«طبيعة المعاملة» و«نوع الخصم» بقوا كلهم
  /// من نفس مصدر سند الصرف (دليل المصلحة من السيرفر) بدل أرقام 1..20
  /// و1..6 كانت بتتعرض لوحدها.
  Widget _taxDeclarationCard() {
    const docTypes = <int, String>{
      1: 'فاتورة',
      2: 'إشعار إضافة',
      3: 'إشعار خصم',
      4: 'إذن إفراج',
    };
    const statementTypes = <int, String>{1: 'محلي', 2: 'مستورد', 5: 'تسويات'};
    final summary = [
      docTypes[_taxDocType] ?? '',
      statementTypes[_statementType] ?? '',
      if (!_applyVat) 'بدون ض.ق.م',
    ].where((part) => part.isNotEmpty).join(' • ');
    return SectionCard(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: ExpansionTile(
        key: const Key('invoice-tax-declaration'),
        initiallyExpanded: false,
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 10),
        childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
        leading: Icon(AppIcons.document, size: 20, color: AppColors.primary),
        // سهم من نفس طقم أيقونات البرنامج بدل سهم Material الافتراضي.
        trailing: Icon(AppIcons.chevronDown, size: 20, color: AppColors.muted),
        title: Text('بيانات الإقرار الضريبي',
            style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: AppColors.text)),
        subtitle: Text(summary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: AppColors.muted)),
        children: [
          if (!_applyVat) ...[
            Text(
              '«تطبيق ض.ق.م» مطفأ: الفاتورة مش هتدخل إقرار مشتريات ض.ق.م — '
              'البيانات هنا للقراءة بس.',
              style: TextStyle(fontSize: 11.5, color: AppColors.amber),
            ),
            const SizedBox(height: 10),
          ],
          Row(
            children: [
              Expanded(
                child: AppDropdown<int>(
                  value: _taxDocType,
                  label: 'نوع المستند',
                  compact: true,
                  items: [
                    for (final entry in docTypes.entries)
                      DropdownMenuItem(value: entry.key, child: Text(entry.value)),
                  ],
                  onChanged: (v) => setState(() => _taxDocType = v ?? 1),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: AppDropdown<int>(
                  value: _statementType,
                  label: 'نوع البيان',
                  compact: true,
                  items: [
                    for (final entry in statementTypes.entries)
                      DropdownMenuItem(value: entry.key, child: Text(entry.value)),
                  ],
                  onChanged: (v) => setState(() => _statementType = v ?? 1),
                ),
              ),
            ],
          ),
          if (_withholdingKind != null) ...[
            const SizedBox(height: 10),
            Text('بيانات نموذج 41',
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.muted)),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: AppDropdown<int>(
                    value: _whtNatureCode,
                    label: 'طبيعة المعاملة',
                    hint: 'اختر',
                    compact: true,
                    items: [
                      for (final nature in _whtNatures)
                        DropdownMenuItem(
                            value: (nature as Map<String, dynamic>)['code'] as int,
                            child: Text(taxLookupLabel(nature),
                                maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) => setState(() => _whtNatureCode = v),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: AppDropdown<int>(
                    value: _whtDeductionTypeCode,
                    label: 'نوع الخصم',
                    hint: 'اختر',
                    compact: true,
                    items: [
                      for (final type in _whtDeductionTypes)
                        DropdownMenuItem(
                            value: (type as Map<String, dynamic>)['code'] as int,
                            child: Text(taxLookupLabel(type),
                                maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) =>
                        setState(() => _whtDeductionTypeCode = v),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  /// تنزيل «شهادة خصم وفق قانون 91 لسنة 2005» ومشاركتها مع المورد.
  Future<void> _shareWithholdingCertificate(int invoiceId) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
      final file = await api.downloadWithholdingNotice(invoiceId, docType: 'purchase');
      final ok = await shareFile(context, file.bytes, file.fileName);
      if (!ok) {
        messenger.showSnackBar(const SnackBar(content: Text('تعذر مشاركة شهادة الخصم.')));
      }
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(
          content: Text(e.statusCode == 403
              ? 'شهادة الخصم متاحة لصاحب الشركة/المحاسب فقط'
              : 'تعذر تجهيز شهادة الخصم.')));
    } catch (_) {
      messenger.showSnackBar(
          const SnackBar(content: Text('تعذر تجهيز شهادة الخصم. تأكد من الاتصال.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppHeader(title: 'فاتورة مشتريات', showBack: true, actions: [
        IconButton(
          tooltip: 'إلغاء فاتورة',
          icon: Icon(AppIcons.cancel, color: AppColors.danger),
          onPressed: () => showCancelInvoiceSheet(context, isSale: false),
        ),
      ]),
      body: ListView(
        padding: PageContainer.allOf(context, width: PageWidth.form),
        children: [
          Row(
            children: [
              Expanded(
                child: _LabeledField(
                  label: 'رقم الفاتورة',
                  child: Container(
                    height: 48,
                    alignment: AlignmentDirectional.centerStart,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      color: AppColors.greyTint,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Text('تلقائي', style: TextStyle(fontSize: 14, color: AppColors.textSecondary)),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _LabeledField(
                  label: 'التاريخ',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: _pickDate,
                    child: Container(
                      height: 48,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Row(
                        children: [
                          Icon(AppIcons.calendar, size: 20, color: AppColors.primary),
                          const SizedBox(width: 8),
                          Text(_dateController.text,
                              style: TextStyle(
                                  fontSize: 14, color: AppColors.text)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _LabeledField(
            label: 'المورد',
            child: Row(
              children: [
                Expanded(
                  // قائمة منسدلة للموردين القليلين، وبحث في ورقة لما يزيدوا
                  // عن 10.
                  child: PartyPickerField(
                    value: _supplierId,
                    hint: 'اختر المورد',
                    sheetTitle: 'المورد',
                    prefixIcon: AppIcons.store,
                    options: [
                      // مورد «بدون فاتورة» بيظهر موسوم، لأن مشترياته مصروف
                      // غير مؤيد ومش بتدخل أي إقرار ضريبي.
                      for (final supplier in _suppliers)
                        if (supplier is Map)
                          (
                            (supplier['id'] as num).toInt(),
                            (supplier['supplier_kind'] as String?) == 'no_invoice'
                                ? '${supplier['name']} · بدون فاتورة'
                                : (supplier['name'] as String? ?? ''),
                          ),
                    ],
                    onChanged: (v) => setState(() => _supplierId = v),
                  ),
                ),
                IconButton(
                  onPressed: _addSupplier,
                  tooltip: 'مورد جديد',
                  icon: Icon(AppIcons.addSquare, color: AppColors.primary),
                ),
              ],
            ),
          ),
          if (_suppliersLoading && _suppliers.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (_suppliersError != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(_suppliersError!,
                        style: TextStyle(fontSize: 12, color: AppColors.danger)),
                  ),
                  TextButton(
                    onPressed: _suppliersLoading ? null : _refreshSuppliers,
                    child: const Text('إعادة المحاولة'),
                  ),
                ],
              ),
            ),
          // «مفيش موردين» فقط بعد نجاح الطلب بقائمة فاضية — مش عند فشل التحميل.
          if (_suppliersError == null && _suppliersLoaded && _suppliers.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: TextButton.icon(
                onPressed: _addSupplier,
                icon: const Icon(AppIcons.add, size: 20),
                label: const Text('مفيش موردين، أضف مورد جديد'),
              ),
            ),
          const SizedBox(height: 12),
          // رقم فاتورة المورد الأصلية — يُستخدم لمطابقة كشف حساب المورد.
          _LabeledField(
            label: 'رقم فاتورة المورد (اختياري)',
            child: TextField(
              controller: _supplierInvoiceController,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                hintText: 'الرقم المطبوع على فاتورة المورد — مثال: SUP-1042',
                prefixIcon: Icon(AppIcons.ticket, size: 20),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _LabeledField(
                  label: 'نوع الشراء',
                  child: Row(
                    children: [
                      Expanded(
                        // «آجل» تلغي نقدي/بنك — والرجوع لنقدي يرجع النقدي.
                        child: _SegmentChip(
                            label: 'نقدي',
                            selected: !_isCredit,
                            onTap: () => setState(() {
                              _isCredit = false;
                              _method ??= 'cash';
                            })),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _SegmentChip(
                            label: 'آجل',
                            selected: _isCredit,
                            onTap: () => setState(() {
                              _isCredit = true;
                              _method = null;
                            })),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _LabeledField(
                  label: 'طريقة الدفع',
                  child: _isCredit
                      ? const _PaymentClearedHint()
                      : Row(
                          children: [
                            Expanded(
                              child: _SegmentChip(
                                  label: 'نقدي',
                                  selected: _method == 'cash',
                                  onTap: () => setState(() => _method = 'cash')),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _SegmentChip(
                                  label: 'بنك',
                                  selected: _method == 'bank',
                                  onTap: _pickBankDetails),
                            ),
                          ],
                        ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('البنود',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.navy)),
                    GradientButton.icon(
                      onPressed: () => setState(() => _items.add(_Item())),
                      icon: const Icon(AppIcons.add, size: 20),
                      label: const Text('إضافة صنف', style: TextStyle(fontSize: 12.5)),
                      compact: true,
                      height: 38,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (var i = 0; i < _items.length; i++) _itemRow(_items[i], i),
                const SizedBox(height: 4),
                Text(
                  'اكتب اسم الصنف: لو موجود في الأصناف بيتطابق تلقائيًا وبيتاخد من غير تكرار، '
                  'ولو جديد بيتضاف للأصناف عند الحفظ. '
                  'لو ظهرت نفس الصنف مرتين في الفاتورة، يتم دمج الكميات تلقائيًا.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (_isNoInvoiceSupplier) _noInvoiceNotice() else _taxDeclarationCard(),
          const SizedBox(height: 14),
          SectionCard(
            child: Column(
              children: [
                SummaryRow(label: 'الإجمالي الفرعي', value: AppFmt.money(_subtotal)),
                SummaryRow(label: 'خصم البنود', value: AppFmt.money(_items.fold<double>(0, (s, i) => s + i.discount))),
                if (!_isNoInvoiceSupplier && _vatRegistered) ...[
                  SummaryRow(label: 'ضريبة القيمة المضافة (${AppFmt.num(_vatRate)}%)', value: AppFmt.money(_vat)),
                ],
                if (_withholdingEnabled)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Icon(AppIcons.bank, size: 20, color: AppColors.primary),
                            const SizedBox(width: 8),
                            // النص يتمدد والقائمة عرضها ثابت — بدون كده
                            // الصف بيفيض على عرض 390.
                            Expanded(
                              child: Text('ضريبة الخصم (قانون 91 لسنة 2005)',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.navy)),
                            ),
                            const SizedBox(width: 6),
                            SizedBox(
                              width: 112,
                              child: AppDropdown<String>(
                                value: _withholdingKind,
                                hint: 'مطفأة',
                                inline: true,
                                items: const [
                                  DropdownMenuItem(value: 'supply', child: Text('توريدات 1%')),
                                  DropdownMenuItem(value: 'service', child: Text('خدمات 3%')),
                                  DropdownMenuItem(value: 'consult', child: Text('استشارات 5%')),
                                ],
                                onChanged: (v) =>
                                    setState(() => _withholdingKind = v),
                              ),
                            ),
                          ],
                        ),
                        if (_withholdingKind != null)
                          SummaryRow(
                            label: 'نخصمها من المورد (${_whLabels[_withholdingKind]})',
                            value: '- ${AppFmt.money(_withholding)}',
                          ),
                      ],
                    ),
                  ),
                if (_method == 'bank' && _bankRef.isNotEmpty)
                  SummaryRow(
                      label: _bankKind == 'cheque' ? 'رقم الشيك' : 'رقم التحويل',
                      value: _bankRef),
                const Divider(height: 16),
                SummaryRow(label: 'الإجمالي الكلي', value: AppFmt.money(_total), emphasized: true),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _LabeledField(
                        label: 'المدفوع',
                        child: TextField(
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          onChanged: (v) => setState(() => _paid = double.tryParse(v) ?? 0),
                          decoration: const InputDecoration(suffixText: 'ج.م', isDense: true),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _LabeledField(
                        label: 'المتبقي',
                        child: Container(
                          height: 48,
                          alignment: AlignmentDirectional.centerStart,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          decoration: BoxDecoration(
                            color: _remaining > 0 ? AppColors.greenTint : AppColors.greyTint,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: Text(AppFmt.money(_remaining),
                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.navy)),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _toast('جارٍ تجهيز مشاركة الفاتورة…'),
                  icon: const Icon(AppIcons.share, size: 20),
                  label: const Text('مشاركة', style: TextStyle(fontSize: 13.5)),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _toast('الطباعة متاحة بعد حفظ الفاتورة من التقارير'),
                  icon: const Icon(AppIcons.print, size: 20),
                  label: const Text('طباعة', style: TextStyle(fontSize: 13.5)),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: GradientButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(AppIcons.save, size: 20),
                  label: const Text('حفظ', style: TextStyle(fontSize: 14)),
                  height: 48,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _itemRow(_Item item, int index) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 36,
                child: IconButton(
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  icon: Icon(AppIcons.delete, color: AppColors.red, size: 20),
                  onPressed: _items.length > 1
                      ? () => setState(() {
                            _items.removeAt(index).dispose();
                          })
                      : null,
                ),
              ),
              Expanded(flex: 4, child: _nameField(item)),
              const SizedBox(width: 6),
              Expanded(
                flex: 2,
                child: _numField(item.quantity, (v) => item.quantity = v),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 3,
                child: _priceField(
                  item.costController,
                  (v) => item.unitCost = v,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 3,
                child: Text(AppFmt.num(item.lineTotal),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.navy)),
              ),
            ],
          ),
          // وصف البند (اختياري) + خصم البند.
          Padding(
            padding: const EdgeInsets.only(top: 6, right: 36),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: item.descController,
                    style: const TextStyle(fontSize: 12.5),
                    decoration: InputDecoration(
                      isDense: true,
                      // الوصف اختياري دائمًا — اسم الصنف وحده يكفي.
                      hintText: 'وصف إضافي (اختياري) — مثال: تصميم شعار',
                      hintStyle: TextStyle(
                          fontSize: 11.5, color: AppColors.textSecondary),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onChanged: (v) => item.description = v,
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 96,
                  child: TextField(
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12.5),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'خصم',
                      hintStyle: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onChanged: (v) => setState(() => item.discount = double.tryParse(v) ?? 0),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// اسم الصنف يدويًا مع اقتراحات من الأصناف الموجودة — المطابق يتاخد
  /// من غير تكرار، والجديد يتضاف للأصناف عند الحفظ.
  Widget _nameField(_Item item) {
    return RawAutocomplete<String>(
      textEditingController: item.nameController,
      focusNode: item.nameFocus,
      optionsBuilder: (value) => _productOptions(value.text),
      onSelected: (v) => _bindProduct(item, v, forcePrice: true),
      fieldViewBuilder: (context, controller, focusNode, onSubmitted) {
        return TextField(
          key: const Key('invoice-item-name'),
          controller: controller,
          focusNode: focusNode,
          textInputAction: TextInputAction.next,
          style: const TextStyle(fontSize: 12.5),
          decoration: InputDecoration(
            isDense: true,
            suffixIcon: IconButton(
              key: const Key('invoice-scan'),
              tooltip: 'مسح الباركود',
              onPressed: () => _scanForItem(item),
              icon: const Icon(AppIcons.scan, size: 20),
            ),
            hintText: 'اكتب اسم الصنف أو امسح الباركود…',
            hintStyle: TextStyle(fontSize: 12),
            contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          ),
          onChanged: (v) {
            _bindProduct(item, v);
            _maybeFetchBarcode(item, v);
          },
        );
      },
      optionsViewBuilder: (context, onSelected, options) {
        return Align(
          alignment: AlignmentDirectional.topStart,
          child: Material(
            elevation: 3,
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240, maxWidth: 360),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                itemCount: options.length,
                itemBuilder: (context, index) {
                  final option = options.elementAt(index);
                  return ListTile(
                    dense: true,
                    title: Text(option, style: const TextStyle(fontSize: 12.5)),
                    onTap: () => onSelected(option),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  /// سعر الوحدة بكونترولر مستقل — عشان التعبئة التلقائية من الصنف تظهر.
  Widget _priceField(TextEditingController controller, ValueChanged<double> onChanged) {
    return TextField(
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 13),
      decoration: const InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8)),
      onChanged: (v) => setState(() => onChanged(double.tryParse(v) ?? 0)),
    );
  }

  Widget _numField(double initial, ValueChanged<double> onChanged) {
    return TextFormField(
      initialValue: initial == 0 ? '' : AppFmt.num(initial),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 13),
      decoration: const InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8)),
      onChanged: (v) => setState(() => onChanged(double.tryParse(v) ?? 0)),
    );
  }
}

class _LabeledField extends StatelessWidget {
  const _LabeledField({required this.label, required this.child});
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
        const SizedBox(height: 6),
        child,
      ],
    );
  }
}

/// «آجل» مختارة → طريقة الدفع ملغية: النقدي والبنك مالهمش معنى هنا.
class _PaymentClearedHint extends StatelessWidget {
  const _PaymentClearedHint();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.greyTint,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Text(
        'آجل — بدون طريقة دفع',
        style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
      ),
    );
  }
}

class _SegmentChip extends StatelessWidget {
  const _SegmentChip({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? AppColors.accentFill : AppColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: selected ? AppColors.accentFill : AppColors.border),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: selected ? AppColors.onAccent : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

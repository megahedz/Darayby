import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/company_features.dart';
import '../../core/friendly_error.dart';
import '../../core/session.dart';
import '../../core/unsaved_changes.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/pickers.dart';
import '../../ui/widgets.dart';
import '../customers/customers_screen.dart';
import '../home/home_shell.dart';
import '../reports/export_service.dart';
import 'cancel_invoice_sheet.dart';
import '../../ui/app_icons.dart';
import '../inventory/barcode_scan_screen.dart';

/// فاتورة مبيعات — نفس بنية المرجع: رقم الفاتورة والتاريخ، العميل،
/// نقدي/آجل، طريقة الدفع، جدول البنود (الصنف/الكمية/السعر/الإجمالي مع حذف)،
/// إجمالي فرعي + خصم + ضريبة + ضريبة الخصم = الإجمالي، المدفوع والمتبقي،
/// ثم أزرار حفظ/مشاركة/طباعة.
///
/// ضريبة الخصم وفق قانون 91 لسنة 2005 (اختيارية لكل فاتورة): 1% توريدات /
/// 3% خدمات / 5% استشارات — العميل يخصمها عند السداد، وبعد الحفظ يمكن
/// مشاركة «إشعار الخصم» PDF.
///
/// الخصم يظهر كسطر في الفاتورة (ورقمها في الإجماليات) ويُطرح من البنود قبل
/// حفظها — السيرفر يرفض أي فاتورة لا يساوي مجموع بنودها إجماليها.
class SalesInvoiceScreen extends StatefulWidget {
  const SalesInvoiceScreen({super.key});

  @override
  State<SalesInvoiceScreen> createState() => _SalesInvoiceScreenState();
}

class _InvoiceItem {
  int? productId; // null = صنف جديد مكتوب يدويًا (يُضاف للأصناف عند الحفظ)
  String name = '';
  String description = '';
  double quantity = 1;
  double unitPrice = 0;
  double discount = 0;
  double currentStock = 0; // رصيد الصنف المتاح (يُحدَّث من الأصناف)
  String unit = 'قطعة';
  final TextEditingController nameController = TextEditingController();
  final FocusNode nameFocus = FocusNode();
  final TextEditingController priceController = TextEditingController();
  final TextEditingController descController = TextEditingController();

  void dispose() {
    nameController.dispose();
    nameFocus.dispose();
    priceController.dispose();
    descController.dispose();
  }

  /// السعر الفعلي بعد خصم الخصم من البند — هذا ما يُرسل للسيرفر لأنه
  /// يتحقق أن إجمالي البنود (كمية × سعر) يساوي إجمالي الفاتورة.
  double get effectivePrice {
    if (quantity <= 0) return unitPrice;
    final net = (quantity * unitPrice - discount).clamp(0, double.infinity);
    return double.parse((net / quantity).toStringAsFixed(2));
  }

  double get lineTotal {
    if (quantity <= 0) return 0;
    return double.parse((quantity * effectivePrice).toStringAsFixed(2));
  }
}

class _SalesInvoiceScreenState extends State<SalesInvoiceScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _dateController = TextEditingController();
  DateTime _date = DateTime.now();
  String _invoiceNumber = '…';
  List<dynamic> _customers = const [];
  // حالة تحميل العملاء: «مفيش عملاء» تظهر فقط بعد نجاح الطلب بقائمة فاضية.
  bool _customersLoading = false;
  bool _customersLoaded = false;
  String? _customersError;
  List<dynamic> _products = const [];
  int? _customerId;
  bool _isCredit = false;
  // null = «آجل» مختارة: طريقة الدفع ملغية (مش نقدي ولا بنك).
  String? _method = 'cash';
  // الدفع بالبنك: شيك وللا تحويل + رقم المرجع (رقم الشيك/التحويل).
  String? _bankKind;
  String _bankRef = '';
  double _vatRate = 0;
  // بيانات الإقرار الضريبي (مستندات المبيعات) — تُغذّي تصدير Excel فقط.
  int _taxDocType = 1;
  int _taxType = 1;
  int _scheduleType = 0;
  int _statementType = 3;
  final List<_InvoiceItem> _items = [_InvoiceItem()];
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

  /// بصمة بيانات النموذج: مقارنتها بالبصمة الأخيرة (بعد التحميل أو الحفظ)
  /// بتقول إذا فيه تعديلات لسه متسجلتش — البند 20-1.
  String _formSignature() => [
        _customerId,
        _paid,
        _isCredit,
        _method,
        for (final i in _items)
          '${i.nameController.text}|${i.quantity}|${i.unitPrice}|${i.discount}',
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
    for (final i in _items) {
      i.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    // كل طلب لوحده: فشل الأصناف أو الإعدادات ما لازمش يمنع قائمة العملاء من
    // الظهور. وفشل العملاء نفسه لا يُخفى — سبب عربي واضح + «إعادة المحاولة».
    await _refreshCustomers();
    List<dynamic>? products;
    Map<String, dynamic>? settings;
    try {
      products = await _api.getProducts(AppConfig.companyId);
    } catch (_) {}
    try {
      settings = await _api.getSettings(AppConfig.companyId);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      if (products != null) _products = products;
      if (settings != null) {
        _vatRate = settings['vat_enabled'] == true && settings['vat_registered'] == true
            ? double.parse(settings['vat_rate'] as String)
            : 0.0;
        // التحصيل من العميل: الاستثناءات (الدفعات/نموذج 8) بتوقفه.
        _withholdingEnabled = settings['withholding_enabled'] == true &&
            settings['withholding_allowed_sales'] != false;
      }
      _invoiceNumber = 'تلقائي';
    });
  }

  /// تحميل العملاء (مرة أولى أو إعادة محاولة) — سبب أي فشل (انقطاع/401/5xx)
  /// يظهر تحت الحقل بدل ما القائمة تبدو فاضية كأنها «مفيش عملاء».
  Future<void> _refreshCustomers() async {
    if (mounted) {
      setState(() {
        _customersLoading = true;
        _customersError = null;
      });
    }
    try {
      final list = await _api.getCustomers(AppConfig.companyId);
      if (!mounted) return;
      setState(() {
        _customers = list;
        _customersLoaded = true;
        _customersLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        // القائمة القديمة (الكاش) تبقى كما هي — الخطأ ما يفضّيهاش.
        _customersError = loadErrorMessage(e, 'العملاء');
        _customersLoading = false;
      });
      if (e is ApiException && e.statusCode == 401) {
        AppSession.instance.logout();
      }
    }
  }

  /// «إضافة عميل» من داخل الفاتورة — بنفس سلوك «إضافة مورد» في فاتورة
  /// الشراء: نافذة واحدة، تحديث القائمة بعد الإنشاء، واختيار العميل الجديد
  /// تلقائيًا (البند 3).
  Future<void> _addCustomer() async {
    final before = _customers.map((c) => (c as Map<String, dynamic>)['id']).toSet();
    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => const AddCustomerSheet(),
    );
    if (created != true || !mounted) return;
    await _refreshCustomers();
    if (!mounted) return;
    final added =
        _customers.cast<Map<String, dynamic>>().where((c) => !before.contains(c['id']));
    if (added.isNotEmpty) setState(() => _customerId = added.last['id'] as int);
  }

  /// توحيد الاسم للمقارنة: المسافات والألف/الياء/التاء المربوطة/التطويل —
  /// عشان «أحمد» و«احمد» يتحسبوا نفس الصنف وممنوع التكرار.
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
  /// البند 18-B: زر الكاميرا في بند الفاتورة — أول كود ممسوح يملا خانة
  /// الصنف ويشغّل البحث المحلي ثم طلب السيرفر.
  Future<void> _scanForItem(_InvoiceItem item) async {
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

  void _maybeFetchBarcode(_InvoiceItem item, String text) {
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
  void _bindProduct(_InvoiceItem item, String text, {bool forcePrice = false}) {
    final match = _findProduct(text);
    setState(() {
      if (match != null) {
        item.productId = match['id'] as int;
        item.name = match['name'] as String;
        final price = double.tryParse(match['selling_price'] as String) ?? 0;
        if (forcePrice || item.unitPrice == 0) {
          item.unitPrice = price;
          item.priceController.text = price == 0 ? '' : AppFmt.num(price);
        }
        item.currentStock = double.tryParse(match['current_stock'] as String? ?? '0') ?? 0;
        item.unit = match['unit'] as String? ?? 'قطعة';
      } else {
        item.productId = null;
        item.name = text.trim();
        item.currentStock = 0;
        item.unit = 'قطعة';
      }
    });
  }

  double get _subtotal {
    // مجموع البنود بالسعر الفعلي — نفس الحساب الذي يعيد السيرفر على البنود.
    return double.parse(_items.fold<double>(0, (s, i) => s + i.lineTotal).toStringAsFixed(2));
  }

  double get _vat => _subtotal * _vatRate / 100;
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
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(colorScheme: ColorScheme.fromSeed(seedColor: AppColors.primary)),
        child: child!,
      ),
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
    if (_isCredit && _customerId == null) {
      _toast('الفاتورة الآجلة تحتاج اختيار عميل');
      return;
    }
          // كل بند لازم يبقى له اسم صنف مكتوب (الوصف اختياري).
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
    final mergedItems = <_InvoiceItem>[];
    final seenIds = <int>{};
    for (final i in _items) {
      if (i.lineTotal <= 0) continue;
      if (i.productId != null && seenIds.contains(i.productId!)) {
        final existing = mergedItems.where((item) => item.productId == i.productId).first;
        existing.quantity = existing.quantity + i.quantity;
        existing.description = '${existing.description} + ${i.description}';
        continue;
      }
      if (i.productId == null && i.name.trim().isEmpty) continue;
      mergedItems.add(i);
      if (i.productId != null) seenIds.add(i.productId!);
    }
    // التحقق من كميات الأصناف (بعد الدمج) مقابل الرصيد المتاح — يتخطاه
    // لما المخزون متوقف، لأن مفيش أرصدة أصلًا تتحقق (البند 20-5).
    for (final i in mergedItems) {
      if (!CompanyFeatures.instance.stockHidden &&
          i.lineTotal > 0 && i.productId != null && i.currentStock > 0 &&
          i.quantity > i.currentStock) {
        _toast('الكمية المطلوبة من «${i.name}» أكبر من الرصيد المتاح (${AppFmt.num(i.currentStock)})');
        return;
      }
    }
    setState(() => _saving = true);
    try {
      // الأصناف الجديدة (المكتوبة يدويًا وغير الموجودة) تُضاف لدليل الأصناف
      // مرة واحدة قبل ترحيل الفاتورة.
      final created = mergedItems
          .where((i) => i.lineTotal > 0 && i.productId == null && i.name.trim().isNotEmpty)
          .toList();
      for (final i in created) {
                  final res = await _api.createProduct(
            AppConfig.companyId,
            name: i.name.trim(),
            sellingPrice: i.effectivePrice,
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
            'purchase_price': '0',
            'selling_price': i.effectivePrice.toString(),
            'current_stock': '0',
            'minimum_stock': '0',
          },
        ];
      }
      if (created.isNotEmpty && mounted) setState(() {});
      final items = mergedItems
          .where((i) =>
              i.lineTotal > 0 &&
              (i.productId != null ||
                  i.description.trim().isNotEmpty ||
                  i.name.trim().isNotEmpty))
          .map((i) => {
                'product_id': i.productId,
                'quantity': i.quantity,
                'unit_price': i.effectivePrice,
                if (i.description.trim().isNotEmpty || i.name.trim().isNotEmpty)
                  'description': i.description.trim().isNotEmpty
                      ? i.description.trim()
                      : i.name.trim(),
                // نوع السلعة الافتراضي «3 سلع» — يُعدَّل من دليل المصلحة لاحقًا.
                'commodity_type_code': '3',
                'statement_type': _statementType,
                'tax_rate': _vatRate,
              })
          .toList();
      final res = await _api.postSale(
        companyId: AppConfig.companyId,
        amount: double.parse(_subtotal.toStringAsFixed(2)),
        isCredit: _isCredit,
        method: _method ?? 'cash',
        reference: _method == 'bank' && _bankRef.isNotEmpty ? _bankRef : null,
        customerId: _customerId,
        vatAmount: double.parse(_vat.toStringAsFixed(2)),
        items: items.isEmpty ? null : items,
        withholdingKind: _withholdingKind,
        withholdingRate: _withholdingKind == null ? null : _whRates[_withholdingKind!],
        taxDocType: _taxDocType,
        taxType: _taxType,
        scheduleType: _scheduleType,
        statementType: _statementType,
      );
      final num = res['invoice_number'];
      final invoiceId = res['invoice_id'] as int?;
      if (!mounted) return;
      Navigator.of(context).maybePop();
      _toast(num == null ? 'تم الحفظ وسيُرفع تلقائيًا عند عودة الاتصال' : 'تم حفظ الفاتورة رقم $num');
      _cleanSignature = _formSignature();
      // ضريبة الخصم مفعّلة → اعرض إشعار الخصم فورًا بعد الحفظ.
      if (invoiceId != null && _withholdingKind != null && _withholding > 0) {
        await _shareWithholdingNotice(invoiceId);
      }
    } on ApiException catch (e) {
      _toast(_serverMessage(e));
    } catch (_) {
      _toast('تعذر حفظ الفاتورة. تأكد من الاتصال وحاول مرة أخرى.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// بيانات الإقرار الضريبي: سطر واحد مطوي بملخص («فاتورة • سلعة»)،
  /// بيتفتح لما تحب تعدّل. كانت أربع قوائم ظاهرة دايمًا فوق الإجماليات،
  /// وهي بيانات إقرار مش بيانات كل فاتورة.
  Widget _taxDeclarationCard() {
    const docTypes = <int, String>{
      1: 'فاتورة',
      2: 'إشعار إضافة',
      3: 'إشعار خصم',
      5: 'مستهلك نهائي محلي',
      6: 'جهة حكومية',
      7: 'مستهلك أجنبي فرد',
      8: 'مستهلك أجنبي اعتباري',
    };
    const statementTypes = <int, String>{3: 'سلعة', 4: 'خدمة', 5: 'تسويات'};
    const taxTypes = <int, String>{1: 'سلع عامة', 2: 'سلع جدول'};
    const scheduleTypes = <int, String>{
      0: 'لا يوجد',
      1: 'جدول أول',
      2: 'جدول ثان',
    };
    final summary = [
      docTypes[_taxDocType] ?? '',
      statementTypes[_statementType] ?? '',
      taxTypes[_taxType] ?? '',
      if (_taxType == 2) scheduleTypes[_scheduleType] ?? '',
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
                  onChanged: (v) => setState(() => _statementType = v ?? 3),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: AppDropdown<int>(
                  value: _taxType,
                  label: 'نوع الضريبة',
                  compact: true,
                  items: [
                    for (final entry in taxTypes.entries)
                      DropdownMenuItem(value: entry.key, child: Text(entry.value)),
                  ],
                  onChanged: (v) => setState(() => _taxType = v ?? 1),
                ),
              ),
              // «نوع الجدول» ليه معنى بس لما الضريبة «سلع جدول» — غير كده
              // الحقل ما يظهرش خالص بدل ما يسيب خانة فاضية.
              if (_taxType == 2) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: AppDropdown<int>(
                    value: _scheduleType,
                    label: 'نوع الجدول',
                    compact: true,
                    items: [
                      for (final entry in scheduleTypes.entries)
                        DropdownMenuItem(
                            value: entry.key, child: Text(entry.value)),
                    ],
                    onChanged: (v) => setState(() => _scheduleType = v ?? 0),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  /// تنزيل «إشعار خصم وفق قانون 91 لسنة 2005» ومشاركته (WhatsApp/طابعة…).
  Future<void> _shareWithholdingNotice(int invoiceId) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
      final file = await api.downloadWithholdingNotice(invoiceId, docType: 'sale');
      final ok = await shareFile(context, file.bytes, file.fileName);
      if (!ok) {
        messenger.showSnackBar(const SnackBar(content: Text('تعذر مشاركة إشعار الخصم.')));
      }
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(
          content: Text(e.statusCode == 403
              ? 'إشعار الخصم متاح لصاحب الشركة/المحاسب فقط'
              : 'تعذر تجهيز إشعار الخصم.')));
    } catch (_) {
      messenger.showSnackBar(
          const SnackBar(content: Text('تعذر تجهيز إشعار الخصم. تأكد من الاتصال.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppHeader(title: 'فاتورة مبيعات', showBack: true, actions: [
        IconButton(
          tooltip: 'إلغاء فاتورة',
          icon: Icon(AppIcons.cancel, color: AppColors.danger),
          onPressed: () => showCancelInvoiceSheet(context, isSale: true),
        ),
      ]),
      body: ListView(
        padding: PageContainer.allOf(context, width: PageWidth.form),
        children: [
          // ===== رقم الفاتورة + التاريخ =====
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
                    child: Text(_invoiceNumber, style: TextStyle(fontSize: 14, color: AppColors.textSecondary)),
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
                          // Flexible + ellipsis: التاريخ ما يفيضش في العمود
                          // الضيق على الموبايل (كان فيه overflow 21px).
                          Flexible(
                            child: Text(
                              _dateController.text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 14, color: AppColors.text),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // ===== العميل =====
          _LabeledField(
            label: 'العميل',
            child: Row(
              children: [
                Expanded(
                  // قائمة منسدلة للأطراف القليلة، وبحث في ورقة لما يزيدوا
                  // عن 10 — القائمة الطويلة بتبقى مرهقة على الموبايل.
                  child: PartyPickerField(
                    value: _customerId,
                    hint: 'اختر العميل',
                    sheetTitle: 'العميل',
                    prefixIcon: AppIcons.user,
                    options: PartyPickerField.optionsFrom(_customers),
                    onChanged: (v) => setState(() => _customerId = v),
                  ),
                ),
                IconButton(
                  onPressed: _addCustomer,
                  tooltip: 'عميل جديد',
                  icon: Icon(AppIcons.userAdd, color: AppColors.primary),
                ),
              ],
            ),
          ),
          if (_customersLoading && _customers.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (_customersError != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(_customersError!,
                        style: TextStyle(fontSize: 12, color: AppColors.danger)),
                  ),
                  TextButton(
                    onPressed: _customersLoading ? null : _refreshCustomers,
                    child: const Text('إعادة المحاولة'),
                  ),
                ],
              ),
            ),
          // «مفيش عملاء» فقط بعد نجاح الطلب بقائمة فاضية — مش عند فشل التحميل.
          if (_customersError == null && _customersLoaded && _customers.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: TextButton.icon(
                onPressed: () async {
                  await _addCustomer();
                },
                icon: const Icon(AppIcons.userAdd, size: 20),
                label: const Text('مفيش عملاء، أضف عميل جديد'),
              ),
            ),
          const SizedBox(height: 14),

          // ===== نقدي / آجل + طريقة الدفع =====
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _LabeledField(
                  label: 'نوع البيع',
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
                          }),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _SegmentChip(
                          label: 'آجل',
                          selected: _isCredit,
                          onTap: () => setState(() {
                            _isCredit = true;
                            _method = null;
                          }),
                        ),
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
                                onTap: () => setState(() => _method = 'cash'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _SegmentChip(
                                label: 'بنك',
                                selected: _method == 'bank',
                                onTap: _pickBankDetails,
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // ===== البنود =====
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
                      onPressed: () => setState(() => _items.add(_InvoiceItem())),
                      icon: const Icon(AppIcons.add, size: 20),
                      label: const Text('إضافة صنف', style: TextStyle(fontSize: 12.5)),
                      compact: true,
                      height: 38,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                // رأس الجدول
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppColors.greyTint,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      SizedBox(width: 36, child: Text('', style: TextStyle(fontSize: 11))),
                      Expanded(flex: 4, child: Text('الصنف / الخدمة', style: _headerStyle)),
                      Expanded(flex: 2, child: Text('الكمية', style: _headerStyle, textAlign: TextAlign.center)),
                      Expanded(flex: 3, child: Text('السعر', style: _headerStyle, textAlign: TextAlign.center)),
                      Expanded(flex: 3, child: Text('الإجمالي', style: _headerStyle, textAlign: TextAlign.center)),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                for (var i = 0; i < _items.length; i++) _itemRow(_items[i], i),
                const SizedBox(height: 4),
                Text(
                  'اكتب اسم الصنف: لو موجود في الأصناف بيتطابق تلقائيًا وبيتاخد من غير تكرار، '
                  'ولو جديد بيتضاف للأصناف عند الحفظ. تكرار نفس الصنف في الفاتورة مرفوض.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _taxDeclarationCard(),
          const SizedBox(height: 14),

          // ===== الإجماليات =====
          SectionCard(
            child: Column(
              children: [
                SummaryRow(label: 'الإجمالي الفرعي', value: AppFmt.money(_subtotal)),
                SummaryRow(label: 'خصم البنود', value: AppFmt.money(_items.fold<double>(0, (s, i) => s + i.discount))),
                SummaryRow(label: 'ضريبة القيمة المضافة (${AppFmt.num(_vatRate)}%)', value: AppFmt.money(_vat)),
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
                            label: 'خصم من العميل (${_whLabels[_withholdingKind]})',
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
                          child: Text(
                            AppFmt.money(_remaining),
                            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.navy),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // ===== أزرار الحفظ/المشاركة/الطباعة =====
          // على العروض الضيقة «مشاركة/طباعة» في صف والحفظ تحتهما بعرض
          // كامل، بدل ما الأزرار التلاتة تتزاحم وتفيض أفقيًا.
          LayoutBuilder(
            builder: (context, constraints) {
              final sharePrint = Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _toast('جارٍ تجهيز مشاركة الفاتورة…'),
                      icon: const Icon(AppIcons.share, size: 20),
                      label: const Text('مشاركة', style: TextStyle(fontSize: 13.5)),
                      style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                          padding: const EdgeInsets.symmetric(horizontal: 8)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _toast('الطباعة متاحة بعد حفظ الفاتورة من التقارير'),
                      icon: const Icon(AppIcons.print, size: 20),
                      label: const Text('طباعة', style: TextStyle(fontSize: 13.5)),
                      style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                          padding: const EdgeInsets.symmetric(horizontal: 8)),
                    ),
                  ),
                ],
              );
              final save = GradientButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(AppIcons.save, size: 20),
                label: const Text('حفظ', style: TextStyle(fontSize: 14)),
                height: 48,
              );
              if (constraints.maxWidth < 420) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    sharePrint,
                    const SizedBox(height: 10),
                    SizedBox(width: double.infinity, child: save),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: sharePrint),
                  const SizedBox(width: 10),
                  Expanded(flex: 2, child: save),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _itemRow(_InvoiceItem item, int index) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              // حذف الصف (يمين الصف في RTL كالمرجع)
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
                  item.priceController,
                  (v) => item.unitPrice = v,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 3,
                child: Text(
                  AppFmt.num(item.lineTotal),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.navy),
                ),
              ),
            ],
          ),
          // وصف البند (اختياري) + خصم البند + رصيد الصنف.
          Padding(
            padding: const EdgeInsets.only(top: 6, right: 36),
            child: Row(
              children: [
                // رصيد الصنف ما يظهرش والمخزون متوقف.
                if (item.productId != null &&
                    item.currentStock >= 0 &&
                    !CompanyFeatures.instance.stockHidden)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(
                      'الرصيد: ${AppFmt.num(item.currentStock)} ${item.unit}',
                      style: TextStyle(
                        fontSize: 11,
                        color: item.quantity > item.currentStock && item.currentStock > 0
                            ? AppColors.red
                            : AppColors.textSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                Expanded(
                  child: TextField(
                    controller: item.descController,
                    style: const TextStyle(fontSize: 12.5),
                    decoration: InputDecoration(
                      isDense: true,
                      // الوصف اختياري دائمًا — اسم الصنف وحده يكفي.
                      hintText: 'وصف إضافي (اختياري) — مثال: إعداد عقد إيجار',
                      hintStyle: TextStyle(
                          fontSize: 11.5, color: AppColors.textSecondary),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onChanged: (v) => item.description = v,
                  ),
                ),
                SizedBox(width: 8),
                SizedBox(
                  width: 96,
                  child: TextField(
                    keyboardType: TextInputType.numberWithOptions(decimal: true),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12.5),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'خصم',
                      hintStyle: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                      contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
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
  Widget _nameField(_InvoiceItem item) {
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
          style: TextStyle(fontSize: 12.5),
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
              constraints: BoxConstraints(maxHeight: 240, maxWidth: 360),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                itemCount: options.length,
                itemBuilder: (context, index) {
                  final option = options.elementAt(index);
                  return ListTile(
                    dense: true,
                    title: Text(option, style: TextStyle(fontSize: 12.5)),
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
      keyboardType: TextInputType.numberWithOptions(decimal: true),
      textAlign: TextAlign.center,
      style: TextStyle(fontSize: 13),
      decoration: InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8)),
      onChanged: (v) => setState(() => onChanged(double.tryParse(v) ?? 0)),
    );
  }

  Widget _numField(double initial, ValueChanged<double> onChanged) {
    return TextFormField(
      initialValue: initial == 0 ? '' : AppFmt.num(initial),
      keyboardType: TextInputType.numberWithOptions(decimal: true),
      textAlign: TextAlign.center,
      style: TextStyle(fontSize: 13),
      decoration: InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8)),
      onChanged: (v) {
        setState(() => onChanged(double.tryParse(v) ?? 0));
      },
    );
  }
}

TextStyle get _headerStyle =>
    TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textSecondary);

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

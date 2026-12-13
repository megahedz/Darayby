import 'dart:convert';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'local_store.dart';
import 'session.dart';
import 'sync_manager.dart';

/// Thin HTTP client for the ضرايبي backend. Every request automatically
/// carries the logged-in user's token (from AppSession) if one is set —
/// screens never touch headers themselves.
///
/// ARCHITECTURE (mandatory): the cloud database on the server is the ONLY
/// source of truth. Reads may use the tiny last-known-payload display cache
/// (temporary UI data, per the architecture requirement), but WRITES are
/// strictly online-only: they go straight to the server or fail with a
/// clear message — nothing accounting-related is ever stored on the device
/// as a primary copy, and no local sync queue exists anymore.
class ApiClient {
  ApiClient({required this.baseUrl});

  final String baseUrl;

  /// طلبات GET متطابقة قيد التنفيذ: نعيد نفس Future بدل تكرار الطلب.
  /// (معطّل في وضع التصحيح لتفادي مشاركة Future بين الاختبارات.)
  final Map<String, Future<dynamic>> _inFlightGets = {};

  /// Render's free tier can leave the service asleep after inactivity, so the
  /// first request after a while may take noticeably longer than usual. Give
  /// it a generous-but-bounded window instead of hanging forever.
  static const _timeout = Duration(seconds: 45);

  /// Login/register get a longer window: on Render's free tier the service may
  /// still be booting during the very first request after a night's sleep.
  static const _authTimeout = Duration(seconds: 60);

  /// One silent retry for transient network failures (mobile networks drop
  /// DNS/signal for a second all the time). Applied to network-level errors
  /// only — never to HTTP error statuses, which are deterministic.
  static const _maxAttempts = 2;

  /// Render free tier answers 502/503/504 from its proxy while the service is
  /// booting — that is a cold start, not an app error, so we wait and retry
  /// instead of showing «تعذر الاتصال» to the user.
  static const _coldStatuses = {502, 503, 504};
  static const _coldPause = Duration(seconds: 4);

  /// Patch 10: جلسة إدارة قصيرة العمر (15 دقيقة) — في الذاكرة فقط، مش
  /// مخزنة على الجهاز. كل مسارات /admin/* بتبعت الهيدر ده بدل ما تطلب
  /// كود 2FA في كل طلب.
  static String? adminSessionToken;

  Map<String, String> get _headers {
    final token = AppSession.instance.token;
    final headers = <String, String>{};
    if (token != null) headers['Authorization'] = 'Bearer $token';
    if (adminSessionToken != null && adminSessionToken!.isNotEmpty) {
      headers['X-Admin-Session'] = adminSessionToken!;
    }
    return headers;
  }

  // ---------------------------------------------------------------- auth
  Future<Map<String, dynamic>> register({
    required String fullName,
    required String phone,
    required String email,
    required String password,
  }) {
    return _post('/auth/register', {
      'full_name': fullName,
      'phone': phone,
      'email': email,
      'password': password,
    }, useQueryParams: true);
  }

  /// Login uses OAuth2's standard form-body shape (spec: JWT auth), not
  /// query params like the rest of the API, because FastAPI's
  /// OAuth2PasswordRequestForm expects application/x-www-form-urlencoded.
  ///
  /// تسجيل الدخول/التسجيل يحتاج مهلة أطول من باقي الطلبات: على الخطة المجانية
  /// من Render قد يستيقظ السيرفر أثناء الطلب نفسه (حتى ~45 ثانية)، فنفصل
  /// مهلة حرة لا تُقطع الإعادة الصامتة عندها.
  Future<Map<String, dynamic>> login({required String phone, required String password}) async {
    final res = await _send(
      () => http.post(
        Uri.parse('$baseUrl/auth/login'),
        body: {'username': phone, 'password': password},
      ),
      timeout: _authTimeout,
      allowRefresh: false,
    );
    _checkOk(res);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Register: same long-timeout treatment as [login] — the server may be
  /// waking up from Render free tier's cold start during the request itself.
  Future<Map<String, dynamic>> registerLong({
    required String fullName,
    required String phone,
    required String email,
    required String password,
    bool privacyAccepted = true,
  }) async {
    final res = await _send(
      () => http.post(
        Uri.parse('$baseUrl/auth/register').replace(queryParameters: {
          'full_name': fullName,
          'phone': phone,
          'email': email,
          'password': password,
          'privacy_accepted': privacyAccepted ? 'true' : 'false',
        }),
        headers: _headers,
      ),
      timeout: _authTimeout,
      allowRefresh: false,
    );
    _checkOk(res);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Fire-and-forget wake-up ping: يُطلق فور فتح التطبيق ليوقظ السيرفر النائم
  /// أثناء ما المستخدم يكتب بياناته — أول طلب فعلي يجده مستيقظًا.
  static void warmUpServer(String baseUrl) {
    http.get(Uri.parse('$baseUrl/health')).timeout(const Duration(seconds: 75)).catchError((_) {});
  }

  // ---------------------------------------------------------------- companies
  Future<List<dynamic>> listMyCompanies() async {
    final res = await _get('/companies');
    return res as List<dynamic>;
  }

  Future<Map<String, dynamic>> createCompany({required String name, String businessType = 'عام'}) {
    return _post('/companies', {'name': name, 'business_type': businessType}, useQueryParams: true);
  }

  // ---------------------------------------------------------------- dashboard
  Future<Map<String, dynamic>> getDashboard(int companyId, {DateTime? periodStart}) async {
    final q = periodStart != null ? '?start=${periodStart.toIso8601String().substring(0, 10)}' : '';
    return (await _get('/companies/$companyId/dashboard$q', cacheKey: 'dashboard')) as Map<String, dynamic>;
  }

  // ---------------------------------------------------------------- chart of accounts
  /// شجرة الحسابات (202 حساب) ببيانات level/system_role/is_postable والأرصدة.
  Future<List<dynamic>> getAccounts(int companyId) async {
    final res = await _get('/companies/$companyId/accounts');
    return res as List<dynamic>;
  }

  /// حالة الأرصدة الافتتاحية — تجعل إعادة المحاولة آمنة (قيد واحد فقط).
  Future<Map<String, dynamic>> getOpeningBalances(int companyId) async {
    return (await _get('/companies/$companyId/opening-balances'))
        as Map<String, dynamic>;
  }

  /// قيد الأرصدة الافتتاحية الواحد (يُرفض لو كان مسجلًا بالفعل).
  ///
  /// `capitalAuto` يحسب رأس المال = صافي الأصول في السيرفر. وبدون التلقائي
  /// يُرسل `capital`، والفرق يُرحَّل على الأرباح المرحّلة عند طلب ذلك.
  Future<Map<String, dynamic>> postOpeningBalances({
    required int companyId,
    required String entryDate,
    double cash = 0,
    double bank = 0,
    double customers = 0,
    double inventory = 0,
    double fixedAssets = 0,
    String? fixedAssetsAccount,
    double suppliers = 0,
    double? capital,
    bool capitalAuto = false,
    bool postDifferenceToRetained = false,
  }) {
    return _post('/companies/$companyId/opening-balances', {
      'entry_date': entryDate,
      'cash': cash.toString(),
      'bank': bank.toString(),
      'customers': customers.toString(),
      'inventory': inventory.toString(),
      'fixed_assets': fixedAssets.toString(),
      if (fixedAssetsAccount != null) 'fixed_assets_account': fixedAssetsAccount,
      'suppliers': suppliers.toString(),
      if (capital != null) 'capital': capital.toString(),
      'capital_auto': capitalAuto.toString(),
      'post_difference_to_retained': postDifferenceToRetained.toString(),
    }, useQueryParams: true);
  }

  /// تصحيح الأرصدة الافتتاحية (البند 20-2): السيرفر يعمل قيد عكس للقيد
  /// السابق ثم قيدًا جديدًا بنفس القيم المرسلة، في معاملة واحدة.
  Future<Map<String, dynamic>> correctOpeningBalances({
    required int companyId,
    required String reason,
    required String entryDate,
    double cash = 0,
    double bank = 0,
    double customers = 0,
    double inventory = 0,
    double fixedAssets = 0,
    String? fixedAssetsAccount,
    double suppliers = 0,
    double? capital,
    bool capitalAuto = false,
    bool postDifferenceToRetained = false,
  }) {
    return _post('/companies/$companyId/opening-balances/correct', {
      'reason': reason,
      'entry_date': entryDate,
      'cash': cash.toString(),
      'bank': bank.toString(),
      'customers': customers.toString(),
      'inventory': inventory.toString(),
      'fixed_assets': fixedAssets.toString(),
      if (fixedAssetsAccount != null) 'fixed_assets_account': fixedAssetsAccount,
      'suppliers': suppliers.toString(),
      if (capital != null) 'capital': capital.toString(),
      'capital_auto': capitalAuto.toString(),
      'post_difference_to_retained': postDifferenceToRetained.toString(),
    }, useQueryParams: true);
  }

  // ---------------------------------------------------------------- fixed assets
  Future<List<dynamic>> getFixedAssets(int companyId) async {
    final res = await _get('/companies/$companyId/fixed-assets');
    return res as List<dynamic>;
  }

  /// أصل جديد: من الخزينة/البنك (بقيد شراء) أو أصل افتتاحي بدون قيد.
  Future<Map<String, dynamic>> createFixedAsset({
    required int companyId,
    required String name,
    required double cost,
    required String category,
    required String acquisitionDate,
    String source = 'cash',
    int? usefulLifeYears,
    double salvageValue = 0,
    bool isOpening = false,
    int? supplierId,
    double paidNow = 0,
    String paymentSource = 'cash',
    double vatRate = 0,
    bool priceIncludesVat = false,
  }) {
    return _post('/companies/$companyId/fixed-assets', {
      'name': name,
      'cost': cost.toString(),
      'category': category,
      'acquisition_date': acquisitionDate,
      'source': source,
      if (usefulLifeYears != null) 'useful_life_years': usefulLifeYears.toString(),
      'salvage_value': salvageValue.toString(),
      'is_opening': isOpening.toString(),
      if (supplierId != null) 'supplier_id': supplierId.toString(),
      'paid_now': paidNow.toString(),
      'payment_source': paymentSource,
      'vat_rate': vatRate.toString(),
      'price_includes_vat': priceIncludesVat.toString(),
    }, useQueryParams: true);
  }

  /// ترحيل إهلاك شهر أو أكثر على أصل واحد (يتوقف عند المتبقي).
  Future<Map<String, dynamic>> depreciateFixedAsset({
    required int companyId,
    required int assetId,
    int months = 1,
    String? entryDate,
  }) {
    return _post('/companies/$companyId/fixed-assets/$assetId/depreciate', {
      'months': months.toString(),
      if (entryDate != null) 'entry_date': entryDate,
    }, useQueryParams: true);
  }

  // ---------------------------------------------------------------- customers
  Future<List<dynamic>> getCustomers(int companyId) async {
    final res = await _get('/companies/$companyId/customers', cacheKey: 'customers');
    return res as List<dynamic>;
  }

  Future<Map<String, dynamic>> createCustomer({
    required int companyId,
    required String name,
    String? phone,
    String? address,
    String? country,
    String? taxId,
    String? notes,
    double openingBalance = 0,
    String? taxRegNo,
    String? taxFileNo,
    String? nationalIdOrPassport,
  }) {
    return _post('/companies/$companyId/customers', {
      'name': name,
      if (phone != null && phone.isNotEmpty) 'phone': phone,
      if (address != null && address.isNotEmpty) 'address': address,
      if (country != null && country.isNotEmpty) 'country': country,
      if (taxId != null && taxId.isNotEmpty) 'tax_id': taxId,
      if (notes != null && notes.isNotEmpty) 'notes': notes,
      if (taxRegNo != null && taxRegNo.isNotEmpty) 'tax_reg_no': taxRegNo,
      if (taxFileNo != null && taxFileNo.isNotEmpty) 'tax_file_no': taxFileNo,
      if (nationalIdOrPassport != null && nationalIdOrPassport.isNotEmpty)
        'national_id_or_passport': nationalIdOrPassport,
      'opening_balance': openingBalance.toString(),
    }, useQueryParams: true);
  }

  Future<Map<String, dynamic>> getCustomerStatement(int companyId, int customerId) async {
    return (await _get('/companies/$companyId/customers/$customerId/statement')) as Map<String, dynamic>;
  }

  /// Products for the invoice item pickers (اسم، سعر البيع، سعر الشراء، المخزون).
  /// `query` يبحث في الاسم/الكود/الباركود، و`lowStock` يرجع اللي تحت حد الطلب.
  Future<List<dynamic>> getProducts(int companyId,
      {String? query, bool lowStock = false}) async {
    final params = <String>[];
    if (query != null && query.trim().isNotEmpty) {
      params.add('q=${Uri.encodeQueryComponent(query.trim())}');
    }
    if (lowStock) params.add('low_stock=true');
    final qs = params.isEmpty ? '' : '?${params.join('&')}';
    final res = await _get('/companies/$companyId/products$qs',
        cacheKey: params.isEmpty ? 'products' : null,
        cache: params.isEmpty);
    return res as List<dynamic>;
  }

  /// صنف واحد بباركوده — للبحث السريع في الفواتير (404 لو مش موجود).
  Future<Map<String, dynamic>> getProductByBarcode(
      int companyId, String barcode) async {
    final code = Uri.encodeComponent(barcode.trim());
    return (await _get('/companies/$companyId/products/by-barcode/$code',
        cache: false)) as Map<String, dynamic>;
  }

  /// تعديل صنف: أي حقل null يفضل زي ما هو. لمسح الباركود: `barcode: ''`.
  Future<Map<String, dynamic>> updateProduct(
    int companyId,
    int productId, {
    String? name,
    String? sku,
    String? barcode,
    String? unit,
    String? description,
    double? purchasePrice,
    double? sellingPrice,
    double? minimumStock,
  }) {
    return _requestJson('PATCH', '/companies/$companyId/products/$productId', {
      if (name != null) 'name': name,
      if (sku != null) 'sku': sku,
      if (barcode != null) 'barcode': barcode,
      if (unit != null) 'unit': unit,
      if (description != null) 'description': description,
      if (purchasePrice != null) 'purchase_price': purchasePrice.toString(),
      if (sellingPrice != null) 'selling_price': sellingPrice.toString(),
      if (minimumStock != null) 'minimum_stock': minimumStock.toString(),
    });
  }

  /// البند 18-C: مطابقة رصيد المخزون في الأستاذ مع قيمة الأصناف في النظام.
  Future<Map<String, dynamic>> getStockReconciliation(int companyId) async {
    return (await _get('/companies/$companyId/stock/reconciliation', cache: false))
        as Map<String, dynamic>;
  }

  /// حركات المخزون: شراء/بيع/تسوية جرد — الأحدث أولًا.
  Future<List<dynamic>> getStockMovements(int companyId, {int limit = 200}) async {
    final res = await _get(
        '/companies/$companyId/reports/stock-movements?limit=$limit',
        cache: false) as Map<String, dynamic>;
    return res['rows'] as List<dynamic>? ?? const [];
  }

  /// تطبيق جرد: [{'product_id': 1, 'counted_qty': '8'}] — السيرفر يسوّي
  /// الرصيد على المعدود ويرحّل فرق الجرد على حسابه.
  Future<Map<String, dynamic>> postStocktake(
      int companyId, List<Map<String, dynamic>> counts) {
    return _post(
      '/companies/$companyId/stocktake',
      {
        'items_json': jsonEncode(counts
            .map((c) => {
                  'product_id': c['product_id'],
                  'counted_qty': c['counted_qty'].toString(),
                })
            .toList()),
      },
      useQueryParams: true,
    );
  }

  /// Customer receivable balances: (customer_id → ledger balance).
  Future<Map<int, double>> getCustomerBalances(int companyId) async {
    final data = await _get('/companies/$companyId/customers/balances');
    return (data as Map<String, dynamic>)
        .map((k, v) => MapEntry(int.parse(k), (v as num).toDouble()));
  }

  /// Supplier payable balances: (supplier_id → ledger balance).
  Future<Map<int, double>> getSupplierBalances(int companyId) async {
    final data = await _get('/companies/$companyId/suppliers/balances');
    return (data as Map<String, dynamic>)
        .map((k, v) => MapEntry(int.parse(k), (v as num).toDouble()));
  }

  /// General-ledger rows for one account (الخزنة والبنك / الأصول الثابتة screens).
  Future<Map<String, dynamic>> getGeneralLedger(int companyId, String accountCode) async {
    return (await _get('/companies/$companyId/reports/general-ledger?account_code=$accountCode'))
        as Map<String, dynamic>;
  }

  /// Company settings (VAT / inventory / fiscal year / name).
  Future<Map<String, dynamic>> getSettings(int companyId) async {
    return (await _get('/companies/$companyId/settings', cacheKey: 'settings')) as Map<String, dynamic>;
  }

  /// Partial settings update — only non-null fields are sent.
  Future<Map<String, dynamic>> updateSettings(
    int companyId, {
    String? name,
    String? businessType,
    bool? vatRegistered,
    bool? vatEnabled,
    double? vatRate,
    bool? inventoryEnabled,
    bool? catalogMode,
    bool confirmInventoryOff = false,
    int? fiscalYearStartMonth,
    String? taxCardNo,
    bool? withholdingEnabled,
    String? vatFilingFrequency,
    bool? incomeTaxAmendments2025,
    bool? facilitationForm8Obtained,
    String? facilitationForm8No,
    String? facilitationForm8Date,
    bool? advancePaymentsRegime,
  }) {
    return _post('/companies/$companyId/settings', {
      if (name != null && name.trim().isNotEmpty) 'name': name,
      if (businessType != null) 'business_type': businessType,
      if (vatRegistered != null) 'vat_registered': vatRegistered.toString(),
      if (vatEnabled != null) 'vat_enabled': vatEnabled.toString(),
      if (vatRate != null) 'vat_rate': vatRate.toString(),
      if (inventoryEnabled != null) 'inventory_enabled': inventoryEnabled.toString(),
      if (catalogMode != null) 'catalog_mode': catalogMode.toString(),
      'confirm_inventory_off': confirmInventoryOff.toString(),
      if (fiscalYearStartMonth != null) 'fiscal_year_start_month': fiscalYearStartMonth.toString(),
      if (taxCardNo != null) 'tax_card_no': taxCardNo,
      if (withholdingEnabled != null) 'withholding_enabled': withholdingEnabled.toString(),
      if (vatFilingFrequency != null)
        'vat_filing_frequency': vatFilingFrequency,
      if (incomeTaxAmendments2025 != null)
        'income_tax_amendments_2025': incomeTaxAmendments2025.toString(),
      if (facilitationForm8Obtained != null)
        'facilitation_form8_obtained': facilitationForm8Obtained.toString(),
      if (facilitationForm8No != null)
        'facilitation_form8_no': facilitationForm8No,
      if (facilitationForm8Date != null && facilitationForm8Date.trim().isNotEmpty)
        'facilitation_form8_date': facilitationForm8Date.trim(),
      if (advancePaymentsRegime != null)
        'advance_payments_regime': advancePaymentsRegime.toString(),
    }, useQueryParams: true);
  }

  /// Creates a product. With opening stock > 0, the server requires a
  /// purchase price and posts the stock value as owner capital.
  Future<Map<String, dynamic>> createProduct(
    int companyId, {
    required String name,
    String? sku,
    String? barcode,
    String unit = 'قطعة',
    String? description,
    double purchasePrice = 0,
    double sellingPrice = 0,
    double openingStockQty = 0,
    double minimumStock = 0,
  }) {
    return _post('/companies/$companyId/products', {
      'name': name,
      if (sku != null && sku.trim().isNotEmpty) 'sku': sku,
      if (barcode != null && barcode.trim().isNotEmpty)
        'barcode': barcode.trim(),
      'unit': unit,
      if (description != null && description.trim().isNotEmpty)
        'description': description.trim(),
      'purchase_price': purchasePrice.toString(),
      'selling_price': sellingPrice.toString(),
      'opening_stock_qty': openingStockQty.toString(),
      'minimum_stock': minimumStock.toString(),
    }, useQueryParams: true);
  }

  // ---------------------------------------------------------------- suppliers
  Future<List<dynamic>> getSuppliers(int companyId) async {
    final res = await _get('/companies/$companyId/suppliers', cacheKey: 'suppliers');
    return res as List<dynamic>;
  }

  Future<Map<String, dynamic>> createSupplier({
    required int companyId,
    required String name,
    String? phone,
    String? address,
    String? country,
    String? taxId,
    String? notes,
    double openingBalance = 0,
    String? taxRegNo,
    String? taxFileNo,
    String? nationalIdOrPassport,
    String? activity,
    String supplierKind = 'registered',
    bool appliesAdvancePayments = false,
    bool hasForm8 = false,
  }) {
    return _post('/companies/$companyId/suppliers', {
      'name': name,
      'supplier_kind': supplierKind,
      'applies_advance_payments': appliesAdvancePayments.toString(),
      'has_form8': hasForm8.toString(),
      if (phone != null && phone.isNotEmpty) 'phone': phone,
      if (address != null && address.isNotEmpty) 'address': address,
      if (country != null && country.isNotEmpty) 'country': country,
      if (taxId != null && taxId.isNotEmpty) 'tax_id': taxId,
      if (notes != null && notes.isNotEmpty) 'notes': notes,
      if (taxRegNo != null && taxRegNo.isNotEmpty) 'tax_reg_no': taxRegNo,
      if (taxFileNo != null && taxFileNo.isNotEmpty) 'tax_file_no': taxFileNo,
      if (nationalIdOrPassport != null && nationalIdOrPassport.isNotEmpty)
        'national_id_or_passport': nationalIdOrPassport,
      if (activity != null && activity.isNotEmpty) 'activity': activity,
      'opening_balance': openingBalance.toString(),
    }, useQueryParams: true);
  }

  // ---------------------------------------------------------------- banks
  /// البنوك/الحسابات البنكية المعرَّفة للشركة (حساب 1200 هو مصدر الرصيد).
  Future<List<dynamic>> getBankAccounts(int companyId) async {
    final res = await _get('/companies/$companyId/bank-accounts');
    return res as List<dynamic>;
  }

  Future<Map<String, dynamic>> createBankAccount({
    required int companyId,
    required String name,
    String? accountNumber,
    String? iban,
    String? branch,
    String? notes,
  }) {
    return _post('/companies/$companyId/bank-accounts', {
      'name': name,
      if (accountNumber != null && accountNumber.isNotEmpty) 'account_number': accountNumber,
      if (iban != null && iban.isNotEmpty) 'iban': iban,
      if (branch != null && branch.isNotEmpty) 'branch': branch,
      if (notes != null && notes.isNotEmpty) 'notes': notes,
    }, useQueryParams: true);
  }

  Future<Map<String, dynamic>> getSupplierStatement(int companyId, int supplierId) async {
    return (await _get('/companies/$companyId/suppliers/$supplierId/statement')) as Map<String, dynamic>;
  }

  // ---------------------------------------------------------------- operations
  /// [items] rows: {product_id, quantity, unit_price} — serialized as a JSON
  /// string param so the offline sync queue (Map<String,String>) can carry it.
  Future<Map<String, dynamic>> postSale({
    required int companyId,
    required double amount,
    required bool isCredit,
    required String method,
    int? customerId,
    double vatAmount = 0,
    List<Map<String, dynamic>>? items,
    String? withholdingKind,
    double? withholdingRate,
    int taxDocType = 1,
    int taxType = 1,
    int scheduleType = 0,
    int statementType = 3,
    /// رقم الشيك/التحويل عند الدفع بالبنك — يُحفظ على الفاتورة كمرجع.
    String? reference,
  }) {
    return _post('/companies/$companyId/operations/sale', {
      'amount': amount.toString(),
      'is_credit': isCredit.toString(),
      'method': method,
      'vat_amount': vatAmount.toString(),
      if (customerId != null) 'customer_id': customerId.toString(),
      if (items != null && items.isNotEmpty) 'items_json': jsonEncode(items),
      if (withholdingKind != null && withholdingKind.isNotEmpty)
        'withholding_kind': withholdingKind,
      if (withholdingRate != null) 'withholding_rate': withholdingRate.toString(),
      'tax_doc_type': taxDocType.toString(),
      'tax_type': taxType.toString(),
      'schedule_type': scheduleType.toString(),
      'statement_type': statementType.toString(),
      if (reference != null && reference.trim().isNotEmpty)
        'reference': reference.trim(),
    }, useQueryParams: true);
  }

  /// [items] rows: {product_id, quantity, unit_price} — same JSON-string
  /// serialization as [postSale] (the offline queue is Map<String,String>).
  /// When [items] is non-empty the server forces the purchase into inventory
  /// and requires amount == sum of line totals.
  Future<Map<String, dynamic>> postPurchase({
    required int companyId,
    required double amount,
    required bool isCredit,
    required String method,
    int? supplierId,
    bool goesToInventory = false,
    double vatAmount = 0,
    List<Map<String, dynamic>>? items,
    String? withholdingKind,
    double? withholdingRate,
    String? supplierInvoiceNo,
    int taxDocType = 1,
    int statementType = 1,
    int? whtNatureCode,
    int? whtDeductionTypeCode,
    /// رقم الشيك/التحويل عند الدفع بالبنك — يُحفظ على الفاتورة كمرجع.
    String? reference,
  }) {
    return _post('/companies/$companyId/operations/purchase', {
      'amount': amount.toString(),
      'is_credit': isCredit.toString(),
      'method': method,
      'goes_to_inventory': goesToInventory.toString(),
      'vat_amount': vatAmount.toString(),
      if (supplierId != null) 'supplier_id': supplierId.toString(),
      if (items != null && items.isNotEmpty) 'items_json': jsonEncode(items),
      if (withholdingKind != null && withholdingKind.isNotEmpty)
        'withholding_kind': withholdingKind,
      if (withholdingRate != null) 'withholding_rate': withholdingRate.toString(),
      if (supplierInvoiceNo != null && supplierInvoiceNo.trim().isNotEmpty)
        'supplier_invoice_no': supplierInvoiceNo.trim(),
      'tax_doc_type': taxDocType.toString(),
      'statement_type': statementType.toString(),
      if (whtNatureCode != null) 'wht_nature_code': whtNatureCode.toString(),
      if (whtDeductionTypeCode != null)
        'wht_deduction_type_code': whtDeductionTypeCode.toString(),
      if (reference != null && reference.trim().isNotEmpty)
        'reference': reference.trim(),
    }, useQueryParams: true);
  }

  /// تحصيل من عميل — الخصم والإضافة يُحسب هنا وقت التحصيل (البند 5).
  Future<Map<String, dynamic>> postCustomerPayment({
    required int companyId,
    required double amount,
    required int customerId,
    required String method,
    String? withholdingKind,
    double? withholdingRate,
    double? withholdingBase,
    int? invoiceId,
  }) {
    return _post('/companies/$companyId/operations/customer-payment', {
      'amount': amount.toString(),
      'customer_id': customerId.toString(),
      'method': method,
      if (withholdingKind != null && withholdingKind.isNotEmpty)
        'withholding_kind': withholdingKind,
      if (withholdingRate != null) 'withholding_rate': withholdingRate.toString(),
      if (withholdingBase != null) 'withholding_base': withholdingBase.toString(),
      if (invoiceId != null) 'invoice_id': invoiceId.toString(),
    }, useQueryParams: true);
  }

  /// سداد لمورد — الخصم والإضافة يُحسب هنا وقت السداد (البند 5).
  Future<Map<String, dynamic>> postSupplierPayment({
    required int companyId,
    required double amount,
    required int supplierId,
    required String method,
    String? withholdingKind,
    double? withholdingRate,
    double? withholdingBase,
    int? whtNatureCode,
    int? whtDeductionTypeCode,
    int? invoiceId,
  }) {
    return _post('/companies/$companyId/operations/supplier-payment', {
      'amount': amount.toString(),
      'supplier_id': supplierId.toString(),
      'method': method,
      if (withholdingKind != null && withholdingKind.isNotEmpty)
        'withholding_kind': withholdingKind,
      if (withholdingRate != null) 'withholding_rate': withholdingRate.toString(),
      if (withholdingBase != null) 'withholding_base': withholdingBase.toString(),
      if (whtNatureCode != null) 'wht_nature_code': whtNatureCode.toString(),
      if (whtDeductionTypeCode != null)
        'wht_deduction_type_code': whtDeductionTypeCode.toString(),
      if (invoiceId != null) 'invoice_id': invoiceId.toString(),
    }, useQueryParams: true);
  }

  /// «إلغاء الفاتورة» (البند 2): إشعار دائن/مدين + قيد عكسي + عكس المخزون.
  Future<Map<String, dynamic>> cancelInvoice({
    required int companyId,
    required int invoiceId,
    required bool isSale,
    required String reason,
  }) {
    final kind = isSale ? 'sales-invoices' : 'purchase-invoices';
    return _postJson('/companies/$companyId/operations/$kind/$invoiceId/cancel',
        {'reason': reason});
  }

  Future<Map<String, dynamic>> postExpense({
    required int companyId,
    required double amount,
    required String method,
    String? expenseAccountCode,
    String? notes,
    /// «مصروف مخصص»: اسم حر يكتبه المستخدم — السيرفر ينشئ حسابًا دائمًا به
    /// (أو يعيد استخدام الموجود) ويُرحّل المصروف عليه.
    String? customLabel,
  }) {
    return _post('/companies/$companyId/operations/expense', {
      'amount': amount.toString(),
      'method': method,
      if (expenseAccountCode != null) 'expense_account_code': expenseAccountCode,
      if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      if (customLabel != null && customLabel.trim().isNotEmpty) 'custom_label': customLabel.trim(),
    }, useQueryParams: true);
  }

  Future<Map<String, dynamic>> postCapital({
    required int companyId,
    required double amount,
    required String method,
    /// جزء رأس المال المُنفَق على شراء أصول (معدات/بضاعة) — يُقيَّد على 1500
    /// «الأصول الثابتة» بجانب النقدية في قيد رأس المال.
    double assetsAmount = 0,
  }) {
    return _post('/companies/$companyId/operations/capital', {
      'amount': amount.toString(),
      'method': method,
      if (assetsAmount > 0) 'assets_amount': assetsAmount.toString(),
    }, useQueryParams: true);
  }

  Future<Map<String, dynamic>> postOwnerWithdrawal({
    required int companyId,
    required double amount,
    required String method,
  }) {
    return _post('/companies/$companyId/operations/owner-withdrawal', {
      'amount': amount.toString(),
      'method': method,
    }, useQueryParams: true);
  }

  Future<Map<String, dynamic>> postTransfer({
    required int companyId,
    required double amount,
    required String fromCode,
    required String toCode,
  }) {
    return _post('/companies/$companyId/operations/transfer', {
      'amount': amount.toString(),
      'from_code': fromCode,
      'to_code': toCode,
    }, useQueryParams: true);
  }

  // ---------------------------------------------------------------- team & notifications (Phase 7)
  /// دور المستخدم الحالي في الشركة وصلاحياته (لتخصيص الواجهة).
  Future<Map<String, dynamic>> getMyMembership(int companyId) async {
    return (await _get('/companies/$companyId/team/me', cacheKey: 'membership')) as Map<String, dynamic>;
  }

  /// أعضاء الشركة وأدوارهم.
  Future<List<dynamic>> getTeam(int companyId) async {
    final res = await _get('/companies/$companyId/team');
    return res as List<dynamic>;
  }

  /// إضافة عضو (مستخدم مسجّل برقم هاتفه) بدور محدد. المالك فقط.
  Future<Map<String, dynamic>> addTeamMember(int companyId, {required String phone, required String role}) {
    return _post('/companies/$companyId/team/add', {
      'phone': phone,
      'role': role,
    }, useQueryParams: true);
  }

  /// تغيير دور عضو. المالك فقط.
  Future<Map<String, dynamic>> changeMemberRole(int companyId, {required int userId, required String role}) {
    return _post('/companies/$companyId/team/role', {
      'user_id': userId.toString(),
      'role': role,
    }, useQueryParams: true);
  }

  /// إزالة عضو من الشركة. المالك فقط.
  Future<Map<String, dynamic>> removeTeamMember(int companyId, {required int userId}) {
    return _post('/companies/$companyId/team/remove', {
      'user_id': userId.toString(),
    }, useQueryParams: true);
  }

  /// تنبيهات عملية: أصناف نافدة/منخفضة، عملاء مستحق لنا، موردون مستحق لهم.
  Future<Map<String, dynamic>> getNotifications(int companyId) async {
    return (await _get('/companies/$companyId/notifications', cacheKey: 'notifications'))
        as Map<String, dynamic>;
  }

  // ---------------------------------------------------------------- reports
  Future<Map<String, dynamic>> getTrialBalance(int companyId) async =>
      (await _get('/companies/$companyId/reports/trial-balance', cacheKey: 'trial_balance')) as Map<String, dynamic>;
  Future<Map<String, dynamic>> getBalanceSheet(int companyId) async =>
      (await _get('/companies/$companyId/reports/balance-sheet', cacheKey: 'balance_sheet')) as Map<String, dynamic>;
  Future<Map<String, dynamic>> getProfitAndLoss(int companyId) async =>
      (await _get('/companies/$companyId/reports/profit-and-loss', cacheKey: 'profit_and_loss')) as Map<String, dynamic>;

  // ------------------------------------------------- detailed reports (Phase 6)
  /// [period]: today | month | year (فترات سريعة). [byItem]: تجميع على أساس
  /// الصنف بالعدد والكمية والقيمة. كلها query params — الكاش يبقى بلا مفتاح
  /// ثابت حتى لا تختلط الفترات.
  Future<Map<String, dynamic>> getSalesReport(int companyId,
      {String? period, bool byItem = false}) async {
    final q = _reportQuery(period, byItem);
    return (await _get('/companies/$companyId/reports/sales$q',
        cacheKey: q.isEmpty ? 'sales_report' : null)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> getPurchasesReport(int companyId,
      {String? period, bool byItem = false}) async {
    final q = _reportQuery(period, byItem);
    return (await _get('/companies/$companyId/reports/purchases$q',
        cacheKey: q.isEmpty ? 'purchases_report' : null)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> getInventoryReport(int companyId) async =>
      (await _get('/companies/$companyId/reports/inventory', cacheKey: 'inventory_report')) as Map<String, dynamic>;

  Future<Map<String, dynamic>> getExpensesReport(int companyId, {String? period}) async {
    final q = _reportQuery(period, false);
    return (await _get('/companies/$companyId/reports/expenses$q',
        cacheKey: q.isEmpty ? 'expenses_report' : null)) as Map<String, dynamic>;
  }

  /// Query string مشترك لفترات التقارير السريعة والتجميع بالصنف.
  String _reportQuery(String? period, bool byItem) {
    final parts = <String>[
      if (period != null && period.isNotEmpty) 'period=$period',
      if (byItem) 'by_item=true',
    ];
    return parts.isEmpty ? '' : '?${parts.join('&')}';
  }

  // ------------------------------------------------- backup / restore (Phase 6)
  /// Downloads the full company backup JSON. Returns the raw bytes plus a
  /// friendly Arabic file name (from the server's RFC 5987 header when
  /// present).
  Future<BackupFile> downloadBackup() async {
    final res = await _send(() => http.get(
          Uri.parse('$baseUrl/companies/${AppSession.instance.companyId}/backup'),
          headers: _headers,
        ));
    _checkOk(res);
    String name = 'hesabatak-backup.json';
    final disposition = res.headers['content-disposition'];
    if (disposition != null) {
      final star = RegExp(r"filename\*=UTF-8''([^;]+)").firstMatch(disposition);
      if (star != null) {
        name = Uri.decodeComponent(star.group(1)!);
      }
    }
    return BackupFile(bytes: res.bodyBytes, fileName: name);
  }

  /// Downloads a PDF/Excel export of a report (بند 39/40).
  /// [fmt] is 'pdf' or 'excel'.
  Future<BackupFile> downloadExport({required String reportKey, required String fmt}) async {
    final cid = AppSession.instance.companyId;
    final res = await _send(() => http.get(
          Uri.parse('$baseUrl/companies/$cid/export/$reportKey')
              .replace(queryParameters: {'fmt': fmt}),
          headers: _headers,
        ));
    _checkOk(res);
    String name = 'hesabatak-$reportKey.${fmt == 'excel' ? 'xlsx' : 'pdf'}';
    final disposition = res.headers['content-disposition'];
    if (disposition != null) {
      final star = RegExp(r"filename\*=UTF-8''([^;]+)").firstMatch(disposition);
      if (star != null) {
        name = Uri.decodeComponent(star.group(1)!);
      }
    }
    return BackupFile(bytes: res.bodyBytes, fileName: name);
  }

  /// إشعار/شهادة خصم وفق قانون 91 لسنة 2005 (PDF).
  /// [docType] = sale (إشعار من العميل) | purchase (شهادة للمورد).
  /// تقرير داخلي: المصروفات غير المؤيدة بمستندات (موردين بدون فاتورة).
  Future<Map<String, dynamic>> getUndocumentedExpenses(int companyId,
      {String period = 'month'}) async {
    final res = await _get(
        '/companies/$companyId/reports/undocumented-expenses?period=$period');
    return res as Map<String, dynamic>;
  }

  Future<BackupFile> downloadUndocumentedExpenses(
      {String period = 'month', String fmt = 'xlsx'}) async {
    final cid = AppSession.instance.companyId;
    final res = await _send(() => http.get(
          Uri.parse(
              '$baseUrl/companies/$cid/reports/undocumented-expenses/export?period=$period&fmt=$fmt'),
          headers: _headers,
        ));
    _checkOk(res);
    String name = 'undocumented-expenses-$period.$fmt';
    final disposition = res.headers['content-disposition'];
    if (disposition != null) {
      final star = RegExp(r"filename\*=UTF-8''([^;]+)").firstMatch(disposition);
      if (star != null) {
        name = Uri.decodeComponent(star.group(1)!);
      }
    }
    return BackupFile(bytes: res.bodyBytes, fileName: name);
  }

  Future<BackupFile> downloadWithholdingNotice(int invoiceId,
      {required String docType}) async {
    final cid = AppSession.instance.companyId;
    final res = await _send(() => http.get(
          Uri.parse('$baseUrl/companies/$cid/withholding-notice/$docType/$invoiceId'),
          headers: _headers,
        ));
    _checkOk(res);
    String name = 'hesabatak-$docType-withholding-$invoiceId.pdf';
    final disposition = res.headers['content-disposition'];
    if (disposition != null) {
      final star = RegExp(r"filename\*=UTF-8''([^;]+)").firstMatch(disposition);
      if (star != null) {
        name = Uri.decodeComponent(star.group(1)!);
      }
    }
    return BackupFile(bytes: res.bodyBytes, fileName: name);
  }

  /// Restores a backup file (replace mode). [bytes] is the raw JSON file.
  Future<Map<String, dynamic>> restoreBackup(List<int> bytes) async {
    final res = await _send(() => http.post(
          Uri.parse('$baseUrl/companies/${AppSession.instance.companyId}/restore'),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: bytes,
        ));
    if (res.statusCode == 401) AppSession.instance.logout();
    if (res.statusCode >= 400) throw ApiException(res.statusCode, res.body);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  // ---------------------------------------------------------------- attachments (المرفقات)
  /// رفع مرفق (صورة/PDF) على عميل/مورد/فاتورة بيع/فاتورة شراء/دفعة.
  /// [ownerKind] أحد: customer, supplier, sale, purchase, payment.
  Future<Map<String, dynamic>> uploadAttachment({
    required String ownerKind,
    required int ownerId,
    required List<int> bytes,
    required String fileName,
    required String contentType,
  }) async {
    final cid = AppSession.instance.companyId;
    final uri = Uri.parse('$baseUrl/companies/$cid/attachments/$ownerKind/$ownerId');
    final req = http.MultipartRequest('POST', uri)
      ..headers.addAll(_headers)
      ..files.add(http.MultipartFile.fromBytes('file', bytes,
          filename: fileName, contentType: MediaType.parse(contentType)));
    final streamed = await req.send().timeout(const Duration(seconds: 60));
    final res = await http.Response.fromStream(streamed);
    _checkOk(res);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// قائمة مرفقات مستند معين (بدون محتوى الملف).
  Future<List<dynamic>> listAttachments(String ownerKind, int ownerId) async {
    final cid = AppSession.instance.companyId;
    final res = await _get('/companies/$cid/attachments/$ownerKind/$ownerId');
    return res as List<dynamic>;
  }

  /// تنزيل محتوى مرفق واحد (الملف الأصلي).
  Future<BackupFile> downloadAttachment(String ownerKind, int ownerId, int attachmentId) async {
    final cid = AppSession.instance.companyId;
    final res = await _send(() => http.get(
          Uri.parse('$baseUrl/companies/$cid/attachments/$ownerKind/$ownerId/$attachmentId'),
          headers: _headers,
        ));
    _checkOk(res);
    String name = 'attachment-$attachmentId';
    final disposition = res.headers['content-disposition'];
    if (disposition != null) {
      final star = RegExp(r"filename\*=UTF-8''([^;]+)").firstMatch(disposition);
      if (star != null) {
        name = Uri.decodeComponent(star.group(1)!);
      }
    }
    return BackupFile(bytes: res.bodyBytes, fileName: name);
  }

  /// حذف مرفق.
  Future<void> deleteAttachment(String ownerKind, int ownerId, int attachmentId) async {
    final cid = AppSession.instance.companyId;
    final res = await _send(() => http.delete(
          Uri.parse('$baseUrl/companies/$cid/attachments/$ownerKind/$ownerId/$attachmentId'),
          headers: _headers,
        ));
    _checkOk(res);
  }

  // ---------------------------------------------------------------- tax returns (0.9.8)
  /// حالة الإقرارات الأربعة لشهر معيّن (YYYY-MM).
  Future<Map<String, dynamic>> getTaxReturns(int companyId, String period) async {
    return (await _get('/companies/$companyId/tax-returns?period=$period'))
        as Map<String, dynamic>;
  }

  /// صفوف الإقرار كما ستُصدَّر + لوحة التحقق + المطابقة مع الدفاتر.
  Future<Map<String, dynamic>> getTaxReturnPreview(
      int companyId, String returnKey, String period) async {
    return (await _get('/companies/$companyId/tax-returns/$returnKey/preview?period=$period'))
        as Map<String, dynamic>;
  }

  /// تصدير Excel بنموذج المصلحة (يرفضه السيرفر لو فيه خطأ مانع).
  Future<BackupFile> exportTaxReturn({
    required String returnKey,
    required String period,
    bool fillComputed = false,
  }) async {
    final cid = AppSession.instance.companyId;
    final res = await _send(() => http.post(
          Uri.parse('$baseUrl/companies/$cid/tax-returns/$returnKey/export'
              '?period=$period&fill_computed=$fillComputed'),
          headers: _headers,
        ));
    _checkOk(res);
    return BackupFile(bytes: res.bodyBytes, fileName: '$returnKey-$period.xlsx');
  }

  /// CSV بترميز UTF-8 مع BOM — إكسل يفتح العربي.
  Future<BackupFile> exportTaxReturnCsv({
    required String returnKey,
    required String period,
    bool fillComputed = false,
  }) async {
    final cid = AppSession.instance.companyId;
    final res = await _send(() => http.post(
          Uri.parse('$baseUrl/companies/$cid/tax-returns/$returnKey/export-csv'
              '?period=$period&fill_computed=$fillComputed'),
          headers: _headers,
        ));
    _checkOk(res);
    return BackupFile(bytes: res.bodyBytes, fileName: '$returnKey-$period.csv');
  }

  /// نسخة PDF قابلة للطباعة من نفس صفوف الإقرار.
  Future<BackupFile> exportTaxReturnPdf({
    required String returnKey,
    required String period,
    bool fillComputed = false,
  }) async {
    final cid = AppSession.instance.companyId;
    final res = await _send(() => http.post(
          Uri.parse('$baseUrl/companies/$cid/tax-returns/$returnKey/export-pdf'
              '?period=$period&fill_computed=$fillComputed'),
          headers: _headers,
        ));
    _checkOk(res);
    return BackupFile(bytes: res.bodyBytes, fileName: '$returnKey-$period.pdf');
  }

  Future<Map<String, dynamic>> submitTaxReturn(String returnKey, String period) {
    final cid = AppSession.instance.companyId;
    return _post('/companies/$cid/tax-returns/$returnKey/submit',
        {'period': period}, useQueryParams: true);
  }

  Future<Map<String, dynamic>> unlockTaxReturn(String returnKey, String period) {
    final cid = AppSession.instance.companyId;
    return _post('/companies/$cid/tax-returns/$returnKey/unlock',
        {'period': period}, useQueryParams: true);
  }

  Future<Map<String, dynamic>> getTaxLookups(int companyId) async {
    return (await _get('/companies/$companyId/tax-lookups')) as Map<String, dynamic>;
  }

  // ---------------------------------------------------------------- payroll (0.9.8)
  Future<List<dynamic>> getEmployees(int companyId) async {
    return (await _get('/companies/$companyId/employees')) as List<dynamic>;
  }

  Future<Map<String, dynamic>> saveEmployee({
    required int companyId,
    int? employeeId,
    required Map<String, dynamic> body,
  }) async {
    final path = employeeId == null
        ? '/companies/$companyId/employees'
        : '/companies/$companyId/employees/$employeeId';
    return _requestJson(employeeId == null ? 'POST' : 'PUT', path, body);
  }

  Future<Map<String, dynamic>> getPayrollSettings(int companyId, int year) async {
    return (await _get('/companies/$companyId/payroll/settings/$year'))
        as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> savePayrollSettings(
      int companyId, int year, Map<String, dynamic> body) async {
    return _requestJson('PUT', '/companies/$companyId/payroll/settings/$year', body);
  }

  Future<List<dynamic>> getPayrollRuns(int companyId) async {
    return (await _get('/companies/$companyId/payroll/runs')) as List<dynamic>;
  }

  Future<Map<String, dynamic>> createPayrollRun(int companyId, String period) {
    return _post('/companies/$companyId/payroll/runs',
        {'period': period}, useQueryParams: true);
  }

  Future<Map<String, dynamic>> getPayrollRun(int companyId, int runId) async {
    return (await _get('/companies/$companyId/payroll/runs/$runId'))
        as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> updatePayrollLine({
    required int companyId,
    required int runId,
    required int lineId,
    required Map<String, dynamic> body,
  }) async {
    return _requestJson(
        'PUT', '/companies/$companyId/payroll/runs/$runId/lines/$lineId', body);
  }

  Future<Map<String, dynamic>> approvePayrollRun(int companyId, int runId) {
    return _post('/companies/$companyId/payroll/runs/$runId/approve', const {},
        useQueryParams: true);
  }

  Future<Map<String, dynamic>> payPayrollRun(int companyId, int runId,
      {String method = 'bank'}) {
    return _post('/companies/$companyId/payroll/runs/$runId/pay',
        {'method': method}, useQueryParams: true);
  }

  // ---------------------------------------------------------------- internals

  /// POST/PUT with a JSON body (the payroll and employee endpoints take
  /// structured payloads, unlike the query-param write endpoints above).
  Future<Map<String, dynamic>> _requestJson(
      String method, String path, Map<String, dynamic> body) async {
    final res = await _send(() async {
      final req = http.Request(method, Uri.parse('$baseUrl$path'));
      req.headers.addAll({..._headers, 'Content-Type': 'application/json'});
      req.body = jsonEncode(body);
      return http.Response.fromStream(await req.send());
    });
    _checkOk(res);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }
  /// تنزيل صفحة دلتا للقاعدة المحلية (Offline Phase B).
  ///
  /// عمدًا `cache: false`: صفحات المزامنة بتتخزن في جدول الصفوف بمؤشرها،
  /// ومش منطقي نرجع صفحة قديمة عند انقطاع الشبكة كأنها دلتا جديدة.
  Future<Map<String, dynamic>> syncPull(
    int companyId, {
    String cursor = '0',
    int limit = 100,
  }) async {
    final body = await _get(
      '/companies/$companyId/sync/pull?cursor=$cursor&limit=$limit',
      cache: false,
    );
    return body as Map<String, dynamic>;
  }

  Future<dynamic> _get(String path, {String? cacheKey, bool cache = true}) {
    if (kDebugMode) return _doGet(path, cacheKey: cacheKey, cache: cache);
    final key = '$path|${cacheKey ?? ''}|$cache';
    final existing = _inFlightGets[key];
    if (existing != null) return existing;
    final future = _doGet(path, cacheKey: cacheKey, cache: cache);
    _inFlightGets[key] = future;
    future.whenComplete(() => _inFlightGets.remove(key));
    return future;
  }

  Future<dynamic> _doGet(String path, {String? cacheKey, bool cache = true}) async {
    // Offline-first: every company-scoped GET is cached by its full path so
    // that ALL screens (not just a handful) can render their last-known data
    // when the device is offline. The explicit cacheKey (when given) is kept
    // but namespaced by the path to avoid cross-company cache leakage.
    final effectiveKey = !cache
        ? null
        : (cacheKey != null
            ? '$cacheKey|$path'
            : (path.startsWith('/companies/') ? path : null));
    try {
      final res = await _send(() => http.get(Uri.parse('$baseUrl$path'), headers: _headers));
      _checkOk(res);
      final decoded = jsonDecode(res.body);
      if (effectiveKey != null) {
        // Cache best-effort; never let a storage failure break the screen.
        // Lists are wrapped so the Map-only local store can hold them.
        try {
          if (decoded is Map<String, dynamic>) {
            await LocalStore.instance.saveCache(effectiveKey, decoded);
          } else if (decoded is List) {
            await LocalStore.instance.saveCache(effectiveKey, {'_list': decoded});
          }
        } catch (_) {}
      }
      return decoded;
    } on ApiNetworkException {
      if (effectiveKey != null) {
        final cached = await _readCacheOrThrow(effectiveKey);
        if (cached != null) {
          if (cached is Map<String, dynamic> && cached.containsKey('_list')) {
            return cached['_list'];
          }
          return cached;
        }
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>?> _readCacheOrThrow(String cacheKey) async {
    try {
      return await LocalStore.instance.readCache(cacheKey);
    } catch (_) {
      return null;
    }
  }

  /// The backend's write endpoints take their arguments as query params
  /// (FastAPI function parameters), not a JSON body — useQueryParams=true
  /// reflects that; it's true everywhere in this client except /auth/login,
  /// which needs a real form body for OAuth2PasswordRequestForm.
  ///
  /// ARCHITECTURE: writes are ONLINE-ONLY (the server's cloud database is the
  /// single source of truth; no offline mode at this stage). A network failure
  /// surfaces immediately so the user can retry — we never store accounting
  /// writes on the device. The only local write is draining a legacy queue
  /// left by older app versions, so data saved before this update is not lost.
  Future<Map<String, dynamic>> _post(String path, Map<String, String> params, {required bool useQueryParams}) async {
    return sendQueued(path, params);
  }

  /// POST بجسم JSON — يحتاجه «إلغاء الفاتورة» (سبب إلغاء + مستند جديد).
  /// الكتابة دي محاسبية بحتة: ما تتخزنش في الطابور أوفلاين (زي باقي الكتابات
  /// المصرفية: لازم رد السيرفر عشان المستند الجديد يظهر).
  Future<Map<String, dynamic>> _postJson(
      String path, Map<String, dynamic> body) async {
    try {
      final res = await _send(() => http.post(
            Uri.parse('$baseUrl$path'),
            headers: {..._headers, 'Content-Type': 'application/json'},
            body: jsonEncode(body),
          ));
      _checkOk(res);
      return jsonDecode(res.body) as Map<String, dynamic>;
    } on ApiNetworkException {
      rethrow;
    }
  }

  /// Sends one write immediately.
  ///
  /// OFFLINE-FIRST: a company write that fails at the network level is stored
  /// in the local queue and replayed automatically once the connection is back
  /// (see [SyncManager]). The caller gets `{'queued': true}` — screens already
  /// treat a missing id/number as "saved, will be uploaded later", so the form
  /// closes once and nothing is submitted twice.
  ///
  /// [allowQueue] is false while the queue itself is being drained, so a failed
  /// replay never re-queues the same operation.
  Future<Map<String, dynamic>> sendQueued(
    String path,
    Map<String, String> params, {
    bool allowQueue = true,
  }) async {
    try {
      final res = await _send(
        () => http.post(Uri.parse('$baseUrl$path').replace(queryParameters: params), headers: _headers),
      );
      _checkOk(res);
      return jsonDecode(res.body) as Map<String, dynamic>;
    } on ApiNetworkException {
      // Only authenticated company operations can be replayed later: register/
      // login need an immediate answer and have no session to upload with.
      if (allowQueue && path.startsWith('/companies/') && AppSession.instance.token != null) {
        await SyncManager.instance.enqueueOfflineWrite(path, params);
        // No ids: the operation will get its real number on the server during
        // the replay, and the UI already shows "سيُرفع تلقائيًا" for that case.
        return <String, dynamic>{'queued': true};
      }
      rethrow;
    }
  }

  /// Wraps every HTTP call with a timeout and one retry on network-level
  /// failures. Rethrows as [ApiNetworkException] so screens can show a single
  /// friendly "no connection" message instead of a stack of socket details.
  Future<http.Response> _send(
    Future<http.Response> Function() request, {
    Duration? timeout,
    bool allowRefresh = true,
  }) async {
    Object? lastError;
    for (var attempt = 1; attempt <= _maxAttempts; attempt++) {
      try {
        final res = await request().timeout(timeout ?? _timeout);
        // Base URL asleep (free tier): the proxy replies 502/503/504 while
        // the service boots. Wait a few seconds and retry once — the boot
        // usually finishes meanwhile.
        if (_coldStatuses.contains(res.statusCode) && attempt < _maxAttempts) {
          await Future.delayed(_coldPause);
          continue;
        }
        // Patch 11: access token قصير (30 دقيقة). أول 401 بنجرّب refresh
        // بصمت ونعيد الطلب مرة واحدة — لو الـ refresh نفسه فشل بسبب الشبكة
        // (مش رفض من السيرفر) ما بنسجّلش خروج أبدًا: بنرجّع خطأ شبكة.
        if (allowRefresh &&
            res.statusCode == 401 &&
            AppSession.instance.refreshToken != null) {
          _refreshOffline = false;
          final refreshed = await _refreshAccessToken();
          if (refreshed) {
            try {
              return await request().timeout(timeout ?? _timeout);
            } catch (e) {
              throw ApiNetworkException(e);
            }
          }
          if (_refreshOffline) throw ApiNetworkException(lastError);
        }
        return res;
      } catch (e) {
        // Only network-level failures reach here (HTTP statuses are checked
        // in _checkOk, after _send returns) — exactly what we want to retry.
        lastError = e;
        if (attempt < _maxAttempts) await Future.delayed(_coldPause);
      }
    }
    throw ApiNetworkException(lastError);
  }

  /// هل فشل آخر refresh بسبب الشبكة (offline)؟ — معناه ما نسجّلش خروج.
  bool _refreshOffline = false;

  /// تبديل refresh token بـ access token جديد (rotation). بيرجع false لو
  /// السيرفر رفض الجلسة، أو لو إحنا أوفلاين (وبيضبط [_refreshOffline]).
  Future<bool> _refreshAccessToken() async {
    final refresh = AppSession.instance.refreshToken;
    if (refresh == null || refresh.isEmpty) return false;
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/auth/refresh'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'refresh_token': refresh}),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return false;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final access = body['access_token']?.toString();
      if (access == null || access.isEmpty) return false;
      await AppSession.instance.updateSession(
        access: access,
        refreshToken: body['refresh_token']?.toString(),
      );
      return true;
    } catch (_) {
      // الشبكة قطعت (DNS/مهلة/سوكيت) — مش دليل إن الجلسة باطلة.
      _refreshOffline = true;
      return false;
    }
  }

  /// إرسال رسالة دعم/تواصل معنا.
  Future<Map<String, dynamic>> createSupportMessage({
    required int companyId,
    required String topic,
    required String message,
    required String replyChannel,
    String? replyContact,
    String? appVersion,
    String? platform,
  }) {
    return _post('/companies/$companyId/support/messages', {
      'topic': topic,
      'message': message,
      'reply_channel': replyChannel,
      if (replyContact != null && replyContact.trim().isNotEmpty)
        'reply_contact': replyContact.trim(),
      if (appVersion != null && appVersion.trim().isNotEmpty)
        'app_version': appVersion.trim(),
      if (platform != null && platform.trim().isNotEmpty)
        'platform': platform.trim(),
    }, useQueryParams: true);
  }

  // ------------------------------------------------------------ حساب/أدمن
  /// /auth/me — السيرفر هو اللي يقول هل الحساب أدمن منصة، وقيم الإيميل/
  /// الموبايل المؤكدة. ما بنخمّنش صلاحية من الاسم أبدًا (Patch 7).
  Future<Map<String, dynamic>> me() async =>
      await _get('/auth/me') as Map<String, dynamic>;

  Future<Map<String, dynamic>> verifyEmail({
    required String email,
    required String code,
  }) =>
      _postJson('/auth/verify-email', {'email': email, 'code': code});

  Future<Map<String, dynamic>> resendVerification(String email) =>
      _postJson('/auth/resend-verification', {'email': email});

  /// إكمال حساب قديم بدون إيميل/موبايل — مرة واحدة بدون قفل الحساب.
  Future<Map<String, dynamic>> completeProfile({
    required String email,
    required String phone,
  }) =>
      _post('/auth/complete-profile',
          {'email': email, 'phone': phone}, useQueryParams: true);

  // -------------------------------------------- «حسابي» (Patch 10)
  /// تغيير اسم العرض — الدخول يفضل بالموبايل/الإيميل.
  Future<Map<String, dynamic>> updateProfile(String fullName) =>
      _requestJson('PATCH', '/auth/profile', {'full_name': fullName});

  /// تغيير كلمة المرور — بيرجع توكن جديد للجهاز الحالي.
  Future<Map<String, dynamic>> changePassword({
    required String currentPassword,
    required String newPassword,
  }) =>
      _postJson('/auth/change-password', {
        'current_password': currentPassword,
        'new_password': newPassword,
      });

  /// تسجيل الخروج من كل الأجهزة — بيرجع توكن جديد للجهاز الحالي.
  Future<Map<String, dynamic>> logoutAll() =>
      _postJson('/auth/logout-all', const {});

  Future<Map<String, dynamic>> setup2fa() =>
      _postJson('/auth/2fa/setup', const {});

  Future<Map<String, dynamic>> enable2fa(String code) =>
      _postJson('/auth/2fa/enable', {'code': code});

  Future<Map<String, dynamic>> disable2fa(String password) =>
      _postJson('/auth/2fa/disable', {'password': password});

  /// أكواد استرداد جديدة (Patch 13) — كلمة المرور + كود TOTP حالي.
  /// القديمة بتتلغي، والأكواد الخام بترجع مرة واحدة بس.
  Future<Map<String, dynamic>> regenerateRecoveryCodes({
    required String password,
    required String code,
  }) =>
      _postJson('/auth/2fa/recovery-codes/regenerate', {
        'password': password,
        'code': code,
      });

  /// كود 2FA صحيح → توكن جلسة إدارة 15 دقيقة (محفوظ في الذاكرة فقط).
  Future<Map<String, dynamic>> openAdminSession(String code) async {
    final res = await _send(() => http.post(
          Uri.parse('$baseUrl/admin/session'),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: jsonEncode({'code': code}),
        ));
    _checkOk(res, logoutOn401: false);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final token = body['admin_session']?.toString();
    if (token != null && token.isNotEmpty) adminSessionToken = token;
    return body;
  }

  static void clearAdminSession() => adminSessionToken = null;

  // ------------------------------ لوحة الإدارة (أدمن المنصة فقط)
  /// كل مسارات /admin/* ترجع 404 لغير الأدمن — الشاشة ما تظهرش إلا لو
  /// isPlatformAdmin = true من /auth/me.
  Future<List<dynamic>> adminUsers() async =>
      await _get('/admin/users') as List<dynamic>;

  Future<Map<String, dynamic>> adminStats() async =>
      await _get('/admin/stats') as Map<String, dynamic>;

  Future<List<dynamic>> adminSupportMessages() async =>
      await _get('/admin/support/messages') as List<dynamic>;

  Future<int> adminSupportUnread() async {
    final body = await _get('/admin/support/unread-count') as Map<String, dynamic>;
    return (body['unread'] as num?)?.toInt() ?? 0;
  }

  Future<Map<String, dynamic>> adminSetSupportStatus(int id, String status) =>
      _post('/admin/support/messages/$id/status', {'status': status},
          useQueryParams: true);

  /// «حذف» من اللوحة = تعطيل + حذف مؤقت 30 يوم (مش حذف فوري للبيانات).
  Future<Map<String, dynamic>> adminDeleteUser(int id) async {
    final res = await _send(() => http.delete(
          Uri.parse('$baseUrl/admin/users/$id'),
          headers: _headers,
        ));
    _checkOk(res);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// معاينة الحذف النهائي: الشركات اللي هيتمسح بياناتها (مالك وحيد).
  Future<Map<String, dynamic>> adminPurgePreview(int id) async =>
      await _get('/admin/users/$id/delete-preview') as Map<String, dynamic>;

  /// حذف نهائي بعد تأكيد الإيميل (وأسماء الشركات لو هو مالكها الوحيد).
  Future<Map<String, dynamic>> adminPurgeUser(int id,
      {required String email, required List<String> companyNames}) =>
      _postJson('/admin/users/$id/purge', {
        'confirm_email': email,
        'company_names': companyNames,
      });

  void _checkOk(http.Response res, {bool logoutOn401 = true}) {
    if (res.statusCode == 401 && logoutOn401) {
      // Token missing/expired — drop the session so the UI falls back to
      // the login screen instead of showing a confusing generic error.
      AppSession.instance.logout();
    }
    if (res.statusCode >= 400) {
      // Never surface raw HTTP/technical errors to the user (spec §49) —
      // this exception is caught higher up and mapped to a friendly Arabic message.
      throw ApiException(res.statusCode, res.body);
    }
  }
}

/// A network-level failure (DNS, timeout, socket…) after retries. Screens
/// catch this and show one friendly message — never the raw exception.
class ApiNetworkException implements Exception {
  ApiNetworkException(this.cause);
  final Object? cause;
}


class ApiException implements Exception {
  ApiException(this.statusCode, this.body);
  final int statusCode;
  final String body;

  Map<String, dynamic>? get _detail {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['detail'] is Map) {
        return Map<String, dynamic>.from(decoded['detail'] as Map);
      }
    } catch (_) {}
    return null;
  }

  /// كود ثابت من السيرفر (admin_2fa_setup_required، admin_2fa_code_required،
  /// admin_fresh_login_required…) — الشاشات بتقرأه وتتصرف.
  String? get code => _detail?['code']?.toString();

  /// رسالة عربية جاهزة للعرض من السيرفر (لو موجودة).
  String? get serverMessage {
    final detail = _detail;
    if (detail != null) return detail['message']?.toString();
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['detail'] is String) {
        return decoded['detail'] as String;
      }
    } catch (_) {}
    return null;
  }
}

/// A downloaded backup: raw JSON bytes + a friendly (Arabic) file name.
class BackupFile {
  BackupFile({required this.bytes, required this.fileName});
  final List<int> bytes;
  final String fileName;
}

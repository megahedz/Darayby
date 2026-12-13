import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../../ui/attachment_field.dart';
import 'supplier_model.dart';
import 'supplier_statement_screen.dart';
import '../../ui/app_icons.dart';
import '../../ui/fancy.dart';
import '../../ui/skeleton_box.dart';

/// الموردون — نفس تصميم شاشة العملاء تمامًا (نظام موحد): زر إضافة أزرق،
/// بحث، ثم بطاقات (أيقونة + الاسم + الهاتف + الرصيد المستحق له).
class SuppliersScreen extends StatefulWidget {
  const SuppliersScreen({super.key});

  @override
  State<SuppliersScreen> createState() => _SuppliersScreenState();
}

class _SuppliersScreenState extends State<SuppliersScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  late Future<List<SupplierSummary>> _future;
  late Future<Map<int, double>> _balances;
  String _query = '';
  Timer? _searchTimer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    super.dispose();
  }

  void _load() {
    setState(() {
      _future = _api
          .getSuppliers(AppConfig.companyId)
          .then((list) => list.map((e) => SupplierSummary.fromJson(e as Map<String, dynamic>)).toList());
      // أرصدة اختيارية: فشلها ما يمنعش عرض قائمة الموردين.
      _balances = _api
          .getSupplierBalances(AppConfig.companyId)
          .catchError((_) => <int, double>{});
    });
  }

  Future<void> _openAddSupplierSheet() async {
    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => const AddSupplierSheet(),
    );
    if (created == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppHeader(title: 'الموردون', showBack: true, actions: [
        IconButton(
          tooltip: 'بحث',
          icon: Icon(AppIcons.search, color: AppColors.navy),
          onPressed: () {},
        ),
      ]),
      body: FutureBuilder<List<SupplierSummary>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SkeletonBox(height: 16, width: 220),
                  SizedBox(height: 8),
                  SkeletonBox(height: 16, width: 180),
                  SizedBox(height: 8),
                  SkeletonBox(height: 16, width: 200),
                ],
              ),
            );
          }
          if (snapshot.hasError) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('تعذر تحميل قائمة الموردين.',
                      style: TextStyle(color: AppColors.textSecondary)),
                  const SizedBox(height: 8),
                  GradientButton(onPressed: _load, child: const Text('إعادة المحاولة')),
                ],
              ),
            );
          }
          final all = snapshot.data!;
          return Column(
            children: [
              Padding(
                padding: PageContainer.paddingOf(context, top: 10, bottom: 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    GradientButton.icon(
                      onPressed: _openAddSupplierSheet,
                      icon: const Icon(AppIcons.addSquare, size: 20),
                      label: const Text('إضافة مورد'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      onChanged: (v) {
                        _searchTimer?.cancel();
                        _searchTimer = Timer(const Duration(milliseconds: 300), () {
                          if (mounted) setState(() => _query = v);
                        });
                      },
                      decoration: InputDecoration(
                        hintText: 'البحث عن مورد...',
                        prefixIcon: Icon(AppIcons.search, color: AppColors.textSecondary),
                        contentPadding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: FutureBuilder<Map<int, double>>(
                  future: _balances,
                  builder: (context, balSnap) {
                    final balances = balSnap.data ?? const <int, double>{};
                    final suppliers =
                        all.where((s) => _query.isEmpty || s.name.contains(_query)).toList();
                    if (suppliers.isEmpty) {
                      return Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            'لا يوجد موردون بعد. اضغط «إضافة مورد» لإضافة أول مورد.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: AppColors.textSecondary),
                          ),
                        ),
                      );
                    }
                    void open(SupplierSummary s) => Navigator.of(context).push(
                        MaterialPageRoute(
                            builder: (_) => SupplierStatementScreen(
                                supplierId: s.id, supplierName: s.name)));
                    // ديسكتوب: جدول حقيقي (اسم / بيانات الاتصال / الرصيد).
                    if (AppBreakpoints.isDesktop(context)) {
                      return RefreshIndicator(
                        onRefresh: () async => _load(),
                        color: AppColors.primary,
                        child: ListView(
                          padding: PageContainer.allOf(context),
                          children: [
                            AppDataTable(
                              columns: const [
                                ('المورد', 3),
                                ('بيانات الاتصال', 2),
                                ('الرصيد', 2),
                              ],
                              onTap: (i) => open(suppliers[i]),
                              rows: [
                                for (final s in suppliers)
                                  [
                                    Text(
                                      s.noInvoice
                                          ? '${s.name} · بدون فاتورة'
                                          : s.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                          color: AppColors.navy),
                                    ),
                                    Text(s.contactLine,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 13,
                                            color: AppColors.textSecondary)),
                                    Text(
                                      AppFmt.money(balances[s.id] ?? 0.0),
                                      textDirection: TextDirection.ltr,
                                      style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          color: (balances[s.id] ?? 0.0) > 0
                                              ? AppColors.red
                                              : AppColors.green),
                                    ),
                                  ],
                              ],
                            ),
                          ],
                        ),
                      );
                    }
                    return RefreshIndicator(
                      onRefresh: () async => _load(),
                      color: AppColors.primary,
                      child: ListView.separated(
                        padding: PageContainer.allOf(context),
                        itemCount: suppliers.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, i) {
                          final s = suppliers[i];
                          final balance = balances[s.id] ?? 0.0;
                          return SectionCard(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            child: AppListTile(
                              icon: s.noInvoice ? AppIcons.receipt : AppIcons.store,
                              title: s.noInvoice ? '${s.name} · بدون فاتورة' : s.name,
                              subtitle: s.contactLine,
                              trailingLabel: AppFmt.money(balance),
                              trailingColor: balance > 0 ? AppColors.red : AppColors.green,
                              onTap: () => open(s),
                            ),
                          );
                        },
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// نموذج إضافة مورد — عام لأنه يُستخدم أيضًا من شاشة فاتورة الشراء
/// (عشان المورد الجديد يظهر في القائمة فورًا من غير ما تخرج من الشاشة).
class AddSupplierSheet extends StatefulWidget {
  const AddSupplierSheet({super.key});

  @override
  State<AddSupplierSheet> createState() => _AddSupplierSheetState();
}

class _AddSupplierSheetState extends State<AddSupplierSheet> {
  /// registered = مسجل بفاتورة ضريبية، no_invoice = بيع بدون فاتورة.
  String _kind = 'registered';
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _addressController = TextEditingController();
  final _countryController = TextEditingController();
  final _taxIdController = TextEditingController();
  final _taxFileController = TextEditingController();
  final _nationalIdController = TextEditingController();
  final _notesController = TextEditingController();
  final _openingBalanceController = TextEditingController(text: '0');
  // البند 15.3: استثناءات المورد — أي واحد مفعّل يعني لا نخصم منه.
  bool _appliesAdvance = false;
  bool _hasForm8 = false;
  bool _saving = false;

  int? _createdId;
  bool _saved = false;

  Future<void> _save() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('من فضلك أدخل اسم المورد')));
      return;
    }
    setState(() => _saving = true);
    try {
      final res = await _api.createSupplier(
        companyId: AppConfig.companyId,
        name: name,
        phone: _phoneController.text.trim(),
        address: _addressController.text.trim(),
        country: _countryController.text.trim(),
        taxId: _kind == 'no_invoice' ? null : _taxIdController.text.trim(),
        taxRegNo: _kind == 'no_invoice' ? null : _taxIdController.text.trim(),
        taxFileNo: _kind == 'no_invoice' ? null : _taxFileController.text.trim(),
        nationalIdOrPassport: _nationalIdController.text.trim(),
        notes: _notesController.text.trim(),
        openingBalance: double.tryParse(_openingBalanceController.text.trim()) ?? 0,
        supplierKind: _kind,
        appliesAdvancePayments: _appliesAdvance,
        hasForm8: _hasForm8,
      );
      // اتحفظ على الجهاز بدون نت: مفيش id لسه، فبنقفل النموذج برسالة واضحة
      // بدل ما المستخدم يفتكره فشل ويعيد الإدخال فيتكرر المورد.
      if (res['queued'] == true) {
        if (mounted) {
          final messenger = ScaffoldMessenger.of(context);
          Navigator.of(context).pop(true);
          messenger.showSnackBar(const SnackBar(
              content: Text('تم حفظ المورد على الجهاز — سيُرفع تلقائيًا عند عودة الاتصال')));
        }
        return;
      }
      _createdId = res['id'] as int?;
      // بعد الحفظ: تحويل النموذج لوضع «إرفاق ملفات» على المورد الجديد.
      if (mounted && _createdId != null) setState(() => _saved = true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر حفظ المورد. حاول مرة أخرى.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // وضع ما بعد الحفظ: إرفاق ملفات على المورد الجديد ثم إغلاق.
    if (_saved && _createdId != null) {
      return Padding(
        padding: EdgeInsets.only(
            left: 20, right: 20, top: 20, bottom: MediaQuery.of(context).viewInsets.bottom + 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('تم حفظ المورد ✓',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.greenDark)),
            const SizedBox(height: 12),
            AttachmentField(ownerKind: 'supplier', ownerId: _createdId!),
            const SizedBox(height: 12),
            GradientButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('تم'),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('مورد جديد',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.navy)),
            const SizedBox(height: 14),
            Text('نوع المورد',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: ChoiceChip(
                    label: const Text('مسجل بفاتورة ضريبية', style: TextStyle(fontSize: 13)),
                    selected: _kind == 'registered',
                    onSelected: (_) => setState(() => _kind = 'registered'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ChoiceChip(
                    label: const Text('بدون فاتورة', style: TextStyle(fontSize: 13)),
                    selected: _kind == 'no_invoice',
                    onSelected: (_) => setState(() => _kind = 'no_invoice'),
                  ),
                ),
              ],
            ),
            if (_kind == 'no_invoice')
              Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(
                  'المشتريات من المورد ده بتتسجل مصروف غير مؤيد بمستندات '
                  'ومش بتدخل أي إقرار ضريبي.',
                  style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                ),
              ),
            const SizedBox(height: 8),
            TextField(controller: _nameController, decoration: const InputDecoration(labelText: 'اسم المورد')),
            const SizedBox(height: 12),
            TextField(
              controller: _phoneController,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(labelText: 'رقم الهاتف (اختياري)'),
            ),
            const SizedBox(height: 20),
            Text('بيانات إضافية (اختياري)',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.textSecondary)),
            const SizedBox(height: 10),
            TextField(
              controller: _addressController,
              decoration: const InputDecoration(
                labelText: 'العنوان',
                prefixIcon: Icon(AppIcons.location, size: 20),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _countryController,
              decoration: const InputDecoration(
                labelText: 'البلد',
                prefixIcon: Icon(AppIcons.globe, size: 20),
              ),
            ),
            const SizedBox(height: 12),
            if (_kind == 'registered') ...[
              TextField(
                controller: _taxIdController,
                decoration: const InputDecoration(
                  labelText: 'الرقم الضريبي',
                  prefixIcon: Icon(AppIcons.idCard, size: 20),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _taxFileController,
                decoration: const InputDecoration(
                  labelText: 'رقم الملف الضريبي',
                  prefixIcon: Icon(AppIcons.folderShared, size: 20),
                ),
              ),
              const SizedBox(height: 12),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _nationalIdController,
              decoration: const InputDecoration(
                labelText: 'الرقم القومي (للأفراد)',
                prefixIcon: Icon(AppIcons.userPin, size: 20),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _notesController,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'ملاحظات',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 16),
            Text('الخصم والإضافة',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.textSecondary)),
            SwitchListTile(
              value: _appliesAdvance,
              onChanged: (v) => setState(() => _appliesAdvance = v),
              contentPadding: EdgeInsets.zero,
              title: const Text('المورد مطبّق نظام الدفعات المقدمة',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              subtitle: Text(
                'لو مفعّل: ما بنخصمش من المورد ده.\n'
                'راجع المحاسب أو نص القانون.',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
            ),
            SwitchListTile(
              value: _hasForm8,
              onChanged: (v) => setState(() => _hasForm8 = v),
              contentPadding: EdgeInsets.zero,
              title: const Text('المورد مستخرج نموذج 8 تيسيرات',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              subtitle: Text(
                'لو مفعّل: ما بنخصمش من المورد ده.\n'
                'راجع المحاسب أو نص القانون.',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _openingBalanceController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'رصيد افتتاحي (إن وُجد)',
                helperText: 'المبلغ الذي كان مستحقًا له قبل استخدام التطبيق',
                suffixText: 'ج.م',
              ),
            ),
            const SizedBox(height: 20),
            GradientButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
  }
}

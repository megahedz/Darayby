import 'dart:async';
import 'package:flutter/material.dart';
import 'package:characters/characters.dart';
import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../../ui/attachment_field.dart';
import 'customer_model.dart';
import 'customer_statement_screen.dart';
import '../../ui/app_icons.dart';
import '../../ui/fancy.dart';
import '../../ui/skeleton_box.dart';

/// العملاء — كالمرجع: زر «+ إضافة عميل» أزرق بعرض الشاشة، ثم حقل البحث،
/// ثم قائمة العملاء (أيقونة شخص زرقاء + الاسم + الهاتف + الرصيد + سهم).
class CustomersScreen extends StatefulWidget {
  const CustomersScreen({super.key});

  @override
  State<CustomersScreen> createState() => _CustomersScreenState();
}

class _CustomersScreenState extends State<CustomersScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  late Future<List<CustomerSummary>> _future;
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
          .getCustomers(AppConfig.companyId)
          .then((list) => list.map((e) => CustomerSummary.fromJson(e as Map<String, dynamic>)).toList());
      // أرصدة اختيارية: فشلها ما يمنعش عرض قائمة العملاء.
      _balances = _api
          .getCustomerBalances(AppConfig.companyId)
          .catchError((_) => <int, double>{});
    });
  }

  Future<void> _openAddCustomerSheet() async {
    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => const AddCustomerSheet(),
    );
    if (created == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppHeader(title: 'العملاء', showBack: true, actions: [
        IconButton(
          tooltip: 'بحث',
          icon: Icon(AppIcons.search, color: AppColors.navy),
          onPressed: () {},
        ),
      ]),
      body: FutureBuilder<List<CustomerSummary>>(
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
                  Text('تعذر تحميل قائمة العملاء.',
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
                      onPressed: _openAddCustomerSheet,
                      icon: const Icon(AppIcons.userAdd, size: 20),
                      label: const Text('إضافة عميل'),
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
                        hintText: 'البحث عن عميل...',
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
                    final customers =
                        all.where((c) => _query.isEmpty || c.name.contains(_query)).toList();
                    if (customers.isEmpty) {
                      return Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            'لا يوجد عملاء بعد. اضغط «إضافة عميل» لإضافة أول عميل.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: AppColors.textSecondary),
                          ),
                        ),
                      );
                    }
                    void open(CustomerSummary c) => Navigator.of(context).push(
                        MaterialPageRoute(
                            builder: (_) => CustomerStatementScreen(
                                customerId: c.id, customerName: c.name)));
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
                                ('الاسم', 3),
                                ('بيانات الاتصال', 3),
                                ('الرصيد', 2),
                              ],
                              onTap: (i) => open(customers[i]),
                              rows: [
                                for (final c in customers)
                                  [
                                    Text(c.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                            color: AppColors.navy)),
                                    Text(c.contactLine,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 13,
                                            color: AppColors.textSecondary)),
                                    Text(
                                      AppFmt.money(balances[c.id] ?? 0.0),
                                      textDirection: TextDirection.ltr,
                                      style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          color: (balances[c.id] ?? 0.0) > 0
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
                        itemCount: customers.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, i) {
                          final c = customers[i];
                          final balance = balances[c.id] ?? 0.0;
                          return SectionCard(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            child: AppListTile(
                              icon: AppIcons.user,
                              title: c.name,
                              subtitle: c.contactLine,
                              trailingLabel: AppFmt.money(balance),
                              trailingColor: balance > 0 ? AppColors.red : AppColors.green,
                              onTap: () => open(c),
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

/// نافذة «إضافة عميل» — عامة عشان شاشة فاتورة البيع (وسند القبض)
/// تستخدمها بنفس زر الموردين في فاتورة الشراء (البند 3).
class AddCustomerSheet extends StatefulWidget {
  const AddCustomerSheet({super.key});

  @override
  State<AddCustomerSheet> createState() => _AddCustomerSheetState();
}

class _AddCustomerSheetState extends State<AddCustomerSheet> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _addressController = TextEditingController();
  final _countryController = TextEditingController();
  final _taxIdController = TextEditingController();
  // حقول الإقرارات الضريبية (مستندات المبيعات).
  final _taxFileController = TextEditingController();
  final _nationalIdController = TextEditingController();
  final _notesController = TextEditingController();
  final _openingBalanceController = TextEditingController(text: '0');
  bool _saving = false;

  int? _createdId;

  Future<void> _save() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('من فضلك أدخل اسم العميل')));
      return;
    }
    setState(() => _saving = true);
    try {
      final res = await _api.createCustomer(
        companyId: AppConfig.companyId,
        name: name,
        phone: _phoneController.text.trim(),
        address: _addressController.text.trim(),
        country: _countryController.text.trim(),
        taxId: _taxIdController.text.trim(),
        taxRegNo: _taxIdController.text.trim(),
        taxFileNo: _taxFileController.text.trim(),
        nationalIdOrPassport: _nationalIdController.text.trim(),
        notes: _notesController.text.trim(),
        openingBalance: double.tryParse(_openingBalanceController.text.trim()) ?? 0,
      );
      // اتحفظ على الجهاز بدون نت: مفيش id لسه، فبنقفل النموذج برسالة واضحة
      // بدل ما المستخدم يفتكره فشل ويعيد الإدخال فيتكرر العميل.
      if (res['queued'] == true) {
        if (mounted) {
          final messenger = ScaffoldMessenger.of(context);
          Navigator.of(context).pop(true);
          messenger.showSnackBar(const SnackBar(
              content: Text('تم حفظ العميل على الجهاز — سيُرفع تلقائيًا عند عودة الاتصال')));
        }
        return;
      }
      _createdId = res['id'] as int?;
      // بعد الحفظ: تحويل النموذج لوضع «إرفاق ملفات» على العميل الجديد.
      if (mounted && _createdId != null) setState(() => _saved = true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر حفظ العميل. حاول مرة أخرى.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  bool _saved = false;

  @override
  Widget build(BuildContext context) {
    // وضع ما بعد الحفظ: إرفاق ملفات على العميل الجديد ثم إغلاق.
    if (_saved && _createdId != null) {
      return Padding(
        padding: EdgeInsets.only(
            left: 20, right: 20, top: 20, bottom: MediaQuery.of(context).viewInsets.bottom + 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('تم حفظ العميل ✓',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.greenDark)),
            const SizedBox(height: 12),
            AttachmentField(ownerKind: 'customer', ownerId: _createdId!),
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
            Text('عميل جديد',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.navy)),
            const SizedBox(height: 16),
            TextField(controller: _nameController, decoration: const InputDecoration(labelText: 'اسم العميل')),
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
            TextField(
              controller: _nationalIdController,
              decoration: const InputDecoration(
                labelText: 'الرقم القومي (للأفراد)',
                helperText: '14 رقمًا — مطلوب لمستهلكي القطاع النهائي',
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
            const SizedBox(height: 20),
            TextField(
              controller: _openingBalanceController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'رصيد افتتاحي (إن وُجد)',
                helperText: 'المبلغ الذي كان عليه قبل استخدام التطبيق',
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

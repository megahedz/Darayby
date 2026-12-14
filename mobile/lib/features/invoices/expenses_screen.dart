import 'package:flutter/material.dart';
import '../../core/api_client.dart';
import '../../core/expense_types.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../../ui/app_icon_badge.dart';
import '../../ui/app_icons.dart';

/// المصروفات — ملخص إجمالي المصروفات + إضافة مصروف، ثم تقرير المصروفات
/// مجمّع على حساباته (من القيود مباشرة) في بطاقات النظام الموحد.
class ExpensesScreen extends StatefulWidget {
  ExpensesScreen({super.key});

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

/// حسابات المصروفات الجاهزة في دليل الحسابات (6900 = أخرى بدون تصنيف).
class _ExpenseAccount {
  _ExpenseAccount(this.code, this.name, this.icon, this.bg, this.fg);
  final String code;
  final String name;
  final IconData icon;
  final Color bg;
  final Color fg;
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);

  /// الشكل (أيقونة ولون) لكل نوع مصروف. البيانات نفسها (الأكواد والأسماء)
  /// من القائمة المشتركة في core/expense_types.dart، عشان شاشة المصروفات
  /// والإدخال السريع ما يعرضوش نوعين مختلفين لنفس المصروف.
  static (IconData, Color, Color) _styleFor(String code) {
    switch (code) {
      case '6100':
        return (AppIcons.company, AppColors.purpleTint, AppColors.purple);
      case '6200':
        return (AppIcons.bolt, AppColors.amberTint, AppColors.amber);
      case '6300':
        return (AppIcons.idCard, AppColors.blueTint, AppColors.primary);
      case '6400':
        return (AppIcons.suppliers, AppColors.tealTint, AppColors.teal);
      case '6500':
        return (AppIcons.wrench, AppColors.greyTint, AppColors.textSecondary);
      case '6600':
        return (AppIcons.campaign, AppColors.greenTint, AppColors.green);
      default:
        return (AppIcons.receipt, AppColors.redTint, AppColors.red);
    }
  }

  static _ExpenseAccount _accountFor(ExpenseType type) {
    final style = _styleFor(type.code);
    return _ExpenseAccount(type.code, type.name, style.$1, style.$2, style.$3);
  }

  static List<_ExpenseAccount> get _accounts =>
      expenseTypes.map(_accountFor).toList(growable: false);

  Map<String, dynamic>? _report;
  String _period = ''; // '' = كل الفترات | today | month | year

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final data = await _api.getExpensesReport(AppConfig.companyId,
          period: _period.isEmpty ? null : _period);
      if (!mounted) return;
      setState(() => _report = data);
    } catch (_) {
      if (!mounted) return;
      setState(() => _report = {'rows': [], 'total': '0.00'});
    }
  }

  Future<void> _addExpense() async {
    final picked = await showModalBottomSheet<_ExpenseAccount>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.all(14),
              child: Text('اختر نوع المصروف',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.navy)),
            ),
            for (final a in _accounts)
              ListTile(
                leading: AppIconBadge(icon: a.icon, tone: a.fg),
                title: Text(a.name),
                onTap: () => Navigator.of(ctx).pop(a),
              ),
            // «مصروف مخصص»: اسم حر — ينشئ حسابًا دائمًا في دليل الحسابات.
            ListTile(
              leading: AppIconBadge(
                  icon: AppIcons.edit, tone: AppIconTone.neutral),
              title: const Text('مصروف مخصص (اكتب الاسم)',
                  style: TextStyle(fontWeight: FontWeight.w700)),
              onTap: () => Navigator.of(ctx).pop(
                _ExpenseAccount('custom', 'مصروف مخصص', AppIcons.edit,
                    AppColors.greyTint, AppColors.navy),
              ),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;

    // نفس نموذج الإدخال السريع الموجود — لكن بحساب مصروف محدد.
    final isCustom = picked.code == 'custom';
    final amountController = TextEditingController();
    final labelController = TextEditingController();
    String method = 'cash';
    bool saving = false;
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
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(isCustom ? 'مصروف مخصص' : 'مصروف: ${picked.name}',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.navy)),
              const SizedBox(height: 14),
              if (isCustom) ...[
                TextField(
                  controller: labelController,
                  autofocus: true,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'اسم المصروف *',
                    hintText: 'مثال: اشتراكات إنترنت، شحن طلبات، ضيافة…',
                  ),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: amountController,
                autofocus: !isCustom,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'المبلغ', suffixText: 'ج.م'),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'cash', label: Text('خزينة')),
                        ButtonSegment(value: 'bank', label: Text('بنك')),
                      ],
                      selected: {method},
                      onSelectionChanged: (s) => setSheetState(() => method = s.first),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              GradientButton(
                onPressed: saving
                    ? null
                    : () async {
                        final amount = double.tryParse(amountController.text.trim());
                        if (amount == null || amount <= 0) {
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('من فضلك أدخل مبلغًا صحيحًا')));
                          return;
                        }
                        if (isCustom && labelController.text.trim().isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('اكتب اسم المصروف المخصص')));
                          return;
                        }
                        setSheetState(() => saving = true);
                        try {
                          await _api.postExpense(
                            companyId: AppConfig.companyId,
                            amount: amount,
                            method: method,
                            // المخصص يُنشئ حسابًا دائمًا على السيرفر باسمه الحر؛
                            // الجاهز يُرحّل على حسابه المعروف.
                            customLabel: isCustom ? labelController.text.trim() : null,
                            expenseAccountCode: isCustom ? null : picked.code,
                          );
                          if (sheetCtx.mounted) Navigator.of(sheetCtx).pop(true);
                        } catch (_) {
                          if (sheetCtx.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                                content: Text('تعذر حفظ المصروف. حاول مرة أخرى.')));
                          }
                        } finally {
                          setSheetState(() => saving = false);
                        }
                      },
                child: saving
                    ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('حفظ المصروف'),
              ),
            ],
          ),
        ),
      ),
    );
    if (ok == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final rows = (_report?['rows'] as List<dynamic>?) ?? const [];
    final total = double.tryParse(_report?['total'] as String? ?? '0') ?? 0;
    // تجميع الأرقام على حسابات الشاشة (كل الحسابات تظهر حتى الصفرية).
    final byCode = <String, double>{
      for (final r in rows) r['code'] as String: double.tryParse(r['amount'] as String? ?? '0') ?? 0,
    };

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppHeader(title: 'المصروفات', showBack: true),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.accentFill,
        foregroundColor: AppColors.onAccent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        onPressed: _addExpense,
        icon: const Icon(AppIcons.add),
        label: const Text('مصروف جديد'),
      ),
      body: RefreshIndicator(
        color: AppColors.primary,
        onRefresh: () async => _load(),
        child: ListView(
          padding: PageContainer.paddingOf(context, top: 16, bottom: 90),
          children: [
            // ===== فترة التقرير =====
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final (label, value) in const [
                    ('كل الفترات', ''),
                    ('اليوم', 'today'),
                    ('هذا الشهر', 'month'),
                    ('هذه السنة', 'year'),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: ChoiceChip(
                        label: Text(label, style: const TextStyle(fontSize: 12.5)),
                        selected: _period == value,
                        onSelected: (_) {
                          setState(() => _period = value);
                          _load();
                        },
                        selectedColor: AppColors.primary.withOpacity(.15),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 4),

            // ===== إجمالي المصروفات =====
            SectionCard(
              child: Row(
                children: [
                  AppIconBadge(
                      icon: AppIcons.cashBank, tone: AppIconTone.warning),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text('إجمالي المصروفات',
                        style: TextStyle(fontSize: 14, color: AppColors.textSecondary)),
                  ),
                  Text(AppFmt.money(total),
                      style: TextStyle(
                          fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.navy)),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // ===== المصروفات حسب النوع =====
            SectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SectionHeader('المصروفات حسب النوع'),
                  if (rows.isEmpty)
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Text('لا توجد مصروفات مسجلة بعد — اضغط «مصروف جديد» للبدء',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: AppColors.textSecondary, fontSize: 13)),
                    )
                  else ...[
                    for (final a in _accounts)
                      if ((byCode[a.code] ?? 0) > 0)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            children: [
                              AppIconBadge(icon: a.icon, tone: a.fg),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(a.name,
                                    style: TextStyle(
                                        fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.navy)),
                              ),
                              Text(AppFmt.money(byCode[a.code] ?? 0),
                                  style: TextStyle(
                                      fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.navy)),
                            ],
                          ),
                        ),
                    // المصروفات المخصصة (أكواد 67xx ينشئها المستخدم باسم حر).
                    for (final r in rows)
                      if ((r['code'] as String).startsWith('67'))
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            children: [
                              AppIconBadge(
                                  icon: AppIcons.edit, tone: AppIconTone.neutral),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(r['name_ar'] as String,
                                    style: TextStyle(
                                        fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.navy)),
                              ),
                              Text(AppFmt.money(double.tryParse(r['amount'] as String? ?? '0') ?? 0),
                                  style: TextStyle(
                                      fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.navy)),
                            ],
                          ),
                        ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

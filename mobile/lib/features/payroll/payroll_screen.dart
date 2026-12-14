import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../../ui/app_icon_badge.dart';
import '../../ui/app_icons.dart';
import '../../ui/fancy.dart';

/// نص أخضر غامق ثابت للزر الأبيض فوق الكارت الأخضر: في الوضعين الزر
/// خلفيته بيضاء، فلازم لون النص يفضل غامق ومقروء (accent الفاتح في
/// الوضع الداكن غير مقروء على الأبيض).
const _onWhiteAccent = Color(0xFF0F6E5C);

String _money(Object? raw) {
  final value = double.tryParse('$raw'.replaceAll(',', '')) ?? 0;
  return NumberFormat('#,##0.00', 'en').format(value);
}

/// «الأجور والمرتبات» — بطاقة الشهر الحالي، إجمالي الضريبة والتأمينات،
/// قائمة الموظفين، والوصول لكشف المرتبات وإقرار المرتبات والمعدلات.
/// البيانات متاحة للمالك والمحاسب فقط (السيرفر يرفض غيرهم).
class PayrollScreen extends StatefulWidget {
  const PayrollScreen({super.key, this.onOpenSection});

  final ValueChanged<String>? onOpenSection;

  @override
  State<PayrollScreen> createState() => _PayrollScreenState();
}

class _PayrollScreenState extends State<PayrollScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  List<dynamic> _employees = const [];
  List<dynamic> _runs = const [];
  Map<String, dynamic>? _settings;
  bool _loading = true;
  String? _error;

  String get _period => DateFormat('yyyy-MM').format(DateTime.now());

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final employees = await _api.getEmployees(AppConfig.companyId);
      final runs = await _api.getPayrollRuns(AppConfig.companyId);
      final settings =
          await _api.getPayrollSettings(AppConfig.companyId, DateTime.now().year);
      if (!mounted) return;
      setState(() {
        _employees = employees;
        _runs = runs;
        _settings = settings;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'بيانات المرتبات متاحة للمالك والمحاسب فقط، أو تعذر الاتصال.';
      });
    }
  }

  Map<String, dynamic>? get _currentRun {
    for (final r in _runs) {
      if (r is Map<String, dynamic> && r['period'] == _period) return r;
    }
    return null;
  }

  Future<void> _openRun(Map<String, dynamic> run) async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PayrollRunScreen(runId: run['id'] as int, period: run['period'] as String),
    ));
    _load();
  }

  Future<void> _createRun() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final run = await _api.createPayrollRun(AppConfig.companyId, _period);
      if (!mounted) return;
      await _openRun(run);
    } catch (_) {
      messenger.showSnackBar(const SnackBar(
          content: Text('تعذر إنشاء الكشف — تأكد إن فيه موظفين نشطين.')));
    }
  }

  Future<void> _editEmployee([Map<String, dynamic>? employee]) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => EmployeeSheet(employee: employee),
    );
    if (saved == true) _load();
  }

  Future<void> _openSettings() async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => PayrollSettingsSheet(settings: _settings ?? const {}),
    );
    if (saved == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final run = _currentRun;
    final unconfirmed = _settings != null && _settings!['confirmed_at'] == null;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppHeader(
        title: 'الأجور والمرتبات',
        showBack: true,
        actions: [
          IconButton(
            tooltip: 'معدلات السنة',
            onPressed: _openSettings,
            icon: const Icon(AppIcons.settingsTune, size: 20),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _editEmployee(),
        backgroundColor: AppColors.accentFill,
        foregroundColor: Colors.white,
        icon: const Icon(AppIcons.userAdd),
        label: const Text('موظف جديد'),
      ),
      body: _loading
          ? const Center(child: AppLoader())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(_error!,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppColors.muted)),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: PageContainer.paddingOf(context, top: 14, bottom: 90),
                    children: [
                      if (unconfirmed)
                        const Padding(
                          padding: EdgeInsets.only(bottom: 12),
                          child: _Banner(
                              text: 'المعدلات الافتراضية — راجعها قبل الاعتماد',
                              tone: PillTone.warn),
                        ),
                      _hero(run),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _Stat(
                              label: 'الموظفون',
                              value: '${_employees.length}',
                              icon: AppIcons.team,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _Stat(
                              label: 'ضريبة الشهر',
                              value: _money(run?['tax_total'] ?? 0),
                              icon: AppIcons.taxReturns,
                              hint: run == null ? 'لا يوجد كشف بعد' : null,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      const SectionHeader('الموظفون'),
                      SectionCard(
                        child: Column(
                          children: [
                            if (_employees.isEmpty)
                              Padding(
                                padding: EdgeInsets.symmetric(vertical: 14),
                                child: Text('لا يوجد موظفون بعد — أضف أول موظف.',
                                    style: TextStyle(color: AppColors.muted)),
                              ),
                            for (final e in _employees)
                              if (e is Map<String, dynamic>)
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(e['full_name'] as String? ?? '',
                                      style: const TextStyle(
                                          fontSize: 14, fontWeight: FontWeight.w600)),
                                  subtitle: Text(
                                      '${e['job_title'] ?? 'بدون مسمى'} · تأميني ${e['insurance_no'] ?? '—'}',
                                      style: TextStyle(
                                          fontSize: 12, color: AppColors.muted)),
                                  trailing: Icon(AppIcons.edit,
                                      size: 18, color: AppColors.muted),
                                  onTap: () => _editEmployee(e),
                                ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      const SectionHeader('كشوف المرتبات'),
                      for (final r in _runs)
                        if (r is Map<String, dynamic>)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(AppRadius.card),
                              onTap: () => _openRun(r),
                              child: SectionCard(
                                padding: const EdgeInsets.all(14),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text('كشف ${r['period']}',
                                              style: const TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w700)),
                                          const SizedBox(height: 2),
                                          Text('صافي ${_money(r['net_total'])} ج.م · ${r['lines']} موظف',
                                              style: TextStyle(
                                                  fontSize: 12, color: AppColors.muted)),
                                        ],
                                      ),
                                    ),
                                    StatusPill(
                                      (r['status'] as String? ?? 'draft') == 'draft'
                                          ? 'مسودة'
                                          : (r['status'] == 'paid' ? 'مدفوع' : 'معتمد'),
                                      tone: r['status'] == 'draft'
                                          ? PillTone.warn
                                          : (r['status'] == 'paid'
                                              ? PillTone.ok
                                              : PillTone.neutral),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      if (_runs.isEmpty)
                        SectionCard(
                          child: Text('لا توجد كشوف بعد.',
                              style: TextStyle(color: AppColors.muted)),
                        ),
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        onPressed: widget.onOpenSection == null
                            ? null
                            : () => widget.onOpenSection!('الإقرارات الضريبية'),
                        icon: const Icon(AppIcons.document, size: 20),
                        label: const Text('إقرار المرتبات (نموذج القطاع الخاص)'),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(46),
                          foregroundColor: AppColors.accent,
                          side: BorderSide(color: AppColors.accent, width: 1.4),
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }

  Widget _hero(Map<String, dynamic>? run) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.accentFill,
        borderRadius: BorderRadius.circular(AppRadius.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('كشف مرتبات $_period',
              style: const TextStyle(
                  fontSize: 13, color: Colors.white70, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(run == null ? 'لم يُنشأ بعد' : 'صافي ${_money(run['net_total'])} ج.م',
              style: const TextStyle(
                  fontSize: 22, color: Colors.white, fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          if (run == null)
            FilledButton.icon(
              onPressed: _createRun,
              icon: const Icon(AppIcons.add, size: 20),
              label: const Text('إنشاء كشف المرتبات'),
              style: const ButtonStyle(
                backgroundColor: WidgetStatePropertyAll(Colors.white),
                foregroundColor: WidgetStatePropertyAll(_onWhiteAccent),
                iconColor: WidgetStatePropertyAll(_onWhiteAccent),
                minimumSize: WidgetStatePropertyAll(Size(0, 44)),
              ),
            )
          else
            FilledButton.icon(
              onPressed: () => _openRun(run),
              icon: const Icon(AppIcons.arrowForward, size: 20),
              label: const Text('فتح الكشف'),
              style: const ButtonStyle(
                backgroundColor: WidgetStatePropertyAll(Colors.white),
                foregroundColor: WidgetStatePropertyAll(_onWhiteAccent),
                iconColor: WidgetStatePropertyAll(_onWhiteAccent),
                minimumSize: WidgetStatePropertyAll(Size(0, 44)),
              ),
            ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value, required this.icon, this.hint});
  final String label;
  final String value;
  final IconData icon;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          AppIconBadge(icon: icon, tone: AppIconTone.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
                const SizedBox(height: 2),
                Text(value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.text)),
                if (hint != null)
                  Text(hint!,
                      style: TextStyle(fontSize: 10.5, color: AppColors.muted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.tone});
  final String text;
  final PillTone tone;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (tone) {
      PillTone.ok => (AppColors.okBg, AppColors.okFg),
      PillTone.warn => (AppColors.warnBg, AppColors.warnFg),
      PillTone.neutral => (AppColors.neutralBg, AppColors.neutralFg),
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(AppRadius.ctl)),
      child: Text(text,
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: fg)),
    );
  }
}

/// تعريف موظف — الحقول التي يحتاجها إقرار المرتبات + هيكل الأجر الشهري.

/// بند من بنود هيكل الأجر: اسم ومبلغ/ساعات ونوع حساب وأعلام الضريبة والتأمينات.
class _Comp {
  _Comp({
    String name = 'بدل',
    String amount = '0',
    String hours = '0',
    this.calcKind = 'fixed',
    this.taxable = true,
    this.insurable = true,
    this.columnCode,
  })  : name = TextEditingController(text: name),
        amount = TextEditingController(text: amount),
        hours = TextEditingController(text: hours);

  final TextEditingController name;
  final TextEditingController amount;
  final TextEditingController hours;
  String calcKind;          // fixed / overtime / holiday
  bool taxable;
  bool insurable;
  String? columnCode;       // عمود الإقرار (AB..AY) — فاضي للمعفى

  void dispose() {
    name.dispose();
    amount.dispose();
    hours.dispose();
  }
}

/// البنود اللي طلبها صاحب العمل. المصدر الرسمي هو الخادم
/// (`/payroll/components/presets` ← backend/app/accounting/payroll_components.py)
/// والقائمة دي لازم تفضل مطابقة له.
const _presets = <(String, String?, bool, bool, String)>[
  ('مكافأة', 'AC', true, true, 'fixed'),
  ('بدل مواصلات', null, false, false, 'fixed'),
  ('بدل وجبات', 'AN', true, true, 'fixed'),
  ('بدل انتظام', 'AN', true, true, 'fixed'),
  ('بدل إجازة', 'AK', true, true, 'fixed'),
  ('ساعات عمل إضافي', 'AC', true, true, 'overtime'),
  ('ساعات يوم عطلة رسمية', 'AC', true, true, 'holiday'),
];

/// خيارات نوع البند — نفس قيم calc_kind في الخادم.
const _calcKindOptions = <(String, String)>[
  ('fixed', 'مبلغ ثابت'),
  ('overtime', 'ساعات إضافي'),
  ('holiday', 'ساعات عطلة'),
];

class EmployeeSheet extends StatefulWidget {
  const EmployeeSheet({super.key, this.employee});

  final Map<String, dynamic>? employee;

  @override
  State<EmployeeSheet> createState() => _EmployeeSheetState();
}

/// أكواد «معاملة الضريبة» المعروضة في القائمة — الأكواد اللي ليها اسم فقط.
const _treatmentCodes = <String>{'01', '02', '03', '04', '05'};

class _EmployeeSheetState extends State<EmployeeSheet> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  late final TextEditingController _name;
  late final TextEditingController _code;
  late final TextEditingController _nationalId;
  late final TextEditingController _phone;
  late final TextEditingController _job;
  late final TextEditingController _insuranceNo;
  late final TextEditingController _insuranceAmount;
  final List<_Comp> _components = [];
  String _nationality = '01';
  String _treatment = '01';
  String _uhi = '01';
  bool _insuranceOverride = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final e = widget.employee ?? const <String, dynamic>{};
    _name = TextEditingController(text: e['full_name'] as String? ?? '');
    _code = TextEditingController(text: e['code'] as String? ?? '');
    _nationalId = TextEditingController(text: e['national_id'] as String? ?? '');
    _phone = TextEditingController(text: e['phone'] as String? ?? '');
    _job = TextEditingController(text: e['job_title'] as String? ?? '');
    _insuranceNo = TextEditingController(text: e['insurance_no'] as String? ?? '');
    _insuranceOverride = e['insurance_override'] == true;
    final manual = e['insurance_override_amount'];
    _insuranceAmount = TextEditingController(text: manual == null ? '' : '$manual');
    _nationality = e['nationality_code'] as String? ?? '01';
    // المعالجات 06–08 اتشالت من القائمة (قرار المالك 14/12/2026) لأنها كانت
    // بلا اسم؛ موظف قديم متسجل بواحد منها بيفتح على 01 بدل ما القائمة تكسر.
    final storedTreatment = e['tax_treatment_code'] as String? ?? '01';
    _treatment = _treatmentCodes.contains(storedTreatment) ? storedTreatment : '01';
    _uhi = e['uhi_status'] as String? ?? '01';
    for (final c in (e['components'] as List<dynamic>? ?? const [])) {
      if (c is Map<String, dynamic>) {
        _components.add(_Comp(
          name: c['name_ar'] as String? ?? '',
          amount: '${c['amount'] ?? '0'}',
          hours: '${c['hours'] ?? '0'}',
          calcKind: c['calc_kind'] as String? ?? 'fixed',
          taxable: c['taxable'] != false,
          insurable: c['insurable'] != false,
          columnCode: c['column_code'] as String?,
        ));
      }
    }
    if (_components.isEmpty) {
      _components.add(_Comp(name: 'أجر أساسي', columnCode: 'AB'));
    }
  }

  @override
  void dispose() {
    for (final c in _components) {
      c.dispose();
    }
    _insuranceAmount.dispose();
    _name.dispose();
    _code.dispose();
    _nationalId.dispose();
    _phone.dispose();
    _job.dispose();
    _insuranceNo.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('اسم الموظف مطلوب')));
      return;
    }
    final id = _nationalId.text.trim();
    if (id.isNotEmpty && !(id.length == 14 && int.tryParse(id) != null)) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('الرقم القومي لازم يكون 14 رقمًا')));
      return;
    }
    final manualInsurance = _insuranceAmount.text.trim();
    if (_insuranceOverride &&
        (manualInsurance.isEmpty ||
            (double.tryParse(manualInsurance) ?? -1) < 0)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('اكتب مبلغ التأمينات اليدوي أو اقفل الخيار')));
      return;
    }
    setState(() => _saving = true);
    try {
      await _api.saveEmployee(
        companyId: AppConfig.companyId,
        employeeId: widget.employee?['id'] as int?,
        body: {
          'full_name': name,
          'code': _code.text.trim(),
          'nationality_code': _nationality,
          'national_id': id,
          'phone': _phone.text.trim(),
          'job_title': _job.text.trim(),
          'tax_treatment_code': _treatment,
          'uhi_status': _uhi,
          'insurance_no': _insuranceNo.text.trim(),
          'insurance_override': _insuranceOverride,
          'insurance_override_amount':
              _insuranceOverride ? manualInsurance : '',
          'components': [
            for (final c in _components)
              if (c.name.text.trim().isNotEmpty)
                {
                  'name_ar': c.name.text.trim(),
                  'kind': 'earning',
                  'column_code': c.columnCode,
                  'amount': c.calcKind == 'fixed'
                      ? (c.amount.text.trim().isEmpty
                          ? '0'
                          : c.amount.text.trim())
                      : '0',
                  'hours': c.calcKind == 'fixed'
                      ? '0'
                      : (c.hours.text.trim().isEmpty
                          ? '0'
                          : c.hours.text.trim()),
                  'taxable': c.taxable,
                  'insurable': c.insurable,
                  'calc_kind': c.calcKind,
                },
          ],
        },
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('تعذر حفظ الموظف. راجع البيانات وحاول مرة أخرى.')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.employee == null ? 'موظف جديد' : 'تعديل موظف',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 14),
            TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'اسم الموظف'),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _code,
                    decoration: const InputDecoration(labelText: 'كود الموظف'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _nationalId,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'الرقم القومي (14)'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _phone,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(labelText: 'الهاتف'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _job,
                    decoration: const InputDecoration(labelText: 'المسمى الوظيفي'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _insuranceNo,
              decoration: const InputDecoration(labelText: 'الرقم التأميني'),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              value: _nationality,
              decoration: const InputDecoration(labelText: 'الجنسية ونوع العقد'),
              items: const [
                DropdownMenuItem(value: '01', child: Text('01 مصري بعقد')),
                DropdownMenuItem(value: '02', child: Text('02 أجنبي بعقد')),
                DropdownMenuItem(value: '03', child: Text('03 مصري بدون عقد')),
                DropdownMenuItem(value: '04', child: Text('04 أجنبي بدون عقد')),
                DropdownMenuItem(value: '05', child: Text('05 مصري عمالة يومية')),
              ],
              onChanged: (v) => setState(() => _nationality = v ?? '01'),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              value: _treatment,
              decoration: const InputDecoration(labelText: 'معاملة الضريبة'),
              items: const [
                DropdownMenuItem(value: '01', child: Text('01 عمالة دائمة')),
                DropdownMenuItem(value: '02', child: Text('02 ضريبة قطعية 10%')),
                DropdownMenuItem(value: '03', child: Text('03 منتدبة/معارة')),
                DropdownMenuItem(value: '04', child: Text('04 ذوو احتياجات خاصة')),
                DropdownMenuItem(value: '05', child: Text('05 أمراض مزمنة')),
              ],
              onChanged: (v) => setState(() => _treatment = v ?? '01'),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              value: _uhi,
              decoration: const InputDecoration(labelText: 'التأمين الصحي الشامل'),
              items: const [
                DropdownMenuItem(value: '01', child: Text('01 خاضعة')),
                DropdownMenuItem(value: '02', child: Text('02 غير خاضعة')),
              ],
              onChanged: (v) => setState(() => _uhi = v ?? '01'),
            ),
            const SizedBox(height: 18),
            // التأمينات: حساب تلقائي أو مبلغ يدوي لكل موظف (Patch 23).
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _insuranceOverride,
              onChanged: (v) => setState(() => _insuranceOverride = v),
              title: const Text('تأمينات بمبلغ يدوي',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
              subtitle: Text(
                  'المبلغ ده هو اللي هيتخصم فعلًا وهيدخل وعاء الضريبة بدل حساب البرنامج.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
            ),
            if (_insuranceOverride)
              TextField(
                controller: _insuranceAmount,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'حصة العامل في التأمينات (ج.م شهريًا)'),
              ),
            const SizedBox(height: 18),
            Row(
              children: [
                const Expanded(
                  child: Text('هيكل الأجر الشهري',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                ),
                TextButton.icon(
                  onPressed: () => setState(() => _components.add(
                      _Comp(columnCode: _components.isEmpty ? 'AB' : 'AN'))),
                  icon: const Icon(AppIcons.add, size: 20),
                  label: const Text('بند'),
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final preset in _presets)
                  ActionChip(
                    label: Text(preset.$1,
                        style: const TextStyle(fontSize: 11.5)),
                    onPressed: () => setState(() => _components.add(_Comp(
                          name: preset.$1,
                          columnCode: preset.$2,
                          taxable: preset.$3,
                          insurable: preset.$4,
                          calcKind: preset.$5,
                        ))),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            for (var i = 0; i < _components.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: TextField(
                            controller: _components[i].name,
                            decoration: const InputDecoration(labelText: 'البند'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: DropdownButtonFormField<String>(
                            value: _components[i].calcKind,
                            isExpanded: true,
                            decoration: const InputDecoration(labelText: 'النوع'),
                            items: [
                              for (final option in _calcKindOptions)
                                DropdownMenuItem(
                                  value: option.$1,
                                  child: Text(option.$2,
                                      style: const TextStyle(fontSize: 12)),
                                ),
                            ],
                            onChanged: (v) => setState(
                                () => _components[i].calcKind = v ?? 'fixed'),
                          ),
                        ),
                        IconButton(
                          onPressed: _components.length == 1
                              ? null
                              : () => setState(() {
                                    _components[i].dispose();
                                    _components.removeAt(i);
                                  }),
                          icon: const Icon(AppIcons.delete, size: 20),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: _components[i].calcKind == 'fixed'
                              ? TextField(
                                  controller: _components[i].amount,
                                  keyboardType: TextInputType.number,
                                  decoration:
                                      const InputDecoration(labelText: 'المبلغ'),
                                )
                              : TextField(
                                  controller: _components[i].hours,
                                  keyboardType: TextInputType.number,
                                  decoration: const InputDecoration(
                                      labelText: 'عدد الساعات (المبلغ يتحسب)'),
                                ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            children: [
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                value: _components[i].taxable,
                                onChanged: (v) => setState(
                                    () => _components[i].taxable = v),
                                title: const Text('خاضع للضريبة',
                                    style: TextStyle(fontSize: 11.5)),
                              ),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                value: _components[i].insurable,
                                onChanged: (v) => setState(
                                    () => _components[i].insurable = v),
                                title: const Text('خاضع للتأمينات',
                                    style: TextStyle(fontSize: 11.5)),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            Text(
              'بنود الساعات: أجر الساعة = الأجر الثابت ÷ (أيام الشهر × ساعات اليوم)، '
              'وساعة الإضافي = أجر الساعة + 35% (قانون العمل 14/2025 م.121)، '
              'وساعة العطلة الرسمية = 3 أمثال أجر الساعة (م.129).',
              style: TextStyle(fontSize: 11.5, color: AppColors.muted),
            ),
            const SizedBox(height: 8),
            Text(
              'الحساب تقريبي لحين اعتماد معدلات السنة من الإعدادات.',
              style: TextStyle(fontSize: 11.5, color: AppColors.muted),
            ),
            const SizedBox(height: 12),
            GradientButton(
              onPressed: _saving ? null : _save,
              loading: _saving,
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
  }
}

/// معدلات السنة: الأجر التأميني، النسب، الإعفاء، الشرائح — قابلة للتعديل
/// وتُعتمد بزر واحد (حتى ذلك الحين تظهر لافتة «راجع المعدلات»).
class PayrollSettingsSheet extends StatefulWidget {
  const PayrollSettingsSheet({super.key, required this.settings});
  final Map<String, dynamic> settings;

  @override
  State<PayrollSettingsSheet> createState() => _PayrollSettingsSheetState();
}

class _PayrollSettingsSheetState extends State<PayrollSettingsSheet> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  late final Map<String, TextEditingController> _fields;
  bool _saving = false;

  static const _labels = <String, String>{
    'insurable_min': 'الحد الأدنى لأجر التأمين',
    'insurable_max': 'الحد الأقصى لأجر التأمين',
    'employee_si_rate': 'نسبة العامل في التأمينات %',
    'employer_si_rate': 'نسبة صاحب العمل %',
    'uhi_employee_rate': 'التأمين الصحي — العامل %',
    'uhi_employer_rate': 'التأمين الصحي — صاحب العمل %',
    'personal_exemption': 'الإعفاء الشخصي السنوي',
    'flat_tax_rate': 'نسبة الضريبة القطعية %',
    'overtime_day_premium': 'علاوة ساعة إضافي نهارًا % (ق. العمل 14/2025 م.121)',
    'overtime_night_premium': 'علاوة ساعة إضافي ليلًا % (م.121)',
    'holiday_premium': 'علاوة ساعة العطلة الرسمية % (م.129)',
    'work_days_per_month': 'أيام الشهر (لحساب أجر الساعة)',
    'work_hours_per_day': 'ساعات اليوم (لحساب أجر الساعة)',
  };

  @override
  void initState() {
    super.initState();
    _fields = {
      for (final key in _labels.keys)
        key: TextEditingController(text: '${widget.settings[key] ?? ''}'),
    };
  }

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save({bool confirm = false}) async {
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _api.savePayrollSettings(
        AppConfig.companyId,
        DateTime.now().year,
        {
          for (final entry in _fields.entries) entry.key: entry.value.text.trim(),
          if (confirm) 'confirm': true,
        },
      );
      if (mounted) Navigator.of(context).pop(true);
      messenger.showSnackBar(SnackBar(
          content: Text(confirm ? 'تم اعتماد معدلات السنة' : 'تم حفظ المعدلات')));
    } catch (_) {
      messenger.showSnackBar(
          const SnackBar(content: Text('تعذر حفظ المعدلات. حاول مرة أخرى.')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('معدلات ${DateTime.now().year}',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(
              'القيم الافتراضية من إعلان التأمينات — راجعها قبل الاعتماد.',
              style: TextStyle(fontSize: 12, color: AppColors.muted),
            ),
            const SizedBox(height: 14),
            for (final entry in _labels.entries) ...[
              TextField(
                controller: _fields[entry.key],
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: entry.value),
              ),
              const SizedBox(height: 10),
            ],
            GradientButton(
              onPressed: _saving ? null : () => _save(confirm: true),
              loading: _saving,
              child: const Text('اعتماد المعدلات'),
            ),
          ],
        ),
      ),
    );
  }
}

/// كشف المرتبات: سطر لكل موظف مع كل خطوة، تعديل أيام العمل في المسودة،
/// ثم اعتماد الكشف (يقيد القيد) وصرف المرتبات.
class PayrollRunScreen extends StatefulWidget {
  const PayrollRunScreen({super.key, required this.runId, required this.period});
  final int runId;
  final String period;

  @override
  State<PayrollRunScreen> createState() => _PayrollRunScreenState();
}

class _PayrollRunScreenState extends State<PayrollRunScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  Map<String, dynamic>? _run;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final run = await _api.getPayrollRun(AppConfig.companyId, widget.runId);
      if (!mounted) return;
      setState(() {
        _run = run;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _approve() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _api.approvePayrollRun(AppConfig.companyId, widget.runId);
      messenger.showSnackBar(const SnackBar(content: Text('تم اعتماد الكشف وترحيل القيد')));
      await _load();
    } catch (_) {
      messenger.showSnackBar(
          const SnackBar(content: Text('تعذر اعتماد الكشف. راجع البيانات.')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pay() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _api.payPayrollRun(AppConfig.companyId, widget.runId);
      messenger.showSnackBar(const SnackBar(content: Text('تم صرف المرتبات')));
      await _load();
    } catch (_) {
      messenger.showSnackBar(
          const SnackBar(content: Text('تعذر صرف المرتبات. حاول مرة أخرى.')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editDays(Map<String, dynamic> line) async {
    final controller = TextEditingController(text: '${line['days_worked'] ?? 30}');
    final days = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('أيام عمل ${line['employee_name'] ?? ''}'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'عدد الأيام (حتى 30)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء')),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(int.tryParse(controller.text.trim())),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (days == null) return;
    try {
      await _api.updatePayrollLine(
        companyId: AppConfig.companyId,
        runId: widget.runId,
        lineId: line['id'] as int,
        body: {'days_worked': days},
      );
      await _load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تعذر تعديل السطر.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final run = _run;
    final status = run?['status'] as String? ?? 'draft';
    final lines = (run?['lines'] as List<dynamic>?) ?? const [];
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppHeader(title: 'كشف مرتبات ${widget.period}', showBack: true),
      body: _loading
          ? const Center(child: AppLoader())
          : run == null
              ? const Center(child: Text('تعذر تحميل الكشف.'))
              : ListView(
                  padding: PageContainer.paddingOf(context, top: 14, bottom: 28),
                  children: [
                    SectionCard(
                      child: Row(
                        children: [
                          Expanded(child: _Cell('الإجمالي', _money(run['gross_total']))),
                          Expanded(child: _Cell('تأمينات العامل', _money(run['employee_si_total']))),
                          Expanded(child: _Cell('ضريبة', _money(run['tax_total']))),
                          Expanded(child: _Cell('الصافي', _money(run['net_total']))),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (final line in lines)
                      if (line is Map<String, dynamic>)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(AppRadius.card),
                            onTap: status == 'draft' ? () => _editDays(line) : null,
                            child: SectionCard(
                              padding: const EdgeInsets.all(13),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(line['employee_name'] as String? ?? '',
                                            style: const TextStyle(
                                                fontSize: 14, fontWeight: FontWeight.w700)),
                                      ),
                                      Text('${line['days_worked']} يوم',
                                          style: TextStyle(
                                              fontSize: 11.5, color: AppColors.muted)),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Row(
                                    children: [
                                      Expanded(child: _Cell('إجمالي', _money(line['gross']))),
                                      Expanded(child: _Cell('تأمينات', _money(line['employee_si']))),
                                      Expanded(child: _Cell('ضريبة', _money(line['tax']))),
                                      Expanded(child: _Cell('صافي', _money(line['net_pay']))),
                                    ],
                                  ),
                                  if (line['insurance_manual'] == true)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 6),
                                      child: Text(
                                        'تأمينات يدوية: ${_money(line['insurance_manual_amount'])} ج.م',
                                        style: TextStyle(
                                            fontSize: 11, color: AppColors.accent),
                                      ),
                                    ),
                                  if ((line['items'] as List<dynamic>? ?? const [])
                                      .isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 6),
                                      child: Text(
                                        [
                                          for (final item
                                              in (line['items'] as List<dynamic>))
                                            if (item is Map<String, dynamic>)
                                              '${item['name_ar']}: ${_money(item['amount'])}'
                                                  '${(item['calc_kind'] ?? 'fixed') == 'fixed' ? '' : ' (${_money(item['hours'])} ساعة)'}',
                                        ].join(' · '),
                                        style: TextStyle(
                                            fontSize: 10.5, color: AppColors.muted),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    const SizedBox(height: 10),
                    Text(
                      'الحساب تقريبي — الضريبة على أساس سنوي مع الإعفاء الشخصي وشرائح السنة.',
                      style: TextStyle(fontSize: 11.5, color: AppColors.muted),
                    ),
                    const SizedBox(height: 12),
                    if (status == 'draft')
                      GradientButton(
                        onPressed: _busy ? null : _approve,
                        loading: _busy,
                        child: const Text('اعتماد الكشف وترحيل القيد'),
                      )
                    else if (status == 'approved')
                      GradientButton(
                        onPressed: _busy ? null : _pay,
                        loading: _busy,
                        child: const Text('صرف المرتبات'),
                      )
                    else
                      const _Banner(text: 'تم صرف مرتبات هذا الشهر ✓', tone: PillTone.ok),
                  ],
                ),
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 11, color: AppColors.muted)),
        const SizedBox(height: 2),
        Text(value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
      ],
    );
  }
}

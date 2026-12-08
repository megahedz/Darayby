import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';

/// رأس المال والأرصدة الافتتاحية: تُجمع الأرصدة مرة واحدة عند بداية العمل
/// على البرنامج، ولا يُرحَّل أي قيد قديم. القيد يُعتمد فقط عندما يكون الفرق
/// صفرًا — والاعتماد يتم مرة واحدة (التعديل بعده بقيد عكس).
class CapitalScreen extends StatefulWidget {
  const CapitalScreen({super.key});

  @override
  State<CapitalScreen> createState() => _CapitalScreenState();
}

class _CapitalScreenState extends State<CapitalScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _capital = TextEditingController();
  final _cash = TextEditingController();
  final _bank = TextEditingController();
  final _customers = TextEditingController();
  final _inventory = TextEditingController();
  final _fixed = TextEditingController();
  final _suppliers = TextEditingController();

  DateTime _date = DateTime.now();
  String? _fixedAccount;
  List<Map<String, dynamic>> _fixedAccounts = const [];
  bool _loadingAccounts = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    for (final c in [_capital, _cash, _bank, _customers, _inventory, _fixed, _suppliers]) {
      c.addListener(() => setState(() {}));
    }
    _loadFixedAccounts();
  }

  Future<void> _loadFixedAccounts() async {
    try {
      final accounts = await _api.getAccounts(AppConfig.companyId);
      _fixedAccounts = accounts
          .cast<Map<String, dynamic>>()
          .where((a) =>
              (a['system_role'] as String? ?? '').startsWith('FA_') &&
              a['is_postable'] == true &&
              a['system_role'] != 'FA_LAND')
          .toList();
      if (_fixedAccounts.length == 1) {
        _fixedAccount = _fixedAccounts.first['code'] as String?;
      }
    } catch (_) {
      _fixedAccounts = const [];
    } finally {
      if (mounted) setState(() => _loadingAccounts = false);
    }
  }

  double _v(TextEditingController c) {
    final n = double.tryParse(c.text.trim().replaceAll(',', ''));
    return n == null || n < 0 ? 0 : n;
  }

  double get _assets =>
      _v(_cash) + _v(_bank) + _v(_customers) + _v(_inventory) + _v(_fixed);
  double get _liabilitiesAndEquity => _v(_suppliers) + _v(_capital);
  double get _difference => _assets - _liabilitiesAndEquity;

  String _fmt(double v) => AppFmt.money(v);

  bool get _canSave =>
      !_saving &&
      _difference.abs() < 0.005 &&
      _assets > 0 &&
      (_v(_fixed) == 0 || _fixedAccount != null);

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _api.postOpeningBalances(
        companyId: AppConfig.companyId,
        entryDate: _date.toIso8601String().substring(0, 10),
        cash: _v(_cash),
        bank: _v(_bank),
        customers: _v(_customers),
        inventory: _v(_inventory),
        fixedAssets: _v(_fixed),
        fixedAssetsAccount: _fixedAccount,
        suppliers: _v(_suppliers),
        capital: _v(_capital),
      );
      if (!mounted) return;
      messenger.showSnackBar(
          const SnackBar(content: Text('تم اعتماد الأرصدة الافتتاحية في قيد واحد')));
      HomeShell.refreshCurrent();
      Navigator.of(context).maybePop();
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(
          content: Text(e.statusCode == 400
              ? 'تعذر اعتماد الأرصدة — راجع البيانات والفرق.'
              : 'تعذر الحفظ. حاول مرة أخرى.')));
    } on ApiNetworkException {
      messenger.showSnackBar(const SnackBar(
          content: Text('تعذر الاتصال بالسيرفر. تأكد من اتصالك وحاول مرة أخرى.')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    for (final c in [_capital, _cash, _bank, _customers, _inventory, _fixed, _suppliers]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final balanced = _difference.abs() < 0.005 && _assets > 0;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: const AppHeader(title: 'رأس المال والأرصدة الافتتاحية', showBack: true),
      body: ListView(
        padding: PageContainer.paddingOf(context, top: 16, bottom: 100),
        children: [
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader('رأس المال وبداية العمل'),
                TextField(
                  controller: _capital,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'رأس مال المشروع (ج.م)',
                    prefixIcon: Icon(Icons.account_balance_wallet_rounded, size: 20),
                  ),
                ),
                const SizedBox(height: 12),
                InkWell(
                  onTap: _pickDate,
                  borderRadius: BorderRadius.circular(AppRadius.ctl),
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'تاريخ بداية العمل على البرنامج',
                      floatingLabelBehavior: FloatingLabelBehavior.always,
                      prefixIcon: Icon(Icons.calendar_today_rounded, size: 18),
                    ),
                    child: Text(_date.toIso8601String().substring(0, 10),
                        textDirection: TextDirection.ltr),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader('الأصول في أول المدة'),
                _moneyField(_cash, 'الخزينة'),
                const SizedBox(height: 10),
                _moneyField(_bank, 'البنك'),
                const SizedBox(height: 10),
                _moneyField(_customers, 'العملاء (مستحق لنا)'),
                const SizedBox(height: 10),
                _moneyField(_inventory, 'المخزون'),
                const SizedBox(height: 10),
                _moneyField(_fixed, 'الأصول الثابتة (صافي)'),
                if (_v(_fixed) > 0) ...[
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: _fixedAccount,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'حساب الأصول الثابتة'),
                    hint: Text(_loadingAccounts ? 'جارٍ التحميل…' : 'اختر الحساب'),
                    items: [
                      for (final a in _fixedAccounts)
                        DropdownMenuItem(
                          value: a['code'] as String,
                          child: Text('${a['code']} — ${a['name_ar']}',
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) => setState(() => _fixedAccount = v),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader('الخصوم وحقوق الملكية'),
                _moneyField(_suppliers, 'الموردون (مستحق علينا)'),
                const SizedBox(height: 14),
                const Divider(),
                const SizedBox(height: 10),
                _totalRow('إجمالي الأصول', _assets),
                const SizedBox(height: 6),
                _totalRow('إجمالي الخصوم وحقوق الملكية', _liabilitiesAndEquity),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: balanced ? AppColors.okBg : AppColors.warnBg,
                    borderRadius: BorderRadius.circular(AppRadius.ctl),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        balanced ? Icons.check_circle_rounded : Icons.info_rounded,
                        size: 18,
                        color: balanced ? AppColors.okFg : AppColors.warnFg,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _assets == 0
                              ? 'أدخل الأرصدة الافتتاحية للبدء'
                              : balanced
                                  ? 'الأرصدة متوازنة — الفرق 0.00 ج.م'
                                  : 'الفرق ${_fmt(_difference)} — عدّل رأس المال حتى يتوازن',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: balanced ? AppColors.okFg : AppColors.warnFg,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _canSave ? _save : null,
            child: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Text('اعتماد الأرصدة الافتتاحية'),
          ),
          const SizedBox(height: 8),
          const Text(
            'يُسجَّل قيد واحد فقط للأرصدة الافتتاحية. أي تعديل بعد الاعتماد يكون بقيد عكس، لا بالحذف.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, height: 1.6, color: AppColors.muted),
          ),
        ],
      ),
    );
  }

  Widget _moneyField(TextEditingController controller, String label) {
    return TextField(
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textDirection: TextDirection.ltr,
      decoration: InputDecoration(labelText: label, suffixText: 'ج.م'),
    );
  }

  Widget _totalRow(String label, double value) {
    return Row(
      children: [
        Expanded(
          child: Text(label,
              style: const TextStyle(fontSize: 13, color: AppColors.text2)),
        ),
        Text(_fmt(value),
            textDirection: TextDirection.ltr,
            style: const TextStyle(
                fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.text,
                fontFeatures: [FontFeature.tabularFigures()])),
      ],
    );
  }
}

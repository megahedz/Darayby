import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../../ui/app_icons.dart';
import '../../ui/fancy.dart';

/// الأرصدة الافتتاحية الموحدة: شاشة واحدة بأقسام (الأصول، الخصوم، حقوق
/// الملكية) بدل نموذج طويل واحد.
///
/// رأس المال التلقائي: البرنامج يحسب حقوق الملكية = الأصول − الخصوم، ويُرحّل
/// النقص على الأرباح المرحّلة. ولو أوقف المستخدم التلقائي وكتب رأس مال، فالفرق
/// يُرحَّل على الأرباح المرحّلة أيضًا ويظهر كسطر مستقل — عشان القيد يفضل متوازن
/// من غير ما يتخبى رقم في رأس المال.
///
/// القيد واحد فقط: بعد الاعتماد تُعرض حالة «مسجلة» ويُقفل النموذج، وأي تعديل
/// بعد كده يكون بقيد عكس لا بالحذف.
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
  /// سبب التصحيح — لازم قبل الحفظ عشان يتسجل في سجل التدقيق.
  final _reason = TextEditingController();

  DateTime _date = DateTime.now();
  String? _fixedAccount;
  List<Map<String, dynamic>> _fixedAccounts = const [];
  bool _loadingAccounts = true;
  bool _loadingStatus = true;
  bool _saving = false;

  bool _capitalAuto = true;
  bool _postDifference = false;
  bool _posted = false;
  /// وضع التصحيح (البند 20-2): النموذج اتفتح بالقيم المسجلة والحفظ بيعمل
  /// قيد عكس للقديم وقيد جديد في معاملة واحدة.
  bool _correcting = false;
  String? _postedDate;
  String _postedTotal = '0.00';

  @override
  void initState() {
    super.initState();
    for (final c in [
      _capital, _cash, _bank, _customers, _inventory, _fixed, _suppliers, _reason,
    ]) {
      c.addListener(() => setState(() {}));
    }
    _loadFixedAccounts();
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    try {
      final status = await _api.getOpeningBalances(AppConfig.companyId);
      if (!mounted) return;
      setState(() {
        _posted = status['posted'] == true;
        _postedDate = status['entry_date'] as String?;
        _postedTotal = status['total'] as String? ?? '0.00';
        if (_posted) _applyPostedValues(status);
      });
    } catch (_) {
      // الشاشة تفضل شغالة: المستخدم يقدر يحاول الاعتماد، والسيرفر بيرفض
      // التكرار بنفسه (قيد واحد فقط لكل شركة).
    } finally {
      if (mounted) setState(() => _loadingStatus = false);
    }
  }

  /// يعرض القيم المسجلة فعلًا في الحقول (كانت تفضل فاضية ومقفولة)، فالمستخدم
  /// يشوف اللي اتحفظ ويقدر يعدّله في وضع التصحيح.
  void _applyPostedValues(Map<String, dynamic> status) {
    final b = status['balances'];
    if (b is! Map) return;
    String text(Object? v) {
      final s = v?.toString() ?? '0';
      final n = double.tryParse(s);
      if (n == null) return '0';
      return n == n.roundToDouble()
          ? n.toStringAsFixed(0)
          : n.toStringAsFixed(2);
    }

    _cash.text = text(b['cash']);
    _bank.text = text(b['bank']);
    _customers.text = text(b['customers']);
    _inventory.text = text(b['inventory']);
    _fixed.text = text(b['fixed_assets']);
    _suppliers.text = text(b['suppliers']);
    final capital = double.tryParse(b['capital']?.toString() ?? '') ?? 0;
    final retained = double.tryParse(b['retained_difference']?.toString() ?? '') ?? 0;
    final fa = b['fixed_assets_account'] as String?;
    if (fa != null && fa.isNotEmpty) _fixedAccount = fa;
    // الحالة الوحيدة اللي مستحيل تتكرر يدويًا هي العجز في رأس المال التلقائي.
    _capitalAuto = retained < 0 && capital == 0;
    _capital.text = text(capital);
    _postDifference = !_capitalAuto && retained.abs() >= 0.005;
    final d = status['entry_date'] as String?;
    final parsed = d == null ? null : DateTime.tryParse(d);
    if (parsed != null) _date = parsed;
  }

  Future<void> _loadFixedAccounts() async {
    try {
      final accounts = await _api.getAccounts(AppConfig.companyId);
      _fixedAccounts = accounts
          .cast<Map<String, dynamic>>()
          .where((a) =>
              (a['system_role'] as String? ?? '').startsWith('FA_') &&
              a['is_postable'] == true)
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
  double get _liabilitiesAndEquity => _v(_suppliers) + _capitalValue;
  double get _capitalValue {
    if (_capitalAuto) {
      final net = _assets - _v(_suppliers);
      return net < 0 ? 0 : net;
    }
    return _v(_capital);
  }

  /// فرق الأرباح المرحّلة: موجب = ربح مرحّل دائن، سالب = خسارة مرحّلة مدين.
  double get _retainedDifference {
    if (_capitalAuto) {
      final net = _assets - _v(_suppliers);
      return net < 0 ? net : 0;
    }
    return _assets - _v(_suppliers) - _v(_capital);
  }

  double get _difference => _assets - _liabilitiesAndEquity;

  String _fmt(double v) => AppFmt.money(v);

  /// الفرق اليدوي لا يُرحَّل على الأرباح المرحّلة إلا بموافقة صريحة،
  /// والسيرفر يرفضه بدون `post_difference_to_retained`.
  bool get _differenceNeedsApproval =>
      !_capitalAuto && _difference.abs() >= 0.005;

  bool get _canSave =>
      !_saving &&
      !_posted &&
      _assets > 0 &&
      (!_correcting || _reason.text.trim().isNotEmpty) &&
      (_v(_fixed) == 0 || _fixedAccount != null) &&
      (!_differenceNeedsApproval || _postDifference);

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
    final correcting = _correcting;
    try {
      final date = _date.toIso8601String().substring(0, 10);
      if (correcting) {
        await _api.correctOpeningBalances(
          companyId: AppConfig.companyId,
          reason: _reason.text.trim(),
          entryDate: date,
          cash: _v(_cash),
          bank: _v(_bank),
          customers: _v(_customers),
          inventory: _v(_inventory),
          fixedAssets: _v(_fixed),
          fixedAssetsAccount: _fixedAccount,
          suppliers: _v(_suppliers),
          capital: _capitalAuto ? null : _v(_capital),
          capitalAuto: _capitalAuto,
          postDifferenceToRetained: !_capitalAuto && _postDifference,
        );
      } else {
        await _api.postOpeningBalances(
          companyId: AppConfig.companyId,
          entryDate: date,
          cash: _v(_cash),
          bank: _v(_bank),
          customers: _v(_customers),
          inventory: _v(_inventory),
          fixedAssets: _v(_fixed),
          fixedAssetsAccount: _fixedAccount,
          suppliers: _v(_suppliers),
          capital: _capitalAuto ? null : _v(_capital),
          capitalAuto: _capitalAuto,
          postDifferenceToRetained: !_capitalAuto && _postDifference,
        );
      }
      if (!mounted) return;
      setState(() {
        _posted = true;
        _correcting = false;
        _reason.clear();
      });
      messenger.showSnackBar(SnackBar(
          content: Text(correcting
              ? 'تم التصحيح: قيد عكس للقديم وقيد افتتاحي جديد'
              : 'تم اعتماد الأرصدة الافتتاحية في قيد واحد')));
      HomeShell.refreshCurrent();
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(
          content: Text(e.serverMessage ??
              (e.statusCode == 400
                  ? 'تعذر اعتماد الأرصدة — راجع البيانات والفرق.'
                  : 'تعذر الحفظ. حاول مرة أخرى.'))));
    } on ApiNetworkException {
      messenger.showSnackBar(const SnackBar(
          content: Text('تعذر الاتصال بالسيرفر. تأكد من اتصالك وحاول مرة أخرى.')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    for (final c in [
      _capital, _cash, _bank, _customers, _inventory, _fixed, _suppliers, _reason,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: const AppHeader(title: 'الأرصدة الافتتاحية', showBack: true),
      body: _loadingStatus
          ? const Center(child: AppLoader())
          : ListView(
              padding: PageContainer.paddingOf(context, top: 16, bottom: 100),
              children: [
                if (_posted) ...[
                  _postedCard(context),
                  const SizedBox(height: 14),
                ],
                if (_correcting) ...[
                  _correctionCard(),
                  const SizedBox(height: 14),
                ],
                _startCard(),
                const SizedBox(height: 14),
                _assetsCard(),
                const SizedBox(height: 14),
                _liabilitiesCard(),
                const SizedBox(height: 14),
                _previewCard(context),
                if (!_posted) ...[
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const Key('opening-save'),
                    onPressed: _canSave ? _save : null,
                    child: _saving
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : Text(_correcting
                            ? 'حفظ التصحيح'
                            : 'اعتماد الأرصدة الافتتاحية'),
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  'يُسجَّل قيد واحد فقط للأرصدة الافتتاحية، ولا يُرحَّل في فترة مقفولة. '
                  'أي تعديل بعد الاعتماد يكون بقيد عكس، لا بالحذف.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11.5, height: 1.6, color: AppColors.muted),
                ),
              ],
            ),
    );
  }

  Widget _postedCard(BuildContext context) {
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(AppIcons.verified, color: AppColors.okFg, size: 24),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('الأرصدة الافتتاحية مسجلة',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: AppColors.ink)),
                    const SizedBox(height: 2),
                    Text(
                        'تاريخ القيد ${_postedDate ?? ''} — الإجمالي $_postedTotal ج.م',
                        style: TextStyle(fontSize: 12, color: AppColors.text2)),
                    const SizedBox(height: 2),
                    Text(
                        'القيم دي هي المحفوظة في القيد. للتعديل استخدم «تصحيح الأرصدة الافتتاحية».',
                        style:
                            TextStyle(fontSize: 11.5, color: AppColors.muted)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const Key('opening-correct'),
            onPressed: _correcting
                ? null
                : () => setState(() {
                      _posted = false;
                      _correcting = true;
                    }),
            icon: const Icon(AppIcons.edit, size: 18),
            label: const Text('تصحيح الأرصدة الافتتاحية'),
          ),
        ],
      ),
    );
  }

  /// وضع التصحيح: القيد القديم بيتعكس أول ما تتحفظ القيم الجديدة، والسبب
  /// إلزامي عشان يتسجل في سجل التدقيق.
  Widget _correctionCard() {
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader('تصحيح الأرصدة الافتتاحية'),
          Text(
            'هيتعمل قيد عكس للقيد المسجل، وبعدين قيد افتتاحي جديد بالقيم اللي تحت — '
            'الاتنين في معاملة واحدة. عدّل القيم وسجّل السبب.',
            style: TextStyle(fontSize: 12, height: 1.6, color: AppColors.text2),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('opening-correction-reason'),
            controller: _reason,
            maxLines: 2,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              labelText: 'سبب التصحيح (إلزامي)',
              hintText: 'مثال: رصيد الخزينة الافتتاحي كان خطأ',
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              key: const Key('opening-correct-cancel'),
              onPressed: _saving
                  ? null
                  : () => setState(() {
                        _correcting = false;
                        _reason.clear();
                        _posted = true;
                        _loadStatus();
                      }),
              child: const Text('إلغاء التصحيح'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _startCard() {
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader('بداية العمل على البرنامج'),
          InkWell(
            onTap: _posted ? null : _pickDate,
            borderRadius: BorderRadius.circular(AppRadius.ctl),
            child: InputDecorator(
              decoration: const InputDecoration(
                labelText: 'تاريخ بداية العمل',
                floatingLabelBehavior: FloatingLabelBehavior.always,
                prefixIcon: Icon(AppIcons.calendar, size: 20),
              ),
              child: Text(_date.toIso8601String().substring(0, 10),
                  textDirection: TextDirection.ltr),
            ),
          ),
          const SizedBox(height: 6),
          SwitchListTile(
            key: const Key('opening-auto-capital'),
            contentPadding: EdgeInsets.zero,
            value: _capitalAuto,
            onChanged: _posted
                ? null
                : (v) => setState(() {
                      _capitalAuto = v;
                      _postDifference = false;
                    }),
            title: Text('احتساب رأس المال تلقائيًا',
                style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.text2)),
            subtitle: Text(
              'رأس المال = الأصول − الخصوم. أي عجز يُسجَّل خسارة مرحّلة.',
              style: TextStyle(fontSize: 11.5, color: AppColors.muted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _assetsCard() {
    return SectionCard(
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
              onChanged: _posted ? null : (v) => setState(() => _fixedAccount = v),
            ),
            Text(
              'لتسجيل كل أصل بفئته وعمره، استخدم شاشة الأصول الثابتة.',
              style: TextStyle(fontSize: 11, color: AppColors.muted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _liabilitiesCard() {
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader('الخصوم وحقوق الملكية'),
          _moneyField(_suppliers, 'الموردون (مستحق علينا)'),
          if (!_capitalAuto) ...[
            const SizedBox(height: 10),
            _moneyField(_capital, 'رأس المال (يدوي)'),
          ],
        ],
      ),
    );
  }

  Widget _previewCard(BuildContext context) {
    final balanced = _difference.abs() < 0.005 && _assets > 0;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader('المعاينة'),
          _totalRow('إجمالي الأصول', _assets),
          const SizedBox(height: 6),
          _totalRow('الخصوم (موردون)', _v(_suppliers)),
          const SizedBox(height: 6),
          _totalRow(_capitalAuto ? 'رأس المال التلقائي' : 'رأس المال', _capitalValue),
          if (_retainedDifference.abs() >= 0.005) ...[
            const SizedBox(height: 6),
            _totalRow(
                _retainedDifference < 0 ? 'خسارة مرحّلة' : 'ربح مرحّل',
                _retainedDifference.abs()),
          ],
          if (_differenceNeedsApproval) ...[
            const SizedBox(height: 4),
            CheckboxListTile(
              key: const Key('opening-post-difference'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _postDifference,
              onChanged: _posted
                  ? null
                  : (v) => setState(() => _postDifference = v ?? false),
              title: Text(
                'ترحيل الفرق ${_fmt(_difference)} على الأرباح المرحّلة',
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.text2),
              ),
              subtitle: Text(
                'بدون الترحيل لازم رأس المال يغطي الفرق بالظبط.',
                style: TextStyle(fontSize: 11, color: AppColors.muted),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _assets == 0 || balanced ? AppColors.okBg : AppColors.warnBg,
              borderRadius: BorderRadius.circular(AppRadius.ctl),
            ),
            child: Row(
              children: [
                Icon(
                  _assets == 0 || balanced
                      ? AppIcons.checkCircle
                      : AppIcons.info,
                  size: 18,
                  color: _assets == 0 || balanced ? AppColors.okFg : AppColors.warnFg,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _assets == 0
                        ? 'أدخل الأرصدة الافتتاحية للبدء'
                        : balanced
                            ? 'القيد متوازن — الفرق 0.00 ج.م'
                            : 'القيد غير متوازن — الفرق ${_fmt(_difference)}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: _assets == 0 || balanced
                          ? AppColors.okFg
                          : AppColors.warnFg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _moneyField(TextEditingController controller, String label) {
    return TextField(
      controller: controller,
      enabled: !_posted,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textDirection: TextDirection.ltr,
      decoration: InputDecoration(labelText: label, suffixText: 'ج.م'),
    );
  }

  Widget _totalRow(String label, double value) {
    return Row(
      children: [
        Expanded(
          child: Text(label, style: TextStyle(fontSize: 13, color: AppColors.text2)),
        ),
        Text(_fmt(value),
            textDirection: TextDirection.ltr,
            style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: AppColors.text,
                fontFeatures: [FontFeature.tabularFigures()])),
      ],
    );
  }
}

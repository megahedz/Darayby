import 'package:flutter/material.dart';
import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/company_features.dart';
import '../../core/session.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../auth/verify_email_sheet.dart';
import '../dashboard/dashboard_screen.dart' show showBackupSheet;
import '../home/home_shell.dart';
import 'account_screen.dart';
import 'team_screen.dart';
import 'theme_mode_section.dart';
import '../../ui/app_icon_badge.dart';
import '../../ui/app_icons.dart';
import '../../ui/fancy.dart';

/// الإعدادات — بيانات المشروع، إعدادات الضريبة والسنة المالية،
/// النسخ الاحتياطي والاستعادة، وتسجيل الخروج — بنفس نظام التصميم.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);

  final _name = TextEditingController();
  final _businessType = TextEditingController();
  final _vatRate = TextEditingController();
  final _taxCard = TextEditingController();
  bool _vatEnabled = false;
  bool _vatRegistered = false; // whether the company is VAT-registered
  bool _inventoryEnabled = false;
  /// قيمة المخزون الحالية (من السيرفر) — تُعرض قبل تأكيد الإيقاف.
  double _inventoryValue = 0;
  bool _inventoryOffConfirmed = false;
  bool _withholdingEnabled = false;
  // البند 4: دورية ض.ق.م + تعديلات 2025 + نموذج 8 تيسيرات + نظام الدفعات.
  // القيم دي بتتحكم في السلوك بس؛ المالك هو المسؤول عن اختيارها.
  bool _quarterlyVat = false;
  bool _amendments2025 = false;
  bool _form8Obtained = false;
  bool _advanceRegime = false;
  final _form8No = TextEditingController();
  final _form8Date = TextEditingController();
  int _fiscalStart = 1;

  bool _loading = true;
  bool _failed = false;
  bool _saving = false;

  // Phase 7: دور المستخدم يحدد ماذا يرى ويفعل في هذه الشاشة.
  String _role = 'staff';
  List<String> _permissions = const [];
  bool get _canManageSettings => _permissions.contains('manage_settings');
  bool get _isOwner => _role == 'owner';

  static const _months = <(String, int)>[
    ('يناير', 1), ('فبراير', 2), ('مارس', 3), ('أبريل', 4),
    ('مايو', 5), ('يونيو', 6), ('يوليو', 7), ('أغسطس', 8),
    ('سبتمبر', 9), ('أكتوبر', 10), ('نوفمبر', 11), ('ديسمبر', 12),
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool get _withholdingBlocked => _form8Obtained || _advanceRegime;

  String get _withholdingBlockReason => _form8Obtained
      ? 'استخرجت نموذج 8 — الخصم والإضافة بيتوقف على التحصيل من العملاء بس، '
          'وسداد الموردين بيفضل بيخصم عادي.'
      : 'نظام الدفعات مطبّق — الخصم والإضافة بيتوقف على التحصيل من العملاء بس، '
          'وسداد الموردين بيفضل بيخصم عادي.';

  /// تسجيل ض.ق.م: التفعيل يشغّل الضريبة ويظهر نسبة 14% افتراضيًا،
  /// والإلغاء بيسأل الأول وبيوقف احتساب الضريبة على الفواتير الجديدة بس.
  Future<void> _toggleVatRegistered(bool value) async {
    if (value) {
      setState(() {
        _vatRegistered = true;
        _vatEnabled = true;
        if (_vatRate.text.trim().isEmpty) _vatRate.text = '14';
      });
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('إلغاء تسجيل ض.ق.م؟'),
        content: const Text(
            'هتتوقف ضريبة القيمة المضافة على الفواتير الجديدة. الفواتير '
            'القديمة ما بتتغيرش.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('رجوع')),
          TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('إلغاء التسجيل')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _vatRegistered = false;
      _vatEnabled = false;
      _quarterlyVat = false;
    });
  }

  /// التسهيلات: التفعيل لشركة مسجلة بيفعّل الربع سنوي تلقائيًا (قابل للإلغاء).
  /// الإلغاء بيرجّع الربع سنوي والدفعات للتحكم اليدوي بدون مسح أي بيانات.
  void _setAmendments2025(bool value) {
    setState(() {
      _amendments2025 = value;
      if (value && _vatRegistered) _quarterlyVat = true;
      if (!value) _form8Obtained = false;
    });
  }

  /// نموذج 8 بيوقف الخصم على التحصيل من العملاء بس ويقفل نظام الدفعات.
  /// سداد الموردين بيفضل بيخصم عادي، فلاج الخصم العام ما بيتغيرش.
  void _setForm8Obtained(bool value) {
    setState(() {
      _form8Obtained = value;
      if (value) _advanceRegime = false;
    });
  }

  void _setAdvanceRegime(bool value) {
    setState(() {
      _advanceRegime = value;
      if (value) _withholdingEnabled = false;
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _businessType.dispose();
    _vatRate.dispose();
    _taxCard.dispose();
    _form8No.dispose();
    _form8Date.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final results = await Future.wait([
        _api.getSettings(AppConfig.companyId),
        _api.getMyMembership(AppConfig.companyId),
      ]);
      final s = results[0] as Map<String, dynamic>;
      final me = results[1] as Map<String, dynamic>;
      // تحديث حالة المخزون للتطبيق كله بعد أي حفظ/إعادة تحميل.
      CompanyFeatures.instance.applySettings(s);
      if (!mounted) return;
      setState(() {
        _name.text = s['name'] as String? ?? '';
        _businessType.text = s['business_type'] as String? ?? '';
        _vatEnabled = s['vat_enabled'] == true;
        _vatRegistered = s['vat_registered'] == true;
        _vatRate.text = s['vat_rate'] as String? ?? '14';
        _inventoryEnabled = s['inventory_enabled'] == true;
        _inventoryValue =
            double.tryParse(s['inventory_value']?.toString() ?? '') ?? 0;
        _inventoryOffConfirmed = false;
        _withholdingEnabled = s['withholding_enabled'] == true;
        _taxCard.text = s['tax_card_no'] as String? ?? '';
        _fiscalStart = (s['fiscal_year_start_month'] as num?)?.toInt() ?? 1;
        _quarterlyVat = s['vat_filing_frequency'] == 'quarterly';
        _amendments2025 = s['income_tax_amendments_2025'] == true;
        _form8Obtained = s['facilitation_form8_obtained'] == true;
        _advanceRegime = s['advance_payments_regime'] == true;
        _form8No.text = s['facilitation_form8_no'] as String? ?? '';
        _form8Date.text = s['facilitation_form8_date'] as String? ?? '';
        _role = me['role'] as String? ?? 'staff';
        _permissions = (me['permissions'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  /// تأكيد إيميل الحساب من جوه الإعدادات — نفس الحوار المشترك مع الدخول.
  Future<void> _verifyEmail() async {
    final email = AppSession.instance.userEmail;
    if (email == null || email.isEmpty) return;
    final ok = await showVerifyEmailDialog(context, email: email);
    if (!ok || !mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('تم تأكيد الإيميل')));
  }

  Future<void> _save() async {
    final rate = double.tryParse(_vatRate.text.trim());
    if (rate == null || rate < 0 || rate > 100) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('نسبة الضريبة يجب أن تكون بين 0 و 100')));
      return;
    }
    final form8Date = _form8Date.text.trim();
    if (form8Date.isNotEmpty &&
        !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(form8Date)) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تاريخ نموذج 8 بالشكل 2026-01-31')));
      return;
    }
    setState(() => _saving = true);
    try {
      await _api.updateSettings(
        AppConfig.companyId,
        name: _name.text,
        businessType: _businessType.text.trim().isEmpty ? null : _businessType.text.trim(),
        vatRegistered: _vatRegistered,
        vatEnabled: _vatEnabled,
        vatRate: rate,
        inventoryEnabled: _inventoryEnabled,
        catalogMode: !_inventoryEnabled,
        confirmInventoryOff: _inventoryOffConfirmed,
        fiscalYearStartMonth: _fiscalStart,
        taxCardNo: _taxCard.text.trim(),
        withholdingEnabled: _withholdingEnabled,
        vatFilingFrequency: _quarterlyVat ? 'quarterly' : 'monthly',
        incomeTaxAmendments2025: _amendments2025,
        facilitationForm8Obtained: _form8Obtained,
        facilitationForm8No: _form8No.text.trim(),
        // التاريخ اختياري — لو مكتوب ومش بصيغة YYYY-MM-DD بنرفض بدل ما
        // نخزّن تاريخًا مش مفهوم في نموذج المصلحة.
        facilitationForm8Date: _form8Date.text.trim().isEmpty
            ? null
            : _form8Date.text.trim(),
        advancePaymentsRegime: _advanceRegime,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('تم حفظ الإعدادات')));
      _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.serverMessage ?? 'تعذر حفظ الإعدادات. حاول مرة أخرى.')));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('تعذر حفظ الإعدادات. حاول مرة أخرى.')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// مفتاح «تفعيل المخزون» (البند 20-5): الإيقاف ومعاه رصيد بيسأل أول
  /// ويوضح قيمة المخزون؛ الإيقاف نفسه مش بيمسح أي حركة أو قيد.
  Future<void> _toggleInventory(bool value) async {
    if (value) {
      setState(() {
        _inventoryEnabled = true;
        _inventoryOffConfirmed = false;
      });
      return;
    }
    if (_inventoryValue > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('إيقاف المخزون؟'),
          content: Text(
            'قيمة المخزون الحالية ${AppFmt.money(_inventoryValue)} ج.م.\n'
            'إيقاف المخزون مش بيمسح أي صنف أو حركة أو قيد، بس الأرصدة '
            'والكميات مش هتظهر في القوائم والتقارير، وتقدر ترجّع التفعيل '
            'في أي وقت.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('أوقف المخزون'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      setState(() => _inventoryOffConfirmed = true);
    }
    setState(() => _inventoryEnabled = false);
  }

  @override
  Widget build(BuildContext context) {
    final session = AppSession.instance;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppHeader(title: 'الإعدادات', showBack: true),
      body: _loading
          ? const Center(child: AppLoader())
          : _failed
              ? _ErrorState(onRetry: _load)
              : RefreshIndicator(
                  color: AppColors.primary,
                  onRefresh: () async => _load(),
                  child: ListView(
                    padding: PageContainer.allOf(context, width: PageWidth.form),
                    children: [
                      // ===== بيانات المشروع =====
                      SectionCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                AppIconBadge(
                                    icon: AppIcons.store,
                                    tone: AppIconTone.info),
                                SizedBox(width: 10),
                                Text('بيانات المشروع',
                                    style: TextStyle(
                                        fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.navy)),
                              ],
                            ),
                            const SizedBox(height: 14),
                            // عمودان على الديسكتوب (حقول قصيرة) وعمود واحد
                            // على الموبايل — الحقول جوه عرض 720 بس.
                            FormGrid(
                              children: [
                                TextField(
                                  controller: _name,
                                  decoration: const InputDecoration(
                                      labelText: 'اسم المشروع', prefixIcon: Icon(AppIcons.idCard, size: 20)),
                                ),
                                TextField(
                                  controller: _businessType,
                                  decoration: const InputDecoration(
                                      labelText: 'نشاط المشروع', prefixIcon: Icon(AppIcons.category, size: 20)),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // ===== المخزون (تفعيل/إيقاف في أي وقت) =====
                      SectionCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SwitchListTile(
                              key: const Key('settings-inventory-toggle'),
                              contentPadding: EdgeInsets.zero,
                              value: _inventoryEnabled,
                              onChanged: _canManageSettings ? _toggleInventory : null,
                              title: Text('تفعيل المخزون',
                                  style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.navy)),
                              subtitle: Text(
                                _inventoryEnabled
                                    ? 'المخزون شغّال: كل بيع وشراء بيحرّك الكميات '
                                        'ومتوسط التكلفة في تقارير المخزون.'
                                    : 'المخزون متوقف: الأصناف بتفضل بتعريفها وسعرها، '
                                        'بدون كميات أو تقارير مخزون. آخر قيمة كانت '
                                        '${AppFmt.money(_inventoryValue)} ج.م.',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary),
                              ),
                            ),
                            Text(
                              'الكميات الافتتاحية بتتحدد من الجرد بعد التفعيل، '
                              'والقيود القديمة ما بتتأثرش بالإيقاف.',
                              style: TextStyle(
                                  fontSize: 11.5, color: AppColors.muted),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // ===== الإيميل وتأكيده =====
                      if ((session.userEmail ?? '').isNotEmpty)
                        SectionCard(
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: AppIconBadge(
                              icon: session.emailVerified
                                  ? AppIcons.emailRead
                                  : AppIcons.emailUnread,
                              tone: session.emailVerified
                                  ? AppIconTone.success
                                  : AppIconTone.info,
                            ),
                            title: Text(session.userEmail!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.navy)),
                            subtitle: Text(
                              session.emailVerified
                                  ? 'الإيميل متحقق — لوحة الإدارة متاحة للأدمن'
                                  : 'لسه مش متحقق — اكتب الكود اللي وصلك',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            trailing: session.emailVerified
                                ? const StatusPill('متأكد')
                                : TextButton(
                                    onPressed: _verifyEmail,
                                    child: const Text('أكّد الإيميل')),
                          ),
                        ),
                      if ((session.userEmail ?? '').isNotEmpty)
                        const SizedBox(height: 14),

                      // ===== فريق العمل (الإدارة للمالك فقط) =====
                      SectionCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: AppIconBadge(
                                  icon: AppIcons.team,
                                  tone: AppIconTone.success),
                              title: Text('فريق العمل',
                                  style: TextStyle(
                                      fontSize: 14.5, fontWeight: FontWeight.w700, color: AppColors.navy)),
                              subtitle: Text(
                                _isOwner
                                    ? 'أضف محاسبًا أو موظفًا وحدد صلاحياته'
                                    : 'عرض أعضاء المشروع وأدوارهم',
                                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                              ),
                              trailing: Icon(AppIcons.chevronLeft, color: AppColors.textSecondary),
                              onTap: () => Navigator.of(context)
                                  .push(MaterialPageRoute(builder: (_) => const TeamScreen())),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // ===== الضريبة (التعديل للمالك فقط) =====
                      SectionCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                AppIconBadge(
                                    icon: AppIcons.receipt,
                                    tone: AppIconTone.taxes),
                                SizedBox(width: 10),
                                Text('الضرائب',
                                    style: TextStyle(
                                        fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.navy)),
                              ],
                            ),
                            if (!_canManageSettings) ...[
                              const SizedBox(height: 8),
                              Text(
                                'عرض فقط — تعديل الإعدادات من صلاحيات مالك المشروع.',
                                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                              ),
                            ],
                            const SizedBox(height: 14),
                            // ===== الترتيب حسب الترابط =====
                            // 1) تسجيل ض.ق.م — أصل باقي قواعد الضريبة.
                            SwitchListTile(
                              value: _vatRegistered,
                              onChanged: _canManageSettings
                                  ? _toggleVatRegistered
                                  : null,
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                  'الشركة مسجلة في ضريبة القيمة المضافة',
                                  style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600)),
                              subtitle: Text(
                                'التسجيل بيشغّل ض.ق.م على الفواتير ويسمح '
                                'بالإقرار الربع سنوي.\n'
                                'راجع المحاسب أو نص القانون قبل التغيير.',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary),
                              ),
                            ),
                            if (_vatRegistered) ...[
                              const SizedBox(height: 12),
                              TextField(
                                controller: _vatRate,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                        decimal: true),
                                decoration: const InputDecoration(
                                    labelText: 'نسبة الضريبة %',
                                    suffixText: '%'),
                              ),
                              const SizedBox(height: 12),
                              SwitchListTile(
                                value: _vatEnabled,
                                onChanged: _canManageSettings
                                    ? (v) =>
                                        setState(() => _vatEnabled = v)
                                    : null,
                                contentPadding: EdgeInsets.zero,
                                title: const Text('تفعيل ضريبة القيمة المضافة',
                                    style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600)),
                                subtitle: Text(
                                  'تُحسب تلقائيًا على الفواتير.\n'
                                  'راجع المحاسب أو نص القانون قبل التغيير.',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: AppColors.textSecondary),
                                ),
                              ),
                            ],
                            const Divider(height: 22),
                            // 2) الخصم والإضافة — يتوقف على المبيعات بس مع
                            // نموذج 8 أو نظام الدفعات؛ المشتريات بتخصم عادي.
                            SwitchListTile(
                              value: _withholdingEnabled,
                              onChanged: _canManageSettings
                                  ? (v) => setState(
                                      () => _withholdingEnabled = v)
                                  : null,
                              contentPadding: EdgeInsets.zero,
                              title: const Text('تفعيل ضريبة الخصم',
                                  style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600)),
                              subtitle: Text(
                                _withholdingBlocked
                                    ? '$_withholdingBlockReason\n'
                                        'راجع المحاسب أو نص القانون قبل '
                                        'التغيير.'
                                    : '1% توريدات — 3% خدمات — 5% '
                                        'استشارات (قانون 91 لسنة 2005).\n'
                                        'التغيير يسري على السداد والتحصيل '
                                        'القادم، مش على القيود القديمة.\n'
                                        'راجع المحاسب أو نص القانون قبل '
                                        'التغيير.',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary),
                              ),
                            ),
                            if (_withholdingEnabled) ...[
                              TextField(
                                controller: _taxCard,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                    labelText: 'البطاقة الضريبية',
                                    hintText: 'الرقم الذي يظهر في إشعار الخصم',
                                    prefixIcon:
                                        Icon(AppIcons.card, size: 20)),
                              ),
                              const SizedBox(height: 12),
                            ],
                            const Divider(height: 22),
                            // 3) التسهيلات الضريبية — أصل قواعد 2025.
                            SwitchListTile(
                              value: _amendments2025,
                              onChanged: _canManageSettings && !_advanceRegime
                                  ? _setAmendments2025
                                  : null,
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                  'مشترك في نظام التسهيلات الضريبية '
                                  '(التيسيرات)',
                                  style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600)),
                              subtitle: Text(
                                _advanceRegime
                                    ? 'مقفول: نظام الدفعات مطبّق — الغِه '
                                        'أولًا، ما ينفعش الاتنين مع بعض.\n'
                                        'راجع المحاسب أو نص القانون قبل '
                                        'التغيير.'
                                    : 'راجع المحاسب أو نص القانون قبل '
                                        'التفعيل.',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary),
                              ),
                            ),
                            if (_amendments2025) ...[
                              if (_vatRegistered)
                                SwitchListTile(
                                  value: _quarterlyVat,
                                  onChanged: _canManageSettings
                                      ? (v) => setState(
                                          () => _quarterlyVat = v)
                                      : null,
                                  contentPadding: EdgeInsets.zero,
                                  title: const Text(
                                      'إقرار ض.ق.م ربع سنوي',
                                      style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600)),
                                  subtitle: Text(
                                    'مفعّل تلقائيًا مع التسهيلات — تقدر '
                                    'تلغيه يدويًا.\n'
                                    'ربع سنوي (Q1‑Q4) بدل الشهور؛ نموذج 41 '
                                    'والمرتبات بيفضلوا شهريين.\n'
                                    'راجع المحاسب أو نص القانون.',
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: AppColors.textSecondary),
                                  ),
                                )
                              else
                                Padding(
                                  padding:
                                      const EdgeInsets.only(bottom: 8),
                                  child: Text(
                                    'الإقرار الربع سنوي مش متاح لأن الشركة '
                                    'مش مسجلة في ض.ق.م.',
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: AppColors.textSecondary),
                                  ),
                                ),
                              SwitchListTile(
                                value: _form8Obtained,
                                onChanged: _canManageSettings
                                    ? _setForm8Obtained
                                    : null,
                                contentPadding: EdgeInsets.zero,
                                title: const Text(
                                    'استخرجت نموذج 8 تيسيرات',
                                    style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600)),
                                subtitle: Text(
                                  'لو مفعّل: الخصم والإضافة بيتوقف على '
                                  'التحصيل من العملاء بس — سداد الموردين '
                                  'بيفضل بيخصم عادي، ونظام الدفعات يتقفل.\n'
                                  'راجع المحاسب أو نص القانون قبل التفعيل.',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: AppColors.textSecondary),
                                ),
                              ),
                              if (_form8Obtained) ...[
                                TextField(
                                  controller: _form8No,
                                  decoration: const InputDecoration(
                                    labelText: 'رقم نموذج 8',
                                    hintText: 'مطلوب مع التفعيل',
                                  ),
                                ),
                                const SizedBox(height: 12),
                                TextField(
                                  controller: _form8Date,
                                  keyboardType: TextInputType.datetime,
                                  decoration: const InputDecoration(
                                    labelText: 'تاريخ النموذج (اختياري)',
                                    hintText: '2026-01-31',
                                  ),
                                ),
                                const SizedBox(height: 12),
                              ],
                            ],
                            const Divider(height: 22),
                            // 4) نظام الدفعات — ما ينفعش مع التسهيلات أبدًا.
                            SwitchListTile(
                              value: _advanceRegime,
                              onChanged: _canManageSettings && !_amendments2025
                                  ? _setAdvanceRegime
                                  : null,
                              contentPadding: EdgeInsets.zero,
                              title: const Text('مطبّق نظام الدفعات',
                                  style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600)),
                              subtitle: Text(
                                _form8Obtained
                                    ? 'لا ينطبق لأنك استخرجت نموذج 8.\n'
                                        'راجع المحاسب أو نص القانون.'
                                    : _amendments2025
                                        ? 'لا ينطبق مع نظام التسهيلات '
                                            'الضريبية.\n'
                                            'راجع المحاسب أو نص القانون.'
                                        : 'بيوقف الخصم والإضافة على '
                                            'التحصيل من العملاء بس — سداد '
                                            'الموردين بيفضل بيخصم عادي.\n'
                                            'راجع المحاسب أو نص القانون '
                                            'قبل التفعيل.',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary),
                              ),
                            ),
                            const Divider(height: 22),
                            Text('بداية السنة المالية',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary)),
                            if (!_vatRegistered)
                              Text(
                                  '(الشركة غير مسجلة في الضريبة — لن تُحسب '
                                  'الضرائب على الفواتير)',
                                  style: TextStyle(
                                      fontSize: 10,
                                      color: AppColors.textSecondary)),
                            const SizedBox(height: 6),
                            DropdownButtonFormField<int>(
                              value: _fiscalStart,
                              isDense: true,
                              items: _months
                                  .map((m) => DropdownMenuItem<int>(
                                      value: m.$2, child: Text(m.$1)))
                                  .toList(),
                              onChanged: (v) =>
                                  setState(() => _fiscalStart = v ?? 1),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // ===== حفظ =====
                      if (!_canManageSettings)
                        const SizedBox.shrink()
                      else
                        GradientButton.icon(
                        onPressed: _saving ? null : _save,
                        icon: _saving
                            ? const SizedBox(
                                height: 18, width: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            : const Icon(AppIcons.save, size: 20),
                        label: const Text('حفظ الإعدادات'),
                      ),
                      const SizedBox(height: 14),

                      // ===== تثبيت التطبيق (ويب فقط) =====
                      InstallAppCard(),
                      const SizedBox(height: 14),

                      // ===== المظهر (فاتح/داكن/تلقائي) =====
                      const ThemeModeSection(),
                      const SizedBox(height: 14),

                      // ===== النسخ الاحتياطي =====
                      SectionCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                AppIconBadge(
                                    icon: AppIcons.backup,
                                    tone: AppIconTone.taxes),
                                SizedBox(width: 10),
                                Expanded(
                                  child: Text('النسخ الاحتياطي والاستعادة',
                                      style: TextStyle(
                                          fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.navy)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'خذ نسخة كاملة من بيانات مشروعك في ملف واحد، أو استعد نسخة سابقة.',
                              style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                            ),
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              onPressed: () => showBackupSheet(context),
                              icon: const Icon(AppIcons.backup, size: 20),
                              label: const Text('إدارة النسخة الاحتياطية'),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // ===== الحساب =====
                      SectionCard(
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          onTap: () => Navigator.of(context).push(
                              MaterialPageRoute(builder: (_) => const AccountScreen())),
                          leading: AppIconBadge(
                              icon: AppIcons.user, tone: AppIconTone.info),
                          title: Text(session.userName ?? 'مستخدم',
                              style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.navy)),
                          subtitle: Text(
                            session.userEmail != null && session.userEmail!.isNotEmpty
                                ? session.userEmail!
                                : (session.companyName ?? ''),
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: AppConfig.appVersion.isEmpty
                              ? null
                              : Text('إصدار ${AppConfig.appVersion}',
                                  style: TextStyle(fontSize: 11, color: AppColors.textSecondary)),
                        ),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () => AppSession.instance.logout(),
                        icon: const Icon(AppIcons.logout, size: 20),
                        label: const Text('تسجيل الخروج'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.red,
                          side: BorderSide(color: AppColors.red),
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('تعذر تحميل الإعدادات. تأكد من الاتصال وحاول مرة أخرى.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary)),
          const SizedBox(height: 12),
          GradientButton(onPressed: onRetry, child: const Text('إعادة المحاولة')),
        ],
      ),
    );
  }
}

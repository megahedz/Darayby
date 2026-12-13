import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/company_features.dart';
import '../../core/session.dart';
import '../../ui/page_layout.dart';
import '../../ui/motion.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../reports/export_service.dart';
import 'dashboard_model.dart';
import '../../ui/app_icon_badge.dart';
import '../../ui/app_icons.dart';
import '../../ui/fancy.dart';

/// الرئيسية حسب مواصفة الواجهة: تحية، بطاقة صافي الربح باللون الأساسي،
/// أربع بطاقات أرقام، تذكير بالإقرار الضريبي، ثم آخر العمليات.
class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  late Future<DashboardData> _future;

  DateTime? _periodStart;
  static const _periods = <(String, int?)>[
    ('هذا الشهر', null),
    ('آخر 3 أشهر', 3),
    ('آخر 6 أشهر', 6),
    ('هذا العام', 12),
  ];
  String _periodLabel = 'هذا الشهر';

  @override
  void initState() {
    super.initState();
    _load();
    HomeShell.onSectionRefresh = (_) => _reload();
  }

  void _load() {
    setState(() {
      _future = _api
          .getDashboard(AppConfig.companyId, periodStart: _periodStart)
          .then(DashboardData.fromJson);
    });
  }

  void _reload() => _load();

  Future<void> _pickPeriod() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (label, _) in _periods)
              ListTile(
                title: Text(label, textAlign: TextAlign.center),
                trailing:
                    label == _periodLabel ? Icon(AppIcons.check, color: AppColors.accent) : null,
                onTap: () => Navigator.of(ctx).pop(label),
              ),
          ],
        ),
      ),
    );
    if (picked == null || picked == _periodLabel) return;
    final months = _periods.firstWhere((p) => p.$1 == picked).$2;
    setState(() {
      _periodLabel = picked;
      _periodStart = months == null ? null : _monthsAgo(months);
    });
    _load();
  }

  static DateTime _monthsAgo(int n) {
    final now = DateTime.now();
    var m = now.month - n + 1, y = now.year;
    while (m <= 0) {
      m += 12;
      y -= 1;
    }
    return DateTime(y, m, 1);
  }

  @override
  Widget build(BuildContext context) {
    final userName = AppSession.instance.userName ?? '';
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: const AppHeader(title: 'ضرايبي', showBell: true),
      body: FutureBuilder<DashboardData>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: AppLoader());
          }
          if (snapshot.hasError) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('تعذر تحميل البيانات. تأكد من الاتصال وحاول مرة أخرى.',
                      style: TextStyle(color: AppColors.muted)),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: _reload, child: const Text('إعادة المحاولة')),
                ],
              ),
            );
          }
          final data = snapshot.data!;
          return RefreshIndicator(
            onRefresh: () async => _reload(),
            color: AppColors.accent,
            child: ListView(
              padding: PageContainer.allOf(context) +
                  EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
              children: [
                Text(
                  userName.isEmpty ? 'أهلاً بك' : 'أهلاً يا ${userName.split(' ').first}',
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: AppColors.text),
                ),
                const SizedBox(height: 2),
                Text(
                  AppSession.instance.companyName ?? '',
                  style: TextStyle(fontSize: 12.5, color: AppColors.muted),
                ),
                const SizedBox(height: 16),
                Reveal(
                  child: _ProfitHero(
                    data: data,
                    periodLabel: _periodLabel,
                    onTapPeriod: _pickPeriod,
                  ),
                ),
                const SizedBox(height: 14),
                _KpiGrid(data: data),
                const SizedBox(height: 14),
                Reveal(index: 5, child: _InsightsGrid(data: data)),
                const SizedBox(height: 14),
                Reveal(index: 6, child: _LowerGrid(data: data)),
                const SizedBox(height: 8),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// وسط الرئيسية: حركة المبيعات آخر 6 أشهر + أفضل الأصناف، ثم تنبيه
/// الأصناف التي وصلت لحد الطلب.
class _InsightsGrid extends StatelessWidget {
  const _InsightsGrid({required this.data});
  final DashboardData data;

  @override
  Widget build(BuildContext context) {
    final chart = _SalesTrend(data: data);
    final top = _TopProducts(items: data.topProducts);
    final banner = _LowStockBanner(lowStock: data.lowStock);
    final children = AppBreakpoints.isDesktop(context)
        ? [
            Expanded(flex: 3, child: chart),
            const SizedBox(width: 16),
            Expanded(flex: 2, child: top),
          ]
        : <Widget>[chart, const SizedBox(height: 14), top];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (AppBreakpoints.isDesktop(context))
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: children)
        else
          ...children,
        // تنبيه الكميات ما يظهرش والمخزون متوقف (البند 20-5).
        if (data.lowStock.count > 0 && !CompanyFeatures.instance.stockHidden) ...[
          const SizedBox(height: 14),
          banner,
        ],
      ],
    );
  }
}

class _SalesTrend extends StatelessWidget {
  const _SalesTrend({required this.data});
  final DashboardData data;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader('حركة المبيعات'),
          Text('آخر 6 أشهر — من قيود البيع المرحّلة',
              style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
          const SizedBox(height: 12),
          SalesBarChart(data: data.salesSeries),
        ],
      ),
    );
  }
}

class _TopProducts extends StatelessWidget {
  const _TopProducts({required this.items});
  final List<TopProduct> items;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader('أفضل الأصناف'),
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text('لا توجد مبيعات أصناف في هذه الفترة.',
                    style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
              ),
            )
          else
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) Divider(height: 18, color: AppColors.lineSoft),
              Row(
                children: [
                  Container(
                    width: 24,
                    height: 24,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.accentSoft,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text('${i + 1}',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppColors.accent)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(items[i].name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 12.5, fontWeight: FontWeight.w600)),
                        Text('الكمية ${AppFmt.num(items[i].quantity)}',
                            style: TextStyle(
                                fontSize: 10.5, color: AppColors.muted)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    AppFmt.num(items[i].total),
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.text,
                        fontFeatures: [FontFeature.tabularFigures()]),
                  ),
                ],
              ),
            ],
        ],
      ),
    );
  }
}

class _LowStockBanner extends StatelessWidget {
  const _LowStockBanner({required this.lowStock});
  final LowStock lowStock;

  @override
  Widget build(BuildContext context) {
    final names = lowStock.items.map((i) => i.name).take(3).join('، ');
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.warnBg,
        borderRadius: BorderRadius.circular(AppRadius.card),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(AppIcons.inventory, size: 20, color: AppColors.warnFg),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${AppFmt.num(lowStock.count)} صنف وصل لحد الطلب',
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.warnFg),
                ),
                if (names.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    names,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: AppColors.warnFg),
                  ),
                ],
                const SizedBox(height: 2),
                Text('راجع المخزون واطلب الكميات الناقصة.',
                    style: TextStyle(fontSize: 10.5, color: AppColors.warnFg)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// أسفل الرئيسية: على الديسكتوب عمودان — آخر العمليات (البداية) وتذكير
/// ض.ق.م (النهاية) — وعلى الموبايل بنفس ترتيب الشاشة القديم.
class _LowerGrid extends StatelessWidget {
  const _LowerGrid({required this.data});
  final DashboardData data;

  @override
  Widget build(BuildContext context) {
    if (!AppBreakpoints.isDesktop(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _TaxReminder(vatDue: data.vatDue),
          const SizedBox(height: 14),
          _RecentOperations(data: data),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 3, child: _RecentOperations(data: data)),
        const SizedBox(width: 16),
        Expanded(flex: 2, child: _TaxReminder(vatDue: data.vatDue)),
      ],
    );
  }
}

class _RecentOperations extends StatelessWidget {
  const _RecentOperations({required this.data});
  final DashboardData data;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader('آخر العمليات'),
          if (data.recentOperations.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text('لا توجد عمليات بعد — ابدأ من زر +',
                    style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
              ),
            )
          else
            for (var i = 0; i < data.recentOperations.length; i++) ...[
              if (i > 0) Divider(height: 18, color: AppColors.lineSoft),
              _OperationRow(operation: data.recentOperations[i]),
            ],
        ],
      ),
    );
  }
}

class _ProfitHero extends StatelessWidget {
  const _ProfitHero({
    required this.data,
    required this.periodLabel,
    required this.onTapPeriod,
  });

  final DashboardData data;
  final String periodLabel;
  final VoidCallback onTapPeriod;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        // الخلفية الخضراء في الوضعين غامقة كفاية للنص الأبيض فوقها.
        color: AppColors.accentFill,
        borderRadius: BorderRadius.circular(AppRadius.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('صافي الربح',
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white70)),
              const Spacer(),
              InkWell(
                onTap: onTapPeriod,
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(AppIcons.calendar, size: 20, color: Colors.white),
                      const SizedBox(width: 5),
                      Text(periodLabel,
                          style: const TextStyle(
                              fontSize: 11, fontWeight: FontWeight.w600, color: Colors.white)),
                      const Icon(AppIcons.chevronDown,
                          size: 15, color: Colors.white),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: CountUpText(
              AppFmt.money(data.netProfit),
              textDirection: TextDirection.ltr,
              style: const TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.6,
                  color: Colors.white,
                  fontFeatures: [FontFeature.tabularFigures()]),
            ),
          ),
          const SizedBox(height: 14),
          Container(height: 1, color: Colors.white.withOpacity(0.16)),
          const SizedBox(height: 12),
          Row(
            children: [
              _heroMetric('المبيعات', data.periodSales),
              _divider(),
              _heroMetric('تكلفة البيع', data.periodCogs),
              _divider(),
              _heroMetric('المصروفات', data.periodExpenses),
            ],
          ),
          if (data.inventoryPurchases > 0) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(AppIcons.inventory, size: 14, color: Colors.white70),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'مشتريات (مخزون) ${AppFmt.num(data.inventoryPurchases)} ج.م — '
                    'أصل لسه ما اتباعش، مش ضمن الربح',
                    style: TextStyle(
                        fontSize: 10.5,
                        height: 1.4,
                        color: Colors.white.withOpacity(0.78)),
                  ),
                ),
              ],
            ),
          ],
          if (data.zeroCostItems.isNotEmpty) ...[
            const SizedBox(height: 8),
            // أصناف اتباعت من غير تكلفة: الربح مش حقيقي لحد ما تتسجّل.
            InkWell(
              key: const Key('zero-cost-warning'),
              onTap: () => HomeShell.onNavigate?.call('الأصناف'),
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    const Icon(AppIcons.alert, size: 15, color: Colors.white),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'أصناف بيعت بدون تكلفة (${data.zeroCostItems.length}) — '
                        'الربح مبالغ فيه، اضغط لتسجيل التكلفة',
                        style: const TextStyle(
                            fontSize: 10.5, height: 1.4, color: Colors.white),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _divider() => Container(
        width: 1,
        height: 26,
        margin: const EdgeInsets.symmetric(horizontal: 10),
        color: Colors.white.withOpacity(0.16),
      );

  Widget _heroMetric(String label, double value) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10.5, color: Colors.white.withOpacity(0.72))),
            const SizedBox(height: 3),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: CountUpText(AppFmt.num(value),
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                      fontFeatures: [FontFeature.tabularFigures()])),
            ),
          ],
        ),
      );
}

class _KpiGrid extends StatelessWidget {
  const _KpiGrid({required this.data});
  final DashboardData data;

  @override
  Widget build(BuildContext context) {
    final tiles = <Widget>[
      KpiTile(
        label: 'الخزينة والبنوك',
        value: AppFmt.num(data.liquidity),
        icon: AppIcons.cashBank,
        valueColor: data.liquidity < 0 ? AppColors.danger : null,
        hint: data.liquidity < 0
            ? 'الرصيد سالب — راجع الأرصدة الافتتاحية'
            : 'الخزينة + البنك',
        hintColor: data.liquidity < 0 ? AppColors.danger : null,
      ),
      KpiTile(
        label: 'مستحق عند العملاء',
        value: AppFmt.num(data.receivableFromCustomers),
        icon: AppIcons.team,
        tone: AppIconTone.info,
      ),
      KpiTile(
        label: 'مستحق للموردين',
        value: AppFmt.num(data.payableToSuppliers),
        icon: AppIcons.suppliers,
        tone: AppIconTone.expenses,
      ),
      KpiTile(
        label: 'ض.ق.م المستحقة',
        value: AppFmt.num(data.vatDue),
        icon: AppIcons.taxReturns,
        tone: AppIconTone.taxes,
        hint: 'مخرجات − مدخلات',
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 700 ? 4 : 2;
        final spacing = 10.0;
        // صفوف متساوية الارتفاع: الكارت اللي فيه سطر توضيح ما يطولش لوحده.
        return Column(
          children: [
            for (var i = 0; i < tiles.length; i += columns) ...[
              if (i > 0) SizedBox(height: spacing),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var j = i; j < i + columns; j++) ...[
                      if (j > i) SizedBox(width: spacing),
                      Expanded(child: Reveal(index: j + 1, child: tiles[j])),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _TaxReminder extends StatelessWidget {
  const _TaxReminder({required this.vatDue});
  final double vatDue;

  static const _months = [
    'يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو',
    'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر',
  ];

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final prevMonth = DateTime(now.year, now.month - 1, 1);
    final dueDate = DateTime(now.year, now.month + 1, 0);
    final dueLabel =
        '${dueDate.day} ${_months[dueDate.month - 1]} ${dueDate.year}';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.warnBg,
        borderRadius: BorderRadius.circular(AppRadius.card),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(AppIcons.calendarNote, size: 20, color: AppColors.warnFg),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'إقرار القيمة المضافة عن ${_months[prevMonth.month - 1]}',
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.warnFg),
                ),
                const SizedBox(height: 3),
                Text(
                  'المستحق ${AppFmt.money(vatDue)} — آخر موعد $dueLabel. راجع الفواتير قبل التقديم.',
                  style: TextStyle(
                      fontSize: 11.5, height: 1.5, color: AppColors.warnFg),
                ),
                const SizedBox(height: 2),
                Text(
                  'المواعيد الفعلية تُضبط من إعدادات الشركة.',
                  style: TextStyle(fontSize: 10.5, color: AppColors.warnFg),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OperationRow extends StatelessWidget {
  const _OperationRow({required this.operation});
  final RecentOperation operation;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        AppIconBadge(icon: AppIcons.receipt, tone: AppIconTone.accent),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(operation.description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Row(
                children: [
                  Text(operation.date,
                      textDirection: TextDirection.ltr,
                      style: TextStyle(fontSize: 10.5, color: AppColors.muted)),
                  const SizedBox(width: 6),
                  StatusPill(operation.kindLabel),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Text(
          AppFmt.num(operation.amount),
          textDirection: TextDirection.ltr,
          style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.text,
              fontFeatures: [FontFeature.tabularFigures()]),
        ),
      ],
    );
  }
}

// ======================================================================
// backup & restore (spec §59/§60) — reachable from الإعدادات
// ======================================================================

/// Bottom sheet with: download a full backup (JSON, shareable anywhere),
/// and restore from a previously saved backup file (destructive, typed
/// confirmation).
Future<void> showBackupSheet(BuildContext context) async {
  final api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  await showModalBottomSheet(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('النسخ الاحتياطي والاستعادة',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(
                'خذ نسخة كاملة من بيانات مشروعك، أو استعد نسخة سابقة. الاستعادة تستبدل كل البيانات الحالية.',
                style: TextStyle(color: AppColors.muted, fontSize: 12.5, height: 1.5)),
            const SizedBox(height: 16),
            FilledButton.icon(
              icon: const Icon(AppIcons.download, size: 20),
              label: const Text('تنزيل نسخة احتياطية'),
              onPressed: () async {
                Navigator.of(sheetContext).pop();
                final messenger = ScaffoldMessenger.of(context);
                try {
                  messenger.showSnackBar(
                      const SnackBar(content: Text('جارٍ تجهيز النسخة الاحتياطية…')));
                  final file = await api.downloadBackup();
                  if (!context.mounted) return;
                  await shareBackupFile(context, file.bytes, file.fileName);
                } on ApiNetworkException {
                  messenger.showSnackBar(const SnackBar(
                      content: Text('تعذر تنزيل النسخة. تأكد من الاتصال وحاول مرة أخرى.')));
                } catch (_) {
                  messenger.showSnackBar(const SnackBar(
                      content: Text('تعذر تنزيل النسخة الاحتياطية. حاول مرة أخرى.')));
                }
              },
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              icon: const Icon(AppIcons.restore, size: 20),
              label: const Text('استعادة من ملف'),
              onPressed: () async {
                Navigator.of(sheetContext).pop();
                await _restoreFromPicker(context, api);
              },
            ),
          ],
        ),
      ),
    ),
  );
}

Future<void> _restoreFromPicker(BuildContext context, ApiClient api) async {
  final picked = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['json'],
    withData: true,
  );
  if (picked == null || picked.files.single.bytes == null) return;
  if (!context.mounted) return;

  String restoreText = '';
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('تأكيد الاستعادة'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
                'سيتم استبدال كل بيانات المشروع الحالية ببيانات النسخة الاحتياطية. لا يمكن التراجع عن هذه الخطوة.'),
            const SizedBox(height: 12),
            TextField(
              decoration: const InputDecoration(labelText: 'اكتب «استعادة» للتأكيد'),
              onChanged: (v) => restoreText = v,
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('إلغاء')),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(restoreText.trim() == 'استعادة'),
            child: const Text('استعادة'),
          ),
        ],
      ),
    ),
  );
  if (confirmed != true || !context.mounted) return;

  final messenger = ScaffoldMessenger.of(context);
  try {
    await api.restoreBackup(picked.files.single.bytes!);
    messenger.showSnackBar(const SnackBar(content: Text('تمت الاستعادة بنجاح')));
  } on ApiException catch (e) {
    messenger.showSnackBar(SnackBar(
        content: Text(e.statusCode == 400
            ? 'الملف غير صالح للاستعادة — تأكد أنه نسخة احتياطية من حساباتك.'
            : 'تعذرت الاستعادة. حاول مرة أخرى.')));
  } on ApiNetworkException {
    messenger.showSnackBar(const SnackBar(
        content: Text('تعذر الاتصال بالسيرفر. تأكد من اتصالك وحاول مرة أخرى.')));
  } catch (_) {
    messenger.showSnackBar(const SnackBar(content: Text('تعذرت الاستعادة. حاول مرة أخرى.')));
  }
}

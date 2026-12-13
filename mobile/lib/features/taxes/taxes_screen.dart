import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../reports/share_downloader.dart';
import 'undocumented_expenses_screen.dart';
import '../../ui/app_icons.dart';
import '../../ui/fancy.dart';

/// «الإقرارات الضريبية» — أربع بطاقات لشهر واحد (ض.ق.م مبيعات، ض.ق.م مشتريات،
/// نموذج 41، إقرار المرتبات)، كل بطاقة بحالة (جاهز / فيه ملاحظات / تم التقديم)
/// وثلاثة أرقام، وتفتح شاشة المعاينة والتصدير.
class TaxesScreen extends StatefulWidget {
  const TaxesScreen({super.key});

  @override
  State<TaxesScreen> createState() => _TaxesScreenState();
}

class _TaxesScreenState extends State<TaxesScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  DateTime _month = DateTime.now();
  List<dynamic> _returns = const [];
  bool _loading = true;
  String? _error;

  String get _period => DateFormat('yyyy-MM').format(_month);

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
      final data = await _api.getTaxReturns(AppConfig.companyId, _period);
      if (!mounted) return;
      setState(() {
        _returns = (data['returns'] as List<dynamic>?) ?? const [];
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'تعذر تحميل الإقرارات. تأكد من الاتصال وحاول مرة أخرى.';
      });
    }
  }

  void _shiftMonth(int delta) {
    setState(() => _month = DateTime(_month.year, _month.month + delta, 1));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: const AppHeader(title: 'الإقرارات الضريبية', showBack: true),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: PageContainer.paddingOf(context, top: 14, bottom: 28),
          children: [
            _monthSwitcher(),
            const SizedBox(height: 14),
            if (_loading)
              const Padding(
                padding: EdgeInsets.only(top: 40),
                child: Center(child: AppLoader()),
              )
            else if (_error != null)
              _MessageCard(text: _error!, danger: true)
            else
              for (final row in _returns) ...[
                _ReturnCard(
                  data: row as Map<String, dynamic>,
                  onTap: () async {
                    await Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => TaxReturnScreen(
                        returnKey: row['return_key'] as String,
                        label: row['label'] as String,
                        // مع الربع سنوي البطاقة بتحمل فترة الربع نفسها.
                        period: (row['period'] as String?) ?? _period,
                      ),
                    ));
                    _load();
                  },
                ),
                const SizedBox(height: 10),
              ],
            const SizedBox(height: 18),
            Text('تقارير داخلية (مش إقرارات)',
                style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.navy)),
            const SizedBox(height: 8),
            SectionCard(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: AppListTile(
                icon: AppIcons.taxReturns,
                title: 'المصروفات غير المؤيدة بمستندات',
                subtitle: 'مشتريات موردين بدون فاتورة — غير قابلة للخصم ضريبيًا',
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const UndocumentedExpensesScreen())),
              ),
            ),
            const SizedBox(height: 14),
            const _MessageCard(
              text: 'الملفات تُولَّد من بيانات التطبيق فقط. التصدير مقفول '
                  'لحد ما الأخطاء المانعة تتصحح، والفترة المقفولة تُعدَّل بقيد عكس.',
            ),
          ],
        ),
      ),
    );
  }

  Widget _monthSwitcher() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.ctl),
        border: Border.all(color: AppColors.line),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: () => _shiftMonth(-1),
            icon: const Icon(AppIcons.chevronRight),
            tooltip: 'الشهر السابق',
          ),
          Expanded(
            child: Text(
              DateFormat('MM / yyyy').format(_month),
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text),
            ),
          ),
          IconButton(
            onPressed: () => _shiftMonth(1),
            icon: const Icon(AppIcons.chevronLeft),
            tooltip: 'الشهر التالي',
          ),
        ],
      ),
    );
  }
}

class _ReturnCard extends StatelessWidget {
  const _ReturnCard({required this.data, required this.onTap});

  final Map<String, dynamic> data;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final status = (data['status'] ?? '') as String;
    final tone = status == 'جاهز'
        ? PillTone.ok
        : status == 'تم التقديم'
            ? PillTone.neutral
            : PillTone.warn;
    final figures = (data['figures'] as List<dynamic>?) ?? const [];
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.card),
      onTap: onTap,
      child: SectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(data['label'] as String? ?? '',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.text)),
                ),
                StatusPill(status, tone: tone),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(child: _Figure(label: 'صفوف', value: '${data['rows'] ?? 0}')),
                for (var i = 0; i < figures.length && i < 2; i++)
                  Expanded(
                    child: _Figure(
                      label: i == 0 ? 'الصافي' : 'الضريبة',
                      value: _money(figures[i]),
                    ),
                  ),
                if ((data['warnings'] ?? 0) > 0)
                  Expanded(child: _Figure(label: 'ملاحظات', value: '${data['warnings']}')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Figure extends StatelessWidget {
  const _Figure({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(fontSize: 11, color: AppColors.muted)),
        const SizedBox(height: 2),
        Text(value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.text)),
      ],
    );
  }
}

String _money(Object? raw) {
  final value = double.tryParse('$raw'.replaceAll(',', '')) ?? 0;
  return NumberFormat('#,##0.00', 'en').format(value);
}

String _text(Object? raw) => '${raw ?? ''}';

/// معاينة إقرار واحد: لوحة تحقق، إجماليات، الصفوف كما ستُصدَّر، ثم
/// «تصدير Excel» و«تم التقديم وقفل الفترة».
class TaxReturnScreen extends StatefulWidget {
  const TaxReturnScreen({
    super.key,
    required this.returnKey,
    required this.label,
    required this.period,
  });

  final String returnKey;
  final String label;
  final String period;

  @override
  State<TaxReturnScreen> createState() => _TaxReturnScreenState();
}

class _TaxReturnScreenState extends State<TaxReturnScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  Map<String, dynamic>? _preview;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  bool _fillComputed = false;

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
      final data = await _api.getTaxReturnPreview(
          AppConfig.companyId, widget.returnKey, widget.period);
      if (!mounted) return;
      setState(() {
        _preview = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'تعذر تحميل الإقرار. تأكد من الاتصال وحاول مرة أخرى.';
      });
    }
  }

  /// فورمات التصدير: xlsx (نموذج المصلحة)، csv (بـ BOM للإكسل)، pdf للطباعة.
  Future<void> _export([String format = 'xlsx']) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final file = switch (format) {
        'csv' => await _api.exportTaxReturnCsv(
            returnKey: widget.returnKey,
            period: widget.period,
            fillComputed: _fillComputed),
        'pdf' => await _api.exportTaxReturnPdf(
            returnKey: widget.returnKey,
            period: widget.period,
            fillComputed: _fillComputed),
        _ => await _api.exportTaxReturn(
            returnKey: widget.returnKey,
            period: widget.period,
            fillComputed: _fillComputed),
      };
      await shareBytes(file.bytes, file.fileName, widget.label);
    } catch (_) {
      messenger.showSnackBar(const SnackBar(
          content: Text('تعذر تصدير الملف — صلح الأخطاء المانعة أولًا.')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _api.submitTaxReturn(widget.returnKey, widget.period);
      messenger.showSnackBar(const SnackBar(content: Text('تم تسجيل التقديم وقفل الفترة')));
      await _load();
    } catch (_) {
      messenger.showSnackBar(const SnackBar(
          content: Text('تعذر قفل الفترة. هذه العملية للمالك فقط.')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppHeader(title: widget.label, showBack: true),
      body: _loading
          ? const Center(child: AppLoader())
          : _error != null
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: _MessageCard(text: _error!, danger: true),
                )
              : ListView(
                  padding: PageContainer.paddingOf(context, top: 14, bottom: 28),
                  children: [
                    if (preview == null) const SizedBox(),
                    _totals(preview ?? const {}),
                    const SizedBox(height: 10),
                    ..._validations(preview ?? const {}),
                    const SizedBox(height: 6),
                    for (final message in _rows(preview ?? const {})) ...[
                      message,
                      const SizedBox(height: 8),
                    ],
                    const SizedBox(height: 6),
                    if ((preview?['blocking'] ?? 0) > 0)
                      const _MessageCard(
                        text: 'التصدير مقفول لحد ما الأخطاء الحمراء تتصحح.',
                        danger: true,
                      ),
                    if (widget.returnKey == 'wht-41' || widget.returnKey == 'payroll')
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _fillComputed,
                        onChanged: (v) => setState(() => _fillComputed = v),
                        title: const Text('تعبئة الأعمدة المحسوبة للمراجعة',
                            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                        subtitle: Text(
                            'افتراضيًا تُترك أعمدة المصلحة المحسوبة فاضية.',
                            style: TextStyle(fontSize: 12, color: AppColors.muted)),
                      ),
                    const SizedBox(height: 8),
                    GradientButton(
                      onPressed: _busy ||
                              (preview?['blocking'] ?? 1) > 0 ||
                              (preview?['locked'] == true)
                          ? null
                          : () => _export('xlsx'),
                      child: Text(_busy ? 'جارٍ التجهيز…' : 'تصدير Excel بنموذج المصلحة'),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('tax-export-csv'),
                            onPressed: _busy ||
                                    (preview?['blocking'] ?? 1) > 0 ||
                                    (preview?['locked'] == true)
                                ? null
                                : () => _export('csv'),
                            icon: const Icon(AppIcons.download, size: 18),
                            label: const Text('تصدير CSV'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('tax-export-pdf'),
                            onPressed: _busy ||
                                    (preview?['blocking'] ?? 1) > 0 ||
                                    (preview?['locked'] == true)
                                ? null
                                : () => _export('pdf'),
                            icon: const Icon(AppIcons.document, size: 18),
                            label: const Text('تصدير PDF'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: _busy || preview?['locked'] == true ? null : _submit,
                      icon: const Icon(AppIcons.lock, size: 20),
                      label: const Text('تم التقديم وقفل الفترة'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        foregroundColor: AppColors.accent,
                        side: BorderSide(color: AppColors.accent, width: 1.4),
                      ),
                    ),
                  ],
                ),
    );
  }

  Widget _totals(Map<String, dynamic> preview) {
    final totals = (preview['totals'] as Map<String, dynamic>?) ?? const {};
    final entries = <(String, String)>[
      if (totals['rows'] != null) ('الصفوف', '${totals['rows']}'),
      if (totals['net'] != null) ('الصافي', _money(totals['net'])),
      if (totals['tax'] != null) ('الضريبة', _money(totals['tax'])),
      if (totals['gross'] != null) ('القيمة', _money(totals['gross'])),
      if (totals['withheld'] != null) ('المخصوم', _money(totals['withheld'])),
      if (totals['si_employee'] != null) ('تأمينات العامل', _money(totals['si_employee'])),
      if (totals['difference'] != null) ('فرق المطابقة', _money(totals['difference'])),
    ];
    if (entries.isEmpty) return const SizedBox();
    return SectionCard(
      child: Wrap(
        runSpacing: 12,
        children: [
          for (final e in entries)
            SizedBox(
              width: 150,
              child: _Figure(label: e.$1, value: e.$2),
            ),
        ],
      ),
    );
  }

  List<Widget> _validations(Map<String, dynamic> preview) {
    final rows = (preview['validations'] as List<dynamic>?) ?? const [];
    return [
      for (final rowRaw in rows)
        if (rowRaw is Map<String, dynamic>)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _MessageCard(
              text: rowRaw['message'] as String? ?? '',
              danger: rowRaw['level'] == 'error',
            ),
          ),
    ];
  }

  List<Widget> _rows(Map<String, dynamic> preview) {
    final columns = (preview['columns'] as List<dynamic>?) ?? const [];
    final rows = (preview['rows'] as List<dynamic>?) ?? const [];
    final labels = [
      for (final c in columns)
        if (c is Map<String, dynamic>) c['label'] as String? ?? '',
    ];
    if (widget.returnKey == 'payroll') {
      return [
        for (final row in rows.take(50))
          if (row is Map<String, dynamic>)
            SectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${row['employee_name'] ?? ''}',
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(child: _Figure(label: 'الإجمالي', value: _money(row['gross']))),
                      Expanded(child: _Figure(label: 'تأمينات', value: _money(row['employee_si']))),
                      Expanded(child: _Figure(label: 'ضريبة', value: _money(row['tax']))),
                      Expanded(child: _Figure(label: 'الصافي', value: _money(row['net_pay']))),
                    ],
                  ),
                ],
              ),
            ),
      ];
    }
    if (rows.isEmpty) {
      return const [
        _MessageCard(text: 'مفيش صفوف في الفترة دي — الإقرار فاضي.'),
      ];
    }
    // عمود فاضي في كل الصفوف ما ياخدش مساحة على الموبايل — ده سبب «العمود
    // الرمادي الفاضي» اللي كان بيظهر في نموذج 41 (عمود المسلسل).
    final visible = <int>[
      for (var i = 0; i < labels.length; i++)
        if (rows.any((r) => r is List && i < r.length && '${r[i]}'.trim().isNotEmpty))
          i,
    ];
    if (visible.isEmpty) {
      return const [
        _MessageCard(text: 'مفيش بيانات لعرضها في الإقرار ده.'),
      ];
    }
    return [
      ReportTable(
        labels: [for (final i in visible) labels[i]],
        rows: [
          for (final row in rows)
            if (row is List)
              [for (final i in visible) _text(i < row.length ? row[i] : '')],
        ],
      ),
    ];
  }
}

/// جدول الإقرار على الموبايل: رؤوس أعمدة ثابتة وصفوف بتمرير أفقي، بدل
/// الأعمدة الضيقة أو الفراغ الرمادي اللي كان بيظهر في نموذج 41.
class ReportTable extends StatelessWidget {
  const ReportTable({super.key, required this.labels, required this.rows});

  final List<String> labels;
  final List<List<String>> rows;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('استنى على الجنب لتشوف باقي الأعمدة',
              style: TextStyle(fontSize: 11, color: AppColors.muted)),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowHeight: 42,
              dataRowMinHeight: 38,
              dataRowMaxHeight: 46,
              columnSpacing: 18,
              horizontalMargin: 8,
              headingRowColor:
                  WidgetStatePropertyAll(AppColors.neutralBg),
              border: TableBorder(horizontalInside: BorderSide(color: AppColors.line)),
              columns: [
                for (final label in labels)
                  DataColumn(
                    label: Text(label,
                        style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.text2)),
                  ),
              ],
              rows: [
                for (final row in rows)
                  DataRow(
                    cells: [
                      for (var i = 0; i < labels.length; i++)
                        DataCell(Text(
                          i < row.length ? row[i] : '',
                          style: TextStyle(
                              fontSize: 12, color: AppColors.text),
                        )),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MessageCard extends StatelessWidget {
  const _MessageCard({required this.text, this.danger = false});
  final String text;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: danger ? AppColors.redTint : AppColors.amberTint,
        borderRadius: BorderRadius.circular(AppRadius.ctl),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(danger ? AppIcons.error : AppIcons.info,
              size: 18, color: danger ? AppColors.danger : AppColors.amber),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: danger ? AppColors.danger : AppColors.warnFg)),
          ),
        ],
      ),
    );
  }
}

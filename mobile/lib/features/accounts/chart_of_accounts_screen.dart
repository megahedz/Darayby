import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';

/// شجرة الحسابات — نفس بيانات المواصفة: الكود، الاسم، النوع، الدور في النظام،
/// وحالة الترحيل. الحساب الرئيسي لا يقبل القيود، وحسابات الرقابة تُحدَّث من
/// العملاء والموردين فقط.
class ChartOfAccountsScreen extends StatefulWidget {
  const ChartOfAccountsScreen({super.key});

  @override
  State<ChartOfAccountsScreen> createState() => _ChartOfAccountsScreenState();
}

class _ChartOfAccountsScreenState extends State<ChartOfAccountsScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _search = TextEditingController();
  late Future<List<dynamic>> _future;
  String _filter = 'الكل';

  static const _filters = <(String, String?)>[
    ('الكل', null),
    ('أصول', 'ASSET'),
    ('خصوم', 'LIABILITY'),
    ('إيرادات', 'REVENUE'),
    ('مصروفات', 'EXPENSE'),
  ];

  @override
  void initState() {
    super.initState();
    _load();
    _search.addListener(() => setState(() {}));
  }

  void _load() {
    _future = _api.getAccounts(AppConfig.companyId);
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }


  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: const AppHeader(title: 'شجرة الحسابات', showBack: true),
      body: FutureBuilder<List<dynamic>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return _state(
              'تعذر تحميل شجرة الحسابات. تأكد من الاتصال وحاول مرة أخرى.',
              retry: true,
            );
          }
          final all = (snapshot.data ?? const [])
              .cast<Map<String, dynamic>>()
              .toList(growable: false);
          if (all.isEmpty) {
            return _state('لا توجد حسابات بعد — تُنشأ الشجرة تلقائيًا مع الشركة.');
          }
          final typeCode = _filters.firstWhere((f) => f.$1 == _filter).$2;
          final q = _search.text.trim();
          final rows = all.where((a) {
            if (typeCode != null && a['account_type'] != typeCode) return false;
            if (q.isEmpty) return true;
            return '${a['code']} ${a['name_ar']} ${a['system_role'] ?? ''}'
                .contains(q);
          }).toList(growable: false);

          return Column(
            children: [
              Padding(
                padding: PageContainer.paddingOf(context, top: 14, bottom: 0),
                child: Column(
                  children: [
                    TextField(
                      controller: _search,
                      decoration: const InputDecoration(
                        hintText: 'ابحث بالكود أو الاسم أو الدور',
                        prefixIcon: Icon(Icons.search_rounded, size: 20),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 38,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _filters.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 8),
                        itemBuilder: (context, i) {
                          final label = _filters[i].$1;
                          final active = label == _filter;
                          return ChoiceChip(
                            label: Text(label),
                            selected: active,
                            onSelected: (_) => setState(() => _filter = label),
                            showCheckmark: false,
                            labelStyle: TextStyle(
                              fontSize: 13,
                              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                              color: active ? AppColors.accent : AppColors.text2,
                            ),
                            backgroundColor: AppColors.surface,
                            selectedColor: AppColors.accentSoft,
                            side: BorderSide(
                                color: active ? AppColors.accentSoft : AppColors.line),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.accentSoft,
                        borderRadius: BorderRadius.circular(AppRadius.ctl),
                      ),
                      child: const Text(
                        'الحسابات الرئيسية لا تقبل الترحيل، وحسابات الرقابة تتحدّث من العملاء والموردين فقط.',
                        style: TextStyle(
                            fontSize: 12.5, height: 1.5, color: AppColors.okFg),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: rows.isEmpty
                    ? _state('لا توجد حسابات مطابقة للبحث.')
                    : Container(
                        margin: PageContainer.paddingOf(context, top: 0, bottom: 16),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(AppRadius.card),
                          border: Border.all(color: AppColors.line),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: ListView.separated(
                          itemCount: rows.length,
                          separatorBuilder: (_, __) =>
                              const Divider(height: 1, color: AppColors.lineSoft),
                          itemBuilder: (context, i) =>
                              _AccountRow(account: rows[i], wide: wide),
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _state(String message, {bool retry = false}) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.muted, height: 1.6)),
            if (retry) ...[
              const SizedBox(height: 14),
              FilledButton(
                onPressed: () => setState(_load),
                child: const Text('إعادة المحاولة'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _AccountRow extends StatelessWidget {
  const _AccountRow({required this.account, required this.wide});

  final Map<String, dynamic> account;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final level = (account['level'] as num?)?.toInt() ?? 1;
    final postable = account['is_postable'] == true;
    final subledger = (account['subledger'] as String?) ?? 'NONE';
    final role = account['system_role'] as String?;
    final indent = ((level - 1) * (wide ? 22 : 14)).clamp(0, 80).toDouble();

    final status = !postable
        ? const StatusPill('رئيسي')
        : subledger == 'CUSTOMER'
            ? const StatusPill('من دفتر العملاء', tone: PillTone.ok)
            : subledger == 'SUPPLIER'
                ? const StatusPill('من دفتر الموردين', tone: PillTone.ok)
                : const StatusPill('يقبل الترحيل', tone: PillTone.ok);

    return Padding(
      padding: EdgeInsets.fromLTRB(12 + indent, 10, 12, 10),
      child: Row(
        children: [
          if (level > 1) ...[
            const Icon(Icons.subdirectory_arrow_right_rounded,
                size: 14, color: AppColors.inputBorder),
            const SizedBox(width: 6),
          ],
          SizedBox(
            width: wide ? 82 : 70,
            child: Text(
              (account['code'] ?? '').toString(),
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontSize: wide ? 12.5 : 11.5,
                color: AppColors.muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (account['name_ar'] ?? '').toString(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: wide ? 13.5 : 13,
                    fontWeight: postable ? FontWeight.w600 : FontWeight.w700,
                    color: AppColors.text,
                  ),
                ),
                if (wide)
                  Text(
                    '${_typeLabel(account['account_type'] as String?)}'
                    '${role != null ? ' · $role' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: AppColors.muted),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          status,
        ],
      ),
    );
  }


  static String _typeLabel(String? code) => switch (code) {
        'ASSET' => 'أصول',
        'LIABILITY' => 'خصوم',
        'EQUITY' => 'حقوق ملكية',
        'REVENUE' => 'إيرادات',
        'EXPENSE' => 'مصروفات',
        'COGS' => 'تكلفة مبيعات',
        _ => '—',
      };
}

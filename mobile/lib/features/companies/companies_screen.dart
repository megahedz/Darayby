import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/session.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';
import '../../ui/app_icons.dart';

/// البند 17: «شركاتي» — قائمة الشركات اللي الحساب عضو فيها، مع تبديل
/// الشركة النشطة وإنشاء شركة جديدة بسرعة.
///
/// الحد الأقصى [maxOwnedCompanies] شركات يملكها الحساب؛ السيرفر هو اللي
/// يفرضه ويرفض السادسة برسالة عربية، والشاشة تعطّل الزر عند الحد.
class CompaniesScreen extends StatefulWidget {
  const CompaniesScreen({super.key});

  static const int maxOwnedCompanies = 5;

  @override
  State<CompaniesScreen> createState() => _CompaniesScreenState();
}

class _CompaniesScreenState extends State<CompaniesScreen> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _nameController = TextEditingController();
  final _businessController = TextEditingController();

  List<Map<String, dynamic>> _companies = const [];
  bool _loading = true;
  bool _failed = false;
  bool _saving = false;
  String? _formError;

  int get _ownedCount =>
      _companies.where((c) => c['role'] == 'owner').length;
  bool get _atLimit => _ownedCount >= CompaniesScreen.maxOwnedCompanies;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _businessController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final rows = await _api.listMyCompanies();
      if (!mounted) return;
      setState(() {
        _companies = rows
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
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

  /// تبديل الشركة النشطة ثم الرجوع للرئيسية عشان كل الشاشات تقرأ
  /// `AppConfig.companyId` الجديد من أول طلب.
  Future<void> _switchTo(Map<String, dynamic> company) async {
    final id = company['id'] as int;
    final name = company['name'] as String;
    if (AppSession.instance.companyId == id) {
      if (Navigator.of(context).canPop()) Navigator.of(context).pop();
      return;
    }
    try {
      await AppSession.instance.setActiveCompany(id: id, name: name);
    } catch (_) {
      // الذاكرة اتحدّثت بالفعل؛ فشل التخزين المحلي لا يمنع التبديل.
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('اتبدّلت الشركة النشطة إلى «$name».')),
    );
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
    HomeShell.onNavigate?.call('الرئيسية');
  }

  Future<void> _openQuickCreate() async {
    if (_atLimit) return;
    _nameController.clear();
    _businessController.clear();
    setState(() => _formError = null);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) => Padding(
          key: const Key('company-create-sheet'),
          padding: EdgeInsets.only(
            left: 20,
            right: 20,
            top: 18,
            bottom: MediaQuery.of(sheetCtx).viewInsets.bottom + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('شركة جديدة',
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: AppColors.navy)),
              const SizedBox(height: 4),
              Text(
                'هتبقى الشركة النشطة فور الإنشاء. '
                '${_ownedCount + 1} من ${CompaniesScreen.maxOwnedCompanies}.',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const Key('company-name-field'),
                controller: _nameController,
                autofocus: true,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                    labelText: 'اسم الشركة أو المشروع'),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('company-business-field'),
                controller: _businessController,
                decoration: const InputDecoration(
                    labelText: 'النشاط (اختياري)',
                    hintText: 'محل / ورشة / مقاولات…'),
              ),
              if (_formError != null) ...[
                const SizedBox(height: 10),
                Text(_formError!,
                    style: TextStyle(fontSize: 12, color: AppColors.red)),
              ],
              const SizedBox(height: 16),
              GradientButton(
                key: const Key('company-create-submit'),
                height: 46,
                onPressed: _saving
                    ? null
                    : () async {
                        final name = _nameController.text.trim();
                        if (name.isEmpty) {
                          setSheetState(
                              () => _formError = 'اكتب اسم الشركة الأول.');
                          return;
                        }
                        setSheetState(() {
                          _saving = true;
                          _formError = null;
                        });
                        try {
                          final created = await _api.createCompany(
                            name: name,
                            businessType: _businessController.text.trim().isEmpty
                                ? 'عام'
                                : _businessController.text.trim(),
                          );
                          final id = created['id'] as int;
                          final createdName =
                              (created['name'] as String?) ?? name;
                          try {
                            await AppSession.instance.setActiveCompany(
                                id: id, name: createdName);
                          } catch (_) {
                            // الذاكرة اتحدّثت بالفعل — الشركة اتعملت خلاص.
                          }
                          if (!mounted) return;
                          setSheetState(() => _saving = false);
                          if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                                content: Text(
                                    'تم إنشاء «$createdName» وبقيت الشركة النشطة.')),
                          );
                          if (Navigator.of(context).canPop()) {
                            Navigator.of(context).pop();
                          }
                          HomeShell.onNavigate?.call('الرئيسية');
                        } on ApiException catch (e) {
                          setSheetState(() {
                            _saving = false;
                            _formError = e.serverMessage ??
                                'تعذر إنشاء الشركة. حاول مرة أخرى.';
                          });
                        } catch (_) {
                          setSheetState(() {
                            _saving = false;
                            _formError =
                                'تعذر الاتصال بالسيرفر. تأكد من الإنترنت وحاول تاني.';
                          });
                        }
                      },
                child: Text(_saving ? 'جارٍ الإنشاء…' : 'إنشاء الشركة'),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted) setState(() => _saving = false);
  }

  String _roleLabel(String? role) {
    switch (role) {
      case 'owner':
        return 'مالك';
      case 'accountant':
        return 'محاسب';
      case 'data_entry':
        return 'مسجل بيانات';
      default:
        return 'موظف';
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeId = AppSession.instance.companyId;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: const AppHeader(title: 'شركاتي'),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _failed
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('تعذر تحميل الشركات. تأكد من الاتصال وحاول تاني.',
                          style: TextStyle(color: AppColors.muted)),
                      const SizedBox(height: 12),
                      GradientButton(
                          onPressed: _load,
                          child: const Text('إعادة المحاولة')),
                    ],
                  ),
                )
              : ListView(
                  key: const Key('companies-list'),
                  padding: PageContainer.paddingOf(context, top: 16, bottom: 24),
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'شركاتك',
                            style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: AppColors.text),
                          ),
                        ),
                        StatusPill(
                            '$_ownedCount من ${CompaniesScreen.maxOwnedCompanies}'),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'الحد ${CompaniesScreen.maxOwnedCompanies} شركات لكل حساب. '
                      'تقدر تبدّل بينهم من هنا.',
                      style: TextStyle(fontSize: 12, color: AppColors.muted),
                    ),
                    const SizedBox(height: 12),
                    for (final company in _companies) ...[
                      _CompanyCard(
                        key: Key('company-card-${company['id']}'),
                        name: (company['name'] as String?) ?? '',
                        roleLabel: _roleLabel(company['role'] as String?),
                        active: company['id'] == activeId,
                        onTap: () => _switchTo(company),
                      ),
                      const SizedBox(height: 10),
                    ],
                    const SizedBox(height: 6),
                    GradientButton(
                      key: const Key('company-new'),
                      height: 46,
                      onPressed: _atLimit ? null : _openQuickCreate,
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(AppIcons.add, size: 20, color: Colors.white),
                          SizedBox(width: 8),
                          Text('شركة جديدة'),
                        ],
                      ),
                    ),
                    if (_atLimit) ...[
                      const SizedBox(height: 10),
                      Text(
                        'وصلت للحد الأقصى (${CompaniesScreen.maxOwnedCompanies} شركات). '
                        'تواصل مع الدعم لو محتاج شركة إضافية.',
                        key: const Key('company-limit-note'),
                        style: TextStyle(fontSize: 12, color: AppColors.muted),
                      ),
                    ],
                  ],
                ),
    );
  }
}

class _CompanyCard extends StatelessWidget {
  const _CompanyCard({
    super.key,
    required this.name,
    required this.roleLabel,
    required this.active,
    required this.onTap,
  });

  final String name;
  final String roleLabel;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(AppRadius.card),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.card),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.card),
            border: Border.all(
                color: active ? AppColors.accent : AppColors.line,
                width: active ? 1.5 : 1),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: AppColors.accentSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(AppIcons.company,
                    size: 20, color: AppColors.accent),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.text)),
                    const SizedBox(height: 2),
                    Text(roleLabel,
                        style:
                            TextStyle(fontSize: 12, color: AppColors.muted)),
                  ],
                ),
              ),
              if (active)
                Row(
                  children: [
                    Icon(AppIcons.check, size: 18, color: AppColors.accent),
                    const SizedBox(width: 4),
                    Text('النشطة',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.accent)),
                  ],
                )
              else
                Icon(AppIcons.chevronLeft, size: 20, color: AppColors.muted),
            ],
          ),
        ),
      ),
    );
  }
}

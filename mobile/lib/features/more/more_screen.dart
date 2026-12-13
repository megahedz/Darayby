import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/session.dart';
import '../../ui/page_layout.dart';
import '../../ui/motion.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../admin/admin_screen.dart';
import '../companies/companies_screen.dart';
import '../auth/verify_email_sheet.dart';
import '../home/home_shell.dart';
import '../settings/account_screen.dart';
import 'contact_form_sheet.dart';
import '../../ui/app_icon_badge.dart';
import '../../ui/app_icons.dart';

/// «المزيد» — كل ما لا يتسع له الشريط السفلي، مقسّمًا إلى مجموعات، مع
/// الشاشات غير المبنية بعد موسومة بوضوح «شاشة لاحقة».
class MoreScreen extends StatefulWidget {
  const MoreScreen({super.key, required this.onOpenSection});

  final ValueChanged<String> onOpenSection;

  @override
  State<MoreScreen> createState() => _MoreScreenState();
}

class _MoreScreenState extends State<MoreScreen> {
  @override
  void initState() {
    super.initState();
    // «لوحة الإدارة» بس لما السيرفر يقول is_platform_admin = true. الإعدادات
    // (PLATFORM_ADMIN_EMAILS) قد تُضبط بعد تسجيل الدخول، فنقرأ /auth/me عند
    // فتح هذه الشاشة لكي تظهر اللوحة بغير إعادة تسجيل.
    _refreshIdentity();
  }

  Future<void> _refreshIdentity() async {
    final session = AppSession.instance;
    if (!session.isLoggedIn) return;
    try {
      final api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
      final me = await api.me();
      session.setPlatformAdmin(me['is_platform_admin'] == true);
      await session.setEmailVerified(me['email_verified'] == true);
    } catch (_) {
      // ما نمنع المستخدم — اللوحة بس ما تظهر.
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = AppSession.instance;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: const AppHeader(title: 'المزيد'),
      body: ListView(
        padding: PageContainer.paddingOf(context,
            top: 16, bottom: 24 + MediaQuery.paddingOf(context).bottom),
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(AppRadius.card),
            onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const AccountScreen())),
            child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(AppRadius.card),
              border: Border.all(color: AppColors.line),
            ),
            child: Row(
              children: [
                AppIconBadge(
                    icon: AppIcons.user, tone: AppIconTone.accent),

                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(session.userName ?? 'مستخدم',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: AppColors.text)),
                      const SizedBox(height: 2),
                      Text(session.companyName ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: AppColors.muted)),
                    ],
                  ),
                ),
                if (AppConfig.appVersion.isNotEmpty)
                  StatusPill('إصدار ${AppConfig.appVersion}'),
              ],
            ),
            ),
          ),
          const SizedBox(height: 18),
          Reveal(index: 0, child: _group(context, 'المحاسبة اليومية', [
            _MoreItem('المبيعات', AppIcons.receipt, 'المبيعات',
                tone: AppIconTone.sales),
            _MoreItem('المشتريات', AppIcons.bag, 'المشتريات',
                tone: AppIconTone.purchases),
            _MoreItem('المصروفات', AppIcons.payments, 'المصروفات',
                tone: AppIconTone.expenses),
            _MoreItem('الأصناف', AppIcons.inventory, 'الأصناف',
                tone: AppIconTone.stock),
          ])),
          const SizedBox(height: 16),
          Reveal(index: 1, child: _group(context, 'الأموال', [
            _MoreItem('البنوك والخزينة', AppIcons.bank, 'البنوك',
                tone: AppIconTone.info),
            _MoreItem('الأصول الثابتة', AppIcons.company, 'الأصول الثابتة',
                tone: AppIconTone.taxes),
            _MoreItem('رأس المال والأرصدة الافتتاحية',
                AppIcons.cashBank, 'رأس المال والأرصدة الافتتاحية',
                tone: AppIconTone.sales),
          ])),
          const SizedBox(height: 16),
          Reveal(index: 2, child: _group(context, 'الدفاتر والتقارير', [
            _MoreItem('شجرة الحسابات', AppIcons.accounts, 'شجرة الحسابات',
                tone: AppIconTone.stock),
            _MoreItem('التقارير والقوائم المالية', AppIcons.reportsLine, 'التقارير',
                tone: AppIconTone.info),
            _MoreItem('الإقرارات الضريبية', AppIcons.taxReturns, 'الإقرارات الضريبية',
                tone: AppIconTone.taxes),
            _MoreItem('الأجور والمرتبات', AppIcons.idCard, 'الأجور والمرتبات',
                tone: AppIconTone.transfer),
          ])),
          const SizedBox(height: 16),
          Reveal(index: 3, child: _group(context, 'النظام', [
            _MoreItem('حسابي', AppIcons.user, null,
                tone: AppIconTone.accent,
                onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const AccountScreen()))),
            _MoreItem('الإعدادات والشركة', AppIcons.settings, 'الإعدادات',
                tone: AppIconTone.neutral),
            // البند 17: تبديل الشركة النشطة أو إنشاء شركة جديدة (لحد 5).
            _MoreItem('شركاتي — تبديل أو إضافة', AppIcons.company, null,
                tone: AppIconTone.info,
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const CompaniesScreen()))),
            // «أكّد إيميلك» بتظهر للحساب اللي إيميله لسه مش متأكد — قبل
            // كده الحوار كان بيظهر بعد التسجيل بس، فحساب موجود مكنش
            // يلاقي مكان يكتب فيه كود التحقق.
            if (!AppSession.instance.emailVerified &&
                (AppSession.instance.userEmail?.isNotEmpty ?? false))
              _MoreItem('أكّد إيميلك', AppIcons.emailUnread, null,
                  tone: AppIconTone.expenses,
                  onTap: () => _verifyEmail(context)),
            // «لوحة الإدارة» بتظهر بس لما السيرفر يقول is_platform_admin
            // = true في /auth/me — مش من الاسم ولا من رقم الهاتف.
            if (AppSession.instance.isPlatformAdmin)
              _MoreItem('لوحة الإدارة', AppIcons.admin, null,
                  tone: AppIconTone.taxes,
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => const AdminScreen()))),
          ])),
          const SizedBox(height: 16),
          Reveal(index: 4, child: _group(context, 'المساعدة', [
            _MoreItem('تواصل معنا', AppIcons.chat, null,
                tone: AppIconTone.sales,
                onTap: () => _showContactForm(context)),
          ])),
          const SizedBox(height: 16),
          _group(context, 'لاحقًا', [
            _MoreItem('قيود اليومية', AppIcons.book, null),
          ]),
          const SizedBox(height: 18),
          OutlinedButton.icon(
            onPressed: () => AppSession.instance.logout(),
            icon: const Icon(AppIcons.logout, size: 20),
            label: const Text('تسجيل الخروج'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.danger,
              side: BorderSide(color: AppColors.line),
            ),
          ),
        ],
      ),
    );
  }

  /// عرض نموذج التواصل (full-screen sheet) — نفس الشيت اللي زر
  /// «تواصل معنا» العائم بيفتحه في تبويبات الأقسام.
  static Future<void> _showContactForm(BuildContext context) =>
      showContactFormSheet(context);

  /// تأكيد إيميل الحساب الحالي، وبعده لو بقى أدمن بنفتح اللوحة على طول.
  static Future<void> _verifyEmail(BuildContext context) async {
    final email = AppSession.instance.userEmail;
    if (email == null || email.isEmpty) return;
    final ok = await showVerifyEmailDialog(context, email: email);
    if (!ok || !context.mounted) return;
    if (AppSession.instance.isPlatformAdmin) {
      Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const AdminScreen()));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'تم تأكيد الإيميل. لو اللوحة مش ظاهرة، لازم إيميلك يكون في PLATFORM_ADMIN_EMAILS على Render.')));
    }
  }

  Widget _group(BuildContext context, String title, List<_MoreItem> items) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8, right: 4),
          child: Text(title,
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.muted)),
        ),
        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(AppRadius.card),
            border: Border.all(color: AppColors.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0)
                  Divider(height: 1, indent: 56, color: AppColors.lineSoft),
                InkWell(
                  onTap: items[i].onTap ??
                      (items[i].section == null
                          ? null
                          : () => widget.onOpenSection(items[i].section!)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                    child: Row(
                      children: [
                        AppIconBadge(
                          icon: items[i].icon,
                          tone: items[i].enabled
                              ? (items[i].tone ?? AppIconTone.neutral)
                              : AppIconTone.neutral,
                          size: AppIconBadgeSize.list,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            items[i].label,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: items[i].enabled
                                  ? AppColors.text
                                  : AppColors.muted,
                            ),
                          ),
                        ),
                        if (!items[i].enabled)
                          const StatusPill('شاشة لاحقة')
                        else
                          Icon(AppIcons.chevronLeft,
                              size: 20, color: AppColors.muted),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _MoreItem {
  const _MoreItem(this.label, this.icon, this.section,
      {this.onTap, this.tone});
  final String label;
  final IconData icon;

  /// لون الدلالة الثابت للأيقونة.
  final Color? tone;

  /// null = شاشة لاحقة غير مبنية بعد (أو عنصر له إجراء مباشر مثل واتساب).
  final String? section;

  /// إجراء مباشر بدل فتح قسم — مثل فتح محادثة واتساب الدعم.
  final VoidCallback? onTap;

  bool get enabled => section != null || onTap != null;
}

import 'package:flutter/material.dart';
import '../../core/session.dart';
import '../../core/sync_manager.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../dashboard/dashboard_screen.dart';
import '../invoices/sales_invoice_screen.dart';
import '../invoices/purchase_invoice_screen.dart';
import '../invoices/expenses_screen.dart';
import '../customers/customers_screen.dart';
import '../suppliers/suppliers_screen.dart';
import '../banks/banks_screen.dart';
import '../inventory/inventory_screen.dart';
import '../treasury/treasury_screen.dart';
import '../assets/fixed_assets_screen.dart';
import '../reports/reports_screen.dart';
import '../settings/settings_screen.dart';

/// الأقسام الرئيسية الـ 11 (كالتصميم المرجعي تمامًا) — تُعرض في القائمة
/// الجانبية RTL، والقسم النشط يُظلَّل بالأزرق.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  /// مفتاح موحّد لجذر التطبيق: كل أزرار القائمة الجانبية تفتحه عبره حتى
  /// تعمل من داخل Scaffolds متداخلة (كل شاشة لها Scaffold خاص بها).
  static final GlobalKey<ScaffoldState> scaffoldKey = GlobalKey<ScaffoldState>();

  // الأقسام مقسّمة إلى مجموعات منطقية في القائمة الجانبية بدل قائمة طويلة
  // واحدة: نظرة عامة، العمليات اليومية، الأطراف والبيانات، المالية، النظام.
  // أيقونات ممتلئة (filled) بنفس عائلة البلاطات السريعة في الرئيسية.
  static const groups = <AppDrawerGroup>[
    AppDrawerGroup('نظرة عامة', [
      ('الرئيسية', Icons.space_dashboard_rounded),
    ]),
    AppDrawerGroup('العمليات', [
      ('المبيعات', Icons.receipt_long_rounded),
      ('المشتريات', Icons.shopping_bag_rounded),
      ('المصروفات', Icons.payments_rounded),
    ]),
    AppDrawerGroup('الأطراف والبيانات', [
      ('العملاء', Icons.groups_rounded),
      ('الموردون', Icons.local_shipping_rounded),
      ('البنوك', Icons.account_balance_rounded),
      ('الأصناف', Icons.inventory_2_rounded),
    ]),
    AppDrawerGroup('المالية', [
      ('الخزنة والبنك', Icons.account_balance_wallet_rounded),
      ('الأصول الثابتة', Icons.apartment_rounded),
      ('التقارير', Icons.insights_rounded),
    ]),
    AppDrawerGroup('النظام', [
      ('الإعدادات', Icons.settings_rounded),
    ]),
  ];

  /// تنقّل داخلي تطلبه الشاشات (زر الرجوع في الشريط العلوي).
  static ValueChanged<String>? onNavigate;

  /// الرجوع من أي قسم إلى الرئيسية — يُستخدم في زر الرجوع بالشريط العلوي،
  /// لأن أقسام القائمة ليست مسارات في مكدّس التنقل (لا يوجد ما يُغلق).
  static void goHome() => onNavigate?.call('الرئيسية');

  /// يُطلق بعد نجاح أي عملية سريعة حتى تعيد الشاشة الظاهرة تحميل بياناتها
  /// فورًا (إشارة يلتقطها الداشبورد).
  static ValueChanged<String>? onSectionRefresh;

  static void refreshCurrent() {
    final cb = onSectionRefresh;
    if (cb != null) cb('refresh');
  }

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  String _current = 'الرئيسية';

  @override
  void initState() {
    super.initState();
    HomeShell.onSectionRefresh = (_) {
      if (mounted) setState(() {}); // إعادة بناء تُجبر الشاشة على إعادة التحميل عبر مفاتيحها
    };
    HomeShell.onNavigate = (section) {
      if (mounted && section != _current) setState(() => _current = section);
    };
  }

  @override
  void dispose() {
    HomeShell.onSectionRefresh = null;
    HomeShell.onNavigate = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = AppSession.instance;
    return Scaffold(
      key: HomeShell.scaffoldKey,
      drawer: AppDrawer(
        groups: HomeShell.groups,
        current: _current,
        onSelect: (s) => setState(() => _current = s),
        userName: session.userName ?? 'مستخدم',
        companyName: session.companyName ?? '',
        onLogout: () => AppSession.instance.logout(),
      ),
      body: Column(
        children: [
          const _SyncBanner(),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 240),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.015),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              ),
              child: KeyedSubtree(key: ValueKey(_current), child: _buildScreen(_current)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildScreen(String section) {
    switch (section) {
      case 'المبيعات':
        return const SalesInvoiceScreen();
      case 'المشتريات':
        return const PurchaseInvoiceScreen();
      case 'المصروفات':
        return const ExpensesScreen();
      case 'العملاء':
        return const CustomersScreen();
      case 'الموردون':
        return const SuppliersScreen();
      case 'البنوك':
        return const BanksScreen();
      case 'الأصناف':
        return const InventoryScreen();
      case 'الخزنة والبنك':
        return const TreasuryScreen();
      case 'الأصول الثابتة':
        return const FixedAssetsScreen();
      case 'التقارير':
        return const ReportsScreen();
      case 'الإعدادات':
        return const SettingsScreen();
      default:
        return const DashboardScreen();
    }
  }
}

/// OFFLINE-FIRST: بياناتك محفوظة على السيرفر، وآخر نسخة من كل شاشة محفوظة
/// على الجهاز. اللافتة تظهر عند انقطاع الإنترنت (التطبيق يفضل شغال من الكاش،
/// والعمليات الجديدة بتتحفظ محليًا وتترفع لوحدها أول ما النت يرجع)، وأثناء
/// رفع أي عملية في الانتظار.
class _SyncBanner extends StatelessWidget {
  const _SyncBanner();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: SyncManager.instance,
      builder: (context, _) {
        final sync = SyncManager.instance;
        if (sync.isOnline && sync.pendingCount == 0) return const SizedBox.shrink();
        final offline = !sync.isOnline;
        return Material(
          color: offline ? AppColors.amber : AppColors.green,
          child: SafeArea(
            top: false,
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  Icon(offline ? Icons.cloud_off : Icons.cloud_sync, size: 16, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      offline
                          ? (sync.pendingCount > 0
                              ? 'غير متصل — ${sync.pendingCount} عملية محفوظة على الجهاز، هتترفع أول ما النت يرجع'
                              : 'غير متصل — بتراجع آخر بيانات محفوظة على الجهاز')
                          : 'جارٍ رفع ${sync.pendingCount} عملية محفوظة على الجهاز…',
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                  if (!offline && sync.pendingCount > 0)
                    TextButton(
                      onPressed: () => SyncManager.instance.flush(),
                      child: const Text('مزامنة الآن', style: TextStyle(color: Colors.white)),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// شريط علوي موحد: (زر القائمة أو رجوع) + العنوان + (اختياري) أزرار.
/// كل شاشة تستخدمه لتطابق المرجع.
///
/// [showMenu] (افتراضي true) يعرض زر القائمة الذي يفتح الدرج الجذري عبر
/// HomeShell.scaffoldKey — يعمل من داخل أي Scaffold متداخل. الشاشات المفتوحة
/// فوق الـ Shell (كشف حساب مثلًا) تمرر false لتظهر زر رجوع بدلًا منه.
class AppHeader extends StatelessWidget implements PreferredSizeWidget {
  const AppHeader({
    super.key,
    this.title,
    this.actions = const [],
    this.showMenu = true,
    this.showBack = false,
  });
  final String? title;
  final List<Widget> actions;
  final bool showMenu;

  /// زر رجوع بدل زر القائمة — لكل الشاشات ما عدا الرئيسية.
  final bool showBack;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(
      centerTitle: true,
      backgroundColor: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      foregroundColor: AppColors.navy,
      elevation: 0,
      scrolledUnderElevation: 0,
      automaticallyImplyLeading: false,
      leadingWidth: 58,
      // حدّ سفلي رفيع بدل الظل: الشريط يلتصق بالمحتوى بدون فاصل بصري ثقيل.
      shape: const Border(bottom: BorderSide(color: AppColors.border)),
      leading: showBack
          ? Padding(
              padding: const EdgeInsets.fromLTRB(8, 9, 0, 9),
              child: IconButton(
                tooltip: 'رجوع',
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.background,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.xs)),
                ),
                icon: const Icon(Icons.arrow_forward_rounded, size: 20, color: AppColors.navy),
                onPressed: () {
                  // شاشة مفتوحة فوق غيرها → رجوع عادي؛ قسم داخل القائمة → الرئيسية.
                  final nav = Navigator.of(context);
                  if (nav.canPop()) {
                    nav.pop();
                  } else {
                    HomeShell.goHome();
                  }
                },
              ),
            )
          : showMenu
          ? Padding(
              padding: const EdgeInsets.fromLTRB(8, 9, 0, 9),
              child: IconButton(
                tooltip: 'القائمة الجانبية',
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.background,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.xs)),
                ),
                icon: const Icon(Icons.menu_rounded, size: 20, color: AppColors.navy),
                onPressed: () {
                  final root = HomeShell.scaffoldKey.currentState;
                  if (root == null || !root.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('القائمة الجانبية غير متاحة هنا')),
                    );
                    return;
                  }
                  root.openDrawer();
                },
              ),
            )
          : const BackButton(),
      title: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title == 'ضرايبي') ...[
            const HesabatakLogo(size: 26),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text(title ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                    color: AppColors.navy)),
          ),
        ],
      ),
      actions: actions,
    );
  }
}



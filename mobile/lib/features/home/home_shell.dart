import 'package:flutter/material.dart';
import '../../core/session.dart';
import '../../core/support.dart';
import '../../core/sync_manager.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../accounts/chart_of_accounts_screen.dart';
import '../capital/capital_screen.dart';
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
import '../more/more_screen.dart';
import '../taxes/taxes_screen.dart';
import '../payroll/payroll_screen.dart';
import '../operations/new_operation_sheet.dart';

/// الهيكل الرئيسي: شريط سفلي بخمس خانات وزر + كبير في الوسط على الموبايل،
/// وقائمة جانبية ثابتة على الشاشات العريضة — حسب مواصفة الواجهة.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  /// مفتاح جذر التطبيق: أزرار القائمة في الشاشات تفتح الدرج عبره.
  static final GlobalKey<ScaffoldState> scaffoldKey = GlobalKey<ScaffoldState>();

  static const groups = <AppDrawerGroup>[
    AppDrawerGroup('نظرة عامة', [
      ('الرئيسية', Icons.space_dashboard_rounded),
    ]),
    AppDrawerGroup('المحاسبة اليومية', [
      ('المبيعات', Icons.receipt_long_rounded),
      ('المشتريات', Icons.shopping_bag_rounded),
      ('المصروفات', Icons.payments_rounded),
      ('الأصناف', Icons.inventory_2_rounded),
    ]),
    AppDrawerGroup('الأطراف والأموال', [
      ('العملاء', Icons.groups_rounded),
      ('الموردون', Icons.local_shipping_rounded),
      ('البنوك', Icons.account_balance_rounded),
      ('الخزنة والبنك', Icons.account_balance_wallet_rounded),
      ('الأصول الثابتة', Icons.apartment_rounded),
      ('رأس المال والأرصدة الافتتاحية', Icons.savings_rounded),
    ]),
    AppDrawerGroup('الدفاتر والتقارير', [
      ('شجرة الحسابات', Icons.account_tree_rounded),
      ('التقارير', Icons.insights_rounded),
      ('الإقرارات الضريبية', Icons.percent_rounded),
      ('الأجور والمرتبات', Icons.badge_rounded),
    ]),
    AppDrawerGroup('النظام', [
      ('الإعدادات', Icons.settings_rounded),
    ]),
  ];

  static ValueChanged<String>? onNavigate;
  static void goHome() => onNavigate?.call('الرئيسية');

  static ValueChanged<String>? onSectionRefresh;
  static void refreshCurrent() => onSectionRefresh?.call('refresh');

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  String _current = 'الرئيسية';

  void _go(String section) {
    if (!mounted) return;
    setState(() => _current = section);
  }

  @override
  void initState() {
    super.initState();
    HomeShell.onSectionRefresh = (_) {
      if (mounted) setState(() {});
    };
    HomeShell.onNavigate = _go;
  }

  @override
  void dispose() {
    HomeShell.onSectionRefresh = null;
    HomeShell.onNavigate = null;
    super.dispose();
  }

  void _openNewOperation() {
    showNewOperationSheet(
      context,
      onOpenSection: _go,
      onDone: HomeShell.refreshCurrent,
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = AppSession.instance;
    final wide = MediaQuery.sizeOf(context).width >= 900;

    final content = Column(
      children: [
        const _SyncBanner(),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: KeyedSubtree(key: ValueKey(_current), child: _buildScreen(_current)),
          ),
        ),
      ],
    );

    final scaffold = Scaffold(
      key: HomeShell.scaffoldKey,
      drawer: AppDrawer(
        groups: HomeShell.groups,
        current: _current,
        onSelect: _go,
        userName: session.userName ?? 'مستخدم',
        companyName: session.companyName ?? '',
        onLogout: () => AppSession.instance.logout(),
      ),
      body: Row(
        children: [
          if (wide)
            _SideBar(
              current: _current,
              onSelect: _go,
              onNew: _openNewOperation,
              userName: session.userName ?? 'مستخدم',
              companyName: session.companyName ?? '',
            ),
          Expanded(
            child: wide
                ? Stack(
                    children: [
                      content,
                      const Positioned(left: 16, bottom: 16, child: _WhatsAppFab()),
                    ],
                  )
                : Column(
                    children: [
                      Expanded(
                        child: Stack(
                          children: [
                            content,
                            // زر واتساب عائم يسار أسفل، مرفوع فوق الشريط
                            // السفلي وبعيد عن زر + الوسط (البند 8).
                            const Positioned(
                                left: 16, bottom: 12, child: _WhatsAppFab()),
                          ],
                        ),
                      ),
                      _BottomBar(
                        current: _current,
                        onSelect: _go,
                        onNew: _openNewOperation,
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
    return scaffold;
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
      case 'رأس المال والأرصدة الافتتاحية':
        return const CapitalScreen();
      case 'شجرة الحسابات':
        return const ChartOfAccountsScreen();
      case 'التقارير':
        return const ReportsScreen();
      case 'الإقرارات الضريبية':
        return const TaxesScreen();
      case 'الأجور والمرتبات':
        return PayrollScreen(onOpenSection: _go);
      case 'الإعدادات':
        return const SettingsScreen();
      case 'المزيد':
        return MoreScreen(onOpenSection: _go);
      default:
        return const DashboardScreen();
    }
  }
}

/// الشريط السفلي: الرئيسية، العملاء، (+) في الوسط، الموردون، المزيد.
class _BottomBar extends StatelessWidget {
  const _BottomBar({required this.current, required this.onSelect, required this.onNew});

  final String current;
  final ValueChanged<String> onSelect;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final tabs = <(String, IconData, IconData)>[
      ('الرئيسية', Icons.home_outlined, Icons.home_rounded),
      ('العملاء', Icons.groups_outlined, Icons.groups_rounded),
      ('__new__', Icons.add, Icons.add),
      ('الموردون', Icons.local_shipping_outlined, Icons.local_shipping_rounded),
      ('المزيد', Icons.grid_view_outlined, Icons.grid_view_rounded),
    ];
    return SizedBox(
      height: 84,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: const BoxDecoration(
                color: AppColors.surface,
                border: Border(top: BorderSide(color: AppColors.line)),
              ),
              child: SafeArea(
                top: false,
                child: Row(
                  children: [
                    for (final (label, outline, filled) in tabs)
                      Expanded(
                        child: label == '__new__'
                            ? const SizedBox.shrink()
                            : InkWell(
                                onTap: () => onSelect(label),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      label == current ? filled : outline,
                                      size: 23,
                                      color: label == current
                                          ? AppColors.accent
                                          : AppColors.muted,
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      label,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: label == current
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: label == current
                                            ? AppColors.accent
                                            : AppColors.muted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            top: -30,
            left: 0,
            right: 0,
            child: Center(child: _NewOperationButton(onNew: onNew)),
          ),
        ],
      ),
    );
  }
}

/// زر + الكبير (البند 6): دايرة 64px بتدرّج هادئ (تركوازي → أخضر داكن)،
/// ظل ملوّن ناعم، حلقة نبض خفيفة، تصغير 0.94 عند الضغط، ودوران 45° لـ «×»
/// عند الفتح. بيحترم «تقليل الحركة».
class _NewOperationButton extends StatefulWidget {
  const _NewOperationButton({required this.onNew});

  final VoidCallback onNew;

  @override
  State<_NewOperationButton> createState() => _NewOperationButtonState();
}

class _NewOperationButtonState extends State<_NewOperationButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  bool _pressed = false;
  bool _opened = false;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 2400));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // «تقليل الحركة»: بدون حلقة نبض.
    if (MediaQuery.of(context).disableAnimations) {
      _pulse.value = 1;
    } else if (!_pulse.isAnimating && !_opened) {
      _pulse.repeat();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  void _tap() {
    setState(() => _opened = true);
    widget.onNew();
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      if (mounted) setState(() => _opened = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.of(context).disableAnimations;
    return Semantics(
      button: true,
      label: 'عملية جديدة',
      child: GestureDetector(
        onTap: _tap,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        child: SizedBox(
          width: 76,
          height: 76,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (!reduceMotion)
                AnimatedBuilder(
                  animation: _pulse,
                  builder: (context, _) {
                    final t = _pulse.value;
                    return Transform.scale(
                      scale: 1 + 0.12 * t,
                      child: Opacity(
                        opacity: (1 - t).clamp(0.0, 1.0) * 0.35,
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: const BoxDecoration(
                            color: AppColors.accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              AnimatedScale(
                scale: _pressed ? 0.94 : 1,
                duration: const Duration(milliseconds: 110),
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xFF1FA6A0), Color(0xFF0F6E5C)],
                    ),
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.bg, width: 5),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF0F6E5C).withOpacity(0.28),
                        blurRadius: 16,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: AnimatedRotation(
                    turns: _opened ? 0.125 : 0,
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: const Icon(Icons.add_rounded,
                        color: Colors.white, size: 32),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// زر واتساب العائم (البند 8): دايرة 56px خضراء بتاعة واتساب، على يسار
/// الشاشة فوق الشريط السفلي، وبيفتح محادثة برسالة عربية جاهزة.
class _WhatsAppFab extends StatelessWidget {
  const _WhatsAppFab();

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'تواصل معنا على واتساب',
      child: Semantics(
        button: true,
        label: 'تواصل معنا على واتساب',
        child: Material(
          color: const Color(0xFF25D366),
          shape: const CircleBorder(),
          elevation: 4,
          shadowColor: const Color(0x5525D366),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () async {
              final ok = await openWhatsAppSupport(
                  message: 'أهلاً، محتاج مساعدة في برنامج ضرايبي');
              if (!ok && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                        'تعذر فتح واتساب — اكتب الرقم: $supportPhoneDisplay'),
                  ),
                );
              }
            },
            child: const SizedBox(
              width: 56,
              height: 56,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Icon(Icons.chat_bubble_rounded, color: Colors.white, size: 34),
                  Icon(Icons.phone_rounded, color: Color(0xFF25D366), size: 16),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// القائمة الجانبية الثابتة للشاشات العريضة.
class _SideBar extends StatelessWidget {
  const _SideBar({
    required this.current,
    required this.onSelect,
    required this.onNew,
    required this.userName,
    required this.companyName,
  });

  final String current;
  final ValueChanged<String> onSelect;
  final VoidCallback onNew;
  final String userName;
  final String companyName;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 256,
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(left: BorderSide(color: AppColors.line)),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
              child: Row(
                children: [
                  const HesabatakLogo(size: 32),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('ضرايبي',
                            style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: AppColors.text)),
                        Text(
                          companyName.isEmpty ? 'حسابات مشروعك' : companyName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11, color: AppColors.muted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: FilledButton.icon(
                onPressed: onNew,
                icon: const Icon(Icons.add_rounded, size: 20),
                label: const Text('عملية جديدة'),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
                children: [
                  for (var g = 0; g < HomeShell.groups.length; g++) ...[
                    Padding(
                      padding: EdgeInsets.fromLTRB(10, g == 0 ? 2 : 12, 10, 4),
                      child: Text(
                        HomeShell.groups[g].title,
                        style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.muted),
                      ),
                    ),
                    for (final (title, icon) in HomeShell.groups[g].items)
                      _SideItem(
                        title: title,
                        icon: icon,
                        active: title == current,
                        onTap: () => onSelect(title),
                      ),
                  ],
                ],
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              child: Row(
                children: [
                  const CircleAvatar(
                    radius: 15,
                    backgroundColor: AppColors.accentSoft,
                    child: Icon(Icons.person_outline_rounded,
                        size: 17, color: AppColors.accent),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(userName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.text)),
                  ),
                  IconButton(
                    tooltip: 'تسجيل الخروج',
                    onPressed: () => AppSession.instance.logout(),
                    icon: const Icon(Icons.logout_rounded,
                        size: 18, color: AppColors.muted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SideItem extends StatelessWidget {
  const _SideItem({
    required this.title,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  final String title;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.ctl),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: active ? AppColors.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.ctl),
          ),
          child: Row(
            children: [
              Icon(icon,
                  size: 19,
                  color: active ? AppColors.accent : AppColors.muted),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? AppColors.accent : AppColors.text2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// OFFLINE-FIRST: اللافتة تظهر عند انقطاع الإنترنت أو أثناء رفع أي عملية.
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
          color: offline ? AppColors.amberSoft : AppColors.okFg,
          child: SafeArea(
            top: false,
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  Icon(offline ? Icons.cloud_off : Icons.cloud_sync,
                      size: 16, color: Colors.white),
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
                      child: const Text('مزامنة الآن',
                          style: TextStyle(color: Colors.white)),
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
      foregroundColor: AppColors.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      automaticallyImplyLeading: false,
      leadingWidth: 58,
      shape: const Border(bottom: BorderSide(color: AppColors.line)),
      leading: showBack
          ? Padding(
              padding: const EdgeInsets.fromLTRB(8, 9, 0, 9),
              child: IconButton(
                tooltip: 'رجوع',
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.bg,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.ctl)),
                ),
                icon: const Icon(Icons.arrow_forward_rounded,
                    size: 20, color: AppColors.text),
                onPressed: () {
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
                      backgroundColor: AppColors.bg,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadius.ctl)),
                    ),
                    icon: const Icon(Icons.menu_rounded,
                        size: 20, color: AppColors.text),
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
                    fontWeight: FontWeight.w700,
                    color: AppColors.text)),
          ),
        ],
      ),
      actions: actions,
    );
  }
}

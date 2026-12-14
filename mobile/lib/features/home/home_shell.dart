import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;
import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/company_features.dart';
import '../../core/session.dart';
import '../../core/sync_manager.dart';
import '../../core/theme_controller.dart';
import '../../core/unsaved_changes.dart';
import '../../ui/fancy.dart';
import '../../ui/page_layout.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../notifications/notifications_sheet.dart';
import '../settings/account_screen.dart';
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
import '../companies/companies_screen.dart';
import '../reports/reports_screen.dart';
import '../settings/settings_screen.dart';
import '../more/more_screen.dart';
import '../more/contact_form_sheet.dart';
import '../taxes/taxes_screen.dart';
import '../payroll/payroll_screen.dart';
import '../operations/new_operation_sheet.dart';
import '../../ui/app_icon_badge.dart';
import '../../ui/app_icons.dart';

/// الهيكل الرئيسي: شريط سفلي بخمس خانات وزر + كبير في الوسط على الموبايل،
/// وقائمة جانبية ثابتة على الشاشات العريضة — حسب مواصفة الواجهة.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  /// مفتاح جذر التطبيق: أزرار القائمة في الشاشات تفتح الدرج عبره.
  static final GlobalKey<ScaffoldState> scaffoldKey = GlobalKey<ScaffoldState>();

  /// ترتيب الشاشات الوحيد في البرنامج: القائمة الجانبية والدرج وشريط
  /// الأيقونات وشاشة «المزيد» كلهم بيقروا من هنا، فالأسماء والترتيب ما
  /// يختلفوش بين شاشة والتانية (كانوا مكتوبين مرتين بأسماء مختلفة).
  /// الترتيب على دورة الشغل اليومي: حركة، مخزون، أطراف، أموال، دفاتر.
  static const groups = <AppDrawerGroup>[
    AppDrawerGroup('نظرة عامة', [
      ('الرئيسية', AppIcons.dashboard),
    ]),
    AppDrawerGroup('الحركة اليومية', [
      ('المبيعات', AppIcons.sales),
      ('المشتريات', AppIcons.purchases),
      ('المصروفات', AppIcons.expenses),
    ]),
    AppDrawerGroup('المخزون', [
      ('الأصناف', AppIcons.inventory),
    ]),
    AppDrawerGroup('الأطراف', [
      ('العملاء', AppIcons.customers),
      ('الموردون', AppIcons.suppliers),
    ]),
    AppDrawerGroup('الأموال', [
      ('الخزنة والبنك', AppIcons.cashBank),
      ('الحسابات البنكية', AppIcons.banks),
      ('الأصول الثابتة', AppIcons.assets),
      ('رأس المال والأرصدة الافتتاحية', AppIcons.capital),
    ]),
    AppDrawerGroup('الدفاتر والتقارير', [
      ('شجرة الحسابات', AppIcons.accounts),
      ('التقارير', AppIcons.reports),
      ('الإقرارات الضريبية', AppIcons.taxReturns),
      ('الأجور والمرتبات', AppIcons.payroll),
    ]),
    AppDrawerGroup('النظام', [
      ('الإعدادات', AppIcons.settings),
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

  /// البند 20-1: مؤقّت نافذة الضغطتين في الرئيسية — شغّال يعني «الضغطة
  /// الأولى اتسجلت»، والضغطة الثانية وهي شغّال بتخرج من البرنامج.
  Timer? _exitWindow;

  void _go(String section) {
    if (!mounted) return;
    setState(() => _current = section);
  }

  /// زر الرجوع (أندرويد أو متصفح PWA):
  /// 1) شاشة مفتوحة فوق الهيكل → رجوع عادي،
  /// 2) بيانات غير محفوظة → تأكيد قبل ما تضيع،
  /// 3) تبويب غير الرئيسية → الرئيسية،
  /// 4) الرئيسية → ضغطة أولى تحذير، والتانية خلال ثانيتين بتخرج.
  Future<void> _handleBack() async {
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
      return;
    }
    if (UnsavedChanges.instance.hasUnsaved) {
      final discard = await _confirmDiscard();
      if (discard != true || !mounted) return;
    }
    if (_current != 'الرئيسية') {
      _go('الرئيسية');
      return;
    }
    if (_exitWindow?.isActive ?? false) {
      _exitWindow!.cancel();
      _exitWindow = null;
      SystemNavigator.pop();
      return;
    }
    _exitWindow = Timer(const Duration(seconds: 2), () => _exitWindow = null);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('اضغط مرة أخرى للخروج'),
          duration: Duration(seconds: 2),
        ),
      );
  }

  Future<bool?> _confirmDiscard() {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('تتجاهل التغييرات؟'),
        content: const Text('فيه بيانات لسه متسجلتش. لو رجعت دلوقتي هتضيع.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('متابعة التعديل'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('تجاهل'),
          ),
        ],
      ),
    );
  }

  

  @override
  void initState() {
    super.initState();
    HomeShell.onSectionRefresh = (_) {
      if (mounted) setState(() {});
    };
    HomeShell.onNavigate = _go;
    // تبديل الشركة لازم يعيد بناء المحتوى عشان القسم الحالي يحمّل بيانات
    // الشركة الجديدة — المفتاح تحت بيحمل companyId لكده.
    AppSession.instance.addListener(_onSessionChanged);
    // حالة المخزون (مفعّل/موقف) لازم تكون معروفة قبل رسم أي شاشة، عشان
    // الكميات وتقارير المخزون تختفي فورًا لما المفتاح يتقفل (البند 20-5).
    _loadFeatures();
    CompanyFeatures.instance.addListener(_onFeaturesChanged);
  }

  /// إعدادات الشركة (المخزون/وضع الأصناف) — قراءة واحدة عند الفتح وكل
  /// تبديل شركة، بدون تعطيل الرسم.
  void _loadFeatures() {
    CompanyFeatures.instance.load(
      ApiClient(baseUrl: AppConfig.apiBaseUrl),
      AppConfig.companyId,
    );
  }

  void _onFeaturesChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _exitWindow?.cancel();
    CompanyFeatures.instance.removeListener(_onFeaturesChanged);
    AppSession.instance.removeListener(_onSessionChanged);
    HomeShell.onSectionRefresh = null;
    HomeShell.onNavigate = null;
    super.dispose();
  }

  void _onSessionChanged() {
    if (mounted) setState(() {});
    _loadFeatures();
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
    final width = MediaQuery.sizeOf(context).width;
    // Patch 14: تخطيط واحد متسق — موبايل < 720 كما هو، شريط أيقونات
    // 72px للتابلت، وقائمة جانبية ثابتة 264px للديسكتوب.
    final desktop = width >= AppBreakpoints.desktopMin;
    final mobile = width < AppBreakpoints.mobileMax;

    final content = Column(
      children: [
        const _SyncBanner(),
        const InstallTopBanner(),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: PageLayoutScope(
              reservedWidth: desktop
                  ? AppBreakpoints.sidebarWidth
                  : (mobile ? 0 : AppBreakpoints.railWidth),
              // companyId جزء من المفتاح: تبديل الشركة يخلق شاشة جديدة
              // للقسم الحالي بدل ما يعيد استخدام بيانات الشركة القديمة.
              child: KeyedSubtree(
                  key: ValueKey('$_current|${session.companyId}'),
                  child: _buildScreen(_current)),
            ),
          ),
        ),
      ],
    );

    final scaffold = Scaffold(
      key: HomeShell.scaffoldKey,
      // «تواصل معنا» بقى صف عادي في «المزيد» وفي القائمة الجانبية — مفيش
      // زر عائم يغطي صفوف القوائم.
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
          if (desktop)
            SideBar(
              current: _current,
              onSelect: _go,
              onNew: _openNewOperation,
              userName: session.userName ?? 'مستخدم',
              companyName: session.companyName ?? '',
            )
          else if (!mobile)
            _IconRail(
              current: _current,
              onSelect: _go,
              onNew: _openNewOperation,
            ),
          Expanded(
            child: mobile ? _withBottomBar(context, content) : content,
          ),
        ],
      ),
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleBack();
      },
      child: scaffold,
    );
  }

  /// كل المحتوى بيقف فوق الشريط السفلي: هامش سفلي = ارتفاع الشريط + المنطقة
  /// الآمنة، فآخر عنصر في أي قائمة قابلة للتمرير يبقى ظاهر ومش مغطي.
  Widget _withBottomBar(BuildContext context, Widget content) {
    final media = MediaQuery.of(context);
    final space = _BottomBar.height + media.padding.bottom;
    return Stack(
      children: [
        Positioned.fill(
          child: Padding(
            padding: EdgeInsets.only(bottom: space),
            child: MediaQuery(
              data: media.copyWith(
                  padding: media.padding.copyWith(bottom: 0)),
              child: content,
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: _BottomBar(
            current: _current,
            onSelect: _go,
            onNew: _openNewOperation,
          ),
        ),
      ],
    );
  }

  Widget _buildScreen(String section) {
    switch (section) {
      case 'المبيعات':
        return const SalesInvoiceScreen();
      case 'المشتريات':
        return const PurchaseInvoiceScreen();
      case 'المصروفات':
        return ExpensesScreen();
      case 'العملاء':
        return const CustomersScreen();
      case 'الموردون':
        return const SuppliersScreen();
      case 'الحسابات البنكية':
        return const BanksScreen();
      case 'الأصناف':
        return const InventoryScreen();
      case 'الخزنة والبنك':
        return TreasuryScreen();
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

  static const double height = 104;

  @override
  Widget build(BuildContext context) {
    final tabs = <(String, IconData)>[
      ('الرئيسية', AppIcons.home),
      ('العملاء', AppIcons.customers),
      ('__new__', AppIcons.add),
      ('الموردون', AppIcons.suppliers),
      ('المزيد', AppIcons.grid),
    ];
    return SafeArea(
      top: false,
      child: SizedBox(
        key: const Key('app-bottom-bar'),
        height: height,
        child: Stack(
          children: [
            Positioned(
              left: 14,
              right: 14,
              bottom: 10,
              height: 72,
              child: GlassSurface(
                child: Material(
                  type: MaterialType.transparency,
                  child: Stack(
                    children: [
                      Row(
                        children: [
                          for (final (label, icon) in tabs)
                            Expanded(
                              child: label == '__new__'
                                  ? const SizedBox.shrink()
                                  : _tab(label, icon),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Center(child: _NewOperationButton(onNew: onNew)),
            ),
          ],
        ),
      ),
    );
  }

  /// كل عنصر أيقونة duotone بلون خافت، والمحدد fill داخل كبسولة بلون
  /// الأساسي الخفيف والنص بالأساسي.
  Widget _tab(String label, IconData icon) {
    final selected = label == current;
    return InkWell(
      onTap: () => onSelect(label),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            height: AppIconBadgeSize.nav,
            child: Center(
              child: selected
                  ? AppIconBadge(
                      icon: icon,
                      tone: AppColors.accent,
                      size: AppIconBadgeSize.nav,
                      filled: true,
                      pill: true,
                    )
                  : AppDuotoneIcon(
                      icon: icon, color: AppColors.muted, size: 28),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? AppColors.accent : AppColors.muted,
            ),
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
                          decoration: BoxDecoration(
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
                    child: const Icon(AppIcons.add,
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

/// القائمة الجانبية الثابتة للديسكتوب (264px) — بتمرّر بنفسها عند قِصر
/// النافذة، وكتلة المستخدم/الخروج مثبّتة في الأسفل وظاهرة بالكامل.
class SideBar extends StatelessWidget {
  const SideBar({
    super.key,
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
      key: const Key('app-sidebar'),
      width: 264,
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(left: BorderSide(color: AppColors.line)),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
              child: Row(
                children: [
                  const HesabatakLogo(size: 34),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('ضرايبي',
                            style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                color: AppColors.text)),
                        const SizedBox(height: 2),
                        Text(
                          companyName.isEmpty ? 'حسابات مشروعك' : companyName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: AppColors.text2),
                        ),
                      ],
                    ),
                  ),
                  // البند 17: تبديل الشركة أو إنشاء واحدة جديدة من الديسكتوب.
                  IconButton(
                    key: const Key('sidebar-companies'),
                    tooltip: 'شركاتي — تبديل أو إضافة',
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                            builder: (_) => const CompaniesScreen())),
                    icon: Icon(AppIcons.company,
                        size: 20, color: AppColors.text2),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: FilledButton.icon(
                onPressed: onNew,
                icon: const Icon(AppIcons.add, size: 20),
                label: const Text('عملية جديدة'),
                // من غير textStyle محلي: الثيم بيحدد PlexArabic 15/w600،
                // وتجاوزه كان بيرجّع خط افتراضي بلا حروف عربية.
                style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 46)),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              // تلاشي خفيف عند آخر القائمة: الصف المقطوع ما يبانش كأنه عيب.
              child: ShaderMask(
                shaderCallback: (rect) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.white, Colors.white, Colors.transparent],
                  stops: [0, 0.96, 1],
                ).createShader(rect),
                blendMode: BlendMode.dstIn,
                child: Scrollbar(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
                  children: [
                    for (var g = 0; g < HomeShell.groups.length; g++) ...[
                      Padding(
                        padding: EdgeInsets.fromLTRB(10, g == 0 ? 2 : 16, 10, 6),
                        child: Text(
                          HomeShell.groups[g].title,
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.2,
                              color: AppColors.muted),
                        ),
                      ),
                      for (final (title, icon) in HomeShell.groups[g].items)
                        SideNavItem(
                          title: title,
                          icon: icon,
                          active: title == current,
                          onTap: () => onSelect(title),
                        ),
                    ],
                  ],
                ),
              ),
              ),
            ),
            // «تواصل معنا» آخر صف في مجموعة النظام — من غير فاصل عشان
            // يبان جزء منها زي ما هو في الترتيب المعتمد.
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
              child: SideNavItem(
                title: 'تواصل معنا',
                icon: AppIcons.chat,
                active: false,
                onTap: () => showContactFormSheet(context),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 8, 12),
              child: Row(
                children: [
                  AppIconBadge(
                    icon: AppIcons.user,
                    tone: AppIconTone.accent,
                    size: AppIconBadgeSize.list,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(userName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: AppColors.text)),
                        Text(
                          AppSession.instance.userEmail ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12, color: AppColors.muted),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'تسجيل الخروج',
                    onPressed: () => AppSession.instance.logout(),
                    icon: Icon(AppIcons.logout,
                        size: 20, color: AppColors.text2),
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

/// شريط أيقونات 72px للتابلت — أيقونات فقط مع تلميحات، والدرج الكامل
/// متاح من زر القائمة.
class _IconRail extends StatelessWidget {
  const _IconRail({
    required this.current,
    required this.onSelect,
    required this.onNew,
  });

  final String current;
  final ValueChanged<String> onSelect;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('app-rail'),
      width: AppBreakpoints.railWidth,
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(left: BorderSide(color: AppColors.line)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: HesabatakLogo(size: 32),
            ),
            IconButton(
              tooltip: 'القائمة الكاملة',
              onPressed: () => HomeShell.scaffoldKey.currentState?.openDrawer(),
              icon: const Icon(AppIcons.menu, size: 20),
            ),
            const SizedBox(height: 2),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                children: [
                  for (final group in HomeShell.groups)
                    for (final (title, icon) in group.items)
                      SideNavItem(
                        title: title,
                        icon: icon,
                        active: title == current,
                        onTap: () => onSelect(title),
                        compact: true,
                      ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 10, top: 4),
              child: IconButton.filled(
                tooltip: 'عملية جديدة',
                onPressed: onNew,
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.accentFill,
                  foregroundColor: AppColors.onAccent,
                  fixedSize: const Size(44, 44),
                ),
                icon: const Icon(AppIcons.add, size: 24),
              ),
            ),
          ],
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
                  Icon(offline ? AppIcons.cloudOff : AppIcons.cloudSync,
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
    this.showBell = false,
  });
  final String? title;
  final List<Widget> actions;
  final bool showMenu;

  /// زر التنبيهات — يظهر دائمًا لو true، وعلى الديسكتوب افتراضيًا.
  final bool showBell;

  /// زر رجوع بدل زر القائمة — لكل الشاشات ما عدا الرئيسية.
  final bool showBack;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final desktop = AppBreakpoints.isDesktop(context);
    final canPop = ModalRoute.of(context)?.canPop ?? false;
    // على الديسكتوب: لا همبرجر (القائمة ثابتة)، ولا سهم رجوع إلا في شاشة
    // مدفوعة فعلًا فوق الهيكل.
    final showLeading = desktop ? (showBack && canPop) : true;
    final bell = IconButton(
      tooltip: 'التنبيهات',
      icon: const Icon(AppIcons.notifications),
      onPressed: () => showNotificationsSheet(context),
    );
    return AppBar(
      centerTitle: !desktop,
      toolbarHeight: kToolbarHeight,
      titleSpacing: desktop ? 24 : NavigationToolbar.kMiddleSpacing,
      backgroundColor: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      foregroundColor: AppColors.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      automaticallyImplyLeading: false,
      leadingWidth: 58,
      shape: Border(bottom: BorderSide(color: AppColors.line)),
      leading: !showLeading
          ? null
          : showBack
          ? Padding(
              padding: const EdgeInsets.fromLTRB(8, 9, 0, 9),
              child: IconButton(
                tooltip: 'رجوع',
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.bg,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.ctl)),
                ),
                icon: Icon(AppIcons.arrowForward,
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
                    icon: Icon(AppIcons.menu,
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
          // الشعار مش بيتكرر على الديسكتوب — موجود في القائمة الجانبية بس.
          if (!desktop && title == 'ضرايبي') ...[
            const HesabatakLogo(size: 26),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text(title ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: desktop ? 24 : 17,
                    fontWeight: FontWeight.w700,
                    color: AppColors.text)),
          ),
        ],
      ),
      actions: [
        ...actions,
        const ThemeToggleButton(),
        if (showBell || desktop) bell,
        if (desktop) const _UserMenu(),
        if (desktop) const SizedBox(width: 8),
      ],
    );
  }
}

/// زر تبديل سريع بين الوضع الفاتح والداكن في كل شاشة.
class ThemeToggleButton extends StatelessWidget {
  const ThemeToggleButton({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = ThemeController.instance;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final dark = controller.isDark;
        return IconButton(
          key: const Key('theme-toggle'),
          tooltip: dark ? 'الوضع الفاتح' : 'الوضع الداكن',
          onPressed: () => controller
              .setMode(dark ? ThemeMode.light : ThemeMode.dark),
          icon: Icon(
            dark ? AppIcons.sun : AppIcons.moon,
            color: dark ? AppColors.amber : AppColors.text2,
          ),
        );
      },
    );
  }
}

/// قائمة المستخدم في شريط الأدوات (ديسكتوب): حسابي / الإعدادات / خروج.
class _UserMenu extends StatelessWidget {
  const _UserMenu();

  @override
  Widget build(BuildContext context) {
    final name = AppSession.instance.userName ?? 'مستخدم';
    final initial = name.characters.first.toUpperCase();
    return PopupMenuButton<String>(
      tooltip: 'حسابي',
      offset: const Offset(0, 46),
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.ctl)),
      onSelected: (value) {
        switch (value) {
          case 'account':
            Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const AccountScreen()));
          case 'settings':
            HomeShell.onNavigate?.call('الإعدادات');
          case 'logout':
            AppSession.instance.logout();
        }
      },
      itemBuilder: (context) => const [
        PopupMenuItem(value: 'account', child: Text('حسابي')),
        PopupMenuItem(value: 'settings', child: Text('الإعدادات')),
        PopupMenuItem(value: 'logout', child: Text('تسجيل الخروج')),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: CircleAvatar(
          radius: 16,
          backgroundColor: AppColors.accentSoft,
          child: Text(initial,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.accent)),
        ),
      ),
    );
  }
}

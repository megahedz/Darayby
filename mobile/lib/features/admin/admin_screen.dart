import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/session.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../settings/two_factor_screen.dart';

/// «لوحة الإدارة» — أدمن المنصة فقط (Patch 6 + Patch 7).
///
/// ما بتظهرش إلا لو السيرفر قال is_platform_admin = true في /auth/me،
/// وكل مسارات /admin/* ترجع 404 لأي حد تاني. الحقول المعروضة هي
/// المسموحة فقط: اسم الشركة، الإيميل، الموبايل، تاريخ التسجيل، آخر ظهور،
/// الحالة، عدد المستخدمين + إحصائيات مجمّعة + صندوق «رسائل التواصل».
/// ممنوع أي فاتورة/قيد/رصيد/عميل/مورد/راتب/رقم قومي/بطاقة ضريبية/بنك.
class AdminScreen extends StatefulWidget {
  const AdminScreen({super.key});

  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends State<AdminScreen>
    with SingleTickerProviderStateMixin {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  late final TabController _tabs = TabController(length: 3, vsync: this);
  List<dynamic> _users = const [];
  List<dynamic> _messages = const [];
  Map<String, dynamic> _stats = const {};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  /// Patch 10: اللوحة محمية بـ2FA. بنفتح جلسة إدارة 15 دقيقة بكود واحد
  /// (POST /admin/session) بدل ما نطلب الكود في كل طلب.
  Future<void> _load() async {
    if (ApiClient.adminSessionToken == null) {
      final opened = await _openAdminSession();
      if (!opened) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error = 'لأمان حسابك: لازم كود المصادقة الثنائية (6 أرقام) لفتح '
              'لوحة الإدارة.';
        });
        return;
      }
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final users = await _api.adminUsers();
      final messages = await _api.adminSupportMessages();
      final stats = await _api.adminStats();
      if (!mounted) return;
      setState(() {
        _users = users;
        _messages = messages;
        _stats = stats;
        _loading = false;
      });
    } catch (error) {
      final code = error is ApiException ? error.code : null;
      if (code == 'admin_2fa_code_required' || code == 'admin_fresh_login_required') {
        // الجلسة خلصت (15 دقيقة) أو الدخول قديم — نطلب الكود تاني.
        ApiClient.clearAdminSession();
      }
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = (error is ApiException ? error.serverMessage : null) ??
            'تعذر تحميل بيانات اللوحة. سجّل الدخول من جديد وحاول تاني.';
      });
    }
  }

  /// شيت كود 6 أرقام أو كود استرداد → جلسة إدارة. لو 2FA لسه مش مفعّلة
  /// بنفتح شاشة التفعيل.
  Future<bool> _openAdminSession() async {
    final controller = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('كود المصادقة الثنائية'),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.text,
            maxLength: 12,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(
              // Patch 13: كود الاسترداد بديل لو الموبايل ضاع.
              labelText: 'كود 6 أرقام أو كود استرداد',
              helperText: 'مثال: 123456 أو ABCD-EFGH',
              counterText: '',
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
            TextButton(
                onPressed: () => Navigator.pop(ctx, controller.text.trim()),
                child: const Text('فتح اللوحة')),
          ],
        ),
      ),
    );
    if (code == null || code.isEmpty) return false;
    try {
      await _api.openAdminSession(code);
      return true;
    } on ApiException catch (error) {
      if (error.code == 'admin_2fa_setup_required') {
        if (!mounted) return false;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('فعّل المصادقة الثنائية الأول، وبعدها افتح اللوحة.')));
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => const TwoFactorScreen(initiallyEnabled: false)));
        return false;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(error.serverMessage ?? 'كود غير صحيح.')));
      }
      return false;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('محتاج نت لفتح لوحة الإدارة.')));
      }
      return false;
    }
  }

  Future<void> _mark(String id, String status) async {
    try {
      await _api.adminSetSupportStatus(int.parse(id), status);
      await _load();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر تحديث حالة الرسالة.')));
    }
  }

  /// فتح واتساب على رقم المستخدم نفسه (مش رقم المالك) — البند 6.
  Future<void> _whatsAppUser(String phone) async {
    final digits = phone.replaceAll(RegExp(r'\D'), '');
    if (digits.isEmpty) return;
    final international = digits.startsWith('0') ? '20${digits.substring(1)}' : digits;
    await launchUrl(Uri.parse('https://wa.me/$international'),
        mode: LaunchMode.externalApplication);
  }

  Future<void> _emailUser(String email) async {
    if (email.isEmpty) return;
    await launchUrl(Uri(scheme: 'mailto', path: email),
        mode: LaunchMode.externalApplication);
  }

  /// Patch 11: التعطيل هو السلوك الافتراضي — البيانات بتفضل 30 يوم.
  Future<void> _deleteUser(Map<String, dynamic> user) async {
    final id = (user['id'] as num).toInt();
    final company = (user['company'] ?? '').toString();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تعطيل الحساب'),
        content: Text('هيتعطّل دخول المستخدم '
            '${company.isEmpty ? '' : '($company) '}'
            'فورًا. بيانات الشركة بتفضل، والحساب بيتحذف نهائيًا بعد 30 يوم '
            'لو ما اترجعش.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تعطيل', style: TextStyle(color: Colors.redAccent))),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _api.adminDeleteUser(id);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('تم تعطيل الحساب — الحذف النهائي بعد 30 يوم.')));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر تعطيل الحساب.')));
    }
  }

  /// حذف نهائي: معاينة + تأكيد كتابي بالإيميل واسم الشركة (لو مالك وحيد).
  Future<void> _purgeUser(Map<String, dynamic> user) async {
    final id = (user['id'] as num).toInt();
    final email = (user['email'] ?? '').toString();
    Map<String, dynamic> preview;
    try {
      preview = await _api.adminPurgePreview(id);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر تحميل تفاصيل الحذف.')));
      return;
    }
    final companies = ((preview['companies'] as List?) ?? const [])
        .map((c) => (c as Map)['name']?.toString() ?? '')
        .where((n) => n.isNotEmpty)
        .toList();
    final emailCtrl = TextEditingController();
    final companyCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف نهائي للحساب'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text((preview['note'] ?? '').toString(),
                  style: const TextStyle(fontSize: 12.5, height: 1.5)),
              const SizedBox(height: 12),
              Text('اكتب إيميل المستخدم ($email) للتأكيد:',
                  style: const TextStyle(fontSize: 12)),
              TextField(controller: emailCtrl, keyboardType: TextInputType.emailAddress),
              if (companies.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text('اكتب اسم الشركة اللي هيتمسح بياناتها: ${companies.join('، ')}',
                    style: const TextStyle(fontSize: 12)),
                TextField(controller: companyCtrl),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف نهائي',
                  style: TextStyle(color: Colors.redAccent))),
        ],
      ),
    );
    final typedEmail = emailCtrl.text.trim().toLowerCase();
    final typedCompany = companyCtrl.text.trim();
    emailCtrl.dispose();
    companyCtrl.dispose();
    if (confirmed != true) return;
    if (typedEmail != email.toLowerCase()) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('الإيميل المكتوب مش مطابق.')));
      return;
    }
    if (companies.isNotEmpty && !companies.contains(typedCompany)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('اسم الشركة المكتوب مش مطابق.')));
      return;
    }
    try {
      await _api.adminPurgeUser(id, email: email, companyNames: companies);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم حذف الحساب وبياناته نهائيًا.')));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر الحذف النهائي.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        title: const Text('لوحة الإدارة'),
        bottom: TabBar(
          controller: _tabs,
          labelColor: AppColors.accent,
          unselectedLabelColor: AppColors.muted,
          tabs: [
            Tab(text: 'المستخدمون (${_users.length})'),
            Tab(text: 'رسائل التواصل (${_messages.where((m) => (m as Map)['status'] == 'new').length})'),
            const Tab(text: 'الإحصائيات'),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        OutlinedButton(onPressed: _load, child: const Text('إعادة المحاولة')),
                      ],
                    ),
                  ),
                )
              : TabBarView(
                  controller: _tabs,
                  children: [
                    RefreshIndicator(onRefresh: _load, child: _usersTab()),
                    RefreshIndicator(onRefresh: _load, child: _messagesTab()),
                    RefreshIndicator(onRefresh: _load, child: _statsTab()),
                  ],
                ),
    );
  }

  Widget _usersTab() {
    if (_users.isEmpty) {
      return ListView(children: const [
        SizedBox(height: 80),
        Center(child: Text('لا يوجد مستخدمون بعد')),
      ]);
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 90),
      itemCount: _users.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final user = _users[index] as Map<String, dynamic>;
        final email = (user['email'] ?? '') as String;
        final phone = (user['phone'] ?? '') as String;
        return SectionCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      (user['company'] ?? '').toString().isEmpty
                          ? 'بدون شركة'
                          : user['company'] as String,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                  ),
                  StatusPill((user['status'] ?? '') as String),
                ],
              ),
              const SizedBox(height: 6),
              Text(email, style: const TextStyle(fontSize: 12.5)),
              Text(phone, style: const TextStyle(fontSize: 12.5)),
              const SizedBox(height: 4),
              Text(
                'تاريخ التسجيل: ${user['registered_at'] ?? '—'} · '
                'آخر ظهور: ${user['last_seen'] ?? '—'} · '
                'المستخدمون: ${user['user_count'] ?? 0}',
                style: const TextStyle(fontSize: 11, color: AppColors.muted),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  if (email.isNotEmpty)
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _emailUser(email),
                        icon: const Icon(Icons.email_outlined, size: 16),
                        label: const Text('إيميل', style: TextStyle(fontSize: 12)),
                      ),
                    ),
                  if (email.isNotEmpty && phone.isNotEmpty)
                    const SizedBox(width: 8),
                  if (phone.isNotEmpty)
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _whatsAppUser(phone),
                        icon: const Icon(Icons.chat_bubble_outline_rounded, size: 16),
                        label: const Text('واتساب', style: TextStyle(fontSize: 12)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _deleteUser(user),
                      icon: const Icon(Icons.block_rounded, size: 16,
                          color: Colors.redAccent),
                      label: const Text('تعطيل الحساب',
                          style: TextStyle(fontSize: 12, color: Colors.redAccent)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _purgeUser(user),
                      icon: const Icon(Icons.delete_forever_outlined, size: 16,
                          color: Colors.redAccent),
                      label: const Text('حذف نهائي',
                          style: TextStyle(fontSize: 12, color: Colors.redAccent)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _messagesTab() {
    if (_messages.isEmpty) {
      return ListView(children: const [
        SizedBox(height: 80),
        Center(child: Text('لا توجد رسائل تواصل')),
      ]);
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 90),
      itemCount: _messages.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final row = _messages[index] as Map<String, dynamic>;
        final status = (row['status'] ?? 'new') as String;
        final email = (row['reply_contact'] ?? '') as String;
        final channel = (row['reply_channel'] ?? 'email') as String;
        return SectionCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${row['topic_label'] ?? row['topic']} — ${row['company'] ?? ''}',
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700),
                    ),
                  ),
                  StatusPill(switch (status) {
                    'new' => 'جديدة',
                    'replied' => 'تم الرد',
                    _ => 'مغلقة',
                  }),
                ],
              ),
              const SizedBox(height: 8),
              Text((row['message'] ?? '') as String,
                  style: const TextStyle(fontSize: 12.5, height: 1.6)),
              const SizedBox(height: 8),
              Text(
                'من: ${row['user_name'] ?? 'مستخدم'} · الرد عبر: '
                '${channel == 'email' ? 'إيميل' : 'واتساب'} — $email',
                style: const TextStyle(fontSize: 11, color: AppColors.muted),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (email.isNotEmpty)
                    OutlinedButton.icon(
                      onPressed: () => channel == 'whatsapp'
                          ? _whatsAppUser(email)
                          : _emailUser(email),
                      icon: const Icon(Icons.reply_rounded, size: 16),
                      label: const Text('رد', style: TextStyle(fontSize: 12)),
                    ),
                  OutlinedButton(
                    onPressed: status == 'replied'
                        ? null
                        : () => _mark(row['id'].toString(), 'replied'),
                    child: const Text('تم الرد', style: TextStyle(fontSize: 12)),
                  ),
                  OutlinedButton(
                    onPressed: status == 'closed'
                        ? null
                        : () => _mark(row['id'].toString(), 'closed'),
                    child: const Text('إغلاق', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _statsTab() {
    final registrations =
        (_stats['registrations'] as Map<String, dynamic>?) ?? const {};
    final split = (_stats['platform_split'] as Map<String, dynamic>?) ?? const {};
    final retention = (_stats['retention_weeks'] as List<dynamic>?) ?? const [];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 90),
      children: [
        Row(
          children: [
            Expanded(
              child: StatCard(
                label: 'المستخدمون',
                value: '${_stats['total_users'] ?? 0}',
                icon: Icons.groups_rounded,
                background: AppColors.accentSoft,
                iconColor: AppColors.accent,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: StatCard(
                label: 'الشركات',
                value: '${_stats['total_companies'] ?? 0}',
                icon: Icons.business_rounded,
                background: AppColors.accentSoft,
                iconColor: AppColors.accent,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: StatCard(
                label: 'أونلاين الآن',
                value: '${_stats['online_now'] ?? 0}',
                icon: Icons.bolt_rounded,
                background: AppColors.accentSoft,
                iconColor: AppColors.accent,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: StatCard(
                label: 'نشط 7 أيام',
                value: '${_stats['active_7d'] ?? 0}',
                icon: Icons.trending_up_rounded,
                background: AppColors.accentSoft,
                iconColor: AppColors.accent,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: StatCard(
                label: 'متوقف',
                value: '${_stats['stopped'] ?? 0}',
                icon: Icons.pause_circle_outline_rounded,
                background: AppColors.accentSoft,
                iconColor: AppColors.accent,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: StatCard(
                label: 'جديد',
                value: '${_stats['new_users'] ?? 0}',
                icon: Icons.person_add_alt_rounded,
                background: AppColors.accentSoft,
                iconColor: AppColors.accent,
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        SectionCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionHeader('التسجيلات'),
              SummaryRow(label: 'اليوم', value: '${registrations['today'] ?? 0}'),
              SummaryRow(label: 'آخر 7 أيام', value: '${registrations['week'] ?? 0}'),
              SummaryRow(label: 'آخر 30 يوم', value: '${registrations['month'] ?? 0}'),
              SummaryRow(
                  label: 'شركات بدون مستندات',
                  value: '${_stats['companies_without_documents'] ?? 0}'),
              SummaryRow(label: 'أندرويد', value: '${split['android'] ?? 0}'),
              SummaryRow(label: 'آيفون', value: '${split['ios'] ?? 0}'),
              SummaryRow(label: 'ويب', value: '${split['web'] ?? 0}'),
            ],
          ),
        ),
        if (retention.isNotEmpty) ...[
          const SizedBox(height: 12),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader('الاحتفاظ حسب أسبوع التسجيل'),
                for (final week in retention)
                  SummaryRow(
                    label: ((week as Map)['week'] ?? '').toString(),
                    value: '${week['retained']}/${week['users']}',
                  ),
              ],
            ),
          ),
        ],
        if (!AppSession.instance.isPlatformAdmin)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text('صلاحية الأدمن اتغيرت — سجّل الدخول من جديد.',
                style: TextStyle(fontSize: 12, color: AppColors.muted)),
          ),
      ],
    );
  }
}

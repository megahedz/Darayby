import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/session.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../home/home_shell.dart';

/// «المزيد» — كل ما لا يتسع له الشريط السفلي، مقسّمًا إلى مجموعات، مع
/// الشاشات غير المبنية بعد موسومة بوضوح «شاشة لاحقة».
class MoreScreen extends StatelessWidget {
  const MoreScreen({super.key, required this.onOpenSection});

  final ValueChanged<String> onOpenSection;

  @override
  Widget build(BuildContext context) {
    final session = AppSession.instance;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: const AppHeader(title: 'المزيد'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(AppRadius.card),
              border: Border.all(color: AppColors.line),
            ),
            child: Row(
              children: [
                const CircleAvatar(
                  radius: 22,
                  backgroundColor: AppColors.accentSoft,
                  child: Icon(Icons.person_outline_rounded, color: AppColors.accent),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(session.userName ?? 'مستخدم',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: AppColors.text)),
                      const SizedBox(height: 2),
                      Text(session.companyName ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, color: AppColors.muted)),
                    ],
                  ),
                ),
                if (AppConfig.appVersion.isNotEmpty)
                  StatusPill('إصدار ${AppConfig.appVersion}'),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _group(context, 'المحاسبة اليومية', [
            _MoreItem('المبيعات', Icons.receipt_long_rounded, 'المبيعات'),
            _MoreItem('المشتريات', Icons.shopping_bag_rounded, 'المشتريات'),
            _MoreItem('المصروفات', Icons.payments_rounded, 'المصروفات'),
            _MoreItem('الأصناف', Icons.inventory_2_rounded, 'الأصناف'),
          ]),
          const SizedBox(height: 16),
          _group(context, 'الأموال', [
            _MoreItem('البنوك والخزينة', Icons.account_balance_rounded, 'البنوك'),
            _MoreItem('الأصول الثابتة', Icons.apartment_rounded, 'الأصول الثابتة'),
            _MoreItem('رأس المال والأرصدة الافتتاحية',
                Icons.account_balance_wallet_rounded, 'رأس المال والأرصدة الافتتاحية'),
          ]),
          const SizedBox(height: 16),
          _group(context, 'الدفاتر والتقارير', [
            _MoreItem('شجرة الحسابات', Icons.account_tree_rounded, 'شجرة الحسابات'),
            _MoreItem('التقارير والقوائم المالية', Icons.insights_rounded, 'التقارير'),
            _MoreItem('الإقرارات الضريبية', Icons.percent_rounded, 'الإقرارات الضريبية'),
            _MoreItem('الأجور والمرتبات', Icons.badge_rounded, 'الأجور والمرتبات'),
          ]),
          const SizedBox(height: 16),
          _group(context, 'النظام', [
            _MoreItem('الإعدادات والشركة', Icons.settings_rounded, 'الإعدادات'),
          ]),
          const SizedBox(height: 16),
          _group(context, 'المساعدة', [
            _MoreItem('تواصل معنا', Icons.chat_rounded, null,
                onTap: () => _showContactForm(context)),
          ]),
          const SizedBox(height: 16),
          _group(context, 'لاحقًا', [
            _MoreItem('قيود اليومية', Icons.menu_book_rounded, null),
          ]),
          const SizedBox(height: 18),
          OutlinedButton.icon(
            onPressed: () => AppSession.instance.logout(),
            icon: const Icon(Icons.logout_rounded, size: 19),
            label: const Text('تسجيل الخروج'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.danger,
              side: const BorderSide(color: AppColors.line),
            ),
          ),
        ],
      ),
    );
  }

  /// عرض نموذج التواصل (full-screen sheet).
  static Future<void> _showContactForm(BuildContext context) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => const _ContactFormSheet(),
    );
  }

  Widget _group(BuildContext context, String title, List<_MoreItem> items) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8, right: 4),
          child: Text(title,
              style: const TextStyle(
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
                  const Divider(height: 1, indent: 56, color: AppColors.lineSoft),
                InkWell(
                  onTap: items[i].onTap ??
                      (items[i].section == null
                          ? null
                          : () => onOpenSection(items[i].section!)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                    child: Row(
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: items[i].enabled
                                ? AppColors.accentSoft
                                : AppColors.lineSoft,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Icon(items[i].icon,
                              size: 18,
                              color: items[i].enabled
                                  ? AppColors.accent
                                  : AppColors.muted),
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
                          const Icon(Icons.chevron_left_rounded,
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
  const _MoreItem(this.label, this.icon, this.section, {this.onTap});
  final String label;
  final IconData icon;

  /// null = شاشة لاحقة غير مبنية بعد (أو عنصر له إجراء مباشر مثل واتساب).
  final String? section;

  /// إجراء مباشر بدل فتح قسم — مثل فتح محادثة واتساب الدعم.
  final VoidCallback? onTap;

  bool get enabled => section != null || onTap != null;
}

/// نموذج التواصل — يظهر كأكثر من شيت نافذة منبثقة.
class _ContactFormSheet extends StatefulWidget {
  const _ContactFormSheet();

  @override
  State<_ContactFormSheet> createState() => _ContactFormSheetState();
}

class _ContactFormSheetState extends State<_ContactFormSheet> {
  final _formKey = GlobalKey<FormState>();
  final _topicController = TextEditingController();
  final _messageController = TextEditingController();
  String _selectedReply = 'email';
  final _emailController = TextEditingController();
  final _phoneController = TextEditingController();
  bool _sendCopy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Prefill from account if available
    final session = AppSession.instance;
    _emailController.text = session.userEmail ?? '';
  }

  @override
  void dispose() {
    _topicController.dispose();
    _messageController.dispose();
    _emailController.dispose();
    _phoneController.dispose();
    super.dispose();
  }

  String? _validateEmail(String? value) {
    final email = _emailController.text.trim();
    if (email.isEmpty) return 'الإيميل مطلوب';
    final regExp = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
    if (!regExp.hasMatch(email)) return 'صيغة الإيميل غير صحيحة';
    return null;
  }

  String? _validatePhone(String? value) {
    final phone = _phoneController.text.trim();
    if (_selectedReply == 'wa' && phone.isEmpty) return 'رقم الواتساب مطلوب';
    if (phone.isNotEmpty && !RegExp(r'^01[0-5]\d{8}$').hasMatch(phone))
      return 'رقم الموبايل يجب أن يكون 11 رقماً يبدأ بـ 010 أو 011 أو 012 أو 015';
    return null;
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    final message = _messageController.text.trim();
    if (message.length < 10) {
      setState(() => _error = 'الرسالة يجب أن تكون 10 أحرف على الأقل');
      return;
    }
    if (message.length > 1500) {
      setState(() => _error = 'الرسالة يجب أن لا تتجاوز 1500 حرف');
      return;
    }
    final validationError = _selectedReply == 'email' ? _validateEmail(null) : _validatePhone(null);
    if (validationError != null) {
      setState(() => _error = validationError);
      return;
    }
    // Map Arabic topic to backend topic value
    const topicMap = {
      'استفسار': 'inquiry',
      'مشكلة في البرنامج': 'problem',
      'اقتراح': 'suggestion',
      'طلب خدمة / تدريب': 'service_training',
      'أخرى': 'other',
    };
    final topic = topicMap[_topicController.text] ?? 'other';
    final replyChannel = _selectedReply == 'email' ? 'email' : 'whatsapp';
    final replyContact = _selectedReply == 'email'
        ? _emailController.text.trim()
        : _phoneController.text.trim();
    final session = AppSession.instance;
    final companyId = session.companyId;
    if (companyId == null) {
      setState(() => _error = 'لم يتم العثور على الشركة');
      return;
    }
    try {
      final api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
      await api.createSupportMessage(
        companyId: companyId,
        topic: topic,
        message: message,
        replyChannel: replyChannel,
        replyContact: replyContact,
        appVersion: AppConfig.appVersion,
        platform: 'flutter',
      );
      if (!mounted) return;
      Navigator.of(context).pop();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('وصلتنا رسالتك، هنرد عليك قريبًا'),
      ));
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'حدث خطأ، حاول تاني');
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenHeight = MediaQuery.of(context).size.height;
    return Form(
      key: _formKey,
      child: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Container(
          margin: const EdgeInsets.all(16),
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                color: Colors.black26,
                blurRadius: 16,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          height: screenHeight * 0.8,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('الموضوع',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                value: _topicController.text.isNotEmpty ? _topicController.text : null,
                decoration: const InputDecoration(
                  labelText: 'الموضوع',
                  border: OutlineInputBorder(),
                ),
                items: ['استفسار', 'مشكلة في البرنامج', 'اقتراح', 'طلب خدمة / تدريب', 'أخرى'].map((String value) {
                  return DropdownMenuItem<String>(
                    value: value,
                    child: Text(value),
                  );
                }).toList(),
                onChanged: (String? newValue) {
                  setState(() => _topicController.text = newValue ?? '');
                },
              ),
              const SizedBox(height: 16),
              const Text('الرسالة',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              TextFormField(
                controller: _messageController,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'الرسالة',
                  hintText: 'اكتب رسالتك هنا (10-1500 حرف)',
                ),
                validator: (value) {
                  if (value == null || value.length < 10) return 'الرسالة يجب أن تكون 10 أحرف على الأقل';
                  if (value.length > 1500) return 'الرسالة يجب أن لا تتجاوز 1500 حرف';
                  return null;
                },
              ),
              const SizedBox(height: 16),
              const Text('عايز نرد عليك إزاي؟',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: FilterChip(
                      label: const Text('إيميل'),
                      selected: _selectedReply == 'email',
                      onSelected: (bool selected) {
                        setState(() => _selectedReply = 'email');
                      },
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilterChip(
                      label: const Text('واتساب'),
                      selected: _selectedReply == 'wa',
                      onSelected: (bool selected) {
                        setState(() => _selectedReply = 'wa');
                      },
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_selectedReply == 'email') ...[
                TextFormField(
                  controller: _emailController,
                  decoration: const InputDecoration(
                    labelText: 'إيميلك',
                    hintText: 'example@example.com',
                    prefixIcon: Icon(Icons.email),
                  ),
                  validator: _validateEmail,
                ),
              ] else ...[
                TextFormField(
                  controller: _phoneController,
                  decoration: const InputDecoration(
                    labelText: 'رقم الواتساب',
                    hintText: '012xxxxxxx',
                    prefixIcon: Icon(Icons.phone),
                  ),
                  validator: _validatePhone,
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Checkbox(
                    value: _sendCopy,
                    onChanged: (bool? value) {
                      setState(() => _sendCopy = value ?? false);
                    },
                  ),
                  const Text('ابعت معاها نسخة من شاشة المشكلة',
                      style: TextStyle(fontSize: 12)),
                ],
              ),
              const Spacer(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: AppColors.danger, fontSize: 12),
                  ),
                ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: _submit,
                child: const Text('إرسال'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
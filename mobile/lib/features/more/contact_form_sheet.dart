import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../core/session.dart';
import '../../ui/theme.dart';
import '../../ui/app_icons.dart';

/// فتح نموذج «تواصل معنا» (full-screen sheet) من أي شاشة.
Future<void> showContactFormSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (context) => const ContactFormSheet(),
  );
}

/// زر عائم على شكل «حبة» — أيقونة فقاعة محادثة (مش شعار واتساب) ونص
/// «تواصل معنا». بيتصغّر لأيقونة بس وقت التمرير، وبعيد عن زر «+» في النص.
class ContactUsFab extends StatelessWidget {
  const ContactUsFab({super.key, this.collapsed = false});

  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(30),
        onTap: () => showContactFormSheet(context),
        child: Container(
          padding: EdgeInsets.symmetric(
              horizontal: collapsed ? 12 : 16, vertical: 12),
          decoration: BoxDecoration(
            color: AppColors.accent,
            borderRadius: BorderRadius.circular(30),
            boxShadow: [
              BoxShadow(
                color: AppColors.accent.withOpacity(0.3),
                blurRadius: 14,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(AppIcons.chat,
                  size: 20, color: Colors.white),
              if (!collapsed) ...[
                const SizedBox(width: 8),
                const Text('تواصل معنا',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Colors.white)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// نموذج التواصل — يظهر كشيت نافذة منبثقة.
class ContactFormSheet extends StatefulWidget {
  const ContactFormSheet({super.key});

  @override
  State<ContactFormSheet> createState() => _ContactFormSheetState();
}

class _ContactFormSheetState extends State<ContactFormSheet> {
  final _formKey = GlobalKey<FormState>();
  final _messageController = TextEditingController();
  final _emailController = TextEditingController();
  final _phoneController = TextEditingController();
  String? _topic;
  String _selectedReply = 'email';
  bool _sendCopy = false;
  String? _error;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    // التعبئة من الحساب لو معروف (الإيميل/الموبايل) — نفس بيانات المستخدم.
    final session = AppSession.instance;
    _emailController.text = session.userEmail ?? '';
    _phoneController.text = session.userPhone ?? '';
  }

  @override
  void dispose() {
    _messageController.dispose();
    _emailController.dispose();
    _phoneController.dispose();
    super.dispose();
  }

  String? _validateEmail(String? value) {
    final email = _emailController.text.trim();
    if (email.isEmpty) return 'الإيميل مطلوب';
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      return 'صيغة الإيميل غير صحيحة';
    }
    return null;
  }

  String? _validatePhone(String? value) {
    final phone = _phoneController.text.trim();
    if (_selectedReply == 'wa' && phone.isEmpty) return 'رقم الواتساب مطلوب';
    if (phone.isNotEmpty && !RegExp(r'^01[0-5]\d{8}$').hasMatch(phone)) {
      return 'رقم الموبايل يجب أن يكون 11 رقماً يبدأ بـ 010 أو 011 أو 012 أو 015';
    }
    return null;
  }

  Future<void> _submit() async {
    if (_sending) return;
    if (_topic == null) {
      setState(() => _error = 'اختر الموضوع');
      return;
    }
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
    final validationError =
        _selectedReply == 'email' ? _validateEmail(null) : _validatePhone(null);
    if (validationError != null) {
      setState(() => _error = validationError);
      return;
    }
    // الموضوع العربي → القيمة اللي السيرفر يفهمها.
    const topicMap = {
      'استفسار': 'inquiry',
      'مشكلة في البرنامج': 'problem',
      'اقتراح': 'suggestion',
      'طلب خدمة / تدريب': 'service_training',
      'أخرى': 'other',
    };
    final companyId = AppSession.instance.companyId;
    if (companyId == null) {
      setState(() => _error = 'لم يتم العثور على الشركة');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
      await api.createSupportMessage(
        companyId: companyId,
        topic: topicMap[_topic] ?? 'other',
        message: message,
        replyChannel: _selectedReply == 'email' ? 'email' : 'whatsapp',
        replyContact: _selectedReply == 'email'
            ? _emailController.text.trim()
            : _phoneController.text.trim(),
        appVersion: AppConfig.appVersion,
        platform: 'flutter',
      );
      if (!mounted) return;
      Navigator.of(context).pop();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('وصلتنا رسالتك، هنرد عليك قريبًا'),
      ));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = 'حدث خطأ، حاول تاني';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenHeight = MediaQuery.of(context).size.height;
    return Form(
      key: _formKey,
      child: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: Container(
          margin: const EdgeInsets.all(16),
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            boxShadow: const [
              BoxShadow(
                color: Colors.black26,
                blurRadius: 16,
                offset: Offset(0, 10),
              ),
            ],
          ),
          height: screenHeight * 0.8,
          child: Column(
            children: [
              const Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text('تواصل معنا',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
              ),
              const SizedBox(height: 14),
              Expanded(
                child: ListView(
                  padding: EdgeInsets.zero,
                  children: [
                    DropdownButtonFormField<String>(
                      value: _topic,
                      decoration: const InputDecoration(
                        labelText: 'الموضوع',
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        'استفسار',
                        'مشكلة في البرنامج',
                        'اقتراح',
                        'طلب خدمة / تدريب',
                        'أخرى',
                      ]
                          .map((value) => DropdownMenuItem<String>(
                                value: value,
                                child: Text(value),
                              ))
                          .toList(),
                      onChanged: (value) => setState(() => _topic = value),
                      validator: (value) => value == null ? 'اختر الموضوع' : null,
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _messageController,
                      maxLines: 5,
                      decoration: const InputDecoration(
                        labelText: 'الرسالة',
                        hintText: 'اكتب رسالتك هنا (10-1500 حرف)',
                      ),
                      validator: (value) {
                        if (value == null || value.length < 10) {
                          return 'الرسالة يجب أن تكون 10 أحرف على الأقل';
                        }
                        if (value.length > 1500) {
                          return 'الرسالة يجب أن لا تتجاوز 1500 حرف';
                        }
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
                            onSelected: (_) =>
                                setState(() => _selectedReply = 'email'),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(20)),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilterChip(
                            label: const Text('واتساب'),
                            selected: _selectedReply == 'wa',
                            onSelected: (_) => setState(() => _selectedReply = 'wa'),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(20)),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (_selectedReply == 'email')
                      TextFormField(
                        controller: _emailController,
                        decoration: const InputDecoration(
                          labelText: 'إيميلك',
                          hintText: 'example@example.com',
                          prefixIcon: Icon(AppIcons.email),
                        ),
                        validator: _validateEmail,
                      )
                    else
                      TextFormField(
                        controller: _phoneController,
                        decoration: const InputDecoration(
                          labelText: 'رقم الواتساب بتاعك',
                          hintText: '01xxxxxxxxx',
                          prefixIcon: Icon(AppIcons.phone),
                        ),
                        validator: _validatePhone,
                      ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Checkbox(
                          value: _sendCopy,
                          onChanged: (value) =>
                              setState(() => _sendCopy = value ?? false),
                        ),
                        const Expanded(
                          child: Text('ابعت معاها نسخة من شاشة المشكلة',
                              style: TextStyle(fontSize: 12)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(_error!,
                      style: TextStyle(color: AppColors.danger, fontSize: 12)),
                ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _sending ? null : _submit,
                  child: Text(_sending ? 'جارٍ الإرسال…' : 'إرسال'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

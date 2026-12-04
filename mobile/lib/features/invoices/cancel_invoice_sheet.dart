import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/app_config.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';

/// «إلغاء الفاتورة» (البند 2): الفاتورة المُرحَّلة لا تُعدَّل ولا تُحذف.
///
/// الورقة دي بتطلب **رقم الفاتورة وسبب الإلغاء** (إلزامي)، وبعدها تنادي
/// السيرفر: الإشعار الدائن/المدين + القيد العكسي + عكس المخزون مرة واحدة.
/// بعد النجاح بتعرض رقم الإشعار الجديد وتعلّمه.
Future<void> showCancelInvoiceSheet(BuildContext context, {required bool isSale}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _CancelInvoiceSheet(isSale: isSale),
  );
}

class _CancelInvoiceSheet extends StatefulWidget {
  const _CancelInvoiceSheet({required this.isSale});

  final bool isSale;

  @override
  State<_CancelInvoiceSheet> createState() => _CancelInvoiceSheetState();
}

class _CancelInvoiceSheetState extends State<_CancelInvoiceSheet> {
  final _api = ApiClient(baseUrl: AppConfig.apiBaseUrl);
  final _numberController = TextEditingController();
  final _reasonController = TextEditingController();
  bool _saving = false;
  String? _doneNumber;

  @override
  void dispose() {
    _numberController.dispose();
    _reasonController.dispose();
    super.dispose();
  }

  /// رقم الفاتورة من نص «INV-000123»/«PUR-000123» أو رقم صرف — السيرفر
  /// بيتعامل بالـ id، فبنأخذ الجزء الرقمي ونستخدمه.
  int? _invoiceId() {
    final raw = _numberController.text.trim();
    final match = RegExp(r'(\d+)\s*$').firstMatch(raw);
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  /// سبب الرفض كما قاله السيرفر بدل رسالة مبهمة.
  String _serverMessage(ApiException e) {
    try {
      final body = e.body;
      final start = body.indexOf('"detail"');
      if (start >= 0) {
        final open = body.indexOf('"', start + 8);
        if (open >= 0) {
          final close = body.indexOf('"', open + 1);
          String text = body.substring(open + 1, close);
          text = text.replaceAll(r'\n', ' ').replaceAll(r'\"', '"');
          if (text.trim().isNotEmpty) return text.trim();
        }
      }
    } catch (_) {}
    if (e.statusCode == 403) return 'إلغاء الفاتورة للمالك والمحاسب فقط';
    return 'تعذر إلغاء الفاتورة (كود ${e.statusCode})';
  }

  Future<void> _cancel() async {
    final id = _invoiceId();
    if (id == null) {
      _toast('اكتب رقم الفاتورة كما هو مطبوع (مثال: INV-000012)');
      return;
    }
    if (_reasonController.text.trim().isEmpty) {
      _toast('سبب الإلغاء مطلوب — اكتب سببًا واضحًا');
      return;
    }
    setState(() => _saving = true);
    try {
      final res = await _api.cancelInvoice(
        companyId: AppConfig.companyId,
        invoiceId: id,
        isSale: widget.isSale,
        reason: _reasonController.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        _doneNumber = (res['notice_number'] as String?) ?? '—';
        _saving = false;
      });
    } on ApiException catch (e) {
      _toast(_serverMessage(e));
    } catch (_) {
      _toast('تعذر إلغاء الفاتورة. تأكد من الاتصال وحاول مرة أخرى.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final noticeWord = widget.isSale ? 'إشعار دائن' : 'إشعار مدين';
    return Padding(
      padding: EdgeInsets.only(
        left: 20, right: 20, top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.isSale ? 'إلغاء فاتورة مبيعات' : 'إلغاء فاتورة مشتريات',
            style: const TextStyle(
                fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.navy),
          ),
          const SizedBox(height: 8),
          if (_doneNumber == null) ...[
            // تحذير واضح: الأصل لا يُعدَّل ولا يُحذف، والإلغاء مستند جديد.
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.amberTint,
                borderRadius: BorderRadius.circular(AppRadius.card),
                border: Border.all(color: AppColors.amber),
              ),
              child: const Text(
                'الفاتورة المُرحَّلة لا تُعدَّل ولا تُحذف. الإلغاء ينشئ '
                'إشعارًا جديدًا وقيدًا عكسيًا، والأصل يُعلَّم «ملغاة».',
                style: TextStyle(fontSize: 12, color: AppColors.amber, height: 1.5),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _numberController,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'رقم الفاتورة *',
                hintText: 'مثال: INV-000012 أو PUR-000007',
                prefixIcon: Icon(Icons.confirmation_number_outlined, size: 20),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _reasonController,
              textCapitalization: TextCapitalization.sentences,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'سبب الإلغاء *',
                hintText: 'مثال: فاتورة مكررة / بيانات خاطئة / مرتجع',
                prefixIcon: Icon(Icons.edit_note_rounded, size: 20),
              ),
            ),
            const SizedBox(height: 18),
            GradientButton.icon(
              onPressed: _saving ? null : _cancel,
              icon: _saving
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.cancel_outlined, size: 20),
              label: const Text('تأكيد الإلغاء'),
            ),
          ] else ...[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.okBg,
                borderRadius: BorderRadius.circular(AppRadius.card),
                border: Border.all(color: AppColors.okFg),
              ),
              child: Row(
                children: [
                  const Icon(Icons.check_circle_rounded,
                      color: AppColors.okFg, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'تم إنشاء $noticeWord رقم $_doneNumber — والأصل اتعلم «ملغاة».',
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.okFg, height: 1.5),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            GradientButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('تم'),
            ),
          ],
        ],
      ),
    );
  }
}

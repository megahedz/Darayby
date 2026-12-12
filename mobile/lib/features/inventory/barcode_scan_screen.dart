import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../ui/app_icons.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'barcode_scan.dart';

/// شاشة مسح الباركود بالكاميرا (أندرويد والويب) مع دعم قارئ الباركود
/// اليدوي (USB/بلوتوث) الذي يكتب الكود ويضغط Enter.
///
/// المسح متتابع: كل كود يُضاف مرة واحدة للقائمة، والكاميرا تكمّل من غير ما
/// تقفل — ترجع الشاشة قائمة الأكواد عند الضغط على «تم». لو الكاميرا مش
/// متاحة (جهاز بدون كاميرا أو متصفح قديم) يظل إدخال الكود يدويًا شغالًا.
class BarcodeScanScreen extends StatefulWidget {
  const BarcodeScanScreen({super.key});

  @override
  State<BarcodeScanScreen> createState() => _BarcodeScanScreenState();
}

class _BarcodeScanScreenState extends State<BarcodeScanScreen> {
  final _buffer = ScanBuffer();
  final _manual = TextEditingController();
  final _manualFocus = FocusNode();

  late final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [
      BarcodeFormat.ean13,
      BarcodeFormat.ean8,
      BarcodeFormat.upcA,
      BarcodeFormat.upcE,
      BarcodeFormat.code128,
      BarcodeFormat.code39,
      BarcodeFormat.code93,
      BarcodeFormat.itf,
      BarcodeFormat.codabar,
      BarcodeFormat.qrCode,
    ],
  );

  bool _torch = false;
  String? _manualError;

  @override
  void dispose() {
    _manual.dispose();
    _manualFocus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null) continue;
      if (_buffer.add(raw)) setState(() {});
    }
  }

  void _addManual() {
    final code = normalizeBarcode(_manual.text);
    if (!isValidBarcode(code)) {
      setState(() => _manualError = 'الكود 4–50 حرفًا إنجليزيًا أو رقمًا أو شرطة.');
      return;
    }
    setState(() {
      _manualError = null;
      _buffer.add(code);
    });
    _manual.clear();
    _manualFocus.requestFocus();
  }

  void _finish() => Navigator.of(context).pop(_buffer.codes);

  @override
  Widget build(BuildContext context) {
    final codes = _buffer.codes;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        title: const Text('مسح الباركود'),
        actions: [
          IconButton(
            key: const Key('scan-torch'),
            tooltip: _torch ? 'إطفاء الكشاف' : 'الكشاف',
            onPressed: () async {
              try {
                await _controller.toggleTorch();
                setState(() => _torch = !_torch);
              } catch (_) {}
            },
            icon: Icon(_torch ? AppIcons.sun : AppIcons.moon, size: 24),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.card),
            child: SizedBox(
              height: 280,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  MobileScanner(
                    controller: _controller,
                    onDetect: _onDetect,
                    errorBuilder: (context, error) => Container(
                      color: AppColors.surface,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(AppIcons.barcode, size: 32, color: AppColors.muted),
                          const SizedBox(height: 8),
                          Text(
                            'الكاميرا غير متاحة على الجهاز ده. استخدم قارئ الباركود أو اكتب الكود تحت.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12.5, color: AppColors.muted),
                          ),
                        ],
                      ),
                    ),
                  ),
                  IgnorePointer(
                    child: Center(
                      child: Container(
                        width: 220,
                        height: 130,
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.white, width: 2),
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'وجّه الكاميرا على الباركود — تقدر تمسح أكثر من صنف من غير ما تقفل الشاشة.',
            style: TextStyle(fontSize: 11.5, color: AppColors.muted),
          ),
          const SizedBox(height: 14),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('قارئ الباركود أو الإدخال اليدوي',
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('scan-manual-field'),
                  controller: _manual,
                  focusNode: _manualFocus,
                  textDirection: TextDirection.ltr,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _addManual(),
                  decoration: InputDecoration(
                    hintText: 'امسح بالقارئ أو اكتب الكود ثم Enter',
                    prefixIcon: const Icon(AppIcons.barcode, size: 20),
                    errorText: _manualError,
                    suffixIcon: IconButton(
                      key: const Key('scan-manual-add'),
                      tooltip: 'إضافة الكود',
                      onPressed: _addManual,
                      icon: const Icon(AppIcons.add, size: 20),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Text('الأكواد الممسوحة',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                    const SizedBox(width: 6),
                    Text('${codes.length}',
                        key: const Key('scan-count'),
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.accent)),
                  ],
                ),
                const SizedBox(height: 6),
                if (codes.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text('لسه مفيش أكواد — امسح أول صنف.',
                        style: TextStyle(fontSize: 12, color: AppColors.muted)),
                  )
                else
                  for (final code in codes) ...[
                    Row(
                      children: [
                        Expanded(
                          child: Text(code,
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(fontSize: 12.5)),
                        ),
                        IconButton(
                          tooltip: 'حذف',
                          onPressed: () => setState(() => _buffer.remove(code)),
                          icon: Icon(AppIcons.close, size: 20),
                        ),
                      ],
                    ),
                    Divider(height: 1, color: AppColors.lineSoft),
                  ],
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: GradientButton(
            key: const Key('scan-done'),
            onPressed: codes.isEmpty ? null : _finish,
            child: Text(codes.isEmpty ? 'تم' : 'تم (${codes.length})'),
          ),
        ),
      ),
    );
  }
}

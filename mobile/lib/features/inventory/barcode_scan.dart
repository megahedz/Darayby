/// منطق المسح المتتابع — منفصل عن الكاميرا عشان يُختبر بدون كاميرا.
///
/// قارئ الباركود اليدوي (USB/بلوتوث) بيكتب الكود وبيبعت Enter، والكاميرا
/// بتبعت نفس الكود كل كادر وهي ثابتة على الملصق: `ScanBuffer` بيضيف كل كود
/// مرة واحدة في نافذة التهدئة، فالمسح المتتابع ما بيكررش نفس الصنف.
library;

final RegExp _barcodePattern = RegExp(r'^[A-Za-z0-9-]{4,50}$');

/// ينسخ شكل الكود اللي السيرفر بيحفظه: بدون مسافات زايدة.
String normalizeBarcode(String raw) => raw.trim();

/// نفس قاعدة السيرفر (البند 18): 4–50 حرفًا إنجليزيًا أو رقمًا أو شرطة.
bool isValidBarcode(String raw) => _barcodePattern.hasMatch(normalizeBarcode(raw));

class ScanBuffer {
  ScanBuffer({
    this.cooldown = const Duration(seconds: 2),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// المدة اللي فيها نفس الكود يتجاهل (الكاميرا بتقرأ الملصق كذا مرة).
  final Duration cooldown;
  final DateTime Function() _now;
  final Map<String, DateTime> _lastSeen = {};
  final List<String> _codes = [];

  List<String> get codes => List.unmodifiable(_codes);
  bool get isEmpty => _codes.isEmpty;
  int get length => _codes.length;

  /// يضيف الكود ويرجع true لو اتضاف، وfalse لو فاضي أو مكرر بسرعة.
  bool add(String raw) {
    final code = normalizeBarcode(raw);
    if (code.isEmpty) return false;
    final seen = _lastSeen[code];
    if (seen != null && _now().difference(seen) < cooldown) return false;
    _lastSeen[code] = _now();
    _codes.add(code);
    return true;
  }

  void remove(String code) {
    _codes.remove(code);
    _lastSeen.remove(code);
  }

  void clear() {
    _codes.clear();
    _lastSeen.clear();
  }
}

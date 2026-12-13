import 'package:flutter/foundation.dart';

import 'api_client.dart';

/// حالة «تفعيل المخزون» لكل شركة في مكان واحد (البند 20-5).
///
/// الشاشات اللي بتعرض كميات أو تقارير مخزون بتقرأ من هنا بدل ما تطلب
/// الإعدادات لوحدها، فإيقاف المخزون يخفيها كلها في نفس اللحظة.
class CompanyFeatures extends ChangeNotifier {
  CompanyFeatures._();

  static final CompanyFeatures instance = CompanyFeatures._();

  bool _inventoryEnabled = true;
  bool _catalogMode = false;

  bool get inventoryEnabled => _inventoryEnabled;
  bool get catalogMode => _catalogMode;

  /// الكميات وتقارير المخزون متخفية؟ (وضع الأصناف أو المفتاح مقفول)
  bool get stockHidden => _catalogMode;

  /// من رد `GET /companies/{id}/settings`.
  void applySettings(Map<String, dynamic> settings) {
    final enabled = settings['inventory_enabled'] == true;
    final catalog = settings['catalog_mode'] == true;
    if (enabled == _inventoryEnabled && catalog == _catalogMode) return;
    _inventoryEnabled = enabled;
    _catalogMode = catalog;
    notifyListeners();
  }

  /// يستدعيها الهيكل الرئيسي عند الدخول وعند تغيير الشركة. الفشل صامت:
  /// الشاشات بتفضل شغالة بالحالة اللي عندها.
  Future<void> load(ApiClient api, int companyId) async {
    try {
      applySettings(await api.getSettings(companyId));
    } catch (_) {}
  }

  @visibleForTesting
  void reset({bool inventoryEnabled = true, bool catalogMode = false}) {
    _inventoryEnabled = inventoryEnabled;
    _catalogMode = catalogMode;
    notifyListeners();
  }
}

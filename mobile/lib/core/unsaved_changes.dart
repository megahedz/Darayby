import 'package:flutter/foundation.dart';

/// سجل واحد للبيانات غير المحفوظة (البند 20-1).
///
/// كل شاشة فيها نموذج مفتوح بتسجّل دالة صغيرة بتقول: «فيه تعديلات لسه
/// متسجلتش؟». الهيكل الرئيسي بيسأل السجل قبل ما ينفّذ زر الرجوع، فما
/// بيرجعش ولا بيقفل الشاشة وفيها شغل هيضيع.
class UnsavedChanges {
  UnsavedChanges._();

  static final UnsavedChanges instance = UnsavedChanges._();

  final Map<Object, bool Function()> _guards = <Object, bool Function()>{};

  /// [isDirty] بتترجع true لو فيه بيانات اتصورت ومحفظتش.
  void register(Object owner, bool Function() isDirty) {
    _guards[owner] = isDirty;
  }

  /// لازم تتنادى في dispose الشاشة، وإلا الدالة بتفضل ماسكة حالة قديمة.
  void unregister(Object owner) {
    _guards.remove(owner);
  }

  bool get hasUnsaved => _guards.values.any((check) => check());

  @visibleForTesting
  void clear() => _guards.clear();
}

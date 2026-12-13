// اختبار حارس لنظام الأيقونات: أي أيقونة تظهر داخل مربع/دائرة ملوّنة أو في
// صف قائمة (Container / CircleAvatar / DecoratedBox / ListTile.leading) لازم
// تكون عن طريق AppIconBadge في ui/ — مش تنفيذ متفرق في الشاشات.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

class BadgeHit {
  BadgeHit(this.file, this.line, this.wrapper);
  final String file;
  final int line;
  final String wrapper;

  @override
  String toString() => '$file:$line — $wrapper بدون AppIconBadge';
}

/// أسماء الأدوات اللي لما تحتوي أيقونة مباشرة تعتبر تنفيذًا متفرقًا.
const _wrappers = {'Container', 'CircleAvatar', 'DecoratedBox', 'ListTile'};

bool _isNameChar(String c) => RegExp(r'[A-Za-z0-9_$.]').hasMatch(c);

/// أسماء الأدوات المحيطة بالأيقونة من الأقرب للأبعد.
List<(String, int)> _enclosing(String src, int index) {
  final stack = <int>[];
  for (var i = 0; i < index; i++) {
    final c = src[i];
    if (c == '(') {
      stack.add(i);
    } else if (c == ')' && stack.isNotEmpty) {
      stack.removeLast();
    }
  }
  final result = <(String, int)>[];
  for (final open in stack.reversed) {
    var k = open - 1;
    while (k >= 0 && (src[k] == ' ' || src[k] == '\n' || src[k] == '\t')) {
      k--;
    }
    final end = k + 1;
    while (k >= 0 && _isNameChar(src[k])) {
      k--;
    }
    final name = src.substring(k + 1, end);
    if (name.isNotEmpty &&
        name[0] == name[0].toUpperCase() &&
        RegExp(r'^[A-Za-z]').hasMatch(name)) {
      result.add((name, open));
    }
  }
  return result;
}

/// بارامترات الأداة نفسها فقط (بدون محتواها الداخلي)، لتجاهل ما في الأبناء
/// من `height:` أو `color:`.
String _ownParams(String src, int open, int iconIndex) {
  final slice = src.substring(open, iconIndex);
  final child = slice.indexOf('child:');
  return child >= 0 ? slice.substring(0, child) : slice;
}

String _withoutComments(String src) {
  return src
      .split('\n')
      .map((line) {
        final i = line.indexOf('//');
        if (i < 0 || line.contains('http')) return line;
        return line.substring(0, i);
      })
      .join('\n');
}

List<BadgeHit> scanFeatures(String root) {
  final hits = <BadgeHit>[];
  final dir = Directory(root);
  if (!dir.existsSync()) return hits;
  for (final entity in dir.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    // تعريف الشارة نفسه (Container + أيقونة) هو المرجع المسموح.
    if (entity.path.endsWith('app_icon_badge.dart')) continue;
    final src = _withoutComments(entity.readAsStringSync());
    for (final match in RegExp(r'\bIcon\(').allMatches(src)) {
      final index = match.start;
      final chain = _enclosing(src, index);
      final names = chain.map((e) => e.$1).toList();
      if (names.contains('AppIconBadge')) continue;
      // أيقونة في حقل إدخال مش شارة ملوّنة.
      if (names.any((n) =>
          n == 'InputDecoration' ||
          n == 'TextField' ||
          n == 'TextFormField')) {
        continue;
      }
      for (final (name, open) in chain) {
        if (!_wrappers.contains(name)) continue;
        final own = _ownParams(src, open, index);
        // «مربع/دايرة ملونة» = أبعاد صريحة + لون أو ديكور في الأداة نفسها،
        // وبلا تدرّج أو ظل — لأن دي شارة مسطحة مش زرار إجراء بارز.
        final raised = own.contains('boxShadow:') || own.contains('gradient:');
        final paintedBox = (name == 'Container' || name == 'DecoratedBox') &&
            !raised &&
            (own.contains('color:') || own.contains('decoration:')) &&
            own.contains('width:') &&
            own.contains('height:');
        final listRow = name == 'ListTile' &&
            own.contains('leading:') &&
            !own.contains('trailing:');
        final relevant = switch (name) {
          'CircleAvatar' => true,
          'ListTile' => listRow,
          _ => paintedBox,
        };
        if (!relevant) continue;
        hits.add(BadgeHit(
            entity.path, '\n'.allMatches(src.substring(0, index)).length + 1, name));
        break;
      }
    }
  }
  return hits;
}

void main() {
  test('كل أيقونة داخل مربع أو دائرة أو صف قائمة تستخدم AppIconBadge', () {
    final hits = [...scanFeatures('lib/features'), ...scanFeatures('lib/ui')];
    expect(
      hits,
      isEmpty,
      reason: 'استخدم AppIconBadge (ui/app_icon_badge.dart) بدل التنفيذ '
          'المتفرق في هذه المواضع:\n${hits.join('\n')}',
    );
  });
}

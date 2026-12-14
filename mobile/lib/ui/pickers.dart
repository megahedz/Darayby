import 'package:flutter/material.dart';

import 'app_icons.dart';
import 'theme.dart';

/// القائمة المنسدلة الموحّدة في البرنامج: نفس الحدّ والارتفاع واللون وحجم
/// الخط في كل الشاشات. كانت فيه شكلين مختلفين (DropdownButtonFormField و
/// DropdownButton خام بشخط تحته مخفي)، فالقوائم كانت تختلف من شاشة لشاشة.
///
/// [inline] للحالات اللي القائمة بتقف جوه سطر جاهز (زي ضريبة الخصم في
/// الإجماليات): من غير إطار ولا خلفية، وبنفس الخط والقائمة المنبثقة.
class AppDropdown<T> extends StatelessWidget {
  const AppDropdown({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.label,
    this.hint,
    this.prefixIcon,
    this.helperText,
    this.menuMaxHeight = 360,
    this.compact = false,
    this.inline = false,
  });

  final T? value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;
  final String? label;
  final String? hint;
  final IconData? prefixIcon;
  final String? helperText;
  final double menuMaxHeight;

  /// حقل مضغوط (isDense) — للصفوف اللي فيها أكتر من حقل جنب بعض.
  final bool compact;
  final bool inline;

  @override
  Widget build(BuildContext context) {
    // القيمة المختارة ممكن تكون من قائمة لسه ما اتحملتش (عميل محفوظ قبل ما
    // تيجي القائمة) — بدون الفحص ده القائمة بتفشل في وضع التطوير.
    final hasValue = items.any((item) => item.value == value);
    final textStyle = TextStyle(
      fontFamily: 'PlexArabic',
      fontSize: inline ? 12.5 : (compact ? 13 : 13.5),
      fontWeight: inline ? FontWeight.w600 : FontWeight.w500,
      color: AppColors.text,
    );
    return DropdownButtonFormField<T>(
      value: hasValue ? value : null,
      isDense: compact || inline,
      isExpanded: true,
      dropdownColor: AppColors.surface,
      menuMaxHeight: menuMaxHeight,
      borderRadius: BorderRadius.circular(AppRadius.ctl),
      icon: Icon(AppIcons.chevronDown,
          size: inline ? 18 : 20, color: AppColors.muted),
      style: textStyle,
      hint: hint == null
          ? null
          : Text(hint!,
              style: textStyle.copyWith(
                  fontWeight: FontWeight.w500, color: AppColors.muted)),
      decoration: inline
          ? const InputDecoration(
              isDense: true,
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            )
          : InputDecoration(
              labelText: label,
              helperText: helperText,
              helperMaxLines: 2,
              isDense: compact,
              prefixIcon: prefixIcon == null ? null : Icon(prefixIcon, size: 20),
            ),
      items: items,
      onChanged: onChanged,
    );
  }
}

/// حقل اختيار طرف (عميل/مورد/حساب) بالمعرّف: قائمة منسدلة لحد [threshold]
/// عنصر، وبعد كده ورقة بحث. القائمة المنسدلة الطويلة (عملاء بالمئات) بتبقى
/// مرهقة على الموبايل، والبحث في ورقة أسرع وأوضح.
class PartyPickerField extends StatelessWidget {
  const PartyPickerField({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.hint = 'اختر',
    this.prefixIcon,
    this.threshold = 10,
    this.sheetTitle = 'اختر',
  });

  final int? value;

  /// (المعرّف، الاسم المعروض).
  final List<(int, String)> options;
  final ValueChanged<int?> onChanged;
  final String? hint;
  final IconData? prefixIcon;
  final int threshold;
  final String sheetTitle;

  /// يبني الخيارات من رد السيرفر ({'id', 'name'}) — عميل، مورد، أو أي طرف.
  static List<(int, String)> optionsFrom(List<dynamic> parties) => [
        for (final raw in parties)
          if (raw is Map)
            ((raw['id'] as num).toInt(), (raw['name'] as String? ?? '')),
      ];

  String? get _label {
    for (final option in options) {
      if (option.$1 == value) return option.$2;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    if (options.length <= threshold) {
      return AppDropdown<int>(
        value: value,
        hint: hint,
        prefixIcon: prefixIcon,
        items: [
          for (final option in options)
            DropdownMenuItem<int>(
              value: option.$1,
              child: Text(option.$2,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: onChanged,
      );
    }
    final label = _label;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.ctl),
      onTap: () async {
        final picked = await showModalBottomSheet<int>(
          context: context,
          isScrollControlled: true,
          shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
          builder: (_) => _SearchPickerSheet(
            title: sheetTitle,
            options: options,
            selected: value,
          ),
        );
        if (picked != null) onChanged(picked);
      },
      child: InputDecorator(
        isEmpty: label == null,
        decoration: InputDecoration(
          prefixIcon: prefixIcon == null ? null : Icon(prefixIcon, size: 20),
          suffixIcon:
              Icon(AppIcons.chevronDown, size: 20, color: AppColors.muted),
        ),
        child: Text(
          label ?? hint ?? '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: 'PlexArabic',
            fontSize: 13.5,
            fontWeight: label == null ? FontWeight.w500 : FontWeight.w600,
            color: label == null ? AppColors.muted : AppColors.text,
          ),
        ),
      ),
    );
  }
}

class _SearchPickerSheet extends StatefulWidget {
  const _SearchPickerSheet({
    required this.title,
    required this.options,
    required this.selected,
  });

  final String title;
  final List<(int, String)> options;
  final int? selected;

  @override
  State<_SearchPickerSheet> createState() => _SearchPickerSheetState();
}

class _SearchPickerSheetState extends State<_SearchPickerSheet> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim();
    final visible = query.isEmpty
        ? widget.options
        : widget.options
            .where((option) => option.$2.contains(query))
            .toList(growable: false);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.7,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(widget.title,
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: AppColors.text)),
                    ),
                    IconButton(
                      tooltip: 'إغلاق',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(AppIcons.close, color: AppColors.muted),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  key: const Key('picker-search'),
                  controller: _search,
                  autofocus: false,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: 'ابحث بالاسم…',
                    prefixIcon: Icon(AppIcons.search, size: 20),
                  ),
                ),
              ),
              Expanded(
                child: visible.isEmpty
                    ? Center(
                        child: Text('مفيش نتائج مطابقة',
                            style: TextStyle(
                                fontSize: 13, color: AppColors.muted)),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.only(bottom: 12),
                        itemCount: visible.length,
                        itemBuilder: (context, index) {
                          final option = visible[index];
                          final selected = option.$1 == widget.selected;
                          return ListTile(
                            dense: true,
                            title: Text(
                              option.$2,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight:
                                    selected ? FontWeight.w700 : FontWeight.w500,
                                color: AppColors.text,
                              ),
                            ),
                            trailing: selected
                                ? Icon(AppIcons.check,
                                    size: 20, color: AppColors.accent)
                                : null,
                            onTap: () => Navigator.of(context).pop(option.$1),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

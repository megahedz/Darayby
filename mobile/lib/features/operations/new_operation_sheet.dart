import 'package:flutter/material.dart';

import '../../ui/theme.dart';
import 'quick_actions_sheet.dart';

/// ورقة «عملية جديدة» التي يفتحها زر + الكبير في الشريط السفلي:
/// شبكة 3 أعمدة ببلاطات (أيقونة في مربع باهت + تسمية)، حسب مواصفة الواجهة.
Future<void> showNewOperationSheet(
  BuildContext context, {
  required ValueChanged<String> onOpenSection,
  required VoidCallback onDone,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    barrierColor: const Color(0x73141C26),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheetContext) {
      final tiles = <_NewOpTile>[
        _NewOpTile('فاتورة بيع', Icons.receipt_long_rounded,
            () => onOpenSection('المبيعات')),
        _NewOpTile('فاتورة شراء', Icons.shopping_bag_rounded,
            () => onOpenSection('المشتريات')),
        _NewOpTile('سند قبض', Icons.south_west_rounded,
            () => showQuickActionSheet(sheetContext, action: 'قبض من عميل', onDone: onDone)),
        _NewOpTile('سند صرف', Icons.north_east_rounded,
            () => showQuickActionSheet(sheetContext, action: 'دفع لمورد', onDone: onDone)),
        _NewOpTile('مصروف', Icons.payments_rounded,
            () => showQuickActionSheet(sheetContext, action: 'مصروف', onDone: onDone)),
        _NewOpTile('تحويل', Icons.swap_horiz_rounded,
            () => showQuickActionSheet(sheetContext, action: 'تحويل بين الحسابات', onDone: onDone)),
        _NewOpTile('أصل جديد', Icons.apartment_rounded,
            () => onOpenSection('الأصول الثابتة')),
        _NewOpTile('عميل جديد', Icons.person_add_alt_1_rounded,
            () => onOpenSection('العملاء')),
        _NewOpTile('مورد جديد', Icons.local_shipping_rounded,
            () => onOpenSection('الموردون')),
      ];

      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text('عملية جديدة',
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: AppColors.text)),
                  ),
                  IconButton(
                    tooltip: 'إغلاق',
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    icon: const Icon(Icons.close_rounded, color: AppColors.muted),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              GridView.count(
                crossAxisCount: 3,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 0.98,
                children: [
                  for (final tile in tiles)
                    InkWell(
                      borderRadius: BorderRadius.circular(AppRadius.card),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        tile.open();
                      },
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            width: 52,
                            height: 52,
                            decoration: BoxDecoration(
                              color: AppColors.accentSoft,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Icon(tile.icon, color: AppColors.accent, size: 25),
                          ),
                          const SizedBox(height: 9),
                          Text(
                            tile.label,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: AppColors.text),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _NewOpTile {
  const _NewOpTile(this.label, this.icon, this.open);
  final String label;
  final IconData icon;
  final VoidCallback open;
}

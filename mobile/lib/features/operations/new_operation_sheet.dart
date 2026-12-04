import 'package:flutter/material.dart';

import '../../ui/theme.dart';
import 'quick_actions_sheet.dart';

/// ورقة «عملية جديدة» التي يفتحها زر + الكبير في الشريط السفلي (البند 6):
/// زاوية علوية 28px، مقبض سحب، سطر «اختار العملية»، وشبكة 3 أعمدة ببلاطات:
/// مربع أيقونة دائري بلونه الباهت الخاص، حد خفيف، تدرّج دخول (شفافية + 8px
/// لأسفل، 30ms بين البلاطات، 220ms لكل بلاطة)، وتكبير عند الضغط.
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
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (sheetContext) {
      final tiles = <_NewOpTile>[
        _NewOpTile('فاتورة بيع', Icons.receipt_long_rounded,
            AppColors.green, AppColors.greenTint,
            () => onOpenSection('المبيعات')),
        _NewOpTile('فاتورة شراء', Icons.shopping_bag_rounded,
            AppColors.amber, AppColors.amberTint,
            () => onOpenSection('المشتريات')),
        _NewOpTile('سند قبض', Icons.south_west_rounded,
            AppColors.teal, AppColors.tealTint,
            () => showQuickActionSheet(sheetContext, action: 'قبض من عميل', onDone: onDone)),
        _NewOpTile('سند صرف', Icons.north_east_rounded,
            AppColors.red, AppColors.redTint,
            () => showQuickActionSheet(sheetContext, action: 'دفع لمورد', onDone: onDone)),
        _NewOpTile('مصروف', Icons.payments_rounded,
            AppColors.amber, AppColors.amberTint,
            () => showQuickActionSheet(sheetContext, action: 'مصروف', onDone: onDone)),
        _NewOpTile('تحويل', Icons.swap_horiz_rounded,
            AppColors.blue, AppColors.blueTint,
            () => showQuickActionSheet(sheetContext, action: 'تحويل بين الحسابات', onDone: onDone)),
        _NewOpTile('أصل جديد', Icons.apartment_rounded,
            AppColors.purple, AppColors.purpleTint,
            () => onOpenSection('الأصول الثابتة')),
        _NewOpTile('عميل جديد', Icons.person_add_alt_1_rounded,
            AppColors.navy, AppColors.blueTint,
            () => onOpenSection('العملاء')),
        _NewOpTile('مورد جديد', Icons.local_shipping_rounded,
            AppColors.navy, AppColors.greyTint,
            () => onOpenSection('الموردون')),
      ];

      return _NewOperationBody(
        tiles: tiles,
        onClose: () => Navigator.of(sheetContext).pop(),
        sheetContext: sheetContext,
      );
    },
  );
}

/// الجسم بحركة دخول متدرّجة — كل بلاطة تطلع بعد اللي قبلها بـ 30ms.
class _NewOperationBody extends StatefulWidget {
  const _NewOperationBody({
    required this.tiles,
    required this.onClose,
    required this.sheetContext,
  });

  final List<_NewOpTile> tiles;
  final VoidCallback onClose;
  final BuildContext sheetContext;

  @override
  State<_NewOperationBody> createState() => _NewOperationBodyState();
}

class _NewOperationBodyState extends State<_NewOperationBody>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // «تقليل الحركة»: البلاطات تظهر فورًا بدون تدرّج دخول.
    if (MediaQuery.of(context).disableAnimations && !_controller.isCompleted) {
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 6, 20, 24),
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
                          fontWeight: FontWeight.w800,
                          color: AppColors.text)),
                ),
                IconButton(
                  tooltip: 'إغلاق',
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close_rounded, color: AppColors.muted),
                ),
              ],
            ),
            const Text(
              'اختار العملية',
              style: TextStyle(fontSize: 12.5, color: AppColors.muted),
            ),
            const SizedBox(height: 12),
            GridView.count(
              crossAxisCount: 3,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 0.92,
              children: [
                for (var i = 0; i < widget.tiles.length; i++)
                  _StaggeredTile(
                    index: i,
                    controller: _controller,
                    child: _NewOpTileView(
                      tile: widget.tiles[i],
                      onTap: () {
                        Navigator.of(widget.sheetContext).pop();
                        widget.tiles[i].open();
                      },
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// تدرّج الدخول: تظهر من أسفل 8px بتأخير 30ms لكل بلاطة.
class _StaggeredTile extends StatelessWidget {
  const _StaggeredTile({
    required this.index,
    required this.controller,
    required this.child,
  });

  final int index;
  final AnimationController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final start = (index * 0.12).clamp(0.0, 0.84);
    final animation = CurvedAnimation(
      parent: controller,
      curve: Interval(start, (start + 0.16).clamp(0.0, 1.0),
          curve: Curves.easeOutCubic),
    );
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.10),
          end: Offset.zero,
        ).animate(animation),
        child: child,
      ),
    );
  }
}

class _NewOpTileView extends StatefulWidget {
  const _NewOpTileView({required this.tile, required this.onTap});

  final _NewOpTile tile;
  final VoidCallback onTap;

  @override
  State<_NewOpTileView> createState() => _NewOpTileViewState();
}

class _NewOpTileViewState extends State<_NewOpTileView> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final tile = widget.tile;
    return AnimatedScale(
      scale: _pressed ? 0.96 : 1,
      duration: const Duration(milliseconds: 120),
      child: Material(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: widget.onTap,
          onHighlightChanged: (v) => setState(() => _pressed = v),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.line),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: tile.tint,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(tile.icon, color: tile.color, size: 23),
                ),
                const SizedBox(height: 8),
                Text(
                  tile.label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.text),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NewOpTile {
  const _NewOpTile(this.label, this.icon, this.color, this.tint, this.open);
  final String label;
  final IconData icon;
  final Color color;
  final Color tint;
  final VoidCallback open;
}

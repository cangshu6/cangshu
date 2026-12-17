import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../zh_script.dart';
import '../theme/motion.dart';

/// 流動高光骨架屏：灰色佔位形狀加一道由左至右掃過嘅高光帶，
/// 代替內容載入時嘅轉圈。子 widget 應該只係 [SkeletonBox] /
/// [SkeletonLine] 呢類佔位形狀；高光以 srcATop 疊加，唔會遮住
/// 卡片邊框等底層顏色。系統要求減少動態時靜態顯示。
class Shimmer extends StatefulWidget {
  const Shimmer({super.key, required this.child});
  final Widget child;

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer>
    with SingleTickerProviderStateMixin {
  late final _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _sweep.stop();
    } else if (!_sweep.isAnimating) {
      _sweep.repeat();
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (Motion.reduced(context)) return widget.child;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final band = Colors.white.withValues(alpha: dark ? .32 : .6);
    return AnimatedBuilder(
      animation: _sweep,
      child: widget.child,
      builder: (context, child) {
        final slide = -1 + 2 * _sweep.value;
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment(slide - 1, 0),
            end: Alignment(slide + 1, 0),
            colors: [
              band.withValues(alpha: 0),
              band,
              band.withValues(alpha: 0),
            ],
            stops: const [.3, .5, .7],
          ).createShader(bounds),
          child: child,
        );
      },
    );
  }
}

/// 骨架佔位塊（封面、按鈕、頭像等形狀）。
class SkeletonBox extends StatelessWidget {
  const SkeletonBox({
    super.key,
    this.width,
    this.height,
    this.radius = 8,
    this.circle = false,
  });
  final double? width;
  final double? height;
  final double radius;
  final bool circle;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: height,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        shape: circle ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: circle ? null : BorderRadius.circular(radius),
      ),
    ),
  );
}

/// 文字行佔位：闊度以父容器比例計，高度係行盒高（色塊佔約七成）。
class SkeletonLine extends StatelessWidget {
  const SkeletonLine({
    super.key,
    this.height = 14,
    this.widthFactor = 1,
    this.alignment = Alignment.centerLeft,
    this.radius = 4,
  });
  final double height;
  final double widthFactor;
  final Alignment alignment;
  final double radius;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: FractionallySizedBox(
      alignment: alignment,
      widthFactor: widthFactor,
      heightFactor: .7,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
    ),
  );
}

/// 集數格仔骨架：跟詳情頁選集格同尺寸嘅圓角塊陣列。
/// 純形狀，唔自帶高光——呼叫方用 [Shimmer] 包住。
class ChipsGridSkeleton extends StatelessWidget {
  const ChipsGridSkeleton({
    super.key,
    this.cellHeight = 54,
    this.radius = 12,
    this.gap = 10,
    this.columns = 0,
    this.cellWidth = 72,
    this.rows = 3,
  });
  final double cellHeight;
  final double radius;
  final double gap;

  /// 0 = 按 [cellWidth] 自動計列數。
  final int columns;
  final double cellWidth;
  final int rows;

  Widget _grid(int cols, int count) => Column(
    mainAxisSize: MainAxisSize.min,
    spacing: gap,
    children: [
      for (var r = 0; r < count; r++)
        SizedBox(
          height: cellHeight,
          child: Row(
            spacing: gap,
            children: [
              for (var c = 0; c < cols; c++)
                Expanded(
                  child: SkeletonBox(height: cellHeight, radius: radius),
                ),
            ],
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    // 列數已申報時唔用 LayoutBuilder：LayoutBuilder 唔支援
    // intrinsic 尺寸，放入 SliverFillRemaining(hasScrollBody:false)
    // 會俾佢查 intrinsic 高度而拋例外（手機詳情載入中集數空）。
    // 固定列數＋行數嘅 Column/Row 本身 intrinsic 安全。
    if (columns > 0) return _grid(columns, rows);
    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = math.max(
          4,
          ((constraints.maxWidth + gap) / (cellWidth + gap)).floor(),
        );
        final fit = constraints.hasBoundedHeight
            ? math.max(
                1,
                ((constraints.maxHeight + gap) / (cellHeight + gap)).floor(),
              )
            : rows;
        return _grid(cols, math.min(rows, fit));
      },
    );
  }
}

/// 列表骨架：卡片形狀嘅行（標題行 + 資訊行 + 右側掣位）。
/// 設計畀放喺父 ListView 入面做單一 item 用，所以係 Column 唔係自己捲。
class SkeletonList extends StatelessWidget {
  const SkeletonList({
    super.key,
    this.rows = 5,
    this.avatar = false,
    this.metaLines = 2,
  });
  final int rows;
  final bool avatar;
  final int metaLines;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      label: zh('正在加载'),
      child: ExcludeSemantics(
        child: Shimmer(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              for (var i = 0; i < rows; i++)
                Material(
                  color: colors.surfaceContainerLowest,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                    side: BorderSide(color: colors.outlineVariant),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (avatar) ...[
                          const SkeletonBox(
                            width: 40,
                            height: 40,
                            circle: true,
                          ),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const SkeletonLine(height: 20, widthFactor: .55),
                              for (var m = 0; m < metaLines; m++) ...[
                                const SizedBox(height: 6),
                                SkeletonLine(
                                  height: 15,
                                  widthFactor: m.isEven ? .38 : .48,
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        const SkeletonBox(width: 52, height: 32, radius: 16),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

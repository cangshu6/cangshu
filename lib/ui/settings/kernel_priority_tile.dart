import 'package:flutter/material.dart';

import '../../playback_kernel.dart';
import '../../playback_preferences.dart';
import 'settings_rows.dart';

/// 播放內核優先選擇。平台得一個內核就唔顯示（唔出死掣）；
/// 申報表加咗新內核（例如 Android ExoPlayer）呢度自動出現。
class KernelPriorityTile extends StatelessWidget {
  const KernelPriorityTile({
    super.key,
    required this.value,
    required this.onChanged,
    this.available,
  });

  final KernelPriority value;
  final ValueChanged<KernelPriority> onChanged;

  /// 測試注入用；預設用平台申報。
  final List<PlaybackKernel>? available;

  @override
  Widget build(BuildContext context) {
    final kernels = available ?? availablePlaybackKernels();
    if (kernels.length < 2) return const SizedBox.shrink();
    final options = {
      for (final kernel in kernels)
        ?priorityForKernel(kernel): '${kernel.label} 优先',
    };
    // 存檔值唔喺呢個平台選項（Android 預設/同步 avplayerFirst、
    // iOS 同步 exoplayerFirst）時，顯示申報順序第一個，同
    // orderedKernels 實際排序一致；用戶揀過先寫返存檔。
    final effective = options.containsKey(value)
        ? value
        : priorityForKernel(kernels.first);
    return ValueTile<KernelPriority>(
      title: '播放内核',
      subtitle: '优先使用所选内核播放，失败时自动切换到另一个内核',
      options: options,
      value: effective,
      onChanged: onChanged,
    );
  }
}

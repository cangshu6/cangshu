import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// AVPlayerLayer platform view（原生 viewType `duanju/avplayer_view`）。
/// 只喺 iOS/macOS 出現；其他平台唔應該行到呢度，保險出黑底。
class AvPlayerView extends StatelessWidget {
  const AvPlayerView({super.key});

  @override
  Widget build(BuildContext context) {
    if (Platform.isIOS) {
      return const UiKitView(
        viewType: 'duanju/avplayer_view',
        layoutDirection: TextDirection.ltr,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
    }
    if (Platform.isMacOS) {
      return const AppKitView(
        viewType: 'duanju/avplayer_view',
        layoutDirection: TextDirection.ltr,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
    }
    return const ColoredBox(color: Colors.black);
  }
}

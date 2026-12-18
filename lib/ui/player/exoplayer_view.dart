import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

/// ExoPlayer PlayerView platform view（原生 viewType
/// `duanju/exoplayer_view`，SurfaceView）。只喺 Android 出現；
/// 其他平台唔應該行到呢度，保險出黑底。
///
/// 用 hybrid composition（AndroidViewSurface）：SurfaceView 喺
/// virtual-display 合成下會黑畫面/唔跟裁切，hybrid 先穩陣。
/// 觸控穿透，控制層喺 Flutter 側。
class ExoPlayerView extends StatelessWidget {
  const ExoPlayerView({super.key});

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) return const ColoredBox(color: Colors.black);
    return PlatformViewLink(
      viewType: 'duanju/exoplayer_view',
      surfaceFactory: (context, controller) => AndroidViewSurface(
        controller: controller as AndroidViewController,
        gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      ),
      onCreatePlatformView: (params) =>
          PlatformViewsService.initSurfaceAndroidView(
              id: params.id,
              viewType: 'duanju/exoplayer_view',
              layoutDirection: TextDirection.ltr,
              creationParams: null,
              creationParamsCodec: const StandardMessageCodec(),
            )
            ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
            ..create(),
    );
  }
}

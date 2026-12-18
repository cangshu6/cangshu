import 'dart:async';

import 'package:duanju_app/playback_kernel.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/player/player_surface.dart';
import 'package:duanju_app/ui/settings/kernel_priority_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('single kernel platform hides the kernel priority tile', (
    tester,
  ) async {
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        child: MaterialApp(
          home: Scaffold(
            body: KernelPriorityTile(
              value: KernelPriority.avplayerFirst,
              onChanged: (_) {},
              available: const [PlaybackKernel.mpv],
            ),
          ),
        ),
      ),
    );
    expect(find.text('播放內核'), findsNothing);
  });

  testWidgets('dual kernel platform shows and changes kernel priority', (
    tester,
  ) async {
    KernelPriority? changed;
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        child: MaterialApp(
          home: Scaffold(
            body: KernelPriorityTile(
              value: KernelPriority.avplayerFirst,
              onChanged: (value) => changed = value,
              available: const [PlaybackKernel.avplayer, PlaybackKernel.mpv],
            ),
          ),
        ),
      ),
    );
    expect(find.text('播放內核'), findsOneWidget);
    await tester.tap(find.text('播放內核'));
    await tester.pumpAndSettle();
    expect(find.text('AVPlayer 優先'), findsWidgets);
    await tester.tap(find.text('mpv 優先').last);
    await tester.pumpAndSettle();
    expect(changed, KernelPriority.mpvFirst);
  });

  testWidgets('android tile shows ExoPlayer and mpv options', (tester) async {
    KernelPriority? changed;
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        child: MaterialApp(
          home: Scaffold(
            body: KernelPriorityTile(
              // Android 預設/舊檔值，選項入面無 avplayerFirst。
              value: KernelPriority.avplayerFirst,
              onChanged: (value) => changed = value,
              available: const [PlaybackKernel.exoplayer, PlaybackKernel.mpv],
            ),
          ),
        ),
      ),
    );
    expect(find.text('播放內核'), findsOneWidget);
    // 顯示正規化做 ExoPlayer 優先，同實際排序一致。
    expect(find.text('ExoPlayer 優先'), findsOneWidget);
    await tester.tap(find.text('播放內核'));
    await tester.pumpAndSettle();
    expect(find.text('ExoPlayer 優先'), findsWidgets);
    expect(find.text('AVPlayer 優先'), findsNothing);
    await tester.tap(find.text('mpv 優先').last);
    await tester.pumpAndSettle();
    expect(changed, KernelPriority.mpvFirst);
  });

  testWidgets('progress builder rebuilds from mock kernel state', (
    tester,
  ) async {
    final states = StreamController<KernelState>.broadcast();
    final errors = StreamController<String>.broadcast();
    var position = Duration.zero;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlaybackProgressBuilder(
            streams: KernelStreams(states.stream, errors.stream),
            builder: (context) => Text('pos ${position.inSeconds}'),
          ),
        ),
      ),
    );
    expect(find.text('pos 0'), findsOneWidget);
    position = const Duration(seconds: 7);
    states.add(const KernelState(position: Duration(seconds: 7)));
    await tester.pump();
    expect(find.text('pos 7'), findsOneWidget);
    await states.close();
    await errors.close();
  });
}

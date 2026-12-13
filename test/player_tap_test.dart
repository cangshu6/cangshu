import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/ui/player/player_tap.dart';

void main() {
  group('playerTapAction', () {
    test('控制列隱藏時點按只顯示控制列，不切換播放', () {
      expect(
        playerTapAction(controlsVisible: false),
        PlayerTapAction.showControls,
      );
    });

    test('控制列顯示時點按切換暫停／播放', () {
      expect(
        playerTapAction(controlsVisible: true),
        PlayerTapAction.togglePlayback,
      );
    });
  });
}

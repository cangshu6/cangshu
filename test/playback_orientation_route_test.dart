import "package:flutter_test/flutter_test.dart";
import "package:duanju_app/ui/player/playback_page.dart";

void main() {
  group("WideVideoRoute", () {
    test("首次入頁尺寸未知照舊豎屏", () {
      final route = WideVideoRoute();
      expect(
        route.update(aspectKnown: false, aspectRatio: 9 / 16, audio: false),
        isFalse,
      );
    });

    test("橫屏切集尺寸未知期間保留橫屏，唔跌豎屏", () {
      final route = WideVideoRoute();
      expect(
        route.update(aspectKnown: true, aspectRatio: 16 / 9, audio: false),
        isTrue,
      );
      // 自動接下集：session 清尺寸，新集尺寸未到。
      expect(
        route.update(aspectKnown: false, aspectRatio: 9 / 16, audio: false),
        isTrue,
      );
      expect(
        route.update(aspectKnown: true, aspectRatio: 16 / 9, audio: false),
        isTrue,
      );
    });

    test("下集真係豎屏，尺寸到先切豎屏", () {
      final route = WideVideoRoute();
      route.update(aspectKnown: true, aspectRatio: 16 / 9, audio: false);
      expect(
        route.update(aspectKnown: false, aspectRatio: 9 / 16, audio: false),
        isTrue,
      );
      expect(
        route.update(aspectKnown: true, aspectRatio: 9 / 16, audio: false),
        isFalse,
      );
      // 再切集未知期間保留豎屏。
      expect(
        route.update(aspectKnown: false, aspectRatio: 9 / 16, audio: false),
        isFalse,
      );
    });

    test("方形當橫屏、音頻唔當橫屏", () {
      final route = WideVideoRoute();
      expect(
        route.update(aspectKnown: true, aspectRatio: 1, audio: false),
        isTrue,
      );
      expect(
        route.update(aspectKnown: true, aspectRatio: 16 / 9, audio: true),
        isFalse,
      );
    });
  });
}

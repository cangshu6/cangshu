import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/ui/widgets/startup_splash.dart';

void main() {
  group('startupSplashReady', () {
    bool ready({
      bool storeReady = true,
      bool shellVisible = true,
      bool initialSourceReady = true,
      Duration elapsed = const Duration(seconds: 1),
      bool bootstrapFailed = false,
    }) => startupSplashReady(
      storeReady: storeReady,
      shellVisible: shellVisible,
      initialSourceReady: initialSourceReady,
      elapsed: elapsed,
      bootstrapFailed: bootstrapFailed,
    );

    test('就緒＋過最短時間先淡出', () {
      expect(ready(), isTrue);
      expect(ready(elapsed: const Duration(milliseconds: 300)), isFalse);
    });
    test('初始源未就緒唔露底（唔閃紅果）', () {
      expect(ready(initialSourceReady: false), isFalse);
      expect(ready(storeReady: false), isFalse);
    });
    test('條款／教學頁唔使等初始源', () {
      expect(ready(shellVisible: false, initialSourceReady: false), isTrue);
    });
    test('上限逾時唔無限等', () {
      expect(
        ready(
          storeReady: false,
          initialSourceReady: false,
          elapsed: startupSplashMaxDuration,
        ),
        isTrue,
      );
    });
    test('bootstrap 失敗即刻露錯誤頁', () {
      expect(
        ready(
          storeReady: false,
          elapsed: Duration.zero,
          bootstrapFailed: true,
        ),
        isTrue,
      );
    });
  });

  testWidgets('啟動動畫出品牌標記同 App 名', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: StartupSplash()),
    );
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('Hopeapp'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });
}

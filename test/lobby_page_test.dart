import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/ui/lobby/lobby_page.dart';
import 'package:duanju_app/zh_script.dart';

void main() {
  setUp(() => ChineseScript.mode = 'simplified');

  testWidgets('大厅显示五大类五张封面卡片', (tester) async {
    var openedVideo = false;
    await tester.pumpWidget(
      MaterialApp(home: LobbyPage(onOpenVideo: () => openedVideo = true, onOpenComic: () {}, onOpenMusic: () {})),
    );

    for (final title in ['仓鼠影视', '仓鼠漫画', '仓鼠音乐', '仓鼠小说', '仓鼠直播']) {
      expect(find.text(title), findsOneWidget);
    }
    for (final key in [
      'lobby-video',
      'lobby-comic',
      'lobby-music',
      'lobby-novel',
      'lobby-live',
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget);
    }

    await tester.tap(find.byKey(const ValueKey('lobby-video')));
    expect(openedVideo, isTrue);
  });

  testWidgets('漫画卡触发进入漫画子软件回调', (tester) async {
    var openedComic = false;
    await tester.pumpWidget(
      MaterialApp(
        home: LobbyPage(
          onOpenVideo: () {},
          onOpenComic: () => openedComic = true,
          onOpenMusic: () {},
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('lobby-comic')));
    expect(openedComic, isTrue);
  });
  testWidgets('音乐卡触发进入音乐子软件回调', (tester) async {
    var openedMusic = false;
    await tester.pumpWidget(
      MaterialApp(
        home: LobbyPage(
          onOpenVideo: () {},
          onOpenComic: () {},
          onOpenMusic: () => openedMusic = true,
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('lobby-music')));
    expect(openedMusic, isTrue);
  });
}

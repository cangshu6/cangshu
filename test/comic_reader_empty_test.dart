import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/comic/comic_reader_page.dart';
import 'package:duanju_app/zh_script.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _EmptyPagesRepository extends FakeRepository {
  @override
  Future<List<ComicPage>> comicPages(Drama drama, Episode episode) async =>
      const [];

  @override
  Future<String> cover(Drama drama, {bool force = false}) async => '';
}

void main() {
  const work = Drama(
    id: 'comicsrc:1',
    source: 'comicsrc',
    title: '空頁漫畫',
    kind: 'comic',
    episodes: 1,
  );

  testWidgets('comic chapter with no pages shows error, not crash', (
    tester,
  ) async {
    final store = await openStore();
    // resume 進度指向呢一話：舊版會 clamp(0, -1) 拋 ArgumentError。
    await store.saveWatch(watching(work, episode: 1, position: 5));
    await tester.pumpWidget(
      AppScope(
        repository: _EmptyPagesRepository(),
        child: MaterialApp(
          home: ComicReaderPage(
            store: store,
            drama: work,
            episodes: [
              Episode({'currentEpisode': 1}, 1),
            ],
            initialIndex: 0,
            resume: true,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    expect(find.text(zh('这一话暂时没有图片')), findsOneWidget);
    expect(find.text(zh('重试')), findsOneWidget);
  });

  testWidgets('comic reader with no episodes shows error with exit', (
    tester,
  ) async {
    final store = await openStore();
    await tester.pumpWidget(
      AppScope(
        repository: _EmptyPagesRepository(),
        child: MaterialApp(
          home: ComicReaderPage(
            store: store,
            drama: work,
            episodes: const [],
            initialIndex: 3,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    expect(find.text(zh('暂时没有可阅读的章节')), findsOneWidget);
    // 返回掣留住，唔困死用戶。
    expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
  });
}

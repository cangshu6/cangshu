import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/follow/follow_page.dart';

import 'support/fakes.dart';

class CoverRepository extends FakeRepository {
  final coverRequests = <String>[];
  late final String posterPath;
  @override
  Future<String> cover(Drama drama, {bool force = false}) async {
    coverRequests.add(drama.id);
    return posterPath;
  }
}

void main() {
  testWidgets('follow page TMDB tab: tap through movie/tv/anime/actor, covers requested',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('tmdb-cover-');
    addTearDown(() async { try { await dir.delete(recursive: true); } catch (_) {} });
    final poster = File('${dir.path}/poster.png')
      ..writeAsBytesSync(base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII='));
    final repo = CoverRepository()..posterPath = poster.path;
    final store = await openStore();
    // TMDB 只贊助：追劇 TMDB 格要贊助先出。
    await store.saveSyncState(
        store.syncState.copyWith(sponsored: true, adultUnlocked: true));
    Drama tmdb(String id, String title, String category) => Drama(
          id: id,
          source: 'tmdb',
          title: title,
          category: category,
          cover: 'https://image.tmdb.org/t/p/w500/x.jpg',
        );
    await store.toggleFavorite(tmdb('tmdb:movie:603', '黑客帝国', '电影'));
    await store.toggleFavorite(tmdb('tmdb:tv:1396', '绝命毒师', '剧集'));
    await store.toggleFavorite(tmdb('tmdb:tv:9', '动画剧', '动漫'));
    await store.toggleActressFollow(id: 'tmdb:person:31', name: '演员甲');

    await tester.pumpWidget(MaterialApp(
      home: AppScope(
        repository: repo,
        store: store,
        formFactor: FormFactor.phone,
        child: Scaffold(
          body: FollowPage(
            store: store,
            entryFocus: FocusNode(),
            onExitUp: () {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // 撳 TMDB tab
    await tester.tap(find.textContaining('TMDB').first);
    await tester.pumpAndSettle();
        expect(find.text('黑客帝國'), findsWidgets);
    expect(find.text('TMDB'), findsWidgets);
    expect(repo.coverRequests, contains('tmdb:movie:603'));

    await tester.tap(find.text('劇集').first);
    await tester.pumpAndSettle();
    expect(find.text('絕命毒師'), findsWidgets);
    expect(repo.coverRequests, contains('tmdb:tv:1396'));

    await tester.tap(find.text('動漫').first);
    await tester.pumpAndSettle();
    expect(find.text('動畫劇'), findsWidgets);

    await tester.tap(find.text('演員').first);
    await tester.pumpAndSettle();
    expect(find.text('演員甲'), findsWidgets);

    // 返電影格，封面圖 widget 存在（唔係 placeholder icon）
    await tester.tap(find.text('電影').first);
    await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
        expect(find.byType(Image), findsWidgets);
  });
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:duanju_app/javbus.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/tmdb.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/detail/detail_page.dart';
import 'package:duanju_app/ui/novel/novel_reader_page.dart';
import 'package:duanju_app/ui/widgets/skeleton.dart';
import 'package:duanju_app/zh_script.dart';

import 'support/fakes.dart';

class _PendingDetailRepository extends FakeRepository {
  final pending = Completer<DramaDetail>();

  @override
  Future<DramaDetail> detail(Drama drama, {bool force = false}) =>
      pending.future;

  @override
  Future<String> cover(Drama drama, {bool force = false}) async => '';
}

class _NovelRepository extends FakeRepository {
  @override
  Future<String> cover(Drama drama, {bool force = false}) async => '';

  @override
  Future<NovelChapter> novelText(Drama drama, Episode episode) async =>
      const NovelChapter(title: '第一章', paragraphs: ['正文段落']);
}

void main() {
  setUp(() {
    SourceSite.install(const [
      SourceSite('nosearch', '無搜尋源', '', pagedSearch: false),
      SourceSite('novelsrc', '小說源', '', pagedSearch: true, novel: true),
    ]);
  });

  testWidgets(
    'phone detail loading empty episodes skeleton no intrinsic error',
    (tester) async {
      final store = await openStore();
      final repository = _PendingDetailRepository();
      const drama = Drama(id: 'nosearch:1', source: 'nosearch', title: '測試劇');
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        AppScope(
          repository: repository,
          formFactor: FormFactor.phone,
          child: MaterialApp(
            home: DetailPage(
              store: store,
              drama: const Drama(
                id: 'nosearch:1',
                source: 'nosearch',
                title: '測試劇',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(ChipsGridSkeleton), findsOneWidget);
      expect(tester.takeException(), isNull);
      repository.pending.complete(DramaDetail(drama, const []));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('novel empty retry forces detail past 90s cache', (tester) async {
    final store = await openStore();
    final repository = _NovelRepository();
    const drama = Drama(
      id: 'novelsrc:1',
      source: 'novelsrc',
      title: '測試小說',
      kind: 'novel',
    );
    repository.details[drama.id] = DramaDetail(drama, [
      Episode({'id': 'c1', 'title': '第一章'}, 1),
    ]);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        formFactor: FormFactor.phone,
        child: MaterialApp(
          home: NovelReaderPage(
            store: store,
            drama: drama,
            episodes: const [],
            initialIndex: 0,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text(zh('暂时没有可阅读的章节')), findsOneWidget);
    await tester.tap(find.text(zh('重试')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(repository.detailForces, [true]);
    expect(find.textContaining('正文段落'), findsWidgets);
  });

  test('mergeActressCheckResults does not resurrect removed follow', () {
    const jav = ActressFollow(
      id: 'jav1',
      name: '女優甲',
      knownSlugs: {'a'},
      baselineDone: true,
    );
    final checked = applyActressCheck(jav, ['a', 'b'], nowMs: 1000);
    final merged = mergeActressCheckResults(
      const [ActressFollow(id: 'tmdb:person:2', name: '演員乙')],
      const [jav],
      {'jav1': checked},
    );
    expect(merged.map((f) => f.id), ['tmdb:person:2']);
  });

  test('actress check writeback preserves TMDB toggles during check', () async {
    final store = await openStore();
    const jav = ActressFollow(
      id: 'jav1',
      name: '女優甲',
      knownSlugs: {'a'},
      newSlugs: {'old'},
      baselineDone: true,
    );
    const snapshot = [jav, ActressFollow(id: 'tmdb:person:1', name: '演員甲')];
    await store.setActressFollows(snapshot);
    final checked = applyActressCheck(jav, ['a', 'b'], nowMs: 1000);

    // 檢查期間：TMDB 演員一取消、演員二新增、女優標記已睇。
    await store.toggleActressFollow(id: 'tmdb:person:1', name: '演員甲');
    await store.toggleActressFollow(id: 'tmdb:person:2', name: '演員乙');
    await store.markActressSeen('jav1');

    await store.applyActressCheckResults(
      snapshot: snapshot,
      checked: {'jav1': checked},
    );

    final follows = store.actressFollows;
    expect(follows.map((f) => f.id), ['jav1', 'tmdb:person:2']);
    // 今次新發現 b 要入；已睇清走嘅 old 唔可以俾舊結果帶返。
    expect(follows.first.newSlugs, {'b'});
    expect(follows.first.knownSlugs, {'a', 'b'});
  });

  test('concurrent toggle and check writeback both survive queue', () async {
    final store = await openStore();
    const jav = ActressFollow(
      id: 'jav1',
      name: '女優甲',
      knownSlugs: {'a'},
      baselineDone: true,
    );
    await store.setActressFollows(const [jav]);
    final checked = applyActressCheck(jav, ['a', 'b'], nowMs: 1000);
    final toggle = store.toggleActressFollow(id: 'tmdb:person:9', name: '演員丙');
    final writeback = store.applyActressCheckResults(
      snapshot: const [jav],
      checked: {'jav1': checked},
    );
    await Future.wait([toggle, writeback]);
    final follows = store.actressFollows;
    expect(follows.map((f) => f.id), containsAll(['jav1', 'tmdb:person:9']));
    expect(follows.firstWhere((f) => f.id == 'jav1').newSlugs, {'b'});
  });

  test('healFavoriteCategory fixes old TMDB anime favorite only', () async {
    final store = await openStore();
    const old = Drama(
      id: 'tmdb:tv:9',
      source: 'tmdb',
      title: '动画剧',
      category: '剧集',
      cover: 'https://image.tmdb.org/t/p/w500/x.jpg',
    );
    await store.toggleFavorite(old);
    const item = TmdbItem(id: 9, mediaType: 'tv', title: '动画剧', genreIds: [16]);
    await store.healFavoriteCategory(item.dramaId, item.followCategory);
    expect(store.favorites.single.category, '动漫');
    expect(store.favorites.single.title, '动画剧');
    expect(store.favorites.single.cover, old.cover);

    // 未收藏唔會俾自癒新增；重開 store 仍然係修正後分類。
    await store.healFavoriteCategory('tmdb:tv:404', '动漫');
    expect(store.favorites, hasLength(1));
    final restarted = await restartStore(store);
    expect(restarted.favorites.single.category, '动漫');
  });
}

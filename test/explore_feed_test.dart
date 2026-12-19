import 'package:duanju_app/explore_feed.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

Future<ExploreFeed> _open(
  FakeRepository repository, [
  Future<void> Function(LocalStore store)? prepare,
]) async {
  final store = await openStore();
  await prepare?.call(store);
  final explore = ExploreFeed(repository, store);
  addTearDown(explore.dispose);
  await pumpEventQueue();
  return explore;
}

List<String> _titles(ExploreFeed explore) => [
  for (final item in explore.items) item.title,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('hongguo opens on its first category with the first one featured', () async {
    final explore = await _open(FakeRepository());
    expect(explore.source?.id, 'hongguo');
    expect(
      [for (final tab in explore.tabs) tab.id],
      ['short_play'],
    );
    expect(explore.featured?.title, '分类short_play');
    expect(_titles(explore), isEmpty);
  });

  test('recent watching takes the lead on the first tab only', () async {
    final explore = await _open(
      FakeRepository(),
      (store) => store.saveWatch(watching(drama('w'), episode: 4)),
    );
    expect(explore.resume?.episode, 4);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['分类short_play']);
  });

  test('a visited tab comes back with its list, without asking again', () async {
    final repository = FakeRepository()
      ..boardList = const [
        RankingBoard(id: 'hongguo-hot', source: 'hongguo', name: '总热播榜'),
      ];
    final explore = await _open(repository);
    final picks = explore.feed;
    final requests = repository.catalogRequests.length;

    explore.select(explore.tabs.first.id);
    await pumpEventQueue();
    expect(_titles(explore), ['hongguo-hot第1名', 'hongguo-hot第2名']);

    explore.select('short_play');
    expect(explore.feed, same(picks));
    expect(_titles(explore), isEmpty);
    await pumpEventQueue();
    expect(repository.catalogRequests.length, requests);
  });

  test('refresh forces the current tab only', () async {
    final repository = FakeRepository();
    final explore = await _open(repository);
    await explore.refresh();
    expect(repository.catalogRequests.last, 'hongguo|short_play||1!');
  });

  test('neighbors of a loaded tab are fetched ahead on their own lane', () async {
    final repository = FakeRepository()
      ..boardList = const [
        RankingBoard(id: 'hongguo-hot', source: 'hongguo', name: '总热播榜'),
      ];
    final explore = await _open(repository);
    await pumpEventQueue();
    // No trailing 「未分類」 local tab since 2026-12-16, so the
    // only neighbor prefetch left is the ranking board itself.
    expect(repository.catalogRequests, ['hongguo|short_play||1']);
    expect(repository.catalogLanes, ['']);
    expect(repository.rankingRequests, ['hongguo-hot|1']);

    explore.select(explore.tabs.first.id);
    expect(explore.feed!.loading, isFalse);
    expect(_titles(explore), ['hongguo-hot第1名', 'hongguo-hot第2名']);
  });

  test('ranking boards of this source follow all, with their ranks', () async {
    final repository = FakeRepository()
      ..boardList = const [
        RankingBoard(id: 'hongguo-hot', source: 'hongguo', name: '总热播榜'),
        RankingBoard(id: 'huangdou-all', source: 'huangdou', name: '总榜'),
      ];
    final explore = await _open(repository);
    final tabs = explore.tabs;
    // Boards from other sources are not shown for this source.
    expect(
      [for (final tab in tabs) tab.name],
      ['总热播榜', '真人剧'],
    );
    expect(explore.resume, isNull);

    explore.select(tabs.first.id);
    await pumpEventQueue();
    expect(explore.featured, isNull);
    expect(_titles(explore), ['hongguo-hot第1名', 'hongguo-hot第2名']);
    await explore.feed!.loadMore();
    expect(
      [for (final item in explore.items) explore.rankOf(item)],
      [1, 2, 3, 4],
    );
    await explore.refresh();
    expect(repository.rankingRequests, [
      'hongguo-hot|1',
      'hongguo-hot|2',
      'hongguo-hot|1!',
    ]);

    explore.select('short_play');
    await pumpEventQueue();
    expect(explore.rankOf(explore.featured!), isNull);
  });

  test('turning the source off moves on, then back when it returns', () async {
    late LocalStore store;
    final explore = await _open(FakeRepository(), (value) async {
      store = value;
    });
    await store.setSourceEnabled('hongguo', false);
    await pumpEventQueue();
    expect(explore.source?.id, allSourcesEnabled ? 'hanxiaoquan' : null);
    expect(explore.feed == null, !allSourcesEnabled);

    await store.setSourceEnabled('hongguo', true);
    await pumpEventQueue();
    expect(explore.source?.id, 'hongguo');
    expect(explore.featured?.title, '分类short_play');
  });

  test('loaded and updated dramas refresh saved records', () async {
    final repository = FakeRepository();
    late LocalStore store;
    final explore = await _open(repository, (value) async {
      store = value;
      await store.toggleFavorite(drama('short_play-1', title: '旧名'));
    });
    await pumpEventQueue();
    expect(store.favorites.single.title, '分类short_play');

    repository.catalogUpdates.publish(drama('short_play-1', title: '新名'));
    await pumpEventQueue();
    expect(explore.featured?.title, '新名');
  });

  test('store update after manual install brings the filter bar back', () async {
    // 手動安裝（origin=local）：篩選被把關，篩選列唔出。
    installSourceFixture(hongguoOrigin: 'local');
    addTearDown(installSourceFixture);
    final repository = FakeRepository()
      ..filterGroupList = const [
        CatalogFilterGroup('period', '周期', [
          CatalogFilterOption('day', '日榜'),
          CatalogFilterOption('week', '周榜'),
        ]),
      ];
    final explore = await _open(repository);
    await pumpEventQueue();
    expect(explore.source?.origin, 'local');
    expect(explore.filterGroupsIn(explore.tab), isEmpty);
    expect(repository.filterRequests, isEmpty);

    // 經商店更新：核心 sidecar 同註冊表 origin 變 store，
    // sourcesRevision 通知已開的 explore feed。
    installSourceFixture(hongguoOrigin: 'store');
    repository.sourcesRevision.value++;
    await pumpEventQueue();
    expect(explore.source?.origin, 'store');
    expect(
      [for (final group in explore.filterGroupsIn(explore.tab)) group.id],
      ['period'],
    );
    expect(repository.filterRequests, isNotEmpty);
  });
  test('module update invalidates filter groups and stale picks', () async {
    installSourceFixture(hongguoOrigin: 'store');
    addTearDown(installSourceFixture);
    final repository = FakeRepository()
      ..filterGroupList = const [
        CatalogFilterGroup('year', '年份', [
          CatalogFilterOption('', '全部'),
          CatalogFilterOption('2024', '2024'),
        ]),
      ];
    final explore = await _open(repository);
    await pumpEventQueue();
    expect(
      [for (final group in explore.filterGroupsIn(explore.tab)) group.id],
      ['year'],
    );
    explore.setFilterPick(explore.tab, 'year', '2024');
    await pumpEventQueue();
    expect(explore.filterPicksIn(explore.tab), {'year': '2024'});

    // 模組更新：新版篩選組唔同咗，世代加一。舊 groups 即刻
    // 唔顯示，唔鎖死；補攞後舊選擇（year）要清走。
    repository.filterGroupList = const [
      CatalogFilterGroup('sort', '排序', [
        CatalogFilterOption('', '全部'),
        CatalogFilterOption('hot', '最热'),
      ]),
    ];
    repository.bumpCatalogEpoch('hongguo');
    expect(explore.filterGroupsIn(explore.tab), isEmpty);

    explore.select(explore.tab.id);
    await pumpEventQueue();
    expect(
      [for (final group in explore.filterGroupsIn(explore.tab)) group.id],
      ['sort'],
    );
    expect(explore.filterPicksIn(explore.tab), isEmpty);
  });
}

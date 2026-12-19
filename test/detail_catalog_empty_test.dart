import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:duanju_app/live/live_models.dart';
import 'package:duanju_app/live/live_page.dart';
import 'package:duanju_app/live/live_repository.dart';
import 'package:duanju_app/live/live_sources.dart';
import 'package:duanju_app/live/live_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/detail/actor_catalog_page.dart';
import 'package:duanju_app/ui/detail/detail_page.dart';
import 'package:duanju_app/ui/explore/explore_page.dart';
import 'package:duanju_app/ui/explore/folder_page.dart';
import 'package:duanju_app/ui/follow/follow_page.dart';
import 'package:duanju_app/ui/novel/novel_reader_page.dart';
import 'package:duanju_app/ui/widgets/cover_image.dart';
import 'package:duanju_app/zh_script.dart';

import 'support/fakes.dart';

class _EmptyCatalogRepository extends FakeRepository {
  var catalogCalls = 0;

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
    Map<String, String> filters = const {},
    bool tagSearch = false,
  }) async {
    catalogCalls++;
    return CatalogPage(const [], page: page);
  }

  @override
  Future<String> cover(Drama drama, {bool force = false}) async => '';

  @override
  Future<NovelChapter> novelText(Drama drama, Episode episode) async =>
      const NovelChapter(title: '第一章', paragraphs: ['正文段落']);
}

class _EmptyLiveRepository extends LiveRepository {
  var channelCalls = 0;

  @override
  Future<List<LivePlatform>> platforms(
    LiveSource source, {
    bool force = false,
  }) async => const [LivePlatform(id: 'all', name: '全部')];

  @override
  Future<List<LiveChannel>> channels(
    LiveSource source,
    LivePlatform platform, {
    int page = 1,
    bool force = false,
  }) async {
    channelCalls++;
    return channelCalls < 2
        ? const []
        : const [
            LiveChannel(
              key: 'k1',
              name: '測試頻道',
              urls: ['https://example.com/live.m3u8'],
            ),
          ];
  }
}

void main() {
  setUp(() {
    SourceSite.install(const [
      SourceSite('nosearch', '無搜尋源', '', pagedSearch: false),
      SourceSite('comicsrc', '漫畫源', '', pagedSearch: true, comic: true),
      SourceSite('novelsrc', '小說源', '', pagedSearch: true, novel: true),
      SourceSite('imagesrc', '圖片源', '', pagedSearch: true, image: true),
    ]);
  });

  test('catalog empty title follows content kind', () {
    expect(catalogEmptyTitle(kind: 'comic'), '这里还没有漫画');
    expect(catalogEmptyTitle(kind: 'image'), '这里还没有图片');
    expect(catalogEmptyTitle(kind: 'novel'), '这里还没有小说');
    expect(catalogEmptyTitle(kind: 'video', comic: true), '这里还没有剧');
    expect(catalogEmptyTitle(kind: '', novel: true), '这里还没有小说');
    expect(catalogEmptyTitle(kind: '', image: true), '这里还没有图片');
    expect(catalogEmptyTitle(kind: '', comic: true), '这里还没有漫画');
    expect(catalogEmptyTitle(kind: ''), '这里还没有剧');
  });

  test('detail episode unit follows content kind', () {
    Drama drama({
      String source = 'nosearch',
      String kind = '',
      bool comic = false,
      bool novel = false,
    }) => Drama(
      id: 'x',
      source: source,
      title: 'x',
      kind: kind,
      comic: comic,
      novel: novel,
    );
    expect(detailEpisodeUnit(drama(kind: 'comic')), '话');
    expect(detailEpisodeUnit(drama(kind: 'image')), '组');
    expect(detailEpisodeUnit(drama(kind: 'novel')), '章');
    expect(detailEpisodeUnit(drama(kind: 'video')), '集');
    expect(detailEpisodeUnit(drama(source: 'comicsrc')), '话');
    expect(detailEpisodeUnit(drama(source: 'novelsrc')), '章');
    expect(detailEpisodeUnit(drama(source: 'imagesrc')), '组');
    expect(detailEpisodeUnit(drama()), '集');
    // 逐件 kind 明示優先，唔俾站源申報蓋過。
    expect(detailEpisodeUnit(drama(source: 'imagesrc', kind: 'video')), '集');
    expect(detailEpisodeUnit(drama(source: 'imagesrc', kind: 'comic')), '话');
    expect(detailEpisodeUnit(drama(source: 'imagesrc', kind: 'novel')), '章');
    expect(detailEpisodeUnit(drama(source: 'comicsrc', kind: 'image')), '组');
    // 逐件 comic/novel 標記（冇 kind）。
    expect(detailEpisodeUnit(drama(comic: true)), '话');
    expect(detailEpisodeUnit(drama(novel: true)), '章');
    // Drama.episodeUnit 同 detailEpisodeUnit 同一邏輯。
    expect(drama(kind: 'image').episodeUnit, '组');
    expect(drama(source: 'imagesrc').episodeUnit, '组');
  });

  test('uniform and download job episode units', () {
    Drama drama(String kind) =>
        Drama(id: 'x-$kind', source: 'nosearch', title: 'x', kind: kind);
    expect(uniformEpisodeUnit([drama('image'), drama('image')]), '组');
    expect(uniformEpisodeUnit([drama('comic')]), '话');
    expect(uniformEpisodeUnit([drama('image'), drama('video')]), '集');
    expect(uniformEpisodeUnit(const []), '集');

    DownloadJob job(Drama drama, String kind) => DownloadJob(
      id: 'j',
      drama: drama,
      episode: Episode(const {}, 1),
      state: 'completed',
      kind: kind,
    );
    // 圖片 job 嘅 kind 係 comic（逐頁下載），單位跟 drama 出「组」。
    expect(job(drama('image'), 'comic').episodeUnit, '组');
    expect(job(drama('comic'), 'comic').episodeUnit, '话');
    expect(job(drama('video'), '').episodeUnit, '集');
    // 舊 job drama 冇 kind：靠 job kind=comic 後備出「话」。
    expect(job(drama(''), 'comic').episodeUnit, '话');
  });

  test('detail play index range guard', () {
    expect(detailPlayIndexInRange(0, 3), isTrue);
    expect(detailPlayIndexInRange(2, 3), isTrue);
    expect(detailPlayIndexInRange(3, 3), isFalse);
    expect(detailPlayIndexInRange(-1, 3), isFalse);
    expect(detailPlayIndexInRange(0, 0), isFalse);
  });

  Future<void> pumpPage(
    WidgetTester tester,
    _EmptyCatalogRepository repository,
    Widget page, {
    Size size = const Size(390, 844),
    FormFactor formFactor = FormFactor.phone,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        formFactor: formFactor,
        child: MaterialApp(home: page),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('cover badge unit follows content kind', (tester) async {
    final repository = _EmptyCatalogRepository();
    Drama work(String kind, int episodes) => Drama(
      id: 'x-$kind',
      source: 'nosearch',
      title: 'x',
      kind: kind,
      episodes: episodes,
    );
    await pumpPage(
      tester,
      repository,
      Scaffold(
        body: Column(
          children: [
            for (final (kind, episodes) in [
              ('image', 1),
              ('comic', 2),
              ('novel', 3),
              ('video', 4),
            ])
              SizedBox(
                width: 120,
                height: 160,
                child: DramaCover(drama: work(kind, episodes)),
              ),
          ],
        ),
      ),
    );
    expect(find.text(zhContent('共 1 组')), findsOneWidget);
    expect(find.text(zhContent('共 2 话')), findsOneWidget);
    expect(find.text(zhContent('共 3 章')), findsOneWidget);
    expect(find.text(zhContent('共 4 集')), findsOneWidget);
  });

  testWidgets('folder empty state offers retry', (tester) async {
    final store = await openStore();
    final repository = _EmptyCatalogRepository();
    await pumpPage(
      tester,
      repository,
      FolderPage(
        store: store,
        source: SourceSite.byId('nosearch'),
        category: const CatalogCategory('all', '全部'),
        folder: const Drama(
          id: 'f1',
          source: 'nosearch',
          sourceId: 'folder:f1',
          title: '資料夾',
          folder: true,
        ),
      ),
    );
    expect(find.text(zh('文件夹是空的')), findsOneWidget);
    expect(repository.catalogCalls, 1);
    await tester.tap(find.text(zh('重试')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(repository.catalogCalls, 2);
  });

  testWidgets('actor empty state offers retry', (tester) async {
    final store = await openStore();
    final repository = _EmptyCatalogRepository();
    await pumpPage(
      tester,
      repository,
      ActorCatalogPage(
        store: store,
        source: SourceSite.byId('nosearch'),
        actorRef: 'a1',
        actorName: '演員甲',
      ),
    );
    expect(find.text(zh('暂无作品')), findsOneWidget);
    expect(repository.catalogCalls, 1);
    await tester.tap(find.text(zh('重试')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(repository.catalogCalls, 2);
  });

  testWidgets('novel empty chapters offers retry and reloads detail', (
    tester,
  ) async {
    final store = await openStore();
    final repository = _EmptyCatalogRepository();
    const drama = Drama(
      id: 'novelsrc:1',
      source: 'novelsrc',
      title: '測試小說',
      kind: 'novel',
    );
    repository.details[drama.id] = DramaDetail(drama, [
      Episode({'id': 'c1', 'title': '第一章'}, 1),
    ]);
    await pumpPage(
      tester,
      repository,
      NovelReaderPage(
        store: store,
        drama: drama,
        episodes: const [],
        initialIndex: 0,
      ),
    );
    expect(find.text(zh('暂时没有可阅读的章节')), findsOneWidget);
    await tester.tap(find.text(zh('重试')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(repository.detailRequests, 1);
    expect(find.text(zh('暂时没有可阅读的章节')), findsNothing);
    expect(find.textContaining('正文段落'), findsWidgets);
  });

  testWidgets('live empty channels offers retry', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final repository = _EmptyLiveRepository();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.phone,
        child: MaterialApp(
          home: LivePage(repository: repository, store: LiveStore(preferences)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text(zh('该分类暂时没有频道')), findsOneWidget);
    expect(repository.channelCalls, 1);
    await tester.tap(find.text(zh('重试')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(repository.channelCalls, 2);
    expect(find.text(zh('该分类暂时没有频道')), findsNothing);
  });

  testWidgets('favorite tag on non-search source explains instead of silent', (
    tester,
  ) async {
    final store = await openStore();
    await store.toggleFavoriteTag('nosearch', 'mytag');
    final repository = _EmptyCatalogRepository();
    await pumpPage(
      tester,
      repository,
      FollowPage(store: store, entryFocus: FocusNode(), onExitUp: () {}),
    );
    await tester.tap(find.byKey(const ValueKey('follow-tab-tags')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('mytag'), findsOneWidget);
    await tester.tap(find.text('mytag'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining(zh('不支持按标签搜索')), findsOneWidget);
  });

  testWidgets('detail cast without a route has no ink ripple and unit is 话', (
    tester,
  ) async {
    final store = await openStore();
    final repository = _EmptyCatalogRepository();
    const drama = Drama(
      id: 'nosearch:1',
      source: 'nosearch',
      title: '測試漫畫',
      episodes: 12,
      kind: 'comic',
    );
    repository.details[drama.id] = DramaDetail(
      drama,
      [
        Episode({'id': 'e1'}, 1),
        Episode({'id': 'e2'}, 2),
      ],
      cast: const [CastMember(name: '演員甲')],
    );
    await pumpPage(
      tester,
      repository,
      DetailPage(store: store, drama: drama),
      size: const Size(1200, 900),
      formFactor: FormFactor.window,
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining(zh('共 12 话')), findsWidgets);
    final castName = find.textContaining('演員甲');
    expect(castName, findsWidgets);
    expect(
      find.ancestor(of: castName.first, matching: find.byType(InkWell)),
      findsNothing,
    );
  });
}

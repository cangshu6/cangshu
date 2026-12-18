import 'package:duanju_app/download_converter.dart';
import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/live/live_sources.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/merge_queue.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/downloads/downloads_page.dart';
import 'package:duanju_app/ui/follow/follow_page.dart';
import 'package:duanju_app/ui/history/history_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

void _installGreenSources() {
  SourceSite.install([
    SourceSite('normal1', 'NormalSrc', '', library: true),
    SourceSite('adult1', 'AdultSrc', '', adult: true, library: true),
    SourceSite('liveadult', 'LiveAdultSrc', '', live: true),
    SourceSite('livepublic', 'LivePublicSrc', '',
        live: true, livePublic: true),
    SourceSite('maccms-x', 'MacCmsSrc', '', macCms: true),
  ]);
}

Drama _drama(String source, String title) =>
    Drama(id: '$source:$title', source: source, title: title, episodes: 10);

Future<LocalStore> _seededStore() async {
  _installGreenSources();
  final store = await openStore();
  store.sourcesChanged();
  await store.setMacCmsServerSources([
    {'id': 'maccms-x', 'adult': true},
  ]);
  await store.toggleFavorite(_drama('normal1', 'NormalTitle'));
  await store.toggleFavorite(_drama('adult1', 'AdultTitle'));
  await store.toggleFavorite(_drama('tmdb', 'TmdbTitle'));
  await store.toggleFavorite(_drama('javbus', 'JavTitle'));
  await store.saveWatch(watching(_drama('normal1', 'NormalTitle')));
  await store.saveWatch(watching(_drama('adult1', 'AdultTitle')));
  await store.toggleFavoriteTag('normal1', 'NormalTag');
  await store.toggleFavoriteTag('adult1', 'AdultTag');
  await store.saveLibrarySite(
    'adult1',
    [_drama('adult1', 'AdultLibraryTitle')],
    epoch: store.profileEpoch,
  );
  await store.saveLibrarySite(
    'normal1',
    [_drama('normal1', 'NormalLibraryTitle')],
    epoch: store.profileEpoch,
  );
  await store.rememberSearch('SecretQuery');
  return store;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(installSourceFixture);

  test('predicate: adult/live/maccms/javbus hidden, tmdb exempt', () async {
    final store = await _seededStore();
    expect(store.recordSourceVisible('adult1'), isTrue);
    await store.setShowAdultContent(false);
    expect(store.greenMode, isTrue);
    expect(store.recordSourceVisible('normal1'), isTrue);
    expect(store.recordSourceVisible('adult1'), isFalse);
    expect(store.recordSourceVisible('liveadult'), isFalse);
    expect(store.recordSourceVisible('livepublic'), isTrue);
    // MacCMS 伺服器清單 adult 同核心註冊（adult=false）取聯集。
    expect(store.recordSourceVisible('maccms-x'), isFalse);
    expect(store.recordSourceVisible('javbus'), isFalse);
    expect(store.recordSourceVisible('tmdb'), isTrue);
    // 判斷唔到：預設 fail-open，已安裝記錄靠 allowsSource 擋；
    // 下載/提示面傳 unknownVisible:false fail-closed。
    expect(store.adultFlagOf('unknown-src'), isNull);
    expect(store.recordSourceVisible('unknown-src'), isTrue);
    expect(
      store.recordSourceVisible('unknown-src', unknownVisible: false),
      isFalse,
    );
  });

  test('store lists hide adult in green, restore after, truth unchanged',
      () async {
    final store = await _seededStore();
    final adultId = 'adult1:AdultTitle';
    expect(store.favorites.map((d) => d.title),
        containsAll(['NormalTitle', 'AdultTitle', 'TmdbTitle']));
    await store.setShowAdultContent(false);
    expect(store.favorites.map((d) => d.title),
        containsAll(['NormalTitle', 'TmdbTitle']));
    expect(store.favorites.map((d) => d.title),
        isNot(contains('AdultTitle')));
    expect(store.favorites.map((d) => d.title), isNot(contains('JavTitle')));
    expect(store.history.map((e) => e.drama.title), ['NormalTitle']);
    expect(store.favoriteTags.map((t) => t.tag), ['NormalTag']);
    expect(store.librarySiteItems('adult1'), isEmpty);
    expect(store.librarySiteItems('normal1').single.title,
        'NormalLibraryTitle');
    expect(store.recentSearches, isEmpty);
    // 真值語意不變：經下載詳情撳收藏唔會誤刪。
    expect(store.isFavorite(adultId), isTrue);
    expect(store.watched(adultId), isNotNull);
    expect(store.isFavoriteTag('adult1', 'AdultTag'), isTrue);
    expect(store.inLibrarySite('adult1', 'adult1:AdultLibraryTitle'),
        isTrue);
    // 綠色下搜尋唔清走舊搜尋歷史。
    await store.rememberSearch('GreenQuery');
    expect(store.recentSearches, isEmpty);
    await store.setShowAdultContent(true);
    expect(store.favorites.map((d) => d.title),
        containsAll(['NormalTitle', 'AdultTitle', 'TmdbTitle', 'JavTitle']));
    expect(store.history.length, 2);
    expect(store.favoriteTags.length, 2);
    expect(store.librarySiteItems('adult1').single.title,
        'AdultLibraryTitle');
    expect(store.recentSearches, containsAll(['GreenQuery', 'SecretQuery']));
  });

  test('snapshot: uninstalled adult/normal judged, unknown fail-closed',
      () async {
    final store = await _seededStore();
    // 模擬卸載：站源清單冇咗 adult1/normal1，快照保留。
    SourceSite.install([
      SourceSite('other', 'OtherSrc', ''),
    ]);
    await store.setShowAdultContent(false);
    expect(store.adultSnapshotOf('adult1'), isTrue);
    expect(store.adultSnapshotOf('normal1'), isFalse);
    expect(
      store.recordSourceVisible('adult1', unknownVisible: false),
      isFalse,
    );
    expect(
      store.recordSourceVisible('normal1', unknownVisible: false),
      isTrue,
    );
    // 缺源提示：成人唔計、已知正常照計。
    final missing = store.missingSourceRecords();
    expect(missing.follows.containsKey('adult1'), isFalse);
    expect(missing.follows['normal1'], 1);
    expect(missing.history.containsKey('adult1'), isFalse);
    expect(missing.history['normal1'], 1);
  });

  test('sync counts hide adult in green', () async {
    final store = await _seededStore();
    final before = store.syncCounts();
    await store.setShowAdultContent(false);
    final green = store.syncCounts();
    // tracking: normal+tmdb 計，adult+javbus 唔計。
    expect(green['tracking'], before['tracking']! - 2);
    expect(green['history'], before['history']! - 1);
    // favorites（站方收藏）: adult library 唔計。
    expect(green['favorites'], before['favorites']! - 1);
  });

  test('live favourites green visibility fail-closed', () {
    _installGreenSources();
    expect(LiveSource.isGreenVisibleSource('douyu'), isTrue);
    expect(LiveSource.isGreenVisibleSource('xiuguo'), isFalse);
    expect(LiveSource.isGreenVisibleSource('livepublic'), isTrue);
    expect(LiveSource.isGreenVisibleSource('liveadult'), isFalse);
    expect(LiveSource.isGreenVisibleSource('uninstalled-live'), isFalse);
    expect(LiveSource.isGreenVisibleSource(''), isFalse);
  });

  test('download overview visible jobs/active hide adult+unknown', () async {
    final store = await _seededStore();
    final repository = FakeRepository()
      ..jobs = [
        downloadJob(_drama('normal1', 'NormalTitle'), 1,
            state: 'downloading', progress: .5),
        downloadJob(_drama('adult1', 'AdultTitle'), 1,
            state: 'downloading', progress: .5),
        downloadJob(_drama('unknown-src', 'UnknownTitle'), 1,
            state: 'downloading', progress: .5),
        downloadJob(_drama('adult1', 'AdultTitle'), 2),
      ];
    final overview = DownloadOverview(
      repository,
      store,
      interval: const Duration(hours: 1),
    );
    addTearDown(overview.dispose);
    await pumpEventQueue();
    expect(overview.active, 3);
    await store.setShowAdultContent(false);
    expect(overview.jobs.length, 4);
    expect(overview.visibleJobs.map((j) => j.drama.title), ['NormalTitle']);
    expect(overview.active, 1);
    expect(overview.completed, 0);
    await store.setShowAdultContent(true);
    expect(overview.active, 3);
  });

  testWidgets('follow page green: adult title/chip/badge hidden',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await _seededStore();
    await store.setShowAdultContent(false);
    await tester.pumpWidget(MaterialApp(
      home: AppScope(
        repository: FakeRepository(),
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
    expect(find.text('NormalTitle'), findsWidgets);
    expect(find.text('AdultTitle'), findsNothing);
    expect(find.textContaining('AdultSrc'), findsNothing);
    // 追劇 badge 只計 normal（tmdb 入自己格、adult 隱藏）。
    expect(find.text('1'), findsWidgets);
    // 收藏标签 tab：成人 tag 唔出，badge 只計 normal。
    await tester.tap(find.byKey(const ValueKey('follow-tab-tags')));
    await tester.pumpAndSettle();
    expect(find.text('NormalTag'), findsWidgets);
    expect(find.textContaining('AdultTag'), findsNothing);
    expect(find.textContaining('AdultSrc'), findsNothing);
  });

  testWidgets('follow page all-adult empty state matches no records',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    _installGreenSources();
    final store = await openStore();
    await store.toggleFavorite(_drama('adult1', 'AdultTitle'));
    await store.setShowAdultContent(false);
    await tester.pumpWidget(MaterialApp(
      home: AppScope(
        repository: FakeRepository(),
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
    expect(find.text('AdultTitle'), findsNothing);
    expect(find.textContaining('還沒有追劇'), findsWidgets);
    expect(find.textContaining('未安裝'), findsNothing);
    expect(find.textContaining('已隱藏'), findsNothing);
  });

  testWidgets('history page green: adult title/chip hidden', (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await _seededStore();
    await store.setShowAdultContent(false);
    await tester.pumpWidget(MaterialApp(
      home: AppScope(
        repository: FakeRepository(),
        store: store,
        formFactor: FormFactor.phone,
        child: Scaffold(body: HistoryPage(store: store, root: true)),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('NormalTitle'), findsWidgets);
    expect(find.text('AdultTitle'), findsNothing);
    expect(find.textContaining('AdultSrc'), findsNothing);
  });

  testWidgets('downloads page green: adult title/chip/tab counts hidden',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await _seededStore();
    await store.setShowAdultContent(false);
    final repository = FakeRepository()
      ..jobs = [
        downloadJob(_drama('normal1', 'NormalTitle'), 1,
            state: 'downloading', progress: .5),
        downloadJob(_drama('adult1', 'AdultTitle'), 1,
            state: 'downloading', progress: .5),
        downloadJob(_drama('adult1', 'AdultTitle'), 2),
        downloadJob(_drama('normal1', 'NormalTitle'), 2),
      ];
    final overview = DownloadOverview(
      repository,
      store,
      interval: const Duration(hours: 1),
    );
    final converter = DownloadConverter(repository, overview);
    final merges = MergeQueue(repository);
    await tester.pumpWidget(MaterialApp(
      home: AppScope(
        repository: repository,
        store: store,
        formFactor: FormFactor.phone,
        child: DownloadsPage(
          store: store,
          downloads: overview,
          converter: converter,
          merges: merges,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('NormalTitle'), findsWidgets);
    expect(find.textContaining('AdultTitle'), findsNothing);
    expect(find.textContaining('AdultSrc'), findsNothing);
    // tab 數量只計可見：下載中 1、已下載 1。
    expect(find.textContaining('下載中 1'), findsWidgets);
    expect(find.textContaining('已下載 1'), findsWidgets);
    converter.dispose();
    overview.dispose();
  });
}

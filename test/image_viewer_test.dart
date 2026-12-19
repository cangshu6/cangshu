import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/detail/detail_page.dart';
import 'package:duanju_app/ui/image/image_viewer_page.dart';
import 'package:duanju_app/zh_script.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _ImageRepository extends FakeRepository {
  _ImageRepository(this.paths);

  final List<String> paths;
  var failFirstPageOnce = false;
  var pageImageCalls = 0;

  @override
  Future<List<ComicPage>> comicPages(Drama drama, Episode episode) async => [
    for (var i = 0; i < paths.length; i++)
      ComicPage(url: 'https://example.invalid/image-${i + 1}.png'),
  ];

  @override
  Future<String> comicPageImage(Drama drama, ComicPage page) async {
    pageImageCalls++;
    final match = RegExp(r'image-(\d+)\.png').firstMatch(page.url);
    final index = int.parse(match!.group(1)!) - 1;
    if (failFirstPageOnce && index == 0 && pageImageCalls == 1) {
      throw StateError('temporary image failure');
    }
    return paths[index];
  }
}

/// 第一組頁圖全部卡住唔回，第二組即刻回：驗證切組之後
/// 舊組載入完成會釋放名額俾新組，唔會永遠唔載入。
class _SwitchRepository extends FakeRepository {
  _SwitchRepository(this.path);

  final String path;
  final blockers = <Completer<String>>[];
  var secondGroupCalls = 0;

  @override
  Future<List<ComicPage>> comicPages(Drama drama, Episode episode) async => [
    for (var i = 1; i <= 4; i++)
      ComicPage(url: 'https://example.invalid/ep${episode.number}-$i.png'),
  ];

  @override
  Future<String> comicPageImage(Drama drama, ComicPage page) {
    if (page.url.contains('/ep1-')) {
      final blocker = Completer<String>();
      blockers.add(blocker);
      return blocker.future;
    }
    secondGroupCalls++;
    return Future.value(path);
  }
}

List<String> _makeImages(Directory directory, int count) {
  // 1x1 transparent PNG. The viewer only needs real decodable files;
  // layout and interaction are what this test operates.
  final bytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=',
  );
  final paths = <String>[];
  for (var i = 0; i < count; i++) {
    final file = File('${directory.path}/image-${i + 1}.png');
    file.writeAsBytesSync(bytes);
    paths.add(file.path);
  }
  return paths;
}

Future<void> _deleteTemp(Directory directory) async {
  try {
    await directory.delete(recursive: true);
  } on PathAccessException {
    // Windows keeps decoded image files locked briefly after the
    // widget test ends; the temp directory is disposable either way.
  }
}

Future<void> _settleImages(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 120)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

/// 開右上「···」選單。
Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('image-viewer-menu')));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('image routing respects explicit kind over source declaration', () {
    SourceSite.install([
      const SourceSite('album', 'Album', '', available: true, image: true),
      const SourceSite('comic', 'Comic', '', available: true, comic: true),
    ]);
    addTearDown(() => SourceSite.install(const []));

    Drama work(String source, String kind) =>
        Drama(id: '$source:1', source: source, title: 'Work', kind: kind);

    expect(detailUsesImageViewer(work('album', '')), isTrue);
    expect(detailUsesImageViewer(work('album', 'comic')), isFalse);
    expect(detailUsesImageViewer(work('album', 'novel')), isFalse);
    expect(detailUsesImageViewer(work('album', 'video')), isFalse);
    expect(detailUsesImageViewer(work('comic', 'image')), isTrue);
    expect(detailEpisodeUnit(work('album', '')), '组');
  });

  testWidgets('phone viewer operates minimal controls and menu', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final directory = Directory.systemTemp.createTempSync('image-viewer-');
    addTearDown(() => _deleteTemp(directory));
    final paths = _makeImages(directory, 6);
    SourceSite.install([
      const SourceSite('album', 'Album', '', available: true, image: true),
    ]);
    addTearDown(() => SourceSite.install(const []));
    final store = await openStore();
    final repository = _ImageRepository(paths);
    final work = Drama(
      id: 'album:1',
      source: 'album',
      title: '海边日落',
      description: '图片集说明',
      kind: 'image',
      episodes: 2,
    );
    final episodes = [
      Episode({'title': '第一组', 'currentEpisode': 1}, 1),
      Episode({'title': '第二组', 'currentEpisode': 2}, 2),
    ];

    await tester.pumpWidget(
      AppScope(
        repository: repository,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: ImageViewerPage(
            store: store,
            drama: work,
            episodes: episodes,
            initialIndex: 0,
          ),
        ),
      ),
    );
    await _settleImages(tester);

    // 簡潔版：頂部返回／張數／收藏／「···」，底部縮圖條；
    // 冇縮放條、冇資料條，標題唔直接顯示（入選單）。
    expect(find.byKey(const ValueKey('image-viewer-pages')), findsOneWidget);
    expect(find.text('1 / 6'), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer-back')), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer-favorite')), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer-menu')), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer-strip')), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer-zoom-bar')), findsNothing);
    expect(find.byKey(const ValueKey('image-viewer-phone-info')), findsNothing);
    expect(find.text(zhContent('海边日落')), findsNothing);

    // 左右滑動翻頁。
    await tester.drag(
      find.byKey(const ValueKey('image-viewer-pages')),
      const Offset(-300, 0),
    );
    await _settleImages(tester);
    expect(find.text('2 / 6'), findsOneWidget);
    await tester.drag(
      find.byKey(const ValueKey('image-viewer-pages')),
      const Offset(300, 0),
    );
    await _settleImages(tester);
    expect(find.text('1 / 6'), findsOneWidget);

    // 縮圖跳轉。
    await tester.tap(find.byKey(const ValueKey('image-viewer-thumb-3')));
    await _settleImages(tester);
    expect(find.text('4 / 6'), findsOneWidget);

    // 鍵盤翻頁：箭咀／PageDown／Home／End。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await _settleImages(tester);
    expect(find.text('5 / 6'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await _settleImages(tester);
    expect(find.text('6 / 6'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await _settleImages(tester);
    expect(find.text('1 / 6'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await _settleImages(tester);
    expect(find.text('6 / 6'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await _settleImages(tester);
    expect(find.text('5 / 6'), findsOneWidget);

    // 雙擊放大後拖拉唔翻頁（pan），適應視窗後先再滑到。
    await tester.tapAt(const Offset(195, 330));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(const Offset(195, 330));
    await tester.pumpAndSettle();
    await tester.drag(
      find.byKey(const ValueKey('image-viewer-pages')),
      const Offset(-300, 0),
    );
    await _settleImages(tester);
    expect(find.text('5 / 6'), findsOneWidget);

    // 收藏。
    await tester.tap(find.byKey(const ValueKey('image-viewer-favorite')));
    await tester.pump();
    expect(store.isFavorite(work.id), isTrue);

    // 「···」選單：標題／尺寸、保存、複製、適應視窗、全屏、圖組。
    await _openMenu(tester);
    expect(find.text(zhContent('海边日落')), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer-save')), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer-copy')), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer-fit')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('image-viewer-fullscreen')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('image-viewer-episodes')), findsOneWidget);
    // 適應視窗（唔跌功能）：還原後滑動翻頁返嚟。
    await tester.tap(find.byKey(const ValueKey('image-viewer-fit')));
    await tester.pumpAndSettle();
    expect(find.text('5 / 6'), findsOneWidget);
    await tester.drag(
      find.byKey(const ValueKey('image-viewer-pages')),
      const Offset(-300, 0),
    );
    await _settleImages(tester);
    expect(find.text('6 / 6'), findsOneWidget);

    // 2.5 秒無操作自動隱藏：淨圖＋底部進度線，點畫面出返。
    await tester.pump(const Duration(milliseconds: 2600));
    expect(find.byKey(const ValueKey('image-viewer-counter')), findsNothing);
    expect(find.byKey(const ValueKey('image-viewer-strip')), findsNothing);
    expect(find.byKey(const ValueKey('image-viewer-menu')), findsNothing);
    expect(find.byKey(const ValueKey('image-viewer-progress')), findsOneWidget);
    await tester.tapAt(const Offset(195, 330));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('image-viewer-counter')), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer-progress')), findsNothing);

    // 操作後重新計時：撳縮圖後 2.3 秒仲顯示，再 0.3 秒先隱藏。
    // 縮圖條保持目前位置（6/6），撳目前嗰張。
    await tester.tap(find.byKey(const ValueKey('image-viewer-thumb-5')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('6 / 6'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 2300));
    expect(find.byKey(const ValueKey('image-viewer-counter')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('image-viewer-counter')), findsNothing);
    await tester.tapAt(const Offset(195, 330));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('image-viewer-counter')), findsOneWidget);

    // 經選單切換圖組。
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('image-viewer-episodes')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(zhContent('第二组')));
    await tester.pumpAndSettle();
    await _settleImages(tester);
    expect(find.text('1 / 6'), findsOneWidget);
    await _openMenu(tester);
    expect(find.textContaining(zhContent('第二组')), findsWidgets);
    // 上一組／下一組喺選單入面。
    expect(
      find.byKey(const ValueKey('image-viewer-previous-episode')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('image-viewer-next-episode')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('image-viewer-previous-episode')),
    );
    await tester.pumpAndSettle();
    await _settleImages(tester);
    expect(find.text('1 / 6'), findsOneWidget);

    // 經選單全屏開關。
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('image-viewer-fullscreen')));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('image-viewer-counter')), findsOneWidget);
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('image-viewer-fullscreen')));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('image-viewer-counter')), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('thumbnail strip keeps current position after auto-hide', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final directory = Directory.systemTemp.createTempSync(
      'image-viewer-strip-',
    );
    addTearDown(() => _deleteTemp(directory));
    final paths = _makeImages(directory, 30);
    SourceSite.install([
      const SourceSite('album', 'Album', '', available: true, image: true),
    ]);
    addTearDown(() => SourceSite.install(const []));
    final store = await openStore();
    await tester.pumpWidget(
      AppScope(
        repository: _ImageRepository(paths),
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: ImageViewerPage(
            store: store,
            drama: Drama(
              id: 'album:1',
              source: 'album',
              title: 'Strip',
              kind: 'image',
              episodes: 1,
            ),
            episodes: [
              Episode({'title': '第一组', 'currentEpisode': 1}, 1),
            ],
            initialIndex: 0,
          ),
        ),
      ),
    );
    await _settleImages(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await _settleImages(tester);
    expect(find.text('30 / 30'), findsOneWidget);
    double stripPixels() => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('image-viewer-strip')),
            matching: find.byType(Scrollable),
          ),
        )
        .position
        .pixels;
    final before = stripPixels();
    expect(before, greaterThan(0));

    // 自動隱藏後再點畫面出返：縮圖條唔可以跌返開頭，
    // 目前圖片嘅縮圖要留喺原位。
    await tester.pump(const Duration(milliseconds: 2600));
    expect(find.byKey(const ValueKey('image-viewer-strip')), findsNothing);
    await tester.tapAt(const Offset(195, 330));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('image-viewer-strip')), findsOneWidget);
    expect(stripPixels(), closeTo(before, 1));
    expect(find.byKey(const ValueKey('image-viewer-thumb-29')), findsOneWidget);
  });

  testWidgets('wide viewer defaults to big image, panels toggle from menu', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final directory = Directory.systemTemp.createTempSync('image-viewer-wide-');
    addTearDown(() => _deleteTemp(directory));
    final paths = _makeImages(directory, 8);
    final store = await openStore();
    final repository = _ImageRepository(paths);
    String? clipboard;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final work = Drama(
      id: 'album:2',
      source: 'album',
      title: 'Wide Album',
      description: 'Wide description',
      kind: 'image',
      episodes: 1,
    );
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: ImageViewerPage(
            store: store,
            drama: work,
            episodes: [
              Episode({'title': 'Album', 'currentEpisode': 1}, 1),
            ],
            initialIndex: 0,
          ),
        ),
      ),
    );
    await _settleImages(tester);

    // 預設大圖＋底部縮圖，左右欄收起。
    expect(find.byKey(const ValueKey('image-viewer-left-panel')), findsNothing);
    expect(find.byKey(const PageStorageKey('image-viewer-grid')), findsNothing);
    expect(find.byKey(const ValueKey('image-viewer-info-panel')), findsNothing);
    expect(find.byKey(const ValueKey('image-viewer-strip')), findsOneWidget);
    expect(find.text('Wide Album'), findsNothing);

    // 選單開左欄（縮圖格），格仔跳轉。
    await _openMenu(tester);
    expect(
      find.byKey(const ValueKey('image-viewer-toggle-left')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('image-viewer-toggle-right')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('image-viewer-toggle-left')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('image-viewer-left-panel')),
      findsOneWidget,
    );
    expect(
      find.byKey(const PageStorageKey('image-viewer-grid')),
      findsOneWidget,
    );
    final gridThumb = find.descendant(
      of: find.byKey(const PageStorageKey('image-viewer-grid')),
      matching: find.byKey(const ValueKey('image-viewer-thumb-2')),
    );
    await tester.tap(gridThumb);
    await _settleImages(tester);
    expect(find.text('3 / 8'), findsOneWidget);

    // 選單開右欄（資料欄）。
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('image-viewer-toggle-right')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('image-viewer-info-panel')),
      findsOneWidget,
    );
    expect(find.text('Wide Album'), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer-meta')), findsOneWidget);

    // 收起左右欄。
    await tester.tap(find.byKey(const ValueKey('image-viewer-close-left')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('image-viewer-close-right')));
    await tester.pump();
    expect(find.byKey(const ValueKey('image-viewer-left-panel')), findsNothing);
    expect(find.byKey(const ValueKey('image-viewer-info-panel')), findsNothing);

    // 經選單複製連結。
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('image-viewer-copy')));
    await tester.pump();
    expect(clipboard, 'https://example.invalid/image-3.png');

    // 鍵盤翻頁。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await _settleImages(tester);
    expect(find.text('2 / 8'), findsOneWidget);

    // 自動隱藏＋點畫面出返。
    await tester.pump(const Duration(milliseconds: 2600));
    expect(find.byKey(const ValueKey('image-viewer-counter')), findsNothing);
    expect(find.byKey(const ValueKey('image-viewer-progress')), findsOneWidget);
    await tester.tapAt(const Offset(720, 450));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('image-viewer-counter')), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('image page error can retry', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final directory = Directory.systemTemp.createTempSync(
      'image-viewer-error-',
    );
    addTearDown(() => _deleteTemp(directory));
    final paths = _makeImages(directory, 2);
    final store = await openStore();
    final repository = _ImageRepository(paths)..failFirstPageOnce = true;
    final work = Drama(
      id: 'album:3',
      source: 'album',
      title: 'Retry Album',
      kind: 'image',
      episodes: 1,
    );

    await tester.pumpWidget(
      AppScope(
        repository: repository,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: ImageViewerPage(
            store: store,
            drama: work,
            episodes: [
              Episode({'currentEpisode': 1}, 1),
            ],
            initialIndex: 0,
          ),
        ),
      ),
    );
    await _settleImages(tester);
    expect(find.byKey(const ValueKey('image-viewer-retry-0')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('image-viewer-retry-0')));
    await _settleImages(tester);
    expect(find.byKey(const ValueKey('image-viewer-retry-0')), findsNothing);
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('switching group loads after stale loads finish', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final directory = Directory.systemTemp.createTempSync(
      'image-viewer-switch-',
    );
    addTearDown(() => _deleteTemp(directory));
    final paths = _makeImages(directory, 1);
    final store = await openStore();
    final repository = _SwitchRepository(paths.single);
    const work = Drama(
      id: 'album:switch',
      source: 'album',
      title: 'Switch Album',
      kind: 'image',
      episodes: 2,
    );
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: ImageViewerPage(
            store: store,
            drama: work,
            episodes: [
              Episode({'currentEpisode': 1}, 1),
              Episode({'currentEpisode': 2}, 2),
            ],
            initialIndex: 0,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // 第一組 3 個並發載入全部卡住，佔滿名額。
    expect(repository.blockers, hasLength(3));

    // 載入中 spinner 令 pumpAndSettle 永遠唔停：手動 pump。
    await tester.tap(find.byKey(const ValueKey('image-viewer-menu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const ValueKey('image-viewer-next-episode')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // 新組已排隊但名額未釋放，仲未開始載入。
    expect(repository.secondGroupCalls, 0);
    expect(find.text('1 / 4'), findsOneWidget);

    // 舊組載入完成：必須釋放名額並 pump 新組 queue。
    for (final blocker in repository.blockers) {
      blocker.complete(paths.single);
    }
    await _settleImages(tester);
    expect(repository.secondGroupCalls, greaterThan(0));
    expect(find.text(zh('原图加载中')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
  });
}

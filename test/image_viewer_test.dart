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
    expect(detailUsesImageViewer(work('album', 'video')), isFalse);
    expect(detailUsesImageViewer(work('comic', 'image')), isTrue);
    expect(detailEpisodeUnit(work('album', '')), '组');
  });

  testWidgets('phone viewer operates swipe controls thumbnails and zoom', (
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

    expect(find.byKey(const ValueKey('image-viewer-pages')), findsOneWidget);
    expect(find.text('1 / 6'), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer-strip')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('image-viewer-phone-info')),
      findsOneWidget,
    );
    expect(find.text(zhContent('海边日落')), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('image-viewer-thumb-3')));
    await _settleImages(tester);
    expect(find.text('4 / 6'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await _settleImages(tester);
    expect(find.text('5 / 6'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('image-viewer-zoom-in')));
    await tester.pumpAndSettle();
    expect(find.text('125%'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('image-viewer-fit')));
    await tester.pumpAndSettle();
    expect(find.text('100%'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('image-viewer-favorite')));
    await tester.pump();
    expect(store.isFavorite(work.id), isTrue);

    // Tap the main image to hide the glass controls, then tap again.
    await tester.tapAt(const Offset(195, 330));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('image-viewer-counter')), findsNothing);
    await tester.tapAt(const Offset(195, 330));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('image-viewer-counter')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('image-viewer-episodes-phone')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(zhContent('第二组')));
    await tester.pumpAndSettle();
    await _settleImages(tester);
    expect(find.text('1 / 6'), findsOneWidget);
    expect(find.textContaining(zhContent('第二组')), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('image-viewer-fullscreen')));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('image-viewer-counter')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('image-viewer-fullscreen')));
    await tester.pump(const Duration(milliseconds: 350));
    expect(
      find.byKey(const ValueKey('image-viewer-phone-info')),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('wide viewer shows three glass columns and copy works', (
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

    expect(
      find.byKey(const ValueKey('image-viewer-left-panel')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('image-viewer-grid')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('image-viewer-info-panel')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('image-viewer-strip')), findsOneWidget);
    expect(find.text('Wide Album'), findsOneWidget);

    final gridThumb = find.descendant(
      of: find.byKey(const ValueKey('image-viewer-grid')),
      matching: find.byKey(const ValueKey('image-viewer-thumb-2')),
    );
    await tester.tap(gridThumb);
    await _settleImages(tester);
    expect(find.text('3 / 8'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('image-viewer-copy')));
    await tester.pump();
    expect(clipboard, 'https://example.invalid/image-3.png');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await _settleImages(tester);
    expect(find.text('2 / 8'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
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
    await tester.pump(const Duration(seconds: 1));
  });
}

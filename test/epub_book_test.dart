import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/novel/epub_book.dart';
import 'package:duanju_app/ui/novel/novel_reader_page.dart';
import 'package:duanju_app/zh_script.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

List<int> _epubBytes({
  String chapterBody = '<p>第一段正文</p><p>第二段正文</p>',
  Map<String, List<int>> extra = const {},
}) {
  final archive = Archive()
    ..addFile(
      ArchiveFile.string(
        'META-INF/container.xml',
        '<?xml version="1.0"?>'
            '<container><rootfiles>'
            '<rootfile full-path="OEBPS/content.opf"/>'
            '</rootfiles></container>',
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'OEBPS/content.opf',
        '<?xml version="1.0"?>'
            '<package><metadata><title>測試書</title></metadata>'
            '<manifest><item id="c1" href="c1.xhtml"/></manifest>'
            '<spine><itemref idref="c1"/></spine></package>',
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'OEBPS/c1.xhtml',
        '<html><head><title>第一章</title></head>'
            '<body>$chapterBody</body></html>',
      ),
    );
  extra.forEach((name, bytes) {
    archive.addFile(ArchiveFile.bytes(name, bytes));
  });
  return ZipEncoder().encode(archive);
}

class _EpubRepository extends FakeRepository {
  _EpubRepository(this.paths);

  final List<String> paths;
  var downloadCalls = 0;
  var novelTextCalls = 0;

  @override
  Future<String> downloadEpubFile(Drama drama, Episode episode) async =>
      paths[downloadCalls++];

  @override
  Future<NovelChapter> novelText(Drama drama, Episode episode) async {
    novelTextCalls++;
    throw StateError('novelText must not be used for EPUB');
  }

  @override
  Future<String> cover(Drama drama, {bool force = false}) async => '';
}

void main() {
  test('valid epub parses chapters', () {
    final book = EpubBook.parse(_epubBytes());
    expect(book.title, '測試書');
    expect(book.chapters, hasLength(1));
    expect(book.chapters.single.paragraphs, ['第一段正文', '第二段正文']);
  });

  test('corrupt epub throws FormatException, not a loop', () {
    expect(
      () => EpubBook.parse(utf8.encode('this is not a zip')),
      throwsFormatException,
    );
    expect(() => EpubBook.parse(const []), throwsFormatException);
  });

  test('entry count limit is enforced before reading content', () {
    final bytes = _epubBytes(
      extra: {
        for (var i = 0; i < 10; i++) 'OEBPS/extra-$i.txt': [1, 2, 3],
      },
    );
    expect(() => EpubBook.parse(bytes, maxEntries: 5), throwsFormatException);
  });

  test('oversized chapter entry is rejected by declared size', () {
    final bytes = _epubBytes(chapterBody: '<p>${'字' * 5000}</p>');
    expect(
      () => EpubBook.parse(bytes, maxEntryBytes: 1024),
      throwsFormatException,
    );
  });

  test('cumulative decompressed size limit is enforced', () {
    expect(
      () => EpubBook.parse(_epubBytes(), maxTotalReadBytes: 128),
      throwsFormatException,
    );
  });

  test('huge non-text entries are never decompressed', () {
    // 圖片條目遠超單檔上限都唔應該拖冧成本書：解析器只解壓
    // container／OPF／章節，唔掂圖片。
    final bytes = _epubBytes(
      extra: {'OEBPS/cover.jpg': List.filled(200000, 7)},
    );
    final book = EpubBook.parse(bytes, maxEntryBytes: 8192);
    expect(book.chapters.single.paragraphs, ['第一段正文', '第二段正文']);
  });

  test('single huge paragraph is truncated to chapter limit', () {
    final book = EpubBook.parse(
      _epubBytes(chapterBody: '<p>${'字' * 400000}</p>'),
    );
    final paragraph = book.chapters.single.paragraphs.single;
    expect(utf8.encode(paragraph).length, lessThanOrEqualTo(512 * 1024));
    expect(paragraph, isNotEmpty);
  });

  testWidgets('corrupt cached epub is evicted and retry re-downloads', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('epub-retry-');
    addTearDown(() => directory.delete(recursive: true));
    final corrupt = File('${directory.path}/book.epub')
      ..writeAsBytesSync(utf8.encode('corrupt cache'));
    final valid = File('${directory.path}/book2.epub')
      ..writeAsBytesSync(_epubBytes());
    final store = await openStore();
    final repository = _EpubRepository([corrupt.path, valid.path]);
    const work = Drama(
      id: 'novelsrc:epub1',
      source: 'novelsrc',
      title: '測試書',
      kind: 'novel',
      episodes: 1,
    );
    // EPUB 讀檔係真 IO：成個 pump 入 runAsync 先完成到。
    await tester.runAsync(() async {
      await tester.pumpWidget(
        AppScope(
          repository: repository,
          child: MaterialApp(
            home: NovelReaderPage(
              store: store,
              drama: work,
              episodes: [
                Episode({
                  'title': '全書',
                  'currentEpisode': 1,
                  'videoUrl': 'https://example.invalid/book.epub',
                }, 1),
              ],
              initialIndex: 0,
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    // 壞檔出錯誤，唔自動 loop；壞快取已被刪走。
    expect(find.text(zh('重试')), findsOneWidget);
    expect(corrupt.existsSync(), isFalse);
    expect(repository.downloadCalls, 1);
    expect(repository.novelTextCalls, 0);

    await tester.runAsync(() async {
      await tester.tap(find.text(zh('重试')));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    // 重試真係重新下載並展開，唔係攞返同一份壞檔／跌去 novelText。
    expect(repository.downloadCalls, 2);
    expect(repository.novelTextCalls, 0);
    expect(find.textContaining('第一段正文'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}

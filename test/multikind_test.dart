import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

void main() {
  test('category kind stamps items for reader routing', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory('v', '影片', kind: 'video'),
        CatalogCategory('c', '漫畫', kind: 'comic'),
        CatalogCategory('i', '圖片', kind: 'image'),
        CatalogCategory('n', '小說', kind: 'novel'),
        CatalogCategory('x', '舊分類'),
      ];
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    final byId = {for (final c in catalog.categories) c.id: c};

    final video = await catalog.fetch(byId['v']!);
    expect(video.items.first.kind, 'video');
    expect(video.items.first.isComicKind, isFalse);
    expect(video.items.first.isNovelKind, isFalse);

    final comic = await catalog.fetch(byId['c']!);
    expect(comic.items.first.kind, 'comic');
    expect(comic.items.first.isComicKind, isTrue);

    final image = await catalog.fetch(byId['i']!);
    expect(image.items.first.kind, 'image');
    expect(image.items.first.isComicKind, isTrue);
    expect(image.items.first.isImageKind, isTrue);

    final novel = await catalog.fetch(byId['n']!);
    expect(novel.items.first.kind, 'novel');
    expect(novel.items.first.isNovelKind, isTrue);

    final legacy = await catalog.fetch(byId['x']!);
    expect(legacy.items.first.kind, isEmpty);
  });

  test('item kind parses and invalid kind is dropped', () {
    final drama = Drama.fromJson({
      'id': 'hongguo:1',
      'source': 'hongguo',
      'title': 't',
      'kind': 'comic',
    });
    expect(drama.kind, 'comic');
    expect(drama.isComicKind, isTrue);
    final bad = Drama.fromJson({
      'id': 'hongguo:2',
      'source': 'hongguo',
      'title': 't',
      'kind': 'bogus',
    });
    expect(bad.kind, isEmpty);
    expect(
      CatalogCategory.fromJson({'id': 'c', 'name': '漫畫', 'kind': 'novel'}).kind,
      'novel',
    );
  });

  test('explicit comic/novel kind is not overridden by image source', () {
    SourceSite.install(const [
      SourceSite('album', 'Album', '', available: true, image: true),
    ]);
    addTearDown(installSourceFixture);
    Drama work(String kind) =>
        Drama(id: 'album:1', source: 'album', title: 'Work', kind: kind);

    // 站源申報 image，但逐件明示 comic/novel：跟明示類型走。
    expect(work('comic').usesImageViewer, isFalse);
    expect(work('comic').isComicKind, isTrue);
    expect(work('comic').episodeUnit, '话');
    expect(work('novel').usesImageViewer, isFalse);
    expect(work('novel').isNovelKind, isTrue);
    expect(work('novel').episodeUnit, '章');
    expect(work('').usesImageViewer, isTrue);
    expect(work('').episodeUnit, '组');

    // 入口冇 kind、detail 先明示：合併後跟 detail 明示走，
    // 唔俾站源 image 蓋過（詳情路由用合併後 drama）。
    final merged = work('').merge(work('novel'));
    expect(merged.kind, 'novel');
    expect(merged.usesImageViewer, isFalse);
    // 入口明示、detail 冇申報：明示 kind 唔丟失。
    final kept = work('comic').merge(work(''));
    expect(kept.kind, 'comic');
    expect(kept.usesImageViewer, isFalse);
  });
}

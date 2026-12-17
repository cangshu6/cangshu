import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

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
}

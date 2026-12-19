import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _TopicRepository extends FakeRepository {
  @override
  CatalogPage pageFor(String source, String category, String query, int page) =>
      CatalogPage(
        [drama('p$page', source: source, category: '都市')],
        hasMore: true,
        page: page,
      );
}

void main() {
  test('categories normalize remote names and add cached topics', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory('short_play', '真人剧'),
        CatalogCategory('comic', 'AI成人漫剧'),
        CatalogCategory('comic_again', 'AI漫剧'),
      ]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
        drama('3', category: 'AI 漫剧'),
        drama('4', source: 'huangdou', category: '甜宠'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      [for (final category in catalog.categories) category.id],
      ['short_play', 'comic', 'comic_again', 'local:成长', 'local:都市'],
    );
    expect(catalog.categories[1].name, 'AI 漫劇');
    expect(catalog.categories[2].name, 'AI 漫劇');
  });

  test('server topics replace the cached topics', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory('short_play', '真人剧'),
        CatalogCategory('tag:cate_96', '甜宠'),
        CatalogCategory('tag:cate_1', '都市'),
      ]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      [for (final category in catalog.categories) category.id],
      ['short_play', 'tag:cate_96', 'tag:cate_1'],
    );
  });

  test('a cached topic lists every remembered drama in it', () async {
    final repository = _TopicRepository()
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    final topic = catalog.categories.last;
    expect(topic.local, isTrue);

    final page = await catalog.fetch(topic);
    expect(repository.catalogRequests, ['hongguo|||1']);
    expect(
      [for (final item in page.items) item.id],
      ['hongguo:1', 'hongguo:p1'],
    );
    expect(page.hasMore, isTrue);
  });

  test('search pages only where the source searches by page', () async {
    final repository = _TopicRepository();
    final huangdou = await SourceCatalog(
      repository,
      const SourceSite('huangdou', '黄豆', '精选短剧'),
    ).search('剧名');
    final hongguo = await SourceCatalog(
      repository,
      SourceSite.byId('hongguo'),
    ).search('剧名', page: 2);
    expect(huangdou.hasMore, isFalse);
    expect(hongguo.hasMore, isTrue);
    expect(repository.catalogRequests, ['huangdou||剧名|1', 'hongguo||剧名|2']);
  });

  test('filters follow the refreshed origin after a store update', () async {
    final repository = FakeRepository()
      ..filterGroupList = const [
        CatalogFilterGroup('sort', '排序', [
          CatalogFilterOption('', '全部'),
          CatalogFilterOption('hot', '最热'),
        ]),
      ];
    final catalog = SourceCatalog(
      repository,
      const SourceSite('hongguo', '红果', '', available: true, origin: 'local'),
    );
    const tab = CatalogCategory('short_play', '真人剧');
    expect(await catalog.filters(tab), isEmpty);
    expect(repository.filterRequests, isEmpty);

    catalog.refreshSource(
      const SourceSite('hongguo', '红果', '', available: true, origin: 'store'),
    );
    expect(
      [for (final group in await catalog.filters(tab)) group.id],
      ['sort'],
    );
    expect(repository.filterRequests, ['hongguo|short_play']);
  });

  test(
    'empty origin gets no filters when the store index is unavailable',
    () async {
      final repository = FakeRepository()
        ..filterGroupList = const [
          CatalogFilterGroup('sort', '排序', [
            CatalogFilterOption('', '全部'),
            CatalogFilterOption('hot', '最热'),
          ]),
        ];
      final catalog = SourceCatalog(
        repository,
        const SourceSite('xiaoyakankan', '小鸭看看', '', available: true),
      );
      const tab = CatalogCategory('movie', '电影');
      expect(await catalog.filters(tab), isEmpty);
      expect(repository.filterRequests, isEmpty);
    },
  );

  test('no uncategorized tab when the module declares categories', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory('movie', '电影'),
        CatalogCategory('tv', '剧集'),
      ]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: ''),
        drama('2', category: '  '),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      [for (final category in catalog.categories) category.id],
      ['movie', 'tv'],
    );
  });

  test('named local buckets survive without declared categories', () async {
    final repository = FakeRepository()
      ..categoryList = const [CatalogCategory.all]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: ''),
        drama('3', category: '成长'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      [for (final category in catalog.categories) category.id],
      ['local:成长', 'local:都市'],
    );
  });

  test('uncategorized stays the only tab without any category', () async {
    final repository = FakeRepository()
      ..categoryList = const [CatalogCategory.all]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: ''),
        drama('2', category: ''),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(catalog.categories.length, 1);
    expect(catalog.categories.single.local, isTrue);
    expect(catalog.categories.single.name, '未分類');
  });

  test(
    'tag search flag reaches the repository, plain search does not',
    () async {
      final repository = FakeRepository();
      final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
      await catalog.search('都市日常', tagSearch: true);
      await catalog.search('庆余年');
      expect(repository.catalogTagSearches, [true, false]);
    },
  );
  test('same-name categories with distinct ids are both kept', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory('movie_cn', '电影', kind: 'video'),
        CatalogCategory('movie_comic', '电影', kind: 'comic'),
        // 重複 id 先至丟棄：tab 以 id 為鍵，第二個入唔到。
        CatalogCategory('movie_cn', '电影（重复）', kind: 'video'),
      ];
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      [for (final category in catalog.categories) category.id],
      ['movie_cn', 'movie_comic'],
    );
    expect(catalog.categories[1].kind, 'comic');
  });
}

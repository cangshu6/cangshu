import 'core_bridge.dart';
import 'models.dart';
import 'ranking_models.dart';
import 'zh_script.dart';

String categoryName(String name) {
  final compact = name.trim().replaceAll(RegExp(r'\s+'), '');
  return switch (compact) {
    'AI成人短剧' || 'AI短剧' => zh('AI 短剧'),
    'AI成人漫剧' || 'AI漫剧' => zh('AI 漫剧'),
    'AI换脸' => zh('AI 换脸'),
    'AI魔改' => 'AI 魔改',
    'AI剧' => zh('AI 剧'),
    '' => zh('未分类'),
    _ => name.trim(),
  };
}

class SourceCatalog {
  SourceCatalog(this.repository, this.source);
  final AppRepository repository;
  SourceSite source;

  /// 註冊表重裝後刷新站源記錄（例如手動安裝的模組經商店更新，
  /// origin 由 local 變 store）：已建立的 feed closure 拎住呢個
  /// catalog，唔刷新就會一直用舊 origin 把關篩選，篩選列唔出，
  /// 要刪走重裝先好（2026-12-13 用戶重現）。
  void refreshSource(SourceSite fresh) {
    if (fresh.id == source.id) source = fresh;
  }

  List<CatalogCategory> _remote = const [];
  List<RankingBoard> _boards = const [];
  final _library = <String, Drama>{};

  /// 呢個站源而家嘅目錄世代：模組安裝／更新／卸載嗰陣會加一。
  int _epoch = -1;

  /// 商店索引 id 快取（全域共用，30 分鐘）：舊安裝冇來源記錄時
  /// 用嚟推斷模組係咪商店模組。攞唔到索引唔快取失敗，下次再試。
  static Set<String>? _storeIds;
  static DateTime? _storeIdsAt;

  /// 篩選功能只支援商店/內置模組：本機側載（local）模組的
  /// filters 申報一律忽略（唔顯示篩選列、唔傳篩選選擇）。
  /// 來源未記錄的舊安裝按商店索引推斷：id 喺索引先容許；
  /// 索引攞唔到就用舊快取，冇快取預設唔容許——本地模組
  /// 漏咗 origin 記錄唔可以漏出篩選（2026-12-16 小鸭看看）。
  /// 商店模組安裝時有 origin 記錄，離線照常；核心側同樣把關。
  Future<bool> _filtersAllowed() async {
    switch (source.origin) {
      case 'local':
        return false;
      case 'store' || 'builtin':
        return true;
    }
    final now = DateTime.now();
    final cachedAt = _storeIdsAt;
    if (_storeIds == null ||
        cachedAt == null ||
        now.difference(cachedAt) > const Duration(minutes: 30)) {
      try {
        _storeIds = {
          for (final entry in (await repository.moduleIndex()).entries)
            entry.id,
        };
        _storeIdsAt = now;
      } catch (_) {
        return _storeIds?.contains(source.id) ?? false;
      }
    }
    return _storeIds!.contains(source.id);
  }

  static const recommendGenre = 'find_drama';
  static const topicPrefix = 'tag:';

  bool get recommends => source.recommends;

  List<RankingBoard> get boards => _boards;

  List<CatalogCategory> get categories {
    // 遠端分類按 id 去重，唔按顯示名：同名唔同 id 係兩個真分類
    // （例如唔同 kind／唔同子站嘅「電影」），按名去重會靜默丟棄
    // 後面嗰個，佢嘅內容永遠入唔到。重複 id 先至丟棄（tab 以 id
    // 為鍵，第二個同 id 分類本身就入唔到）。顯示名集合只用嚟擋
    // 本地桶同遠端分類重名（本地桶係由項目分類名衍生，遠端已有
    // 同名分類就唔使再出一個）。
    final names = <String>{};
    final ids = <String>{};
    final remote = [
      for (final category in _remote)
        if (category.id.isNotEmpty && ids.add(category.id))
          CatalogCategory(
            category.id,
            categoryName(category.name),
            kind: category.kind,
          ),
    ];
    names.addAll(remote.map((category) => category.name));
    final topics = remote.any(
      (category) => category.id.startsWith(topicPrefix),
    );
    // Local buckets never carry the empty category: items without a
    // categoryName used to surface as a trailing 「未分类」 tab on
    // every module that declares real categories (2026-12-16).
    // Named buckets stay (cached-topic grouping), and a module that
    // declares no categories at all keeps 「未分类」 as its only
    // entry tab so it still opens.
    final named = topics
        ? const <String>[]
        : ({
            for (final drama in _library.values)
              if (drama.category.trim().isNotEmpty)
                categoryName(drama.category),
          }.where(names.add).toList()..sort());
    final local = named.isNotEmpty || remote.isNotEmpty
        ? named
        : [
            if (_library.values.any((drama) => drama.category.trim().isEmpty))
              categoryName(''),
          ];
    // No app-synthesized "全部" tab: only categories the module
    // declares (plus local buckets derived from cached items).
    // The empty category stays an internal request value only.
    return [
      ...remote,
      for (final name in local)
        CatalogCategory('local:$name', name, local: true),
    ];
  }

  Future<void> loadCategories({bool force = false}) async {
    try {
      remember((await repository.cached(source.id)).items);
    } catch (_) {}
    try {
      _boards = [
        for (final board in await repository.rankingBoards())
          if (board.source == source.id) board,
      ];
    } catch (_) {}
    _remote = await repository.categories(source.id, force: force);
  }

  Future<RankingPage> ranking(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) => repository.rankings(board, page: page, force: force);

  void remember(Iterable<Drama> items) {
    // 世代唔同即係手上嘅 _library 係舊版模組攞返嚟嘅：先清空，
    // 否則下面嘅 merge 會將舊集數／徽章合併入新目錄（見
    // catalogEpoch／bumpCatalogEpoch）。
    final epoch = repository.catalogEpoch(source.id);
    if (epoch != _epoch) {
      _library.clear();
      _epoch = epoch;
    }
    for (final drama in items) {
      if (drama.source != source.id) continue;
      _library[drama.id] = _library[drama.id]?.merge(drama) ?? drama;
    }
  }

  Future<CatalogPage> cached(CatalogCategory category) async => _within(
    category,
    await repository.cached(source.id, category: _request(category)),
  );

  Future<CatalogPage> fetch(
    CatalogCategory category, {
    int page = 1,
    String lane = '',
    bool force = false,
    Map<String, String> filters = const {},
  }) async {
    // 按需驗證（+210 第 9 項）：開模組目錄嗰陣先驗，24 小時內驗過
    // 就零延遲；過期先靜默驗，探到互動挑戰先即時彈驗證頁。
    await repository.ensureVerified(source.id);
    final result = await repository.catalog(
      source.id,
      category: _request(category),
      page: page,
      lane: lane,
      force: force,
      filters: await _filtersAllowed() ? filters : const {},
    );
    return _within(category, result);
  }

  Future<List<CatalogFilterGroup>> filters(CatalogCategory category) async {
    if (!await _filtersAllowed()) return const [];
    return repository.catalogFilters(source.id, category: _request(category));
  }

  /// Filter groups the source module declares for search. Search has no
  /// category, so this asks with the empty category (valid for the filters
  /// action); modules whose groups do not depend on the category — e.g.
  /// MissAV — return the same groups as on catalog tabs.
  Future<List<CatalogFilterGroup>> searchFilters() async {
    if (!await _filtersAllowed()) return const [];
    return repository.catalogFilters(source.id);
  }

  Future<CatalogPage> recommendations({
    bool more = false,
    bool force = false,
  }) => repository.recommendations(
    source.id,
    recommendGenre,
    more: more,
    force: force,
  );

  Future<CatalogPage> search(
    String query, {
    int page = 1,
    Map<String, String> filters = const {},
    bool tagSearch = false,
  }) async {
    // 按需驗證（+210 第 9 項）：同 fetch 一樣，開模組搜尋嗰陣先驗。
    await repository.ensureVerified(source.id);
    final result = await repository.catalog(
      source.id,
      query: query,
      page: page,
      filters: await _filtersAllowed() ? filters : const {},
      tagSearch: tagSearch,
    );
    // 搜尋冇分類上下文：逐件已有 kind 照用；冇嘅按 item 分類名
    // 對返分類申報 kind 蓋章，唔好漫畫／小說搜尋結果當影片開。
    if (_remote.isEmpty) {
      try {
        _remote = await repository.categories(source.id);
      } catch (_) {}
    }
    final kindByCategory = <String, String>{
      for (final category in _remote)
        if (category.kind.isNotEmpty) ...{
          category.id: category.kind,
          categoryName(category.name): category.kind,
        },
    };
    final items = [
      for (final drama in result.items)
        if (drama.kind.isEmpty &&
            (kindByCategory[drama.category] ??
                    kindByCategory[categoryName(drama.category)]) !=
                null)
          drama.copyWith(
            kind:
                kindByCategory[drama.category] ??
                kindByCategory[categoryName(drama.category)],
            comic:
                (kindByCategory[drama.category] ??
                            kindByCategory[categoryName(drama.category)]) ==
                        'comic' ||
                    (kindByCategory[drama.category] ??
                            kindByCategory[categoryName(drama.category)]) ==
                        'image'
                ? true
                : drama.comic,
            novel:
                (kindByCategory[drama.category] ??
                        kindByCategory[categoryName(drama.category)]) ==
                    'novel'
                ? true
                : drama.novel,
          )
        else
          drama,
    ];
    remember(items);
    return CatalogPage(
      items,
      hasMore: source.pagedSearch && result.hasMore,
      warning: result.warning,
      page: result.page,
      fresh: result.fresh,
    );
  }

  String _request(CatalogCategory category) =>
      category.local ? '' : category.id;

  CatalogPage _within(CatalogCategory category, CatalogPage page) {
    // 分類申報咗內容類型：呢個分類啲 item 全部蓋章，詳情頁按
    // 類型路由。逐件已有 kind 嘅唔覆蓋；冇申報照舊。
    if (category.kind.isNotEmpty && !category.local) {
      page = CatalogPage(
        [
          for (final drama in page.items)
            drama.kind.isEmpty
                ? drama.copyWith(
                    kind: category.kind,
                    comic: category.kind == 'comic' || category.kind == 'image'
                        ? true
                        : drama.comic,
                    novel: category.kind == 'novel' ? true : drama.novel,
                  )
                : drama,
        ],
        hasMore: page.hasMore,
        warning: page.warning,
        page: page.page,
        fresh: page.fresh,
      );
    }
    remember(page.items);
    if (!category.local) return page;
    return CatalogPage(
      [
        for (final drama in _library.values)
          if (categoryName(drama.category) == category.name) drama,
      ],
      hasMore: page.hasMore,
      warning: page.warning,
      page: page.page,
      fresh: page.fresh,
    );
  }
}

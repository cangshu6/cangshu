import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'drama_feed.dart';
import 'local_store.dart';
import 'module_errors.dart';
import 'models.dart';
import 'ranking_models.dart';
import 'source_catalog.dart';

/// Placeholder for "no tab selected yet" — before the module's
/// categories arrive, or when it returns none. It is never part of
/// [ExploreFeed.tabs] and never reaches the core; the page shows a
/// loading / empty state while it is active.
const noCategoryTab = CatalogCategory('app:none', '');

CatalogCategory rankingTab(RankingBoard board) =>
    CatalogCategory('app:rank:${board.id}', board.name);

class ExploreFeed extends ChangeNotifier {
  /// 冷啟動訊號：探索頁（上次模組）目錄分類第一次載入完成
  /// （成功或終局失敗）。啟動動畫等呢個訊號先淡出，唔好淨係
  /// 等模組註冊就露底閃紅果。只置 true 一次，唔重置。
  static final primaryCatalogReady = ValueNotifier<bool>(false);
  ExploreFeed(this.repository, this.store, {this.sourceScope, this.scopeKey}) {
    store.addListener(_storeChanged);
    repository.catalogUpdates.addListener(_metadataChanged);
    repository.sourcesRevision.addListener(_sourcesChanged);
    _open();
  }
  final AppRepository repository;
  final LocalStore store;

  /// 分頁專用站源範圍（例如 MacCMS 分頁）：非 null 時呢個 feed 只用
  /// [sourceScope] 入面嘅站源，選擇存喺 [LocalStore.scopedSource]
  /// （鍵 [scopeKey]），同探索頁嘅全域選擇互不干擾。
  final List<String>? sourceScope;
  final String? scopeKey;

  String get _sourceId {
    final scope = sourceScope;
    final key = scopeKey;
    if (scope != null && key != null) {
      return store.scopedSource(key, scope);
    }
    return store.source;
  }

  SourceCatalog? _catalog;
  CatalogCategory _tab = noCategoryTab;
  bool _categoriesLoaded = false;
  String _categoriesError = '';

  /// True while the current source is not (yet) in the registry —
  /// e.g. an encrypted module whose account key has not arrived
  /// on cold start. The page keeps showing the loading skeleton
  /// instead of the terminal 「不包含此站源」 state; the load is
  /// retried when the registry changes, and only after a grace
  /// timeout with no registry change does the error surface.
  bool _sourcePending = false;
  Timer? _pendingTimer;

  /// 分類暫時性錯誤（限流／網絡／Cloudflare）自動退避重試：
  /// 舊版失敗後停喺錯誤頁唔自愈，用戶要重開 App（MissAV 誤出
  /// 「需要登入」就係咁嚟）。上限 3 次，換源／手動刷新重置。
  Timer? _categoriesRetryTimer;
  int _categoriesRetryCount = 0;
  final _triedSources = <String>{};
  DramaFeed? _feed;
  final _feeds = <String, DramaFeed>{};
  final _rankings = <String, Map<String, int>>{};
  final _filterGroups = <String, List<CatalogFilterGroup>>{};
  final _filterPicks = <String, Map<String, String>>{};

  /// 每個 tab 篩選 groups 係邊個模組世代攞嘅：groups（包括空
  /// 結果）只喺同一世代內有效。模組更新（世代加一）後舊 groups
  /// 即刻失效、下次入 tab 重攞，唔好鎖死舊版篩選組（新版加／
  /// 刪／改組、或者 origin 變咗唔再支援篩選，都要跟到）。
  final _filterEpoch = <String, int>{};

  /// 在途篩選載入嘅 token（tab id → token）：舊載入完成嗰陣只
  /// 可以清走自己個 token，唔可以清走切源／清快取之後新載入
  /// 嘅標記，否則新載入會俾人當冇載入緊、重複發或者俾舊結果
  /// 頂替。
  final _filterLoading = <String, Object>{};

  /// 篩選快取世代：切源／origin 變／重建 catalog 嗰陣加一，
  /// 在途嘅舊載入完成時見到世代唔同就丟棄，唔好將舊源／舊
  /// origin 嘅 groups 裝返入新狀態。
  int _filterGeneration = 0;
  bool _disposed = false;

  SourceSite? get source => _catalog?.source;
  DramaFeed? get feed => _feed;
  CatalogCategory get tab => _tab;

  /// Whether the current source's category load has finished (with
  /// or without results). Lets the page tell "still loading" apart
  /// from "the module returned no categories".
  bool get categoriesLoaded => _categoriesLoaded;

  /// Why the current source's category load failed, if it did.
  /// Surfaced in the empty state instead of a generic message so
  /// the user can tell "not logged in" from "site down".
  String get categoriesError => _categoriesError;

  List<CatalogCategory> get tabs {
    final catalog = _catalog;
    if (catalog == null) return const [];
    // No app-synthesized "全部" or "推荐" tabs: ranking boards,
    // then the categories the module itself declares. (The
    // recommendations API still powers the separate immersive
    // 推荐 page; it just no longer gets a tab here.)
    return [
      for (final board in catalog.boards) rankingTab(board),
      ...catalog.categories,
    ];
  }

  /// The tab to land on when nothing (valid) is selected: the
  /// first real category, otherwise the first tab of any kind.
  CatalogCategory? _defaultTab(SourceCatalog catalog) {
    final categories = catalog.categories;
    if (categories.isNotEmpty) return categories.first;
    final tabs = this.tabs;
    return tabs.isEmpty ? null : tabs.first;
  }

  List<CatalogFilterGroup> filterGroupsIn(CatalogCategory tab) {
    final catalog = _catalog;
    if (catalog == null) return const [];
    // 世代唔同即係手上 groups 係舊版模組嘅：唔顯示，等重攞到
    // 新 groups 先出篩選列，唔好俾用戶揀舊版先有嘅選項。
    if (_filterEpoch[tab.id] != repository.catalogEpoch(catalog.source.id)) {
      return const [];
    }
    return _filterGroups[tab.id] ?? const [];
  }

  Map<String, String> filterPicksIn(CatalogCategory tab) =>
      _filterPicks[tab.id] ?? const {};

  bool filterable(CatalogCategory tab) {
    final catalog = _catalog;
    if (catalog == null || tab.local) {
      return false;
    }
    return !catalog.boards.any((board) => rankingTab(board).id == tab.id);
  }

  void setFilterPick(CatalogCategory tab, String groupId, String optionId) {
    final picks = {...?_filterPicks[tab.id]};
    if (optionId.isEmpty) {
      picks.remove(groupId);
    } else {
      picks[groupId] = optionId;
    }
    _filterPicks[tab.id] = picks;
    final feed = _feeds[tab.id];
    if (feed != null) unawaited(feed.reload(force: true));
    _notify();
  }

  Future<void> _loadFilters(SourceCatalog catalog, CatalogCategory tab) async {
    if (!filterable(tab)) return;
    // groups（包括空結果）只喺同一模組世代內快取：模組更新
    // （新版先有 filters 申報、改咗篩選組、origin 由 local 變
    // store 或者反過來）後一律重攞，唔鎖死舊 groups。
    final epoch = repository.catalogEpoch(catalog.source.id);
    if (_filterGroups.containsKey(tab.id) && _filterEpoch[tab.id] == epoch) {
      return;
    }
    if (_filterLoading.containsKey(tab.id)) return;
    final token = Object();
    final generation = _filterGeneration;
    _filterLoading[tab.id] = token;
    var groups = const <CatalogFilterGroup>[];
    try {
      groups = await catalog.filters(tab);
    } catch (_) {}
    if (identical(_filterLoading[tab.id], token)) {
      _filterLoading.remove(tab.id);
    }
    if (_disposed || catalog != _catalog || generation != _filterGeneration) {
      return;
    }
    // 分類喺載入途中消失咗（模組更新刪咗呢個 tab）：唔好將
    // groups 裝返入去殘留。分類未載入完（tabs 仲係空）嗰陣
    // 唔擋，reconcile 嗰陣會再清。
    if (_categoriesLoaded && !tabs.any((entry) => entry.id == tab.id)) {
      return;
    }
    if (repository.catalogEpoch(catalog.source.id) != epoch) {
      // 載入途中模組更新咗：呢份 groups 已經係舊世代，丟棄重攞。
      unawaited(_loadFilters(catalog, tab));
      return;
    }
    _filterGroups[tab.id] = groups;
    _filterEpoch[tab.id] = epoch;
    // 舊選擇入面唔再存在嘅組／選項要清走：留低會將新版冇嘅
    // 選項傳俾模組，結果唔知係篩選咗定冇。清走咗就重載 feed，
    // 等畫面同而家嘅選擇一致。
    final picks = _filterPicks[tab.id];
    if (picks != null && picks.isNotEmpty) {
      final valid = <String, Set<String>>{
        for (final group in groups)
          group.id: {for (final option in group.options) option.id},
      };
      final pruned = <String, String>{
        for (final entry in picks.entries)
          if (valid[entry.key]?.contains(entry.value) ?? false)
            entry.key: entry.value,
      };
      if (pruned.length != picks.length) {
        _filterPicks[tab.id] = pruned;
        final feed = _feeds[tab.id];
        if (feed != null) unawaited(feed.reload(force: true));
      }
    }
    _notify();
  }

  /// 清走全部篩選快取同選擇，並作廢在途載入（切源／origin 變／
  /// 重建 catalog 用）。
  void _clearFilters() {
    _filterGeneration++;
    _filterGroups.clear();
    _filterPicks.clear();
    _filterEpoch.clear();
    _filterLoading.clear();
  }

  int? rankOf(Drama drama) => rankIn(_tab, drama);
  WatchEntry? get resume => resumeIn(_tab);
  Drama? get featured => featuredIn(_tab);
  List<Drama> get items => itemsIn(_tab);

  DramaFeed feedOf(CatalogCategory tab) => _feeds[tab.id] ?? _create(tab);

  int? rankIn(CatalogCategory tab, Drama drama) => _rankings[tab.id]?[drama.id];

  /// The resume 「继续观看」 hero pick: the most recent history
  /// entry for this source. Anchored to the first tab; when the
  /// heroMode setting is 'resume' it also anchors to the first
  /// real category tab (the landing tab), where it takes
  /// precedence over the featured hero (see [featuredIn]). With
  /// no history entry it returns null and the featured hero shows
  /// instead, so 'resume' mode never leaves the top empty.
  WatchEntry? resumeIn(CatalogCategory tab) {
    final source = this.source;
    final tabs = this.tabs;
    if (!store.heroResume || source == null || tabs.isEmpty) {
      return null;
    }
    final firstCategory = _catalog?.categories.firstOrNull;
    final anchored =
        tab.id == tabs.first.id ||
        (store.heroMode == 'resume' &&
            firstCategory != null &&
            tab.id == firstCategory.id);
    if (!anchored) return null;
    return store.history
        .where((entry) => entry.drama.source == source.id)
        .firstOrNull;
  }

  /// The hero 「今日推荐」 pick: the first item of the first real
  /// category tab (previously the recommendations tab). Gated by
  /// the same heroFeatured setting, and yields to the resume hero.
  Drama? featuredIn(CatalogCategory tab) {
    final firstCategory = _catalog?.categories.firstOrNull;
    return store.heroFeatured &&
            firstCategory != null &&
            tab.id == firstCategory.id &&
            resumeIn(tab) == null
        ? _feeds[tab.id]?.items.firstOrNull
        : null;
  }

  List<Drama> itemsIn(CatalogCategory tab) {
    final items = _feeds[tab.id]?.items ?? const <Drama>[];
    return featuredIn(tab) == null ? items : items.skip(1).toList();
  }

  void select(String id) {
    if (id == _tab.id) {
      // 撳返當前 tab：模組更新過就補攞篩選，唔好等切走再切返。
      final catalog = _catalog;
      if (catalog != null) unawaited(_loadFilters(catalog, _tab));
      return;
    }
    final tab = tabs.where((tab) => tab.id == id).firstOrNull;
    if (tab != null) _select(tab);
  }

  void ensureCategories() {
    _categoriesRetryCount = 0;
    _categoriesRetryTimer?.cancel();
    final catalog = _catalog;
    if (catalog != null) {
      unawaited(_loadCategories(catalog, force: true));
    }
  }

  Future<void> refresh() async {
    _categoriesRetryCount = 0;
    _categoriesRetryTimer?.cancel();
    final catalog = _catalog;
    if (catalog == null) return;
    if (catalog.categories.isEmpty) {
      unawaited(_loadCategories(catalog, force: true));
    }
    unawaited(_loadFilters(catalog, _tab));
    await _feed?.reload(force: true);
  }

  void _open() {
    final id = _sourceId;
    if (id == _catalog?.source.id) return;
    // Scoped feeds (MacCMS tab) share the global catalog lane with
    // the explore tab: cancelling here would kill the other tab's
    // in-flight loads. Their own stale reads are already dropped by
    // the catalog-identity guards, so only the primary feed cancels.
    if (sourceScope == null) {
      // 只取消自己舊站源的讀取：全域取消會誤殺其他 tab 已預載
      // 的列表（日本AV首次入 tab「context canceled」就係咁嚟）。
      final oldSource = _catalog?.source.id ?? '';
      if (oldSource.isNotEmpty) {
        unawaited(repository.cancelCatalog(source: oldSource));
        unawaited(repository.cancelRecommendations(source: oldSource));
      }
    }
    _categoriesRetryCount = 0;
    _categoriesRetryTimer?.cancel();
    _dropFeeds();
    if (id.isEmpty) {
      _catalog = null;
      return;
    }
    final catalog = _catalog = SourceCatalog(repository, SourceSite.byId(id));
    _sourcePending = false;
    _pendingTimer?.cancel();
    _categoriesLoaded = false;
    _categoriesError = '';
    // Categories are not known yet: hold the placeholder until
    // the load finishes and _reconcileTabs picks the first real
    // category (or a ranking board, if that is all there is).
    final initial = _defaultTab(catalog);
    if (initial != null) {
      _select(initial);
    } else {
      _tab = noCategoryTab;
      _feed = null;
    }
    unawaited(_loadCategories(catalog));
  }

  Future<void> _loadCategories(
    SourceCatalog catalog, {
    bool force = false,
  }) async {
    var error = '';
    try {
      await catalog.loadCategories(force: force);
    } catch (e) {
      error = e.toString();
    }
    if (_disposed || catalog != _catalog) return;
    if (error.isNotEmpty && !SourceSite.isAvailable(catalog.source.id)) {
      // The source is not in the registry yet (cold start: module
      // key / registry still arriving). This is not a terminal
      // failure — stay in the loading state and retry when the
      // registry changes (see _sourcesChanged). If the registry
      // never gains the source, surface the error after a grace
      // period so a genuinely removed source still ends on the
      // empty state with 刷新.
      _sourcePending = true;
      _categoriesLoaded = false;
      _categoriesError = '';
      _pendingTimer?.cancel();
      _pendingTimer = Timer(const Duration(seconds: 12), () {
        if (_disposed || catalog != _catalog || !_sourcePending) return;
        _sourcePending = false;
        _categoriesError = error;
        _categoriesLoaded = true;
        _notify();
        _fallbackIfEmpty(catalog);
      });
      _notify();
      return;
    }
    _sourcePending = false;
    _pendingTimer?.cancel();
    _categoriesError = error;
    _categoriesLoaded = true;
    if (error.isEmpty) {
      _categoriesRetryCount = 0;
      _categoriesRetryTimer?.cancel();
    } else if (catalog.categories.isEmpty &&
        isTransientModuleError(error) &&
        _categoriesRetryCount < 3) {
      // 退避重試：5s／15s／45s，唔使用戶重開 App。
      const delays = [5, 15, 45];
      final delay = delays[_categoriesRetryCount++];
      _categoriesRetryTimer?.cancel();
      _categoriesRetryTimer = Timer(Duration(seconds: delay), () {
        if (_disposed || catalog != _catalog) return;
        unawaited(_loadCategories(catalog, force: true));
      });
    }
    if (sourceScope == null) primaryCatalogReady.value = true;
    _reconcileTabs(catalog);
    _prefetch();
    _notify();
    _fallbackIfEmpty(catalog);
  }

  /// The core (re)installed the source registry. If the current
  /// source was pending (not registered at cold start) and is now
  /// available, rebuild its catalog with the real site record and
  /// retry the category load — no manual 刷新 needed. Also retry
  /// when the source record itself changed (e.g. it became
  /// available after setModuleKey registered encrypted modules).
  void _sourcesChanged() {
    if (_disposed) return;
    final catalog = _catalog;
    if (catalog == null) return;
    final fresh = SourceSite.byId(catalog.source.id);
    // 註冊表重裝完成（例如 setModuleKey 全量重載完）：之前因核心
    // 側註冊空窗撞「不包含此站源」而停喺錯誤狀態嘅 feed 而家重試，
    // 唔使用戶手動撳重試。Dart 側站源一直可用、分類又載入成功時
    // _sourcePending/becameAvailable 都唔會觸發，呢度係唯一補救位
    // （2026-12-04 更新後首次開 KKYS 分類頁實證）。
    if (fresh.available) _retrySourceMissingFeeds();
    final becameAvailable = fresh.available && !catalog.source.available;
    // 安裝來源變咗（手動安裝後經商店更新 local→store，或反過來）：
    // catalog 手上嘅站源記錄係舊快照，唔刷新篩選把關會一直用舊
    // origin，篩選列唔出，要刪走重裝先好。刷新記錄、清篩選快取
    // 同選擇，逐 tab 重攞篩選，當前 feed 重載。
    if (fresh.available &&
        !_sourcePending &&
        !becameAvailable &&
        fresh.origin != catalog.source.origin) {
      catalog.refreshSource(fresh);
      _clearFilters();
      for (final tab in tabs) {
        unawaited(_loadFilters(catalog, tab));
      }
      final feed = _feed;
      if (feed != null) unawaited(feed.reload(force: true));
      _notify();
      return;
    }
    if (!_sourcePending && !becameAvailable) return;
    if (!fresh.available) return;
    _sourcePending = false;
    _pendingTimer?.cancel();
    _clearFilters();
    final rebuilt = _catalog = SourceCatalog(repository, fresh);
    _categoriesLoaded = false;
    _categoriesError = '';
    _notify();
    unawaited(_loadCategories(rebuilt, force: true));
  }

  /// 重試因「當前版本不包含此站源」停喺錯誤狀態嘅 feed（核心側
  /// 註冊空窗嘅產物，註冊表重裝完成後即自愈）。真正已卸載嘅站源
  /// 唔會行到呢度：呼叫方已確認站源而家可用。
  void _retrySourceMissingFeeds() {
    // toList 快照：reload 會同步 notify → _prefetch 可能 _create
    // 新 feed 入 _feeds，唔快照會撞 ConcurrentModificationError。
    for (final feed in _feeds.values.toList()) {
      if (!feed.loading && feed.error.contains('不包含此站源')) {
        unawaited(feed.reload());
      }
    }
  }

  /// When the current source yields no tabs at all (load failed,
  /// or the module returned no categories — e.g. Emby before
  /// login), stay on THIS source and let the page show its empty
  /// state (error + 刷新 + source switcher). Never silently jump
  /// to another module: the user tapped this one deliberately
  /// (2026-12-04, Emby tap jumping elsewhere). Kept as a hook so
  /// the call sites stay unchanged.
  void _fallbackIfEmpty(SourceCatalog catalog) {
    if (_disposed || catalog != _catalog) return;
    if (tabs.isNotEmpty) {
      _triedSources.clear();
    }
  }

  void _reconcileTabs(SourceCatalog catalog) {
    final valid = {for (final tab in tabs) tab.id};
    // 連冇建立過 feed 嘅 tab 都要清：淨清 _feeds 入面嘅 id，
    // 已消失分類嘅 groups／選擇會殘留，分類之後返嚟就用返
    // 舊嗰份。
    final known = <String>{
      ..._feeds.keys,
      ..._filterGroups.keys,
      ..._filterPicks.keys,
      ..._filterEpoch.keys,
    };
    for (final id in known) {
      if (valid.contains(id)) continue;
      _feeds.remove(id)?.dispose();
      _rankings.remove(id);
      _filterGroups.remove(id);
      _filterPicks.remove(id);
      _filterEpoch.remove(id);
      _filterLoading.remove(id);
    }
    if (!valid.contains(_tab.id)) {
      final fallback = _defaultTab(catalog);
      if (fallback != null) {
        _select(fallback);
      } else {
        _tab = noCategoryTab;
        _feed = null;
      }
    } else {
      // 分類重載完（模組更新／重建 catalog）：當前 tab 嘅篩選
      // 可能已經失效或者俾清走咗，補攞一次（世代未變嗰陣
      // _loadFilters 自己會跳過，唔會重複發請求）。
      unawaited(_loadFilters(catalog, _tab));
    }
  }

  void _select(CatalogCategory tab) {
    _tab = tab;
    final kept = _feeds[tab.id];
    final feed = _feed = kept ?? _create(tab);
    // 已建立的 tab 之前攞唔到篩選（空結果）：模組更新過就重試。
    final catalog = _catalog;
    if (kept != null && catalog != null) {
      unawaited(_loadFilters(catalog, tab));
    }
    if (feed.items.isEmpty && !feed.loading) unawaited(feed.reload());
    _prefetch();
    _notify();
  }

  DramaFeed _create(CatalogCategory tab) {
    final catalog = _catalog!;
    if (tab.id == noCategoryTab.id) {
      // Placeholder only: never ask the core for a category the
      // module did not declare.
      return _feeds[tab.id] = DramaFeed(
        load: (page, force) async => CatalogPage(const [], hasMore: false),
      );
    }
    final board = catalog.boards
        .where((board) => rankingTab(board).id == tab.id)
        .firstOrNull;
    final ranks = _rankings[tab.id] = <String, int>{};
    final feed = _feeds[tab.id] = board != null
        ? DramaFeed(
            load: (page, force) =>
                _saved(_ranking(catalog, board, ranks, page, force)),
          )
        : DramaFeed(
            cached: () => _cachedFor(tab),
            load: (page, force) => _saved(
              catalog.fetch(
                tab,
                page: page,
                lane: _lane(tab),
                force: force,
                filters: _filterPicks[tab.id] ?? const {},
              ),
            ),
          );
    if (board == null) {
      unawaited(_loadFilters(catalog, tab));
    }
    unawaited(feed.reload());
    feed.addListener(_feedChanged);
    return feed;
  }

  Future<CatalogPage> _cachedFor(CatalogCategory tab) {
    final picks = _filterPicks[tab.id];
    if (picks != null && picks.isNotEmpty) {
      // Never paint the unfiltered cache under an active filter selection.
      return Future.value(CatalogPage(const [], hasMore: false));
    }
    return _catalog!.cached(tab);
  }

  String _lane(CatalogCategory tab) {
    if (tab.id == _tab.id) return '';
    final tabs = this.tabs;
    final index = tabs.indexWhere((item) => item.id == tab.id);
    final current = tabs.indexWhere((item) => item.id == _tab.id);
    return index < current ? 'behind' : 'ahead';
  }

  void _feedChanged() {
    _prefetch();
    _notify();
  }

  void _prefetch() {
    final feed = _feed;
    if (feed == null ||
        feed.loading ||
        feed.loadingMore ||
        feed.items.isEmpty ||
        feed.error.isNotEmpty) {
      return;
    }
    final tabs = this.tabs;
    final index = tabs.indexWhere((tab) => tab.id == _tab.id);
    if (index < 0) return;
    for (final neighbor in [index - 1, index + 1]) {
      if (neighbor < 0 || neighbor >= tabs.length) continue;
      final tab = tabs[neighbor];
      if (_feeds.containsKey(tab.id)) continue;
      _create(tab);
    }
  }

  Future<CatalogPage> _ranking(
    SourceCatalog catalog,
    RankingBoard board,
    Map<String, int> ranks,
    int page,
    bool force,
  ) async {
    final result = await catalog.ranking(board, page: page, force: force);
    for (final item in result.items) {
      ranks[item.drama.id] = item.rank;
    }
    return CatalogPage(
      [for (final item in result.items) item.drama],
      hasMore: result.hasMore,
      warning: result.warning,
      page: result.page,
    );
  }

  Future<CatalogPage> _saved(Future<CatalogPage> request) async {
    final page = await request;
    unawaited(store.refreshDramas(page.items).catchError((Object _) {}));
    return page;
  }

  void _storeChanged() {
    _open();
    _notify();
  }

  void _metadataChanged() {
    final drama = repository.catalogUpdates.latest;
    if (drama == null || drama.source != source?.id) return;
    _catalog?.remember([drama]);
    for (final feed in _feeds.values) {
      feed.update(drama);
    }
    unawaited(store.refreshDrama(drama).catchError((Object _) {}));
  }

  void _dropFeeds() {
    for (final feed in _feeds.values) {
      feed.dispose();
    }
    _feeds.clear();
    _rankings.clear();
    _clearFilters();
    _feed = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _pendingTimer?.cancel();
    _categoriesRetryTimer?.cancel();
    store.removeListener(_storeChanged);
    repository.catalogUpdates.removeListener(_metadataChanged);
    repository.sourcesRevision.removeListener(_sourcesChanged);
    _dropFeeds();
    if (sourceScope == null) {
      final ownSource = _catalog?.source.id ?? '';
      if (ownSource.isNotEmpty) {
        unawaited(repository.cancelCatalog(source: ownSource));
        unawaited(repository.cancelRecommendations(source: ownSource));
      }
    }
    super.dispose();
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core_bridge.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_catalog.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../explore/folder_page.dart';
import '../shell/app_shell.dart';
import '../shortvideo/short_video_feed_page.dart';
import '../theme/motion.dart';
import '../widgets/catalog_display_toggle.dart';
import '../widgets/cover_aspect_toggle.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_open.dart';
import '../widgets/filter_bar.dart';
import '../widgets/follow_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/search_field.dart';
import '../widgets/self_heal.dart';
import '../widgets/status_view.dart';

/// 搜尋選擇器可勾選站源：綠色模式唔出 adult 源、tabOnly 源唔出、
/// 家族（MacCMS／模組）跟開頁源鎖死。開頁源本身永遠保留喺清單
/// （就算俾上面規則過濾走）：scoped 搜尋預選開頁源，清單冇佢
/// _pickedOrdered 就變空、搜尋冇源可用。
List<SourceSite> searchPickerSources({
  required List<SourceSite> sources,
  required SourceSite current,
  required bool showAdultContent,
}) {
  final listed = [
    for (final site in sources)
      if ((showAdultContent || !site.adult) &&
          !site.tabOnly &&
          site.macCms == current.macCms)
        site,
  ];
  return [if (!listed.any((site) => site.id == current.id)) current, ...listed];
}

/// 單源搜尋篩選 groups 嘅載入狀態：按 catalog 身份＋模組世代
/// 管理，唔好切源 race。
///
/// 舊做法係一個全域 `_filterLoading` bool：源 A 載入緊嗰陣切去
/// 源 B，B 嘅載入俾 bool 擋走；A 完成後結果因 catalog 唔同被
/// 丟棄，但冇人再幫 B 載入，B 嘅篩選列就咁消失到下次提交。
/// 呢度載入標記綁住 catalog＋epoch：切源後新源照樣可以載入，
/// 舊源結果完成嗰陣唔會裝入新源、亦唔會清走新源嘅載入標記。
/// 模組更新（epoch 加一）後舊 groups 失效，下次提交重攞。
class SearchFilterState {
  List<CatalogFilterGroup>? _groups;
  int? _epoch;
  Object? _loadingToken;
  Object? _loadingKey;

  List<CatalogFilterGroup>? get groups => _groups;

  /// 切源嗰陣清走 groups。唔清載入標記：在途載入完成時會因
  /// catalog 身份唔同被丟棄，標記由佢自己清。
  void reset() {
    _groups = null;
    _epoch = null;
  }

  /// 世代變咗就即刻收起舊 groups（唔好載入期間仲俾用戶揀舊
  /// 版選項）。回 true 表示清走咗嘢、呼叫方要 setState。
  bool invalidateIfEpochChanged(int epoch) {
    if (_groups == null || _epoch == epoch) return false;
    reset();
    return true;
  }

  /// 載入 [catalog] 喺 [epoch] 嘅 groups。回 true 表示裝入咗
  /// 新 groups（呼叫方 setState）；false 表示已有同世代 groups、
  /// 同一載入進行中、或者完成時已經切咗源／世代變咗而丟棄。
  Future<bool> load({
    required Object catalog,
    required int epoch,
    required bool Function() isCurrent,
    required Future<List<CatalogFilterGroup>> Function() fetch,
  }) async {
    if (_groups != null && _epoch == epoch) return false;
    final key = (catalog, epoch);
    if (_loadingKey == key) return false;
    final token = Object();
    _loadingToken = token;
    _loadingKey = key;
    List<CatalogFilterGroup> groups;
    try {
      groups = await fetch();
    } catch (_) {
      // No groups: the bar simply stays hidden, like on catalog tabs
      // for modules without a filters export.
      groups = const [];
    }
    if (identical(_loadingToken, token)) {
      _loadingToken = null;
      _loadingKey = null;
    }
    if (!isCurrent()) return false;
    _groups = groups;
    _epoch = epoch;
    return true;
  }
}

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.store,
    required this.source,
    this.query = '',
    this.scoped = false,
    this.tagSearch = false,
  });
  final LocalStore store;
  final SourceSite source;
  final String query;

  /// 模組範圍搜尋（模組內搜尋框、詳情標籤、收藏標籤等入口）：
  /// 開頁只勾選 [source] 一個站源，唔跟全域持久化選擇；
  /// 會話內改勾選亦唔寫返全域設定，離開即棄。
  final bool scoped;

  /// 標籤入口搜尋（詳情標籤、收藏標籤）：查詢詞係標籤名，要嘅係
  /// 包含該標籤嘅結果，唔套關鍵字過濾。用戶自己打字再搜就變返
  /// 普通搜尋，照舊過濾。
  final bool tagSearch;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late final _controller = TextEditingController(text: widget.query);
  final _focus = FocusNode();
  late AppRepository _repository;
  late SourceSite _source;
  late SourceCatalog _catalog;
  // 搜尋頁勾選嘅站源 id：搜尋只行勾選咗嘅站源。恰好勾一個時
  // 行單源模式（有篩選/聯想/收藏標籤），多過一個行跨源流式
  // 搜尋。全域入口嘅選擇會持久化喺設定（searchSources）；
  // 模組範圍入口（scoped）只預選該模組，唔讀唔寫全域選擇。
  Set<String> _picked = {};
  bool _pickerOpen = false;
  DramaFeed? _results;
  // 全部源搜索的流式状态：核心那边每返回一个站源就更新一次快照，
  // 页面按会话号轮询，边到边加，不等最慢的站源。
  SearchProgress? _cross;
  String _crossError = '';
  String _searchId = '';
  Timer? _poll;
  int _generation = 0;
  int _pollFailures = 0;
  String _submitted = '';
  bool _tagSearch = false;
  List<String> _suggestions = const [];
  Timer? _debounce;
  int _suggestion = 0;
  final _shownSuggestions = <Object>{};
  // Search filter groups are per source, not per query: loaded once for
  // the source (per module epoch), while picks reset on every new
  // submission. Loading state lives in SearchFilterState so a source
  // switch mid-flight cannot strand the new source without groups.
  final _filters = SearchFilterState();
  Map<String, String> _filterPicks = {};
  bool _ready = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    widget.store.addListener(_storeChanged);
    _repository = AppScope.of(context).repository;
    _source = widget.source;
    _catalog = SourceCatalog(_repository, _source);
    _picked = widget.scoped
        ? {widget.source.id}
        : _source.macCms
        ? {
            // MacCMS 家族嘅非範圍入口（MacCMS 詳情「換其他站源」）：
            // 唔讀全域持久化選擇（嗰份係模組源 id），預設勾晒
            // 全部 MacCMS 源，等同喺影視庫入面搵同一部片。
            for (final site in _pickerSources) site.id,
          }
        : {
            // 持久化選擇入面唔再喺可勾選清單嘅 id（例如舊版存落
            // 嘅 MacCMS 源）直接丟棄，唔好令勾選數同清單對唔上。
            for (final id
                in widget.store.searchSources ??
                    [for (final site in _pickerSources) site.id])
              if (_pickerSources.any((site) => site.id == id)) id,
          };
    if (_picked.length == 1) _adoptSingle(_picked.single);
    if (widget.query.trim().isNotEmpty) {
      _submit(widget.query, tagSearch: widget.tagSearch);
    }
  }

  void _storeChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.store.removeListener(_storeChanged);
    _debounce?.cancel();
    _suggestion++;
    _generation++;
    _poll?.cancel();
    final search = _searchId;
    if (search.isNotEmpty) unawaited(_repository.searchCancel(search));
    unawaited(_repository.cancelSuggestions());
    _results?.dispose();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _forget(String query) {
    unawaited(HapticFeedback.selectionClick());
    unawaited(widget.store.forgetSearch(query).catchError((Object _) {}));
  }

  Future<void> _toggleFavoriteTag(String sourceId, String tag) async {
    final query = tag.trim();
    if (query.isEmpty) return;
    unawaited(HapticFeedback.selectionClick());
    try {
      final added = await widget.store.toggleFavoriteTag(sourceId, query);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            persist: false,
            content: Text(zh(added ? '已收藏标签「$query」' : '已取消收藏标签「$query」')),
          ),
        );
    } catch (failure) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(zh('$failure'))));
    }
  }

  Widget _favoriteTagAction() => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final saved = widget.store.isFavoriteTag(_source.id, _submitted);
      return FocusRing(
        radius: 20,
        child: IconButton(
          tooltip: zh(saved ? '取消收藏标签' : '收藏标签'),
          onPressed: () => _toggleFavoriteTag(_source.id, _submitted),
          icon: Icon(
            saved ? Icons.star_rounded : Icons.star_border_rounded,
            color: saved ? Theme.of(context).colorScheme.primary : null,
          ),
        ),
      );
    },
  );

  void _submit(String text, {bool tagSearch = false}) {
    final query = text.trim();
    if (query.isEmpty) return;
    _tagSearch = tagSearch;
    _controller.text = query;
    _focus.unfocus();
    _debounce?.cancel();
    _suggestion++;
    unawaited(widget.store.rememberSearch(query).catchError((Object _) {}));
    _filterPicks = {};
    if (!_single) {
      _startCross(query, tagSearch: tagSearch);
      return;
    }
    _resetCross();
    _results?.dispose();
    final results = _results = DramaFeed(
      load: (page, _) => _catalog.search(
        query,
        page: page,
        filters: _filterPicks,
        tagSearch: tagSearch,
      ),
    )..addListener(() => setState(() {}));
    unawaited(results.reload());
    unawaited(_loadSearchFilters());
    setState(() {
      _submitted = query;
      _suggestions = const [];
    });
  }

  // ---- 全部源：启动 + 轮询增量结果 ----

  void _startCross(String query, {bool tagSearch = false}) {
    _results?.dispose();
    _results = null;
    final generation = ++_generation;
    _stopPolling(cancelRemote: true);
    // 参与搜索的站源就是勾选咗嘅站源，直接把名单交给核心，
    // 不再搜完才丢。
    final sources = _pickedOrdered;
    setState(() {
      _submitted = query;
      _suggestions = const [];
      _crossError = '';
      _pollFailures = 0;
      _cross = SearchProgress(
        query: query,
        pending: sources,
        total: sources.length,
      );
    });
    if (sources.isEmpty) {
      setState(() => _crossError = zh('未勾选任何站源，请先展开「站源」勾选'));
      return;
    }
    unawaited(() async {
      try {
        final result = await _repository.searchStart(
          sources,
          query,
          tagSearch: tagSearch,
        );
        if (!mounted || generation != _generation) {
          unawaited(_repository.searchCancel(result.id));
          return;
        }
        _searchId = result.id;
        setState(() => _cross = result);
        _schedulePoll(generation);
      } catch (error) {
        if (!mounted || generation != _generation) return;
        setState(() => _crossError = error.toString());
      }
    }());
  }

  /// 轮询间隔压到 250ms 左右：站源一回来就能刷到屏幕上，
  /// 又不至于把原生核心的请求通道打满。
  void _schedulePoll(int generation) {
    _poll?.cancel();
    _poll = Timer(const Duration(milliseconds: 250), () async {
      if (!mounted || generation != _generation) return;
      final search = _searchId;
      if (search.isEmpty) return;
      try {
        final result = await _repository.searchPoll(search);
        if (!mounted || generation != _generation) return;
        _pollFailures = 0;
        setState(() => _cross = result);
        if (!result.finished) _schedulePoll(generation);
      } catch (error) {
        if (!mounted || generation != _generation) return;
        if (++_pollFailures >= 4) {
          setState(() => _crossError = error.toString());
          return;
        }
        _schedulePoll(generation);
      }
    });
  }

  void _stopPolling({bool cancelRemote = false}) {
    _poll?.cancel();
    _poll = null;
    final search = _searchId;
    _searchId = '';
    if (cancelRemote && search.isNotEmpty) {
      unawaited(_repository.searchCancel(search));
    }
  }

  void _resetCross() {
    _generation++;
    _stopPolling(cancelRemote: true);
    _pollFailures = 0;
    _crossError = '';
    if (_cross != null) setState(() => _cross = null);
  }

  /// 可勾選嘅站源清單：本機已開啟站源，加埋開頁嗰個源（可能
  /// 已被停用唔喺清單入面，保留俾選擇器有得揀）。
  /// 家族跟開頁源鎖死：開頁源係 MacCMS 通用源（影視庫入口、
  /// MacCMS 詳情嘅標籤／換其他站源）就只列 MacCMS 源；開頁源
  /// 係模組源（發現／全域搜尋）就只列模組源，兩邊唔互通。
  List<SourceSite> get _pickerSources => searchPickerSources(
    sources: widget.store.sources,
    current: _source,
    showAdultContent: widget.store.showAdultContent,
  );

  /// 勾選咗嘅站源 id，按站源清單次序排（唔存在嘅 id 略過）。
  List<String> get _pickedOrdered => [
    for (final site in _pickerSources)
      if (_picked.contains(site.id)) site.id,
  ];

  bool get _single => _pickedOrdered.length == 1;

  /// 站源分組（同模組頁一致）：小說優先，其次圖片，其次漫畫，
  /// 其次短劇，其次限制級，其餘正常影視。回傳 0/1/2/3/4/5 對應
  /// [_groupTitles] 次序。
  static int _groupOf(SourceSite site) => site.novel
      ? 4
      : site.image
      ? 3
      : site.comic
      ? 2
      : site.shortDrama
      ? 5
      : site.adult
      ? 1
      : 0;

  static const _groupTitles = ['正常影视', '限制级', '漫画', '图片', '小说', '短剧'];

  void _adoptSingle(String id) {
    final site = _pickerSources.firstWhere(
      (site) => site.id == id,
      orElse: () => _source,
    );
    if (site.id == _source.id) return;
    _source = site;
    _catalog = SourceCatalog(_repository, site);
    _filters.reset();
    _filterPicks = {};
  }

  /// 套用新勾選：持久化、單源時切換目錄、已提交搜尋詞就重跑，
  /// 避免畫面顯示舊選擇嘅結果。
  void _applyPicked(Set<String> next) {
    _picked = next;
    // 模組範圍會話同 MacCMS 家族會話唔寫全域站源選擇，離開即棄：
    // 全域選擇只存模組源，MacCMS id 寫入去會令下次全域搜尋
    // 過濾後變空勾選。
    if (!widget.scoped && !_source.macCms) {
      unawaited(
        widget.store.setSearchSources(_pickedOrdered).catchError((Object _) {}),
      );
    }
    if (_pickedOrdered.length == 1) _adoptSingle(_pickedOrdered.single);
    if (_submitted.isNotEmpty) {
      _submit(_submitted, tagSearch: _tagSearch);
    } else {
      setState(() {});
    }
  }

  void _toggleSource(String id) {
    final next = {..._picked};
    if (!next.remove(id)) next.add(id);
    _applyPicked(next);
  }

  void _toggleGroup(int group) {
    final ids = [
      for (final site in _pickerSources)
        if (_groupOf(site) == group) site.id,
    ];
    final next = {..._picked};
    if (ids.every(next.contains)) {
      next.removeAll(ids);
    } else {
      next.addAll(ids);
    }
    _applyPicked(next);
  }

  Future<void> _loadSearchFilters() async {
    final catalog = _catalog;
    final epoch = _repository.catalogEpoch(catalog.source.id);
    if (_filters.invalidateIfEpochChanged(epoch) && mounted) {
      setState(() {});
    }
    final installed = await _filters.load(
      catalog: catalog,
      epoch: epoch,
      isCurrent: () =>
          mounted &&
          identical(catalog, _catalog) &&
          _repository.catalogEpoch(catalog.source.id) == epoch,
      fetch: catalog.searchFilters,
    );
    if (!mounted) return;
    if (installed) {
      setState(() {});
    } else if (_single &&
        _submitted.isNotEmpty &&
        (!identical(catalog, _catalog) ||
            _repository.catalogEpoch(catalog.source.id) != epoch)) {
      // 載入途中切咗源或者模組更新咗：舊結果已丟棄，幫而家
      // 嘅源／世代補載入，唔好等用戶再提交一次先有篩選列。
      unawaited(_loadSearchFilters());
    }
  }
  void _setFilterPick(String groupId, String optionId) {
    final picks = {..._filterPicks};
    if (optionId.isEmpty) {
      picks.remove(groupId);
    } else {
      picks[groupId] = optionId;
    }
    _filterPicks = picks;
    final results = _results;
    if (results != null) unawaited(results.reload(force: true));
    setState(() {});
  }

  /// 「合併季數」開關行：開（預設）同系列多季／多版本合併
  /// 成一張卡，關就逐條獨立顯示。選擇存 LocalStore，即時
  /// 生效（已攞到嘅結果重新分組，唔重新搜尋）。成行係單一
  /// focus／撳掣目標，Switch 只做顯示，電視遙控同觸控都係
  /// 一撳切換，唔會出現兩個 focus 停留點。
  Widget _mergeSeasonsToggle(BuildContext context, double inset) {
    final theme = Theme.of(context);
    final value = widget.store.searchMergeSeasons;
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 4, inset, 0),
      child: FocusRing(
        radius: 8,
        child: InkWell(
          onTap: () => unawaited(
            widget.store
                .setSearchMergeSeasons(!value)
                .catchError((Object _) {}),
          ),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              children: [
                Icon(
                  Icons.layers_rounded,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  zh('合并季数'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                IgnorePointer(
                  child: Switch(value: value, onChanged: (_) {}),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget? _filterBar(double inset) {
    final groups = _filters.groups;
    if (groups == null || groups.isEmpty) return null;
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
      child: FilterBar(
        groups: groups,
        picks: _filterPicks,
        onPick: _setFilterPick,
      ),
    );
  }

  void _changed(String text) {
    _debounce?.cancel();
    // 打新字：除咗 cancel debounce，仲取消上一輪在途嘅 suggestions
    // 讀取（_read scope 'suggestions'），免得舊請求返嚟嘥資源。
    // 新一輪 suggestions 由下面嘅 debounce Timer 觸發。
    unawaited(_repository.cancelSuggestions());
    final query = text.trim();
    final generation = ++_suggestion;
    // Suggestions are per source; cross-source mode has none.
    if (!_single || !_source.searchSuggestions || query.isEmpty) {
      setState(() => _suggestions = const []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      try {
        final items = await _repository.suggestions(_source.id, query);
        if (mounted && generation == _suggestion) {
          setState(() => _suggestions = items);
        }
      } catch (_) {}
    });
  }

  void _open(Drama drama) {
    // 搜尋結果嘅文件夾：有分類先入文件夾目錄頁；冇分類就照舊
    // 開文件夾詳情頁（模組詳情頁列出入面檔案做集數）。
    if (drama.folder &&
        drama.category.isNotEmpty &&
        openFolderIfMarked(
          context,
          widget.store,
          SourceSite.byId(drama.source),
          CatalogCategory(drama.category, drama.category),
          drama,
        )) {
      return;
    }
    if (openDramaSearchIfMarked(context, widget.store, drama) != null) return;
    final site = SourceSite.byId(drama.source);
    if (site.shortVideo) {
      _openShortVideo(drama, site);
      return;
    }
    openPage<void>(
      context,
      (_) => DetailPage(
        store: widget.store,
        drama: drama,
        coverAspect: widget.store.coverCardAspectSearch,
      ),
    );
  }

  /// 短視頻源嘅搜尋結果撳入即入 feed，由撳中嗰條開始播：
  /// feed 第一頁直接用當前搜尋結果（同源嗰啲）做種子，
  /// 之後嘅頁數先再向核心攞。
  void _openShortVideo(Drama drama, SourceSite site) {
    final seed = _single
        ? (_results?.items ?? const <Drama>[])
        : [
            for (final item in _expandCrossItems(
              _cross?.items ?? const <Drama>[],
            ))
              if (item.source == drama.source) item,
          ];
    final index = seed.indexWhere((item) => item.id == drama.id);
    final query = _submitted;
    final seedHasMore = _single ? (_results?.hasMore ?? false) : true;
    final feed = DramaFeed(
      load: (page, force) => page == 1
          ? Future.value(CatalogPage(seed, hasMore: seedHasMore, page: 1))
          : _repository.catalog(
              site.id,
              page: page,
              query: query,
              force: force,
              tagSearch: _tagSearch,
            ),
    );
    unawaited(
      openPage<void>(
        context,
        (_) => ShortVideoFeedPage(
          store: widget.store,
          source: site,
          feed: feed,
          initialIndex: index < 0 ? 0 : index,
        ),
      ).whenComplete(feed.dispose),
    );
  }

  Widget _aspectToggle() => CoverAspectToggle(
    value: widget.store.coverCardAspectSearch,
    onChanged: (mode) => unawaited(
      widget.store.setCoverCardAspectSearch(mode).catchError((Object _) {}),
    ),
  );

  Widget _displayToggle() => CatalogDisplayToggle(
    value: widget.store.catalogDisplayMode,
    onChanged: (mode) => unawaited(
      widget.store.setCatalogDisplayMode(mode).catchError((Object _) {}),
    ),
  );

  /// 跨源結果唔再按標題合併：每個站源嘅結果各自一張卡，
  /// 撳卡直接入該源詳情，唔再彈選源面板。核心已改為平鋪
  /// 回傳（peers 恆空）；呢度再兜底展開，遇到帶 peers 嘅
  /// 舊快照都拆返做獨立卡並清空 peers。
  List<Drama> _expandCrossItems(List<Drama> items) {
    if (!items.any((drama) => drama.peers.isNotEmpty)) return items;
    return [
      for (final drama in items) ...[
        drama.copyWith(peers: const []),
        for (final peer in drama.peers) peer.copyWith(peers: const []),
      ],
    ];
  }

  String get _hintText => _single
      ? '在 ${_source.displayName} 中搜索'
      : _pickedOrdered.length >= _pickerSources.length
      ? _source.macCms
            ? '在全部影视库来源中搜索'
            : '在全部来源中搜索'
      : '在 ${_pickedOrdered.length} 个来源中搜索';

  @override
  Widget build(BuildContext context) {
    final field = SearchField(
      hint: _hintText,
      controller: _controller,
      focusNode: _focus,
      autofocus: widget.query.isEmpty,
      onChanged: _changed,
      onSubmitted: _submit,
      letterKeyboard: widget.store.televisionKeyboard,
      matches: _single && _source.searchSuggestions
          ? (query) => _repository.suggestions(_source.id, query)
          : null,
    );
    if (AppScope.of(context).television) {
      return Scaffold(
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                televisionInset,
                27,
                televisionInset,
                0,
              ),
              child: Row(
                spacing: 8,
                children: [
                  Expanded(child: field),
                  _aspectToggle(),
                  _displayToggle(),
                  if (_submitted.isNotEmpty && _single) _favoriteTagAction(),
                ],
              ),
            ),
            Expanded(child: FadeSwitcher(child: _body(context))),
          ],
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Padding(
          padding: EdgeInsets.only(right: _submitted.isEmpty ? 16 : 4),
          child: field,
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Center(child: _aspectToggle()),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Center(child: _displayToggle()),
          ),
          if (_submitted.isNotEmpty && _single) ...[
            _favoriteTagAction(),
            const SizedBox(width: 4),
          ],
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: FadeSwitcher(child: _body(context)),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final television = AppScope.of(context).television;
    if (_suggestions.isNotEmpty && _controller.text.trim() != _submitted) {
      return ListView(
        key: const ValueKey('suggest'),
        padding: television
            ? const EdgeInsets.fromLTRB(televisionInset, 8, televisionInset, 27)
            : const EdgeInsets.symmetric(vertical: 8),
        children: [
          for (final (index, item) in _suggestions.indexed)
            EnterOnce(
              key: ValueKey(index),
              id: item,
              played: _shownSuggestions,
              index: index,
              child: TileFocus(
                builder: (focusNode) => ListTile(
                  focusNode: focusNode,
                  leading: const Icon(Icons.search_rounded),
                  title: Text(zhContent(item)),
                  onTap: () => _submit(item),
                ),
              ),
            ),
        ],
      );
    }
    final inset = television
        ? televisionInset
        : AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    final Widget content;
    if (!_single) {
      content = _crossBody(context, inset, television);
    } else if (_results == null) {
      content = KeyedSubtree(
        key: const ValueKey('recent'),
        child: _recent(context),
      );
    } else {
      content = _singleContent(context, inset, television, _results!);
    }
    // The filter bar stays visible above every single-source results
    // state — including an empty filtered result — so the user can
    // always change the picks instead of being stuck on a stale list
    // with no way back. Cross-source mode has no filter bar: picks are
    // per source.
    final bar = _single ? _filterBar(inset) : null;
    return Column(
      children: [
        _sourceSelector(context, inset),
        // 「合併季數」開關放篩選區：單源同跨源結果都受佢控制，
        // 同模組申報嘅篩選組無關，提交咗搜尋先出。
        if (_submitted.isNotEmpty) _mergeSeasonsToggle(context, inset),
        if (bar != null) bar,
        Expanded(child: content),
      ],
    );
  }

  /// 站源勾選面板（下拉式）：平時收埋只見「站源（已选 N 个）」，
  /// 展開後有分類掣（一撳勾晒成組）、全选/全不选、同按分類分行
  /// 嘅模組標籤逐個勾。搜尋只行勾選咗嘅站源。
  Widget _sourceSelector(BuildContext context, double inset) {
    final sources = _pickerSources;
    if (sources.length < 2) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final pickedCount = _pickedOrdered.length;
    final header = FocusRing(
      radius: 8,
      child: InkWell(
        onTap: () => setState(() => _pickerOpen = !_pickerOpen),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Row(
            children: [
              Icon(
                Icons.dns_rounded,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Text(
                zh('站源（已选 $pickedCount 个）'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              AnimatedRotation(
                turns: _pickerOpen ? 0.5 : 0,
                duration: Motion.of(context, Motion.medium),
                child: const Icon(Icons.expand_more_rounded, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          AnimatedSize(
            duration: Motion.of(context, Motion.medium),
            curve: Motion.enter,
            alignment: Alignment.topLeft,
            child: _pickerOpen
                ? _sourcePickerPanel(context, sources)
                : const SizedBox(width: double.infinity),
          ),
          Divider(height: 1, color: theme.colorScheme.outlineVariant),
        ],
      ),
    );
  }

  Widget _sourcePickerPanel(BuildContext context, List<SourceSite> sources) {
    final theme = Theme.of(context);
    final groups = <int, List<SourceSite>>{};
    for (final site in sources) {
      groups.putIfAbsent(_groupOf(site), () => []).add(site);
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 340),
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var group = 0; group < _groupTitles.length; group++)
                  if (groups[group]?.isNotEmpty ?? false)
                    FilterChip(
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                      label: Text(zh(_groupTitles[group])),
                      selected: groups[group]!.every(
                        (site) => _picked.contains(site.id),
                      ),
                      onSelected: (_) => _toggleGroup(group),
                    ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Text(
                  zh('已选 ${_pickedOrdered.length} 个站源'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () =>
                      _applyPicked({for (final site in sources) site.id}),
                  child: Text(zh('全选')),
                ),
                TextButton(
                  onPressed: () => _applyPicked({}),
                  child: Text(zh('全不选')),
                ),
              ],
            ),
            for (var group = 0; group < _groupTitles.length; group++)
              if (groups[group]?.isNotEmpty ?? false) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 4),
                  child: Text(
                    zh(_groupTitles[group]),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: [
                    for (final site in groups[group]!)
                      FilterChip(
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        label: Text(site.displayName),
                        visualDensity: VisualDensity.compact,
                        selected: _picked.contains(site.id),
                        onSelected: (_) => _toggleSource(site.id),
                      ),
                  ],
                ),
              ],
          ],
        ),
      ),
    );
  }

  Widget _singleContent(
    BuildContext context,
    double inset,
    bool television,
    DramaFeed results,
  ) {
    if (results.items.isEmpty) {
      if (results.loading) {
        return DramaGridSkeleton(
          key: const ValueKey('loading'),
          coverAspect: widget.store.coverCardAspectSearch,
          padding: EdgeInsets.fromLTRB(inset, television ? 16 : 8, inset, 0),
        );
      } else if (results.error.isNotEmpty) {
        return ErrorStatusView(
          key: ValueKey('error'),
          title: '搜索失败',
          message: results.error,
          icon: Icons.cloud_off_rounded,
          source: _source.id,
          store: widget.store,
          verify: webViewVerifier(context),
          onRetry: () => results.reload(),
        );
      } else {
        return StatusView(
          key: ValueKey('empty'),
          title: '没有找到「$_submitted」',
          message: '换个关键词试试',
          icon: Icons.search_off_rounded,
        );
      }
    }
    return LayoutBuilder(
      key: ValueKey(('results', _submitted)),
      builder: (context, constraints) => AutoLoadMore(
        feed: results,
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                television ? 16 : 8,
                inset,
                0,
              ),
              sliver: DramaSliverGrid(
                width: constraints.maxWidth - inset * 2,
                // 同系列多季合併成一張卡（模組申報 seriesId 時）；
                // 「合併季數」關咗就逐條獨立顯示。
                items: searchDisplayItems(
                  results.items,
                  mergeSeasons: widget.store.searchMergeSeasons,
                ),
                coverAspect: widget.store.coverCardAspectSearch,
                displayMode: widget.store.catalogDisplayMode,
                autofocus: television,
                onOpen: (_, drama) => _open(drama),
                onMore: (drama) => quickFollow(context, widget.store, drama),
                subtitleOf: (drama) =>
                    widget.store.searchMergeSeasons && drama.seriesSeasons > 1
                    ? zh('共${drama.seriesSeasons}季')
                    : null,
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                8,
                inset,
                television ? 27 : 16,
              ),
              sliver: SliverToBoxAdapter(child: FeedFooter(feed: results)),
            ),
          ],
        ),
      ),
    );
  }

  /// 全部源的流式结果：头部显示进度，下面就是已经搜到的条目，边到边加。
  /// 条目不按标题合并：每个站源的结果各自一张卡，副标题标明所属
  /// 站源，点开直接进该源详情（不再弹选源面板）。
  Widget _crossBody(BuildContext context, double inset, bool television) {
    if (_cross == null && _submitted.isEmpty) {
      return KeyedSubtree(
        key: const ValueKey('recent'),
        child: _recent(context),
      );
    }
    if (_crossError.isNotEmpty && (_cross?.items.isEmpty ?? true)) {
      return StatusView(
        key: const ValueKey('all-error'),
        title: '搜索失败',
        message: _crossError,
        icon: Icons.cloud_off_rounded,
        action: '重试',
        onAction: () => _submit(_submitted, tagSearch: _tagSearch),
      );
    }
    final progress = _cross;
    if (progress == null || progress.items.isEmpty) {
      if (progress != null && progress.finished) {
        return StatusView(
          key: const ValueKey('all-empty'),
          title: '没有找到「$_submitted」',
          message: progress.warning.isNotEmpty ? progress.warning : '换个关键词试试',
          icon: Icons.search_off_rounded,
        );
      }
      // 首个结果还没回来：顶部实时进度 + 海报骨架屏，
      // 让用户知道在搜哪些站源，结果回来直接换成真卡。
      return Column(
        key: const ValueKey('all-loading'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
            child: progress != null && progress.total > 0
                ? _crossHeader(context, progress, _crossError)
                : Text(
                    zh('正在搜索全部源'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
          ),
          Expanded(
            child: DramaGridSkeleton(
              coverAspect: widget.store.coverCardAspectSearch,
              padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
            ),
          ),
        ],
      );
    }
    return LayoutBuilder(
      key: ValueKey(('all-results', _submitted)),
      builder: (context, constraints) => CustomScrollView(
        // 结果一直在变长，保持滚动位置别被重建顶回去。
        key: const PageStorageKey<String>('search-cross'),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
            sliver: SliverToBoxAdapter(
              child: _crossHeader(context, progress, _crossError),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
            sliver: DramaSliverGrid(
              width: constraints.maxWidth - inset * 2,
              // 同系列多季合併成一張卡（模組申報 seriesId 時）；
              // 跨源唔按標題合併，每源各自一張卡。「合併季數」
              // 關咗就逐條獨立顯示。
              items: searchDisplayItems(
                _expandCrossItems(progress.items),
                mergeSeasons: widget.store.searchMergeSeasons,
              ),
              coverAspect: widget.store.coverCardAspectSearch,
              displayMode: widget.store.catalogDisplayMode,
              autofocus: television,
              onOpen: (_, drama) => _open(drama),
              onMore: (drama) => quickFollow(context, widget.store, drama),
              subtitleOf: (drama) {
                final name = SourceSite.byId(drama.source).name;
                final parts = [
                  name,
                  if (widget.store.searchMergeSeasons &&
                      drama.seriesSeasons > 1)
                    zh('共${drama.seriesSeasons}季'),
                ];
                return parts.join(' · ');
              },
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              inset,
              12,
              inset,
              television ? 27 : 16,
            ),
            sliver: SliverToBoxAdapter(
              child: Text(
                zh(progress.running ? '继续搜索中…' : '已经搜完全部站源'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _crossHeader(
    BuildContext context,
    SearchProgress progress,
    String error,
  ) {
    final theme = Theme.of(context);
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final found = _expandCrossItems(progress.items).length;
    final status = progress.running
        ? '已搜索 ${progress.done}/${progress.total} 个站源 · 已找到 $found 条'
        : '已搜索 ${progress.total} 个站源 · 共 $found 条';
    final pending = [
      for (final id in progress.pending.take(4)) SourceSite.byId(id).name,
    ].join('、');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox.square(
              dimension: 14,
              child: progress.running
                  ? const CircularProgressIndicator(strokeWidth: 2)
                  : Icon(
                      Icons.travel_explore_rounded,
                      size: 16,
                      color: theme.colorScheme.primary,
                    ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                zh(status),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        if (progress.running) ...[
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: progress.total == 0
                  ? null
                  : (progress.done / progress.total).clamp(0.0, 1.0),
              minHeight: 3,
            ),
          ),
          if (progress.pending.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              zh('正在搜索 $pending${progress.pending.length > 4 ? ' 等' : ''}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: caption,
            ),
          ],
        ],
        if (progress.warning.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            zh(progress.warning),
            style: caption?.copyWith(color: theme.colorScheme.error),
          ),
        ],
        if (error.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            zh('刷新结果时出错：$error'),
            style: caption?.copyWith(color: theme.colorScheme.error),
          ),
        ],
      ],
    );
  }

  Widget _recent(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final recent = widget.store.recentSearches;
      final savedTags = [
        for (final item in widget.store.favoriteTags)
          if (!_single || item.source == _source.id) item,
      ];
      return FadeSwitcher(child: _recentContent(context, recent, savedTags));
    },
  );

  Widget _recentContent(
    BuildContext context,
    List<String> recent,
    List<FavoriteTag> savedTags,
  ) {
    if (recent.isEmpty && savedTags.isEmpty) {
      return StatusView(
        key: const ValueKey('empty'),
        title: _hintText,
        message: '输入剧名或关键词',
        icon: Icons.search_rounded,
      );
    }
    final theme = Theme.of(context);
    return ListView(
      key: const ValueKey('recent'),
      padding: AppScope.of(context).television
          ? const EdgeInsets.fromLTRB(televisionInset, 8, televisionInset, 27)
          : const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        if (savedTags.isNotEmpty) ...[
          Text(
            zh('收藏标签'),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in savedTags)
                FocusRing(
                  radius: 8,
                  child: GestureDetector(
                    onLongPress: () =>
                        _toggleFavoriteTag(item.source, item.tag),
                    onSecondaryTap: () =>
                        _toggleFavoriteTag(item.source, item.tag),
                    child: ActionChip(
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(
                        Icons.star_rounded,
                        size: 16,
                        color: theme.colorScheme.primary,
                      ),
                      label: Text(item.tag),
                      onPressed: () => _submit(item.tag, tagSearch: true),
                    ),
                  ),
                ),
            ],
          ),
          if (recent.isNotEmpty) const SizedBox(height: 20),
        ],
        if (recent.isNotEmpty) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  zh('最近搜索'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              FocusRing(
                radius: 999,
                child: TextButton(
                  onPressed: () => widget.store
                      .clearRecentSearches()
                      .catchError((Object _) {}),
                  child: Text(zh('清空')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          AnimatedSize(
            duration: Motion.of(context, Motion.medium),
            curve: Motion.enter,
            alignment: Alignment.topLeft,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final query in recent)
                  FocusRing(
                    radius: 8,
                    child: GestureDetector(
                      onLongPress: () => _forget(query),
                      onSecondaryTap: () => _forget(query),
                      child: ActionChip(
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                        avatar: const Icon(Icons.history_rounded, size: 16),
                        label: Text(query),
                        onPressed: () => _submit(query),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

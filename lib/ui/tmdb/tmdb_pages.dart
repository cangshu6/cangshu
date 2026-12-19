// TMDB 正常影視 tab（2.0.1 測試）：電影／劇集／動漫／演員／
// 排行榜，詳情預告、演員詳情、收藏、追蹤演員、⇄ 搜尋模組
// 現有、類型／年份／評分篩選。用戶自備 key（設定「演員資料」
// 現有 TMDB API Key 位），冇 key 出指引唔出死掣。
//
// 排版／功能對齊日本AV tab（javbus_pages）同模組目錄：
// PageHeader 標題＋右上 BarButton（眼仔模糊／直橫圖／
// 網格列表／桌面刷新／搜尋 icon，冇長條搜尋欄）、
// CategoryTabs 分類行、GlassChip 第二行、FilterBar 篩選、
// dramaGridDelegate 格仔、演員圓頭像格、骨架屏、PullRefresh。
// 唔適用日本AV嘅：登入掣（TMDB 用自備 key，冇登入牆）、
// 番號／有碼無碼 FC2 分流、女優新作通知（TMDB 冇新作
// 檢查路徑，追蹤演員入追劇頁 TMDB 格）。綠色模式保留
// 成個 tab（正常影視，唔係限制級），由 app_shell 把關。
import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../javbus.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../same_title.dart';
import '../../tmdb.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_page.dart';
import '../shell/app_shell.dart';
import '../widgets/bar_button.dart';
import '../widgets/catalog_display_toggle.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/cover_aspect_toggle.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/filter_bar.dart';
import '../widgets/focus_ring.dart';
import '../widgets/glass.dart';
import '../widgets/page_header.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/search_field.dart';

TmdbClient _client(LocalStore store) => TmdbClient(
  store.tmdbApiKey,
  language: store.chineseScript == 'traditional' ? 'zh-TW' : 'zh-CN',
);

String _errorText(Object error) => switch (error) {
  TmdbException(code: 'bad-key') => zh('TMDB API Key 无效，请到设置检查'),
  TmdbException(code: 'rate-limit') => zh('请求太频繁，请稍后再试'),
  TmdbException(code: 'no-key') => zh('尚未设置 TMDB API Key'),
  _ => zh('载入失败，请检查网络后重试'),
};

/// 左右 inset，同日本AV／模組目錄一致。
double _inset(BuildContext context) => switch (AppScope.formFactorOf(context)) {
  FormFactor.phone => 16.0,
  FormFactor.pad || FormFactor.window => 24.0,
  FormFactor.television => televisionInset,
};

/// 眼仔模糊開關嘅設定鍵：同日本AV一樣入 blurAdultCoversTabs
/// 持久保存（跟同步走），鍵用 'tmdb' 分開，唔同日本AV互串。
const _blurTabKey = 'tmdb';

bool _blurOn(LocalStore store) => store.blurAdultCoversFor(_blurTabKey);

/// 眼仔掣（頂欄／詳情／類型頁共用）：開咗成個影視 tab
/// 封面／劇照／頭像一齊模糊，記住設定，唔係淨係嗰一頁。
Widget _eyeButton(LocalStore store, {bool bar = true}) {
  final icon = _blurOn(store)
      ? Icons.visibility_off_rounded
      : Icons.visibility_rounded;
  final tooltip = zh(_blurOn(store) ? '显示封面' : '模糊封面');
  void toggle() => unawaited(
    store
        .setBlurAdultCoversFor(_blurTabKey, !_blurOn(store))
        .catchError((Object _) {}),
  );
  // 頂欄／類型頁用玻璃 BarButton（跟目錄頁），詳情 AppBar
  // 用 plain IconButton（跟日本AV詳情，唔好同收藏／⇄ 大細唔一）。
  return bar
      ? BarButton(icon: icon, tooltip: tooltip, onPressed: toggle)
      : IconButton(icon: Icon(icon), tooltip: tooltip, onPressed: toggle);
}

/// 模糊狀態向下傳俾所有封面（同日本AV AdultCoverBlurScope
/// 同一做法）；TMDB 封面唔係 DramaCover，呢度自己包。
class _TmdbBlurScope extends InheritedWidget {
  const _TmdbBlurScope({required this.enabled, required super.child});
  final bool enabled;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TmdbBlurScope>()?.enabled ??
      false;

  @override
  bool updateShouldNotify(_TmdbBlurScope oldWidget) =>
      enabled != oldWidget.enabled;
}

/// 追劇頁撳 TMDB 收藏：入返 TMDB 詳情，唔好跌去模組詳情
/// （source 'tmdb' 唔係模組，模組詳情只會載入失敗）。
/// 還原唔到回 false，呼叫方跌返原本行為。
/// 已追踪 TMDB 演員（actressFollows 入面 tmdb:person: 前綴；
/// 日本AV女優追蹤唔入呢度，嗰邊亦唔入 TMDB 演員）。
List<TmdbPerson> tmdbFollowedPeople(LocalStore store) => [
  for (final follow in store.actressFollows)
    if (follow.id.startsWith('tmdb:person:'))
      TmdbPerson(
        id: int.tryParse(follow.id.substring('tmdb:person:'.length)) ?? 0,
        name: follow.name,
        avatar: follow.avatar,
      ),
];

/// 追劇頁 TMDB＞演員格：已追踪演員圓頭像格，撳入演員頁，
/// 同日本AV女優格（JavbusFollowList）同一套排法。搜尋關鍵字
/// 過濾列表；冇 key 都睇到清單（撳入去先要 key 載作品）。
class TmdbFollowList extends StatelessWidget {
  const TmdbFollowList({super.key, required this.store, this.query = ''});
  final LocalStore store;

  /// 追劇頁搜尋框關鍵字，過濾追蹤演員列表。
  final String query;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final all = tmdbFollowedPeople(store);
      final people = [
        for (final person in all)
          if (actressFollowMatches(person.name, query)) person,
      ];
      return _TmdbBlurScope(
        enabled: _blurOn(store),
        child: people.isEmpty
            ? _emptyState(context, all.isEmpty ? '尚未追踪演员' : '没有匹配的演员')
            : _peopleCollection(
                context,
                store: store,
                people: people,
                displayMode: store.catalogDisplayMode,
              ),
      );
    },
  );
}

bool openTmdbFavorite(BuildContext context, LocalStore store, Drama drama) {
  final item = tmdbItemFromDramaId(
    drama.id,
    title: drama.title,
    poster: drama.cover,
  );
  if (item == null) return false;
  openPage<void>(context, (_) => TmdbDetailPage(store: store, item: item));
  return true;
}

Widget _poster(
  BuildContext context,
  String url,
  String title, {
  double radius = 12,
}) {
  final blur = _TmdbBlurScope.of(context);
  Widget placeholder() => ColoredBox(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: Center(
      child: Text(
        title.isEmpty ? '?' : String.fromCharCode(title.runes.first),
        style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w700),
      ),
    ),
  );
  return ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: url.isEmpty
        ? placeholder()
        : Image.network(
            url,
            fit: BoxFit.cover,
            // 舊圖留住等新圖載完先換，唔閃一下（同模組封面一致）。
            gaplessPlayback: true,
            frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
              if (!blur) return child;
              // 放大少少再模糊，邊緣唔好露透明邊。
              return ClipRect(
                child: Transform.scale(
                  scale: 1.12,
                  child: ImageFiltered(
                    imageFilter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                    child: child,
                  ),
                ),
              );
            },
            errorBuilder: (_, _, _) => placeholder(),
          ),
  );
}

/// 圓頭像（演員格／詳情 cast／演員頁 header 同日本AV女優
/// 一致）：冇相顯示首字 InitialAvatar，唔出 placeholder 圖示。
Widget _avatar(BuildContext context, String url, String name) {
  if (url.isEmpty) return InitialAvatar(name: name, fontSize: 28);
  return ClipOval(child: _poster(context, url, name, radius: 999));
}

class _ItemCard extends StatelessWidget {
  const _ItemCard({
    required this.item,
    required this.onTap,
    this.rank = 0,
    this.coverAspect = 'portrait',
  });
  final TmdbItem item;
  final VoidCallback onTap;
  final int rank;
  final String coverAspect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final landscape = coverAspect == 'landscape';
    // 橫圖模式用 backdrop（16:9 裁 800/536），冇 backdrop
    // 先用海報裁切，唔好出錯圖。
    final cover = landscape && item.backdrop.isNotEmpty
        ? item.backdrop
        : item.poster;
    final subtitle = [
      if (item.year.isNotEmpty) item.year,
      if (item.rating > 0) '★ ${item.rating.toStringAsFixed(1)}',
    ].join(' · ');
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: landscape ? 800 / 536 : 2 / 3,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _poster(context, cover, zhContent(item.title)),
                if (rank > 0)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Chip(
                      label: Text('$rank'),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            zhContent(item.title),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (subtitle.isNotEmpty)
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

/// 列表模式一行（同日本AV _JavbusListRow 一致）。
class _ItemListRow extends StatelessWidget {
  const _ItemListRow({
    required this.item,
    required this.onTap,
    this.coverAspect = 'portrait',
  });
  final TmdbItem item;
  final VoidCallback onTap;
  final String coverAspect;

  @override
  Widget build(BuildContext context) {
    final landscape = coverAspect == 'landscape';
    final cover = landscape && item.backdrop.isNotEmpty
        ? item.backdrop
        : item.poster;
    final subtitle = [
      if (item.year.isNotEmpty) item.year,
      if (item.rating > 0) '★ ${item.rating.toStringAsFixed(1)}',
    ].join(' · ');
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: SizedBox(
        width: landscape ? 80 : 48,
        height: landscape ? 54 : 72,
        child: _poster(context, cover, zhContent(item.title)),
      ),
      title: Text(
        zhContent(item.title),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      subtitle: subtitle.isEmpty
          ? null
          : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: onTap,
    );
  }
}

/// 演員卡：圓頭像＋名一行＋代表作一行，置中（同日本AV
/// 女優格一致），唔再用直圖海報格。
class _PersonCard extends StatelessWidget {
  const _PersonCard({required this.person, required this.onTap});
  final TmdbPerson person;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: 1,
                child: _avatar(context, person.avatar, zhContent(person.name)),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            zhContent(person.name),
            maxLines: 1,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (person.knownFor.isNotEmpty)
            Text(
              zhContent(person.knownFor),
              maxLines: 1,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

class _PersonListRow extends StatelessWidget {
  const _PersonListRow({required this.person, required this.onTap});
  final TmdbPerson person;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: SizedBox(
        width: 52,
        height: 52,
        child: _avatar(context, person.avatar, zhContent(person.name)),
      ),
      title: Text(
        zhContent(person.name),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      subtitle: person.knownFor.isEmpty
          ? null
          : Text(
              zhContent(person.knownFor),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: onTap,
    );
  }
}

/// 作品集合（網格／列表）：格仔密度、間距、padding 全部
/// 跟模組目錄／日本AV（dramaGridDelegate＋inset＋底 96
/// 避開浮動底部欄），唔再自己一套 maxExtent 180。
Widget _itemCollection(
  BuildContext context, {
  required LocalStore store,
  required List<TmdbItem> items,
  String coverAspect = 'portrait',
  String displayMode = 'grid',
  ScrollController? controller,
  bool shrinkWrap = false,
  bool ranked = false,
  Widget? footer,
}) {
  final inset = _inset(context);
  final count = items.length + (footer == null ? 0 : 1);
  Widget cell(int i) {
    if (i >= items.length) return footer!;
    final item = items[i];
    void open() => openPage<void>(
      context,
      (_) => TmdbDetailPage(store: store, item: item),
    );
    return displayMode == 'list'
        ? _ItemListRow(item: item, onTap: open, coverAspect: coverAspect)
        : _ItemCard(
            item: item,
            onTap: open,
            rank: ranked ? i + 1 : 0,
            coverAspect: coverAspect,
          );
  }

  if (displayMode == 'list') {
    return ListView.builder(
      controller: controller,
      shrinkWrap: shrinkWrap,
      physics: shrinkWrap
          ? const NeverScrollableScrollPhysics()
          : const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(inset, 4, inset, shrinkWrap ? 0 : 96),
      itemCount: count,
      itemBuilder: (_, i) => cell(i),
    );
  }
  return LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth - inset * 2;
      return GridView.builder(
        controller: controller,
        shrinkWrap: shrinkWrap,
        physics: shrinkWrap
            ? const NeverScrollableScrollPhysics()
            : const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(inset, 12, inset, shrinkWrap ? 0 : 96),
        gridDelegate: dramaGridDelegate(
          context,
          width,
          coverAspect: coverAspect,
        ),
        itemCount: count,
        itemBuilder: (_, i) => cell(i),
      );
    },
  );
}

/// 演員集合：圓頭像格密度跟日本AV女優格（約 96 卡闊
/// 響應式、cross 12 main 16、tile+64），列表模式一行一項。
Widget _peopleCollection(
  BuildContext context, {
  required LocalStore store,
  required List<TmdbPerson> people,
  String displayMode = 'grid',
  ScrollController? controller,
  Widget? footer,
}) {
  final inset = _inset(context);
  final count = people.length + (footer == null ? 0 : 1);
  Widget cell(int i) {
    if (i >= people.length) return footer!;
    final person = people[i];
    void open() => openPage<void>(
      context,
      (_) => TmdbPersonPage(store: store, person: person),
    );
    return displayMode == 'list'
        ? _PersonListRow(person: person, onTap: open)
        : _PersonCard(person: person, onTap: open);
  }

  if (displayMode == 'list') {
    return ListView.builder(
      controller: controller,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(inset, 4, inset, 96),
      itemCount: count,
      itemBuilder: (_, i) => cell(i),
    );
  }
  return LayoutBuilder(
    builder: (context, constraints) {
      final form = AppScope.formFactorOf(context);
      final width = constraints.maxWidth - inset * 2;
      final target = form == FormFactor.television ? 128.0 : 96.0;
      final columns = (width / target).floor().clamp(
        form == FormFactor.phone ? 3 : 4,
        form == FormFactor.phone ? 5 : 14,
      );
      final tile = (width - (columns - 1) * 12) / columns;
      return GridView.builder(
        controller: controller,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(inset, 12, inset, 96),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: 12,
          mainAxisSpacing: 16,
          mainAxisExtent: tile + 64,
        ),
        itemCount: count,
        itemBuilder: (_, i) => cell(i),
      );
    },
  );
}

/// 載入中骨架屏（同模組目錄／日本AV一致，唔用轉圈）。
Widget _skeleton(BuildContext context, {String coverAspect = 'portrait'}) =>
    DramaGridSkeleton(
      coverAspect: coverAspect,
      padding: EdgeInsets.fromLTRB(_inset(context), 12, _inset(context), 0),
    );

Widget _emptyState(BuildContext context, String text) => Center(
  child: Padding(
    padding: const EdgeInsets.all(24),
    child: Text(zh(text), textAlign: TextAlign.center),
  ),
);

/// 第二行 GlassChip 行（同日本AV _chipRow 一致：inset、
/// spacing 6、底 8）。
Widget _chipRow(BuildContext context, List<Widget> children) => Padding(
  padding: EdgeInsets.fromLTRB(_inset(context), 0, _inset(context), 8),
  child: SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(spacing: 6, children: children),
  ),
);

Widget _glassChip({
  required String label,
  required bool selected,
  required VoidCallback onTap,
  Key? key,
}) => FocusRing(
  radius: 999,
  child: GlassChip(
    key: key,
    label: zh(label),
    selected: selected,
    onTap: onTap,
  ),
);

class TmdbPage extends StatefulWidget {
  const TmdbPage({super.key, required this.store});
  final LocalStore store;
  @override
  State<TmdbPage> createState() => _TmdbPageState();
}

class _TmdbPageState extends State<TmdbPage> {
  // 0 電影 1 劇集 2 動漫 3 演員 4 排行榜
  var _section = 0;
  var _listIndex = 0;
  var _page = 1;
  var _hasMore = false;
  var _loading = false;
  Object? _error;
  final _items = <TmdbItem>[];
  final _people = <TmdbPerson>[];
  final _scroll = ScrollController();
  String _genreId = '';
  String _year = '';
  String _minRating = '';
  List<({int id, String name})> _genres = const [];
  var _genresError = false;
  var _generation = 0;
  var _lastKey = '';

  bool get _hasKey => widget.store.tmdbApiKey.trim().isNotEmpty;

  /// TMDB 只贊助（試用唔計）：IndexedStack 全掛載之下本頁開 app
  /// 就建構，未贊助唔可以背景載入內容（同日本AV gate 一致）；
  /// 綠色模式唔收 TMDB，呢度唔睇 showAdultContent。
  bool get _gateOpen =>
      tmdbVisible(sponsored: widget.store.syncState.sponsored);
  var _wasGateOpen = false;
  String get _mediaType => _section == 0 ? 'movie' : 'tv';

  /// 直圖／橫圖設定鍵：跟日本AV一樣按 section 分開記。
  String get _aspectKey => switch (_section) {
    0 => 'movie',
    1 => 'tv',
    2 => 'anime',
    3 => 'people',
    _ => 'rank',
  };
  String get _coverAspect =>
      widget.store.coverCardAspectFor(_blurTabKey, _aspectKey);

  List<TmdbListDef> get _lists => switch (_section) {
    0 => tmdbMovieLists,
    1 => tmdbTvLists,
    2 => tmdbAnimeLists,
    4 => const [
      TmdbListDef('movie-top', '电影最高评分', '/movie/top_rated'),
      TmdbListDef('tv-top', '剧集最高评分', '/tv/top_rated'),
      TmdbListDef('movie-pop', '电影受欢迎', '/movie/popular'),
      TmdbListDef('tv-pop', '剧集受欢迎', '/tv/popular'),
    ],
    _ => const [],
  };
  bool get _filtering =>
      _section <= 2 &&
      (_genreId.isNotEmpty || _year.isNotEmpty || _minRating.isNotEmpty);

  @override
  void initState() {
    super.initState();
    _lastKey = widget.store.tmdbApiKey.trim();
    _wasGateOpen = _gateOpen;
    _scroll.addListener(_maybeLoadMore);
    widget.store.addListener(_onStore);
    _reload();
  }

  void _onStore() {
    if (!mounted) return;
    if (_gateOpen != _wasGateOpen) {
      _wasGateOpen = _gateOpen;
      // 贊助生效先載入；失效就清走已載內容唔好留喺隱藏 tab。
      if (_gateOpen) {
        unawaited(_reload());
        return;
      }
      _generation++;
      _items.clear();
      _people.clear();
      _hasMore = false;
      _error = null;
    }
    final key = widget.store.tmdbApiKey.trim();
    if (key != _lastKey) {
      final wasEmpty = _lastKey.isEmpty;
      _lastKey = key;
      // 冇 key 去設定填完返嚟：之前 _load 因冇 key 早退，
      // 唔 reload 就永遠空白／暂无内容。換 key 而家空／
      // 出錯一樣重載，唔好等用戶自己撳刷新。
      if (key.isNotEmpty &&
          (wasEmpty || (_items.isEmpty && _people.isEmpty) || _error != null)) {
        unawaited(_reload());
        return;
      }
    }
    setState(() {});
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStore);
    _scroll.dispose();
    super.dispose();
  }

  // 內容未填滿一屏（闊屏演員格）冇得碌，scroll listener 永遠唔觸發，
  // 載完要主動檢查續載，唔係得一頁。
  void _maybeLoadMore() {
    if (!_scroll.hasClients || _loading || !_hasMore) return;
    final pos = _scroll.position;
    if (pos.pixels > pos.maxScrollExtent - 600) _loadMore();
  }

  Future<void> _reload() async {
    // 載入中切換：先 bump generation，舊結果返嚟直接丟棄，
    // 唔好入新 section 清單污染。
    _generation++;
    _page = 1;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _items.clear();
    _people.clear();
    await _load(reset: true);
    if (_gateOpen && _section <= 2 && _hasKey) await _loadGenres();
  }

  /// 類型篩選清單：跟 generation＋mediaType，快速切電影／
  /// 劇集時舊 genres 唔好覆蓋新嗰份；失敗出重試行，唔好
  /// 靜默得「全部类型」死篩選。
  Future<void> _loadGenres() async {
    final generation = _generation;
    final mediaType = _mediaType;
    try {
      final genres = await _client(widget.store).genres(mediaType);
      if (!mounted || generation != _generation || mediaType != _mediaType) {
        return;
      }
      setState(() {
        _genres = genres;
        _genresError = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation || mediaType != _mediaType) {
        return;
      }
      setState(() => _genresError = true);
    }
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore) return;
    _page++;
    await _load();
  }

  Future<void> _load({bool reset = false}) async {
    // reset（切換／刷新）唔俾舊載入擋：bump generation
    // 照行新請求，舊結果返嚟因 generation 唔同丟棄。
    if (!_gateOpen || !_hasKey || (_loading && !reset)) return;
    final generation = reset ? ++_generation : _generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final client = _client(widget.store);
      if (_section == 3) {
        final result = await client.popularPeople(page: _page);
        if (!mounted || generation != _generation) return;
        final seen = _people.map((p) => p.id).toSet();
        setState(() {
          _people.addAll(result.people.where((p) => seen.add(p.id)));
          _hasMore = result.hasMore;
        });
      } else {
        final def = _lists[_listIndex.clamp(0, _lists.length - 1)];
        final mediaType = _section == 4
            ? (def.path.startsWith('/movie') ? 'movie' : 'tv')
            : _mediaType;
        final result = _filtering
            ? await client.discover(
                mediaType: _mediaType,
                page: _page,
                genreId: _genreId,
                year: _year,
                minRating: _minRating,
                animeOnly: _section == 2,
              )
            : await client.list(def, mediaType: mediaType, page: _page);
        if (!mounted || generation != _generation) return;
        final seen = _items.map((i) => i.dramaId).toSet();
        setState(() {
          _items.addAll(result.items.where((i) => seen.add(i.dramaId)));
          _hasMore = result.hasMore;
        });
      }
    } catch (error) {
      if (mounted && generation == _generation) {
        // 續載失敗退返頁數，重試唔好跳過嗰頁。
        if (!reset && _page > 1) _page--;
        setState(() => _error = error);
      }
    } finally {
      // 舊 generation 唔好熄新載入嘅 loading／觸發續載。
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && generation == _generation) _maybeLoadMore();
        });
      }
    }
  }

  void _selectSection(int section) {
    if (_section == section) return;
    setState(() {
      _section = section;
      _listIndex = 0;
      _genreId = '';
      _year = '';
      _minRating = '';
      _genres = const [];
      _genresError = false;
    });
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    if (!_gateOpen) {
      return Scaffold(body: Center(child: Text(zh('暂无内容'))));
    }
    if (!_hasKey) return _NoKeyGuide(store: widget.store);
    final form = AppScope.formFactorOf(context);
    // 頂欄同日本AV一致：PageHeader 標題左、右上搜尋 icon，
    // 冇長條搜尋欄；中間眼仔／直橫圖／網格列表／桌面刷新。
    // 冇登入掣：TMDB 用自備 key，冇登入牆。
    return _TmdbBlurScope(
      enabled: _blurOn(widget.store),
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: 'TMDB',
                actions: [
                  _eyeButton(widget.store),
                  CoverAspectToggle(
                    value: _coverAspect,
                    onChanged: (mode) => unawaited(
                      widget.store
                          .setCoverCardAspectFor(_blurTabKey, _aspectKey, mode)
                          .catchError((Object _) {}),
                    ),
                  ),
                  CatalogDisplayToggle(
                    value: widget.store.catalogDisplayMode,
                    onChanged: (mode) => unawaited(
                      widget.store
                          .setCatalogDisplayMode(mode)
                          .catchError((Object _) {}),
                    ),
                  ),
                  if (form == FormFactor.window)
                    BarButton(
                      icon: Icons.refresh_rounded,
                      tooltip: zh('刷新'),
                      onPressed: () => unawaited(_reload()),
                    ),
                  BarButton(
                    icon: Icons.search_rounded,
                    tooltip: zh('在 TMDB 中搜索'),
                    onPressed: () => openPage<void>(
                      context,
                      (_) => _TmdbSearchPage(store: widget.store),
                    ),
                  ),
                ],
              ),
              Padding(
                // 兩行 tab 左邊對齊（同日本AV fix25 一致）。
                padding: EdgeInsets.symmetric(
                  horizontal: form == FormFactor.phone
                      ? _inset(context) - 4
                      : _inset(context),
                ),
                child: CategoryTabs<int>(
                  options: [
                    ChoiceOption(0, zh('电影')),
                    ChoiceOption(1, zh('剧集')),
                    ChoiceOption(2, zh('动漫')),
                    ChoiceOption(3, zh('演员')),
                    ChoiceOption(4, zh('排行榜')),
                  ],
                  selected: _section,
                  onSelected: _selectSection,
                ),
              ),
              // 演員已追蹤搬去追劇頁 TMDB 格，呢度淨受歡迎列表，
              // 唔出第二行 chip。
              if (_section != 3)
                _chipRow(context, [
                  for (var i = 0; i < _lists.length; i++)
                    _glassChip(
                      key: ValueKey('tmdb-list-${_lists[i].id}'),
                      label: _lists[i].label,
                      selected: !_filtering && _listIndex == i,
                      onTap: () {
                        setState(() {
                          _listIndex = i;
                          _genreId = '';
                          _year = '';
                          _minRating = '';
                        });
                        _reload();
                      },
                    ),
                ]),
              if (_section <= 2)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    _inset(context),
                    0,
                    _inset(context),
                    8,
                  ),
                  child: FilterBar(
                    groups: _filterGroups(),
                    picks: {
                      if (_genreId.isNotEmpty) 'genre': _genreId,
                      if (_year.isNotEmpty) 'year': _year,
                      if (_minRating.isNotEmpty) 'rating': _minRating,
                    },
                    onPick: (groupId, optionId) {
                      setState(() {
                        switch (groupId) {
                          case 'genre':
                            _genreId = optionId;
                          case 'year':
                            _year = optionId;
                          case 'rating':
                            _minRating = optionId;
                        }
                      });
                      _reload();
                    },
                  ),
                ),
              if (_section <= 2 && _genresError)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    _inset(context),
                    0,
                    _inset(context),
                    8,
                  ),
                  child: Row(
                    children: [
                      Expanded(child: Text(zh('类型加载失败'))),
                      TextButton(
                        onPressed: () => unawaited(_loadGenres()),
                        child: Text(zh('重试')),
                      ),
                    ],
                  ),
                ),
              Expanded(child: _body()),
            ],
          ),
        ),
      ),
    );
  }

  /// 篩選組（類型／年份／評分）：行模組目錄 FilterBar，
  /// 首 option id '' 為全部，唔再自己一套下拉 chip。
  List<CatalogFilterGroup> _filterGroups() {
    final years = [for (var y = DateTime.now().year; y >= 1990; y--) '$y'];
    return [
      CatalogFilterGroup('genre', '类型', [
        const CatalogFilterOption('', '全部类型'),
        for (final g in _genres) CatalogFilterOption('${g.id}', g.name),
      ]),
      CatalogFilterGroup('year', '年份', [
        const CatalogFilterOption('', '全部年份'),
        for (final y in years) CatalogFilterOption(y, y),
      ]),
      CatalogFilterGroup('rating', '评分', [
        const CatalogFilterOption('', '全部评分'),
        for (final r in ['9', '8', '7', '6']) CatalogFilterOption(r, '$r+'),
      ]),
    ];
  }

  Widget _body() {
    final displayMode = widget.store.catalogDisplayMode;
    final empty = _items.isEmpty && _people.isEmpty;
    if (_error != null && empty) {
      return _ErrorRetry(error: _error!, onRetry: _reload);
    }
    if (_loading && empty) {
      return _skeleton(
        context,
        coverAspect: _section == 3 ? 'portrait' : _coverAspect,
      );
    }
    if (empty) return _emptyState(context, '暂无内容');
    // 續載中／續載失敗 footer（同日本AV格底一致，唔佔成格
    // 轉圈）：失敗出重試掣，唔好靜默停喺度。
    final Widget? footer = _loading
        ? const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          )
        : _error != null
        ? Padding(
            padding: const EdgeInsets.all(16),
            child: Center(
              child: FilledButton(
                onPressed: () => unawaited(_loadMore()),
                child: Text(zh('重试')),
              ),
            ),
          )
        : null;
    final collection = _section == 3
        ? _peopleCollection(
            context,
            store: widget.store,
            people: _people,
            displayMode: displayMode,
            controller: _scroll,
            footer: footer,
          )
        : _itemCollection(
            context,
            store: widget.store,
            items: _items,
            coverAspect: _coverAspect,
            displayMode: displayMode,
            controller: _scroll,
            ranked: _section == 4,
            footer: footer,
          );
    return PullRefresh(onRefresh: _reload, child: collection);
  }
}

class _NoKeyGuide extends StatelessWidget {
  const _NoKeyGuide({required this.store});
  final LocalStore store;
  @override
  Widget build(BuildContext context) {
    // 冇 key 一樣出 PageHeader 頂欄（同其他 tab 位置一致），
    // 內容出指引，唔出撳唔到嘅死掣／死 tab。
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const PageHeader(title: 'TMDB'),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.movie_outlined, size: 56),
                      const SizedBox(height: 16),
                      Text(
                        zh('设置 TMDB API Key 后即可使用 TMDB 排行榜与演员资料'),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        zh(
                          '在 themoviedb.org 免费注册后，于「设置 → 演员资料 → TMDB API Key」填入',
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 20),
                      FilledButton(
                        onPressed: () => openPage<void>(
                          context,
                          (_) => SettingsPage(store: store),
                        ),
                        child: Text(zh('前往设置')),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorRetry extends StatelessWidget {
  const _ErrorRetry({required this.error, required this.onRetry});
  final Object error;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(zh('载入失败')),
            const SizedBox(height: 8),
            Text(
              _errorText(error),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(onPressed: onRetry, child: Text(zh('重试'))),
          ],
        ),
      ),
    );
  }
}

/// tab 內搜尋（同日本AV搜尋頁一致）：AppBar 圓角
/// SearchField、作品／演员 GlassChip tab、結果全高網格
/// 分頁續載，唔再彈對話框打字、唔停第一頁。
class _TmdbSearchPage extends StatefulWidget {
  const _TmdbSearchPage({required this.store});
  final LocalStore store;
  @override
  State<_TmdbSearchPage> createState() => _TmdbSearchPageState();
}

class _TmdbSearchPageState extends State<_TmdbSearchPage> {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  var _submitted = '';
  var _tab = 0; // 0 作品 1 演员
  var _page = 1;
  var _hasMore = false;
  var _loading = false;
  Object? _error;
  final _items = <TmdbItem>[];
  final _people = <TmdbPerson>[];
  var _generation = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_maybeLoadMore);
  }

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _maybeLoadMore() {
    if (!_scroll.hasClients || _loading || !_hasMore) return;
    final pos = _scroll.position;
    if (pos.pixels > pos.maxScrollExtent - 600) _loadMore();
  }

  void _submit(String value) {
    final text = value.trim();
    if (text.isEmpty) return;
    setState(() => _submitted = text);
    _reload();
  }

  Future<void> _reload() async {
    _generation++;
    _page = 1;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _items.clear();
    _people.clear();
    await _load(reset: true);
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore) return;
    _page++;
    await _load();
  }

  Future<void> _load({bool reset = false}) async {
    if (_submitted.isEmpty || (_loading && !reset)) return;
    final generation = reset ? ++_generation : _generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final client = _client(widget.store);
      if (_tab == 1) {
        final result = await client.searchPeoplePage(_submitted, page: _page);
        if (!mounted || generation != _generation) return;
        final seen = _people.map((p) => p.id).toSet();
        setState(() {
          _people.addAll(result.people.where((p) => seen.add(p.id)));
          _hasMore = result.hasMore;
        });
      } else {
        final result = await client.searchPage(_submitted, page: _page);
        if (!mounted || generation != _generation) return;
        final seen = _items.map((i) => i.dramaId).toSet();
        setState(() {
          _items.addAll(result.items.where((i) => seen.add(i.dramaId)));
          _hasMore = result.hasMore;
          // searchPage 跳過淨 person 頁，同步實際頁數續載。
          _page = result.page;
        });
      }
    } catch (error) {
      if (mounted && generation == _generation) {
        if (!reset && _page > 1) _page--;
        setState(() => _error = error);
      }
    } finally {
      // 舊 generation 唔好熄新載入嘅 loading／觸發續載。
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || generation != _generation) return;
          // 作品頁空但 hasMore（person 佔頁）：冇得碌觸發
          // 續載，主動下一頁，唔好停喺「未找到作品」。
          if (_tab == 0 && _items.isEmpty && _hasMore && _error == null) {
            unawaited(_loadMore());
          } else {
            _maybeLoadMore();
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) => _TmdbBlurScope(
        enabled: _blurOn(widget.store),
        child: Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: Padding(
              padding: const EdgeInsets.only(right: 16),
              child: SearchField(
                hint: '搜索 TMDB 作品或演员',
                controller: _query,
                autofocus: true,
                onSubmitted: _submit,
                letterKeyboard: widget.store.televisionKeyboard,
              ),
            ),
          ),
          body: SafeArea(top: false, bottom: false, child: _body()),
        ),
      ),
    );
  }

  Widget _body() {
    if (_submitted.isEmpty) {
      return _emptyState(context, '输入片名或演员名搜索');
    }
    final empty = _tab == 1 ? _people.isEmpty : _items.isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(_inset(context), 4, _inset(context), 8),
          child: Row(
            spacing: 6,
            children: [
              for (final (tab, label) in [(0, '作品'), (1, '演员')])
                _glassChip(
                  label: label,
                  selected: _tab == tab,
                  onTap: () {
                    if (_tab == tab) return;
                    setState(() => _tab = tab);
                    _reload();
                  },
                ),
            ],
          ),
        ),
        Expanded(
          child: _error != null && empty
              ? _ErrorRetry(error: _error!, onRetry: _reload)
              : _loading && empty
              ? _skeleton(context)
              : empty
              ? _emptyState(context, _tab == 1 ? '未找到演员' : '未找到作品')
              : _tab == 1
              ? _peopleCollection(
                  context,
                  store: widget.store,
                  people: _people,
                  controller: _scroll,
                  footer: _footer(),
                )
              : _itemCollection(
                  context,
                  store: widget.store,
                  items: _items,
                  controller: _scroll,
                  footer: _footer(),
                ),
        ),
      ],
    );
  }

  Widget? _footer() => _loading
      ? const Padding(
          padding: EdgeInsets.all(16),
          child: Center(child: CircularProgressIndicator()),
        )
      : _error != null
      ? Padding(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: FilledButton(
              onPressed: () => unawaited(_loadMore()),
              child: Text(zh('重试')),
            ),
          ),
        )
      : null;
}

/// 詳情類型 chip 撳入嘅同類型列表（同日本AV tag 列表頁
/// 一致：AppBar 標題＋眼仔／直橫圖／網格列表，分頁網格）。
class TmdbGenrePage extends StatefulWidget {
  const TmdbGenrePage({
    super.key,
    required this.store,
    required this.mediaType,
    required this.genreId,
    required this.genreName,
  });
  final LocalStore store;
  final String mediaType;
  final int genreId;
  final String genreName;
  @override
  State<TmdbGenrePage> createState() => _TmdbGenrePageState();
}

class _TmdbGenrePageState extends State<TmdbGenrePage> {
  final _scroll = ScrollController();
  final _items = <TmdbItem>[];
  var _page = 1;
  var _hasMore = false;
  var _loading = false;
  var _generation = 0;
  Object? _error;

  String get _aspectKey => 'genre-${widget.mediaType}-${widget.genreId}';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_maybeLoadMore);
    _load(reset: true);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _maybeLoadMore() {
    if (!_scroll.hasClients || _loading || !_hasMore) return;
    final pos = _scroll.position;
    if (pos.pixels > pos.maxScrollExtent - 600) _loadMore();
  }

  Future<void> _reload() async {
    _generation++;
    _page = 1;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _items.clear();
    await _load(reset: true);
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore) return;
    _page++;
    await _load();
  }

  Future<void> _load({bool reset = false}) async {
    if (_loading && !reset) return;
    final generation = reset ? ++_generation : _generation;
    final page = _page;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _client(widget.store).discover(
        mediaType: widget.mediaType,
        page: page,
        genreId: '${widget.genreId}',
      );
      if (!mounted || generation != _generation) return;
      final seen = _items.map((i) => i.dramaId).toSet();
      setState(() {
        _items.addAll(result.items.where((i) => seen.add(i.dramaId)));
        _hasMore = result.hasMore;
      });
    } catch (error) {
      if (mounted && generation == _generation) {
        if (!reset && _page > 1) _page--;
        setState(() => _error = error);
      }
    } finally {
      // 舊 generation 唔好熄新載入嘅 loading／觸發續載。
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && generation == _generation) _maybeLoadMore();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final coverAspect = widget.store.coverCardAspectFor(
          _blurTabKey,
          _aspectKey,
        );
        return _TmdbBlurScope(
          enabled: _blurOn(widget.store),
          child: Scaffold(
            appBar: AppBar(
              title: Text(zhContent(widget.genreName)),
              actions: [
                _eyeButton(widget.store),
                CoverAspectToggle(
                  value: coverAspect,
                  onChanged: (mode) => unawaited(
                    widget.store
                        .setCoverCardAspectFor(_blurTabKey, _aspectKey, mode)
                        .catchError((Object _) {}),
                  ),
                ),
                CatalogDisplayToggle(
                  value: widget.store.catalogDisplayMode,
                  onChanged: (mode) => unawaited(
                    widget.store
                        .setCatalogDisplayMode(mode)
                        .catchError((Object _) {}),
                  ),
                ),
              ],
            ),
            body: _error != null && _items.isEmpty
                ? _ErrorRetry(error: _error!, onRetry: _reload)
                : _loading && _items.isEmpty
                ? _skeleton(context, coverAspect: coverAspect)
                : _items.isEmpty
                ? _emptyState(context, '暂无内容')
                : PullRefresh(
                    onRefresh: _reload,
                    child: _itemCollection(
                      context,
                      store: widget.store,
                      items: _items,
                      coverAspect: coverAspect,
                      displayMode: widget.store.catalogDisplayMode,
                      controller: _scroll,
                      footer: _loading
                          ? const Padding(
                              padding: EdgeInsets.all(16),
                              child: Center(child: CircularProgressIndicator()),
                            )
                          : _error != null
                          ? Padding(
                              padding: const EdgeInsets.all(16),
                              child: Center(
                                child: FilledButton(
                                  onPressed: () => unawaited(_loadMore()),
                                  child: Text(zh('重试')),
                                ),
                              ),
                            )
                          : null,
                    ),
                  ),
          ),
        );
      },
    );
  }
}

class TmdbDetailPage extends StatefulWidget {
  const TmdbDetailPage({super.key, required this.store, required this.item});
  final LocalStore store;
  final TmdbItem item;
  @override
  State<TmdbDetailPage> createState() => _TmdbDetailPageState();
}

class _TmdbDetailPageState extends State<TmdbDetailPage> {
  TmdbDetail? _detail;
  Object? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final detail = await _client(
        widget.store,
      ).detail(widget.item.mediaType, widget.item.id);
      // 舊收藏 category 自癒：詳情 genres 齊先回寫（genres
      // 空代表未知，唔好將「动漫」降返做「剧集」）。
      if (detail.item.genreIds.isNotEmpty) {
        unawaited(
          widget.store
              .healFavoriteCategory(
                detail.item.dramaId,
                detail.item.followCategory,
              )
              .catchError((Object _) {}),
        );
      }
      if (mounted) setState(() => _detail = detail);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Drama get _drama {
    // 詳情載完用詳情 item（genres 齊），收藏先分到動漫。
    final item = _detail?.item ?? widget.item;
    return Drama(
      id: item.dramaId,
      source: 'tmdb',
      title: item.title,
      cover: item.poster,
      category: item.followCategory,
      score: item.rating > 0 ? item.rating.toStringAsFixed(1) : '',
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = _detail?.item ?? widget.item;
    // 詳情排版對齊日本AV詳情：AppBar 眼仔／收藏／⇄、
    // padding 16,12,16,96、封面、預告掣、標題 titleMedium
    // w700、欄位 label/value 行、類型 ActionChip 可撳、
    // 演員圓頭像 Wrap。劇照 TMDB 詳情冇（只有 backdrop），
    // 唔扮有。
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) => _TmdbBlurScope(
        enabled: _blurOn(widget.store),
        child: Scaffold(
          appBar: AppBar(
            title: Text(zhContent(item.title)),
            actions: [
              _eyeButton(widget.store, bar: false),
              Builder(
                builder: (context) {
                  final saved = widget.store.isFavorite(item.dramaId);
                  return IconButton(
                    icon: Icon(
                      saved
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                    ),
                    tooltip: zh(saved ? '已收藏' : '收藏'),
                    onPressed: () =>
                        unawaited(widget.store.toggleFavorite(_drama)),
                  );
                },
              ),
              Builder(
                builder: (buttonContext) => IconButton(
                  icon: const Icon(Icons.swap_horiz_rounded),
                  tooltip: zh('搜索模组现有'),
                  onPressed: () => _openVersions(buttonContext, item),
                ),
              ),
            ],
          ),
          body: _error != null && _detail == null
              ? _ErrorRetry(error: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                  children: [
                    if (item.backdrop.isNotEmpty)
                      CappedAspectCover(
                        coverKey: const ValueKey('tmdb-detail-backdrop'),
                        aspectRatio: 16 / 9,
                        child: _poster(
                          context,
                          item.backdrop,
                          zhContent(item.title),
                        ),
                      )
                    else if (item.poster.isNotEmpty)
                      Center(
                        child: SizedBox(
                          width: 220,
                          child: AspectRatio(
                            aspectRatio: 2 / 3,
                            child: _poster(
                              context,
                              item.poster,
                              zhContent(item.title),
                            ),
                          ),
                        ),
                      ),
                    // 預告掣：videos 有 YouTube 預告 key 先出
                    // （探測先出掣），外部開 YouTube，唔係
                    // App 內播放；冇 key 收起，唔出死掣。
                    if ((_detail?.trailerKey ?? '').isNotEmpty) ...[
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: () => unawaited(() async {
                          var opened = false;
                          try {
                            opened = await launchUrl(
                              Uri.parse(
                                'https://www.youtube.com/watch?v=${_detail!.trailerKey}',
                              ),
                              mode: LaunchMode.externalApplication,
                            );
                          } catch (_) {}
                          if (!opened && context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(zh('无法打开预告片'))),
                            );
                          }
                        }()),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text(zh('预告片')),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Text(
                      zhContent(item.title),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (item.originalTitle.isNotEmpty &&
                        item.originalTitle != item.title)
                      Text(
                        zhContent(item.originalTitle),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    const SizedBox(height: 12),
                    for (final (label, value) in <(String, String)>[
                      if (item.date.isNotEmpty) ('上映', item.date),
                      if ((_detail?.runtime ?? 0) > 0)
                        (
                          item.mediaType == 'tv' ? '单集时长' : '时长',
                          '${_detail!.runtime} ${zh('分钟')}',
                        ),
                      if (item.rating > 0)
                        (
                          '评分',
                          'TMDB ${item.rating.toStringAsFixed(1)} (${item.votes})',
                        ),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 84,
                              child: Text(
                                zh(label),
                                style: TextStyle(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Expanded(child: Text(value)),
                          ],
                        ),
                      ),
                    if ((_detail?.seasonList ?? const []).isNotEmpty)
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => openPage<void>(
                          context,
                          (_) => TmdbSeasonsPage(
                            store: widget.store,
                            item: item,
                            seasons: _detail!.seasonList,
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 84,
                                child: Text(
                                  zh('季集'),
                                  style: TextStyle(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  // 特別篇唔計入季數，分開講，
                                  // 同季集列表行數對得返。
                                  '${_detail!.regularSeasons > 0 ? _detail!.regularSeasons : _detail!.seasons} ${zh('季')} · ${_detail!.episodes} ${zh('集')}'
                                  '${_detail!.hasSpecials ? ' · ${zh('特别篇')}${_detail!.specialEpisodes > 0 ? ' ${_detail!.specialEpisodes} ${zh('集')}' : ''}' : ''}',
                                ),
                              ),
                              const Icon(Icons.chevron_right_rounded, size: 20),
                            ],
                          ),
                        ),
                      ),
                    if ((_detail?.genres ?? const []).isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(
                        zh('类型'),
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final genre in _detail!.genres)
                            ActionChip(
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              visualDensity: VisualDensity.compact,
                              label: Text(zhContent(genre.name)),
                              onPressed: () => openPage<void>(
                                context,
                                (_) => TmdbGenrePage(
                                  store: widget.store,
                                  mediaType: item.mediaType,
                                  genreId: genre.id,
                                  genreName: genre.name,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (item.overview.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(
                        zh('简介'),
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(zhContent(item.overview)),
                    ],
                    if (_detail == null) ...[
                      const SizedBox(height: 24),
                      const Center(child: CircularProgressIndicator()),
                    ],
                    if ((_detail?.cast ?? const []).isNotEmpty)
                      _peopleSection(
                        context,
                        zh('演员'),
                        _detail!.cast,
                        (person) => zhContent(person.character),
                      ),
                    if ((_detail?.crew ?? const []).isNotEmpty)
                      _peopleSection(
                        context,
                        zh('演职员'),
                        _detail!.crew,
                        (person) => zh(switch (person.job) {
                          'Director' => '导演',
                          'Writer' || 'Screenplay' => '编剧',
                          'Story' => '故事',
                          'Novel' => '原著',
                          'Creator' => '主创',
                          _ => person.job,
                        }),
                      ),
                    if ((_detail?.related ?? const []).isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Text(
                        zh('相关作品'),
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      // 相關作品用返目錄格仔（shrinkWrap 入
                      // 詳情 ListView），唔再橫碌細卡。
                      _itemCollection(
                        context,
                        store: widget.store,
                        items: _detail!.related,
                        shrinkWrap: true,
                      ),
                    ],
                  ],
                ),
        ),
      ),
    );
  }

  /// 演員／演職員名單：圓頭像＋名＋角色或職位，撳入演員頁
  /// （同日本AV女優格一致；冇頭像顯示首字）。
  Widget _peopleSection(
    BuildContext context,
    String title,
    List<TmdbPerson> people,
    String Function(TmdbPerson) subtitle,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        Text(
          title,
          style: Theme.of(
            context,
          ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 16,
          runSpacing: 12,
          children: [
            for (final person in people)
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => openPage<void>(
                  context,
                  (_) => TmdbPersonPage(store: widget.store, person: person),
                ),
                child: SizedBox(
                  width: 84,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 60,
                        height: 60,
                        child: _avatar(
                          context,
                          person.avatar,
                          zhContent(person.name),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        zhContent(person.name),
                        maxLines: 2,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      if (subtitle(person).isNotEmpty)
                        Text(
                          subtitle(person),
                          maxLines: 1,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  /// ⇄ 跟日本AV／模組詳情一樣錨定掣下方彈出清單，
  /// 唔再用底部 sheet。
  void _openVersions(BuildContext buttonContext, TmdbItem item) {
    final button = buttonContext.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    final anchor = button == null || overlay == null
        ? const Rect.fromLTWH(0, kToolbarHeight, 48, 48)
        : Rect.fromPoints(
            button.localToGlobal(Offset.zero, ancestor: overlay),
            button.localToGlobal(
              button.size.bottomRight(Offset.zero),
              ancestor: overlay,
            ),
          );
    unawaited(
      Navigator.of(context).push<void>(
        _VersionsPopupRoute(
          anchor: anchor,
          builder: (_) => _ModuleVersionsSheet(store: widget.store, item: item),
        ),
      ),
    );
  }
}

class _VersionsPopupRoute extends PopupRoute<void> {
  _VersionsPopupRoute({required this.anchor, required this.builder});
  final Rect anchor;
  final WidgetBuilder builder;

  @override
  Color? get barrierColor => Colors.transparent;
  @override
  bool get barrierDismissible => true;
  @override
  String? get barrierLabel => zh('关闭搜索模组现有选单');
  @override
  Duration get transitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final size = MediaQuery.sizeOf(context);
    const menuWidth = 320.0;
    final width = menuWidth < size.width - 16 ? menuWidth : size.width - 16;
    final maxHeight = (size.height * 0.6).clamp(200.0, 480.0).toDouble();
    final left = (anchor.right - width)
        .clamp(8.0, size.width - width - 8 > 8 ? size.width - width - 8 : 8.0)
        .toDouble();
    var top = anchor.bottom + 4.0;
    if (top + 240.0 > size.height) {
      top = anchor.top - 4.0 - maxHeight;
      if (top < 8) top = 8;
    }
    return Stack(
      children: [
        Positioned(
          left: left,
          top: top,
          width: width,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: builder(context),
          ),
        ),
      ],
    );
  }
}

/// 所有季（含特別篇）：海報／年份／集數／評分／簡介，
/// 撳入該季集數頁。
class TmdbSeasonsPage extends StatelessWidget {
  const TmdbSeasonsPage({
    super.key,
    required this.store,
    required this.item,
    required this.seasons,
  });
  final LocalStore store;
  final TmdbItem item;
  final List<TmdbSeason> seasons;

  @override
  Widget build(BuildContext context) {
    return _TmdbBlurScope(
      enabled: _blurOn(store),
      child: Scaffold(
        appBar: AppBar(
          title: Text('${zhContent(item.title)} · ${zh('季集')}'),
          actions: [_eyeButton(store, bar: false)],
        ),
        body: ListView.separated(
          padding: EdgeInsets.fromLTRB(
            _inset(context),
            12,
            _inset(context),
            24,
          ),
          itemCount: seasons.length,
          separatorBuilder: (_, _) => const SizedBox(height: 12),
          itemBuilder: (context, index) {
            final season = seasons[index];
            final meta = [
              if (season.year.isNotEmpty) season.year,
              '${season.episodeCount} ${zh('集')}',
              if (season.rating > 0) 'TMDB ${season.rating.toStringAsFixed(1)}',
            ].join(' · ');
            return InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => openPage<void>(
                context,
                (_) => TmdbSeasonEpisodesPage(
                  store: store,
                  item: item,
                  season: season,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 72,
                    height: 108,
                    child: _poster(
                      context,
                      season.poster.isEmpty ? item.poster : season.poster,
                      zhContent(season.name),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          zhContent(season.name),
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          meta,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                        if (season.overview.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            zhContent(season.overview),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded, size: 20),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 一季所有集：劇照／集名／評分／日期／時長／簡介。
class TmdbSeasonEpisodesPage extends StatefulWidget {
  const TmdbSeasonEpisodesPage({
    super.key,
    required this.store,
    required this.item,
    required this.season,
  });
  final LocalStore store;
  final TmdbItem item;
  final TmdbSeason season;
  @override
  State<TmdbSeasonEpisodesPage> createState() => _TmdbSeasonEpisodesPageState();
}

class _TmdbSeasonEpisodesPageState extends State<TmdbSeasonEpisodesPage> {
  List<TmdbEpisode>? _episodes;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final episodes = await _client(
        widget.store,
      ).seasonEpisodes(widget.item.id, widget.season.number);
      if (mounted) setState(() => _episodes = episodes);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final season = widget.season;
    return _TmdbBlurScope(
      enabled: _blurOn(widget.store),
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            '${zhContent(widget.item.title)} · ${zhContent(season.name)}',
          ),
          actions: [_eyeButton(widget.store, bar: false)],
        ),
        body: _error != null
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(zh('加载失败')),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: _load, child: Text(zh('重试'))),
                  ],
                ),
              )
            : _episodes == null
            ? const Center(child: CircularProgressIndicator())
            : _episodes!.isEmpty
            ? Center(child: Text(zh('暂无集数资料')))
            : ListView.separated(
                padding: EdgeInsets.fromLTRB(
                  _inset(context),
                  12,
                  _inset(context),
                  24,
                ),
                itemCount: _episodes!.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (context, index) {
                  final episode = _episodes![index];
                  final meta = [
                    if (episode.rating > 0)
                      'TMDB ${episode.rating.toStringAsFixed(1)}',
                    if (episode.airDate.isNotEmpty) episode.airDate,
                    if (episode.runtime > 0) '${episode.runtime} ${zh('分钟')}',
                  ].join(' · ');
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 128,
                        height: 72,
                        child: _poster(
                          context,
                          episode.still,
                          '${episode.number}',
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${episode.number}. ${zhContent(episode.name)}',
                              style: Theme.of(context).textTheme.titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            if (meta.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                meta,
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                              ),
                            ],
                            if (episode.overview.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                zhContent(episode.overview),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
      ),
    );
  }
}

class TmdbPersonPage extends StatefulWidget {
  const TmdbPersonPage({super.key, required this.store, required this.person});
  final LocalStore store;
  final TmdbPerson person;
  @override
  State<TmdbPersonPage> createState() => _TmdbPersonPageState();
}

class _TmdbPersonPageState extends State<TmdbPersonPage> {
  TmdbPerson? _person;
  List<TmdbItem> _works = const [];
  Object? _error;
  String get _followId => 'tmdb:person:${widget.person.id}';
  bool get _following =>
      widget.store.actressFollows.any((f) => f.id == _followId);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final result = await _client(widget.store).person(widget.person.id);
      if (mounted) {
        setState(() {
          _person = result.person;
          _works = result.works;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final person = _person ?? widget.person;
    // 演員頁對齊日本AV女優頁：AppBar 淨名、緊湊 header
    // （細圓頭像＋名＋細追蹤掣一行）、簡介兩欄、作品標題
    // 之後成版作品格碌。追蹤入追劇頁 TMDB 格；TMDB 冇
    // 新作檢查，唔出 NEW 提示（唔扮有通知）。
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) => _TmdbBlurScope(
        enabled: _blurOn(widget.store),
        child: Scaffold(
          appBar: AppBar(title: Text(zhContent(person.name))),
          body: _error != null && _person == null
              ? _ErrorRetry(error: _error!, onRetry: _load)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 56,
                            height: 56,
                            child: _avatar(
                              context,
                              person.avatar,
                              zhContent(person.name),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              zhContent(person.name),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                              minimumSize: const Size(0, 32),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              textStyle: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            icon: Icon(
                              _following
                                  ? Icons.bookmark_rounded
                                  : Icons.bookmark_border_rounded,
                              size: 16,
                            ),
                            label: Text(zh(_following ? '已追踪' : '追踪')),
                            onPressed: () => unawaited(
                              widget.store.toggleActressFollow(
                                id: _followId,
                                name: person.name,
                                avatar: person.avatar,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (person.birthday.isNotEmpty ||
                        person.placeOfBirth.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (person.birthday.isNotEmpty)
                              Expanded(
                                child: _bioCell(context, '出生', person.birthday),
                              ),
                            if (person.birthday.isNotEmpty &&
                                person.placeOfBirth.isNotEmpty)
                              const SizedBox(width: 16),
                            if (person.placeOfBirth.isNotEmpty)
                              Expanded(
                                child: _bioCell(
                                  context,
                                  '出生地',
                                  zhContent(person.placeOfBirth),
                                ),
                              ),
                          ],
                        ),
                      ),
                    if (person.biography.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                        child: Text(
                          zhContent(person.biography),
                          maxLines: 6,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: Text(
                        zh('作品'),
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Expanded(
                      child: _person == null
                          ? _skeleton(context)
                          : _works.isEmpty
                          ? _emptyState(context, '没有作品资料')
                          : _itemCollection(
                              context,
                              store: widget.store,
                              items: _works,
                              coverAspect: widget.store.coverCardAspectFor(
                                _blurTabKey,
                                'people',
                              ),
                              displayMode: widget.store.catalogDisplayMode,
                            ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _bioCell(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '${zh(label)} ',
            style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
          ),
          TextSpan(text: value),
        ],
      ),
      style: theme.textTheme.bodySmall,
    );
  }
}

/// ⇄ 跨已安裝非成人模組搜同名作品：嚴格標題配對（正規化
/// 相等或包含），邊搜邊出，每源逾時，撳入模組詳情播放。
/// 排版／快取跟日本AV ⇄ 一致：320 錨定彈出、每行模組名
/// 粗體＋作品名副標題、結果本機 7 日快取、底刷新掣。
class _ModuleVersionsSheet extends StatefulWidget {
  const _ModuleVersionsSheet({required this.store, required this.item});
  final LocalStore store;
  final TmdbItem item;
  @override
  State<_ModuleVersionsSheet> createState() => _ModuleVersionsSheetState();
}

class _VersionRow {
  _VersionRow(this.site, this.drama, {this.episodeCount});
  final SourceSite site;
  final Drama drama;

  /// 劇集／動畫集數：開詳情數 chapters 懶補（跟短劇 ⇄
  /// 一樣唔信搜尋 item 自帶數字）；null 未補，-1 補唔到。
  int? episodeCount;
}

class _ModuleVersionsSheetState extends State<_ModuleVersionsSheet> {
  static final _cache = <String, List<_VersionRow>>{};

  final _results = <_VersionRow>[];
  var _searching = true;
  var _done = 0;
  var _total = 0;
  var _generation = 0;

  /// 今次搜尋係咪完整（冇站源出錯／嚟自快取）：部分結果
  /// 唔入 7 日快取，唔好缺咗嘅站源鎖死 7 日唔再查。
  var _complete = false;

  List<SourceSite> get _sources => widget.store.sources
      .where((site) => !site.adult && site.onlineSearch && !site.tabOnly)
      .toList();

  String _cacheKey(List<SourceSite> sources) {
    final fingerprints = [
      for (final site in sources) '${site.id}|${site.name}|${site.baseUrl}',
    ]..sort();
    return 'tmdbVersions:${widget.item.dramaId}|${fingerprints.join(',')}';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_search()));
  }

  Future<void> _search({bool force = false}) async {
    final generation = ++_generation;
    final repository = AppScope.of(context).repository;
    final sources = _sources;
    final cacheKey = _cacheKey(sources);
    if (!force) {
      var cached = _cache[cacheKey];
      if (cached == null) {
        final raw = widget.store.searchCache[cacheKey];
        if (raw is Map) {
          final at = raw['at'];
          final rows = raw['rows'];
          if (at is num &&
              DateTime.now().millisecondsSinceEpoch - at <
                  7 * 24 * 3600 * 1000 &&
              rows is List) {
            cached = <_VersionRow>[
              for (final row in rows)
                if (row is Map && row['drama'] is Map)
                  _VersionRow(
                    SourceSite.byId('${row['site'] ?? ''}'),
                    Drama.fromJson(
                      Map<String, dynamic>.from(row['drama'] as Map),
                    ),
                    episodeCount: tmdbCachedEpisodeCount(row['episodeCount']),
                  ),
            ].where((row) => row.site.available).toList();
            _cache[cacheKey] = cached;
          }
        }
      }
      if (cached != null) {
        _complete = true;
        setState(() {
          _results
            ..clear()
            ..addAll(cached!);
          _searching = false;
          _done = sources.length;
          _total = sources.length;
        });
        unawaited(_fillCounts(generation, cacheKey));
        return;
      }
    }
    _complete = false;
    setState(() {
      _results.clear();
      _searching = true;
      _done = 0;
      _total = sources.length;
    });
    final wanted = normalizeDramaTitle(widget.item.title);
    final wantedOriginal = normalizeDramaTitle(widget.item.originalTitle);
    var index = 0;
    var errors = 0;
    Future<void> worker() async {
      while (index < sources.length) {
        final site = sources[index++];
        try {
          // 同名作品可能唔喺搜尋第一頁：逐頁搵，上限同短劇 ⇄
          // 一致（sameTitleMaxSearchPages），唔淨查第一頁漏咗。
          final found = await collectSameTitleHits(
            fetch: (page) => repository.catalog(
              site.id,
              query: widget.item.title,
              page: page,
              lane: 'tmdb-versions',
            ),
            matches: (drama) => tmdbVersionTitleMatches(
              normalizeDramaTitle(drama.title),
              wanted,
              wantedOriginal,
            ),
            pagedSearch: site.pagedSearch,
          );
          if (!found.complete) errors++;
          if (mounted && generation == _generation && found.hits.isNotEmpty) {
            setState(() {
              for (final drama in found.hits) {
                _results.add(_VersionRow(site, drama));
              }
            });
          }
        } catch (_) {
          errors++;
        }
        if (mounted && generation == _generation) {
          setState(() => _done++);
        }
      }
    }

    await Future.wait([for (var i = 0; i < 5; i++) worker()]);
    if (!mounted || generation != _generation) return;
    _complete = errors == 0;
    if (_complete) {
      _persist(cacheKey);
    }
    setState(() => _searching = false);
    unawaited(_fillCounts(generation, cacheKey));
  }

  void _persist(String cacheKey) {
    _cache.remove(cacheKey);
    _cache[cacheKey] = List.of(_results);
    unawaited(
      widget.store.saveSearchCacheEntry(cacheKey, {
        'at': DateTime.now().millisecondsSinceEpoch,
        'rows': [
          for (final row in _results)
            {
              'site': row.site.id,
              'drama': row.drama.toJson(),
              // -1 補唔到唔入快取，下次開再試。
              if (row.episodeCount != null && row.episodeCount! >= 0)
                'episodeCount': row.episodeCount,
            },
        ],
      }),
    );
    while (_cache.length > 20) {
      _cache.remove(_cache.keys.first);
    }
  }

  /// 劇集／動畫（mediaType tv）懶補集數：並行 4 個開模組
  /// 詳情數 episodes，逐行更新，補完寫返 7 日快取。
  /// 電影唔補唔顯示。跟短劇 ⇄ fillCounts 同格式同逾時。
  Future<void> _fillCounts(int generation, String cacheKey) async {
    if (widget.item.mediaType != 'tv') return;
    final pending = [
      for (final row in _results)
        if (row.episodeCount == null) row,
    ];
    if (pending.isEmpty) return;
    final repository = AppScope.of(context).repository;
    var index = 0;
    Future<void> worker() async {
      while (index < pending.length) {
        final row = pending[index++];
        try {
          final detail = await repository
              .detail(row.drama)
              .timeout(const Duration(seconds: 60));
          row.episodeCount = detail.episodes.length;
        } catch (_) {
          row.episodeCount = -1;
        }
        if (mounted && generation == _generation) setState(() {});
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) worker()]);
    if (mounted && generation == _generation && _complete) {
      _persist(cacheKey);
    }
  }

  String _subtitle(_VersionRow row) {
    final title = zhContent(row.drama.title);
    if (widget.item.mediaType != 'tv') return title;
    final count = row.episodeCount;
    if (count == null) return '$title · ${zh('正在查询集数…')}';
    if (count < 0) return '$title · ${zh('集数未知')}';
    return '$title · ${zh('共 $count 集')}';
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = (MediaQuery.sizeOf(context).height * 0.6)
        .clamp(200.0, 480.0)
        .toDouble();
    return Material(
      elevation: 8,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  for (final row in _results)
                    ListTile(
                      key: ValueKey('${row.site.id}-${row.drama.id}'),
                      title: Text(
                        zhContent(row.site.displayName),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        _subtitle(row),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                      ),
                      onTap: () {
                        Navigator.of(context).pop();
                        openPage<void>(
                          context,
                          (_) =>
                              DetailPage(store: widget.store, drama: row.drama),
                        );
                      },
                    ),
                  if (_results.isEmpty && !_searching)
                    ListTile(title: Text(zh('模组中没有找到同名作品'))),
                  if (_searching)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      child: Row(
                        spacing: 10,
                        children: [
                          const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          Text(zh('正在搜索 $_done/$_total 个站源')),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.refresh_rounded, size: 20),
              title: Text(zh('刷新版本列表')),
              onTap: () => unawaited(_search(force: true)),
            ),
          ],
        ),
      ),
    );
  }
}

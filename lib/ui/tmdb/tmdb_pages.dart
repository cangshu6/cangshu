// TMDB 正常影視 tab（2.0.1 測試）：電影／劇集／動漫／演員／
// 排行榜，詳情預告、演員詳情、收藏、追蹤演員、⇄ 搜尋模組
// 現有、類型／年份／評分篩選。用戶自備 key（設定「演員資料」
// 現有 TMDB API Key 位），冇 key 出指引唔出死掣。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../local_store.dart';
import '../../models.dart';
import '../../same_title.dart';
import '../../tmdb.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_page.dart';
import '../shell/app_shell.dart';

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
  var _generation = 0;

  bool get _hasKey => widget.store.tmdbApiKey.trim().isNotEmpty;
  String get _mediaType => _section == 0 ? 'movie' : 'tv';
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
    _scroll.addListener(_maybeLoadMore);
    widget.store.addListener(_onStore);
    _reload();
  }

  void _onStore() {
    if (mounted) setState(() {});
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
    _page = 1;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _items.clear();
    _people.clear();
    await _load(reset: true);
    if (_section <= 2 && _hasKey) {
      try {
        final genres = await _client(widget.store).genres(_mediaType);
        if (mounted) setState(() => _genres = genres);
      } catch (_) {}
    }
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore) return;
    _page++;
    await _load();
  }

  Future<void> _load({bool reset = false}) async {
    if (!_hasKey || _loading) return;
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
        setState(() => _error = error);
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _maybeLoadMore();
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
    });
    _reload();
  }

  Future<void> _search() async {
    final controller = TextEditingController();
    final query = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zh('搜索影视')),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: zh('输入片名')),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: Text(zh('搜索')),
          ),
        ],
      ),
    );
    if (query == null || query.trim().isEmpty || !mounted) return;
    await openPage<void>(
      context,
      (_) => _TmdbSearchPage(store: widget.store, query: query.trim()),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasKey) return _NoKeyGuide(store: widget.store);
    final sections = ['电影', '剧集', '动漫', '演员', '排行榜'];
    return Scaffold(
      appBar: AppBar(
        title: Text(zh('影视')),
        actions: [
          IconButton(
            icon: const Icon(Icons.search_rounded),
            tooltip: zh('搜索'),
            onPressed: _search,
          ),
        ],
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                for (var i = 0; i < sections.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(zh(sections[i])),
                      selected: _section == i,
                      onSelected: (_) => _selectSection(i),
                    ),
                  ),
              ],
            ),
          ),
          if (_section != 3)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  for (var i = 0; i < _lists.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(zh(_lists[i].label)),
                        selected: !_filtering && _listIndex == i,
                        onSelected: (_) {
                          setState(() {
                            _listIndex = i;
                            _genreId = '';
                            _year = '';
                            _minRating = '';
                          });
                          _reload();
                        },
                      ),
                    ),
                ],
              ),
            ),
          if (_section <= 2) _filterBar(),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _filterBar() {
    final years = [
      for (var y = DateTime.now().year; y >= 1990; y--) '$y',
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          _filterChip(
            label: _genreId.isEmpty
                ? zh('类型')
                : zh(
                    _genres
                        .firstWhere(
                          (g) => '${g.id}' == _genreId,
                          orElse: () => (id: 0, name: '类型'),
                        )
                        .name,
                  ),
            options: [
              (value: '', label: zh('全部类型')),
              for (final g in _genres) (value: '${g.id}', label: zh(g.name)),
            ],
            onPick: (v) {
              setState(() => _genreId = v);
              _reload();
            },
          ),
          _filterChip(
            label: _year.isEmpty ? zh('年份') : _year,
            options: [
              (value: '', label: zh('全部年份')),
              for (final y in years) (value: y, label: y),
            ],
            onPick: (v) {
              setState(() => _year = v);
              _reload();
            },
          ),
          _filterChip(
            label: _minRating.isEmpty ? zh('评分') : '$_minRating+',
            options: [
              (value: '', label: zh('全部评分')),
              for (final r in ['9', '8', '7', '6'])
                (value: r, label: '$r+'),
            ],
            onPick: (v) {
              setState(() => _minRating = v);
              _reload();
            },
          ),
        ],
      ),
    );
  }

  Widget _filterChip({
    required String label,
    required List<({String value, String label})> options,
    required ValueChanged<String> onPick,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: PopupMenuButton<String>(
        onSelected: onPick,
        itemBuilder: (_) => [
          for (final option in options)
            PopupMenuItem(value: option.value, child: Text(option.label)),
        ],
        child: Chip(
          label: Text(label),
          avatar: const Icon(Icons.arrow_drop_down_rounded, size: 18),
        ),
      ),
    );
  }

  Widget _body() {
    if (_error != null && _items.isEmpty && _people.isEmpty) {
      return _ErrorRetry(error: _error!, onRetry: _reload);
    }
    if (_loading && _items.isEmpty && _people.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_section == 3) {
      return RefreshIndicator(
        onRefresh: _reload,
        child: GridView.builder(
          controller: _scroll,
          padding: const EdgeInsets.all(12),
          // 同電影／劇集格一致（180／0.55），唔好演員格自己一套。
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 180,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 0.55,
          ),
          itemCount: _people.length + (_loading ? 1 : 0),
          itemBuilder: (_, i) {
            if (i >= _people.length) {
              return const Center(child: CircularProgressIndicator());
            }
            return _PersonCard(
              person: _people[i],
              onTap: () => openPage<void>(
                context,
                (_) =>
                    TmdbPersonPage(store: widget.store, person: _people[i]),
              ),
            );
          },
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _reload,
      child: GridView.builder(
        controller: _scroll,
        padding: const EdgeInsets.all(12),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 180,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 0.55,
        ),
        itemCount: _items.length + (_loading ? 1 : 0),
        itemBuilder: (_, i) {
          if (i >= _items.length) {
            return const Center(child: CircularProgressIndicator());
          }
          final item = _items[i];
          return _ItemCard(
            item: item,
            rank: _section == 4 ? i + 1 : 0,
            onTap: () => openPage<void>(
              context,
              (_) => TmdbDetailPage(store: widget.store, item: item),
            ),
          );
        },
      ),
    );
  }
}

class _NoKeyGuide extends StatelessWidget {
  const _NoKeyGuide({required this.store});
  final LocalStore store;
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(zh('影视'))),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.movie_outlined, size: 56),
              const SizedBox(height: 16),
              Text(
                zh('设置 TMDB API Key 后即可使用影视排行榜与演员资料'),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                zh('在 themoviedb.org 免费注册后，于「设置 → 演员资料 → TMDB API Key」填入'),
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_errorText(error)),
          const SizedBox(height: 12),
          FilledButton(onPressed: onRetry, child: Text(zh('重试'))),
        ],
      ),
    );
  }
}

Widget _poster(String url, String title, {double radius = 12}) {
  return ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: url.isEmpty
        ? ColoredBox(
            color: Colors.white10,
            child: Center(
              child: Text(
                title.isEmpty ? '?' : title.characters.first,
                style: const TextStyle(fontSize: 32),
              ),
            ),
          )
        : Image.network(
            url,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => ColoredBox(
              color: Colors.white10,
              child: Center(
                child: Text(
                  title.isEmpty ? '?' : title.characters.first,
                  style: const TextStyle(fontSize: 32),
                ),
              ),
            ),
          ),
  );
}

class _ItemCard extends StatelessWidget {
  const _ItemCard({required this.item, required this.onTap, this.rank = 0});
  final TmdbItem item;
  final VoidCallback onTap;
  final int rank;
  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                _poster(item.poster, zh(item.title)),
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
            zh(item.title),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            [
              if (item.year.isNotEmpty) item.year,
              if (item.rating > 0) '★ ${item.rating.toStringAsFixed(1)}',
            ].join(' · '),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _PersonCard extends StatelessWidget {
  const _PersonCard({required this.person, required this.onTap});
  final TmdbPerson person;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: _poster(person.avatar, zh(person.name))),
          const SizedBox(height: 6),
          Text(
            zh(person.name),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (person.knownFor.isNotEmpty)
            Text(
              zh(person.knownFor),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }
}

class _TmdbSearchPage extends StatefulWidget {
  const _TmdbSearchPage({required this.store, required this.query});
  final LocalStore store;
  final String query;
  @override
  State<_TmdbSearchPage> createState() => _TmdbSearchPageState();
}

class _TmdbSearchPageState extends State<_TmdbSearchPage> {
  List<TmdbItem>? _items;
  Object? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await _client(widget.store).search(widget.query);
      if (mounted) setState(() => _items = items);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(zh(widget.query))),
      body: switch ((_items, _error)) {
        (_, final error?) => _ErrorRetry(error: error, onRetry: _load),
        (null, _) => const Center(child: CircularProgressIndicator()),
        (final List<TmdbItem> items, _) when items.isEmpty => Center(
          child: Text(zh('没有结果')),
        ),
        (final List<TmdbItem> items, _) => GridView.builder(
          padding: const EdgeInsets.all(12),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 180,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 0.55,
          ),
          itemCount: items.length,
          itemBuilder: (_, i) => _ItemCard(
            item: items[i],
            onTap: () => openPage<void>(
              context,
              (_) => TmdbDetailPage(store: widget.store, item: items[i]),
            ),
          ),
        ),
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
      if (mounted) setState(() => _detail = detail);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Drama get _drama => Drama(
    id: widget.item.dramaId,
    source: 'tmdb',
    title: widget.item.title,
    cover: widget.item.poster,
    category: widget.item.mediaType == 'movie' ? '电影' : '剧集',
    score: widget.item.rating > 0
        ? widget.item.rating.toStringAsFixed(1)
        : '',
  );

  @override
  Widget build(BuildContext context) {
    final item = _detail?.item ?? widget.item;
    final favorite = widget.store.isFavorite(item.dramaId);
    return Scaffold(
      appBar: AppBar(
        title: Text(zh(item.title)),
        actions: [
          IconButton(
            icon: const Icon(Icons.swap_horiz_rounded),
            tooltip: zh('搜索模组现有'),
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              builder: (_) =>
                  _ModuleVersionsSheet(store: widget.store, item: item),
            ),
          ),
          IconButton(
            icon: Icon(
              favorite ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
            ),
            tooltip: zh('收藏'),
            onPressed: () async {
              await widget.store.toggleFavorite(_drama);
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
      body: _error != null && _detail == null
          ? _ErrorRetry(error: _error!, onRetry: _load)
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (item.backdrop.isNotEmpty)
                  AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _poster(item.backdrop, zh(item.title)),
                        if ((_detail?.trailerKey ?? '').isNotEmpty)
                          Center(
                            child: IconButton.filled(
                              iconSize: 40,
                              icon: const Icon(Icons.play_arrow_rounded),
                              tooltip: zh('预告片'),
                              onPressed: () => launchUrl(
                                Uri.parse(
                                  'https://www.youtube.com/watch?v=${_detail!.trailerKey}',
                                ),
                                mode: LaunchMode.externalApplication,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                const SizedBox(height: 16),
                Text(
                  zh(item.title),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                if (item.originalTitle.isNotEmpty &&
                    item.originalTitle != item.title)
                  Text(zh(item.originalTitle)),
                const SizedBox(height: 8),
                Text(
                  [
                    if (item.year.isNotEmpty) item.year,
                    if ((_detail?.runtime ?? 0) > 0)
                      '${_detail!.runtime} ${zh('分钟')}',
                    if ((_detail?.seasons ?? 0) > 0)
                      '${_detail!.seasons} ${zh('季')} · ${_detail!.episodes} ${zh('集')}',
                    if (item.rating > 0)
                      'TMDB ${item.rating.toStringAsFixed(1)} (${item.votes})',
                  ].join(' · '),
                ),
                if ((_detail?.genres ?? const []).isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final genre in _detail!.genres)
                        Chip(label: Text(zh(genre))),
                    ],
                  ),
                ],
                if (item.overview.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(zh(item.overview)),
                ],
                if (_detail == null) ...[
                  const SizedBox(height: 24),
                  const Center(child: CircularProgressIndicator()),
                ],
                if ((_detail?.cast ?? const []).isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Text(
                    zh('演员'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 170,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _detail!.cast.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (_, i) {
                        final person = _detail!.cast[i];
                        return SizedBox(
                          width: 100,
                          child: _PersonCard(
                            person: TmdbPerson(
                              id: person.id,
                              name: person.name,
                              avatar: person.avatar,
                              knownFor: person.character,
                            ),
                            onTap: () => openPage<void>(
                              context,
                              (_) => TmdbPersonPage(
                                store: widget.store,
                                person: person,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
                if ((_detail?.related ?? const []).isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Text(
                    zh('相关作品'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 230,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _detail!.related.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (_, i) {
                        final related = _detail!.related[i];
                        return SizedBox(
                          width: 130,
                          child: _ItemCard(
                            item: related,
                            onTap: () => openPage<void>(
                              context,
                              (_) => TmdbDetailPage(
                                store: widget.store,
                                item: related,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ],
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
    return Scaffold(
      appBar: AppBar(
        title: Text(zh(person.name)),
        actions: [
          IconButton(
            icon: Icon(
              _following
                  ? Icons.person_rounded
                  : Icons.person_add_alt_rounded,
            ),
            tooltip: zh(_following ? '已追踪' : '追踪演员'),
            onPressed: () async {
              await widget.store.toggleActressFollow(
                id: _followId,
                name: person.name,
                avatar: person.avatar,
              );
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
      body: _error != null && _person == null
          ? _ErrorRetry(error: _error!, onRetry: _load)
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 120,
                      height: 170,
                      child: _poster(person.avatar, zh(person.name)),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            zh(person.name),
                            style: Theme.of(context).textTheme.headlineSmall,
                          ),
                          if (person.birthday.isNotEmpty)
                            Text('${zh('出生')} ${person.birthday}'),
                          if (person.placeOfBirth.isNotEmpty)
                            Text(zh(person.placeOfBirth)),
                        ],
                      ),
                    ),
                  ],
                ),
                if (person.biography.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text(zh(person.biography)),
                ],
                const SizedBox(height: 20),
                Text(
                  zh('作品'),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                if (_person == null)
                  const Center(child: CircularProgressIndicator())
                else if (_works.isEmpty)
                  Text(zh('没有作品资料'))
                else
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 180,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 0.55,
                        ),
                    itemCount: _works.length,
                    itemBuilder: (_, i) => _ItemCard(
                      item: _works[i],
                      onTap: () => openPage<void>(
                        context,
                        (_) => TmdbDetailPage(
                          store: widget.store,
                          item: _works[i],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

/// ⇄ 跨已安裝非成人模組搜同名作品：嚴格標題配對（正規化相等
/// 或包含），邊搜邊出，每源逾時，撳入模組詳情播放。
class _ModuleVersionsSheet extends StatefulWidget {
  const _ModuleVersionsSheet({required this.store, required this.item});
  final LocalStore store;
  final TmdbItem item;
  @override
  State<_ModuleVersionsSheet> createState() => _ModuleVersionsSheetState();
}

class _ModuleVersionsSheetState extends State<_ModuleVersionsSheet> {
  final _results = <({SourceSite site, Drama drama})>[];
  var _searching = true;
  var _done = 0;
  var _total = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _search());
  }

  Future<void> _search() async {
    final repository = AppScope.of(context).repository;
    final sources = widget.store.sources
        .where((site) => !site.adult && site.onlineSearch && !site.tabOnly)
        .toList();
    setState(() => _total = sources.length);
    final wanted = normalizeDramaTitle(widget.item.title);
    final wantedOriginal = normalizeDramaTitle(widget.item.originalTitle);
    var index = 0;
    Future<void> worker() async {
      while (index < sources.length) {
        final site = sources[index++];
        try {
          final page = await repository
              .catalog(
                site.id,
                query: widget.item.title,
                page: 1,
                lane: 'tmdb-versions',
              )
              .timeout(const Duration(seconds: 12));
          final hits = page.items.where((drama) {
            final title = normalizeDramaTitle(drama.title);
            return title.isNotEmpty &&
                (title == wanted ||
                    (wantedOriginal.isNotEmpty && title == wantedOriginal) ||
                    title.contains(wanted));
          });
          if (mounted && hits.isNotEmpty) {
            setState(() {
              for (final drama in hits) {
                _results.add((site: site, drama: drama));
              }
            });
          }
        } catch (_) {}
        if (mounted) setState(() => _done++);
      }
    }

    await Future.wait([for (var i = 0; i < 5; i++) worker()]);
    if (mounted) setState(() => _searching = false);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              zh('搜索模组现有'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            if (_searching)
              Text('${zh('正在搜索')} $_done/$_total')
            else if (_results.isEmpty)
              Text(zh('模组中没有找到同名作品')),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _results.length,
                itemBuilder: (_, i) {
                  final row = _results[i];
                  return ListTile(
                    title: Text(zh(row.drama.title)),
                    subtitle: Text(zh(row.site.name)),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () {
                      Navigator.pop(context);
                      openPage<void>(
                        context,
                        (_) =>
                            DetailPage(store: widget.store, drama: row.drama),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

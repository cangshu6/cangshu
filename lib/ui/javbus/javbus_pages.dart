import 'dart:async';

import 'package:flutter/material.dart';

import '../../cast_avatar.dart';
import '../../javbus.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../shell/app_shell.dart';
import '../widgets/bar_button.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/cover_image.dart';
import '../widgets/page_header.dart';
import '../widgets/drama_grid.dart';
import '../widgets/glass.dart';
import '../widgets/focus_ring.dart';
import '../widgets/search_field.dart';

/// 日本AV（JavBus 內建源）全部畫面：tab 根頁（番號有碼／無碼／
/// 女優）、tag 作品列表、番號詳情（⇄ 跨模組同番號）、女優詳情
/// （簡介＋作品＋追蹤）、tab 內搜尋、追劇頁女優格。
/// 可見門檻由呼叫方把關（贊助＋非綠色，見 javbusVisible）；
/// 呢度再兜底一次，門檻唔過顯示空狀態唔載入內容。

/// 日本AV頁面左右 inset，同模組目錄／網格一致。
double _inset(BuildContext context) => switch (AppScope.formFactorOf(context)) {
  FormFactor.phone => 16.0,
  FormFactor.pad || FormFactor.window => 24.0,
  FormFactor.television => televisionInset,
};

bool javbusGateOpen(LocalStore store) => javbusVisible(
  sponsored: store.syncState.sponsored,
  showAdultContent: store.showAdultContent,
);

Drama _actressDrama(String id, String name, String avatar) => Drama(
  id: '$javbusSourceId:actress:$id',
  source: javbusSourceId,
  sourceId: 'actress:$id',
  title: name,
  cover: avatar,
);

String _actressIdOf(Drama drama) => drama.sourceId.startsWith('actress:')
    ? drama.sourceId.substring('actress:'.length)
    : '';

bool _isActress(Drama drama) => _actressIdOf(drama).isNotEmpty;

void openJavbusDrama(BuildContext context, LocalStore store, Drama drama) {
  if (_isActress(drama)) {
    openPage<void>(
      context,
      (_) => JavbusActressPage(
        store: store,
        actressId: _actressIdOf(drama),
        name: drama.title,
        avatar: drama.cover,
      ),
    );
  } else {
    openPage<void>(
      context,
      (_) => JavbusDetailPage(store: store, drama: drama),
    );
  }
}

// ---- 新作檢查（節流，開追劇頁／日本AV頁／啟動後觸發）----

DateTime? _lastActressCheck;

Future<void> maybeCheckActressUpdates(
  BuildContext context,
  LocalStore store, {
  bool force = false,
}) async {
  if (!javbusGateOpen(store)) return;
  final follows = store.actressFollows;
  if (follows.isEmpty) return;
  final now = DateTime.now();
  if (!force &&
      _lastActressCheck != null &&
      now.difference(_lastActressCheck!) < const Duration(minutes: 30)) {
    return;
  }
  _lastActressCheck = now;
  final repository = AppScope.of(context).repository;
  var updated = follows;
  var changed = false;
  for (final follow in follows) {
    try {
      final page = await repository
          .catalog(javbusSourceId, category: 'star:${follow.id}', page: 1)
          .timeout(const Duration(seconds: 20));
      final slugs = [
        for (final item in page.items)
          if (item.sourceId.isNotEmpty) item.sourceId,
      ];
      final next = applyActressCheck(
        follow,
        slugs,
        nowMs: now.millisecondsSinceEpoch,
      );
      if (next.newSlugs.length != follow.newSlugs.length ||
          !follow.baselineDone) {
        changed = true;
      }
      updated = [for (final row in updated) row.id == follow.id ? next : row];
    } catch (_) {
      // 個別女優查唔到唔阻其他，下一輪再試。
    }
  }
  if (changed) await store.setActressFollows(updated);
}

// ---- 通用分頁網格 ----

class _PagedGrid extends StatefulWidget {
  const _PagedGrid({
    super.key,
    required this.store,
    required this.load,
    required this.actresses,
    this.emptyText = '暂无内容',
  });
  final LocalStore store;
  final Future<CatalogPage> Function(int page) load;
  final bool actresses;
  final String emptyText;

  @override
  State<_PagedGrid> createState() => _PagedGridState();
}

class _PagedGridState extends State<_PagedGrid> {
  final _items = <Drama>[];
  final _scroll = ScrollController();
  var _page = 0;
  var _hasMore = true;
  var _loading = false;
  var _duplicateStreak = 0;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 600) {
        unawaited(_loadMore());
      }
    });
    unawaited(_loadMore());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore) return;
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final result = await widget.load(_page + 1);
      if (!mounted) return;
      var added = 0;
      setState(() {
        // 成功先食頁碼；失敗唔郁 _page，重試攞返同一頁。
        _page++;
        final seen = {for (final item in _items) item.id};
        final fresh = result.items.where((item) => seen.add(item.id)).toList();
        added = fresh.length;
        _items.addAll(fresh);
        // 空頁即停；重複頁（去重後 0 新增）連續 3 頁都停，
        // 唔好無限碌同一頁。
        _duplicateStreak = added == 0 && result.items.isNotEmpty
            ? _duplicateStreak + 1
            : 0;
        _hasMore =
            result.hasMore && result.items.isNotEmpty && _duplicateStreak < 3;
        _loading = false;
      });
      // 重複頁/內容未填滿畫面嗰陣 scroll 唔會再觸發（已經喺底），
      // 主動續載下一頁，唔好停喺轉圈。
      if (_hasMore && added == 0) {
        unawaited(_loadMore());
      } else if (_hasMore) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          if (_scroll.position.maxScrollExtent <= 0) {
            unawaited(_loadMore());
          }
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty && _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(zh(_error.isEmpty ? widget.emptyText : '载入失败')),
              if (_error.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  zh(_error),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () => unawaited(_loadMore()),
                  child: Text(zh('重试')),
                ),
              ],
            ],
          ),
        ),
      );
    }
    // 網格密度同模組目錄頁一致：番號列表直接用 dramaGridDelegate
    // 嘅欄數／間距（手機直圖 3 欄、pad／window 按卡闊約 168–170
    // 響應式加欄、TV 約 124），inset 亦跟目錄頁（手機 16、
    // pad／window 24、TV televisionInset）。mainAxisExtent 按
    // 本頁卡片文字（番號＋日期＋tag 三行）另計，封面同卡闊。
    // 女優頭像格密啲：按約 96 卡闊響應式，唔寫死欄數。
    return LayoutBuilder(
      builder: (context, constraints) {
        final form = AppScope.formFactorOf(context);
        final inset = _inset(context);
        final width = constraints.maxWidth - inset * 2;
        final SliverGridDelegate delegate;
        if (widget.actresses) {
          final target = form == FormFactor.television ? 128.0 : 96.0;
          final columns = (width / target).floor().clamp(
            form == FormFactor.phone ? 3 : 4,
            form == FormFactor.phone ? 5 : 14,
          );
          final tile = (width - (columns - 1) * 12) / columns;
          delegate = SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: 12,
            mainAxisSpacing: 16,
            // 圓頭像（卡闊）＋名一行＋tag 一行。
            mainAxisExtent: tile + 54,
          );
        } else {
          final base =
              dramaGridDelegate(context, width)
                  as SliverGridDelegateWithFixedCrossAxisCount;
          final tile = dramaTileWidth(context, width);
          final scaler = MediaQuery.textScalerOf(context);
          delegate = SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: base.crossAxisCount,
            crossAxisSpacing: base.crossAxisSpacing,
            mainAxisSpacing: base.mainAxisSpacing,
            mainAxisExtent:
                tile * 3 / 2 + 6 + scaler.scale(20) + scaler.scale(16) * 2,
          );
        }
        return GridView.builder(
          controller: _scroll,
          padding: EdgeInsets.fromLTRB(inset, 12, inset, 96),
          gridDelegate: delegate,
          itemCount:
              _items.length +
              (_loading || _hasMore || _error.isNotEmpty ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= _items.length) {
              // 載入失敗出重試掣，唔好無限轉圈（之前失敗後 footer
              // 照出 spinner、scroll 又唔再觸發，成版卡死）。
              if (!_loading && _error.isNotEmpty) {
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(zh('载入失败')),
                      const SizedBox(height: 8),
                      FilledButton(
                        onPressed: () => unawaited(_loadMore()),
                        child: Text(zh('重试')),
                      ),
                    ],
                  ),
                );
              }
              return const Center(child: CircularProgressIndicator());
            }
            final drama = _items[index];
            return _JavbusCard(
              store: widget.store,
              drama: drama,
              actress: widget.actresses,
            );
          },
        );
      },
    );
  }
}

class _JavbusCard extends StatelessWidget {
  const _JavbusCard({
    required this.store,
    required this.drama,
    required this.actress,
  });
  final LocalStore store;
  final Drama drama;
  final bool actress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => openJavbusDrama(context, store, drama),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: actress
                ? Center(
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: ClipOval(
                        child: DramaCover(
                          drama: drama,
                          radius: 999,
                          details: false,
                        ),
                      ),
                    ),
                  )
                : AspectRatio(
                    aspectRatio: 2 / 3,
                    child: DramaCover(drama: drama, details: false),
                  ),
          ),
          const SizedBox(height: 6),
          Text(
            zhContent(
              actress
                  ? drama.title
                  : drama.remark.isNotEmpty
                  ? drama.remark
                  : drama.title,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (!actress && drama.onlineDate.isNotEmpty)
            Text(
              drama.onlineDate,
              maxLines: 1,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          if (drama.tags.isNotEmpty)
            Text(
              zhContent(drama.tags.join(' · ')),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
        ],
      ),
    );
  }
}

// ---- tab 根頁 ----

class JavbusPage extends StatefulWidget {
  const JavbusPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<JavbusPage> createState() => _JavbusPageState();
}

class _JavbusPageState extends State<JavbusPage> {
  var _section = 0; // 0 番號 1 女優 2 排行榜
  var _kind = JavbusListKind.censored;
  var _sort = JavbusSort.releaseDate;
  var _subtitles = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(maybeCheckActressUpdates(context, widget.store));
    });
  }

  Widget _filterChip(
    BuildContext context, {
    required Key key,
    required String label,
    required bool selected,
    required bool enabled,
    required String disabledHint,
    required VoidCallback onTap,
  }) {
    return FocusRing(
      radius: 999,
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: GlassChip(
          key: key,
          label: zh(label),
          selected: selected,
          onTap: enabled
              ? onTap
              : () => ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(zh(disabledHint)))),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!javbusGateOpen(widget.store)) {
      return Scaffold(body: Center(child: Text(zh('暂无内容'))));
    }
    final repository = AppScope.of(context).repository;
    // 頂部跟模組目錄同款：PageHeader 大標題＋右邊圓形 BarButton，
    // 下面 CategoryTabs 分類 chips 橫碌（連左右箭咀同選單掣），
    // 唔再用 segmented。
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PageHeader(
              title: '日本AV',
              actions: [
                BarButton(
                  icon: Icons.search_rounded,
                  tooltip: zh('搜索'),
                  onPressed: () => openPage<void>(
                    context,
                    (_) => JavbusSearchPage(store: widget.store),
                  ),
                ),
              ],
            ),
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: AppScope.formFactorOf(context) == FormFactor.phone
                    ? 0
                    : _inset(context),
              ),
              child: CategoryTabs<int>(
                options: [
                  ChoiceOption(0, zh('番号')),
                  ChoiceOption(1, zh('女优')),
                  ChoiceOption(2, zh('排行榜')),
                ],
                selected: _section,
                onSelected: (value) => setState(() => _section = value),
              ),
            ),
            if (_section == 0) ...[
              Padding(
                padding: EdgeInsets.fromLTRB(
                  _inset(context),
                  0,
                  _inset(context),
                  8,
                ),
                // 番號分類 tab 跟 JavDB：有碼／無碼／FC2（唔要歐美）。
                // FC2 無公開列表（JavDB 登入牆）segment 停用。
                child: Row(
                  spacing: 6,
                  children: [
                    for (final (kind, label) in [
                      (JavbusListKind.censored, '有码'),
                      (JavbusListKind.uncensored, '无码'),
                      (JavbusListKind.fc2, 'FC2'),
                    ])
                      _filterChip(
                        context,
                        key: ValueKey('javbus-kind-${kind.name}'),
                        label: label,
                        selected: _kind == kind,
                        enabled: kind != JavbusListKind.fc2,
                        disabledHint: 'FC2 列表需要登入，暂时无法读取',
                        onTap: () => setState(() {
                          _kind = kind;
                          if (!javbusFilterSupported(kind)) {
                            _sort = JavbusSort.releaseDate;
                            _subtitles = false;
                          }
                        }),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  _inset(context),
                  0,
                  _inset(context),
                  8,
                ),
                // filter chips：排序發布日期／熱播＋含字幕。無碼行
                // JavBus 後備唔支援，chip 停用提示；含字幕同熱播互斥。
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    spacing: 6,
                    children: [
                      for (final (sort, label) in [
                        (JavbusSort.releaseDate, '发布日期'),
                        (JavbusSort.hot, '热播'),
                      ])
                        _filterChip(
                          context,
                          key: ValueKey('javbus-sort-${sort.name}'),
                          label: label,
                          selected: _sort == sort,
                          enabled: javbusFilterSupported(_kind),
                          disabledHint: '无码列表不支持此筛选',
                          onTap: () => setState(() {
                            _sort = sort;
                            if (sort == JavbusSort.hot) _subtitles = false;
                          }),
                        ),
                      _filterChip(
                        context,
                        key: const ValueKey('javbus-subtitles'),
                        label: '含字幕',
                        selected: _subtitles,
                        enabled: javbusFilterSupported(_kind),
                        disabledHint: '无码列表不支持此筛选',
                        onTap: () => setState(() {
                          _subtitles = !_subtitles;
                          if (_subtitles) _sort = JavbusSort.releaseDate;
                        }),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            if (_section == 2)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  _inset(context),
                  0,
                  _inset(context),
                  8,
                ),
                // 排行榜跟 JavDB（唔要歐美）：熱播／TOP250／有碼／
                // 無碼／FC2。實測只有有碼日榜公開，其餘要登入/403，
                // chip 停用提示，唔俾撳入死路。
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    spacing: 8,
                    children: [
                      for (final (label, enabled) in [
                        ('热播', false),
                        ('TOP250', false),
                        ('有码', true),
                        ('无码', false),
                        ('FC2', false),
                      ])
                        _filterChip(
                          context,
                          key: ValueKey('javbus-rank-$label'),
                          label: label,
                          selected: enabled,
                          enabled: enabled,
                          disabledHint: '此排行榜需要登入，暂时无法读取',
                          onTap: () {},
                        ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: _section == 2
                  ? _PagedGrid(
                      key: const ValueKey('javbus-rank-censored'),
                      store: widget.store,
                      actresses: false,
                      load: (page) => repository.catalog(
                        javbusSourceId,
                        category: javbusRankCensoredCategory,
                        page: page,
                      ),
                    )
                  : _section == 1
                  ? _PagedGrid(
                      key: const ValueKey('javbus-actresses'),
                      store: widget.store,
                      actresses: true,
                      load: (page) => repository.catalog(
                        javbusSourceId,
                        category: 'actresses',
                        page: page,
                      ),
                    )
                  : _PagedGrid(
                      key: ValueKey(
                        'javbus-${javbusCatalogCategory(_kind, sort: _sort, subtitles: _subtitles)}',
                      ),
                      store: widget.store,
                      actresses: false,
                      load: (page) => repository.catalog(
                        javbusSourceId,
                        category: javbusCatalogCategory(
                          _kind,
                          sort: _sort,
                          subtitles: _subtitles,
                        ),
                        page: page,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// tag／女優作品列表頁（標題顯示 tag 名）。
class JavbusCatalogPage extends StatelessWidget {
  const JavbusCatalogPage({
    super.key,
    required this.store,
    required this.category,
    required this.title,
  });
  final LocalStore store;
  final String category;
  final String title;

  @override
  Widget build(BuildContext context) {
    final repository = AppScope.of(context).repository;
    return Scaffold(
      appBar: AppBar(title: Text(zhContent(title))),
      body: _PagedGrid(
        store: store,
        actresses: false,
        load: (page) =>
            repository.catalog(javbusSourceId, category: category, page: page),
      ),
    );
  }
}

// ---- 番號詳情 ----

class JavbusDetailPage extends StatefulWidget {
  const JavbusDetailPage({super.key, required this.store, required this.drama});
  final LocalStore store;
  final Drama drama;

  @override
  State<JavbusDetailPage> createState() => _JavbusDetailPageState();
}

class _JavbusDetailPageState extends State<JavbusDetailPage> {
  DramaDetail? _detail;
  String _error = '';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final detail = await AppScope.of(context).repository.detail(widget.drama);
      if (mounted) setState(() => _detail = detail);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final drama = detail?.drama ?? widget.drama;
    final code = drama.remark.isNotEmpty ? drama.remark : widget.drama.remark;
    return Scaffold(
      appBar: AppBar(
        title: Text(zhContent(code.isEmpty ? drama.title : code)),
        actions: [
          if (code.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.swap_horiz_rounded),
              tooltip: zh('同番号版本'),
              onPressed: () => _openVersions(context, code),
            ),
        ],
      ),
      body: detail == null
          ? Center(
              child: _error.isEmpty
                  ? const CircularProgressIndicator()
                  : Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(zh('载入失败')),
                          const SizedBox(height: 8),
                          // 顯示錯誤原文（網絡／驗證／內容／權益），
                          // 唔好淨係「載入失敗」令用戶唔知咩事。
                          Text(
                            zh(_error),
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                          ),
                          const SizedBox(height: 12),
                          FilledButton(
                            onPressed: () {
                              setState(() => _error = '');
                              unawaited(_load());
                            },
                            child: Text(zh('重试')),
                          ),
                        ],
                      ),
                    ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
              children: [
                AspectRatio(
                  aspectRatio: 800 / 536,
                  child: DramaCover(drama: drama, details: false),
                ),
                const SizedBox(height: 14),
                Text(
                  zhContent(drama.title),
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                for (final row in parseJavbusDescription(drama.description))
                  if (row.value.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (row.label.isNotEmpty)
                            SizedBox(
                              width: 84,
                              child: Text(
                                zhContent(row.label),
                                style: TextStyle(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          Expanded(child: Text(zhContent(row.value))),
                        ],
                      ),
                    ),
                ..._refSections(context, drama),
                if (detail.cast.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text(
                    zh('演员'),
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 16,
                    runSpacing: 12,
                    children: [
                      for (final member in detail.cast)
                        InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: member.actor.isEmpty
                              ? null
                              : () => openPage<void>(
                                  context,
                                  (_) => JavbusActressPage(
                                    store: widget.store,
                                    actressId: member.actor,
                                    name: member.name,
                                    avatar: member.avatar,
                                  ),
                                ),
                          child: SizedBox(
                            width: 72,
                            child: Column(
                              children: [
                                SizedBox(
                                  width: 60,
                                  height: 60,
                                  child: ClipOval(
                                    child: DramaCover(
                                      drama: _actressDrama(
                                        member.actor,
                                        member.name,
                                        member.avatar,
                                      ),
                                      radius: 999,
                                      details: false,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  zhContent(member.name),
                                  maxLines: 2,
                                  textAlign: TextAlign.center,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
    );
  }

  List<Widget> _refSections(BuildContext context, Drama drama) {
    final refs = javbusRefs(drama.tags);
    if (refs.isEmpty) return const [];
    const labels = {
      'genre': '类别',
      'uncensored-genre': '类别',
      'studio': '制作商',
      'uncensored-studio': '制作商',
      'label': '发行商',
      'uncensored-label': '发行商',
      'series': '系列',
      'uncensored-series': '系列',
      'director': '导演',
      'uncensored-director': '导演',
    };
    final kinds = <String>[];
    for (final ref in refs) {
      if (!kinds.contains(ref.kind)) kinds.add(ref.kind);
    }
    return [
      for (final kind in kinds) ...[
        const SizedBox(height: 14),
        Text(
          zh(labels[kind] ?? kind),
          style: Theme.of(
            context,
          ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final ref in refs.where((row) => row.kind == kind))
              ActionChip(
                label: Text(zhContent(ref.name)),
                onPressed: ref.category == null
                    ? null
                    : () => openPage<void>(
                        context,
                        (_) => JavbusCatalogPage(
                          store: widget.store,
                          category: ref.category!,
                          title: ref.name,
                        ),
                      ),
              ),
          ],
        ),
      ],
    ];
  }

  void _openVersions(BuildContext context, String code) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _CodeVersionsSheet(store: widget.store, code: code),
    );
  }
}

/// ⇄ 跨已安裝成人可搜尋模組搜同番號：邊搜邊出、每源逾時、
/// 嚴格配對、顯示模組名＋版本 badges、唔顯示集數。
class _CodeVersionsSheet extends StatefulWidget {
  const _CodeVersionsSheet({required this.store, required this.code});
  final LocalStore store;
  final String code;

  @override
  State<_CodeVersionsSheet> createState() => _CodeVersionsSheetState();
}

class _CodeVersionsSheetState extends State<_CodeVersionsSheet> {
  final _results = <({SourceSite site, Drama drama})>[];
  var _searching = true;
  var _doneSources = 0;
  var _totalSources = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_search()));
  }

  Future<void> _search() async {
    final repository = AppScope.of(context).repository;
    final sources = widget.store.sources
        .where(
          (site) =>
              site.adult &&
              site.onlineSearch &&
              !site.tabOnly &&
              site.id != javbusSourceId,
        )
        .toList();
    setState(() => _totalSources = sources.length);
    var index = 0;
    Future<void> worker() async {
      while (index < sources.length) {
        final site = sources[index++];
        try {
          final page = await repository
              .catalog(site.id, query: widget.code, page: 1)
              .timeout(const Duration(seconds: 12));
          final hits = page.items.where(
            (drama) => dramaMatchesCode(drama, widget.code),
          );
          if (mounted && hits.isNotEmpty) {
            setState(() {
              for (final drama in hits) {
                _results.add((site: site, drama: drama));
              }
            });
          }
        } catch (_) {
          // 單源逾時／出錯唔阻其他源。
        }
        if (mounted) setState(() => _doneSources++);
      }
    }

    await Future.wait([for (var i = 0; i < 5; i++) worker()]);
    if (mounted) setState(() => _searching = false);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.75,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text(
                zh('同番号版本 · ${widget.code}'),
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            if (_searching)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      zh('正在搜索 $_doneSources/$_totalSources 个站源'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            Flexible(
              child: _results.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        zh(_searching ? '正在搜索…' : '未找到同番号版本'),
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: _results.length,
                      itemBuilder: (context, index) {
                        final row = _results[index];
                        return ListTile(
                          leading: SizedBox(
                            width: 44,
                            height: 60,
                            child: DramaCover(drama: row.drama, details: false),
                          ),
                          title: Text(
                            zhContent(row.site.displayName),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Wrap(
                            spacing: 6,
                            children: [
                              for (final label in versionBadgeLabels(row.drama))
                                Chip(
                                  label: Text(zhContent(label)),
                                  visualDensity: VisualDensity.compact,
                                ),
                            ],
                          ),
                          onTap: () {
                            Navigator.of(context).pop();
                            openPage<void>(
                              context,
                              (_) => DetailPage(
                                store: widget.store,
                                drama: row.drama,
                              ),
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

// ---- 女優詳情 ----

class JavbusActressPage extends StatefulWidget {
  const JavbusActressPage({
    super.key,
    required this.store,
    required this.actressId,
    required this.name,
    this.avatar = '',
  });
  final LocalStore store;
  final String actressId;
  final String name;
  final String avatar;

  @override
  State<JavbusActressPage> createState() => _JavbusActressPageState();
}

class _JavbusActressPageState extends State<JavbusActressPage> {
  DramaDetail? _detail;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    // 睇過女優詳情：新作提示消失。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(widget.store.markActressSeen(widget.actressId));
    });
  }

  Future<void> _load() async {
    try {
      final detail = await AppScope.of(context).repository.detail(
        _actressDrama(widget.actressId, widget.name, widget.avatar),
      );
      if (mounted) setState(() => _detail = detail);
    } catch (_) {
      // 簡介攞唔到照出作品列表。
    }
  }

  @override
  Widget build(BuildContext context) {
    final drama = _detail?.drama;
    final name = drama?.title.isNotEmpty == true ? drama!.title : widget.name;
    final avatar = drama?.cover.isNotEmpty == true
        ? drama!.cover
        : widget.avatar;
    final repository = AppScope.of(context).repository;
    return Scaffold(
      appBar: AppBar(title: Text(zhContent(name))),
      body: ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) {
          final following = widget.store.actressFollows.any(
            (follow) => follow.id == widget.actressId,
          );
          // 緊湊 header：細頭像＋名＋細追蹤掣一行，簡介兩欄
          // 並排（actressBioRows 配對），作品列表盡快出。
          final bioRows = drama == null
              ? const <List<({String label, String value})>>[]
              : actressBioRows(drama.description);
          Widget bioCell(({String label, String value}) field) {
            final theme = Theme.of(context);
            return Text.rich(
              TextSpan(
                children: [
                  if (field.label.isNotEmpty)
                    TextSpan(
                      text: '${zhContent(field.label)} ',
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  TextSpan(text: zhContent(field.value)),
                ],
              ),
              style: theme.textTheme.bodySmall,
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                child: Row(
                  children: [
                    SizedBox(
                      width: 56,
                      height: 56,
                      child: ClipOval(
                        child: DramaCover(
                          drama: _actressDrama(widget.actressId, name, avatar),
                          radius: 999,
                          details: false,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        zhContent(name),
                        maxLines: 2,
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
                        following
                            ? Icons.bookmark_rounded
                            : Icons.bookmark_border_rounded,
                        size: 16,
                      ),
                      label: Text(zh(following ? '已追踪' : '追踪')),
                      onPressed: () => unawaited(
                        widget.store.toggleActressFollow(
                          id: widget.actressId,
                          name: name,
                          avatar: avatar,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (bioRows.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final row in bioRows)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: bioCell(row.first)),
                              if (row.length > 1) ...[
                                const SizedBox(width: 16),
                                Expanded(child: bioCell(row[1])),
                              ],
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  zh('作品'),
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              Expanded(
                child: _PagedGrid(
                  store: widget.store,
                  actresses: false,
                  load: (page) => repository.catalog(
                    javbusSourceId,
                    category: 'star:${widget.actressId}',
                    page: page,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ---- tab 內搜尋（只搜 JavBus：番號＋女優名合併）----

class JavbusSearchPage extends StatefulWidget {
  const JavbusSearchPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<JavbusSearchPage> createState() => _JavbusSearchPageState();
}

class _JavbusSearchPageState extends State<JavbusSearchPage> {
  final _query = TextEditingController();
  var _submitted = '';
  var _tab = 0; // 0 番號 1 女優

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _submit(String value) {
    final text = value.trim();
    setState(() {
      _submitted = text;
      // 番號／前綴去番號 tab，女優名去女優 tab；用戶之後
      // 可以自己切換，唔會再被提交改返。
      _tab = javbusSearchTabFor(text);
    });
  }

  @override
  Widget build(BuildContext context) {
    final repository = AppScope.of(context).repository;
    // 風格跟模組搜尋頁：AppBar 圓角 SearchField，結果全高網格
    // （網格尺寸同模組目錄統一，見 _PagedGrid），番號／女優
    // 用 tab 切換，唔再上下兩段固定高度。
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Padding(
          padding: const EdgeInsets.only(right: 16),
          child: SearchField(
            hint: '搜索番号或女优',
            controller: _query,
            autofocus: true,
            onSubmitted: _submit,
            letterKeyboard: widget.store.televisionKeyboard,
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: _submitted.isEmpty
            ? Center(child: Text(zh('输入番号、前缀或女优名搜索')))
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      _inset(context),
                      4,
                      _inset(context),
                      8,
                    ),
                    child: SegmentedButton<int>(
                      segments: [
                        ButtonSegment(value: 0, label: Text(zh('番号'))),
                        ButtonSegment(value: 1, label: Text(zh('女优'))),
                      ],
                      selected: {_tab},
                      showSelectedIcon: false,
                      onSelectionChanged: (selection) =>
                          setState(() => _tab = selection.first),
                    ),
                  ),
                  Expanded(
                    child: _tab == 1
                        ? _PagedGrid(
                            key: ValueKey('search-star-$_submitted'),
                            store: widget.store,
                            actresses: true,
                            emptyText: '未找到女优',
                            load: (page) => page == 1
                                ? repository.catalog(
                                    javbusSourceId,
                                    category: 'searchstar:$_submitted',
                                    page: 1,
                                  )
                                : Future.value(
                                    CatalogPage(const [], hasMore: false),
                                  ),
                          )
                        : _PagedGrid(
                            key: ValueKey('search-code-$_submitted'),
                            store: widget.store,
                            actresses: false,
                            emptyText: '未找到番号',
                            load: (page) => repository.catalog(
                              javbusSourceId,
                              query: _submitted,
                              page: page,
                            ),
                          ),
                  ),
                ],
              ),
      ),
    );
  }
}

// ---- 追劇頁女優格 ----

class JavbusFollowList extends StatelessWidget {
  const JavbusFollowList({
    super.key,
    required this.store,
    this.query = '',
    this.inset = 16,
  });
  final LocalStore store;

  /// 追劇頁搜尋框關鍵字，過濾追蹤女優列表。
  final String query;
  final double inset;

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) {
        unawaited(maybeCheckActressUpdates(context, store));
      }
    });
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final all = sortedActressFollows(store.actressFollows);
        final follows = [
          for (final follow in all)
            if (actressFollowMatches(follow.name, query)) follow,
        ];
        if (follows.isEmpty) {
          return Center(child: Text(zh(all.isEmpty ? '尚未追踪女优' : '没有匹配的女优')));
        }
        return ListView.builder(
          padding: EdgeInsets.fromLTRB(inset, 8, inset, 96),
          itemCount: follows.length,
          itemBuilder: (context, index) {
            final follow = follows[index];
            return ListTile(
              leading: SizedBox(
                width: 52,
                height: 52,
                child: ClipOval(
                  child: DramaCover(
                    drama: _actressDrama(follow.id, follow.name, follow.avatar),
                    radius: 999,
                    details: false,
                  ),
                ),
              ),
              title: Text(
                zhContent(follow.name),
                style: follow.hasNew
                    ? const TextStyle(
                        color: Colors.red,
                        fontWeight: FontWeight.w700,
                      )
                    : null,
              ),
              subtitle: follow.hasNew
                  ? Text(
                      zh('有 ${follow.newSlugs.length} 部新作'),
                      style: const TextStyle(color: Colors.red),
                    )
                  : null,
              trailing: follow.hasNew ? const Badge(label: Text('NEW')) : null,
              onTap: () => openPage<void>(
                context,
                (_) => JavbusActressPage(
                  store: store,
                  actressId: follow.id,
                  name: follow.name,
                  avatar: follow.avatar,
                ),
              ),
            );
          },
        );
      },
    );
  }
}

// ---- 模組詳情點女優頭像：名對 JavBus，精確唯一先入 ----

/// 回傳 true 表示已入女優詳情；0 或多個精確配對、門檻唔過、
/// 查唔到都回 false，呼叫方跌返舊行為。
Future<bool> tryOpenJavbusActressByName(
  BuildContext context,
  LocalStore store,
  String name,
) async {
  if (!javbusGateOpen(store)) return false;
  final repository = AppScope.of(context).repository;
  // 模組演員名多數係中文名（MissAV 簡體／「中文名（日文名）」），
  // JavBus 女優庫係日文名：候選名按括號內日文名、AVDB 別名表／
  // gfriends 檔名查到嘅日文名、繁→日漢字形、繁簡變體、異體字
  // 變體排序（actressSearchNames）。逐個 searchstar，精確唯一
  // 先跳；同名多人唔跳；全部搵唔到回 false 跌返舊行為。
  var extra = const <String>[];
  try {
    extra = await castAvatarResolver(store)
        .japaneseNameCandidates(name)
        .timeout(const Duration(seconds: 8), onTimeout: () => const []);
  } catch (_) {
    // 別名／索引查唔到，照用變體候選。
  }
  final candidates = actressSearchNames(
    name,
    extra: [
      ...extra,
      CastAvatarResolver.toJapaneseKanji(zhCanonical(name)),
      CastAvatarResolver.toJapaneseKanji(name),
    ],
  );
  for (final candidate in candidates.take(8)) {
    try {
      final page = await repository
          .catalog(javbusSourceId, category: 'searchstar:$candidate', page: 1)
          .timeout(const Duration(seconds: 12));
      final matches = javbusActressMatches(page.items, candidates);
      if (matches.length > 1) return false;
      if (matches.length == 1) {
        if (!context.mounted) return false;
        final item = matches.first;
        openPage<void>(
          context,
          (_) => JavbusActressPage(
            store: store,
            actressId: _actressIdOf(item),
            name: item.title,
            avatar: item.cover,
          ),
        );
        return true;
      }
    } catch (_) {
      // 呢個候選名查唔到，試下一個。
    }
  }
  return false;
}

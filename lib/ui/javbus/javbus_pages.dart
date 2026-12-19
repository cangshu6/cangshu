import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../app_device.dart';
import '../../cast_avatar.dart';
import '../../cover_loader.dart';
import '../../javbus.dart';
import '../../library_login.dart';
import '../../local_store.dart';
import '../../webview_bridge.dart';
import '../../models.dart';
import '../../playback_kernel.dart';
import '../../playback_session.dart' show videoDisplaySize;
import '../../zh_script.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../detail/detail_page.dart';
import '../modules/browser_auth_view.dart';
import '../player/avplayer_view.dart';
import '../player/exoplayer_view.dart';
import '../player/playback_sheets.dart';
import '../player/player_glass_controls.dart';
import '../player/player_lock.dart';
import '../player/player_surface.dart' show formatClock;
import '../player/player_tap.dart';
import '../player/window_fullscreen.dart';
import '../shell/app_shell.dart';
import '../widgets/bar_button.dart';
import '../widgets/catalog_display_toggle.dart';
import '../widgets/cover_aspect_toggle.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/contained_slider.dart';
import '../widgets/cover_image.dart';
import '../widgets/page_header.dart';
import '../widgets/drama_grid.dart';
import '../widgets/filter_bar.dart';
import '../widgets/glass.dart';
import '../widgets/focus_ring.dart';
import '../widgets/search_field.dart';

/// 日本AV 全部畫面：JavDB 主路（source javbus），封面同
/// 劇照由核心查 avbase 官網無水印圖。tag 作品列表、番號
/// 詳情（⇄ 跨模組同番號）、女優詳情（簡介＋作品＋追蹤）、
/// tab 內搜尋、追劇頁女優格。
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

/// 將 Hopeapp 同步 token 交俾日本AV內建 JS：行 sync
/// 域名 /javdb/* 中間層同 /avbase/trailer MGS 查鏈。
/// token 只存本機、唔同步；未登入同步帳號就清走。
/// 失敗靜默，唔阻列表／詳情。
Future<void> syncJavbusApiToken(
  BuildContext context,
  LocalStore store,
  String sourceId,
) async {
  try {
    await AppScope.of(context).repository.sourceAccount(
      sourceId,
      'setApiToken',
      {'token': store.syncState.token, 'serverUrl': store.syncState.serverUrl},
    );
  } catch (_) {}
}

Drama _actressDrama(
  String id,
  String name,
  String avatar, [
  String sourceId = javbusSourceId,
]) => Drama(
  id: '$sourceId:actress:$id',
  source: sourceId,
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
        sourceId: javbusSourceId,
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
  // TMDB 演員追蹤唔入日本AV新作檢查（冇 JavDB 女優 id），
  // 但寫回要用全清單，唔好刪走 TMDB 追蹤記錄。
  final follows = store.actressFollows;
  if (follows.every((follow) => follow.id.startsWith('tmdb:person:'))) {
    return;
  }
  final now = DateTime.now();
  if (!force &&
      _lastActressCheck != null &&
      now.difference(_lastActressCheck!) < const Duration(minutes: 30)) {
    return;
  }
  _lastActressCheck = now;
  final repository = AppScope.of(context).repository;
  final checked = <String, ActressFollow>{};
  var changed = false;
  for (final follow in follows) {
    if (follow.id.startsWith('tmdb:person:')) continue;
    try {
      final page = await repository
          .catalog(
            // 舊 av- 追蹤 id 由核心解碼名對返 JavDB 女優，
            // 追蹤記錄唔唔見。
            javbusSourceId,
            category: 'star:${follow.id}',
            page: 1,
            // 背景檢查專屬 lane：唔好同用戶列表共用 scope，
            // 新請求取消舊請求會誤殺首次入 tab 的列表載入。
            lane: 'jav-follow-check',
          )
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
      checked[follow.id] = next;
    } catch (_) {
      // 個別女優查唔到唔阻其他，下一輪再試。
    }
  }
  // 合併寫回，唔成份舊清單覆蓋：檢查期間用戶 toggle 嘅
  // TMDB 演員追蹤要保留（見 mergeActressCheckResults）。
  if (changed) {
    await store.applyActressCheckResults(snapshot: follows, checked: checked);
  }
}

// ---- 通用分頁網格 ----

class _PagedGrid extends StatefulWidget {
  const _PagedGrid({
    super.key,
    required this.store,
    required this.load,
    required this.actresses,
    this.emptyText = '暂无内容',
    this.coverAspect = 'portrait',
    this.displayMode = 'grid',
    this.identity = '',
    this.sortByDate = false,
  });
  final LocalStore store;

  /// load 收到本 grid 專屬 lane：每個列表實例獨立 scope，
  /// 同一 grid 切分類重用同一 lane（新請求取消自己舊請求），
  /// 唔同列表／背景檢查互不取消。
  final Future<CatalogPage> Function(int page, bool force, String lane) load;
  final bool actresses;
  final String emptyText;

  /// 直圖／橫圖、網格／列表：跟模組目錄同一套設定
  /// （coverCardAspectFor／catalogDisplayMode），呼叫方傳入。
  final String coverAspect;
  final String displayMode;

  /// 發布日期排序：已載入項本地按日期降序顯示（站方排序
  /// 參數做唔到嘅列表都真係排到，見 sortDramasByReleaseDate）。
  final bool sortByDate;

  /// 內容身份（分類／篩選）：變咗就重置重載。根頁用同一個
  /// GlobalKey 俾桌面刷新掣搵到 state，唔可以靠換 key 重置。
  final String identity;

  @override
  State<_PagedGrid> createState() => _PagedGridState();
}

class _PagedGridState extends State<_PagedGrid> {
  static var _laneSequence = 0;

  /// 本實例專屬 lane（見 _PagedGrid.load）。
  final _lane = 'jav-grid-${++_laneSequence}';
  final _items = <Drama>[];
  final _scroll = ScrollController();
  var _page = 0;
  var _hasMore = true;
  var _loading = false;
  var _duplicateStreak = 0;
  String _error = '';
  var _enrichGeneration = 0;

  /// 已試過 avbase 封面後補嘅番號：冇官網封面嗰啲唔好每頁
  /// 重試頭 40 部，令第 41 部之後永遠冇機會後補。
  final _enrichAttempted = <String>{};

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
  void didUpdateWidget(_PagedGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identity != widget.identity) {
      _enrichGeneration++;
      _enrichAttempted.clear();
      _items.clear();
      // 切分類／篩選返頂：唔重置會停喺舊列表底部，新列表
      // 短過舊位置嗰陣畫面空白兼 scroll 唔再觸發續載。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      });
      _page = 0;
      _hasMore = true;
      _duplicateStreak = 0;
      _error = '';
      // 舊載入仲跑緊嗰陣 _loading 守衛會擋住新載入：等佢完
      // 先再載（舊結果入嚟會俾 identity 再檢查擋走，見下）。
      if (!_loading) unawaited(_loadMore());
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 下拉刷新／桌面刷新掣：清走已載入、強制重攞第一頁
  /// （force 跳過核心目錄快取，同模組目錄刷新一致）。
  Future<void> refresh() async {
    if (_loading) return;
    _enrichAttempted.clear();
    setState(() {
      _items.clear();
      _page = 0;
      _hasMore = true;
      _duplicateStreak = 0;
      _error = '';
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    await _loadMore(force: true);
  }

  Future<void> _loadMore({bool force = false}) async {
    if (_loading || !_hasMore) return;
    final requested = _page + 1;
    final identity = widget.identity;
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      CatalogPage result;
      var attempt = 0;
      while (true) {
        try {
          result = await widget.load(requested, force, _lane);
          break;
        } catch (error) {
          // 被取消（同 lane 新請求／換源競態）自動重試，唔好
          // 停喺「載入失敗 context canceled」要用戶撳重試。
          attempt++;
          if (!javbusIsCancelledError(error) ||
              attempt > 2 ||
              !mounted ||
              identity != widget.identity) {
            rethrow;
          }
          await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
          if (!mounted || identity != widget.identity) rethrow;
        }
      }
      if (!mounted) return;
      if (identity != widget.identity) {
        // 載入期間切咗分類：舊結果唔好寫入新列表，改載新分類。
        setState(() => _loading = false);
        unawaited(_loadMore());
        return;
      }
      var added = 0;
      setState(() {
        // 成功先食頁碼；失敗唔郁 _page，重試攞返同一頁。
        // 核心目錄快取第一頁會回累積清單＋Page=已載入頁數
        // （例如女優列表之前碌到第 5 頁，再入嚟第一頁回晒
        // 5 頁條目、Page=5）：頁碼要跳到 result.page，唔好
        // 由第 2 頁逐頁重攞重複條目，連續 3 頁重複就誤判
        // 冇下一頁停載（女優 30 頁碌唔晒嘅根因）。
        _page = result.page > requested ? result.page : requested;
        final seen = {for (final item in _items) item.id};
        final fresh = result.items.where((item) => seen.add(item.id)).toList();
        added = fresh.length;
        _items.addAll(fresh);
        // 空頁即停；重複頁（去重後 0 新增）連續 3 頁都停，
        // 唔好無限碌同一頁。
        _duplicateStreak =
            added == 0 && result.items.isNotEmpty && result.page <= requested
            ? _duplicateStreak + 1
            : 0;
        _hasMore =
            result.hasMore && result.items.isNotEmpty && _duplicateStreak < 3;
        _loading = false;
      });
      // 列表先出 JavDB 封面，背景逐部換 avbase 官網封面
      // （JS 層節流＋快取，唔阻列表、唔爆打 avbase）。
      if (!widget.actresses) {
        unawaited(_enrichCovers(identity));
      }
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
      if (identity != widget.identity) {
        setState(() => _loading = false);
        unawaited(_loadMore());
        return;
      }
      setState(() {
        _loading = false;
        // 取消錯誤重試晒都唔得：顯示中文提示，唔出英文原文。
        _error = javbusIsCancelledError(error) ? '载入失败，请重试' : '$error';
      });
    }
  }

  Future<void> _enrichCovers(String identity) async {
    final generation = _enrichGeneration;
    final codes = <String>[
      for (final item in _items)
        if (RegExp(r'^[A-Za-z]{2,}-\d{2,}[A-Za-z]*$').hasMatch(item.remark) &&
            !_enrichAttempted.contains(item.remark) &&
            (item.cover.contains('jdbstatic.com') ||
                item.cover.contains('javbus.com')))
          item.remark,
    ];
    for (final code in codes.take(40)) {
      _enrichAttempted.add(code);
      if (!mounted ||
          generation != _enrichGeneration ||
          identity != widget.identity) {
        return;
      }
      try {
        final result = await AppScope.of(
          context,
        ).repository.sourceAccount(javbusSourceId, 'avmedia', {'code': code});
        if (!mounted ||
            generation != _enrichGeneration ||
            identity != widget.identity) {
          return;
        }
        final cover = '${result['cover'] ?? ''}';
        if (cover.isEmpty) continue;
        final index = _items.indexWhere((item) => item.remark == code);
        if (index < 0) continue;
        final old = _items[index];
        if (old.cover == cover) continue;
        setState(() {
          // 保留全部欄位，淨換封面：之前重建跌走 score／
          // category／images／trailerUrl 等，卡片同詳情入口
          // 會靜默冇咗資料。
          _items[index] = Drama(
            id: old.id,
            source: old.source,
            sourceId: old.sourceId,
            title: old.title,
            description: old.description,
            cover: cover,
            episodes: old.episodes,
            category: old.category,
            vip: old.vipStatus,
            heat: old.heat,
            views: old.views,
            onlineDate: old.onlineDate,
            score: old.score,
            tags: old.tags,
            releaseStatus: old.releaseStatus,
            badge: old.badge,
            badges: old.badges,
            remark: old.remark,
            openAsSearch: old.openAsSearch,
            folder: old.folder,
            comic: old.comic,
            novel: old.novel,
            kind: old.kind,
            seriesId: old.seriesId,
            seriesTitle: old.seriesTitle,
            seriesSeasons: old.seriesSeasons,
            peers: old.peers,
            images: old.images,
            trailerUrl: old.trailerUrl,
            diagnostic: old.diagnostic,
          );
        });
      } catch (_) {}
    }
  }

  Widget _footer(BuildContext context) {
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

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty && _loading) {
      // 跟模組目錄一致用骨架屏，唔用轉圈。
      return DramaGridSkeleton(
        coverAspect: widget.actresses ? 'portrait' : widget.coverAspect,
        padding: EdgeInsets.fromLTRB(_inset(context), 12, _inset(context), 0),
      );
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
    final inset = _inset(context);
    final displayItems = widget.sortByDate
        ? sortDramasByReleaseDate(_items)
        : _items;
    final showFooter = _loading || _hasMore || _error.isNotEmpty;
    // 列表模式（跟模組目錄 catalogDisplayMode 一致）：一行一項。
    if (widget.displayMode == 'list') {
      return PullRefresh(
        onRefresh: refresh,
        child: ListView.builder(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(inset, 4, inset, 96),
          itemCount: displayItems.length + (showFooter ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= displayItems.length) {
              return Padding(
                padding: const EdgeInsets.all(16),
                child: _footer(context),
              );
            }
            return _JavbusListRow(
              store: widget.store,
              drama: displayItems[index],
              actress: widget.actresses,
              coverAspect: widget.coverAspect,
            );
          },
        ),
      );
    }
    // 網格密度同模組目錄頁一致：番號列表直接用 dramaGridDelegate
    // 嘅欄數／間距（直圖／橫圖各自一套），inset 亦跟目錄頁。
    // mainAxisExtent 按本頁卡片文字（番號＋日期兩行）另計。
    // 女優頭像格密啲：按約 96 卡闊響應式，唔寫死欄數。
    return LayoutBuilder(
      builder: (context, constraints) {
        final form = AppScope.formFactorOf(context);
        final width = constraints.maxWidth - inset * 2;
        final landscape = widget.coverAspect == 'landscape';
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
            // 圓頭像（卡闊）＋名一行（只顯示第一個名）＋tag 一行。
            mainAxisExtent: tile + 64,
          );
        } else {
          final base =
              dramaGridDelegate(context, width, coverAspect: widget.coverAspect)
                  as SliverGridDelegateWithFixedCrossAxisCount;
          final tile = dramaTileWidth(
            context,
            width,
            coverAspect: widget.coverAspect,
          );
          final scaler = MediaQuery.textScalerOf(context);
          delegate = SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: base.crossAxisCount,
            crossAxisSpacing: base.crossAxisSpacing,
            mainAxisSpacing: base.mainAxisSpacing,
            mainAxisExtent:
                tile * (landscape ? 536 / 800 : 3 / 2) +
                6 +
                scaler.scale(20) +
                scaler.scale(16),
          );
        }
        return PullRefresh(
          onRefresh: refresh,
          child: GridView.builder(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(inset, 12, inset, 96),
            gridDelegate: delegate,
            itemCount: displayItems.length + (showFooter ? 1 : 0),
            itemBuilder: (context, index) {
              if (index >= displayItems.length) return _footer(context);
              return _JavbusCard(
                store: widget.store,
                drama: displayItems[index],
                actress: widget.actresses,
                coverAspect: widget.coverAspect,
              );
            },
          ),
        );
      },
    );
  }
}

/// 卡片副標題：番號卡只顯示番號＋日期，唔顯示 tags——詳情
/// metadata 合併入列表項後 tags 係編碼 refs（genre|db-...），
/// 之前原樣漏出內部編號。女優卡顯示作品數 tag（純文字先出）。
String _cardTitle(Drama drama, bool actress) => actress
    ? actressDisplayName(drama.title)
    : drama.remark.isNotEmpty
    ? drama.remark
    : drama.title;

String _cardSubtitle(Drama drama, bool actress) {
  if (!actress) return drama.onlineDate;
  return [
    for (final tag in drama.tags)
      if (!tag.contains('|')) tag,
  ].join(' · ');
}

class _JavbusCard extends StatelessWidget {
  const _JavbusCard({
    required this.store,
    required this.drama,
    required this.actress,
    this.coverAspect = 'portrait',
  });
  final LocalStore store;
  final Drama drama;
  final bool actress;
  final String coverAspect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final subtitle = _cardSubtitle(drama, actress);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => openJavbusDrama(context, store, drama),
      child: Column(
        // 女優卡名／作品數置中對齊圓頭像；番號卡維持靠左。
        crossAxisAlignment: actress
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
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
                          exploreBlur: true,
                          placeholder: InitialAvatar(
                            name: actressDisplayName(drama.title),
                            fontSize: 28,
                          ),
                          retryable: false,
                        ),
                      ),
                    ),
                  )
                : AspectRatio(
                    aspectRatio: coverAspect == 'landscape' ? 800 / 536 : 2 / 3,
                    child: DramaCover(
                      drama: drama,
                      details: false,
                      exploreBlur: true,
                    ),
                  ),
          ),
          const SizedBox(height: 6),
          Text(
            zhContent(_cardTitle(drama, actress)),
            maxLines: 1,
            textAlign: actress ? TextAlign.center : TextAlign.start,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (subtitle.isNotEmpty)
            Text(
              zhContent(subtitle),
              maxLines: 1,
              textAlign: actress ? TextAlign.center : TextAlign.start,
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

/// 列表模式一行：封面縮圖＋番號（女優名）＋日期（作品數）。
class _JavbusListRow extends StatelessWidget {
  const _JavbusListRow({
    required this.store,
    required this.drama,
    required this.actress,
    this.coverAspect = 'portrait',
  });
  final LocalStore store;
  final Drama drama;
  final bool actress;
  final String coverAspect;

  @override
  Widget build(BuildContext context) {
    final subtitle = _cardSubtitle(drama, actress);
    final landscape = coverAspect == 'landscape';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: actress
          ? SizedBox(
              width: 52,
              height: 52,
              child: ClipOval(
                child: DramaCover(
                  drama: drama,
                  radius: 999,
                  details: false,
                  exploreBlur: true,
                  placeholder: InitialAvatar(
                    name: actressDisplayName(drama.title),
                    fontSize: 20,
                  ),
                  retryable: false,
                ),
              ),
            )
          : SizedBox(
              width: landscape ? 80 : 48,
              height: landscape ? 54 : 72,
              child: DramaCover(
                drama: drama,
                details: false,
                exploreBlur: true,
              ),
            ),
      title: Text(
        zhContent(_cardTitle(drama, actress)),
        maxLines: 1,
        textAlign: actress ? TextAlign.center : TextAlign.start,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      subtitle: subtitle.isEmpty
          ? null
          : Text(
              zhContent(subtitle),
              maxLines: 1,
              textAlign: actress ? TextAlign.center : TextAlign.start,
            ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => openJavbusDrama(context, store, drama),
    );
  }
}

// ---- tab 根頁 ----

/// 日本AV tab 根頁：JavDB 主路單一入口。
class JavbusPage extends StatefulWidget {
  const JavbusPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<JavbusPage> createState() => _JavbusPageState();
}

class _JavbusPageState extends State<JavbusPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // fix23 升級首次入 tab：清走 fix22 avbase 模式可能
      // 混入 javbus 目錄快取嘅條目同舊模式狀態，之後
      // JavDB 快取照常保留。
      unawaited(
        AppScope.of(context).repository
            .sourceAccount(javbusSourceId, 'legacyCachePurgeInit', const {})
            .catchError((_) => <String, dynamic>{}),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!javbusGateOpen(widget.store)) {
      return Scaffold(body: Center(child: Text(zh('暂无内容'))));
    }
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: _JavbusSourcePage(store: widget.store, sourceId: javbusSourceId),
      ),
    );
  }
}

class _JavbusSourcePage extends StatefulWidget {
  const _JavbusSourcePage({required this.store, required this.sourceId});
  final LocalStore store;
  final String sourceId;

  @override
  State<_JavbusSourcePage> createState() => _JavbusSourcePageState();
}

class _JavbusSourcePageState extends State<_JavbusSourcePage> {
  // 0 番號 1 女優 2 排行榜（系列／片商 chip 已按用戶要求刪走；
  // 要登入嘅 FC2／熱播／TOP250／無碼榜等一早刪走唔出 chip）。
  var _section = 0;
  var _kind = JavbusListKind.censored;
  var _actressKind = JavbusListKind.censored;
  var _rank = javbusRankOptions.first.$1;
  var _picks = <String, String>{};
  // JavDB 登入狀態（fix14）：null 未查完。登入後先出 FC2／
  // 熱播／TOP250／無碼榜／FC2榜／年份時長篩選，未登入唔出
  // 死 chip；過期同未登入一樣收起，登入掣提示重新登入。
  bool? _loggedIn;
  var _loginExpired = false;
  final _gridKey = GlobalKey<_PagedGridState>();

  /// 直圖／橫圖設定鍵：跟模組目錄一樣按「站源|分類」記，
  /// 日本AV 用 section＋有碼無碼分開記。
  String get _aspectKey => switch (_section) {
    1 => 'actresses-${_actressKind.name}',
    2 => _rank,
    _ => 'codes-${_kind.name}',
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // fix15：女優新作背景檢查延遲 12 秒，唔好入 tab 嗰陣
      // 同前台列表／封面搶 JavDB 請求額度觸發限流。
      unawaited(
        Future<void>.delayed(const Duration(seconds: 12), () {
          if (mounted) {
            return maybeCheckActressUpdates(context, widget.store);
          }
        }),
      );
      unawaited(_refreshLoginStatus());
    });
  }

  /// JavDB 登入狀態。查唔到用本機「已保存登入」時間兜底。
  Future<void> _refreshLoginStatus() async {
    await syncJavbusApiToken(context, widget.store, widget.sourceId);
    if (!mounted) return;
    var loggedIn = widget.store.loginSavedAt(javbusSourceId) != null;
    var expired = false;
    try {
      final result = await AppScope.of(
        context,
      ).repository.sourceAccount(javbusSourceId, '', const {});
      if (result['loggedIn'] is bool) {
        loggedIn = result['loggedIn'] == true;
      }
      expired = result['expired'] == true;
      if (expired) loggedIn = false;
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _loggedIn = loggedIn;
      _loginExpired = expired;
      if (!loggedIn) {
        if (javbusLoginRankOptions.any((row) => row.$1 == _rank)) {
          _rank = javbusRankOptions.first.$1;
        }
        _picks = {
          for (final entry in _picks.entries)
            if (entry.key != 'year' && entry.key != 'duration')
              entry.key: entry.value,
        };
      }
    });
  }

  bool get _isLoggedIn => _loggedIn == true;

  /// 登入入口：同其他模組一樣開瀏覽器登入頁（WebView 登入
  /// JavDB、撳「保存」保存 cookie；頁內有「清除」登出）。
  /// 保存／清除後刷新登入狀態同列表（登入前後內容唔同）。
  void _openLogin() {
    unawaited(
      showBrowserAuth(
        context,
        javbusSourceId,
        onSaved: () {
          LibraryLogin.invalidate(javbusSourceId);
          unawaited(
            _refreshLoginStatus().then((_) {
              if (mounted) unawaited(_gridKey.currentState?.refresh());
            }),
          );
        },
      ).then((_) {
        // 清除（登出）唔行 onSaved，返嚟一樣要刷新狀態。
        LibraryLogin.invalidate(javbusSourceId);
        unawaited(_refreshLoginStatus());
      }),
    );
  }

  Widget _chipRow(List<Widget> children) => Padding(
    padding: EdgeInsets.fromLTRB(_inset(context), 0, _inset(context), 8),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(spacing: 6, children: children),
    ),
  );

  Widget _chip({
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) => FocusRing(
    radius: 999,
    child: GlassChip(
      key: key,
      label: zh(label),
      selected: selected,
      onTap: onTap,
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    if (!javbusGateOpen(widget.store)) {
      return Scaffold(body: Center(child: Text(zh('暂无内容'))));
    }
    final repository = AppScope.of(context).repository;
    final form = AppScope.formFactorOf(context);
    // fix25 第 12 樣：刪長條搜尋欄，淨留右上搜尋 icon
    // 開搜尋頁；下面 CategoryTabs 分類 chips 橫碌。
    final blurOn = widget.store.blurAdultCoversFor(widget.sourceId);
    return AdultCoverBlurScope(
      enabled: blurOn,
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: '日本AV',
                actions: [
                  // JavDB 登入（fix14）：同模組瀏覽器登入同一頁。
                  // 綠色模式／未贊助成個 tab 唔顯示，入口自然跟住
                  // 隱藏（呢度 gate 過先入到嚟）。
                  if (WebViewBridge.supported)
                    BarButton(
                      icon: _isLoggedIn
                          ? Icons.person_rounded
                          : Icons.login_rounded,
                      tooltip: zh(
                        _loginExpired
                            ? 'JavDB 登录已过期，请重新登录'
                            : _isLoggedIn
                            ? 'JavDB 已登录'
                            : '登录 JavDB',
                      ),
                      onPressed: _openLogin,
                    ),
                  // 跟模組目錄 SourceBar 同一套掣：模糊限制級封面
                  // （本分頁專用開關）、直圖／橫圖、網格／列表，
                  // 桌面再加刷新掣。
                  BarButton(
                    icon: blurOn
                        ? Icons.visibility_off_rounded
                        : Icons.visibility_rounded,
                    tooltip: zh(blurOn ? '显示限制级封面' : '模糊限制级封面'),
                    onPressed: () => unawaited(
                      widget.store
                          .setBlurAdultCoversFor(widget.sourceId, !blurOn)
                          .catchError((Object _) {}),
                    ),
                  ),
                  CoverAspectToggle(
                    value: widget.store.coverCardAspectFor(
                      widget.sourceId,
                      _aspectKey,
                    ),
                    onChanged: (mode) => unawaited(
                      widget.store
                          .setCoverCardAspectFor(
                            widget.sourceId,
                            _aspectKey,
                            mode,
                          )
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
                      onPressed: () =>
                          unawaited(_gridKey.currentState?.refresh()),
                    ),
                  BarButton(
                    icon: Icons.search_rounded,
                    tooltip: zh('在 日本AV 中搜索'),
                    onPressed: () => openPage<void>(
                      context,
                      (_) => JavbusSearchPage(
                        store: widget.store,
                        sourceId: widget.sourceId,
                      ),
                    ),
                  ),
                ],
              ),
              Padding(
                // fix25 第 13 樣：兩行 tab 左邊對齊。手機
                // CategoryTabs 內部左 padding 4，外層補 12
                // 到 inset 16，同下面 chip 行齊左。
                padding: EdgeInsets.symmetric(
                  horizontal: form == FormFactor.phone
                      ? _inset(context) - 4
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
                _chipRow([
                  for (final (kind, label) in [
                    (JavbusListKind.censored, '有码'),
                    (JavbusListKind.uncensored, '无码'),
                    // fix25：FC2 行 fc2db，唔使登入 JavDB。
                    (JavbusListKind.fc2, 'FC2'),
                  ])
                    _chip(
                      key: ValueKey('javbus-kind-${kind.name}'),
                      label: label,
                      selected: _kind == kind,
                      onTap: () => setState(() {
                        _kind = kind;
                        _picks = {};
                      }),
                    ),
                ]),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    _inset(context),
                    0,
                    _inset(context),
                    8,
                  ),
                  child: FilterBar(
                    groups: javbusFilterGroups(_kind, loggedIn: _isLoggedIn),
                    picks: _picks,
                    onPick: (groupId, optionId) => setState(
                      () => _picks = javbusApplyPick(_picks, groupId, optionId),
                    ),
                  ),
                ),
              ],
              if (_section == 1)
                _chipRow([
                  for (final (kind, label) in [
                    (JavbusListKind.censored, '有码'),
                    (JavbusListKind.uncensored, '无码'),
                    (JavbusListKind.fc2, 'FC2'),
                  ])
                    _chip(
                      key: ValueKey('javbus-actress-kind-${kind.name}'),
                      label: label,
                      selected: _actressKind == kind,
                      onTap: () => setState(() => _actressKind = kind),
                    ),
                ]),
              if (_section == 2)
                _chipRow([
                  for (final (id, label) in javbusRankOptionsFor(
                    loggedIn: _isLoggedIn,
                  ))
                    _chip(
                      key: ValueKey('javbus-rank-$id'),
                      label: label,
                      selected: _rank == id,
                      onTap: () => setState(() => _rank = id),
                    ),
                ]),
              Expanded(
                child: switch (_section) {
                  1 => _PagedGrid(
                    key: _gridKey,
                    store: widget.store,
                    actresses: true,
                    identity:
                        'actresses-${_actressKind.name}-${_isLoggedIn ? 'in' : 'out'}-${widget.sourceId}',
                    coverAspect: widget.store.coverCardAspectFor(
                      widget.sourceId,
                      _aspectKey,
                    ),
                    displayMode: widget.store.catalogDisplayMode,
                    load: (page, force, lane) => repository.catalog(
                      widget.sourceId,
                      category: javbusActressesCategory(_actressKind),
                      page: page,
                      force: force,
                      lane: lane,
                    ),
                  ),
                  2 => _PagedGrid(
                    key: _gridKey,
                    store: widget.store,
                    actresses: false,
                    identity:
                        '$_rank-${_isLoggedIn ? 'in' : 'out'}-${widget.sourceId}',
                    coverAspect: widget.store.coverCardAspectFor(
                      widget.sourceId,
                      _aspectKey,
                    ),
                    displayMode: widget.store.catalogDisplayMode,
                    load: (page, force, lane) => repository.catalog(
                      widget.sourceId,
                      category: _rank,
                      page: page,
                      force: force,
                      lane: lane,
                    ),
                  ),
                  _ => _PagedGrid(
                    key: _gridKey,
                    store: widget.store,
                    actresses: false,
                    sortByDate: _picks['sort'] == 'date',
                    identity:
                        '${javbusCatalogCategory(_kind, picks: _picks)}-${_isLoggedIn ? 'in' : 'out'}-${widget.sourceId}',
                    coverAspect: widget.store.coverCardAspectFor(
                      widget.sourceId,
                      _aspectKey,
                    ),
                    displayMode: widget.store.catalogDisplayMode,
                    load: (page, force, lane) => repository.catalog(
                      widget.sourceId,
                      category: javbusCatalogCategory(_kind, picks: _picks),
                      page: page,
                      force: force,
                      lane: lane,
                    ),
                  ),
                },
              ),
            ],
          ),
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
    this.sourceId = javbusSourceId,
  });
  final LocalStore store;
  final String category;
  final String title;
  final String sourceId;

  @override
  Widget build(BuildContext context) {
    final repository = AppScope.of(context).repository;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final blurOn = store.blurAdultCoversFor(sourceId);
        return AdultCoverBlurScope(
          enabled: blurOn,
          child: Scaffold(
            appBar: AppBar(
              title: Text(zhContent(title)),
              actions: [
                BarButton(
                  icon: blurOn
                      ? Icons.visibility_off_rounded
                      : Icons.visibility_rounded,
                  tooltip: zh(blurOn ? '显示限制级封面' : '模糊限制级封面'),
                  onPressed: () => unawaited(
                    store
                        .setBlurAdultCoversFor(sourceId, !blurOn)
                        .catchError((Object _) {}),
                  ),
                ),
                CoverAspectToggle(
                  value: store.coverCardAspectFor(sourceId, category),
                  onChanged: (mode) => unawaited(
                    store
                        .setCoverCardAspectFor(sourceId, category, mode)
                        .catchError((Object _) {}),
                  ),
                ),
                CatalogDisplayToggle(
                  value: store.catalogDisplayMode,
                  onChanged: (mode) => unawaited(
                    store.setCatalogDisplayMode(mode).catchError((Object _) {}),
                  ),
                ),
              ],
            ),
            body: _PagedGrid(
              store: store,
              actresses: false,
              identity: '$sourceId-$category',
              coverAspect: store.coverCardAspectFor(sourceId, category),
              displayMode: store.catalogDisplayMode,
              load: (page, force, lane) => repository.catalog(
                sourceId,
                category: category,
                page: page,
                force: force,
                lane: lane,
              ),
            ),
          ),
        );
      },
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
  // 背景後補嘅 avbase 官網封面／劇照／預告片（詳情先出
  // JavDB 資料，唔等查圖探測排隊阻塞頁面）。
  String? _mediaCover;
  List<String>? _mediaImages;
  String? _mediaTrailer;
  final _stillPreloads = <CoverRequest>[];
  String _preloadedFor = '';

  @override
  void dispose() {
    for (final request in _stillPreloads) {
      request.cancel();
    }
    super.dispose();
  }

  /// 劇照預下載（fix25）：入詳情頁背景逐張入快取，碌過去
  /// 即有圖。經 CoverLoader 限並行，唔爆打圖床；合成
  /// Drama id 同顯示嗰陣一致，先命中同一快取。
  void _preloadStills(Drama drama) {
    final key = '${drama.id}|${drama.images.join(',')}';
    if (key == _preloadedFor || drama.images.isEmpty) return;
    _preloadedFor = key;
    for (final request in _stillPreloads) {
      request.cancel();
    }
    _stillPreloads.clear();
    final repository = AppScope.of(context).repository;
    for (var i = 0; i < drama.images.length; i++) {
      _stillPreloads.add(
        CoverLoader.request(
          repository,
          Drama(
            id: '${drama.id}:still:$i',
            source: drama.source,
            sourceId: drama.sourceId,
            title: drama.title,
            cover: drama.images[i],
          ),
        ),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    for (var attempt = 0; ; attempt++) {
      try {
        await syncJavbusApiToken(context, widget.store, javbusSourceId);
        if (!mounted) return;
        final detail = await AppScope.of(
          context,
        ).repository.detail(widget.drama);
        if (mounted) setState(() => _detail = detail);
        unawaited(_backfillMedia(detail.drama));
        // 劇照空多數係連續開詳情觸發限流跌後備：背景隔
        // 5 秒重攞一次，有劇照先更新畫面，唔使用戶退出重入。
        if (detail.drama.images.isEmpty && mounted) {
          unawaited(
            Future<void>.delayed(const Duration(seconds: 5), () async {
              if (!mounted) return;
              try {
                final retry = await AppScope.of(
                  context,
                ).repository.detail(widget.drama);
                if (mounted && retry.drama.images.isNotEmpty) {
                  setState(() => _detail = retry);
                }
              } catch (_) {}
            }),
          );
        }
        return;
      } catch (error) {
        // 取消競態自動重試，唔顯示英文原文。
        if (javbusIsCancelledError(error) && attempt < 2 && mounted) {
          await Future<void>.delayed(
            Duration(milliseconds: 300 * (attempt + 1)),
          );
          if (!mounted) return;
          continue;
        }
        if (mounted) {
          setState(
            () =>
                _error = javbusIsCancelledError(error) ? '载入失败，请重试' : '$error',
          );
        }
        return;
      }
    }
  }

  Future<void> _backfillMedia(Drama drama) async {
    final dramaId = drama.id;
    final code = drama.remark.isNotEmpty ? drama.remark : drama.badge;
    if (drama.sourceId.startsWith('fc2db:')) return;
    if (!RegExp(
      r'^([A-Za-z]{2,}-\d{2,}[A-Za-z]*|HEYZO-\d+|[A-Za-z]{1,2}\d{3,4}|\d{4}-(PPV)?\d+)$',
      caseSensitive: false,
    ).hasMatch(code)) {
      return;
    }
    if (drama.diagnostic.contains('media=avbase') &&
        drama.trailerUrl.isNotEmpty) {
      return;
    }
    try {
      final result = await AppScope.of(
        context,
      ).repository.sourceAccount(javbusSourceId, 'avmedia', {'code': code});
      // identity guard：連續開詳情，舊請求結果唔寫入新頁。
      if (!mounted || widget.drama.id != dramaId) return;
      final cover = '${result['cover'] ?? ''}';
      final images = [
        for (final image in (result['images'] as List? ?? const [])) '$image',
      ].where((image) => image.isNotEmpty).toList();
      final trailer = '${result['trailerUrl'] ?? ''}';
      if (cover.isEmpty && images.isEmpty && trailer.isEmpty) return;
      setState(() {
        if (cover.isNotEmpty) _mediaCover = cover;
        if (images.isNotEmpty) _mediaImages = images;
        if (trailer.isNotEmpty) _mediaTrailer = trailer;
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final baseDrama = detail?.drama ?? widget.drama;
    final drama = Drama(
      id: baseDrama.id,
      source: baseDrama.source,
      sourceId: baseDrama.sourceId,
      title: baseDrama.title,
      description: baseDrama.description,
      cover: _mediaCover ?? baseDrama.cover,
      onlineDate: baseDrama.onlineDate,
      tags: baseDrama.tags,
      badge: baseDrama.badge,
      remark: baseDrama.remark,
      images: _mediaImages ?? baseDrama.images,
      trailerUrl: _mediaTrailer ?? baseDrama.trailerUrl,
      diagnostic: baseDrama.diagnostic,
    );
    final code = drama.remark.isNotEmpty ? drama.remark : widget.drama.remark;
    if (detail != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _preloadStills(drama);
      });
    }
    // fix25 第 14 樣：詳情頁眼仔模糊開關，設定持久保存
    // （blurAdultCoversTabs[javbus]，跟同步走），所有
    // 日本AV 詳情頁封面＋劇照一齊生效，唔係淨係呢部。
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) => AdultCoverBlurScope(
        enabled: widget.store.blurAdultCoversFor(javbusSourceId),
        child: Scaffold(
          appBar: AppBar(
            title: Text(zhContent(code.isEmpty ? drama.title : code)),
            actions: [
              IconButton(
                icon: Icon(
                  widget.store.blurAdultCoversFor(javbusSourceId)
                      ? Icons.visibility_off_rounded
                      : Icons.visibility_rounded,
                ),
                tooltip: zh(
                  widget.store.blurAdultCoversFor(javbusSourceId)
                      ? '显示限制级封面'
                      : '模糊限制级封面',
                ),
                onPressed: () => unawaited(
                  widget.store
                      .setBlurAdultCoversFor(
                        javbusSourceId,
                        !widget.store.blurAdultCoversFor(javbusSourceId),
                      )
                      .catchError((Object _) {}),
                ),
              ),
              // fix25：日本AV 詳情收藏作品，同女優追蹤一樣
              // 入 favorites/tracking 同步。
              ListenableBuilder(
                listenable: widget.store,
                builder: (context, _) {
                  final saved = widget.store.isFavorite(drama.id);
                  return IconButton(
                    icon: Icon(
                      saved
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                    ),
                    tooltip: zh(saved ? '已收藏' : '收藏'),
                    onPressed: () => unawaited(
                      widget.store.toggleFavorite(
                        Drama(
                          id: drama.id,
                          source: drama.source,
                          sourceId: drama.sourceId,
                          title: drama.title,
                          description: drama.description,
                          cover: drama.cover,
                          onlineDate: drama.onlineDate,
                          tags: drama.tags,
                          badge: drama.badge,
                          remark: drama.remark,
                        ),
                      ),
                    ),
                  );
                },
              ),
              if (code.isNotEmpty)
                Builder(
                  builder: (buttonContext) => IconButton(
                    icon: const Icon(Icons.swap_horiz_rounded),
                    tooltip: zh('搜寻模组现有'),
                    onPressed: () => _openVersions(buttonContext, code),
                  ),
                ),
            ],
          ),
          body: detail == null
              ? _error.isEmpty
                    // 載入中先出列表帶入嘅封面＋番號＋標題（骨架），
                    // 詳情數據返到先填欄位／劇照／演員，唔好成版
                    // spinner 等到齊先出（用戶回報詳情 load 好耐）。
                    ? ListView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                        children: [
                          CappedAspectCover(
                            coverKey: const ValueKey('javbus-detail-cover'),
                            aspectRatio: 800 / 536,
                            child: DramaCover(drama: drama, details: false),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            zhContent(drama.title),
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 24),
                          const Center(child: CircularProgressIndicator()),
                        ],
                      )
                    : Center(
                        child: Padding(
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
                    CappedAspectCover(
                      coverKey: const ValueKey('javbus-detail-cover'),
                      aspectRatio: 800 / 536,
                      child: DramaCover(drama: drama, details: false),
                    ),
                    // 預告片掣：攞到站方公開預告片直鏈先出，字眼
                    // 「預告片」（唔係立即播放，呢度冇正片播）。
                    if (drama.trailerUrl.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: () => openPage<void>(
                          context,
                          (_) => _JavbusTrailerPage(
                            store: widget.store,
                            drama: drama,
                          ),
                        ),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text(zh('预告片')),
                      ),
                    ],
                    if (drama.images.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(
                        zh('剧照'),
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 110,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: drama.images.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 10),
                          itemBuilder: (context, index) => InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => openPage<void>(
                              context,
                              (_) => _JavbusStillsPage(
                                drama: drama,
                                images: drama.images,
                                initial: index,
                              ),
                            ),
                            child: AspectRatio(
                              aspectRatio: 800 / 536,
                              child: DramaCover(
                                drama: Drama(
                                  id: '${drama.id}:still:$index',
                                  source: drama.source,
                                  sourceId: drama.sourceId,
                                  title: drama.title,
                                  cover: drama.images[index],
                                ),
                                details: false,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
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
                                        sourceId: member.actor.startsWith('av-')
                                            ? javbusSourceId
                                            : javbusSourceId,
                                        actressId: member.actor,
                                        name: member.name,
                                        avatar: member.avatar,
                                      ),
                                    ),
                              child: SizedBox(
                                width: 84,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    SizedBox(
                                      width: 60,
                                      height: 60,
                                      child: _ActressAvatar(
                                        store: widget.store,
                                        actressId: member.actor,
                                        name: member.name,
                                        avatar: member.avatar,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      zhContent(
                                        actressDisplayName(member.name),
                                      ),
                                      maxLines: 2,
                                      textAlign: TextAlign.center,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.bodySmall,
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
        ),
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
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                label: Text(zhContent(ref.name)),
                onPressed: ref.category == null
                    ? null
                    : () => openPage<void>(
                        context,
                        (_) => JavbusCatalogPage(
                          store: widget.store,
                          sourceId: javbusSourceId,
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

  /// ⇄ 跟模組詳情一樣錨定掣下方側邊彈出清單（模組名＋版本），
  /// 唔再用底部 sheet。清單邊搜邊出（live），排版跟模組同名劇
  /// 下拉一致：320 闊、圓角 12、每行模組名粗體＋版本副標題。
  void _openVersions(BuildContext buttonContext, String code) {
    final button = buttonContext.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    final anchor = button == null || overlay == null
        ? Rect.fromLTWH(0, kToolbarHeight, 48, 48)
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
          builder: (_) => _CodeVersionsSheet(store: widget.store, code: code),
        ),
      ),
    );
  }
}

/// 預告片 Referer 按官網 host 揀（fix11 官網直鏈優先，
/// JavDB 公開直鏈後備）。
String _trailerReferer(String url) {
  final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
  if (host.endsWith('.dmm.co.jp')) return 'https://www.dmm.co.jp/';
  if (host.endsWith('caribbeancom.com')) {
    return 'https://www.caribbeancom.com/';
  }
  if (host.endsWith('1pondo.tv')) return 'https://www.1pondo.tv/';
  if (host.endsWith('mgstage.com')) return 'https://www.mgstage.com/';
  if (host.endsWith('javtrailers.com')) {
    return 'https://www.javtrailers.com/';
  }
  return 'https://javdb.com/';
}

/// 預告片播放頁：控制層同主播放統一——頂欄返回／標題／
/// AirPlay（AVPlayer 先出）／鎖／設定，底部進度條全闊一行＋
/// 工具列（播放、快退快進、時間、全屏），點按跟
/// playerTapAction，3 秒自動隱藏（暫停／拖動時唔隱藏）。
/// 內核跟主播放同一套：chooseKernel 按用戶優先＋資格判定揀
/// AVPlayer／ExoPlayer／mpv，失敗經 KernelFallback 自動回退
/// 一次並提示「已自动切换到 X」。預告帶 Referer header，
/// AVPlayer 資格判定唔合資格（header 傳播無保證）會行 mpv、
/// 唔出 AirPlay，同主播放口徑一致；Android ExoPlayer 帶到
/// header，照行原生核。唔入播放歷史、唔經 PlaybackSession
/// （嗰邊有追劇／彈幕／預載，預告唔需要）。
/// 方向行 AppDevice，返回先退全屏，dispose 必還原方向同
/// 系統 UI。FC2 官方 embed 除外保持原樣：官方播放器控制
/// 換唔走，onLoadStop 注入 JS 自動 click 官方播放掣，
/// 唔抽簽名串流。
class _JavbusTrailerPage extends StatefulWidget {
  const _JavbusTrailerPage({required this.store, required this.drama});
  final LocalStore store;
  final Drama drama;

  @override
  State<_JavbusTrailerPage> createState() => _JavbusTrailerPageState();
}

class _JavbusTrailerPageState extends State<_JavbusTrailerPage>
    with WidgetsBindingObserver {
  Player? _player;
  VideoController? _controller;
  PlaybackKernelHandle? _native;
  PlaybackKernel _kernel = PlaybackKernel.mpv;
  final _fallback = KernelFallback();
  final _nativeState = ValueNotifier<KernelState>(const KernelState());
  final List<StreamSubscription<dynamic>> _nativeSubscriptions = [];
  bool _switching = false;
  String _error = '';
  String? _notice;
  Timer? _noticeTimer;
  var _fullscreen = false;
  var _visible = true;
  var _locked = false;
  var _dragging = false;
  double? _seekValue;
  var _rate = 1.0;
  var _aspect = 16 / 9;
  var _wantPlay = true;
  Timer? _hideTimer;
  Timer? _noPictureTimer;

  bool get _isEmbed =>
      widget.drama.trailerUrl.contains('adult.contents.fc2.com/embed/');

  PlaybackPlan get _plan => PlaybackPlan(
    url: widget.drama.trailerUrl,
    headers: {'Referer': _trailerReferer(widget.drama.trailerUrl)},
  );

  bool get _playing => _kernel == PlaybackKernel.mpv
      ? (_player?.state.playing ?? false)
      : _nativeState.value.playing;

  Duration get _position => _kernel == PlaybackKernel.mpv
      ? (_player?.state.position ?? Duration.zero)
      : _nativeState.value.position;

  Duration get _duration => _kernel == PlaybackKernel.mpv
      ? (_player?.state.duration ?? Duration.zero)
      : _nativeState.value.duration;

  Duration get _buffer => _kernel == PlaybackKernel.mpv
      ? (_player?.state.buffer ?? Duration.zero)
      : _nativeState.value.buffer;

  bool get _pinned => _dragging || _error.isNotEmpty || !_playing;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_isEmbed) return;
    final kind = chooseKernel(
      priority: widget.store.playbackPreferences.kernelPriority,
      available: availablePlaybackKernels(),
      plan: _plan,
    );
    unawaited(_openKernel(kind));
    _scheduleHide();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 預告冇背景播放／媒體控制，入背景就停，唔好無聲出聲。
    if (state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused) {
      return;
    }
    if (!_playing) return;
    _wantPlay = false;
    if (_kernel == PlaybackKernel.mpv) {
      unawaited(_player?.pause() ?? Future<void>.value());
    } else {
      unawaited(_native?.pause() ?? Future<void>.value());
    }
  }

  /// 開播後無畫面／無進度 watchdog（同主播放 kernelNoPicture
  /// 口徑）：原生核黑畫面唔報 error 嗰陣都要回退，唔好死等。
  void _armNoPictureWatchdog(double startSeconds) {
    _noPictureTimer?.cancel();
    final started = DateTime.now();
    void check() {
      if (!mounted || _error.isNotEmpty) return;
      final state = _kernel == PlaybackKernel.mpv
          ? KernelState(
              position: _position,
              duration: _duration,
              buffer: _buffer,
              playing: _playing,
              buffering: _player?.state.buffering ?? false,
              completed: _player?.state.completed ?? false,
              videoSize: _player == null
                  ? null
                  : videoDisplaySize(_player!.state.videoParams),
            )
          : _nativeState.value;
      if (state.videoSize != null &&
          state.position >
              Duration(milliseconds: (startSeconds * 1000).round()) +
                  const Duration(seconds: 1)) {
        return;
      }
      final elapsed = DateTime.now().difference(started);
      if (kernelNoPicture(
        state: state,
        elapsed: elapsed,
        audio: false,
        playIntent: _wantPlay,
        startPosition: Duration(milliseconds: (startSeconds * 1000).round()),
      )) {
        unawaited(
          _handleFailure('no_picture_12s', _position.inMilliseconds / 1000),
        );
        return;
      }
      if (elapsed < const Duration(seconds: 60)) {
        _noPictureTimer = Timer(const Duration(seconds: 6), check);
      }
    }

    _noPictureTimer = Timer(const Duration(seconds: 12), check);
  }

  Future<void> _openKernel(
    PlaybackKernel kind, {
    double positionSeconds = 0,
    bool isFallback = false,
  }) async {
    if (mounted) {
      setState(() {
        _kernel = kind;
        _error = '';
      });
    } else {
      _kernel = kind;
    }
    try {
      if (kind == PlaybackKernel.mpv) {
        var player = _player;
        if (player == null) {
          player = Player();
          _player = player;
          _controller = VideoController(player);
          player.stream.error.listen((error) {
            if (!mounted || _kernel != PlaybackKernel.mpv) return;
            if (error.isNotEmpty) {
              unawaited(_handleFailure(error, _position.inMilliseconds / 1000));
            }
          });
          player.stream.videoParams.listen((parameters) {
            final size = videoDisplaySize(parameters);
            if (!mounted || size == null) return;
            final aspect = size.width / size.height;
            if ((aspect - _aspect).abs() > 0.01) {
              setState(() => _aspect = aspect);
            }
          });
          player.stream.playing.listen((playing) {
            if (!mounted || _kernel != PlaybackKernel.mpv) return;
            if (playing) {
              _scheduleHide();
            } else {
              _hideTimer?.cancel();
              if (!_visible) setState(() => _visible = true);
            }
          });
        }
        await player.open(
          Media(_plan.url, httpHeaders: _plan.headers),
          play: true,
        );
        if (positionSeconds > 0) {
          await player.seek(
            Duration(milliseconds: (positionSeconds * 1000).round()),
          );
        }
        await player.setRate(_rate);
        _armNoPictureWatchdog(positionSeconds);
      } else {
        final handle = switch (kind) {
          PlaybackKernel.avplayer => AvPlayerKernelHandle(),
          PlaybackKernel.exoplayer => ExoPlayerKernelHandle(),
          PlaybackKernel.mpv => throw StateError('unreachable'),
        };
        _native = handle;
        _nativeSubscriptions.addAll([
          handle.stream.listen((state) {
            if (!mounted || _kernel != kind) return;
            final wasPlaying = _nativeState.value.playing;
            _nativeState.value = state;
            final size = state.videoSize;
            if (size != null && size.height > 0) {
              final aspect = size.width / size.height;
              if ((aspect - _aspect).abs() > 0.01) {
                setState(() => _aspect = aspect);
              }
            }
            if (state.playing && !wasPlaying) {
              _scheduleHide();
            } else if (!state.playing && wasPlaying) {
              _hideTimer?.cancel();
              if (!_visible) setState(() => _visible = true);
            }
          }),
          handle.errors.listen((error) {
            if (!mounted || _kernel != kind || error.isEmpty) return;
            unawaited(_handleFailure(error, _position.inMilliseconds / 1000));
          }),
        ]);
        await handle.open(
          _plan,
          positionSeconds: positionSeconds,
          play: true,
          volume: widget.store.playerVolume.clamp(0, 100),
          rate: _rate,
        );
        // 預告盒按片源比例，gravity 用 fill，唔好繼承主播放
        // stretch 設定拉歪。
        if (handle is AvPlayerKernelHandle) {
          unawaited(handle.setVideoGravity(stretch: false));
        }
        _armNoPictureWatchdog(positionSeconds);
      }
    } catch (error) {
      if (!mounted) return;
      if (isFallback) {
        setState(() => _error = '$error');
        _show();
      } else {
        await _handleFailure(error, positionSeconds);
      }
    }
  }

  /// 內核失敗自動回退一次（同主播放 KernelFallback 口徑），
  /// 保留進度／倍速；無得回退先顯示播放失敗。
  Future<void> _handleFailure(Object error, double positionSeconds) async {
    if (_switching || !mounted) return;
    final next = _fallback.next(
      current: _kernel,
      available: availablePlaybackKernels(),
      plan: _plan,
    );
    if (next == null) {
      setState(() => _error = '$error');
      _show();
      return;
    }
    _switching = true;
    try {
      await _stopCurrent();
      if (!mounted) return;
      _say(zh('已自动切换到 ${next.label}'));
      await _openKernel(
        next,
        positionSeconds: positionSeconds,
        isFallback: true,
      );
    } finally {
      _switching = false;
    }
  }

  Future<void> _stopCurrent() async {
    await _native?.stop().catchError((Object _) {});
    await _player?.stop().catchError((Object _) {});
  }

  void _say(String text) {
    _noticeTimer?.cancel();
    if (mounted) setState(() => _notice = text);
    _noticeTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _notice = null);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    _noticeTimer?.cancel();
    _noPictureTimer?.cancel();
    // 必還原：方向交返 AppDevice（跟手機模式／自動），
    // 系統 UI 還原 edgeToEdge，桌面視窗退出全屏。
    if (desktopPlatform) {
      if (_fullscreen) unawaited(setWindowFullScreen(false));
    } else {
      unawaited(AppDevice.releaseOrientation());
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.edgeToEdge,
        ).catchError((Object _) {}),
      );
    }
    for (final subscription in _nativeSubscriptions) {
      unawaited(subscription.cancel());
    }
    final native = _native;
    if (native != null) unawaited(native.dispose());
    final player = _player;
    if (player != null) unawaited(player.dispose());
    _nativeState.dispose();
    super.dispose();
  }

  Future<void> _toggleFullscreen() async {
    final target = !_fullscreen;
    setState(() => _fullscreen = target);
    _show();
    if (desktopPlatform) {
      await setWindowFullScreen(target);
      return;
    }
    if (target) {
      await AppDevice.setPlayerOrientation(PlayerOrientation.landscape);
      await SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.immersiveSticky,
      ).catchError((Object _) {});
    } else {
      await AppDevice.releaseOrientation();
      await SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.edgeToEdge,
      ).catchError((Object _) {});
    }
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || _pinned || _locked) return;
      setState(() => _visible = false);
    });
  }

  void _show() {
    if (!_visible && mounted) setState(() => _visible = true);
    _scheduleHide();
  }

  void _togglePlay() {
    _wantPlay = !_playing;
    if (_kernel == PlaybackKernel.mpv) {
      unawaited(_player?.playOrPause() ?? Future<void>.value());
    } else if (_playing) {
      unawaited(_native?.pause() ?? Future<void>.value());
    } else {
      unawaited(_native?.play() ?? Future<void>.value());
    }
    _show();
  }

  /// 點按畫面（非按鈕位置）跟模組播放器同一規則。
  void _singleTap() {
    if (_locked) return;
    final action = playerTapAction(controlsVisible: _visible || _pinned);
    _show();
    if (action == PlayerTapAction.togglePlayback) _togglePlay();
  }

  void _seekTo(Duration target) {
    final duration = _duration;
    if (duration <= Duration.zero) return;
    var clamped = target;
    if (clamped < Duration.zero) clamped = Duration.zero;
    if (clamped > duration) clamped = duration;
    if (_kernel == PlaybackKernel.mpv) {
      unawaited(_player?.seek(clamped) ?? Future<void>.value());
    } else {
      unawaited(_native?.seek(clamped) ?? Future<void>.value());
    }
    _show();
  }

  void _seekBy(Duration offset) => _seekTo(_position + offset);

  void _setRate(double rate) {
    setState(() => _rate = rate);
    if (_kernel == PlaybackKernel.mpv) {
      unawaited(_player?.setRate(rate) ?? Future<void>.value());
    } else {
      unawaited(_native?.setRate(rate) ?? Future<void>.value());
    }
    _show();
  }

  void _lock() {
    setState(() {
      _locked = true;
      _visible = false;
    });
    _hideTimer?.cancel();
  }

  void _unlock() {
    setState(() => _locked = false);
    _show();
  }

  /// 設定彈窗同主播放同一外框（showPlayerSheet）：實際內核＋倍速。
  Future<void> _openSettings() {
    _hideTimer?.cancel();
    return showPlayerSheet(
      context,
      (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final colors = Theme.of(sheetContext).colorScheme;
          final label = TextStyle(fontSize: 14, color: colors.onSurfaceVariant);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetHeader(
                children: [
                  Expanded(child: Text(zh('播放设置'), style: sheetTitle)),
                  IconButton(
                    onPressed: () => Navigator.pop(sheetContext),
                    icon: const Icon(Icons.close_rounded),
                    tooltip: zh('关闭'),
                  ),
                ],
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    Text('${zh('播放内核')}：${_kernel.label}', style: label),
                    const SizedBox(height: 18),
                    Text(zh('倍速'), style: label),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final rate in [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
                          ChoiceChip(
                            label: Text('${rate}x'),
                            selected: rate == _rate,
                            onSelected: (_) {
                              _setRate(rate);
                              setSheetState(() {});
                            },
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ).whenComplete(_scheduleHide);
  }

  Widget _iconButton(
    IconData icon,
    String label,
    VoidCallback? onPressed, {
    double iconSize = 26,
  }) => IconButton(
    icon: Icon(icon, color: Colors.white, size: iconSize),
    tooltip: zh(label),
    onPressed: onPressed,
    style: IconButton.styleFrom(
      fixedSize: const Size.square(44),
      padding: EdgeInsets.zero,
    ),
  );

  /// 頂欄同主播放一致：返回／標題／AirPlay（AVPlayer 先出）／
  /// 鎖／設定。控制隱藏或鎖定時一齊收起。
  Widget _topBar() {
    final shown = (_visible || _pinned) && !_locked;
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: IgnorePointer(
        ignoring: !shown,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: const Duration(milliseconds: 180),
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xB3000000), Colors.transparent],
              ),
            ),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
                child: Row(
                  children: [
                    _iconButton(Icons.arrow_back_rounded, '返回', () {
                      if (_fullscreen) {
                        unawaited(_toggleFullscreen());
                      } else {
                        unawaited(Navigator.maybePop(context));
                      }
                    }),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            zh('预告片'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            zhContent(widget.drama.title),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: .78),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_kernel == PlaybackKernel.avplayer)
                      _iconButton(Icons.airplay_rounded, 'AirPlay', () {
                        final native = _native;
                        if (native is AvPlayerKernelHandle) {
                          unawaited(native.showRoutePicker());
                        }
                      }),
                    if (!desktopPlatform)
                      PlayerLockButton(locked: false, onPressed: _lock),
                    _iconButton(
                      Icons.settings_rounded,
                      '播放设置',
                      () => unawaited(_openSettings()),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _progress() {
    // mpv 靠 position stream 重畫，原生核靠 _nativeState notifier，
    // 兩邊都只重畫進度條，唔重畫成頁／platform view。
    if (_kernel == PlaybackKernel.mpv) {
      final player = _player;
      if (player == null) return const SizedBox.shrink();
      return StreamBuilder<Duration>(
        stream: player.stream.position,
        initialData: player.state.position,
        builder: (context, _) => _progressBar(),
      );
    }
    return ValueListenableBuilder<KernelState>(
      valueListenable: _nativeState,
      builder: (context, _, _) => _progressBar(),
    );
  }

  Widget _progressBar() {
    final duration = _duration;
    final max = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final position = (_seekValue ?? _position.inMilliseconds.toDouble()).clamp(
      0.0,
      max,
    );
    final colors = Theme.of(context).colorScheme;
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 3,
        padding: EdgeInsets.zero,
        activeTrackColor: colors.primary,
        thumbColor: colors.primary,
        inactiveTrackColor: Colors.white.withValues(alpha: .25),
        secondaryActiveTrackColor: Colors.white.withValues(alpha: .4),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
        overlayShape: SliderComponentShape.noOverlay,
        trackShape: const RoundedRectSliderTrackShape(),
      ),
      child: ContainedSlider(
        slider: Slider(
          value: position,
          max: max,
          secondaryTrackValue: _buffer.inMilliseconds.toDouble().clamp(
            0.0,
            max,
          ),
          semanticFormatterCallback: (value) =>
              formatClock(Duration(milliseconds: value.round())),
          onChangeStart: duration <= Duration.zero
              ? null
              : (value) {
                  _hideTimer?.cancel();
                  setState(() {
                    _dragging = true;
                    _seekValue = value;
                  });
                },
          onChanged: duration <= Duration.zero
              ? null
              : (value) => setState(() => _seekValue = value),
          onChangeEnd: (value) {
            setState(() {
              _dragging = false;
              _seekValue = null;
            });
            if (duration > Duration.zero) {
              _seekTo(Duration(milliseconds: value.round()));
            }
            _scheduleHide();
          },
        ),
      ),
    );
  }

  Widget _toolbar() {
    Widget bar() => PlayerGlassPill(
      radius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          _iconButton(
            _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            _playing ? '暂停' : '播放',
            _togglePlay,
            iconSize: 30,
          ),
          _iconButton(
            Icons.replay_10_rounded,
            '快退 10 秒',
            () => _seekBy(const Duration(seconds: -10)),
          ),
          _iconButton(
            Icons.forward_10_rounded,
            '快进 10 秒',
            () => _seekBy(const Duration(seconds: 10)),
          ),
          const SizedBox(width: 4),
          Text(
            '${formatClock(_seekValue != null ? Duration(milliseconds: _seekValue!.round()) : _position)} / '
            '${formatClock(_duration)}',
            maxLines: 1,
            style: TextStyle(
              color: Colors.white.withValues(alpha: .86),
              fontSize: 13,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const Spacer(),
          _iconButton(
            _fullscreen
                ? Icons.fullscreen_exit_rounded
                : Icons.fullscreen_rounded,
            _fullscreen ? '退出全屏' : '全屏',
            () => unawaited(_toggleFullscreen()),
          ),
        ],
      ),
    );
    if (_kernel == PlaybackKernel.mpv) {
      final player = _player;
      if (player == null) return bar();
      return StreamBuilder<bool>(
        stream: player.stream.playing,
        initialData: player.state.playing,
        builder: (context, _) => StreamBuilder<Duration>(
          stream: player.stream.position,
          initialData: player.state.position,
          builder: (context, _) => bar(),
        ),
      );
    }
    return ValueListenableBuilder<KernelState>(
      valueListenable: _nativeState,
      builder: (context, _, _) => bar(),
    );
  }

  Widget _controlsOverlay() {
    final shown = (_visible || _pinned) && !_locked;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: IgnorePointer(
        ignoring: !shown,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: const Duration(milliseconds: 180),
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Color(0xB3000000)],
              ),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 24, 12, 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 時間條獨立全闊一行，工具列第二行，
                    // 同橫屏播放器排版一致，唔再擠同一行。
                    SizedBox(height: 28, child: _progress()),
                    _toolbar(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _noticeBadge() {
    final notice = _notice;
    if (notice == null) return const SizedBox.shrink();
    return Positioned(
      left: 0,
      right: 0,
      bottom: 104,
      child: IgnorePointer(
        child: Center(
          child: PlayerGlassPill(
            radius: 14,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Text(
              notice,
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
        ),
      ),
    );
  }

  /// FC2 官方 embed 冇 autoplay 參數／API，串流簽名唔抽；
  /// 載入完注入 JS poll 官方播放掣並自動 click，減少一次
  /// 點擊。官方控制列換唔走，播放／進度仍係官方 player。
  Future<void> _autoplayEmbed(InAppWebViewController controller) async {
    try {
      await controller.evaluateJavascript(
        source: '''
(function () {
  var tries = 0;
  var timer = setInterval(function () {
    tries++;
    var button = document.querySelector(
      '.fc2-video-icon_play, .fc2-video-button');
    if (button) {
      button.click();
      clearInterval(timer);
    } else if (tries > 40) {
      clearInterval(timer);
    }
  }, 250);
})();
''',
      );
    } catch (_) {
      // 注入失敗就維持官方播放掣俾用戶自己撳，唔死頁。
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget body;
    if (_isEmbed) {
      body = Stack(
        fit: StackFit.expand,
        children: [
          InAppWebView(
            initialUrlRequest: URLRequest(url: WebUri(widget.drama.trailerUrl)),
            initialSettings: InAppWebViewSettings(
              javaScriptEnabled: true,
              domStorageEnabled: true,
              mediaPlaybackRequiresUserGesture: false,
              allowsInlineMediaPlayback: true,
            ),
            onLoadStop: (controller, url) =>
                unawaited(_autoplayEmbed(controller)),
          ),
          if (_fullscreen)
            Positioned(
              left: 4,
              top: 0,
              child: SafeArea(
                bottom: false,
                child: _iconButton(
                  Icons.arrow_back_rounded,
                  '返回',
                  () => unawaited(_toggleFullscreen()),
                ),
              ),
            ),
          if (_fullscreen)
            Positioned(
              right: 4,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: _iconButton(
                  Icons.fullscreen_exit_rounded,
                  '退出全屏',
                  () => unawaited(_toggleFullscreen()),
                ),
              ),
            ),
        ],
      );
    } else {
      body = LayoutBuilder(
        builder: (context, constraints) {
          // 影片按片源比例 fit（未知先 16:9），控制列 overlay
          // 蓋上面；豎屏預告唔好塞入 16:9 盒俾原生裁切／拉伸。
          final width = constraints.maxWidth;
          final height = constraints.maxHeight;
          final videoWidth = width < height * _aspect
              ? width
              : height * _aspect;
          final videoHeight = videoWidth / _aspect;
          return Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _singleTap,
                child: Center(
                  child: SizedBox(
                    width: videoWidth,
                    height: videoHeight,
                    child: switch (_kernel) {
                      PlaybackKernel.avplayer => const AvPlayerView(),
                      PlaybackKernel.exoplayer => const ExoPlayerView(),
                      PlaybackKernel.mpv =>
                        _controller == null
                            ? const ColoredBox(color: Colors.black)
                            : Video(
                                controller: _controller!,
                                controls: NoVideoControls,
                              ),
                    },
                  ),
                ),
              ),
              if (_error.isNotEmpty)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          zh('预告片播放失败'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.tonal(
                          onPressed: () {
                            _fallback.reset();
                            _wantPlay = true;
                            unawaited(
                              _openKernel(
                                chooseKernel(
                                  priority: widget
                                      .store
                                      .playbackPreferences
                                      .kernelPriority,
                                  available: availablePlaybackKernels(),
                                  plan: _plan,
                                ),
                              ),
                            );
                          },
                          child: Text(zh('重试')),
                        ),
                      ],
                    ),
                  ),
                ),
              _topBar(),
              if (_error.isEmpty) _controlsOverlay(),
              _noticeBadge(),
              PlayerLockOverlay(
                locked: _locked,
                alignments: const [Alignment.centerLeft, Alignment.centerRight],
                padding: const EdgeInsets.symmetric(horizontal: 6),
                onUnlock: _unlock,
                onBlocked: () => _say(zh('已锁定，点击锁图标解锁')),
              ),
            ],
          );
        },
      );
    }
    return PopScope(
      // 全屏時返回先退全屏，唔直接離開頁面；鎖定時同主播放
      // 一致唔俾返回走（之前鎖定照走，鎖形同虛設）。
      canPop: !_fullscreen && !_locked,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_locked) {
          _say(zh('已锁定，点击锁图标解锁'));
        } else if (_fullscreen) {
          unawaited(_toggleFullscreen());
        }
      },
      child: Scaffold(
        appBar: _isEmbed && !_fullscreen
            ? AppBar(
                backgroundColor: Colors.black,
                foregroundColor: Colors.white,
                title: Text(zh('预告片')),
                actions: [
                  _iconButton(
                    Icons.fullscreen_rounded,
                    '全屏',
                    () => unawaited(_toggleFullscreen()),
                  ),
                ],
              )
            : null,
        backgroundColor: Colors.black,
        body: body,
      ),
    );
  }
}

/// 劇照全屏：左右滑／滑鼠拖拉／左右箭咀掣／鍵盤左右鍵、
/// 顯示張數。Windows 滑鼠拖拉要明示 dragDevices 含 mouse
/// （Flutter 預設只認 touch/stylus，桌面拖唔郁），
/// InteractiveViewer 唔好搶 pan（panEnabled=false，保留
/// pinch 縮放），否則拖拉俾佢食晒、PageView 翻唔到頁。
class _JavbusStillsPage extends StatefulWidget {
  const _JavbusStillsPage({
    required this.drama,
    required this.images,
    required this.initial,
  });
  final Drama drama;
  final List<String> images;
  final int initial;

  @override
  State<_JavbusStillsPage> createState() => _JavbusStillsPageState();
}

class _JavbusStillsPageState extends State<_JavbusStillsPage> {
  late final _controller = PageController(initialPage: widget.initial);
  late var _index = widget.initial;
  final _focus = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _go(int delta) {
    final target = (_index + delta).clamp(0, widget.images.length - 1);
    if (target == _index) return;
    _controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _go(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      _go(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _arrow({required bool left, required bool enabled}) => Positioned(
    left: left ? 8 : null,
    right: left ? null : 8,
    top: 0,
    bottom: 0,
    child: Center(
      child: IconButton.filledTonal(
        key: ValueKey(left ? 'javbus-still-prev' : 'javbus-still-next'),
        tooltip: zh(left ? '上一张' : '下一张'),
        onPressed: enabled ? () => _go(left ? -1 : 1) : null,
        icon: Icon(
          left ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text('${_index + 1} / ${widget.images.length}'),
      ),
      body: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(
          children: [
            ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                dragDevices: {
                  PointerDeviceKind.touch,
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.stylus,
                  PointerDeviceKind.trackpad,
                },
              ),
              child: PageView.builder(
                controller: _controller,
                itemCount: widget.images.length,
                onPageChanged: (index) => setState(() => _index = index),
                itemBuilder: (context, index) => InteractiveViewer(
                  panEnabled: false,
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: 800 / 536,
                      child: DramaCover(
                        drama: Drama(
                          id: '${widget.drama.id}:still:$index',
                          source: widget.drama.source,
                          sourceId: widget.drama.sourceId,
                          title: widget.drama.title,
                          cover: widget.images[index],
                        ),
                        details: false,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (widget.images.length > 1) ...[
              _arrow(left: true, enabled: _index > 0),
              _arrow(left: false, enabled: _index < widget.images.length - 1),
            ],
          ],
        ),
      ),
    );
  }
}

/// ⇄ 錨定彈出路由：同模組詳情同名劇下拉同款（掣下方彈出、
/// 撳出面／返回關閉、內容 live 更新唔定格）。
class _VersionsPopupRoute extends PopupRoute<void> {
  _VersionsPopupRoute({required this.anchor, required this.builder});
  final Rect anchor;
  final WidgetBuilder builder;

  @override
  Color? get barrierColor => Colors.transparent;
  @override
  bool get barrierDismissible => true;
  @override
  String? get barrierLabel => zh('关闭搜寻模组现有选单');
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

/// ⇄ 跨已安裝成人可搜尋模組搜同番號：邊搜邊出、每源逾時、
/// 嚴格配對、每行只顯示模組名＋版本（badge／標題／分類判
/// 版本，見 versionBadgeLabels），唔顯示縮圖（同一套封面，
/// 逐行載圖拖慢清單）同集數。排版跟模組 ⇄ 下拉一致。
/// 結果按番號＋已安裝模組清單快取（見 codeVersionsCacheKey），
/// 再按 ⇄ 直接出快取唔重搜；底「刷新版本列表」強制重搜，
/// 模組清單變咗 key 唔同、自動失效重搜。
class _CodeVersionsSheet extends StatefulWidget {
  const _CodeVersionsSheet({required this.store, required this.code});
  final LocalStore store;
  final String code;

  @override
  State<_CodeVersionsSheet> createState() => _CodeVersionsSheetState();
}

class _CodeVersionsSheetState extends State<_CodeVersionsSheet> {
  /// 跨開關清單保留嘅結果快取（app session 內）：key 見
  /// codeVersionsCacheKey，最多留 20 個番號，舊嘅先淘汰。
  static final _cache = <String, List<({SourceSite site, Drama drama})>>{};

  final _results = <({SourceSite site, Drama drama})>[];
  var _searching = true;
  var _doneSources = 0;
  var _totalSources = 0;
  var _generation = 0;

  List<SourceSite> get _sources => widget.store.sources
      .where(
        (site) =>
            site.adult &&
            site.onlineSearch &&
            !site.tabOnly &&
            site.id != javbusSourceId,
      )
      .toList();

  String _cacheKey(List<SourceSite> sources) => codeVersionsCacheKey(
    widget.code,
    [for (final site in sources) '${site.id}|${site.name}|${site.baseUrl}'],
  );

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
        // fix25：本機 7 日持久快取，開返即顯示唔再搜 109 源。
        final raw = widget.store.searchCache['codeVersions:$cacheKey'];
        if (raw is Map) {
          final at = raw['at'];
          final rows = raw['rows'];
          if (at is num &&
              DateTime.now().millisecondsSinceEpoch - at <
                  7 * 24 * 3600 * 1000 &&
              rows is List) {
            cached = <({SourceSite site, Drama drama})>[
              for (final row in rows)
                if (row is Map && row['drama'] is Map)
                  (
                    site: SourceSite.byId('${row['site'] ?? ''}'),
                    drama: Drama.fromJson(
                      Map<String, dynamic>.from(row['drama'] as Map),
                    ),
                  ),
            ].where((row) => row.site.available).toList();
            _cache[cacheKey] = cached;
          }
        }
      }
      if (cached != null) {
        setState(() {
          _results
            ..clear()
            ..addAll(cached!);
          _searching = false;
          _doneSources = sources.length;
          _totalSources = sources.length;
        });
        return;
      }
    }
    setState(() {
      _results.clear();
      _searching = true;
      _doneSources = 0;
      _totalSources = sources.length;
    });
    var index = 0;
    var errors = 0;
    Future<void> worker() async {
      while (index < sources.length) {
        final site = sources[index++];
        try {
          final page = await repository
              .catalog(
                site.id,
                query: widget.code,
                page: 1,
                lane: 'jav-versions',
              )
              .timeout(const Duration(seconds: 12));
          final hits = page.items.where(
            (drama) => dramaMatchesCode(drama, widget.code),
          );
          if (mounted && generation == _generation && hits.isNotEmpty) {
            setState(() {
              for (final drama in hits) {
                _results.add((site: site, drama: drama));
              }
            });
          }
        } catch (_) {
          // 單源逾時／出錯唔阻其他源。
          errors++;
        }
        if (mounted && generation == _generation) {
          setState(() => _doneSources++);
        }
      }
    }

    await Future.wait([for (var i = 0; i < 5; i++) worker()]);
    if (generation == _generation && (errors == 0 || _results.isNotEmpty)) {
      // 全軍覆沒（冇結果又出錯）唔入快取，下次再按重試；
      // 部分源失敗但有結果照快取，唔齊就撳刷新重搜。
      _cache.remove(cacheKey);
      _cache[cacheKey] = List.of(_results);
      unawaited(
        widget.store.saveSearchCacheEntry('codeVersions:$cacheKey', {
          'at': DateTime.now().millisecondsSinceEpoch,
          'rows': [
            for (final row in _results)
              {'site': row.site.id, 'drama': row.drama.toJson()},
          ],
        }),
      );
      while (_cache.length > 20) {
        _cache.remove(_cache.keys.first);
      }
    }
    if (mounted && generation == _generation) {
      setState(() => _searching = false);
    }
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
                        zhContent(versionBadgeLabels(row.drama).join('、')),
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
                    ListTile(title: Text(zh('未找到搜寻模组现有'))),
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
                          Text(zh('正在搜索 $_doneSources/$_totalSources 个站源')),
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

/// 女優頭像：有 JavDB／JavBus 頭像直接用；冇就經頭像解析鏈
/// 後備（gfriends 本地索引 → JavDB，結果快取本機，見
/// cast_avatar.dart），查唔到顯示首字佔位。日本AV／女優頁
/// 頭像以 JavDB 為主源，呢度只係空頭像時嘅後備。
class _ActressAvatar extends StatefulWidget {
  const _ActressAvatar({
    required this.store,
    required this.actressId,
    required this.name,
    required this.avatar,
  });
  final LocalStore store;
  final String actressId;
  final String name;
  final String avatar;

  @override
  State<_ActressAvatar> createState() => _ActressAvatarState();
}

class _ActressAvatarState extends State<_ActressAvatar> {
  String _resolved = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_ActressAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.avatar != widget.avatar || oldWidget.name != widget.name) {
      _resolved = '';
      _load();
    }
  }

  void _load() {
    // 詳情頭像跟 JavDB 一致：有站源頭像唔解析唔蓋，
    // 解析鏈只做空頭像後備，避免點入詳情頭像跳變。
    if (widget.avatar.trim().isNotEmpty) return;
    if (widget.name.trim().isEmpty) return;
    final name = widget.name;
    castAvatarResolver(widget.store)
        .resolve(
          actressDisplayName(name),
          forceRefreshNegative: true,
          adult: true,
        )
        .then((url) {
          // 列表回收重用 widget 換咗人：舊解析結果唔好寫入
          // 新女優頭像（錯人頭像）。
          if (mounted && widget.name == name && url != null && url.isNotEmpty) {
            setState(() => _resolved = url);
          }
        })
        .catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final avatar = widget.avatar.isNotEmpty ? widget.avatar : _resolved;
    // fix26：冇頭像／載入失敗一律首字佔位，唔出 movie 圖示
    // 或者 refresh 掣扮 reload（詳情演員、追劇女優共用呢度）。
    final initial = InitialAvatar(name: actressDisplayName(widget.name));
    if (avatar.isEmpty) return initial;
    return ClipOval(
      child: DramaCover(
        drama: _actressDrama(widget.actressId, widget.name, avatar),
        radius: 999,
        details: false,
        placeholder: initial,
        retryable: false,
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
    this.sourceId = javbusSourceId,
  });
  final LocalStore store;
  final String sourceId;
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
        _actressDrama(
          widget.actressId,
          widget.name,
          widget.avatar,
          widget.sourceId,
        ),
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
      appBar: AppBar(title: Text(zhContent(actressDisplayName(name)))),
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
                      child: _ActressAvatar(
                        store: widget.store,
                        actressId: widget.actressId,
                        name: name,
                        avatar: avatar,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        zhContent(name),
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
                child: AdultCoverBlurScope(
                  enabled: widget.store.blurAdultCoversFor(widget.sourceId),
                  child: _PagedGrid(
                    store: widget.store,
                    actresses: false,
                    identity: '${widget.sourceId}-star:${widget.actressId}',
                    coverAspect: widget.store.coverCardAspectFor(
                      widget.sourceId,
                      'star',
                    ),
                    displayMode: widget.store.catalogDisplayMode,
                    load: (page, force, lane) => repository.catalog(
                      widget.sourceId,
                      category: widget.actressId.startsWith('fc2db-')
                          ? 'fc2db-actress:${widget.actressId.substring(6)}'
                          : 'star:${widget.actressId}',
                      page: page,
                      force: force,
                      lane: lane,
                    ),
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
  const JavbusSearchPage({
    super.key,
    required this.store,
    this.sourceId = javbusSourceId,
    this.initialQuery = '',
  });
  final LocalStore store;
  final String sourceId;
  final String initialQuery;

  @override
  State<JavbusSearchPage> createState() => _JavbusSearchPageState();
}

class _JavbusSearchPageState extends State<JavbusSearchPage> {
  late final _query = TextEditingController(text: widget.initialQuery);
  var _submitted = '';
  var _tab = 0; // 0 番號 1 女優

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.trim().isNotEmpty) {
      _submitted = widget.initialQuery.trim();
      _tab = javbusSearchTabFor(_submitted);
    }
  }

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
            autofocus: widget.initialQuery.isEmpty,
            onSubmitted: _submit,
            letterKeyboard: widget.store.televisionKeyboard,
          ),
        ),
      ),
      // 搜尋結果封面同其他日本AV頁一樣跟模糊開關（之前漏咗
      // scope，開咗模糊搜尋頁照出清封面）；ListenableBuilder
      // 令詳情頁切換眼仔返嚟即時跟返。
      body: ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) => AdultCoverBlurScope(
          enabled: widget.store.blurAdultCoversFor(widget.sourceId),
          child: SafeArea(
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
                        child: Row(
                          spacing: 6,
                          children: [
                            for (final (tab, label) in [(0, '番号'), (1, '女优')])
                              FocusRing(
                                radius: 999,
                                child: GlassChip(
                                  label: zh(label),
                                  selected: _tab == tab,
                                  onTap: () => setState(() => _tab = tab),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: _tab == 1
                            ? _PagedGrid(
                                key: ValueKey(
                                  'search-star-${widget.sourceId}-$_submitted',
                                ),
                                store: widget.store,
                                actresses: true,
                                displayMode: widget.store.catalogDisplayMode,
                                emptyText: '未找到女优',
                                load: (page, force, lane) => page == 1
                                    ? repository.catalog(
                                        widget.sourceId,
                                        category: 'searchstar:$_submitted',
                                        page: 1,
                                        force: force,
                                        lane: lane,
                                      )
                                    : Future.value(
                                        CatalogPage(const [], hasMore: false),
                                      ),
                              )
                            : _PagedGrid(
                                key: ValueKey(
                                  'search-code-${widget.sourceId}-$_submitted',
                                ),
                                store: widget.store,
                                actresses: false,
                                displayMode: widget.store.catalogDisplayMode,
                                emptyText: '未找到番号',
                                load: (page, force, lane) =>
                                    // fix25：FC2 番號搜尋行 fc2db。
                                    RegExp(
                                      r'^(FC2-PPV-)?\d{6,7}$',
                                      caseSensitive: false,
                                    ).hasMatch(_submitted)
                                    ? repository.catalog(
                                        widget.sourceId,
                                        category: 'fc2db-search:$_submitted',
                                        page: page,
                                        force: force,
                                        lane: lane,
                                      )
                                    : repository.catalog(
                                        widget.sourceId,
                                        query: _submitted,
                                        page: page,
                                        force: force,
                                        lane: lane,
                                      ),
                              ),
                      ),
                    ],
                  ),
          ),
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
        // TMDB 演員追蹤唔入日本AV女優格（影視 tab「已追踪」睇）。
        final all = sortedActressFollows([
          for (final follow in store.actressFollows)
            if (!follow.id.startsWith('tmdb:person:')) follow,
        ]);
        final follows = [
          for (final follow in all)
            if (actressFollowMatches(follow.name, query)) follow,
        ];
        if (follows.isEmpty) {
          return Center(child: Text(zh(all.isEmpty ? '尚未追踪女优' : '没有匹配的女优')));
        }
        // fix26：追劇日本AV女優頁改格仔排法，名喺頭像下面，
        // 同女優 tab 一致；格仔由左排起，闊屏唔置中飛右。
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
              padding: EdgeInsets.fromLTRB(inset, 12, inset, 96),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                crossAxisSpacing: 12,
                mainAxisSpacing: 16,
                // 圓頭像（卡闊）＋名一行＋新作提示一行。
                mainAxisExtent: tile + 64,
              ),
              itemCount: follows.length,
              itemBuilder: (context, index) {
                final follow = follows[index];
                return InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => openPage<void>(
                    context,
                    (_) => JavbusActressPage(
                      store: store,
                      sourceId: javbusSourceId,
                      actressId: follow.id,
                      name: follow.name,
                      avatar: follow.avatar,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Stack(
                        children: [
                          AspectRatio(
                            aspectRatio: 1,
                            child: _ActressAvatar(
                              store: store,
                              actressId: follow.id,
                              name: follow.name,
                              avatar: follow.avatar,
                            ),
                          ),
                          if (follow.hasNew)
                            const Positioned(
                              right: 0,
                              top: 0,
                              child: Badge(label: Text('NEW')),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        zhContent(actressDisplayName(follow.name)),
                        maxLines: 1,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: follow.hasNew ? Colors.red : null,
                        ),
                      ),
                      if (follow.hasNew)
                        Text(
                          zh('有 ${follow.newSlugs.length} 部新作'),
                          maxLines: 1,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.red,
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                );
              },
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
          .catalog(
            javbusSourceId,
            category: 'searchstar:$candidate',
            page: 1,
            lane: 'jav-actress-lookup',
          )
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

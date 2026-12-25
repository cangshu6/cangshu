import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../drama_feed.dart';
import '../../explore_feed.dart';
import '../../library_login.dart';
import '../../local_store.dart';
import '../../zh_script.dart';
import '../../models.dart';
import '../../webview_bridge.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../shell/app_shell.dart';
import '../theme/arcane.dart';
import '../theme/motion.dart';
import '../detail/detail_page.dart';
import '../widgets/bar_button.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/catalog_display_toggle.dart';
import '../widgets/cover_aspect_toggle.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_open.dart';
import '../widgets/filter_bar.dart';
import '../widgets/follow_button.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/source_bar.dart';
import '../widgets/self_heal.dart';
import '../widgets/status_view.dart';
import '../modules/browser_auth_view.dart';
import '../modules/module_form_login_view.dart';
import '../modules/module_qr_login_view.dart';
import '../modules/modules_page.dart';
import '../settings/captcha_account_view.dart';
import '../shortvideo/short_video_feed_page.dart';
import 'explore_hero.dart';
import 'folder_page.dart';
import 'source_actions.dart';

class ExplorePage extends StatefulWidget {
  const ExplorePage({
    super.key,
    required this.store,
    this.sourceScope,
    this.scopeKey,
  });
  final LocalStore store;

  /// 分頁專用站源範圍（例如 MacCMS 分頁）：非 null 時站源選擇只列
  /// [sourceScope] 入面嘅站源，選擇存喺 [scopeKey] 專用鍵，同探索
  /// 頁嘅全域選擇互不干擾。
  final List<String>? sourceScope;
  final String? scopeKey;

  @override
  State<ExplorePage> createState() => ExplorePageState();
}

class ExplorePageState extends State<ExplorePage> {
  ExploreFeed? _explore;
  final _scroll = ScrollController();
  final _search = TextEditingController();
  final _tabsKey = GlobalKey();
  final _refreshKey = GlobalKey<PullRefreshState>();
  final _pages = <String, _CategoryPageState>{};
  PageController? _pager;
  String? _pagerSource;
  int? _pagerTarget;
  bool _paged = false;
  bool _dragging = false;
  String _shown = '';

  /// Arcane 首页/分类页切换：false=首页横向行，true=分类页
  /// （胶囊+三列网格）。只在影视/动漫/短剧手机版生效，换源
  /// 回首页。分类页系统返回先回首页，不直接回大厅。
  bool _arcaneCategory = false;
  String _arcaneSourceId = '';

  /// Arcane 深色范围：无 scopeKey=影视，anime/shortdrama；
  /// 漫画 comic、影视库 maccms 不进，保持原样。
  bool get _arcaneScope =>
      widget.scopeKey == null ||
      const {'anime', 'shortdrama'}.contains(widget.scopeKey);

  /// 登入提示自動重載守衛：記低上次因「已登入」觸發分類重載的
  /// （站源＋登入保存時間）鍵，避免空狀態 build 時重複重載。
  String _loginReloadKey = '';

  /// 本分頁在「模糊限制級封面」設定中的鍵：專用範圍分頁（影視庫）
  /// 用其 scopeKey，探索頁用 'explore'，各分頁開關互不干擾。
  String get _tabKey => widget.scopeKey ?? 'explore';

  bool get _adultBlurOn => widget.store.blurAdultCoversFor(_tabKey);

  /// 本分頁的站源範圍內是否有限制級站源（綠色模式下限制級站源
  /// 已隱藏，不顯示開關）。判定跟站源分組一致：adult 旗標。
  bool get _hasAdultInScope {
    if (!widget.store.showAdultContent) return false;
    final scope = widget.sourceScope;
    if (scope != null) return scope.any(SourceSite.isAdult);
    return widget.store.exploreSources.any((site) => site.adult);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _explore ??= ExploreFeed(
      AppScope.of(context).repository,
      widget.store,
      sourceScope: widget.sourceScope,
      scopeKey: widget.scopeKey,
    );
  }

  @override
  void didUpdateWidget(ExplorePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 站源範圍變咗（例如影視庫伺服器清單加減源）：重建 feed，
    // 否則舊範圍會一直用到重啟。
    if (!listEquals(oldWidget.sourceScope, widget.sourceScope) ||
        oldWidget.scopeKey != widget.scopeKey) {
      _explore?.dispose();
      _explore = ExploreFeed(
        AppScope.of(context).repository,
        widget.store,
        sourceScope: widget.sourceScope,
        scopeKey: widget.scopeKey,
      );
      _pages.clear();
      _pager?.dispose();
      _pager = null;
      _pagerSource = null;
      _pagerTarget = null;
      _paged = false;
      _shown = '';
    }
  }

  @override
  void dispose() {
    _explore?.dispose();
    _pager?.dispose();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  ScrollController? get _activeScroll =>
      _paged ? _pages[_explore?.tab.id]?.scroll : _scroll;

  GlobalKey<PullRefreshState>? get _activeRefresh =>
      _paged ? _pages[_explore?.tab.id]?.refresh : _refreshKey;

  Future<void> refresh() async {
    final scroll = _activeScroll;
    if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
    await _explore?.refresh();
  }

  void ensureCategories() => _explore?.ensureCategories();

  /// 分類載入完成但冇 tab 的空狀態。申報咗登入的模組（同登入與
  /// 驗證中心同一判定：有 account 能力＋effectiveAuth）未登入時
  /// 出「需要登入」提示＋登入掣（行返模組申報的登入流程），唔好
  /// 得個冇下文的「暫無分類」；已登入/已保存過就照舊出暫無分類，
  /// 並自動重載一次分類（登入完成後唔使手動刷新）。
  Widget _noCategoriesState(ExploreFeed explore, SourceSite source) {
    final auth = source.effectiveAuth;
    if (!source.account || auth == null) {
      return _plainEmptyState(explore, source);
    }
    final repository = AppScope.of(context).repository;
    return FutureBuilder<bool?>(
      future: LibraryLogin.loggedInOrNull(repository, source.id),
      builder: (context, snapshot) {
        final savedAt = widget.store.loginSavedAt(source.id);
        // 同登入與驗證中心一致：模組確認已登入、或者本機保存過
        // 登入狀態，都當已登入，唔再出登入提示。
        final done = snapshot.data == true || savedAt != null;
        if (!done &&
            !snapshot.hasData &&
            snapshot.connectionState == ConnectionState.waiting) {
          return const StatusView.loading();
        }
        if (done) {
          // 登入狀態剛保存（登入頁返回後 store 通知重建）：自動
          // 重載分類一次，鍵守衛避免重複觸發。
          final key =
              '${source.id}|${savedAt?.millisecondsSinceEpoch ?? 'in'}';
          if (key != _loginReloadKey) {
            _loginReloadKey = key;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) explore.ensureCategories();
            });
          }
          return _plainEmptyState(explore, source);
        }
        return StatusView(
          title: '需要登入',
          message: explore.categoriesError.isNotEmpty
              ? '「${source.displayName}」${explore.categoriesError}'
              : zh('「${source.displayName}」需登录后才可查看内容。'),
          icon: Icons.lock_outline_rounded,
          action: '刷新',
          onAction: () => unawaited(explore.refresh()),
          extra: _loginButton(explore, source, auth),
        );
      },
    );
  }

  Widget _plainEmptyState(ExploreFeed explore, SourceSite source) =>
      StatusView(
        title: '暂无分类',
        message: explore.categoriesError.isNotEmpty
            ? '「${source.displayName}」${explore.categoriesError}'
            : '「${source.displayName}」暂未返回内容分类，请稍后重试。',
        icon: Icons.category_outlined,
        action: '刷新',
        onAction: () => unawaited(explore.refresh()),
      );

  /// 登入提示的登入掣：跟模組申報的登入方式出返對應入口（同
  /// 登入與驗證中心 _LoginCard 一致）。保存成功後清登入狀態
  /// cache 並重載分類。
  Widget? _loginButton(
    ExploreFeed explore,
    SourceSite source,
    ModuleAuth auth,
  ) {
    void onSaved() {
      LibraryLogin.invalidate(source.id);
      _loginReloadKey =
          '${source.id}|${widget.store.loginSavedAt(source.id)?.millisecondsSinceEpoch ?? 'in'}';
      explore.ensureCategories();
      if (mounted) setState(() {});
    }

    if (auth.isCaptcha) {
      return captchaAccountAvailable(source.id)
          ? CaptchaAccountButton(source: source.id, label: auth.entryLabel)
          : null;
    }
    if (auth.isQr) {
      return QrAuthButton(
        source: source.id,
        label: auth.entryLabel,
        onSaved: onSaved,
      );
    }
    if (auth.isForm) {
      return ModuleFormLoginButton(
        source: source.id,
        label: auth.entryLabel,
        onSaved: onSaved,
      );
    }
    if (auth.isBrowser && WebViewBridge.supported) {
      return BrowserAuthButton(
        source: source.id,
        label: auth.entryLabel,
        onSaved: onSaved,
      );
    }
    return null;
  }

  void reselect() {
    final scroll = _activeScroll;
    if (scroll == null || !scroll.hasClients) return;
    if (scroll.offset <= 0) {
      unawaited(_activeRefresh?.currentState?.show());
      return;
    }
    unawaited(
      scroll.animateTo(
        0,
        duration: Motion.of(context, Motion.long),
        curve: Motion.enter,
      ),
    );
  }

  void _selectTab(String id) {
    if (id != _explore!.tab.id) {
      _explore!.select(id);
      return;
    }
    final scroll = _activeScroll;
    if (scroll == null || !scroll.hasClients || scroll.offset <= 0) return;
    unawaited(
      scroll.animateTo(
        0,
        duration: Motion.of(context, Motion.long),
        curve: Motion.enter,
      ),
    );
  }

  void _open(Drama drama, {bool autoplay = false}) {
    final explore = _explore;
    if (openFolderIfMarked(
      context,
      widget.store,
      explore?.source ?? SourceSite.byId(drama.source),
      explore?.tab,
      drama,
    )) {
      return;
    }
    if (openDramaSearchIfMarked(context, widget.store, drama) != null) return;
    openPage<void>(
      context,
      (_) => DetailPage(
        store: widget.store,
        drama: drama,
        autoplay: autoplay,
        coverAspect: explore == null
            ? null
            : widget.store.coverCardAspectFor(
                explore.source?.id ?? '',
                explore.tab.id,
              ),
      ),
    );
  }

  Future<void> _pickCategory(BuildContext anchor) async {
    final explore = _explore!;
    final value = await showChoicePanel<String>(
      context: anchor,
      title: zh('全部分类'),
      options: [for (final tab in explore.tabs) ChoiceOption(tab.id, zhContent(tab.name))],
      selected: explore.tab.id,
      grid: ChoiceGrid.categories,
    );
    if (value != null) explore.select(value);
  }

  void _searchSubmitted(SourceSite source, String query) {
    if (query.trim().isEmpty) return;
    _search.clear();
    openSearch(context, widget.store, source, query: query, scoped: true);
  }

  /// The source bar shown above the content. [full] adds the
  /// cover-blur toggle and cover-aspect toggle, which only make
  /// sense once a real tab is on screen; the empty/loading states
  /// use the slim version so the source switcher is always there.
  Widget _sourceBar(
    ExploreFeed explore,
    SourceSite source, {
    required bool desktop,
    bool full = true,
  }) {
    return SourceBar(
      source: source.displayName,
      searchController: _search,
      recentSearches: widget.store.recentSearches,
      onForgetSearch: (query) =>
          widget.store.forgetSearch(query).catchError((Object _) {}),
      onSwitchSource: (anchor) => pickSource(
        anchor,
        widget.store,
        sourceScope: widget.sourceScope,
        scopeKey: widget.scopeKey,
      ),
      onOpenSearch: () =>
          openSearch(context, widget.store, source, scoped: true),
      onSearchSubmitted: (query) => _searchSubmitted(source, query),
      leading: [
        // 分頁專用「模糊限制級封面」開關：只在本分頁站源範圍有限制級
        // 站源時出現，開關狀態按分頁分開保存；其餘情況維持原有全域
        // 模糊封面按鈕（需先在設定開啟），同一時間只出現一個眼睛按鈕。
        if (full && _hasAdultInScope)
          BarButton(
            icon: _adultBlurOn
                ? Icons.visibility_off_rounded
                : Icons.visibility_rounded,
            tooltip: zh(_adultBlurOn ? '显示限制级封面' : '模糊限制级封面'),
            onPressed: () => unawaited(
              widget.store
                  .setBlurAdultCoversFor(_tabKey, !_adultBlurOn)
                  .catchError((Object _) {}),
            ),
          )
        else if (full && widget.store.blurCoversButton)
          if (CoverBlurScope.of(context) case final blur?)
            BarButton(
              icon: blur.mode != CoverBlur.off
                  ? Icons.visibility_off_rounded
                  : Icons.visibility_rounded,
              tooltip: blur.mode != CoverBlur.off
                  ? zh('显示封面')
                  : zh('模糊封面'),
              onPressed: blur.onToggle,
            ),
      ],
      actions: [
        if (full)
          CoverAspectToggle(
            value: widget.store.coverCardAspectFor(source.id, explore.tab.id),
            onChanged: (mode) => unawaited(
              widget.store
                  .setCoverCardAspectFor(source.id, explore.tab.id, mode)
                  .catchError((Object _) {}),
            ),
          ),
        if (full)
          CatalogDisplayToggle(
            value: widget.store.catalogDisplayMode,
            onChanged: (mode) => unawaited(
              widget.store.setCatalogDisplayMode(mode).catchError((Object _) {}),
            ),
          ),
        if (desktop)
          BarButton(
            icon: Icons.refresh_rounded,
            tooltip: zh('刷新'),
            onPressed: explore.refresh,
          ),
      ],
    );
  }

  void _resetScroll(ExploreFeed explore, {required bool deferred}) {
    final source = '${explore.source?.id}|';
    final shown = '$source${explore.tab.id}';
    if (shown == _shown) return;
    final switched = _shown.startsWith(source);
    _shown = shown;
    if (deferred && switched) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _toTop());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_explore!, widget.store]),
    builder: (context, _) {
      final explore = _explore!;
      final source = explore.source;
      final form = AppScope.formFactorOf(context);
      final television = form == FormFactor.television;
      final desktop = form == FormFactor.window;
      // Arcane 手机版不用左右滑分类 pager：首页横向行 +
      // 分类页胶囊切换，单纵向滚动。
      final arcane =
          _arcaneScope &&
          form == FormFactor.phone &&
          source != null &&
          !source.shortVideo;
      if (source != null && source.id != _arcaneSourceId) {
        _arcaneSourceId = source.id;
        _arcaneCategory = false;
      }
      _paged = _swipes(form) && !arcane;
      if (!_paged) _resetScroll(explore, deferred: false);
      if (source == null) {
        // 空状态照漫画页那种：大图标+标题+说明+按钮居中，文案按
        // 子软件 scope 分开（scopeKey: comic/anime/shortdrama，
        // 无 scopeKey 即影视）。scoped 分頁以本 scope 的源清单
        // 是否为空判定「还没导入」，不看全域有没有别的子软件的源；
        // 清单非空但当前源不可用（全被停用等）才出「暂无可用」。
        final scopeLabel = switch (widget.scopeKey) {
          'comic' => '漫画',
          'anime' => '动漫',
          'shortdrama' => '短剧',
          _ => '影视',
        };
        // 只有模块 scope 分頁（comic/anime/shortdrama）按本 scope
        // 清单判定；影视库（maccms）等其他 scoped 分頁沿用旧判定。
        final noScopedSources =
            const {'comic', 'anime', 'shortdrama'}.contains(widget.scopeKey)
            ? (widget.sourceScope?.isEmpty ?? SourceSite.values.isEmpty)
            : SourceSite.values.isEmpty;
        final emptyPage = Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                if (!television) const PageHeader(title: '发现'),
                Expanded(
                  child: noScopedSources
                      ? StatusView(
                          title: '还没有$scopeLabel源',
                          message:
                              '在「我的 › 模块」里导入$scopeLabel模块后，这里就能看$scopeLabel了。',
                          icon: Icons.extension_off_rounded,
                          action: '导入$scopeLabel源',
                          onAction: () => openPage<void>(
                            context,
                            (_) => ModulesPage(
                              store: widget.store,
                              scope: widget.scopeKey,
                            ),
                          ),
                        )
                      : StatusView(
                          title: '暂无可用站源',
                          message: '请在 我的 › 模块 中开启站源。',
                          icon: Icons.public_off_rounded,
                          action: '管理站源',
                          onAction: () => openPage<void>(
                            context,
                            (_) => ModulesPage(
                              store: widget.store,
                              scope: widget.scopeKey,
                            ),
                          ),
                        ),
                ),
              ],
            ),
          ),
        );
        return _arcaneScope && form == FormFactor.phone
            ? ArcaneTheme.wrap(context, emptyPage)
            : emptyPage;
      }
      final inset = switch (form) {
        FormFactor.phone => 16.0,
        FormFactor.pad || FormFactor.window => 24.0,
        FormFactor.television => televisionInset,
      };
      if (explore.tabs.isEmpty) {
        // No "全部" placeholder tab any more: while categories load
        // show a loading state, and if the module returns none show
        // an empty state with a retry instead of a dead tab. The
        // SourceBar stays mounted either way so the user can always
        // switch to another source — never a dead end.
        final loadingPage = Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                if (!television)
                  _sourceBar(explore, source, desktop: desktop, full: false),
                Expanded(
                  child: explore.categoriesLoaded
                      ? _noCategoriesState(explore, source)
                      : DramaGridSkeleton(
                          coverAspect: widget.store.coverCardAspectFor(
                            source.id,
                            '',
                          ),
                          padding: EdgeInsets.fromLTRB(
                            inset,
                            desktop ? 20 : 16,
                            inset,
                            0,
                          ),
                        ),
                ),
              ],
            ),
          ),
        );
        return arcane ? ArcaneTheme.wrap(context, loadingPage) : loadingPage;
      }
      final tabs = Padding(
        padding: EdgeInsets.symmetric(
          horizontal: form == FormFactor.phone ? 0 : inset,
        ),
        child: CategoryTabs<String>(
          key: _tabsKey,
          options: [
            for (final tab in explore.tabs) ChoiceOption(tab.id, zhContent(tab.name)),
          ],
          selected: explore.tab.id,
          pager: _paged && !source.shortVideo ? _pagerFor(explore) : null,
          onSelected: _selectTab,
          onShowAll: _pickCategory,
        ),
      );
      if (arcane) {
        return ArcaneTheme.wrap(
          context,
          AdultCoverBlurScope(
            enabled: _adultBlurOn,
            child: _arcaneCategory
                ? _arcaneCategoryPage(explore, source, inset)
                : _arcaneHomePage(explore, source, desktop: desktop),
          ),
        );
      }
      return AdultCoverBlurScope(
        enabled: !television && _adultBlurOn,
        child: Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                if (!television)
                  // 錯誤／空狀態時站源列必須常駐可見：HideOnScroll 喺
                  // 冇得捲嘅狀態頁收埋咗就冇辦法換源，會變死胡同。
                if ((explore.feed?.error.isNotEmpty ?? false) ||
                    (explore.feed?.items.isEmpty ?? false))
                  _sourceBar(explore, source, desktop: desktop)
                else
                  HideOnScroll(
                    alignment: Alignment.bottomCenter,
                    child: _sourceBar(explore, source, desktop: desktop),
                  ),
                if (!television || (explore.feed?.items.isEmpty ?? true)) tabs,
                Expanded(
                  child: source.shortVideo
                      ? ShortVideoFeedPage(
                          key: ValueKey('${source.id}|${explore.tab.id}'),
                          store: widget.store,
                          source: source,
                          feed: explore.feedOf(explore.tab),
                          categoryName: explore.tab.name,
                          // 內容捲入玻璃導覽列底下，覆蓋層要抬高避開藥丸。
                          bottomInset: ShellBottomInset.of(context),
                        )
                      : _paged
                      ? _pagerView(explore, inset, tabs)
                      : _content(
                          explore,
                          explore.tab,
                          explore.feedOf(explore.tab),
                          inset,
                          television,
                          tabs,
                          _scroll,
                          _refreshKey,
                        ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  bool _swipes(FormFactor form) =>
      form == FormFactor.phone || form == FormFactor.pad;

  PageController _pagerFor(ExploreFeed explore) {
    final source = explore.source?.id;
    final pager = _pager;
    if (pager != null && source == _pagerSource) return pager;
    if (pager != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => pager.dispose());
    }
    _pagerSource = source;
    _pagerTarget = null;
    _dragging = false;
    final index = explore.tabs.indexWhere((tab) => tab.id == explore.tab.id);
    return _pager = PageController(initialPage: math.max(index, 0));
  }

  Widget _pagerView(ExploreFeed explore, double inset, Widget tabs) {
    final pager = _pagerFor(explore);
    final pages = explore.tabs;
    final index = pages.indexWhere((tab) => tab.id == explore.tab.id);
    if (index >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _follow(index));
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _pageScrolled,
      child: PageView.builder(
        key: ValueKey(explore.source?.id),
        controller: pager,
        itemCount: pages.length,
        itemBuilder: (context, index) {
          final tab = pages[index];
          return _CategoryPage(
            key: ValueKey(tab.id),
            id: tab.id,
            pages: _pages,
            builder: (context, page) {
              final feed = explore.feedOf(tab);
              final warm = page.warm ??= feed.items.isNotEmpty;
              return _content(
                explore,
                tab,
                feed,
                inset,
                false,
                tabs,
                page.scroll,
                page.refresh,
                fade: !warm,
              );
            },
          );
        },
      ),
    );
  }

  bool _pageScrolled(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _dragging = true;
      _pagerTarget = null;
    } else if (notification is ScrollEndNotification && _dragging) {
      _dragging = false;
      final explore = _explore!;
      final page = _pager?.page?.round();
      final pages = explore.tabs;
      if (page != null && page >= 0 && page < pages.length) {
        explore.select(pages[page].id);
      }
    }
    return false;
  }

  void _follow(int index) {
    final pager = _pager;
    if (!mounted || pager == null || !pager.hasClients || _dragging) return;
    final page = pager.page;
    if (page == null || _pagerTarget == index) return;
    if ((page - index).abs() < .01) return;
    final from = page.round();
    if ((index - from).abs() > 1) {
      pager.jumpToPage(index > from ? index - 1 : index + 1);
    }
    _pagerTarget = index;
    unawaited(
      pager
          .animateToPage(
            index,
            duration: Motion.of(context, Motion.long),
            curve: Motion.standard,
          )
          .whenComplete(() {
            if (_pagerTarget == index) _pagerTarget = null;
          }),
    );
  }

  void _toTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Widget _content(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    double inset,
    bool television,
    Widget tabs,
    ScrollController scroll,
    GlobalKey<PullRefreshState> refreshKey, {
    bool fade = true,
    bool arcane = false,
  }) {
    // Arcane 分类页照截图：没有 hero 大卡，首项不被 hero 吃掉。
    final hero = arcane ? null : _hero(explore, tab);
    final items = arcane ? feed.items : explore.itemsIn(tab);
    // The filter bar stays mounted above every content state — grid,
    // loading, error, and empty — so it never disappears when a filter
    // yields zero results, and its expanded state survives the switch
    // (the same bar instance, not a fresh one per branch). Before this,
    // the bar only lived inside the grid's slivers, so an empty result
    // dropped the user onto a status page with no way to change the
    // picks that produced it.
    final bar = _filterBar(explore, tab, inset);
    final Widget content;
    if (feed.items.isEmpty) {
      content = FadeSwitcher(
        child: _status(
          feed,
          inset,
          widget.store.coverCardAspectFor(explore.source?.id ?? '', tab.id),
        ),
      );
    } else {
      final phone = AppScope.formFactorOf(context) == FormFactor.phone;
      final desktop = AppScope.formFactorOf(context) == FormFactor.window;
      content = FadeIn(
        enabled: fade,
        child: _grid(
          explore,
          tab,
          feed,
          hero,
          items,
          inset,
          television,
          tabs,
          phone,
          desktop,
          scroll,
          refreshKey,
          arcane: arcane,
        ),
      );
    }
    if (bar == null) return content;
    return Column(
      children: [
        bar,
        Expanded(child: content),
      ],
    );
  }

  Widget? _filterBar(ExploreFeed explore, CatalogCategory tab, double inset) {
    final groups = explore.filterGroupsIn(tab);
    if (groups.isEmpty) return null;
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
      child: FilterBar(
        groups: groups,
        picks: explore.filterPicksIn(tab),
        onPick: (groupId, optionId) =>
            explore.setFilterPick(tab, groupId, optionId),
      ),
    );
  }

  Widget _status(DramaFeed feed, double inset, String coverAspect) {
    if (feed.loading) {
      final desktop = AppScope.formFactorOf(context) == FormFactor.window;
      return DramaGridSkeleton(
        key: const ValueKey('loading'),
        coverAspect: coverAspect,
        padding: EdgeInsets.fromLTRB(inset, desktop ? 20 : 16, inset, 0),
      );
    }
    if (feed.error.isNotEmpty) {
      return ErrorStatusView(
        key: const ValueKey('error'),
        title: '暂时无法加载',
        message: feed.error,
        icon: Icons.cloud_off_rounded,
        source: _explore?.source?.id ?? '',
        store: widget.store,
        verify: webViewVerifier(context),
        onRetry: () => feed.reload(force: true),
      );
    }
    return StatusView(
      key: const ValueKey('empty'),
      title: '这里还没有剧',
      message: '换一个分类看看',
      icon: Icons.inbox_outlined,
      action: '刷新',
      onAction: () => feed.reload(force: true),
    );
  }

  Widget _grid(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    Widget? hero,
    List<Drama> items,
    double inset,
    bool television,
    Widget tabs,
    bool phone,
    bool desktop,
    ScrollController controller,
    GlobalKey<PullRefreshState> refreshKey, {
    bool arcane = false,
  }) {
    final heroSection = hero == null
        ? const SizedBox(key: ValueKey('none'), width: double.infinity)
        : Padding(
            key: hero.key,
            padding: EdgeInsets.fromLTRB(inset, phone ? 12 : 16, inset, 0),
            child: hero,
          );
    return LayoutBuilder(
      builder: (context, constraints) {
        final scroll = CustomScrollView(
          controller: controller,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (television)
              SliverPadding(
                padding: const EdgeInsets.only(top: 8),
                sliver: SliverToBoxAdapter(child: tabs),
              ),
            SliverToBoxAdapter(
              child: television
                  ? heroSection
                  : AnimatedSize(
                      key: ValueKey(tab.id),
                      duration: Motion.of(context, Motion.long),
                      curve: Motion.enter,
                      alignment: Alignment.topCenter,
                      clipBehavior: Clip.none,
                      child: FadeSwitcher(
                        alignment: Alignment.topCenter,
                        child: heroSection,
                      ),
                    ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(inset, desktop ? 20 : 16, inset, 0),
              sliver: arcane
                  ? ArcaneSliverGrid(
                      width: constraints.maxWidth - inset * 2,
                      items: items,
                      coverAspect: widget.store.coverCardAspectFor(
                        explore.source?.id ?? '',
                        tab.id,
                      ),
                      onOpen: (_, drama) => _open(drama),
                      onMore: (drama) =>
                          quickFollow(context, widget.store, drama),
                    )
                  : DramaSliverGrid(
                width: constraints.maxWidth - inset * 2,
                items: items,
                coverAspect: widget.store.coverCardAspectFor(
                  explore.source?.id ?? '',
                  tab.id,
                ),
                displayMode: widget.store.catalogDisplayMode,
                rankOf: (drama) => explore.rankIn(tab, drama),
                autofocus:
                    television && hero == null && ShellForeground.of(context),
                showScore: true,
                exploreBlur: true,
                onOpen: (_, drama) => _open(drama),
                onMore: (drama) => quickFollow(context, widget.store, drama),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                8,
                inset,
                (television ? 27 : 16) + ShellBottomInset.of(context),
              ),
              sliver: SliverToBoxAdapter(child: FeedFooter(feed: feed)),
            ),
          ],
        );
        return Stack(
          children: [
            AutoLoadMore(
              feed: feed,
              child: television
                  ? scroll
                  : PullRefresh(
                      key: refreshKey,
                      onRefresh: explore.refresh,
                      child: scroll,
                    ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: IgnorePointer(
                child: ExcludeSemantics(
                  excluding: !feed.loading,
                  child: AnimatedOpacity(
                    opacity: feed.loading ? 1 : 0,
                    duration: Motion.of(context, Motion.medium),
                    curve: Motion.standard,
                    child: TickerMode(
                      enabled: feed.loading,
                      child: const LinearProgressIndicator(minHeight: 2),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Arcane 首页（截图一）：每个分类一行——大标题 + >，
  /// 海报横向滚动。分类多时只出前 8 行，避免一进页把全部
  /// 分类请求打满；行在滚动到时才建 feed（SliverList 懒建）。
  Widget _arcaneHomePage(
    ExploreFeed explore,
    SourceSite source, {
    required bool desktop,
  }) {
    final sections = explore.tabs.take(8).toList();
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _sourceBar(explore, source, desktop: desktop),
            Expanded(
              child: PullRefresh(
                key: _refreshKey,
                onRefresh: explore.refresh,
                child: CustomScrollView(
                  controller: _scroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverList.builder(
                      itemCount: sections.length,
                      itemBuilder: (context, index) =>
                          _arcaneSection(explore, sections[index]),
                    ),
                    SliverPadding(
                      padding: EdgeInsets.only(
                        bottom: 24 + ShellBottomInset.of(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _arcaneSection(ExploreFeed explore, CatalogCategory tab) {
    final feed = explore.feedOf(tab);
    final items = feed.items.take(12).toList();
    final width = MediaQuery.sizeOf(context).width;
    // 三张整卡 + 第四张露头，照截图。
    final cardWidth = (width - 32) / 3.18;
    final coverAspect = widget.store.coverCardAspectFor(
      explore.source?.id ?? '',
      tab.id,
    );
    final rowHeight = ArcanePosterCard.extentFor(
      context,
      cardWidth,
      coverAspect: coverAspect,
    );
    void openCategory() {
      explore.select(tab.id);
      setState(() => _arcaneCategory = true);
    }

    final Widget row;
    if (items.isEmpty && feed.loading) {
      row = SizedBox(
        height: rowHeight,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          physics: const NeverScrollableScrollPhysics(),
          itemCount: 3,
          separatorBuilder: (_, _) => const SizedBox(width: 12),
          itemBuilder: (_, _) => Container(
            width: cardWidth,
            decoration: BoxDecoration(
              color: ArcaneTheme.surface,
              borderRadius: BorderRadius.circular(14),
            ),
          ),
        ),
      );
    } else if (items.isEmpty) {
      row = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            Expanded(
              child: Text(
                feed.error.isNotEmpty ? zh('暂时无法加载') : zh('这里还没有剧'),
                style: const TextStyle(color: ArcaneTheme.textSecondary),
              ),
            ),
            if (feed.error.isNotEmpty)
              TextButton(
                onPressed: () => feed.reload(force: true),
                child: Text(zh('重试')),
              ),
          ],
        ),
      );
    } else {
      row = SizedBox(
        height: rowHeight,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 12),
          itemBuilder: (context, index) {
            final drama = items[index];
            return SizedBox(
              width: cardWidth,
              child: ArcanePosterCard(
                key: ValueKey(drama.id),
                drama: drama,
                coverAspect: coverAspect,
                exploreBlur: true,
                onTap: () => _open(drama),
                onMore: () => quickFollow(context, widget.store, drama),
              ),
            );
          },
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ArcaneSectionHeader(title: tab.name, onMore: openCategory),
        row,
      ],
    );
  }

  /// Arcane 分类页（截图二）：返回 + 分类名居中，顶部胶囊，
  /// 下面三列网格（复用 _content 的筛选/分页/状态逻辑）。
  /// 换源/搜索保留在右上角小图标，不占截图版面。
  Widget _arcaneCategoryPage(
    ExploreFeed explore,
    SourceSite source,
    double inset,
  ) {
    final tab = explore.tab;
    final index = explore.tabs.indexWhere((entry) => entry.id == tab.id);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _arcaneCategory = false);
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              SizedBox(
                height: 52,
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back_ios_new_rounded),
                      tooltip: zh('返回'),
                      onPressed: () =>
                          setState(() => _arcaneCategory = false),
                    ),
                    Expanded(
                      child: Text(
                        zhContent(tab.name),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    Builder(
                      builder: (anchor) => IconButton(
                        icon: const Icon(Icons.swap_horiz_rounded),
                        tooltip: zh('切换站源'),
                        onPressed: () => pickSource(
                          anchor,
                          widget.store,
                          sourceScope: widget.sourceScope,
                          scopeKey: widget.scopeKey,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.search_rounded),
                      tooltip: zh('搜索'),
                      onPressed: () =>
                          openSearch(context, widget.store, source, scoped: true),
                    ),
                  ],
                ),
              ),
              ArcaneCapsuleTabs(
                labels: [for (final entry in explore.tabs) entry.name],
                selectedIndex: index < 0 ? 0 : index,
                onSelected: (value) {
                  explore.select(explore.tabs[value].id);
                  if (_scroll.hasClients) _scroll.jumpTo(0);
                },
              ),
              const SizedBox(height: 14),
              Expanded(
                child: _content(
                  explore,
                  tab,
                  explore.feedOf(tab),
                  inset,
                  false,
                  const SizedBox.shrink(),
                  _scroll,
                  _refreshKey,
                  arcane: true,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget? _hero(ExploreFeed explore, CatalogCategory tab) {
    if (explore.resumeIn(tab) case final entry?) {
      final drama = entry.drama;
      final total = drama.episodes;
      final next = entry.finished && entry.episode < total
          ? entry.episode + 1
          : entry.episode;
      return ExploreHero(
        key: ValueKey(('resume', drama.id)),
        drama: drama,
        kicker: zh('继续观看'),
        meta: total > 0
            ? '看到第 ${entry.episode} 集 · 共 $total 集'
            : '看到第 ${entry.episode} 集',
        progress: total > 0 ? entry.episode / total : null,
        action: zh('继续第 $next 集'),
        onPlay: () => _open(drama, autoplay: true),
        onDetail: () => _open(drama),
      );
    }
    if (explore.featuredIn(tab) case final drama?) {
      return ExploreHero(
        key: ValueKey(('featured', drama.id)),
        drama: drama,
        kicker: zh('今日推荐'),
        meta: [
          if (drama.category.isNotEmpty) drama.category,
          if (drama.episodes > 0) '共 ${drama.episodes} 集',
        ].join(' · '),
        action: zh('立即观看'),
        onPlay: () => _open(drama, autoplay: true),
        onDetail: () => _open(drama),
      );
    }
    return null;
  }
}

class _CategoryPage extends StatefulWidget {
  const _CategoryPage({
    super.key,
    required this.id,
    required this.pages,
    required this.builder,
  });
  final String id;
  final Map<String, _CategoryPageState> pages;
  final Widget Function(BuildContext context, _CategoryPageState page) builder;

  @override
  State<_CategoryPage> createState() => _CategoryPageState();
}

class _CategoryPageState extends State<_CategoryPage> {
  final scroll = ScrollController();
  final refresh = GlobalKey<PullRefreshState>();
  bool? warm;

  @override
  void initState() {
    super.initState();
    widget.pages[widget.id] = this;
  }

  @override
  void dispose() {
    if (identical(widget.pages[widget.id], this)) {
      widget.pages.remove(widget.id);
    }
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, this);
}

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../download_converter.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../follow_updater.dart';
import '../../javbus.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../store_gate.dart';
import '../../tmdb.dart';
import '../../zh_script.dart';
import '../../background_verifier.dart';
import '../app_scope.dart';
import '../explore/explore_page.dart';
import '../explore/source_actions.dart';
import '../follow/follow_page.dart';
import '../../live/live_page.dart';
import '../../live/live_sources.dart';
import '../javbus/javbus_pages.dart';
import '../tmdb/tmdb_pages.dart';
import '../mine/mine_page.dart';
import '../../maccms_sources.dart';
import '../trial_prompts.dart';
import '../update_prompt.dart';
import '../modules/module_install.dart';
import '../modules/auth_hub_page.dart';
import '../widgets/bar_button.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import '../widgets/glass.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/source_bar.dart';
import 'floating_tab_bar.dart';

enum AppTab {
  explore('发现', Icons.explore_outlined, Icons.explore),
  // 2026-12-05：原「推荐」分頁換成 MacCMS 分頁（預置采集站源）；
  // RecommendPage 代碼保留休眠，唔再掛入分頁。分頁名「影视库」
  // （zh() 轉繁體「影視庫」），未登入時唔顯示（贊助功能）。
  maccms('影视库', Icons.video_library_outlined, Icons.video_library_rounded),
  live('直播', Icons.live_tv_outlined, Icons.live_tv_rounded),
  follow('追剧', Icons.bookmark_border_rounded, Icons.bookmark_rounded),
  // 日本AV：JavBus 內建源專用 tab，只贊助（試用唔計）＋
  // 非綠色模式先見，見 _tabs 把關。
  tmdb('TMDB', Icons.movie_outlined, Icons.movie_rounded),
  javbus('日本AV', Icons.local_movies_outlined, Icons.local_movies_rounded),
  mine('我的', Icons.person_outline_rounded, Icons.person_rounded);

  const AppTab(this.label, this.icon, this.selectedIcon);
  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

/// 導覽高亮邊個 tab：當前 tab 喺導覽列就高亮佢；收納 tab 由
/// 「我的」打開、唔喺導覽列嗰陣高亮「我的」。手機底欄、側欄、
/// TV 頂欄共用，唔好一邊有高亮一邊冇。
AppTab highlightedShellTab(List<AppTab> tabs, AppTab current) =>
    tabs.contains(current) ? current : AppTab.mine;

/// Ctrl/Cmd+數字切 tab：數字跟導覽列顯示次序（用戶拖拉排序後
/// 照跟），唔係固定 enum 次序；超出顯示範圍回 null（唔食鍵）。
/// 收納／不可用 tab 唔喺 [tabs] 入面，自然唔會切去死掣。
AppTab? shellTabForDigit(List<AppTab> tabs, int digit) =>
    digit >= 1 && digit <= tabs.length ? tabs[digit - 1] : null;

/// 收納 tab 由「我的」打開可唔可以切入：一般要本身可用；直播
/// 例外——「我的」直播入口永遠顯示（探測未有內容都出），直播頁
/// 本身有「暂无可用的直播源」空狀態，唔俾切入就係死掣。
bool canOpenStowedShellTab(AppTab tab, {required bool available}) =>
    available || tab == AppTab.live;

/// 當前 tab 要唔要兜底返發現：唔喺導覽列而且變不可用先兜底
/// （例如綠色模式收起日本AV）。直播例外：探測結果一時變冇內容
/// 唔好將使用中嘅直播頁踢走，頁面空狀態會交代。
bool shellTabNeedsFallback(
  AppTab tab, {
  required bool inBar,
  required bool available,
}) => !inBar && !available && tab != AppTab.live;

Future<T?> openPage<T>(BuildContext context, WidgetBuilder builder) =>
    Navigator.of(
      context,
      rootNavigator: switch (AppScope.formFactorOf(context)) {
        FormFactor.phone || FormFactor.television => true,
        FormFactor.pad || FormFactor.window => false,
      },
    ).push(MaterialPageRoute<T>(builder: builder));

/// 用新頁面替換當前頁面，唔留喺返回堆疊：詳情頁經 ⇄ 切換同名劇／
/// 同番號版本嗰陣用，堆疊永遠得一個詳情頁，撳返回直接返去目錄／分頁，
/// 唔會逐頁行返之前睇過嘅版本。
Future<T?> replacePage<T>(BuildContext context, WidgetBuilder builder) =>
    Navigator.of(
      context,
      rootNavigator: switch (AppScope.formFactorOf(context)) {
        FormFactor.phone || FormFactor.television => true,
        FormFactor.pad || FormFactor.window => false,
      },
    ).pushReplacement(MaterialPageRoute<T>(builder: builder));

/// 标签页一旦挂进 [IndexedStack] 就会一直留在树里，页面自己看不出「我又被
/// 切回来了」。需要「重新可见时自愈」的页面（比如短视频 feed 切走要停声）依赖
/// 这个 InheritedWidget 拿到当前标签。
class ShellVisibleTab extends InheritedWidget {
  const ShellVisibleTab({super.key, required this.tab, required super.child});

  final AppTab tab;

  /// 当前标签；不在 [AppShell] 里（比如单独测某个页面）时返回 null。
  static AppTab? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellVisibleTab>()?.tab;

  static AppTab of(BuildContext context) => maybeOf(context) ?? AppTab.explore;

  @override
  bool updateShouldNotify(ShellVisibleTab oldWidget) => tab != oldWidget.tab;
}

/// 逐分頁可見性：[ShellVisibleTab] 只知「而家邊個分頁」，分唔清
/// 同一時間喺 IndexedStack 入面嘅多個實例（例如探索頁內嵌嘅短視頻
/// feed 同短視頻標籤頁自己嘅 feed）。每個分頁子樹各自掛一個呢個
/// widget，入面嘅頁面用 [maybeOf] 就知自己嗰個分頁係咪真係顯示緊。
class ShellTabVisible extends InheritedWidget {
  const ShellTabVisible({
    super.key,
    required this.tab,
    required this.visible,
    required super.child,
  });

  final AppTab tab;
  final bool visible;

  /// 自己所屬分頁係咪顯示緊；唔喺 [AppShell] 分頁子樹入面時返回 null。
  static bool? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellTabVisible>()?.visible;

  @override
  bool updateShouldNotify(ShellTabVisible oldWidget) =>
      visible != oldWidget.visible || tab != oldWidget.tab;
}

class ShellForeground extends InheritedWidget {
  const ShellForeground({
    super.key,
    required this.foreground,
    required super.child,
  });
  final bool foreground;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ShellForeground>()
          ?.foreground ??
      true;

  @override
  bool updateShouldNotify(ShellForeground oldWidget) =>
      foreground != oldWidget.foreground;
}

class ShellBars extends InheritedNotifier<ValueNotifier<bool>> {
  const ShellBars({super.key, required super.notifier, required super.child});

  static bool shown(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ShellBars>()
          ?.notifier
          ?.value ??
      true;
}

/// 手機浮動玻璃導覽列佔用嘅底部高度（列高＋底部邊距＋系統安全區）。
///
/// 手機 shell 以 extendBody 令內容捲入玻璃列底下（BackdropFilter 先有
/// 內容可模糊）；各分頁嘅捲動列表要將呢個值加到底部 padding，最後一項
/// 先可以完整捲到列上方唔俾遮住。桌面／電視冇浮動列，值為 0。
class ShellBottomInset extends InheritedWidget {
  const ShellBottomInset({
    super.key,
    required this.inset,
    required super.child,
  });

  final double inset;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellBottomInset>()?.inset ??
      0;

  @override
  bool updateShouldNotify(ShellBottomInset oldWidget) =>
      inset != oldWidget.inset;
}

class HideOnScroll extends StatelessWidget {
  const HideOnScroll({super.key, required this.alignment, required this.child});
  final Alignment alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: AnimatedAlign(
      alignment: alignment,
      heightFactor: ShellBars.shown(context) ? 1 : 0,
      duration: Motion.of(context, Motion.medium),
      curve: Motion.standard,
      child: child,
    ),
  );
}

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.store});
  final LocalStore store;

  @override
  State<AppShell> createState() => AppShellState();
}

class AppShellState extends State<AppShell> with WidgetsBindingObserver {
  final _navigators = [
    for (final _ in AppTab.values) GlobalKey<NavigatorState>(),
  ];
  final _tabFocus = [for (final _ in AppTab.values) FocusNode()];
  final _tabScrolls = [for (final _ in AppTab.values) ScrollController()];
  final _followEntry = FocusNode();
  final _mineEntry = FocusNode();
  final _header = FocusNode();
  final _televisionTabs = GlobalKey();
  final _explore = GlobalKey<ExplorePageState>();
  final _maccms = GlobalKey<ExplorePageState>();
  static const _revealVelocity = 400.0;
  ChangeNotifier? _engineListenable;
  final _barsShown = ValueNotifier(true);
  final _scrollClock = Stopwatch()..start();
  var _scrollVelocity = VelocityTracker.withKind(PointerDeviceKind.touch);
  var _tab = AppTab.explore;
  var _headerFocused = false;
  var _wasPaired = false;
  var _lastMacCmsKey = '';
  // 直播分頁可見性：探測到至少一個直播源有內容先顯示，全部冇
  // 內容就成個分頁隱藏，唔好俾用戶入去見到空狀態。探測完成
  // 之前預設顯示，避免有內容嘅用戶開 app 見到分頁彈入彈出。
  var _liveAvailable = true;
  var _liveProbeGeneration = 0;
  var _liveSourcesKey = '';
  FocusNode? _lastFocus;
  Timer? _exitWindow;
  DownloadOverview? _downloads;
  DownloadConverter? _converter;
  MergeQueue? _merges;
  FollowUpdater? _followUpdater;

  NavigatorState? get _navigator => _navigators[_tab.index].currentState;

  bool get canPopCurrentTab => _navigator?.canPop() ?? false;

  Future<bool> popCurrentTab() async {
    final navigator = _navigator;
    if (navigator == null || !navigator.canPop()) return false;
    return navigator.maybePop();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addListener(_followFocus);
    _wasPaired = widget.store.syncState.paired;
    widget.store.addListener(_onStoreChanged);
    if (desktopPlatform) {
      FocusManager.instance.addLateKeyEventHandler(_desktopShortcut);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        await offerRestoredModules(context, widget.store);
      } catch (_) {}
      if (mounted) await runStartupChecks(context, widget.store);
      if (!mounted) return;
      unawaited(_probeLive());
      unawaited(_checkAutoCleanCache());
      final engine = AppScope.of(context).syncEngine;
      engine?.start();
      _engineListenable = engine;
      engine?.addListener(_onEngineChanged);
      if (engine != null && engine.paired) {
        unawaited(engine.syncNow());
      }
      // 試用提示（開 app 時）：到期 / 剩 1 日各只彈一次。
      unawaited(_checkTrialPromptsAtStartup(context));
      unawaited(maybeCheckActressUpdates(context, widget.store));
      // 背景自動驗證（+210，第 9 項按需為主）：呢度只建立實例、掛
      // 好守衛，唔喺冷啟動逐個驗晒全部模組；按需驗證喺開模組嗰陣
      // 行，403 補驗經 BackgroundVerifier.requestVerify 入隊。
      _setupBackgroundVerify();
      // 影視庫預置清單：開 app 時向伺服器攞最新地址（失敗用快取）。
      if (widget.store.syncState.paired) {
        unawaited(
          StoreGate(
            widget.store,
            AppScope.of(context).repository,
          ).fetchMacCmsSources(),
        );
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 返到前台重新探測直播源：之前冇內容而隱藏咗嘅分頁，
    // 源恢復咗就自動出返嚟。
    if (state == AppLifecycleState.resumed) unawaited(_probeLive());
    // 返到前台：上一輪背景驗證如果因為用戶喺播放頁而延期咗，宜家再試。
    if (state == AppLifecycleState.resumed) {
      BackgroundVerifier.instance?.requestRun();
    }
  }

  /// 背景自動驗證（+210，第 9 項按需為主）：建立實例、掛好守衛。
  /// 冷啟動唔逐個驗晒全部模組；有模組要人手撳驗證框嗰陣，彈一次
  /// SnackBar 提用戶去「登入與驗證」，只提嗰幾個，唔會成隊彈晒，
  /// 亦唔會自動開驗證頁。
  void _setupBackgroundVerify() {
    final verifier = BackgroundVerifier.ensure(
      AppScope.of(context).repository,
      widget.store,
    );
    verifier.canRunNow = () => mounted && !canPopCurrentTab;
    verifier.onNeedsInteraction = () {
      if (!mounted) return;
      final store = widget.store;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(zh('有模組需要手動完成人機驗證')),
          action: SnackBarAction(
            label: zh('去驗證'),
            onPressed: () {
              if (!mounted) return;
              unawaited(
                openPage<void>(context, (_) => AuthHubPage(store: store)),
              );
            },
          ),
        ),
      );
    };
    // 唔叫 startIdle：冷啟動唔逐個驗晒全部模組，按需驗證喺開模組
    // 嗰陣行，呢度淨係掛好實例＋守衛。
  }

  /// 探測直播源有冇內容，決定直播分頁顯示定隱藏。用戶有收藏
  /// 頻道就直接當有內容（收藏唔應該因為源暫時冇內容而入唔到）。
  Future<void> _probeLive() async {
    final generation = ++_liveProbeGeneration;
    final repository = sharedLiveRepository()
      ..appRepository = AppScope.of(context).repository;
    final sources = LiveSource.visibleAll(!widget.store.showAdultContent);
    _liveSourcesKey = sources.map((source) => source.id).join(',');
    // 綠色模式只計可見直播收藏，成人收藏唔可以令直播分頁
    // 無內容都顯示。
    var available = liveStoreFor(widget.store).favourites.any(
      (channel) =>
          widget.store.showAdultContent ||
          LiveSource.isGreenVisibleSource(channel.source),
    );
    if (!available) {
      available = await repository.hasAnyContent(sources);
    }
    if (!mounted || generation != _liveProbeGeneration) return;
    if (available != _liveAvailable) {
      setState(() => _liveAvailable = available);
    }
  }

  /// 登入狀態變化：影視庫分頁跟住顯示/隱藏；啱啱登入就即刻攞
  /// 一次伺服器預置清單。
  void _onStoreChanged() {
    // 可見直播源清單變咗（裝/刪直播模組、切換成人內容開關）
    // 就重新探測，直播分頁即時跟返。
    final liveKey = LiveSource.visibleAll(
      !widget.store.showAdultContent,
    ).map((source) => source.id).join(',');
    if (liveKey != _liveSourcesKey) unawaited(_probeLive());
    final paired = widget.store.syncState.paired;
    // 影視庫清單快取更新（開 app/登入 fetch 完成）都要重建，
    // 否則 ExplorePage 嘅 sourceScope 成個 session 都係舊清單。
    final macKey = macCmsVisibleSourceIds(widget.store).join(',');
    final macChanged = macKey != _lastMacCmsKey;
    _lastMacCmsKey = macKey;
    if (paired == _wasPaired) {
      if (macChanged && mounted) setState(() {});
      return;
    }
    _wasPaired = paired;
    if (!mounted) return;
    setState(() {});
    if (paired) {
      unawaited(
        StoreGate(
          widget.store,
          AppScope.of(context).repository,
        ).fetchMacCmsSources(),
      );
    }
  }

  /// 伺服器逼更新（426）：同步嗰陣收到就彈一次更新提示
  ///（checkUpdateManually 會經公開路徑搵新版）。用戶撳「忽略」
  ///嘅話，下次同步（15 分鐘）再收到 426 會再彈。
  void _onEngineChanged() {
    final engine = AppScope.of(context).syncEngine;
    if (engine == null || !mounted) return;
    if (engine.consumeUpdateRequired()) {
      unawaited(checkUpdateManually(context));
    }
    final moduleFailure = engine.consumeModuleSyncFailure();
    if (moduleFailure.isNotEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(moduleFailure)));
    }
  }

  /// 開 app 時嘅試用提示：先刷新一次權益（含試用期，失敗就用
  /// 快取照計），再按到期 / 剩 1 日狀態彈提示（各只彈一次；
  /// 未登入 / 未到期 / 已彈過就唔彈）。
  Future<void> _checkTrialPromptsAtStartup(BuildContext context) async {
    final engine = AppScope.of(context).syncEngine;
    if (engine == null || !engine.paired) return;
    try {
      await engine.refreshEntitlements();
    } catch (_) {}
    if (!mounted) return;
    await maybeShowTrialPrompts(context, widget.store);
  }

  Future<void> _checkAutoCleanCache() async {
    final limitMb = widget.store.autoCleanCacheLimitMb;
    if (limitMb <= 0 || !mounted) return;
    final repository = AppScope.of(context).repository;
    try {
      final bytes = await repository.cacheBytes();
      if (bytes > limitMb * 1024 * 1024) {
        await repository.clearCache();
      }
    } catch (_) {}
  }

  KeyEventResult _desktopShortcut(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    final primary = Platform.isMacOS
        ? keyboard.isMetaPressed && !keyboard.isControlPressed
        : keyboard.isControlPressed && !keyboard.isMetaPressed;
    if (!primary || keyboard.isAltPressed || keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.keyK) {
      final sourceId = widget.store.source;
      if (sourceId.isNotEmpty) {
        openSearch(context, widget.store, SourceSite.byId(sourceId));
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (focusedTextField() != null) return KeyEventResult.ignored;
    final digit = switch (key) {
      LogicalKeyboardKey.digit1 => 1,
      LogicalKeyboardKey.digit2 => 2,
      LogicalKeyboardKey.digit3 => 3,
      LogicalKeyboardKey.digit4 => 4,
      LogicalKeyboardKey.digit5 => 5,
      LogicalKeyboardKey.digit6 => 6,
      LogicalKeyboardKey.digit7 => 7,
      _ => 0,
    };
    final tab = shellTabForDigit(_tabs, digit);
    if (tab != null) {
      _tap(tab);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _downloads ??= DownloadOverview(
      AppScope.of(context).repository,
      widget.store,
    );
    _converter ??= DownloadConverter(
      AppScope.of(context).repository,
      _downloads!,
    );
    _merges ??= MergeQueue(AppScope.of(context).repository)
      ..onFinished = _mergeFinished;
    _followUpdater ??= FollowUpdater(
      AppScope.of(context).repository,
      widget.store,
    )..start();
  }

  @override
  void dispose() {
    _engineListenable?.removeListener(_onEngineChanged);
    WidgetsBinding.instance.removeObserver(this);
    FocusManager.instance.removeListener(_followFocus);
    widget.store.removeListener(_onStoreChanged);
    if (desktopPlatform) {
      FocusManager.instance.removeLateKeyEventHandler(_desktopShortcut);
    }
    for (final node in _tabFocus) {
      node.dispose();
    }
    for (final scroll in _tabScrolls) {
      scroll.dispose();
    }
    _followEntry.dispose();
    _mineEntry.dispose();
    _header.dispose();
    _barsShown.dispose();
    _exitWindow?.cancel();
    _converter?.dispose();
    _merges?.dispose();
    _downloads?.dispose();
    _followUpdater?.dispose();
    super.dispose();
  }

  /// 顯示中嘅分頁：影視庫（MacCMS）係贊助功能，未登入唔顯示；
  /// 直播源全部冇內容時直播分頁都唔顯示。
  /// IndexedStack 仍按 AppTab.values 全數掛載（index 對齊），
  /// 呢度只影響導覽列同 build 入面嘅 _tab 兜底。
  bool _tabAvailable(AppTab tab) => switch (tab) {
    AppTab.explore || AppTab.mine => true,
    // 綠色模式下全部影視庫源都係限制級被剔走時，成個 tab
    // 冇源可用，收起唔好出空死頁（同直播冇內容收起一致）。
    AppTab.maccms =>
      widget.store.syncState.paired &&
          macCmsVisibleSourceIds(widget.store).isNotEmpty,
    AppTab.live => _liveAvailable,
    AppTab.follow => true,
    AppTab.tmdb => tmdbVisible(sponsored: widget.store.syncState.sponsored),
    AppTab.javbus => javbusGateOpen(widget.store),
  };

  StowableTab? _stowable(AppTab tab) => switch (tab) {
    AppTab.maccms => StowableTab.maccms,
    AppTab.live => StowableTab.live,
    AppTab.follow => StowableTab.follow,
    AppTab.tmdb => StowableTab.tmdb,
    AppTab.javbus => StowableTab.javbus,
    AppTab.explore || AppTab.mine => null,
  };

  List<AppTab> get _tabs => [
    // fix25 第 15 樣：跟用戶拖拉排序嘅持久次序出。
    for (final tab in [
      for (final name in widget.store.tabOrder)
        AppTab.values.firstWhere((tab) => tab.name == name),
    ])
      if (tabInBar(
        available: _tabAvailable(tab),
        showInBar: switch (_stowable(tab)) {
          final stowable? => widget.store.tabBarShown(stowable),
          null => true,
        },
      ))
        tab,
  ];

  /// 拖拉排序：可見 tab 新次序寫返全域 settings（同步），
  /// 隱藏/收納 tab 保留原本相對位置，唔會唔見。
  void _reorderTabs(int oldIndex, int newIndex) {
    final visible = _tabs;
    if (oldIndex < 0 ||
        oldIndex >= visible.length ||
        newIndex < 0 ||
        newIndex >= visible.length ||
        oldIndex == newIndex) {
      return;
    }
    final reordered = [...visible];
    reordered.insert(newIndex, reordered.removeAt(oldIndex));
    final visibleNames = visible.map((tab) => tab.name).toSet();
    var next = 0;
    final full = [
      for (final name in widget.store.tabOrder)
        visibleNames.contains(name) ? reordered[next++].name : name,
    ];
    unawaited(widget.store.setTabOrder(full).catchError((Object _) {}));
  }

  void _select(AppTab tab, {bool stowed = false}) {
    // 收納 tab 由「我的」打開：唔喺底部 bar 都要切到嗰頁，
    // 底部 bar／側欄照顯示，用戶撳其他 tab 就出得返，唔會卡死。
    if (!_tabs.contains(tab) &&
        !(stowed &&
            canOpenStowedShellTab(tab, available: _tabAvailable(tab)) &&
            _stowable(tab) != null)) {
      return;
    }
    // 切去第二個 tab 就取消雙擊返回退出窗口：窗口只屬於撳返回
    // 嗰陣嘅發現頁，跨 tab 返嚟唔可以唔警告直接退出。
    if (tab != _tab) {
      _exitWindow?.cancel();
      _exitWindow = null;
    }
    _barsShown.value = true;
    setState(() => _tab = tab);
    if (tab == AppTab.explore) _explore.currentState?.ensureCategories();
    if (tab == AppTab.maccms) {
      _maccms.currentState?.ensureCategories();
      // 入影視庫即刻向伺服器刷新清單（加減源即時跟上，唔使重開 app）。
      unawaited(
        StoreGate(
          widget.store,
          AppScope.of(context).repository,
        ).fetchMacCmsSources(),
      );
    }
    if (tab == AppTab.follow) {
      // 入追劇分頁即刻同步一次（引擎內節流，未登入唔觸發），
      // 其他裝置嘅追劇/收藏/歷史即時跟上，唔使等定時同步。
      AppScope.of(context).syncEngine?.onFollowTabOpened();
    }
  }

  bool _scrolled(ScrollNotification notification) {
    final metrics = notification.metrics;
    if (metrics.axis != Axis.vertical) return false;
    if (notification is ScrollStartNotification) {
      _scrollVelocity = VelocityTracker.withKind(PointerDeviceKind.touch);
    }
    if (metrics.pixels <= metrics.minScrollExtent) {
      _barsShown.value = true;
    } else if (notification is ScrollUpdateNotification &&
        !metrics.outOfRange) {
      _scrollVelocity.addPosition(
        _scrollClock.elapsed,
        Offset(0, metrics.pixels),
      );
      final delta = notification.scrollDelta ?? 0;
      if (delta > 0) {
        _barsShown.value = false;
      } else if (delta < 0) {
        final velocity =
            _scrollVelocity.getVelocityEstimate()?.pixelsPerSecond.dy ?? 0;
        if (-velocity >= _revealVelocity) _barsShown.value = true;
      }
    }
    return false;
  }

  void _tap(AppTab tab) {
    if (tab != _tab) return _select(tab);
    final navigator = _navigator;
    if (navigator != null && navigator.canPop()) {
      // 逐頁 maybePop 返根頁：popUntil 會繞過 PopScope（鎖定／
      // 全屏播放頁俾側欄重撳直接彈走）；被否決就停，唔好硬彈。
      unawaited(() async {
        while (navigator.canPop()) {
          if (!await navigator.maybePop()) break;
        }
      }());
      return;
    }
    if (tab == AppTab.explore) return _explore.currentState?.reselect();
    for (final position in _tabScrolls[tab.index].positions) {
      if (position.pixels <= position.minScrollExtent) continue;
      unawaited(
        position.animateTo(
          position.minScrollExtent,
          duration: Motion.of(context, Motion.long),
          curve: Motion.enter,
        ),
      );
    }
  }

  void _mergeFinished(MergeTask task) {
    if (task.state == MergeState.cancelled) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          task.state == MergeState.done
              ? '「${task.fileName}」${task.message}'
              : zh('「${task.fileName}」合并失败：${task.message}'),
        ),
      ),
    );
  }

  void _followFocus() {
    final previous = _lastFocus;
    final focused = _lastFocus = FocusManager.instance.primaryFocus;
    final index = _tabFocus.indexWhere((node) => node == focused);
    if (index < 0) return;
    if (previous?.ancestors.contains(_header) ?? false) {
      _select(AppTab.values[index]);
    } else if (index != _tab.index) {
      _tabFocus[_tab.index].requestFocus();
    }
  }

  Future<void> _back() async {
    final navigator = _navigator;
    if (navigator != null && navigator.canPop()) {
      // maybePop 被 PopScope 否決（全屏先退全屏／鎖定唔俾走）：
      // 停喺原地，唔好照切去發現／我的，否則一次返回做兩樣嘢。
      await navigator.maybePop();
      return;
    }
    if (!mounted) return;
    final television = AppScope.of(context).television;
    if (_tab == AppTab.explore && (!television || _headerFocused)) {
      _armExit();
      return;
    }
    if (_tab == AppTab.explore) _explore.currentState?.refresh();
    // 收納 tab 冇得 pop 嗰陣返回「我的」（入嚟嗰度），唔係跳去發現。
    _select(_tabs.contains(_tab) ? AppTab.explore : AppTab.mine);
    if (television) _tabFocus.first.requestFocus();
  }

  void _armExit() {
    const window = Duration(seconds: 2);
    setState(() {
      _exitWindow = Timer(window, () {
        if (mounted) setState(() => _exitWindow = null);
      });
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(zh('再按一次返回退出应用')), duration: window),
      );
  }

  Widget _root(AppTab tab) => switch (tab) {
    AppTab.explore => ExplorePage(key: _explore, store: widget.store),
    // 未登入唔掛載影視庫頁：IndexedStack 全掛載之下 ExplorePage
    // 一建構就載分類／列表，未登入都背景打 MacCMS 源；登入後
    // 先掛載載入（同日本AV gate 唔過唔建構內容頁一致）。
    AppTab.maccms =>
      widget.store.syncState.paired
          ? ExplorePage(
              key: _maccms,
              store: widget.store,
              sourceScope: macCmsVisibleSourceIds(widget.store),
              scopeKey: macCmsScopeKey,
            )
          : const Scaffold(body: SizedBox.shrink()),
    AppTab.live => LiveTabPage(store: widget.store),
    AppTab.follow => FollowPage(
      store: widget.store,
      entryFocus: _followEntry,
      onExitUp: _tabFocus[AppTab.follow.index].requestFocus,
    ),
    AppTab.tmdb => TmdbPage(store: widget.store),
    AppTab.javbus => JavbusPage(store: widget.store),
    AppTab.mine => MinePage(
      store: widget.store,
      downloads: _downloads!,
      converter: _converter!,
      merges: _merges!,
      entryFocus: _mineEntry,
      onExitUp: _tabFocus[AppTab.mine.index].requestFocus,
      onOpenTab: (tab) => _select(tab, stowed: true),
    ),
  };

  @override
  Widget build(BuildContext context) {
    // 當前 tab 被收納／變不可用（例如關綠色模式收起日本AV）：
    // 先兜底返發現，先至建 IndexedStack，唔好 stack 同導覽列
    // 顯示唔同 tab。
    final tabs = _tabs;
    // 收納 tab 由「我的」打開時唔喺 bar 入面但仍可用，唔好兜底走；
    // 變不可用（例如綠色模式收起日本AV）先返發現。
    if (shellTabNeedsFallback(
      _tab,
      inBar: tabs.contains(_tab),
      available: _tabAvailable(_tab),
    )) {
      _tab = AppTab.explore;
    }
    final stack = NotificationListener<NavigationNotification>(
      onNotification: (_) {
        setState(() {});
        return false;
      },
      child: IndexedStack(
        index: _tab.index,
        children: [
          for (final tab in AppTab.values)
            _TabFade(
              selected: tab == _tab,
              child: ShellTabVisible(
                tab: tab,
                visible: tab == _tab,
                child: Navigator(
                  key: _navigators[tab.index],
                  routeTraversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
                  routeDirectionalTraversalEdgeBehavior:
                      TraversalEdgeBehavior.parentScope,
                  onGenerateInitialRoutes: (_, _) => [
                    MaterialPageRoute<void>(
                      builder: (_) => PrimaryScrollController(
                        controller: _tabScrolls[tab.index],
                        child: _root(tab),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    final pages = ShellForeground(
      foreground: ModalRoute.of(context)?.isCurrent ?? true,
      child: ShellVisibleTab(tab: _tab, child: stack),
    );
    final television = AppScope.of(context).television;
    final covered = _navigator?.canPop() ?? false;
    return PopScope(
      canPop:
          _exitWindow != null &&
          _tab == AppTab.explore &&
          !covered &&
          (!television || _headerFocused),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: switch (AppScope.formFactorOf(context)) {
        FormFactor.phone => ShellBars(
          notifier: _barsShown,
          child: Scaffold(
            // 液態玻璃：內容必須捲入浮動導覽列底下，BackdropFilter 先
            // 有內容可模糊；唔開 extendBody 嘅話列下方只會係 Scaffold
            // 背景色（一條黑帶），玻璃亦冇嘢可折射。
            extendBody: true,
            body: NotificationListener<ScrollNotification>(
              onNotification: _scrolled,
              child: ShellBottomInset(
                inset: covered
                    ? 0
                    : FloatingTabBar.height +
                          8 +
                          MediaQuery.paddingOf(context).bottom,
                child: pages,
              ),
            ),
            // 導覽列固定顯示，唔跟捲動隱藏。
            bottomNavigationBar: covered
                ? null
                : SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Center(
                        heightFactor: 1,
                        child: FloatingTabBar(
                          neon: widget.store.themeStyle == 'neon',
                          // 收納 tab 打開時 bar 冇佢，高亮返「我的」，
                          // 唔好俾 -1 入去令指示器飛出界。
                          selectedIndex: tabs.indexOf(
                            highlightedShellTab(tabs, _tab),
                          ),
                          onSelected: (index) => _tap(tabs[index]),
                          onReorder: _reorderTabs,
                          items: [
                            for (final tab in tabs)
                              FloatingTabItem(
                                tabKey: ValueKey('nav-${tab.name}'),
                                icon: _badged(tab, Icon(tab.icon)),
                                selectedIcon: _badged(
                                  tab,
                                  Icon(tab.selectedIcon),
                                ),
                                label: zh(tab.label),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        ),
        FormFactor.pad || FormFactor.window => _wide(pages),
        FormFactor.television => Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                if (!covered)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      televisionInset,
                      27,
                      televisionInset,
                      8,
                    ),
                    child: Focus(
                      focusNode: _header,
                      canRequestFocus: false,
                      skipTraversal: true,
                      onFocusChange: (focused) =>
                          setState(() => _headerFocused = focused),
                      onKeyEvent: (_, event) {
                        final entry = switch (_tab) {
                          AppTab.follow => _followEntry,
                          AppTab.mine => _mineEntry,
                          AppTab.explore ||
                          AppTab.maccms ||
                          AppTab.live ||
                          AppTab.tmdb ||
                          AppTab.javbus => null,
                        };
                        if (event is KeyUpEvent ||
                            event.logicalKey != LogicalKeyboardKey.arrowDown ||
                            entry?.context == null) {
                          return KeyEventResult.ignored;
                        }
                        revealFocus(entry!);
                        return KeyEventResult.handled;
                      },
                      child: _televisionHeader(),
                    ),
                  ),
                Expanded(child: pages),
              ],
            ),
          ),
        ),
      },
    );
  }

  Widget _badged(AppTab tab, Widget icon) => switch (tab) {
    AppTab.mine => _DownloadBadge(downloads: _downloads!, child: icon),
    AppTab.follow => _FollowUpdateBadge(store: widget.store, child: icon),
    _ => icon,
  };

  Widget _televisionHeader() {
    final highlighted = highlightedShellTab(_tabs, _tab);
    final tabs = Row(
      key: _televisionTabs,
      spacing: 6,
      children: [
        for (final tab in _tabs)
          _TelevisionTab(
            tab: tab,
            selected: tab == highlighted,
            focusNode: _tabFocus[tab.index],
            onTap: () => _select(tab),
          ),
      ],
    );
    final store = widget.store;
    if (store.source.isEmpty) {
      return SizedBox(height: 48, child: tabs);
    }
    final source = SourceSite.byId(store.source);
    return SourceBar(
      source: source.displayName,
      televisionLeading: tabs,
      onSwitchSource: (anchor) => pickSource(anchor, store),
      onOpenSearch: () => openSearch(context, store, source),
      onSearchSubmitted: (query) =>
          openSearch(context, store, source, query: query),
    );
  }

  Widget _wide(Widget pages) {
    final roomy = MediaQuery.sizeOf(context).width >= 840;
    final expanded = roomy && widget.store.sideBarExpanded;
    return Scaffold(
      body: Row(
        children: [
          _SideBar(
            tabs: _tabs,
            selected: highlightedShellTab(_tabs, _tab),
            expanded: expanded,
            badged: _badged,
            onSelect: _tap,
            onReorder: _reorderTabs,
            onToggle: roomy
                ? () => widget.store.setSideBarExpanded(!expanded)
                : null,
          ),
          Expanded(
            child: RepaintBoundary(
              child: Builder(
                builder: (body) => MediaQuery.removePadding(
                  context: body,
                  removeLeft: true,
                  child: pages,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

typedef _SideMetrics = ({
  double width,
  double inset,
  double top,
  double menuGap,
  double spacing,
  double itemHeight,
  double iconSize,
  double labelSize,
  EdgeInsets labelPadding,
});

_SideMetrics _sideMetrics({required bool desktop, required bool expanded}) =>
    desktop
    ? (
        width: expanded ? 204 : 68,
        inset: 10,
        top: Platform.isMacOS ? 34 : 10,
        menuGap: 6,
        spacing: 4,
        itemHeight: 42,
        iconSize: 20,
        labelSize: 13.5,
        labelPadding: const EdgeInsets.fromLTRB(14, 0, 14, 0),
      )
    : (
        width: expanded ? 212 : 74,
        inset: 12,
        top: 8,
        menuGap: 10,
        spacing: 4,
        itemHeight: 46,
        iconSize: 22,
        labelSize: 14,
        labelPadding: const EdgeInsets.fromLTRB(14, 0, 16, 0),
      );

class _TabFade extends StatelessWidget {
  const _TabFade({required this.selected, required this.child});
  final bool selected;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: selected ? 1 : 0,
    duration: selected ? Motion.of(context, Motion.medium) : Duration.zero,
    curve: Motion.enter,
    child: child,
  );
}

class _SideBar extends StatefulWidget {
  const _SideBar({
    required this.tabs,
    required this.selected,
    required this.expanded,
    required this.badged,
    required this.onSelect,
    this.onReorder,
    this.onToggle,
  });
  final List<AppTab> tabs;
  final AppTab selected;
  final bool expanded;
  final Widget Function(AppTab tab, Widget icon) badged;
  final ValueChanged<AppTab> onSelect;
  final void Function(int oldIndex, int newIndex)? onReorder;
  final VoidCallback? onToggle;

  @override
  State<_SideBar> createState() => _SideBarState();
}

class _SideBarState extends State<_SideBar> {
  bool? _desktop;
  bool _roomy = false;

  @override
  Widget build(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final roomy = widget.onToggle != null;
    final animate = _desktop == desktop && _roomy == roomy;
    _desktop = desktop;
    _roomy = roomy;
    final expanded = widget.expanded;
    final onToggle = widget.onToggle;
    final metrics = _sideMetrics(desktop: desktop, expanded: expanded);
    final blurEnabled = GlassQualityScope.blurEnabledOf(context);
    final panel = DecoratedBox(
      decoration: BoxDecoration(
        gradient: glassGradientOf(context),
        border: Border(
          right: BorderSide(color: glassBorderColor(context), width: 0.9),
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: SafeArea(
          right: false,
          child: AnimatedContainer(
            key: const ValueKey('side-bar'),
            duration: animate
                ? Motion.of(context, expanded ? Motion.long : Motion.medium)
                : Duration.zero,
            curve: expanded ? Motion.enter : Motion.exit,
            width: metrics.width,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                metrics.inset,
                metrics.top,
                metrics.inset,
                12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: metrics.spacing,
                children: [
                  Padding(
                    padding: EdgeInsets.only(bottom: metrics.menuGap),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(
                        width: 48,
                        height: 42,
                        child: onToggle == null
                            ? null
                            : Center(
                                child: BarButton(
                                  icon: Icons.menu_rounded,
                                  tooltip: expanded ? zh('收起侧栏') : zh('展开侧栏'),
                                  onPressed: onToggle,
                                ),
                              ),
                      ),
                    ),
                  ),
                  for (var i = 0; i < widget.tabs.length; i++)
                    if (widget.onReorder == null)
                      _SideItem(
                        tab: widget.tabs[i],
                        selected: widget.tabs[i] == widget.selected,
                        expanded: expanded,
                        metrics: metrics,
                        badged: widget.badged,
                        onTap: () => widget.onSelect(widget.tabs[i]),
                      )
                    else
                      DragTarget<int>(
                        onAcceptWithDetails: (details) {
                          if (details.data != i) {
                            widget.onReorder!(details.data, i);
                          }
                        },
                        builder: (context, candidates, _) =>
                            LongPressDraggable<int>(
                              data: i,
                              axis: Axis.vertical,
                              feedback: Material(
                                type: MaterialType.transparency,
                                child: SizedBox(
                                  width: metrics.width - metrics.inset * 2,
                                  child: _SideItem(
                                    tab: widget.tabs[i],
                                    selected: widget.tabs[i] == widget.selected,
                                    expanded: expanded,
                                    metrics: metrics,
                                    badged: widget.badged,
                                    onTap: () {},
                                  ),
                                ),
                              ),
                              childWhenDragging: Opacity(
                                opacity: 0.35,
                                child: _SideItem(
                                  tab: widget.tabs[i],
                                  selected: widget.tabs[i] == widget.selected,
                                  expanded: expanded,
                                  metrics: metrics,
                                  badged: widget.badged,
                                  onTap: () => widget.onSelect(widget.tabs[i]),
                                ),
                              ),
                              child: _SideItem(
                                tab: widget.tabs[i],
                                selected: widget.tabs[i] == widget.selected,
                                expanded: expanded,
                                metrics: metrics,
                                badged: widget.badged,
                                onTap: () => widget.onSelect(widget.tabs[i]),
                              ),
                            ),
                      ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return RepaintBoundary(
      child: blurEnabled
          ? ClipRect(
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: panel,
              ),
            )
          : panel,
    );
  }
}

class _SideItem extends StatelessWidget {
  const _SideItem({
    required this.tab,
    required this.selected,
    required this.expanded,
    required this.metrics,
    required this.badged,
    required this.onTap,
  });
  final AppTab tab;
  final bool selected;
  final bool expanded;
  final _SideMetrics metrics;
  final Widget Function(AppTab tab, Widget icon) badged;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final color = selected
        ? colors.onPrimaryContainer
        : colors.onSurfaceVariant;
    final icon = badged(
      tab,
      ToggleIconSwitcher(
        child: Icon(
          selected ? tab.selectedIcon : tab.icon,
          key: ValueKey(selected),
          color: color,
          size: metrics.iconSize,
        ),
      ),
    );
    final duration = Motion.of(context, Motion.medium);
    final item = AnimatedContainer(
      duration: duration,
      curve: Motion.standard,
      clipBehavior: Clip.antiAlias,
      decoration: selected
          ? glassCellDecoration(
              context,
              selected: true,
              borderRadius: BorderRadius.circular(999),
            )
          : BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: Colors.transparent,
            ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('nav-${tab.name}'),
          onTap: onTap,
          child: SizedBox(
            height: metrics.itemHeight,
            child: Padding(
              padding: EdgeInsets.only(left: metrics.labelPadding.left),
              child: Row(
                children: [
                  icon,
                  const SizedBox(width: 12),
                  Expanded(
                    child: ExcludeSemantics(
                      excluding: !expanded,
                      child: AnimatedOpacity(
                        opacity: expanded ? 1 : 0,
                        alwaysIncludeSemantics: true,
                        duration: Motion.of(context, Motion.short),
                        curve: expanded
                            ? const Interval(0.4, 1, curve: Motion.enter)
                            : Motion.exit,
                        child: AnimatedDefaultTextStyle(
                          duration: duration,
                          curve: Motion.standard,
                          style: theme.textTheme.titleSmall!.copyWith(
                            fontSize: metrics.labelSize,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: color,
                          ),
                          child: Padding(
                            padding: EdgeInsets.only(
                              right: metrics.labelPadding.right,
                            ),
                            child: Text(
                              zh(tab.label),
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return Semantics(
      selected: selected,
      child: FocusRing(
        radius: metrics.itemHeight / 2,
        child: expanded ? item : Tooltip(message: zh(tab.label), child: item),
      ),
    );
  }
}

class _FollowUpdateBadge extends StatelessWidget {
  const _FollowUpdateBadge({required this.store, required this.child});
  final LocalStore store;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, child) {
      final count =
          store.follows
              .where((drama) => store.following(drama.id)?.hasUpdates ?? false)
              .length +
          (javbusGateOpen(store) ? actressNewCount(store.actressFollows) : 0);
      return Badge(
        isLabelVisible: count > 0,
        label: ToggleIconSwitcher(
          child: Text(
            count > 99 ? '99+' : '$count',
            key: ValueKey(count > 99 ? 100 : count),
          ),
        ),
        child: child,
      );
    },
    child: child,
  );
}

class _DownloadBadge extends StatelessWidget {
  const _DownloadBadge({required this.downloads, required this.child});
  final DownloadOverview downloads;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // 綠色模式切換即時跟返（active 已按可見任務計）。
    listenable: Listenable.merge([downloads, downloads.store]),
    builder: (context, child) {
      final count = downloads.active;
      return Badge(
        isLabelVisible: count > 0,
        label: ToggleIconSwitcher(
          child: Text(
            count > 99 ? '99+' : '$count',
            key: ValueKey(count > 99 ? 100 : count),
          ),
        ),
        child: child,
      );
    },
    child: child,
  );
}

class _TelevisionTab extends StatelessWidget {
  const _TelevisionTab({
    required this.tab,
    required this.selected,
    required this.focusNode,
    required this.onTap,
  });
  final AppTab tab;
  final bool selected;
  final FocusNode focusNode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FocusRing(
      radius: 999,
      child: GlassChip(
        key: ValueKey('nav-${tab.name}'),
        focusNode: focusNode,
        label: zh(tab.label),
        selected: selected,
        height: 38,
        fontSize: 15,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        onTap: onTap,
      ),
    );
  }
}

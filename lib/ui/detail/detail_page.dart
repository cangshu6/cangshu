import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble, ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../cast_avatar.dart';
import '../../drama_details.dart';
import '../../local_store.dart';
import '../../maccms_sources.dart';
import '../../models.dart';
import '../../same_title.dart';
import '../../store_gate.dart';
import '../app_scope.dart';
import '../redeem_dialog.dart';
import '../comic/comic_reader_page.dart';
import '../novel/novel_reader_page.dart';
import '../downloads/download_picker_page.dart';
import '../player/playback_handle.dart';
import '../../zh_script.dart';
import '../player/playback_page.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_open.dart';
import '../widgets/focus_ring.dart';
import '../widgets/glass.dart';
import '../widgets/horizontal_scroll_bar.dart';
import '../widgets/detail_actions.dart';
import '../widgets/follow_button.dart';
import '../theme/arcane.dart';
import '../theme/motion.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/scroll_arrows.dart';
import '../widgets/self_heal.dart';
import '../widgets/skeleton.dart';
import '../widgets/status_view.dart';
import 'actor_catalog_page.dart';
import 'season_strip.dart';
import 'television_detail.dart';

part 'detail_widgets.dart';

class _Metrics {
  const _Metrics({
    required this.cover,
    required this.coverRadius,
    required this.title,
    required this.meta,
    required this.tag,
    required this.note,
    required this.body,
    required this.bodyHeight,
    required this.button,
    required this.buttonText,
    required this.buttonIcon,
    required this.section,
    required this.summary,
    required this.chip,
    required this.chipRadius,
    required this.chipText,
    required this.chipPadding,
    required this.cell,
    required this.cellRadius,
    required this.cellText,
    required this.cellGap,
    this.columns = 0,
    this.cellWidth = 0,
    this.follow = 40,
  });
  final Size cover;
  final double coverRadius;
  final double title;
  final double meta;
  final double tag;
  final double note;
  final double body;
  final double bodyHeight;
  final double button;
  final double buttonText;
  final double buttonIcon;
  final double section;
  final double summary;
  final double chip;
  final double chipRadius;
  final double chipText;
  final double chipPadding;
  final double cell;
  final double cellRadius;
  final double cellText;
  final double cellGap;
  final int columns;
  final double cellWidth;
  final double follow;

  int columnsFor(double width) => columns > 0
      ? columns
      : math.max(4, ((width + cellGap) / (cellWidth + cellGap)).floor());
}

const _phone = _Metrics(
  cover: Size(120, 180),
  coverRadius: 12,
  title: 22,
  meta: 13,
  tag: 12,
  note: 12,
  body: 14,
  bodyHeight: 1.6,
  button: 52,
  buttonText: 16,
  buttonIcon: 24,
  section: 17,
  summary: 13,
  chip: 32,
  chipRadius: 8,
  chipText: 13,
  chipPadding: 14,
  cell: 54,
  cellRadius: 12,
  cellText: 16,
  cellGap: 10,
  columns: 5,
);

const _desktop = _Metrics(
  cover: Size(160, 240),
  coverRadius: 14,
  title: 28,
  meta: 14,
  tag: 12,
  note: 13,
  body: 14,
  bodyHeight: 1.7,
  button: 48,
  buttonText: 15,
  buttonIcon: 22,
  section: 18,
  summary: 13,
  chip: 32,
  chipRadius: 8,
  chipText: 13,
  chipPadding: 14,
  cell: 52,
  cellRadius: 12,
  cellText: 16,
  cellGap: 10,
  cellWidth: 72,
);

const _pad = _Metrics(
  cover: Size(150, 225),
  coverRadius: 14,
  title: 24,
  meta: 14,
  tag: 13,
  note: 13,
  body: 15,
  bodyHeight: 1.6,
  button: 56,
  buttonText: 16,
  buttonIcon: 24,
  section: 18,
  summary: 13,
  chip: 40,
  chipRadius: 10,
  chipText: 14,
  chipPadding: 16,
  cell: 56,
  cellRadius: 12,
  cellText: 17,
  cellGap: 12,
  cellWidth: 76,
  follow: 44,
);

/// 同番號版本下拉每項只顯示版本標籤：有 badges 就用頓號連起
/// （例如「中文字幕、無碼流出」），冇 badge 嘅顯示「原版」。
/// 唔顯示完整劇名——同一番號，劇名本身已經喺詳情頁上面。
/// 純函數，方便測試；繁簡轉換由呼叫方經 zh() 做。
String relatedVersionLabel(Drama version) {
  final badges = [
    for (final badge in version.badges)
      if (badge.trim().isNotEmpty) badge.trim(),
  ];
  if (badges.isEmpty) return '原版';
  return badges.join('、');
}

/// ⇄ 下拉選單入面唔係跳去詳情頁嘅選項：而家只剩刷新最新集數。
/// 「換其他站源」（開搜尋頁）已經刪走：短劇頁唔再經呢度開搜尋頁；
/// 非短劇、冇申報 sameCodeVersions 嘅模組 icon 根本唔顯示，
/// 唔會入到下拉選單。
enum _SwapMenuAction { refresh }

/// ⇄ 下拉用嘅 live 狀態：最新快照＋搜尋／補集數係咪進行中。
/// 下拉經 ValueListenableBuilder 聽呢個 notifier，結果返到即時加行，
/// 唔使等 showMenu 嗰種凍結快照。
class _SameTitleLiveState {
  const _SameTitleLiveState({
    this.snapshot,
    this.searching = false,
    this.fillingCounts = false,
  });

  final SameTitleSnapshot? snapshot;
  final bool searching;
  final bool fillingCounts;

  _SameTitleLiveState copyWith({
    SameTitleSnapshot? snapshot,
    bool? searching,
    bool? fillingCounts,
  }) => _SameTitleLiveState(
    snapshot: snapshot ?? this.snapshot,
    searching: searching ?? this.searching,
    fillingCounts: fillingCounts ?? this.fillingCounts,
  );
}

/// 短劇 ⇄ 下拉用嘅自訂 PopupRoute：掣出面撳到就關（barrier）、
/// 返回掣都關到；內容經 [live] 即時重畫，唔似 showMenu 咁定格。
class _SameTitlePopupRoute extends PopupRoute<void> {
  _SameTitlePopupRoute({
    required this.anchor,
    required this.live,
    required this.builder,
  });

  final Rect anchor;
  final ValueNotifier<_SameTitleLiveState> live;
  final Widget Function(BuildContext context, _SameTitleLiveState state)
  builder;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => zh('关闭同名剧集选单');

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
    final width = math.min(menuWidth, size.width - 16.0);
    final maxHeight = (size.height * 0.6).clamp(200.0, 480.0).toDouble();
    final left = (anchor.right - width)
        .clamp(8.0, math.max(8.0, size.width - width - 8.0))
        .toDouble();
    var top = anchor.bottom + 4.0;
    if (top + 240.0 > size.height) {
      top = math.max(8.0, anchor.top - 4.0 - maxHeight);
    }
    return Stack(
      children: [
        Positioned(
          left: left,
          top: top,
          width: width,
          child: ValueListenableBuilder<_SameTitleLiveState>(
            valueListenable: live,
            builder: (context, state, _) => builder(context, state),
          ),
        ),
      ],
    );
  }
}

class DetailPage extends StatefulWidget {
  const DetailPage({
    super.key,
    required this.store,
    required this.drama,
    this.autoplay = false,
    this.coverAspect,
  });
  final LocalStore store;
  final Drama drama;
  final bool autoplay;

  /// 入嚟嗰頁嘅卡片封面比例（'portrait' / 'landscape'），封面跟住變；
  /// null 時用全域預設。
  final String? coverAspect;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  DramaDetails? _details;
  PlaybackHandle? _handle;
  bool _watching = false;
  var _currentEpisode = GlobalKey();
  String _keyedDrama = '';
  bool _expanded = false;
  // 跨模組同名劇：查到嘅快照（撳 ⇄ icon 彈下拉嗰陣用）；
  // 查詢唔喺入頁嗰陣即刻跑——等詳情本身載入完成＋首幀畫好先開始
  // （見 _requestSameTitleLoad），集數唔喺入頁嗰陣補，等用戶開
  // ⇄ 下拉先懶補（見 _ensureSameTitleCounts）。
  SameTitleSnapshot? _sameTitle;
  bool _sameTitleFilling = false;
  String _sameTitleKey = '';
  int _sameTitleGeneration = 0;
  // ⇄ 下拉 live 狀態：下拉（PopupRoute）經呢個 notifier 即時更新，
  // 唔用 showMenu 嗰種開嗰刻定格嘅快照。
  final _sameTitleLive = ValueNotifier<_SameTitleLiveState>(
    const _SameTitleLiveState(),
  );
  // 自動觸發嘅同名查詢係咪已排／跑緊（入頁嗰陣只排一次）。
  bool _sameTitleLoadPending = false;
  // 自動觸發嘅同番號版本查詢係咪已排／跑緊（入頁嗰陣只排一次）。
  bool _relatedVersionsLoadPending = false;
  // ⇄ 下拉開緊嗰陣為 true：搜尋進度返到有新命中結果未補集數
  // 就再跑一輪懶補。
  bool _sameTitleMenuOpen = false;
  // 懶補集數跑緊嗰陣又有新結果要補：跑完再跑一輪。
  bool _sameTitleFillRerun = false;
  // 同一番號唔同版本：只限非短劇、申報咗 sameCodeVersions 嘅
  // 模組。null = 未查完，空清單 = 查完冇版本；30 分鐘 TTL
  // （同 sameTitleCacheTtl），per-drama 快取，唔跨模組。
  List<Drama>? _relatedVersions;
  String _relatedVersionsKey = '';
  DateTime? _relatedVersionsFetchedAt;
  int _relatedVersionsGeneration = 0;
  final _played = <Object>{};
  final _groupKeys = <GlobalKey>[];
  PageController? _groupPager;
  String? _groupPagerDrama;
  int? _groupTarget;
  bool _groupDragging = false;
  final _televisionDetail = GlobalKey<TelevisionDetailState>();
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _episodeDrawerScroll = ScrollController();
  // 多線路選集：用戶揀咗嘅線路名（null = 跟「繼續播放」嗰集所在線路）。
  String? _selectedLine;
  String _lineDramaKey = '';
  bool _entered = false;
  PlaybackHandle? _watched;
  late final bool _direct =
      !AppScope.of(context).television &&
      widget.store.playbackPreferences.directPlay;
  late bool _autoplayPending = widget.autoplay || _direct;
  late bool _curtain = widget.autoplay || _direct;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _details ??= DramaDetails(
      AppScope.of(context).repository,
      widget.store,
      widget.drama,
    )..addListener(_detailsChanged);
    // 同名查詢同同番號版本查詢都唔好喺度即刻跑：等首幀畫好＋詳情本身
    // 載入完成先開始，唔好同入頁搶網絡／CPU／Go 引擎（見
    // _requestSameTitleLoad、_requestRelatedVersionsLoad）。
    _requestSameTitleLoad();
    _requestRelatedVersionsLoad();
  }

  @override
  void dispose() {
    _handle?.dispose();
    _details?.dispose();
    _sameTitleLive.dispose();
    _groupPager?.dispose();
    _episodeDrawerScroll.dispose();
    super.dispose();
  }

  bool get _comic =>
      widget.drama.comic ||
      SourceSite.byId(widget.drama.source).comic;

  bool get _novel =>
      widget.drama.novel || SourceSite.byId(widget.drama.source).novel;

  /// Arcane 深色详情：影视/动漫/短剧（非漫画非小说）才进；
  /// 详情页没有 scope 参数，靠 drama 的 comic/novel 标记区分，
  /// 漫画详情保持原样。电视版不改。
  bool get _arcane => !_comic && !_novel;
  bool get _arcanePhone =>
      _arcane && AppScope.formFactorOf(context) == FormFactor.phone;

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload &&
      SourceSite.byId(widget.drama.source).download &&
      !_macCmsLocked(widget.drama.source);

  String get _coverAspect {
    final value = widget.coverAspect;
    return coverCardAspectModes.containsKey(value)
        ? value!
        : widget.store.coverCardAspect;
  }

  Size _coverSize(_Metrics m) => _coverAspect == 'landscape'
      ? Size(m.cover.height, m.cover.height * 9 / 16)
      : m.cover;

  bool get _ready => !_details!.loading && _details!.episodes.isNotEmpty;

  Future<void> _refresh() async {
    final details = _details!;
    await details.load();
    // 下拉刷新同時重查跨模組同名劇最新集數（跳過快取，背景跑）。
    unawaited(_loadSameTitle(force: true));
    // 同番號版本一樣跳過快取重查。
    unawaited(_loadRelatedVersions(force: true));
    if (!mounted || details.error == null || details.episodes.isEmpty) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(zh(details.error!))));
  }

  double _startAt(int index, {required bool resume}) {
    final watch = _details!.watch;
    return resume &&
            watch?.episode == _details!.episodes[index].number &&
            !watch!.finished
        ? watch.position
        : 0.0;
  }

  DramaDetail get _detail {
    final details = _details!;
    return DramaDetail(
      details.drama,
      details.episodes,
      warning: details.warning,
      seasons: details.seasons,
    );
  }

  PlaybackHandle _open(
    int index, {
    required double position,
    bool autoplay = true,
  }) => PlaybackHandle(
    repository: AppScope.of(context).repository,
    store: widget.store,
    detail: _detail,
    index: index,
    position: position,
    autoplay: autoplay,
    preopen: widget.store.playbackPreferences.preopens(
      television: AppScope.of(context).television,
    ),
  );

  void _detailsChanged() {
    final seasons = _details!.seasons;
    _handle?.session.syncSeasons(seasons);
    _watched?.session.syncSeasons(seasons);
    // 換季／換劇（標題變咗）先重查同名劇；淨係集數更新唔重查。
    // 同名查詢照樣延遲觸發，唔好同換劇嗰下搶資源。
    final key = '${_details!.drama.source}\n${_details!.drama.title.trim()}';
    if (key != _sameTitleKey) _requestSameTitleLoad();
    // 換劇（drama id 變咗）先重查同番號版本；淨係集數更新唔重查。
    // 同名查詢一樣延遲觸發，唔好同換劇嗰下搶資源。
    if (_details!.drama.id != _relatedVersionsKey) {
      _requestRelatedVersionsLoad();
    }
    _preopen();
    unawaited(_autoplay());
  }

  Future<void> _autoplay() async {
    final details = _details!;
    if (_comic || _novel) {
      _autoplayPending = false;
      if (_curtain && mounted) setState(() => _curtain = false);
      return;
    }
    if (!_autoplayPending || !mounted || details.loading) return;
    _autoplayPending = false;
    if (_ready && details.allowed) {
      if (_direct) await _awaitVideoSize();
      if (!mounted) return;
      final watched = await _play(
        details.resumeIndex,
        resume: true,
        fromAutoplay: true,
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (_direct && watched) {
        Navigator.pop(context);
        return;
      }
    }
    if (_curtain) {
      setState(() => _curtain = false);
    } else if (AppScope.of(context).television &&
        details.currentIndex == null) {
      _televisionDetail.currentState?.focusPlay();
    }
  }

  Future<void> _awaitVideoSize() async {
    final session = _handle?.session;
    if (session == null) return;
    final known = Completer<void>();
    void check() {
      if ((session.aspectKnown || session.audio || session.error != null) &&
          !known.isCompleted) {
        known.complete();
      }
    }

    session.addListener(check);
    check();
    try {
      await known.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    } finally {
      session.removeListener(check);
    }
  }

  void _liftCurtainAfter(Animation<double> entering) {
    void lift(AnimationStatus status) {
      if (status != AnimationStatus.completed) return;
      entering.removeStatusListener(lift);
      if (!mounted || !_curtain) return;
      _entered = true;
      setState(() => _curtain = false);
    }

    entering.addStatusListener(lift);
    lift(entering.status);
  }

  void _preopen() {
    final details = _details!;
    if (_comic ||
        _novel ||
        _handle != null ||
        _watching ||
        !mounted ||
        !_ready ||
        !details.allowed ||
        _macCmsLocked(details.drama.source) ||
        _moduleLocked(details.drama.source) ||
        _freeLocked(details.drama.source)) {
      return;
    }
    final index = details.resumeIndex;
    _handle = _open(
      index,
      position: _startAt(index, resume: true),
      autoplay: false,
    );
  }

  Future<void> _read(int index, {bool resume = false}) async {
    final details = _details!;
    if (!mounted || !details.allowed) return;
    _watching = true;
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => ComicReaderPage(
          store: widget.store,
          drama: details.drama,
          episodes: details.episodes,
          initialIndex: index,
          resume: resume,
        ),
      ),
    );
    _watching = false;
  }

  Future<void> _readNovel(int index, {bool resume = false}) async {
    final details = _details!;
    if (!mounted || !details.allowed) return;
    _watching = true;
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => NovelReaderPage(
          store: widget.store,
          drama: details.drama,
          episodes: details.episodes,
          initialIndex: index,
          resume: resume,
        ),
      ),
    );
    _watching = false;
  }

  /// 影視庫（MacCMS）係贊助功能：未贊助帳號只可睇海報/詳情，
  /// 播放要先解鎖（同限制級模組共用 adult 權益）。
  // 仓鼠：不再要求登录/赞助，MacCMS 源播放不锁。
  bool _macCmsLocked(String source) => false;

  /// 呢個站源而家用得未（免費名單閘門唯一入口）：有權益任用，
  /// 否則只用到免費名單。經 [StoreGate.canUseModule]，唔好喺度
  /// 各自寫判斷。
  bool _canUseModule(String source) =>
      StoreGate(
        widget.store,
        AppScope.of(context).repository,
      ).canUseModule(source);

  /// 已安裝限制級模組（manifest 申報 adult）：未贊助／試用已到期
  /// 唔播得（同 MacCMS 鎖定共用 adult 權益）。MacCMS 源唔係模組，
  /// 唔經呢度（見 _macCmsLocked），避免同一個源彈兩次提示。
  /// +202：入咗免費名單嘅限制級模組（例如 xbook）唔鎖——免費
  /// 名單凌駕成人門檻。
  bool _moduleLocked(String source) =>
      !isMacCmsSource(widget.store, source) &&
      SourceSite.byId(source).adult &&
      !_canUseModule(source);

  /// 免費名單以外嘅已裝模組：未贊助／試用已到期唔播得（+202）。
  /// MacCMS 源唔經呢度（見 _macCmsLocked）。限制級模組同時受
  /// [_moduleLocked] 管，嗰邊先彈限制級提示，呢度唔會重複彈。
  bool _freeLocked(String source) =>
      !isMacCmsSource(widget.store, source) && !_canUseModule(source);

  Future<bool> _play(
    int index, {
    bool resume = false,
    bool fromAutoplay = false,
  }) async {
    final details = _details!;
    if (_moduleLocked(details.drama.source)) {
      // 下載／安裝嗰陣 needsRedeem 已經閘咗，呢度補返播放嗰陣
      // 嘅檢查：試用已到期但模組仲喺機入面，唔可以直接播。
      // 先靜默刷新一次權益（啱啱經 bot 兌換／另一部機解鎖嘅
      // 情況），仲未解鎖先提示；自動播放唔彈窗，靜默唔播。
      await StoreGate(
        widget.store,
        AppScope.of(context).repository,
      ).refreshEntitlements();
      if (!mounted) return false;
      if (_moduleLocked(details.drama.source)) {
        if (fromAutoplay) return false;
        final redeemed = await showRedeemDialog(
          context,
          widget.store,
          gateIntro: true,
          intro: '此限制级站源需赞助后才可播放。兑换成功后，此同步账号在所有设备上都可播放。',
        );
        if (!redeemed || !mounted) return false;
      }
    }
    if (_freeLocked(details.drama.source)) {
      // 免費名單以外嘅模組：試用已到期但模組仲喺機入面，唔可以
      // 直接播（模組本身唔刪除，追劇／歷史／設定保留，贊助返
      // 即刻用得返）。先靜默刷新一次權益（啱啱經 bot 兌換／
      // 另一部機解鎖嘅情況），仲未解鎖先提示；自動播放唔彈窗，
      // 靜默唔播。限制級模組上面已經彈過限制級提示，唔會入到呢度。
      await StoreGate(
        widget.store,
        AppScope.of(context).repository,
      ).refreshEntitlements();
      if (!mounted) return false;
      if (_freeLocked(details.drama.source)) {
        if (fromAutoplay) return false;
        final redeemed = await showRedeemDialog(
          context,
          widget.store,
          gateIntro: true,
          intro: '此站源不在免费名单内，需赞助后才可播放。兑换成功后，此同步账号在所有设备上都可播放。',
        );
        if (!redeemed || !mounted) return false;
      }
    }
    if (_comic) {
      await _read(index, resume: resume);
      return true;
    }
    if (_novel) {
      await _readNovel(index, resume: resume);
      return true;
    }
    if (_macCmsLocked(details.drama.source)) {
      // 先靜默刷新一次權益（啱啱經 bot 兌換/另一部機解鎖嘅情況），
      // 仲未解鎖先提示；自動播放唔彈窗，靜默唔播。
      await StoreGate(
        widget.store,
        AppScope.of(context).repository,
      ).refreshEntitlements();
      if (!mounted) return false;
      if (_macCmsLocked(details.drama.source)) {
        if (fromAutoplay) return false;
        final redeemed = await showRedeemDialog(
          context,
          widget.store,
          gateIntro: true,
          intro: '影视库站源需赞助后才可播放。兑换成功后，此同步账号在所有设备上都可播放。',
        );
        if (!redeemed || !mounted) return false;
      }
    }
    final episode = details.episodes[index];
    if (episode.vip &&
        SourceSite.byId(details.drama.source).vipPrompt &&
        await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                title: Text(zh('这是一集 VIP 内容')),
                content: Text(zh('站源可能只提供试看或限制播放。')),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(zh('尝试播放')),
                  ),
                ],
              ),
            ) !=
            true) {
      return false;
    }
    if (!mounted || !details.allowed) return false;
    final position = _startAt(index, resume: resume);
    final handle = _handle ?? _open(index, position: position);
    _handle = null;
    handle.session.syncSeasons(details.seasons);
    handle.session.start(index, position: position);
    _watching = true;
    _watched = handle;
    final route = MaterialPageRoute<void>(
      builder: (_) => PlaybackPage(store: widget.store, handle: handle),
    );
    final closed = Navigator.of(context, rootNavigator: true).push(route);
    if (_curtain && !_direct) _liftCurtainAfter(route.animation!);
    await closed;
    _watching = false;
    _watched = null;
    if (!mounted || _curtain || ModalRoute.of(context)?.isCurrent != true) {
      return true;
    }
    final played = handle.session.detail.drama.id;
    if (played != details.drama.id) {
      final season = details.seasons
          .where((season) => season.drama.id == played)
          .firstOrNull;
      if (season != null) await details.selectSeason(season);
      if (!mounted) return true;
    }
    if (AppScope.of(context).television) _focusWatched(details);
    return true;
  }

  void _focusWatched(DramaDetails details) {
    final index = details.currentIndex;
    if (index == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _televisionDetail.currentState?.focusEpisode(index);
    });
  }

  void _download() => openPage<void>(
    context,
    (_) => DownloadPickerPage(store: widget.store, detail: _detail),
  );

  /// WebDAV 站源（模組 id "webdav"）：演員／tag 嚟自 .nfo，
  /// 搜尋係檔名對照，撳入去搜尋無意義；頭像查詢亦行專用鏈。
  bool _isWebdavSource(String sourceId) => sourceId == 'webdav';

  /// 撳演員：cast 帶 actor 參照（模組申報）→ 開該演員作品目錄；
  /// 冇 actor → 只搜該模組（同 tag 點擊一致嘅 scoped 搜尋）。
  void _openCast(Drama drama, CastMember member) {
    // MacCMS 搜唔到演員，演員列只顯示（_castSection 已唔包撳壓，
    // 呢度再兜底一次）。
    if (isMacCmsSource(widget.store, drama.source)) return;
    // WebDAV 演員嚟自 .nfo，冇 actor 參照、搜尋又係檔名對照，
    // 撳入去搜無意義，只顯示（同 MacCMS 一樣，呢度再兜底一次）。
    if (_isWebdavSource(drama.source)) return;
    final ref = member.actor.trim();
    if (ref.isEmpty) {
      _openTag(drama, member.name);
      return;
    }
    final site = SourceSite.byId(drama.source);
    if (!widget.store.allowsSource(site.id)) return;
    openPage<void>(
      context,
      (_) => ActorCatalogPage(
        store: widget.store,
        source: site,
        actorRef: ref,
        actorName: member.name,
      ),
    );
  }

  void _openTag(Drama drama, String tag) {
    final query = tag.trim();
    if (query.isEmpty) return;
    final site = SourceSite.byId(drama.source);
    if (!site.onlineSearch || !widget.store.allowsSource(site.id)) return;
    openPage<void>(
      context,
      (_) => SearchPage(
        store: widget.store,
        source: site,
        query: query,
        scoped: true,
      ),
    );
  }

  Future<void> _toggleFavoriteTag(Drama drama, String tag) async {
    final query = tag.trim();
    if (query.isEmpty || !widget.store.allowsSource(drama.source)) return;
    unawaited(HapticFeedback.selectionClick());
    try {
      final added = await widget.store.toggleFavoriteTag(drama.source, query);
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

  // ---- 多線路選集分組 ----
  // 標題形如「線路① · 第7集」「線路2-第01集」：分隔符前嘅前綴含
  // 線路/線/源字樣先算線路前綴，普通集名唔分組。
  static final _linePrefix = RegExp(
    r'^\s*([^·•・\-—_]{1,20}?)\s*[·•・\-—_]\s*(.+)$',
  );

  ({String line, String rest})? _parseLine(String title) {
    final match = _linePrefix.firstMatch(title.trim());
    if (match == null) return null;
    final line = match.group(1)!.trim();
    final rest = match.group(2)!.trim();
    if (rest.isEmpty) return null;
    if (!line.contains('线路') &&
        !line.contains('線路') &&
        !line.contains('线') &&
        !line.contains('線') &&
        !line.contains('源')) {
      return null;
    }
    return (line: line, rest: rest);
  }

  /// 線路分組（保序）：每組係線路名 + 全域集索引清單。
  /// 少於兩條線路、或帶前綴嘅集唔過半 → 回空清單，介面同以前一樣。
  List<({String name, List<int> indices})> _lineGroups(
    DramaDetails details,
  ) {
    if (_comic || _novel) return const [];
    final order = <String>[];
    final byLine = <String, List<int>>{};
    var prefixed = 0;
    for (var i = 0; i < details.episodes.length; i++) {
      final parsed = _parseLine(details.episodes[i].title);
      final name = parsed?.line ?? '其他';
      if (parsed != null) prefixed++;
      if (!byLine.containsKey(name)) order.add(name);
      byLine.putIfAbsent(name, () => []).add(i);
    }
    final lines = order.where((name) => name != '其他').length;
    if (lines < 2 || prefixed * 2 <= details.episodes.length) {
      return const [];
    }
    return [
      for (final name in order) (name: name, indices: byLine[name]!),
    ];
  }

  /// 當前顯示嘅線路：用戶揀過用用戶嘅，否則「繼續播放」嗰集
  /// （resumeIndex）所在線路，再否則第一條。換劇自動重置。
  ({String name, List<int> indices})? _activeLine(
    DramaDetails details,
    List<({String name, List<int> indices})> groups,
  ) {
    if (groups.isEmpty) return null;
    final key = '${details.drama.id}:${details.episodes.length}';
    if (key != _lineDramaKey) {
      _lineDramaKey = key;
      _selectedLine = null;
    }
    for (final group in groups) {
      if (group.name == _selectedLine) return group;
    }
    final resume = details.resumeIndex;
    for (final group in groups) {
      if (group.indices.contains(resume)) return group;
    }
    return groups.first;
  }

  String _episodeRestTitle(Episode episode) =>
      _parseLine(episode.title)?.rest ?? episode.label;

  Widget _lineChips(
    DramaDetails details,
    _Metrics m,
    List<({String name, List<int> indices})> groups,
    ({String name, List<int> indices}) active, {
    double gutter = 0,
  }) {
    // Arcane 手机版：线路文字页签 + 金色下划线（截图样式），
    // 切换行为与胶囊版一致（只换列表不播放）。
    if (_arcanePhone) {
      return SizedBox(
        height: 40,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: gutter),
          itemCount: groups.length,
          separatorBuilder: (_, _) => const SizedBox(width: 26),
          itemBuilder: (context, i) {
            final selected = groups[i].name == active.name;
            return InkWell(
              onTap: () => setState(() => _selectedLine = groups[i].name),
              overlayColor: const WidgetStatePropertyAll(Colors.transparent),
              splashFactory: NoSplash.splashFactory,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    zh(groups[i].name),
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: selected
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: selected
                          ? ArcaneTheme.textPrimary
                          : ArcaneTheme.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    height: 3,
                    width: 34,
                    decoration: BoxDecoration(
                      color: selected
                          ? ArcaneTheme.accent
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      );
    }
    return SizedBox(
    height: m.chip + 2,
    child: HorizontalScrollArrows(
      builder: (context, controller) => ListView.separated(
        controller: controller,
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(gutter, 2, gutter, 0),
        itemCount: groups.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) => _GroupChip(
          label: zh(groups[i].name),
          selected: groups[i].name == active.name,
          metrics: m,
          // 切線路只換列表，唔播放。
          onPressed: () => setState(() => _selectedLine = groups[i].name),
        ),
      ),
    ),
    );
  }

  /// 線路模式嘅集列表：只顯示當前線路嘅集，集名去前綴；
  /// cell 撳落去傳嘅係全域索引（indices 入面嘅原位置），唔會錯位。
  Widget _lineRows(
    DramaDetails details,
    _Metrics m,
    ({String name, List<int> indices}) active, {
    double gutter = 0,
  }) {
    final current = details.currentIndex;
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = _columnsFor(
          details,
          m,
          constraints.maxWidth - gutter * 2,
        );
        final extent = _arcaneExtent(m, constraints.maxWidth - gutter * 2);
        final indices = active.indices;
        Widget cell(int offset) {
          final index = indices[offset];
          final episode = details.episodes[index];
          return _EpisodeCell(
            key: index == current
                ? _currentEpisode
                : ValueKey('episode-$index'),
            episode: episode,
            label: _episodeRestTitle(episode),
            named: true,
            comic: false,
            arcane: _arcanePhone,
            metrics: m,
            current: index == current,
            watched: current != null && index < current,
            onPressed: () => _play(index),
          );
        }

        return Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: Column(
            spacing: m.cellGap,
            children: [
              for (var row = 0; row < indices.length; row += columns)
                SizedBox(
                  height: extent,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: m.cellGap,
                    children: [
                      for (
                        var offset = row;
                        offset < row + columns;
                        offset++
                      )
                        Expanded(
                          child: offset < indices.length
                              ? cell(offset)
                              : const SizedBox.shrink(),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  void _locate(int index) {
    // 線路模式：先切去該集所在線路，再捲到高亮格。
    final groups = _lineGroups(_details!);
    if (groups.isNotEmpty) {
      for (final group in groups) {
        if (group.indices.contains(index)) {
          setState(() => _selectedLine = group.name);
          break;
        }
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _currentEpisode.currentContext;
        if (target == null || !target.mounted) return;
        final box = target.findRenderObject();
        final position = Scrollable.maybeOf(
          target,
          axis: Axis.vertical,
        )?.position;
        if (box == null || position == null) return;
        unawaited(
          position.ensureVisible(
            box,
            alignment: 0.3,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          ),
        );
      });
      return;
    }
    final group = index ~/ episodeGroupSize;
    _details!.selectGroup(group);
    final pager = _groupPager;
    if (pager != null && pager.hasClients) {
      _groupTarget = null;
      pager.jumpToPage(group);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _currentEpisode.currentContext;
      if (target == null || !target.mounted) return;
      final box = target.findRenderObject();
      final position = Scrollable.maybeOf(
        target,
        axis: Axis.vertical,
      )?.position;
      if (box == null || position == null) return;
      unawaited(
        position.ensureVisible(
          box,
          alignment: 0.3,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _details!,
    builder: (context, _) {
      final details = _details!;
      _renewKeys(details.drama.id);
      if (!details.allowed) {
        return Scaffold(
          appBar: AppBar(),
          body: StatusView(
            title: '当前用户无权访问',
            message: '请返回剧库后重新选择。',
            icon: Icons.lock_outline_rounded,
            action: '返回',
            onAction: () => Navigator.of(context).maybePop(),
          ),
        );
      }
      final form = AppScope.formFactorOf(context);
      if (form == FormFactor.television) return _televisionPage(details);
      final Widget page;
      if (_curtain) {
        page = _transition(widget.drama);
      } else if (form == FormFactor.phone ||
          MediaQuery.sizeOf(context).width < 840) {
        page = _phonePage(details);
      } else {
        page = _widePage(details, desktop: form == FormFactor.window);
      }
      return _arcane ? ArcaneTheme.wrap(context, page) : page;
    },
  );

  PreferredSizeWidget _appBar(
    DramaDetails details,
    double height, {
    bool glass = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    return AppBar(
      toolbarHeight: height,
      backgroundColor: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.scrolledUnder)
            ? colors.surface.withValues(alpha: .45)
            : Colors.transparent,
      ),
      // 玻璃版 AppBar：捲動時內容喺半透明模糊底下透出（未捲動時只有
      // 模糊、冇底色，封面 backdrop 本身已模糊，視覺上無痕）。
      flexibleSpace: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: const SizedBox.expand(),
        ),
      ),
      // 手機版：返回同刷新改液態玻璃圓掣（位於 Navigator 頁面內，
      // Tooltip/Overlay 祖先齊全）。
      leading: glass
          ? Padding(
              padding: const EdgeInsets.only(left: 12),
              child: GlassCircleButton(
                icon: Icons.arrow_back_rounded,
                tooltip: zh('返回'),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            )
          : null,
      actions: [
        if (glass) ...[
          if (_showSwapIcon(details))
            Builder(
              builder: (buttonContext) => GlassCircleButton(
                icon: Icons.swap_horiz_rounded,
                tooltip: _swapTooltip(details),
                onPressed: details.drama.title.trim().isEmpty
                    ? null
                    : () => unawaited(_onSwapPressed(buttonContext, details)),
              ),
            ),
          const SizedBox(width: 8),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: GlassCircleButton(
              icon: Icons.refresh_rounded,
              tooltip: zh('更新剧集信息'),
              onPressed: details.loading ? null : _refresh,
            ),
          ),
        ] else ...[
          if (_showSwapIcon(details))
            Builder(
              builder: (buttonContext) => IconButton(
                tooltip: _swapTooltip(details),
                onPressed: details.drama.title.trim().isEmpty
                    ? null
                    : () => unawaited(_onSwapPressed(buttonContext, details)),
                icon: const Icon(Icons.swap_horiz_rounded),
              ),
            ),
          IconButton(
            tooltip: zh('更新剧集信息'),
            onPressed: details.loading ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ],
    );
  }

  Widget _withBackdrop(Drama drama, double height, Widget child) {
    final theme = Theme.of(context);
    final surface = theme.colorScheme.surface;
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: height,
          child: CoverBackdrop(
            drama: drama,
            sigma: 36,
            opacity: theme.brightness == Brightness.dark ? 0.55 : 0.45,
            overlay: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0, 0.92],
              colors: [surface.withValues(alpha: 0), surface],
            ),
          ),
        ),
        child,
      ],
    );
  }

  Widget _enter(int index, Widget child) => EnterOnce(
    id: 'section-$index',
    played: _played,
    index: index,
    child: child,
  );

  Widget _phonePage(DramaDetails details) {
    if (_arcane) return _arcanePhonePage(details);
    const m = _phone;
    final top = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final drama = details.drama;
    return Scaffold(
      extendBodyBehindAppBar: true,
      // 內容捲到浮動玻璃操作列底下。
      extendBody: true,
      appBar: _appBar(details, kToolbarHeight, glass: true),
      body: PullRefresh(
        edgeOffset: top,
        onRefresh: _refresh,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: _withBackdrop(
                drama,
                top + 250,
                Padding(
                  padding: EdgeInsets.fromLTRB(20, top + 4, 20, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 16,
                        children: [
                          _cover(drama, m),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: _enter(
                                0,
                                _followingHeadline(details, m, 6),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_stats(drama, m) case final stats?)
                        Padding(
                          padding: const EdgeInsets.only(top: 14),
                          child: _enter(1, stats),
                        ),
                      if (_tags(drama, m) case final tags?)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: _enter(2, tags),
                        ),
                      if (drama.description.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: _enter(3, _description(drama, m)),
                        ),
                      if (details.warning.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: _warning(details.warning, m),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (details.cast.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                  child: _castSection(details, m),
                ),
              ),
            if (details.seasons.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                  child: _seasonRow(details, m),
                ),
              ),
            if (details.episodes.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _episodeStatus(details, metrics: m, gutter: 20),
              )
            else ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
                  child: _episodeHeader(details, m),
                ),
              ),
              if (_lineGroups(details) case final lineGroups
                  when lineGroups.isNotEmpty)
                SliverToBoxAdapter(
                  child: _lineChips(
                    details,
                    m,
                    lineGroups,
                    _activeLine(details, lineGroups)!,
                    gutter: 20,
                  ),
                )
              else if (details.groupCount > 1)
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: m.chip + 2,
                    child: HorizontalScrollArrows(
                      builder: (context, controller) => ListView.separated(
                        controller: controller,
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(20, 2, 20, 0),
                        itemCount: details.groupCount,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (context, group) =>
                            _groupChip(details, m, group),
                      ),
                    ),
                  ),
                ),
              SliverPadding(
                // 底部留位俾浮動玻璃操作列（extendBody 之下內容會捲入其底）。
                padding: const EdgeInsets.fromLTRB(0, 12, 0, 100),
                sliver: SliverToBoxAdapter(
                  child: _swipeGroups(details, m, gutter: 20),
                ),
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: GlassSurface(
            borderRadius: BorderRadius.circular(32),
            child: Material(
              type: MaterialType.transparency,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Row(
                  spacing: 12,
                  children: [
                    if (_canDownload)
                      FocusRing(
                        radius: m.button / 2,
                        child: IconButton.filledTonal(
                          tooltip: zh('下载选集'),
                          onPressed: _ready ? _download : null,
                          style: IconButton.styleFrom(
                            minimumSize: Size.square(m.button),
                          ),
                          icon: const Icon(Icons.download_rounded),
                        ),
                      ),
                    Expanded(child: _playButton(details, m)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Arcane 详情（截图三）：全屏海报背景渐变到深底，片名/
  /// 源名胶囊/元信息/立即播放压在海报下部，简介、线路页签、
  /// 剧集卡片在下面。线路分组逻辑（_lineGroups/_activeLine）
  /// 与原详情共用，只换呈现；播放/下载/追剧入口一个不少，
  /// 截图右侧的搜索/日历/…没有对应数据，换成真实的追剧/
  /// 收藏/下载/模块动作，不放死按钮。
  Widget _arcanePhonePage(DramaDetails details) {
    const m = _phone;
    final top = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final drama = details.drama;
    final size = MediaQuery.sizeOf(context);
    final posterHeight = (size.height * 0.58).clamp(430.0, 640.0);
    final meta = [
      if (drama.category.isNotEmpty) drama.category,
      if (drama.episodes > 0) '共 ${drama.episodes} 集',
      if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
        drama.releaseLabel,
      if (drama.onlineDate.isNotEmpty) drama.onlineDate,
    ].join(' · ');
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: _appBar(details, kToolbarHeight, glass: true),
      body: PullRefresh(
        edgeOffset: top,
        onRefresh: _refresh,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: SizedBox(
                height: posterHeight,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: ArcaneTheme.surface),
                    if (drama.id.isNotEmpty)
                      CoverImage(
                        key: ValueKey('${drama.id}\u0000${drama.cover}'),
                        drama: drama,
                        repository: AppScope.of(context).repository,
                        placeholder: const ColoredBox(
                          color: ArcaneTheme.surface,
                        ),
                        retryable: false,
                      ),
                    const IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: [0, 0.45, 0.82, 1],
                            colors: [
                              Color(0x66000000),
                              Colors.transparent,
                              Color(0xCC12131A),
                              ArcaneTheme.background,
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 14,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            zhContent(drama.title),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 30,
                              fontWeight: FontWeight.w800,
                              height: 1.25,
                              shadows: [
                                Shadow(color: Color(0x99000000), blurRadius: 12),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _arcaneSourceCapsule(details),
                              if (drama.score.isNotEmpty)
                                Text(
                                  '★ ${drama.score}',
                                  style: const TextStyle(
                                    color: Color(0xFFFFC542),
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              if (meta.isNotEmpty)
                                Text(
                                  zhContent(meta),
                                  style: const TextStyle(
                                    color: ArcaneTheme.textPrimary,
                                    fontSize: 14.5,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          Row(
                            spacing: 12,
                            children: [
                              Expanded(child: _playButton(details, m)),
                              if (_canDownload)
                                IconButton.filledTonal(
                                  tooltip: zh('下载选集'),
                                  onPressed: _ready ? _download : null,
                                  style: IconButton.styleFrom(
                                    minimumSize: Size.square(m.button),
                                  ),
                                  icon: const Icon(Icons.download_rounded),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FollowPill(
                                store: widget.store,
                                drama: drama,
                                height: m.follow,
                              ),
                              LibrarySavePill(
                                store: widget.store,
                                drama: drama,
                                height: m.follow,
                              ),
                              DetailActionPills(drama: drama, height: m.follow),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (drama.description.isNotEmpty)
                      _description(drama, m),
                    if (_stats(drama, m) case final stats?)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: stats,
                      ),
                    if (_tags(drama, m) case final tags?)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: tags,
                      ),
                    if (details.warning.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: _warning(details.warning, m),
                      ),
                  ],
                ),
              ),
            ),
            if (details.cast.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: _castSection(details, m),
                ),
              ),
            if (details.seasons.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                  child: _seasonRow(details, m),
                ),
              ),
            if (details.episodes.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _episodeStatus(details, metrics: m, gutter: 16),
              )
            else ...[
              // 线路页签在剧集标题上方（截图顺序）；分组逻辑不变。
              if (_lineGroups(details) case final lineGroups
                  when lineGroups.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: _lineChips(
                      details,
                      m,
                      lineGroups,
                      _activeLine(details, lineGroups)!,
                      gutter: 16,
                    ),
                  ),
                ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 8, 0),
                  child: _episodeHeader(details, m),
                ),
              ),
              if (_lineGroups(details).isEmpty && details.groupCount > 1)
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: m.chip + 2,
                    child: HorizontalScrollArrows(
                      builder: (context, controller) => ListView.separated(
                        controller: controller,
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
                        itemCount: details.groupCount,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (context, group) =>
                            _groupChip(details, m, group),
                      ),
                    ),
                  ),
                ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  0,
                  12,
                  0,
                  28 + MediaQuery.paddingOf(context).bottom,
                ),
                sliver: SliverToBoxAdapter(
                  child: _swipeGroups(details, m, gutter: 16),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 源名胶囊：有同名剧切换时可点开切换（截图的下拉），
  /// 没有就只是源名展示，不做假下拉。
  Widget _arcaneSourceCapsule(DramaDetails details) {
    final name = SourceSite.byId(details.drama.source).displayName;
    final capsule = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            zhContent(name),
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          if (_showSwapIcon(details)) ...[
            const SizedBox(width: 4),
            const Icon(Icons.arrow_drop_down_rounded, size: 20),
          ],
        ],
      ),
    );
    if (!_showSwapIcon(details)) return capsule;
    return Builder(
      builder: (anchor) => InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: details.drama.title.trim().isEmpty
            ? null
            : () => unawaited(_onSwapPressed(anchor, details)),
        child: capsule,
      ),
    );
  }

  Widget _widePage(DramaDetails details, {required bool desktop}) {
    final m = desktop ? _desktop : _pad;
    final top = MediaQuery.paddingOf(context).top + 64;
    final inset = desktop ? 32.0 : 24.0;
    final gap = desktop ? 40.0 : 32.0;
    final side = desktop ? 420.0 : 380.0;
    final drama = details.drama;
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: desktop ? 20 : 18,
          children: [
            _cover(drama, m),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: _enter(0, _followingHeadline(details, m, 4)),
              ),
            ),
          ],
        ),
        if (_stats(drama, m) case final stats?)
          Padding(
            padding: EdgeInsets.only(top: desktop ? 18 : 16),
            child: _enter(1, stats),
          ),
        if (_tags(drama, m) case final tags?)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: _enter(2, tags),
          ),
        Padding(
          padding: EdgeInsets.only(top: desktop ? 22 : 20),
          child: Row(
            spacing: 12,
            children: [
              Expanded(child: _playButton(details, m)),
              if (_canDownload) _downloadButton(m),
            ],
          ),
        ),
        if (drama.description.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: desktop ? 22 : 20),
            child: _enter(3, _description(drama, m)),
          ),
        if (details.warning.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: _warning(details.warning, m),
          ),
      ],
    );
    final episodeList = details.episodes.isEmpty
        ? SizedBox(
            key: const ValueKey('status'),
            height: 320,
            child: _episodeStatus(details, metrics: m),
          )
        : Column(
            key: const ValueKey('episodes'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: desktop ? 44 : 48,
                child: _episodeHeader(details, m),
              ),
              if (_lineGroups(details) case final lineGroups
                  when lineGroups.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: _lineChips(
                    details,
                    m,
                    lineGroups,
                    _activeLine(details, lineGroups)!,
                  ),
                )
              else if (details.groupCount > 1)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (var group = 0; group < details.groupCount; group++)
                        _groupChip(details, m, group),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: desktop ? _grid(details, m) : _swipeGroups(details, m),
              ),
            ],
          );
    final episodes = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (details.cast.isNotEmpty) _castSection(details, m),
        if (details.seasons.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _seasonRow(details, m),
          ),
        FadeSwitcher(alignment: Alignment.topCenter, child: episodeList),
      ],
    );
    return Scaffold(
      key: _scaffoldKey,
      extendBodyBehindAppBar: true,
      endDrawer: _episodeDrawer(details),
      appBar: _appBar(details, 64),
      body: SingleChildScrollView(
        child: _withBackdrop(
          drama,
          top + 336,
          Padding(
            padding: EdgeInsets.fromLTRB(inset, top + 4, inset, 40),
            child: LayoutBuilder(
              builder: (context, constraints) =>
                  constraints.maxWidth >= side + gap + 480
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: gap,
                      children: [
                        SizedBox(width: side, child: info),
                        Expanded(child: episodes),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: gap,
                      children: [info, episodes],
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _televisionPage(DramaDetails details) {
    if (_ready && !_entered) {
      _entered = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _televisionDetail.currentState?.focusPlay();
      });
    }
    return Scaffold(
      body: TelevisionDetail(
        key: _televisionDetail,
        details: details,
        store: widget.store,
        coverAspect: _coverAspect,
        status: _episodeStatus(details, autofocus: true),
        onResume: _ready
            ? () => _play(details.resumeIndex, resume: true)
            : null,
        onEpisode: _play,
        onSeason: (season) => unawaited(_selectSeason(season)),
        onDescription: () => showDialog<void>(
          context: context,
          builder: (_) => _DescriptionDialog(drama: details.drama),
        ),
        onTag: (tag) => _openTag(details.drama, tag),
      ),
    );
  }

  Widget _transition(Drama drama) {
    final theme = Theme.of(context);
    final surface = theme.colorScheme.surface;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(backgroundColor: Colors.transparent),
      body: Stack(
        fit: StackFit.expand,
        children: [
          CoverBackdrop(
            drama: drama,
            sigma: 36,
            opacity: theme.brightness == Brightness.dark ? 0.55 : 0.45,
            overlay: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [surface.withValues(alpha: .2), surface],
            ),
          ),
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _cover(drama, _phone),
                    const SizedBox(height: 20),
                    Text(
                      zhContent(drama.title),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 28),
                    LayoutBuilder(
                      builder: (context, constraints) => SizedBox(
                        width: math.min(420.0, constraints.maxWidth),
                        child: Shimmer(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const SkeletonLine(
                                height: 15,
                                widthFactor: .5,
                                alignment: Alignment.center,
                              ),
                              const SizedBox(height: 12),
                              const SkeletonLine(
                                height: 15,
                                widthFactor: .88,
                                alignment: Alignment.center,
                              ),
                              const SizedBox(height: 6),
                              const SkeletonLine(
                                height: 15,
                                widthFactor: .72,
                                alignment: Alignment.center,
                              ),
                              const SizedBox(height: 24),
                              ChipsGridSkeleton(
                                cellHeight: _cellExtent(_phone),
                                radius: _phone.cellRadius,
                                gap: _phone.cellGap,
                                columns: _phone.columns,
                                rows: 2,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cover(Drama drama, _Metrics m) => DecoratedBox(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(m.coverRadius),
      boxShadow: const [
        BoxShadow(
          color: Color(0x4D000000),
          blurRadius: 26,
          offset: Offset(0, 10),
        ),
      ],
    ),
    child: SizedBox.fromSize(
      size: _coverSize(m),
      child: DramaCover(drama: drama, radius: m.coverRadius),
    ),
  );

  Widget _headline(
    DramaDetails details,
    _Metrics m, {
    double spacing = 8,
    List<Widget> trailing = const [],
  }) {
    final drama = details.drama;
    TextStyle sub(double size) => TextStyle(
      fontSize: size,
      height: 1.5,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final meta = [
      SourceSite.byId(drama.source).displayName,
      if (drama.episodes > 0) '共 ${drama.episodes} 集',
      if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
        drama.releaseLabel,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: spacing,
      children: [
        Text(
          zhContent(drama.title),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: m.title,
            fontWeight: FontWeight.w800,
            height: 1.3,
          ),
        ),
        Text(zhContent(meta.join(' · ')), style: sub(m.meta)),
        if (drama.score.isNotEmpty)
          Text(zh('评分 ${drama.score}'), style: sub(m.meta)),
        if (drama.category.isNotEmpty) Text(zhContent(drama.category), style: sub(m.meta)),
        if (drama.source == 'huangdou')
          Text(
            drama.vipStatus == null
                ? zh('VIP 状态待补齐')
                : drama.vip
                ? zh('VIP 内容')
                : zh('免费内容'),
            style: sub(m.tag),
          ),
        ...trailing,
      ],
    );
  }

  Widget _followingHeadline(DramaDetails details, _Metrics m, double top) =>
      ConstrainedBox(
        constraints: BoxConstraints(minHeight: m.cover.height - top),
        child: IntrinsicHeight(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _headline(details, m),
              const Spacer(),
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(
                  spacing: 8,
                  children: [
                    FollowPill(
                      store: widget.store,
                      drama: details.drama,
                      height: m.follow,
                      followLabel: _novel ? '加入书架' : '追剧',
                      followedLabel: _novel ? '已在书架' : '已追剧',
                    ),
                    LibrarySavePill(
                      store: widget.store,
                      drama: details.drama,
                      height: m.follow,
                    ),
                    DetailActionPills(drama: details.drama, height: m.follow),
                  ],
                ),
              ),
            ],
          ),
        ),
      );

  Widget? _stats(Drama drama, _Metrics m) {
    final stats = [
      if (drama.onlineDate.isNotEmpty) zh('${drama.onlineDate} 上线'),
      if (drama.views.isNotEmpty && drama.views != '0') '播放 ${drama.views}',
    ];
    if (stats.isEmpty) return null;
    return Text(
      stats.join(' · '),
      style: TextStyle(
        fontSize: m.note,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }

  Widget? _tags(Drama drama, _Metrics m) {
    if (drama.tags.isEmpty) return null;
    final colors = Theme.of(context).colorScheme;
    // WebDAV tag 嚟自 .nfo（genre＋演員名），搜尋係檔名對照，
    // 撳落去搜無意義：只顯示，唔可撳（連長撳收藏都唔得）。
    final searchable =
        SourceSite.byId(drama.source).onlineSearch &&
        widget.store.allowsSource(drama.source) &&
        !_isWebdavSource(drama.source);
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) => Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final tag in drama.tags.take(24))
            Builder(
              builder: (context) {
                final saved = widget.store.isFavoriteTag(drama.source, tag);
                return FocusRing(
                  radius: 6,
                  child: Material(
                    color: glassCellColor(context, selected: saved),
                    borderRadius: BorderRadius.circular(6),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: searchable ? () => _openTag(drama, tag) : null,
                      onLongPress: searchable
                          ? () => _toggleFavoriteTag(drama, tag)
                          : null,
                      onSecondaryTap: searchable
                          ? () => _toggleFavoriteTag(drama, tag)
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 4,
                          children: [
                            if (saved)
                              Icon(
                                Icons.star_rounded,
                                size: m.tag + 1,
                                color: colors.onPrimaryContainer,
                              ),
                            Text(
                              zhContent(tag),
                              style: TextStyle(
                                fontSize: m.tag,
                                color: saved ? colors.onPrimaryContainer : null,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _description(Drama drama, _Metrics m) {
    final colors = Theme.of(context).colorScheme;
    final style = TextStyle(
      fontSize: m.body,
      height: m.bodyHeight,
      color: colors.onSurfaceVariant,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final overflows = _exceeds(
          drama.description,
          style,
          3,
          constraints.maxWidth,
        );
        final label = Text(zh(_expanded ? '收起简介' : '展开简介'));
        void toggle() => setState(() => _expanded = !_expanded);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedSize(
              duration: Motion.of(context, Motion.long),
              curve: Motion.standard,
              alignment: Alignment.topCenter,
              child: Text(
                zhContent(drama.description),
                maxLines: _expanded ? null : 3,
                overflow: _expanded ? null : TextOverflow.ellipsis,
                style: style,
              ),
            ),
            if (overflows)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: toggle,
                  child: FadeSwitcher(
                    duration: Motion.short,
                    child: KeyedSubtree(key: ValueKey(_expanded), child: label),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  bool _exceeds(String text, TextStyle style, int maxLines, double width) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: maxLines,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: width);
    final exceeds = painter.didExceedMaxLines;
    painter.dispose();
    return exceeds;
  }

  Widget _warning(String text, _Metrics m) {
    final color = Theme.of(context).colorScheme.error;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(
            Icons.error_outline_rounded,
            size: m.note + 3,
            color: color,
          ),
        ),
        Expanded(
          child: Text(
            zh(text),
            style: TextStyle(fontSize: m.note, height: 1.5, color: color),
          ),
        ),
      ],
    );
  }

  Widget _playButton(DramaDetails details, _Metrics m) {
    final label = _novel
        ? details.watch != null && details.episodes.isNotEmpty
              ? zh(
                  '继续阅读 · 第 ${details.episodes[details.resumeIndex].number} 章',
                )
              : zh('开始阅读')
        : _comic
        ? zh('开始阅读')
        : details.watch != null && details.episodes.isNotEmpty
        ? zh('继续播放 · 第 ${details.episodes[details.resumeIndex].number} 集')
        : zh('立即播放');
    return FocusRing(
      radius: m.button / 2,
      child: FilledButton.icon(
        key: const ValueKey('detail-play'),
        onPressed: _ready
            ? () => _play(details.resumeIndex, resume: true)
            : null,
        style: FilledButton.styleFrom(
          minimumSize: Size(0, m.button),
          iconSize: m.buttonIcon,
          textStyle: TextStyle(
            fontSize: m.buttonText,
            fontWeight: FontWeight.w700,
          ),
        ),
        icon: Icon(
          _comic || _novel
              ? Icons.menu_book_rounded
              : Icons.play_arrow_rounded,
        ),
        label: FadeSwitcher(
          child: Text(
            label,
            key: ValueKey(label),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }

  Widget _downloadButton(_Metrics m) => FocusRing(
    radius: m.button / 2,
    child: FilledButton.tonalIcon(
      onPressed: _ready ? _download : null,
      style: FilledButton.styleFrom(
        minimumSize: Size(0, m.button),
        iconSize: m.buttonIcon - 2,
        textStyle: TextStyle(
          fontSize: m.buttonText - 1,
          fontWeight: FontWeight.w600,
        ),
      ),
      icon: const Icon(Icons.download_rounded),
      label: Text(zh('下载选集')),
    ),
  );

  Widget _episodeStatus(
    DramaDetails details, {
    bool autofocus = false,
    _Metrics? metrics,
    double gutter = 0,
  }) => FadeSwitcher(
    child: details.loading
        ? _episodeSkeleton(metrics, gutter)
        : _episodeError(details, autofocus),
  );

  /// 集數載入中：跟真實選集格同尺寸嘅骨架格仔。
  /// metrics 為 null 時係電視版（格高 48、10 列）。
  Widget _episodeSkeleton(_Metrics? m, double gutter) => Padding(
    key: const ValueKey('loading'),
    padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 24),
    child: Align(
      alignment: Alignment.topCenter,
      child: Shimmer(
        child: ChipsGridSkeleton(
          cellHeight: m == null ? 48 : _cellExtent(m),
          radius: m?.cellRadius ?? 10,
          gap: m?.cellGap ?? 10,
          columns: m?.columns ?? 10,
          cellWidth: m?.cellWidth ?? 72,
          rows: 3,
        ),
      ),
    ),
  );

  Widget _episodeError(DramaDetails details, bool autofocus) {
    return ErrorStatusView(
      key: const ValueKey('error'),
      title: details.error != null
          ? '剧集信息暂时不可用'
          : _novel
          ? '暂时没有可阅读的章节'
          : _comic
          ? '暂时没有可阅读的话数'
          : '暂时没有可播放的集数',
      message: details.error ?? '可以更新剧集信息后重试。',
      icon: Icons.error_outline_rounded,
      source: widget.drama.source,
      store: widget.store,
      verify: webViewVerifier(context),
      retryLabel: '重试',
      onRetry: details.load,
      autofocus: autofocus,
    );
  }

  Widget _episodeTitle(DramaDetails details, _Metrics m) {
    final current = details.currentIndex;
    final unit = _novel ? '章' : _comic ? '话' : '集';
    final summary = [
      '${details.episodes.length} $unit',
      if (current != null)
        '当前第 ${details.episodes[current].number} $unit',
    ].join(' · ');
    if (_arcanePhone) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            zh('剧集'),
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
          ),
          const SizedBox(width: 8),
          Text(
            zh('· ${details.episodes.length}'),
            style: const TextStyle(
              fontSize: 15,
              color: ArcaneTheme.textSecondary,
            ),
          ),
          if (current != null) ...[
            const SizedBox(width: 8),
            Text(
              zh('当前第 ${details.episodes[current].number} 集'),
              style: const TextStyle(
                fontSize: 13,
                color: ArcaneTheme.textSecondary,
              ),
            ),
          ],
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          zh(_novel ? '选章' : _comic ? '选话' : '选集'),
          style: TextStyle(fontSize: m.section, fontWeight: FontWeight.w700),
        ),
        const SizedBox(width: 8),
        Text(
          zh(summary),
          style: TextStyle(
            fontSize: m.summary,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _episodeHeader(DramaDetails details, _Metrics m) => Row(
    children: [
      Expanded(
        child: Align(
          alignment: Alignment.centerLeft,
          child: _episodeTitle(details, m),
        ),
      ),
      if (details.currentIndex case final current?)
        TextButton(onPressed: () => _locate(current), child: Text(zh('定位当前'))),
      if (MediaQuery.sizeOf(context).width >= 720)
        IconButton(
          tooltip: zh('选集面板'),
          onPressed: _openEpisodeDrawer,
          icon: const Icon(Icons.view_sidebar_rounded),
        ),
    ],
  );

  /// 主演陣容（模組 detail() 申報 cast 先顯示）：圓形頭像（冇圖以
  /// 首字佔位）＋演員名＋飾演角色，橫向捲動，置於選集上方。
  Widget _castSection(DramaDetails details, _Metrics m) {
    final colors = Theme.of(context).colorScheme;
    final cast = details.cast;
    // 頭像查詢鏈按站源 adult 旗標分流（限制級／正常影視）；
    // WebDAV 行專用鏈（gfriends → TMDB，冇就首字佔位）。
    final adult = SourceSite.isAdult(details.drama.source);
    final webdav = _isWebdavSource(details.drama.source);
    // 影視庫（MacCMS）API 搜唔到演員，演員列只顯示、唔可撳。
    // WebDAV 一樣：演員嚟自 .nfo，撳入去搜尋無意義，只顯示。
    final macCms = isMacCmsSource(widget.store, details.drama.source);
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                zh('主演阵容'),
                style: TextStyle(
                  fontSize: m.meta + 3,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${cast.length} 位',
                style: TextStyle(
                  fontSize: m.meta,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 118,
            child: HorizontalScrollArrows(
              builder: (context, controller) => HorizontalScrollBar(
                controller: controller,
                child: ListView.separated(
                  controller: controller,
                  scrollDirection: Axis.horizontal,
                  itemCount: cast.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 16),
                  itemBuilder: (context, index) {
                    final member = cast[index];
                    final content = SizedBox(
                      width: 76,
                      child: Column(
                        children: [
                          ClipOval(
                            child: SizedBox(
                              width: 60,
                              height: 60,
                              child: _CastAvatar(
                                key: ValueKey(member.name),
                                member: member,
                                store: widget.store,
                                adult: adult,
                                webdav: webdav,
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            zhContent(member.name),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: m.meta,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (member.role.isNotEmpty)
                            Text(
                              '${zh('饰')} ${zhContent(member.role)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: m.meta - 1,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    );
                    // MacCMS／WebDAV 演員只顯示，唔包 InkWell（冇撳壓效果）。
                    if (macCms || webdav) return content;
                    return Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _openCast(details.drama, member),
                        child: content,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _openEpisodeDrawer() {
    _scaffoldKey.currentState?.openEndDrawer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_episodeDrawerScroll.hasClients) return;
      final details = _details;
      final current = details?.currentIndex ?? 0;
      var offset = current;
      if (details != null) {
        final active = _activeLine(details, _lineGroups(details));
        if (active != null) {
          final at = active.indices.indexOf(current);
          if (at >= 0) offset = at;
        }
      }
      final position = _episodeDrawerScroll.position;
      _episodeDrawerScroll.jumpTo(
        (offset * 52.0 - 104).clamp(0.0, position.maxScrollExtent),
      );
    });
  }

  /// 右側滑出選集面板（闊屏用）：全部集數列表，現集高亮加剔號，撳即播。
  Widget _episodeDrawer(DramaDetails details) {
    final colors = Theme.of(context).colorScheme;
    final current = details.currentIndex;
    final named = episodesNamed(details.episodes);
    final lineGroups = _lineGroups(details);
    final activeLine = _activeLine(details, lineGroups);
    final drawerIndices =
        activeLine?.indices ??
        [for (var i = 0; i < details.episodes.length; i++) i];
    return Drawer(
      width: 320,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      zh(_novel ? '选章' : _comic ? '选话' : '选集'),
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: zh('关闭'),
                    onPressed: () =>
                        _scaffoldKey.currentState?.closeEndDrawer(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                controller: _episodeDrawerScroll,
                itemExtent: 52,
                itemCount: drawerIndices.length,
                itemBuilder: (context, offset) {
                  final index = drawerIndices[offset];
                  final episode = details.episodes[index];
                  final isCurrent = index == current;
                  return ListTile(
                    title: Text(
                      activeLine != null
                          ? zh(_episodeRestTitle(episode))
                          : named || _comic || _novel
                          ? zh(episode.title)
                          : '${episode.number}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: isCurrent
                            ? FontWeight.w700
                            : FontWeight.normal,
                      ),
                    ),
                    trailing: isCurrent
                        ? Icon(
                            Icons.check_rounded,
                            color: colors.primary,
                            size: 20,
                          )
                        : null,
                    selected: isCurrent,
                    selectedTileColor: glassCellColor(
                      context,
                      selected: true,
                    ),
                    onTap: () {
                      _scaffoldKey.currentState?.closeEndDrawer();
                      unawaited(_play(index));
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

  Widget _seasonRow(DramaDetails details, _Metrics m) => SeasonStrip(
    seasons: details.seasons,
    current: details.drama.id,
    store: widget.store,
    metaSize: m.meta,
    tagSize: m.tag,
    sectionSize: m.section,
    currentStatus: zh('正在浏览'),
    collapsed: AppScope.formFactorOf(context) == FormFactor.window,
    onSelected: (season) => unawaited(_selectSeason(season)),
  );

  Future<void> _selectSeason(DramaSeason season) async {
    final details = _details!;
    if (season.drama.id == details.drama.id) return;
    _handle?.dispose();
    _handle = null;
    await details.selectSeason(season);
  }

  /// 跨模組同名劇候選源：已安裝＋已啟用嘅短劇模組（store.sources
  /// 已經按 allowsSource 過濾：已安裝、已啟用、綠色模式合規），
  /// 有搜尋能力先問。包括目前模組，等快取一次過覆蓋全部模組；
  /// 目前模組由 SameTitleFinder 喺顯示嗰陣先濾走（excludeSourceId），
  /// 唔喺度排除，否則唔同模組入去嘅快取 key／結果唔一致。
  /// 來源一律由模組申報決定，唔寫死。
  List<SourceSite> get _sameTitleSources {
    return widget.store.sources
        .where((site) => site.shortDrama && site.onlineSearch)
        .toList();
  }

  bool _isShortDrama(DramaDetails details) =>
      SourceSite.byId(details.drama.source).shortDrama;

  /// ⇄ icon 嘅 tooltip：短劇頁開嘅係同名劇下拉選單，非短劇頁
  /// 申報咗 sameCodeVersions 嘅開同番號版本下拉選單。非短劇、
  /// 冇申報嘅模組 icon 根本唔顯示，唔會用到 tooltip。字串用
  /// 簡體原文，經 zh() 跟 app 繁簡設定轉換。
  String _swapTooltip(DramaDetails details) {
    if (_isShortDrama(details)) return zh('同名剧集');
    return zh('同番号版本');
  }

  /// ⇄ icon 係咪顯示：短劇頁只喺同名查詢完成、而且確實有其他
  /// 模組同名劇嗰陣先顯示（見 _showSwapIcon 下面短劇分支嘅
  /// 原有邏輯）。非短劇頁申報咗 sameCodeVersions 嘅一樣：
  /// 只喺版本查詢完成、而且確實有版本嗰陣先顯示；查詢未完成
  /// （_relatedVersions 仲係 null，或者 _relatedVersionsKey
  /// 唔係而家呢套劇）一律唔顯示，唔好未查完就閃現／消失；
  /// 查完冇結果就繼續隱藏。換劇嗰陣 _loadRelatedVersions 會
  /// 先將舊清單清走（key 唔同），唔會攞舊劇嘅結果頂住新劇
  /// 個 icon。非短劇、冇申報 sameCodeVersions 嘅模組唔顯示
  /// icon——原本「撳 ⇄ 開搜尋頁」嘅功能已刪走，唔保留。
  bool _showSwapIcon(DramaDetails details) {
    if (_isShortDrama(details)) {
      final drama = details.drama;
      final key = '${drama.source}\n${drama.title.trim()}';
      return _sameTitle != null &&
          _sameTitleKey == key &&
          _sameTitle!.matches.isNotEmpty;
    }
    if (SourceSite.byId(details.drama.source).sameCodeVersions) {
      final key = details.drama.id;
      return _relatedVersions != null &&
          _relatedVersionsKey == key &&
          _relatedVersions!.isNotEmpty;
    }
    return false;
  }

  void _updateSameTitleLive({
    SameTitleSnapshot? snapshot,
    bool? searching,
    bool? fillingCounts,
  }) {
    _sameTitleLive.value = _sameTitleLive.value.copyWith(
      snapshot: snapshot,
      searching: searching,
      fillingCounts: fillingCounts,
    );
  }

  /// 自動同名查詢：等首幀畫好＋詳情本身載入完成先開始，唔好喺
  /// didChangeDependencies 即刻跑、唔好同入頁搶網絡／CPU／Go 引擎。
  /// 詳情載入失敗都會將 loading 清走，唔會等死。換劇／換季嗰陣由
  /// _detailsChanged 再排一次；排緊嗰陣唔重複排。
  void _requestSameTitleLoad() {
    if (_sameTitleLoadPending) return;
    _sameTitleLoadPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future.delayed(const Duration(milliseconds: 300), () async {
        while (mounted && _details!.loading) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
        if (!mounted) return;
        _sameTitleLoadPending = false;
        unawaited(_loadSameTitle());
      });
    });
  }

  /// 自動同番號版本查詢：等首幀畫好＋詳情本身載入完成先開始，唔好喺
  /// didChangeDependencies 即刻跑、唔好同入頁搶網絡／CPU／Go 引擎。
  /// 同 _requestSameTitleLoad 一樣嘅延遲觸發寫法。換劇嗰陣由
  /// _detailsChanged 再排一次；排緊嗰陣唔重複排。
  void _requestRelatedVersionsLoad() {
    if (_relatedVersionsLoadPending) return;
    _relatedVersionsLoadPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future.delayed(const Duration(milliseconds: 300), () async {
        while (mounted && _details!.loading) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
        if (!mounted) return;
        _relatedVersionsLoadPending = false;
        unawaited(_loadRelatedVersions());
      });
    });
  }

  /// 查跨模組同名劇：快取新鮮（完整結果 30 分鐘 TTL，partial
  /// 結果短 TTL）直接用，過期自動重查；[force] 跳過快取
  /// （下拉刷新／刷新掣／展開時過期重查用）。
  /// 個別模組出錯／逾時由 SameTitleFinder 內部吞掉，記入
  /// pendingSourceIds，唔阻詳情頁。
  /// 呢度只查劇名：搜尋逐源串流、限流 5 個一齊出；集數唔喺度補，
  /// 等用戶開 ⇄ 下拉嗰陣先經 _ensureSameTitleCounts 懶補。
  Future<void> _loadSameTitle({bool force = false}) async {
    final details = _details;
    if (details == null) return;
    final drama = details.drama;
    final title = drama.title.trim();
    if (title.isEmpty ||
        !SourceSite.byId(drama.source).shortDrama ||
        !details.allowed) {
      return;
    }
    final key = '${drama.source}\n$title';
    if (!force &&
        key == _sameTitleKey &&
        _sameTitle != null &&
        !_sameTitle!.isStale) {
      return;
    }
    final sources = _sameTitleSources;
    if (sources.isEmpty) return;
    final repository = AppScope.of(context).repository;
    final generation = ++_sameTitleGeneration;
    if (mounted) {
      setState(() {
        if (key != _sameTitleKey) _sameTitle = null;
        // 新一輪搜尋開始：舊一輪嘅懶補作廢，集數等新結果返到、
        // 用戶開下拉嗰陣再補。
        _sameTitleFilling = false;
        _sameTitleFillRerun = false;
      });
      _updateSameTitleLive(searching: true, fillingCounts: false);
    }
    try {
      final snapshot = await SameTitleFinder().find(
        title: title,
        sources: sources,
        search: (sourceId, query, page) =>
            repository.catalog(sourceId, query: query, page: page),
        // 目前模組唔列自己，但查詢同快取覆蓋全部模組，等唔同模組
        // 入去見到同一批其餘結果。
        excludeSourceId: drama.source,
        onProgress: (progress) {
          if (!mounted || generation != _sameTitleGeneration) return;
          _applySameTitleProgress(key, progress);
        },
        force: force,
      );
      if (!mounted || generation != _sameTitleGeneration) return;
      setState(() {
        _sameTitleKey = key;
        _sameTitle = snapshot;
      });
      _updateSameTitleLive(snapshot: snapshot, searching: false);
    } catch (_) {
      if (!mounted || generation != _sameTitleGeneration) return;
      _updateSameTitleLive(searching: false);
    }
  }

  /// 將一輪同名查詢嘅進度寫入頁面狀態＋live notifier（下拉即時
  /// 更新）；下拉開緊又有未補集數嘅新命中結果，就補埋佢哋。
  void _applySameTitleProgress(String key, SameTitleSnapshot progress) {
    setState(() {
      _sameTitleKey = key;
      _sameTitle = progress;
    });
    _updateSameTitleLive(snapshot: progress);
    if (!_sameTitleMenuOpen) return;
    if (_sameTitleFilling) {
      // 補緊嗰陣有新結果到：跑完再補一輪。
      if (progress.matches.any((match) => !match.hasEpisodeCount)) {
        _sameTitleFillRerun = true;
      }
      return;
    }
    _ensureSameTitleCounts();
  }

  /// 懶補集數：用戶開咗 ⇄ 下拉先補，唔好入頁嗰陣為全部命中結果
  /// 一齊開詳情頁。補緊嗰陣又有新命中結果到，就記低，跑完再補一輪。
  void _ensureSameTitleCounts() {
    final snapshot = _sameTitle;
    if (_sameTitleFilling) {
      _sameTitleFillRerun = true;
      return;
    }
    if (snapshot == null ||
        snapshot.matches.every((match) => match.hasEpisodeCount)) {
      return;
    }
    _sameTitleFilling = true;
    _updateSameTitleLive(fillingCounts: true);
    final generation = _sameTitleGeneration;
    final title = _details?.drama.title.trim() ?? '';
    final sources = _sameTitleSources;
    final excludeSourceId = _details?.drama.source;
    final repository = AppScope.of(context).repository;
    unawaited(
      SameTitleFinder()
          .fillCounts(
            title: title,
            sources: sources,
            detail: (drama) => repository.detail(drama),
            excludeSourceId: excludeSourceId,
            onProgress: (progress) {
              if (!mounted || generation != _sameTitleGeneration) return;
              _applySameTitleProgress(_sameTitleKey, progress);
            },
          )
          .then((_) {
            if (!mounted || generation != _sameTitleGeneration) return;
            setState(() => _sameTitleFilling = false);
            _updateSameTitleLive(fillingCounts: false);
            if (_sameTitleFillRerun) {
              _sameTitleFillRerun = false;
              _ensureSameTitleCounts();
            }
          }),
    );
  }

  /// 同番號版本快取係咪過期：未查過／超過 30 分鐘 TTL 就要重查。
  bool get _relatedVersionsStale =>
      _relatedVersionsFetchedAt == null ||
      DateTime.now().difference(_relatedVersionsFetchedAt!) >=
          sameTitleCacheTtl;

  /// 查同一模組嘅同番號版本：只限非短劇、申報咗
  /// sameCodeVersions 嘅模組。快取新鮮（30 分鐘 TTL）直接用，
  /// 過期自動重查；[force] 跳過快取（下拉刷新／刷新掣／選單
  /// 刷新項用）。模組未導出 relatedVersions 或者出錯，回空
  /// 清單，icon 隱藏，唔阻詳情頁。generation guard 跟
  /// _loadSameTitle 同一個模式，換劇後舊查詢嘅結果唔會寫入。
  Future<void> _loadRelatedVersions({bool force = false}) async {
    final details = _details;
    if (details == null) return;
    final drama = details.drama;
    if (drama.title.trim().isEmpty ||
        SourceSite.byId(drama.source).shortDrama ||
        !SourceSite.byId(drama.source).sameCodeVersions ||
        !details.allowed) {
      return;
    }
    final key = drama.id;
    if (!force &&
        key == _relatedVersionsKey &&
        _relatedVersions != null &&
        !_relatedVersionsStale) {
      return;
    }
    final repository = AppScope.of(context).repository;
    final generation = ++_relatedVersionsGeneration;
    if (mounted) {
      setState(() {
        if (key != _relatedVersionsKey) _relatedVersions = null;
      });
    }
    try {
      final versions = await repository.relatedVersions(drama);
      if (!mounted || generation != _relatedVersionsGeneration) return;
      setState(() {
        _relatedVersionsKey = key;
        _relatedVersions = versions;
        _relatedVersionsFetchedAt = DateTime.now();
      });
    } catch (_) {
      if (!mounted || generation != _relatedVersionsGeneration) return;
      setState(() {
        // 查失敗當冇版本（icon 隱藏），唔記 fetchedAt，等下次
        // 觸發（換劇／刷新）再試，唔會鎖死 30 分鐘。
        _relatedVersionsKey = key;
        _relatedVersions = const [];
      });
    }
  }

  /// 經 ⇄ 下拉開同名劇：用 replace 唔係 push，堆疊永遠得一個詳情頁，
  /// 由任何一版撳返回都直接返去目錄／分頁，唔會逐頁行返之前睇過嘅劇。
  void _openSameTitle(SameTitleMatch match) {
    if (openDramaSearchIfMarked(context, widget.store, match.drama) != null) {
      return;
    }
    replacePage<void>(
      context,
      (_) => DetailPage(store: widget.store, drama: match.drama),
    );
  }

  /// 經 ⇄ 下拉開同番號版本：用 replace 唔係 push，堆疊永遠得一個詳情頁，
  /// 由任何一版撳返回都直接返去目錄／分頁，唔會逐頁行返之前睇過嘅版本。
  void _openRelatedVersion(Drama version) {
    if (openDramaSearchIfMarked(context, widget.store, version) != null) {
      return;
    }
    replacePage<void>(
      context,
      (_) => DetailPage(store: widget.store, drama: version),
    );
  }

  /// ⇄ 下拉選單嘅錨點：掣嘅位置，計唔到就退回工具欄下方。
  RelativeRect _swapMenuPosition(BuildContext buttonContext) {
    final button = buttonContext.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    return button == null || overlay == null
        ? const RelativeRect.fromLTRB(0, kToolbarHeight, 0, 0)
        : RelativeRect.fromRect(
            Rect.fromPoints(
              button.localToGlobal(Offset.zero, ancestor: overlay),
              button.localToGlobal(
                button.size.bottomRight(Offset.zero),
                ancestor: overlay,
              ),
            ),
            Offset.zero & overlay.size,
          );
  }

  /// 非短劇、申報咗 sameCodeVersions 嘅詳情頁 ⇄ 下拉選單：
  /// 列出同一模組同一番號嘅唔同版本，每項只顯示版本標籤
  /// （見 [relatedVersionLabel]），撳任何一項跳去嗰個版本嘅
  /// 詳情頁；最底可強制重查版本清單。冇版本嗰陣 icon 根本唔顯示，
  /// 唔會彈空選單；呢度版本為空只係防禦，直接唔做嘢。選單開住
  /// 嗰陣快取過期會背景重查，舊清單繼續顯示住先。
  Future<void> _showRelatedVersionsMenu(
    BuildContext buttonContext,
    DramaDetails details,
  ) async {
    final versions = _relatedVersions ?? const <Drama>[];
    if (versions.isEmpty) {
      return;
    }
    if (_relatedVersionsStale) {
      unawaited(_loadRelatedVersions(force: true));
    }
    final selected = await showMenu<Object>(
      context: context,
      position: _swapMenuPosition(buttonContext),
      items: [
        for (final version in versions)
          PopupMenuItem<Object>(
            value: version,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Row(
                spacing: 10,
                children: [
                  Expanded(
                    child: Text(
                      zh(relatedVersionLabel(version)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded, size: 20),
                ],
              ),
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<Object>(
          value: _SwapMenuAction.refresh,
          child: Row(
            spacing: 10,
            children: [
              const Icon(Icons.refresh_rounded, size: 20),
              Text(zh('刷新版本列表')),
            ],
          ),
        ),
      ],
    );
    if (!mounted || selected == null) return;
    if (selected == _SwapMenuAction.refresh) {
      unawaited(_loadRelatedVersions(force: true));
    } else if (selected is Drama) {
      _openRelatedVersion(selected);
    }
  }

  /// 撳 ⇄：短劇頁彈同名劇下拉（見 _showSameTitleMenu，live 更新）；
  /// 非短劇、申報咗 sameCodeVersions 嘅詳情頁彈同番號版本
  /// 下拉選單（見 _showRelatedVersionsMenu）；非短劇、冇申報
  /// 嘅模組 icon 唔顯示，唔會入到呢度，防禦性直接返回——
  /// 原本「撳 ⇄ 開搜尋頁」嘅功能已刪走，唔保留。
  Future<void> _onSwapPressed(
    BuildContext buttonContext,
    DramaDetails details,
  ) async {
    if (!_isShortDrama(details)) {
      if (SourceSite.byId(details.drama.source).sameCodeVersions) {
        await _showRelatedVersionsMenu(buttonContext, details);
      }
      return;
    }
    await _showSameTitleMenu(buttonContext);
  }

  /// 短劇 ⇄ 下拉：自訂 PopupRoute，唔用 showMenu——showMenu 開嗰刻
  /// snapshot 定格，之後嘅串流進度傳唔入已開嘅選單。下拉內容經
  /// _sameTitleLive 即時更新：每查完一個源就加一行、集數補到逐行
  /// 更新、未查完顯示「搜尋中…」。每行 key 死源 id，行位固定，
  /// 唔閃爍。撳行跳去嗰模組詳情頁（replace，唔疊加）；最底強制
  /// 刷新（撳完選單唔關，繼續 live 更新）。
  /// 選單開住嗰陣快照過期會背景重查，舊數字繼續顯示住先。
  Future<void> _showSameTitleMenu(BuildContext buttonContext) async {
    final snapshot = _sameTitle;
    final matches = snapshot?.matches ?? const <SameTitleMatch>[];
    if (matches.isEmpty && !_sameTitleLive.value.searching) {
      return;
    }
    if (snapshot != null && snapshot.isStale) {
      unawaited(_loadSameTitle(force: true));
    }
    _sameTitleMenuOpen = true;
    _ensureSameTitleCounts();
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
    await Navigator.of(context).push<void>(
      _SameTitlePopupRoute(
        anchor: anchor,
        live: _sameTitleLive,
        builder: (context, state) =>
            _sameTitleMenuContent(context, state),
      ),
    );
    _sameTitleMenuOpen = false;
  }

  /// ⇄ 下拉內容：每行一源（模組名＋最新集數＋新鮮度），key 死源 id，
  /// 串流加行嗰陣舊行唔郁；未查完嗰陣底下顯示「搜尋中…」，查完先停。
  Widget _sameTitleMenuContent(
    BuildContext context,
    _SameTitleLiveState state,
  ) {
    final snapshot = state.snapshot;
    final matches = snapshot?.matches ?? const <SameTitleMatch>[];
    final maxHeight =
        (MediaQuery.sizeOf(context).height * 0.6).clamp(200.0, 480.0).toDouble();
    return Material(
      elevation: 8,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  for (final match in matches)
                    _sameTitleMenuRow(
                      match,
                      snapshot!,
                      state.fillingCounts,
                    ),
                  if (matches.isEmpty && !state.searching)
                    ListTile(title: Text(zh('未找到同名剧集'))),
                  if (state.searching)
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
                          Text(zh('搜尋中…')),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.refresh_rounded, size: 20),
              title: Text(zh('刷新最新集数')),
              onTap: () => unawaited(_loadSameTitle(force: true)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sameTitleMenuRow(
    SameTitleMatch match,
    SameTitleSnapshot snapshot,
    bool filling,
  ) {
    return ListTile(
      key: ValueKey(match.source.id),
      title: Text(
        zhContent(match.source.displayName),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      subtitle: Text(
        _sameTitleMenuSubtitle(match, snapshot, filling),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: const Icon(Icons.chevron_right_rounded, size: 20),
      onTap: () {
        Navigator.of(context).pop();
        _openSameTitle(match);
      },
    );
  }

  /// 下拉選單入面每項同名劇嘅副行：最新集數＋新鮮度。集數只信詳情頁
  /// 數出嚟嘅數；背景補緊嗰陣未有集數顯示「正在查询集数…」，唔係「集数未知」。
  String _sameTitleMenuSubtitle(
    SameTitleMatch match,
    SameTitleSnapshot snapshot,
    bool filling,
  ) {
    final episodes = match.knownEpisodes != null
        ? zh('共 ${match.knownEpisodes} 集')
        : filling
        ? zh('正在查询集数…')
        : zh('集数未知');
    final freshness = zh(sameTitleAgeText(snapshot.fetchedAt));
    return '$episodes · $freshness';
  }

  Widget _groupChip(DramaDetails details, _Metrics m, int group) => _GroupChip(
    key: _groupKey(group),
    label: details.groupLabel(group),
    selected: group == details.group,
    metrics: m,
    onPressed: () => details.selectGroup(group),
  );

  PageController _groupPagerFor(DramaDetails details) {
    final drama = details.drama.id;
    final pager = _groupPager;
    if (pager != null && drama == _groupPagerDrama) return pager;
    if (pager != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => pager.dispose());
    }
    _groupPagerDrama = drama;
    _groupTarget = null;
    _groupDragging = false;
    return _groupPager = PageController(initialPage: details.group);
  }

  Widget _swipeGroups(DramaDetails details, _Metrics m, {double gutter = 0}) {
    final lineGroups = _lineGroups(details);
    if (lineGroups.isNotEmpty) {
      return _lineRows(
        details,
        m,
        _activeLine(details, lineGroups)!,
        gutter: gutter,
      );
    }
    final pager = _groupPagerFor(details);
    final group = details.group;
    WidgetsBinding.instance.addPostFrameCallback((_) => _followGroup(group));
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = _columnsFor(
          details,
          m,
          constraints.maxWidth - gutter * 2,
        );
        final extent = _arcaneExtent(m, constraints.maxWidth - gutter * 2);
        double heightOf(int group) {
          final rows = (details.episodesIn(group).length / columns).ceil();
          return rows * extent + math.max(0, rows - 1) * m.cellGap;
        }

        return NotificationListener<ScrollNotification>(
          onNotification: (notification) =>
              _groupScrolled(notification, details),
          child: AnimatedBuilder(
            animation: pager,
            builder: (context, child) {
              final page =
                  pager.hasClients &&
                      pager.positions.length == 1 &&
                      pager.position.hasContentDimensions
                  ? pager.page ?? group.toDouble()
                  : group.toDouble();
              final last = details.groupCount - 1;
              final low = page.floor().clamp(0, last);
              final high = (low + 1).clamp(0, last);
              return SizedBox(
                height: lerpDouble(heightOf(low), heightOf(high), page - low),
                child: child,
              );
            },
            child: PageView.builder(
              key: ValueKey(details.drama.id),
              controller: pager,
              itemCount: details.groupCount,
              itemBuilder: (context, group) => OverflowBox(
                alignment: Alignment.topCenter,
                maxHeight: double.infinity,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: gutter),
                  child: _groupRows(details, m, group, columns, extent),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  bool _groupScrolled(ScrollNotification notification, DramaDetails details) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _groupDragging = true;
      _groupTarget = null;
    } else if (notification is ScrollEndNotification && _groupDragging) {
      _groupDragging = false;
      final page = _groupPager?.page?.round();
      if (page != null && page != details.group) _swipeTo(details, page);
    }
    return false;
  }

  void _followGroup(int group) {
    final pager = _groupPager;
    if (!mounted || pager == null || !pager.hasClients || _groupDragging) {
      return;
    }
    final page = pager.page;
    if (page == null || _groupTarget == group) return;
    if ((page - group).abs() < .01) return;
    final from = page.round();
    if ((group - from).abs() > 1) {
      pager.jumpToPage(group > from ? group - 1 : group + 1);
    }
    _groupTarget = group;
    unawaited(
      pager
          .animateToPage(
            group,
            duration: Motion.of(context, Motion.long),
            curve: Motion.standard,
          )
          .whenComplete(() {
            if (_groupTarget == group) _groupTarget = null;
          }),
    );
  }

  void _renewKeys(String drama) {
    if (drama == _keyedDrama) return;
    _keyedDrama = drama;
    _currentEpisode = GlobalKey();
    _groupKeys.clear();
  }

  GlobalKey _groupKey(int group) {
    while (_groupKeys.length <= group) {
      _groupKeys.add(GlobalKey());
    }
    return _groupKeys[group];
  }

  void _swipeTo(DramaDetails details, int group) {
    details.selectGroup(group);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chip = _groupKey(group).currentContext;
      if (chip == null || !chip.mounted) return;
      final position = Scrollable.maybeOf(
        chip,
        axis: Axis.horizontal,
      )?.position;
      final box = chip.findRenderObject();
      if (position == null || box == null) return;
      unawaited(
        position.ensureVisible(
          box,
          alignment: .5,
          duration: Motion.of(chip, Motion.medium),
          curve: Motion.standard,
        ),
      );
    });
  }

  int _columnsFor(DramaDetails details, _Metrics m, double width) =>
      _arcanePhone
      ? 2
      : !_comic && episodesNamed(details.episodes)
      ? 1
      : m.columnsFor(width);

  /// Arcane 剧集卡高：两列宽卡（截图比例约 1.6:1）；其余版式
  /// 沿用原格高。
  double _arcaneExtent(_Metrics m, double width) => _arcanePhone
      ? ((width - m.cellGap) / 2 * 0.62).clamp(84.0, 150.0)
      : _cellExtent(m);

  double _cellExtent(_Metrics m) =>
      math.max(m.cell, MediaQuery.textScalerOf(context).scale(m.cellText) + 28);

  Widget _grid(DramaDetails details, _Metrics m) {
    final lineGroups = _lineGroups(details);
    if (lineGroups.isNotEmpty) {
      return _lineRows(details, m, _activeLine(details, lineGroups)!);
    }
    final extent = _cellExtent(m);
    return LayoutBuilder(
      builder: (context, constraints) {
        final fade = Motion.of(context, Motion.medium);
        return TweenAnimationBuilder<double>(
          tween: Tween(begin: fade == Duration.zero ? 1 : 0, end: 1),
          duration: fade,
          curve: Motion.standard,
          builder: (context, value, child) =>
              Opacity(opacity: value, child: child),
          child: _groupRows(
            details,
            m,
            details.group,
            _columnsFor(details, m, constraints.maxWidth),
            extent,
          ),
        );
      },
    );
  }

  Widget _groupRows(
    DramaDetails details,
    _Metrics m,
    int group,
    int columns,
    double extent,
  ) {
    final current = details.currentIndex;
    final start = group * episodeGroupSize;
    final episodes = details.episodesIn(group);
    final named = !_comic && episodesNamed(details.episodes);
    Widget cell(int offset) {
      final index = start + offset;
      final episode = episodes[offset];
      return _EpisodeCell(
        key: index == current
            ? _currentEpisode
            : ValueKey('episode-${episode.number}'),
        episode: episode,
        named: named,
        // 小說同漫畫一樣，格仔語意標籤用章節原名（episode.title）。
        comic: _comic || _novel,
        arcane: _arcanePhone,
        metrics: m,
        current: index == current,
        watched: current != null && index < current,
        onPressed: () => _play(index),
      );
    }

    return Column(
      spacing: m.cellGap,
      children: [
        for (var row = 0; row < episodes.length; row += columns)
          SizedBox(
            height: extent,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: m.cellGap,
              children: [
                for (var offset = row; offset < row + columns; offset++)
                  Expanded(
                    child: offset < episodes.length
                        ? cell(offset)
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}


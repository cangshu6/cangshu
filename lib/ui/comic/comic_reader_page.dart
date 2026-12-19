import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../local_store.dart';
import '../../models.dart';
import '../../zh_script.dart';
import '../player/player_glass_controls.dart';
import '../widgets/glass.dart';
import '../app_scope.dart';

class ComicReaderPage extends StatefulWidget {
  const ComicReaderPage({
    super.key,
    required this.store,
    required this.drama,
    required this.episodes,
    required this.initialIndex,
    this.resume = false,
  });
  final LocalStore store;
  final Drama drama;
  final List<Episode> episodes;
  final int initialIndex;
  final bool resume;

  @override
  State<ComicReaderPage> createState() => _ComicReaderPageState();
}

class _ComicReaderPageState extends State<ComicReaderPage> {
  // initialIndex 可能越界（集數縮水／空清單）：夾返入範圍，
  // 空清單用 0，_loadChapter 會出錯誤狀態，唔好喺 build 爆。
  late int _chapterIndex = widget.episodes.isEmpty
      ? 0
      : widget.initialIndex.clamp(0, widget.episodes.length - 1);
  List<ComicPage> _pages = const [];
  final _paths = <int, String>{};
  final _errors = <int, String>{};
  // 載入中頁碼 -> 所屬 generation：換章後舊載入完成唔可以
  // 刪走新章同頁碼嘅載入標記（會重複載入）。
  final _loadingPages = <int, int>{};
  final _pageKeys = <int, GlobalKey>{};
  final _zoomedPages = <int>{};
  String? _error;
  bool _loading = true;

  /// 閱讀模式：'scroll' 條漫 / 'single' 單頁 / 'dual' 雙頁，持久化
  /// 喺設定（comicReadMode），所有漫畫模組共用。
  late String _mode = widget.store.comicReadMode;
  bool get _paged => _mode != 'scroll';
  bool get _dual => _mode == 'dual';
  bool _fullscreen = false;

  /// 顯示比例：0 = 適應寬度，否則固定比例（持久化喺 comicZoomRatio）。
  late double _zoomRatio = widget.store.comicZoomRatio;
  DateTime? _lastWheelTurn;
  int _currentPage = 0;
  int _generation = 0;

  /// 呢一章已經因為頁圖 404 自動重攞過一次連結：at-home 連結過期
  /// 嗰陣先至用，一章只做一次，唔好喺同一批死連結上面無限循環。
  /// 換章／手動重試嗰陣由 _loadChapter 重置。
  bool _urlRefreshDone = false;
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _drawerScrollController = ScrollController();
  final _scrollController = ScrollController();
  PageController? _pageController;
  Timer? _saveTimer;

  int get _spreadCount => (_pages.length + 1) ~/ 2;

  Episode get _episode => widget.episodes[_chapterIndex];
  bool get _hasPrevious => _chapterIndex > 0;
  bool get _hasNext => _chapterIndex + 1 < widget.episodes.length;

  bool _started = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _loadChapter(resume: widget.resume);
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    if (_fullscreen) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge),
      );
    }
    _saveProgress();
    _drawerScrollController.dispose();
    _scrollController.dispose();
    _pageController?.dispose();
    super.dispose();
  }

  Future<void> _loadChapter({bool resume = false, int? keepPage}) async {
    final generation = ++_generation;
    if (widget.episodes.isEmpty) {
      setState(() {
        _loading = false;
        _error = zh('暂时没有可阅读的章节');
        _pages = const [];
      });
      return;
    }
    // keepPage == null 先係正常載入（開章／換章／手動重試）：重置
    // 404 自動刷新標記；keepPage 嗰次本身就係自動刷新，唔重置。
    if (keepPage == null) _urlRefreshDone = false;
    setState(() {
      _loading = true;
      _error = null;
      _pages = const [];
      _paths.clear();
      _errors.clear();
      _loadingPages.clear();
      _pageKeys.clear();
      _zoomedPages.clear();
      _currentPage = 0;
    });
    try {
      final repository = AppScope.of(context).repository;
      // 同小說閱讀器：直入章節之前確保橋接已恢復登記。
      await repository.ensureVerified(widget.drama.source);
      final pages = await repository.comicPages(widget.drama, _episode);
      if (!mounted || generation != _generation) return;
      if (pages.isEmpty) {
        // 空話：出錯誤狀態俾用戶重試／換話。唔可以照行下面
        // clamp(0, -1)（會拋 ArgumentError）或者淨係出空白頁。
        setState(() {
          _loading = false;
          _pages = const [];
          _error = zh('这一话暂时没有图片');
        });
        return;
      }
      var startPage = 0;
      if (keepPage != null) {
        // 404 自動刷新：保留用戶而家睇緊嗰頁，唔好跳返第一頁。
        startPage = keepPage.clamp(0, pages.length - 1);
      } else if (resume) {
        final watch = widget.store.watched(widget.drama.id);
        if (watch != null && watch.episode == _episode.number) {
          startPage = watch.position.round().clamp(0, pages.length - 1);
        }
      }
      setState(() {
        _pages = pages;
        _loading = false;
        _currentPage = startPage;
      });
      _pageController?.dispose();
      _pageController = PageController(
        initialPage: _dual ? startPage ~/ 2 : startPage,
      );
      _ensurePage(startPage);
      _prefetch(startPage);
      _saveProgress();
      if (!_paged && startPage > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scrollToPage(startPage, animate: false);
        });
      }
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  void _switchChapter(int index) {
    if (index < 0 || index >= widget.episodes.length) return;
    _saveProgress();
    setState(() => _chapterIndex = index);
    _loadChapter();
  }

  Future<void> _ensurePage(int index) async {
    if (index < 0 || index >= _pages.length) return;
    if (_paths.containsKey(index) || _loadingPages.containsKey(index)) return;
    final generation = _generation;
    _loadingPages[index] = generation;
    try {
      final path = await AppScope.of(
        context,
      ).repository.comicPageImage(widget.drama, _pages[index]);
      if (!mounted || generation != _generation) return;
      setState(() {
        _paths[index] = path;
        _errors.remove(index);
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      final message = error.toString();
      if (!_urlRefreshDone && message.contains('HTTP 404')) {
        // at-home 連結約 15 分鐘過期：舊 URL 已經死咗，重試同一
        // 條 URL（_retryPage）無用；成章重攞新一批連結再試，
        // 保留頁碼。只自動做一次，再 404 就顯示單頁錯誤，等
        // 用戶手動重試。
        _urlRefreshDone = true;
        unawaited(_loadChapter(keepPage: _currentPage));
        return;
      }
      setState(() => _errors[index] = message);
    } finally {
      if (_loadingPages[index] == generation) _loadingPages.remove(index);
    }
  }

  void _prefetch(int from) {
    for (var i = from + 1; i <= from + 6 && i < _pages.length; i++) {
      unawaited(_ensurePage(i));
    }
  }

  void _retryPage(int index) {
    setState(() => _errors.remove(index));
    unawaited(_ensurePage(index));
  }

  void _setCurrentPage(int page) {
    if (page == _currentPage || page < 0 || page >= _pages.length) return;
    setState(() => _currentPage = page);
    _ensurePage(page);
    _prefetch(page);
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), _saveProgress);
  }

  void _saveProgress() {
    if (_pages.isEmpty) return;
    unawaited(
      widget.store.saveWatch(
        WatchEntry(
          drama: widget.drama,
          episode: _episode.number,
          position: _currentPage.toDouble(),
          duration: _pages.length.toDouble(),
          updatedAt: DateTime.now(),
        ),
        quiet: true,
      ),
    );
  }

  void _onScroll() {
    if (_paged || _pages.isEmpty) return;
    final viewportTop = MediaQuery.paddingOf(context).top + kToolbarHeight;
    var current = _currentPage;
    for (var i = 0; i < _pages.length; i++) {
      final keyContext = _pageKeys[i]?.currentContext;
      if (keyContext == null) continue;
      final box = keyContext.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      if (top <= viewportTop + 120) {
        current = i;
      } else {
        break;
      }
    }
    if (current != _currentPage) _setCurrentPage(current);
  }

  void _scrollToPage(int page, {bool animate = true}) {
    final keyContext = _pageKeys[page]?.currentContext;
    if (keyContext == null) return;
    Scrollable.ensureVisible(
      keyContext,
      alignment: 0,
      duration: animate ? const Duration(milliseconds: 300) : Duration.zero,
    );
  }

  void _onPageZoomChanged(int index, bool zoomed) {
    if (!mounted) return;
    final changed = zoomed
        ? _zoomedPages.add(index)
        : _zoomedPages.remove(index);
    if (changed) setState(() {});
  }

  void _setMode(String mode) {
    if (mode == _mode) return;
    _zoomedPages.clear();
    setState(() => _mode = mode);
    unawaited(widget.store.setComicReadMode(mode));
    if (_paged) {
      _pageController?.dispose();
      _pageController = PageController(
        initialPage: _dual ? _currentPage ~/ 2 : _currentPage,
      );
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollToPage(_currentPage, animate: false);
      });
    }
  }

  void _toggleFullscreen() {
    setState(() => _fullscreen = !_fullscreen);
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        _fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ),
    );
  }

  void _setZoomRatio(double ratio) {
    if (ratio == _zoomRatio) return;
    setState(() => _zoomRatio = ratio);
    unawaited(widget.store.setComicZoomRatio(ratio));
  }

  /// 普通滾輪（冇撳 Ctrl）：分頁模式翻頁，條漫模式捲動列表。
  /// 縮放只經 pinch / Ctrl+滾輪 / 雙擊，喺 [_ZoomablePage] 處理。
  void _handleWheel(Offset delta) {
    final d = delta.dy != 0 ? delta.dy : delta.dx;
    if (d == 0) return;
    if (_paged) {
      final now = DateTime.now();
      if (_lastWheelTurn != null &&
          now.difference(_lastWheelTurn!) <
              const Duration(milliseconds: 350)) {
        return;
      }
      _lastWheelTurn = now;
      _stepPage(d > 0 ? 1 : -1);
    } else {
      if (!_scrollController.hasClients) return;
      final position = _scrollController.position;
      _scrollController.jumpTo(
        (position.pixels + d).clamp(0.0, position.maxScrollExtent),
      );
    }
  }

  void _seekToPage(int target) {
    if (_pages.isEmpty) return;
    final page = target.clamp(0, _pages.length - 1);
    if (_paged) {
      final controller = _pageController;
      if (controller != null && controller.hasClients) {
        controller.jumpToPage(_dual ? page ~/ 2 : page);
      }
      _setCurrentPage(page);
      return;
    }
    _setCurrentPage(page);
    if (_scrollController.hasClients && _pages.length > 1) {
      final ratio = page / (_pages.length - 1);
      final max = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo((max * ratio).clamp(0.0, max));
    }
  }

  void _stepPage(int delta) {
    if (_paged) {
      final controller = _pageController;
      if (controller == null || !controller.hasClients) return;
      unawaited(
        delta > 0
            ? controller.nextPage(
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeOut,
              )
            : controller.previousPage(
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeOut,
              ),
      );
    } else {
      // 條漫模式：按約九成 viewport 高度平滑捲動。唔好用
      // _scrollToPage 跳去下一張圖頂部——長圖未 build 時
      // GlobalKey context 係 null，撳落去會冇反應。
      if (!_scrollController.hasClients) return;
      final position = _scrollController.position;
      final step = position.viewportDimension * 0.9;
      final target = (position.pixels + (delta > 0 ? step : -step)).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (target == position.pixels) return;
      unawaited(
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        ),
      );
    }
  }

  /// 闊屏（>= 720）用右側滑出面板選話，窄屏保留底部彈出列表。
  void _showChapterList() {
    if (MediaQuery.sizeOf(context).width >= 720) {
      _scaffoldKey.currentState?.openEndDrawer();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_drawerScrollController.hasClients) return;
        final position = _drawerScrollController.position;
        _drawerScrollController.jumpTo(
          (_chapterIndex * 52.0 - 104).clamp(0.0, position.maxScrollExtent),
        );
      });
      return;
    }
    unawaited(_showChapterSheet());
  }

  Future<void> _showChapterSheet() async {
    final picked = await showModalBottomSheet<int>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: widget.episodes.length,
          itemBuilder: (context, index) => ListTile(
            title: Text(
              zhContent(widget.episodes[index].title),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            selected: index == _chapterIndex,
            onTap: () => Navigator.pop(sheetContext, index),
          ),
        ),
      ),
    );
    if (picked != null && picked != _chapterIndex) _switchChapter(picked);
  }

  Widget _chapterDrawer() {
    final primary = Theme.of(context).colorScheme.primary;
    return Drawer(
      width: 320,
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: GlassSurface(
        borderRadius: const BorderRadius.horizontal(left: Radius.circular(24)),
        blurSigma: 24,
        child: Material(
          type: MaterialType.transparency,
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 10, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              zh('目录'),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              zh('共 ${widget.episodes.length} 话'),
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.62),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: zh('关闭'),
                        onPressed: () =>
                            _scaffoldKey.currentState?.closeEndDrawer(),
                        color: Colors.white70,
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    controller: _drawerScrollController,
                    padding: const EdgeInsets.fromLTRB(12, 2, 12, 16),
                    itemExtent: 48,
                    itemCount: widget.episodes.length,
                    itemBuilder: (context, index) {
                      final current = index == _chapterIndex;
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: current
                                ? primary.withValues(alpha: 0.28)
                                : Colors.white.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: current
                                  ? primary.withValues(alpha: 0.65)
                                  : Colors.white.withValues(alpha: 0.10),
                              width: 0.8,
                            ),
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () {
                              _scaffoldKey.currentState?.closeEndDrawer();
                              if (index != _chapterIndex) _switchChapter(index);
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      zhContent(widget.episodes[index].title),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: current
                                            ? Colors.white
                                            : Colors.white70,
                                        fontSize: 13.5,
                                        fontWeight: current
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  if (current)
                                    Icon(
                                      Icons.check_rounded,
                                      color: primary,
                                      size: 18,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _pageContent(int index, {required bool scrollable}) {
    final path = _paths[index];
    if (path == null) {
      final placeholder = _errors.containsKey(index)
          ? _pageError(index)
          : _pageLoading(index);
      return scrollable
          ? Center(child: SingleChildScrollView(child: placeholder))
          : placeholder;
    }
    return _ZoomablePage(
      scrollable: scrollable,
      zoomRatio: _zoomRatio,
      onZoomChanged: (zoomed) => _onPageZoomChanged(index, zoomed),
      onWheel: _handleWheel,
      child: Image.file(
        File(path),
        fit: BoxFit.fitWidth,
        errorBuilder: (context, error, stack) => _pageError(index, error),
      ),
    );
  }

  Widget _pageLoading(int index) {
    _ensurePage(index);
    return const SizedBox(
      height: 480,
      child: Center(child: CircularProgressIndicator(color: Colors.white70)),
    );
  }

  Widget _pageError(int index, [Object? detail]) {
    final message = _errors[index] ?? detail?.toString();
    return SizedBox(
      height: 320,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.broken_image_rounded,
              size: 40,
              color: Colors.white70,
            ),
            const SizedBox(height: 12),
            Text(
              zh('这一页加载失败'),
              style: const TextStyle(color: Colors.white70),
            ),
            if (message != null && message.isNotEmpty) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  message,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ),
            ],
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: () => _retryPage(index),
              child: Text(zh('重试')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _scrollBody() {
    return ListView.builder(
      controller: _scrollController,
      physics: _zoomedPages.isEmpty
          ? null
          : const NeverScrollableScrollPhysics(),
      itemCount: _pages.length + 1,
      itemBuilder: (context, index) {
        if (index == _pages.length) return _chapterFooter();
        _pageKeys[index] ??= GlobalKey();
        return KeyedSubtree(
          key: _pageKeys[index],
          child: _pageContent(index, scrollable: false),
        );
      },
    );
  }

  Widget _pagedBody() {
    return PageView.builder(
      controller: _pageController,
      physics: _zoomedPages.isEmpty
          ? const PageScrollPhysics()
          : const NeverScrollableScrollPhysics(),
      itemCount: _dual ? _spreadCount : _pages.length,
      onPageChanged: (index) =>
          _setCurrentPage(_dual ? index * 2 : index),
      itemBuilder: (context, index) {
        if (!_dual) return _pageContent(index, scrollable: true);
        final left = index * 2;
        final right = left + 1;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: _pageContent(left, scrollable: true)),
            if (right < _pages.length)
              Expanded(child: _pageContent(right, scrollable: true))
            else
              const Expanded(child: SizedBox.shrink()),
          ],
        );
      },
    );
  }

  Widget _chapterFooter() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 132),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Row(
            spacing: 12,
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _hasPrevious
                      ? () => _switchChapter(_chapterIndex - 1)
                      : null,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: Colors.white.withValues(alpha: 0.08),
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.24),
                    ),
                    minimumSize: const Size(0, 44),
                  ),
                  icon: const Icon(Icons.skip_previous_rounded, size: 18),
                  label: Text(zh('上一话')),
                ),
              ),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _hasNext
                      ? () => _switchChapter(_chapterIndex + 1)
                      : null,
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                  icon: const Icon(Icons.skip_next_rounded, size: 18),
                  label: Text(zh('下一话')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _hudCircleButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) => PlayerGlassPill(
    height: 38,
    padding: EdgeInsets.zero,
    child: Material(
      type: MaterialType.transparency,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        padding: EdgeInsets.zero,
        icon: Icon(icon, size: 20),
        style: IconButton.styleFrom(
          fixedSize: const Size.square(38),
          minimumSize: const Size.square(38),
          foregroundColor: onPressed == null ? Colors.white38 : Colors.white,
        ),
      ),
    ),
  );

  Widget _modeSegment(
    String mode,
    String label,
    IconData icon, {
    bool compact = false,
  }) {
    final selected = _mode == mode;
    final primary = Theme.of(context).colorScheme.primary;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _pages.isEmpty ? null : () => _setMode(mode),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        height: 30,
        padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 12),
        decoration: BoxDecoration(
          color: selected
              ? primary.withValues(alpha: 0.34)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: selected
              ? Border.all(color: primary.withValues(alpha: 0.72), width: 0.9)
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            Icon(
              icon,
              size: 15,
              color: selected ? Colors.white : Colors.white60,
            ),
            if (!compact)
              Text(
                zh(label),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? Colors.white : Colors.white70,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _zoomRatioMenu() {
    final label = _zoomRatio <= 0
        ? zh('适应宽度')
        : '${(_zoomRatio * 100).round()}%';
    return PopupMenuButton<double>(
      tooltip: zh('显示比例'),
      initialValue: _zoomRatio,
      onSelected: _setZoomRatio,
      itemBuilder: (context) => [
        PopupMenuItem(value: 0, child: Text(zh('适应宽度'))),
        for (final ratio in const [1.0, 1.25, 1.5, 2.0])
          PopupMenuItem(
            value: ratio,
            child: Text('${(ratio * 100).round()}%'),
          ),
      ],
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.18),
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 2,
          children: [
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Icon(
              Icons.expand_more_rounded,
              size: 15,
              color: Colors.white70,
            ),
          ],
        ),
      ),
    );
  }

  Widget _topHud() => Positioned(
    top: 0,
    left: 0,
    right: 0,
    child: SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: Row(
          spacing: 8,
          children: [
            _hudCircleButton(
              icon: Icons.arrow_back_rounded,
              tooltip: zh('返回'),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            Expanded(
              child: PlayerGlassPill(
                height: 38,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  spacing: 8,
                  children: [
                    Expanded(
                      child: Text(
                        widget.episodes.isEmpty
                            ? zhContent(widget.drama.title)
                            : '${zhContent(widget.drama.title)} · ${zhContent(_episode.title)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (_pages.isNotEmpty)
                      Text(
                        '${_currentPage + 1}/${_pages.length}',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.72),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            _hudCircleButton(
              icon: Icons.list_rounded,
              tooltip: zh('目录'),
              onPressed: _showChapterList,
            ),
            _hudCircleButton(
              icon: Icons.fullscreen_rounded,
              tooltip: zh('全屏'),
              onPressed: _toggleFullscreen,
            ),
          ],
        ),
      ),
    ),
  );

  Widget _bottomBar() {
    final primary = Theme.of(context).colorScheme.primary;
    final total = _pages.length;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: PlayerGlassPill(
                radius: 22,
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
                child: Material(
                  type: MaterialType.transparency,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final compact = constraints.maxWidth < 400;
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 4,
                        children: [
                          Row(
                            children: [
                              IconButton(
                                tooltip: zh('上一话'),
                                visualDensity: VisualDensity.compact,
                                onPressed: _hasPrevious
                                    ? () => _switchChapter(_chapterIndex - 1)
                                    : null,
                                color: Colors.white,
                                disabledColor: Colors.white30,
                                icon: const Icon(
                                  Icons.skip_previous_rounded,
                                  size: 20,
                                ),
                              ),
                              Expanded(
                                child: total > 1
                                    ? SliderTheme(
                                        data: SliderTheme.of(context).copyWith(
                                          trackHeight: 3,
                                          thumbShape:
                                              const RoundSliderThumbShape(
                                                enabledThumbRadius: 6,
                                              ),
                                          overlayShape:
                                              const RoundSliderOverlayShape(
                                                overlayRadius: 14,
                                              ),
                                          activeTrackColor: primary,
                                          inactiveTrackColor: Colors.white24,
                                          thumbColor: Colors.white,
                                        ),
                                        child: Slider(
                                          value: _currentPage
                                              .clamp(0, total - 1)
                                              .toDouble(),
                                          min: 0,
                                          max: (total - 1).toDouble(),
                                          onChanged: (v) =>
                                              _seekToPage(v.round()),
                                        ),
                                      )
                                    : Center(
                                        child: Text(
                                          '${_currentPage + 1} / $total',
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 12.5,
                                          ),
                                        ),
                                      ),
                              ),
                              IconButton(
                                tooltip: zh('下一话'),
                                visualDensity: VisualDensity.compact,
                                onPressed: _hasNext
                                    ? () => _switchChapter(_chapterIndex + 1)
                                    : null,
                                color: Colors.white,
                                disabledColor: Colors.white30,
                                icon: const Icon(
                                  Icons.skip_next_rounded,
                                  size: 20,
                                ),
                              ),
                            ],
                          ),
                          Row(
                            children: [
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.06),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.14),
                                    width: 0.8,
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(2),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      _modeSegment(
                                        'single',
                                        '单页',
                                        Icons.view_carousel_rounded,
                                        compact: compact,
                                      ),
                                      _modeSegment(
                                        'dual',
                                        '双页',
                                        Icons.view_column_rounded,
                                        compact: compact,
                                      ),
                                      _modeSegment(
                                        'scroll',
                                        '条漫',
                                        Icons.view_day_rounded,
                                        compact: compact,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const Spacer(),
                              IconButton(
                                tooltip: zh('上一页'),
                                visualDensity: VisualDensity.compact,
                                onPressed: _currentPage > 0
                                    ? () => _stepPage(-1)
                                    : null,
                                color: Colors.white,
                                disabledColor: Colors.white30,
                                icon: const Icon(
                                  Icons.chevron_left_rounded,
                                  size: 20,
                                ),
                              ),
                              IconButton(
                                tooltip: zh('下一页'),
                                visualDensity: VisualDensity.compact,
                                onPressed: _currentPage + 1 < total
                                    ? () => _stepPage(1)
                                    : null,
                                color: Colors.white,
                                disabledColor: Colors.white30,
                                icon: const Icon(
                                  Icons.chevron_right_rounded,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 4),
                              _zoomRatioMenu(),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final content = _loading
        ? const Center(
            child: CircularProgressIndicator(color: Colors.white70),
          )
        : _error != null
        ? Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    size: 44,
                    color: Colors.white70,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70),
                  ),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: () => _loadChapter(),
                    child: Text(zh('重试')),
                  ),
                ],
              ),
            ),
          )
        : _paged
        ? _pagedBody()
        : _scrollBody();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: Colors.black,
        endDrawer: _chapterDrawer(),
        body: Stack(
          fit: StackFit.expand,
          children: [
            content,
            if (!_fullscreen) _topHud(),
            if (_pages.isNotEmpty && !_fullscreen) _bottomBar(),
            if (_fullscreen)
              Positioned(
                right: 14,
                bottom: 14,
                child: SafeArea(
                  top: false,
                  child: _hudCircleButton(
                    icon: Icons.fullscreen_exit_rounded,
                    tooltip: zh('退出全屏'),
                    onPressed: _toggleFullscreen,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One comic page with pinch-to-zoom, pan while zoomed, and double-tap
/// toggling between 1x and [_ZoomablePageState._doubleTapScale].
///
/// At 1x panning is disabled so the surrounding scroll view / page view
/// keeps handling single-finger drags; once zoomed in, [onZoomChanged]
/// reports true so the parent can lock its own scrolling and let this
/// widget pan instead.
///
/// Display size follows [zoomRatio]: 0 = fit viewport width; otherwise the
/// image renders at a fixed width (ratio × min(viewport width, 800)) so
/// enlarging the window past 800 logical px does not grow the image.
///
/// Plain mouse wheel never zooms: it is forwarded to [onWheel] (page turn /
/// list scroll) or, while zoomed, pans vertically. Ctrl+wheel still zooms
/// through the [InteractiveViewer].
///
/// 注意：InteractiveViewer 嘅滾輪縮放係喺自己嘅 Listener 入面即時
/// 處理，唔經 PointerSignalResolver，所以單靠 register 攔截唔到。
/// 呢度改為動態開關 scaleEnabled：只有撳住 Ctrl、雙指 pinch 或
/// trackpad pinch 時先容許縮放，其餘時間普通滾輪唔會觸發縮放。
class _ZoomablePage extends StatefulWidget {
  const _ZoomablePage({
    required this.child,
    required this.onZoomChanged,
    this.scrollable = false,
    this.zoomRatio = 0,
    this.onWheel,
  });

  final Widget child;
  final ValueChanged<bool> onZoomChanged;

  /// Paged mode wraps the image in a vertical scroll view so pages taller
  /// than the viewport can still be scrolled at 1x.
  final bool scrollable;

  /// 0 = 適應寬度；否則固定顯示比例（1.0 / 1.25 / 1.5 / 2.0）。
  final double zoomRatio;

  /// 普通滾輪（冇撳 Ctrl、未縮放）嘅處理：分頁模式翻頁、條漫模式捲動。
  final ValueChanged<Offset>? onWheel;

  @override
  State<_ZoomablePage> createState() => _ZoomablePageState();
}

class _ZoomablePageState extends State<_ZoomablePage>
    with SingleTickerProviderStateMixin {
  static const double _minScale = 1.0;
  static const double _maxScale = 4.0;
  static const double _doubleTapScale = 2.5;
  static const double _zoomEpsilon = 0.01;

  final _controller = TransformationController();
  final _viewerKey = GlobalKey();
  late final AnimationController _animController;
  Offset? _doubleTapPosition;
  bool _zoomed = false;
  bool _ctrlDown = false;
  int _activePointers = 0;
  bool _trackpadPinch = false;
  Timer? _pinchTimer;

  /// 只喺 Ctrl+滾輪、雙指 pinch、trackpad pinch 時先開縮放；
  /// 其餘時間 scaleEnabled=false，InteractiveViewer 唔會用
  /// 普通滾輪縮放（佢嘅滾輪處理唔經 PointerSignalResolver）。
  bool get _scaleAllowed =>
      _ctrlDown || _activePointers >= 2 || _trackpadPinch;
  double _animFromScale = _minScale;
  double _animToScale = _minScale;
  Offset _animFromOffset = Offset.zero;
  Offset _animToOffset = Offset.zero;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
    )..addListener(_onAnimTick);
    HardwareKeyboard.instance.addHandler(_onKeyEvent);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKeyEvent);
    _pinchTimer?.cancel();
    _animController.dispose();
    _controller.dispose();
    if (_zoomed) {
      final callback = widget.onZoomChanged;
      WidgetsBinding.instance.addPostFrameCallback((_) => callback(false));
    }
    super.dispose();
  }

  double get _scale => _controller.value.getMaxScaleOnAxis();

  void _syncZoomState() {
    final zoomed = _scale > _minScale + _zoomEpsilon;
    if (zoomed == _zoomed) return;
    setState(() => _zoomed = zoomed);
    widget.onZoomChanged(zoomed);
  }

  void _onAnimTick() {
    final t = Curves.easeOut.transform(_animController.value);
    final scale = _animFromScale + (_animToScale - _animFromScale) * t;
    final offset = Offset.lerp(_animFromOffset, _animToOffset, t)!;
    _controller.value = Matrix4.identity()
      ..translateByDouble(offset.dx, offset.dy, 0, 1)
      ..scaleByDouble(scale, scale, scale, 1);
    if (_animController.isCompleted) _syncZoomState();
  }

  void _animateTo(double targetScale, Offset targetOffset) {
    final matrix = _controller.value;
    _animFromScale = matrix.getMaxScaleOnAxis();
    _animFromOffset = Offset(matrix.storage[12], matrix.storage[13]);
    _animToScale = targetScale;
    _animToOffset = targetOffset;
    _animController.forward(from: 0);
  }

  void _toggleZoom() {
    if (_scale > _minScale + _zoomEpsilon) {
      _animateTo(_minScale, Offset.zero);
      return;
    }
    final tap = _doubleTapPosition;
    final box = _viewerKey.currentContext?.findRenderObject() as RenderBox?;
    if (tap == null || box == null || !box.hasSize) {
      _animateTo(_doubleTapScale, Offset.zero);
      return;
    }
    final size = box.size;
    final center = Offset(size.width / 2, size.height / 2);
    // The current transform is (near-)identity here, so the tapped point
    // in viewport coordinates is also the scene point; move it to the
    // viewport center at the target scale, then clamp so the scaled
    // page still covers the viewport.
    final offset = _clampOffset(
      center - tap * _doubleTapScale,
      _doubleTapScale,
      size,
    );
    _animateTo(_doubleTapScale, offset);
  }

  Offset _clampOffset(Offset offset, double scale, Size size) {
    return Offset(
      offset.dx.clamp(size.width * (1 - scale), 0.0).toDouble(),
      offset.dy.clamp(size.height * (1 - scale), 0.0).toDouble(),
    );
  }

  bool _onKeyEvent(KeyEvent event) {
    final pressed = HardwareKeyboard.instance.isControlPressed;
    if (pressed != _ctrlDown && mounted) {
      setState(() => _ctrlDown = pressed);
    }
    return false;
  }

  void _trackPointer(int delta) {
    final before = _activePointers >= 2;
    _activePointers = (_activePointers + delta).clamp(0, 10);
    if ((_activePointers >= 2) != before && mounted) setState(() {});
  }

  /// 普通滾輪嘅處理：登記 PointerSignalResolver 做翻頁／捲動／
  /// 已縮放時垂直 pan。InteractiveViewer 唔經 resolver、會即時
  /// 縮放，所以同時靠 scaleEnabled 動態開關（見 [_scaleAllowed]）
  /// 令佢喺普通滾輪時唔縮放；撳住 Ctrl 就唔登記，交返
  /// InteractiveViewer 做 Ctrl+滾輪縮放。
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScaleEvent) {
      // Trackpad pinch：開縮放畀 InteractiveViewer 處理，
      // 停手 400ms 後自動閂返（首個 event 可能趕唔切，之後嘅會跟到）。
      if (!_trackpadPinch && mounted) {
        setState(() => _trackpadPinch = true);
      }
      _pinchTimer?.cancel();
      _pinchTimer = Timer(const Duration(milliseconds: 400), () {
        if (mounted && _trackpadPinch) {
          setState(() => _trackpadPinch = false);
        }
      });
      return;
    }
    if (event is! PointerScrollEvent) return;
    if (HardwareKeyboard.instance.isControlPressed) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (!mounted) return;
      if (_zoomed) {
        final box = _viewerKey.currentContext?.findRenderObject() as RenderBox?;
        if (box == null || !box.hasSize) return;
        final matrix = _controller.value;
        final scale = _scale;
        final offset = Offset(
          matrix.storage[12],
          matrix.storage[13] - event.scrollDelta.dy,
        );
        final clamped = _clampOffset(offset, scale, box.size);
        _controller.value = Matrix4.identity()
          ..translateByDouble(clamped.dx, clamped.dy, 0, 1)
          ..scaleByDouble(scale, scale, scale, 1);
      } else {
        widget.onWheel?.call(event.scrollDelta);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final ratio = widget.zoomRatio;
        final displayWidth = ratio <= 0
            ? available
            : (available < 800 ? available : 800.0) * ratio;
        final overflow = displayWidth > available + 0.5;
        Widget inner = Listener(
          onPointerSignal: _onPointerSignal,
          child: SizedBox(width: displayWidth, child: widget.child),
        );
        if (overflow) {
          inner = SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: inner,
          );
        } else {
          inner = SizedBox(
            width: available,
            child: Center(child: inner),
          );
        }
        final content = widget.scrollable
            ? Center(
                child: SingleChildScrollView(
                  physics: _zoomed
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  child: inner,
                ),
              )
            : inner;
        return Listener(
          onPointerDown: (_) => _trackPointer(1),
          onPointerUp: (_) => _trackPointer(-1),
          onPointerCancel: (_) => _trackPointer(-1),
          child: GestureDetector(
            onDoubleTapDown: (details) =>
                _doubleTapPosition = details.localPosition,
            onDoubleTap: _toggleZoom,
            child: InteractiveViewer(
              key: _viewerKey,
              transformationController: _controller,
              minScale: _minScale,
              maxScale: _maxScale,
              panEnabled: _zoomed,
              scaleEnabled: _scaleAllowed,
              onInteractionStart: (_) {
                _animController.stop();
                _syncZoomState();
              },
              onInteractionUpdate: (_) => _syncZoomState(),
              onInteractionEnd: (_) => _syncZoomState(),
              child: content,
            ),
          ),
        );
      },
    );
  }
}

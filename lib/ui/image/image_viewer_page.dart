import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../local_store.dart';
import '../../models.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../player/window_fullscreen.dart';
import '../widgets/glass.dart';

/// 圖片圖集專用檢視器。
///
/// 漫畫閱讀器以「話／頁」同條漫捲動為中心；圖片圖集需要相簿式
/// 檢視：主圖、縮圖格仔／縮圖列、資訊與操作分開，闊屏三欄、
/// 手機全屏滑動。頁圖仍經 repository.comicPages/comicPageImage
/// 取得，沿用核心下載、圖片解密同快取，模組契約唔使改。
class ImageViewerPage extends StatefulWidget {
  const ImageViewerPage({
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
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage> {
  static const _maxConcurrentLoads = 3;

  late int _episodeIndex = widget.initialIndex.clamp(
    0,
    math.max(0, widget.episodes.length - 1),
  );
  List<ComicPage> _pages = const [];
  final _paths = <int, String>{};
  final _errors = <int, String>{};
  final _fileSizes = <int, int>{};
  final _imageSizes = <int, Size>{};
  final _loading = <int>{};
  final _queue = <int>[];
  final _canvasKeys = <int, GlobalKey<_ZoomableImageState>>{};
  int _activeLoads = 0;
  int _current = 0;
  int _generation = 0;
  bool _loadingPages = true;
  bool _started = false;
  bool _controlsVisible = true;
  bool _fullscreen = false;
  bool _zoomed = false;
  double _scale = 1;
  String? _error;
  bool _urlRefreshDone = false;

  PageController? _pageController;
  final _stripController = ScrollController();
  final _gridController = ScrollController();
  final _focusNode = FocusNode(debugLabel: 'image-viewer');
  Timer? _saveTimer;

  Episode get _episode => widget.episodes[_episodeIndex];
  bool get _hasPreviousEpisode => _episodeIndex > 0;
  bool get _hasNextEpisode => _episodeIndex + 1 < widget.episodes.length;
  String get _episodeLabel => _episode.named
      ? zhContent(_episode.title.trim())
      : zh('第 ${_episode.number} 组');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_loadEpisode(resume: widget.resume));
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _saveProgress();
    if (_fullscreen) {
      unawaited(setWindowFullScreen(false));
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    _pageController?.dispose();
    _stripController.dispose();
    _gridController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _loadEpisode({bool resume = false, int? keepPage}) async {
    if (widget.episodes.isEmpty) {
      setState(() {
        _loadingPages = false;
        _error = zh('暂时没有可观看的图片');
      });
      return;
    }
    final generation = ++_generation;
    if (keepPage == null) _urlRefreshDone = false;
    setState(() {
      _loadingPages = true;
      _error = null;
      _pages = const [];
      _paths.clear();
      _errors.clear();
      _fileSizes.clear();
      _imageSizes.clear();
      _loading.clear();
      _queue.clear();
      _canvasKeys.clear();
      _current = 0;
      _zoomed = false;
      _scale = 1;
    });
    try {
      final repository = AppScope.of(context).repository;
      await repository.ensureVerified(widget.drama.source);
      final pages = await repository.comicPages(widget.drama, _episode);
      if (!mounted || generation != _generation) return;
      if (pages.isEmpty) {
        setState(() {
          _loadingPages = false;
          _error = zh('这一组暂时没有图片');
        });
        return;
      }
      var start = 0;
      if (keepPage != null) {
        start = keepPage.clamp(0, pages.length - 1);
      } else if (resume) {
        final watch = widget.store.watched(widget.drama.id);
        if (watch != null && watch.episode == _episode.number) {
          start = watch.position.round().clamp(0, pages.length - 1);
        }
      }
      setState(() {
        _pages = pages;
        _loadingPages = false;
        _current = start;
      });
      _pageController?.dispose();
      _pageController = PageController(initialPage: start);
      _requestAround(start);
      _saveProgress();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollThumbnailsTo(start, animate: false);
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loadingPages = false;
        _error = error.toString();
      });
    }
  }

  void _switchEpisode(int index) {
    if (index < 0 || index >= widget.episodes.length) return;
    _saveProgress();
    setState(() => _episodeIndex = index);
    unawaited(_loadEpisode());
  }

  void _requestAround(int center) {
    _requestPage(center, priority: true);
    for (var distance = 1; distance <= 2; distance++) {
      _requestPage(center + distance);
      _requestPage(center - distance);
    }
  }

  void _requestPage(int index, {bool priority = false}) {
    if (index < 0 || index >= _pages.length) return;
    if (_paths.containsKey(index) || _errors.containsKey(index)) return;
    if (_loading.contains(index)) return;
    _queue.remove(index);
    if (priority) {
      _queue.insert(0, index);
    } else {
      _queue.add(index);
    }
    _pumpQueue();
  }

  void _pumpQueue() {
    while (_activeLoads < _maxConcurrentLoads && _queue.isNotEmpty) {
      final index = _queue.removeAt(0);
      if (_paths.containsKey(index) || _loading.contains(index)) continue;
      _loading.add(index);
      _activeLoads++;
      unawaited(_loadPage(index, _generation));
    }
  }

  Future<void> _loadPage(int index, int generation) async {
    try {
      final path = await AppScope.of(
        context,
      ).repository.comicPageImage(widget.drama, _pages[index]);
      if (!mounted || generation != _generation) return;
      var bytes = 0;
      try {
        bytes = File(path).lengthSync();
      } catch (_) {}
      if (!mounted || generation != _generation) return;
      setState(() {
        _paths[index] = path;
        _errors.remove(index);
        if (bytes > 0) _fileSizes[index] = bytes;
      });
      _resolveImageSize(index, path, generation);
    } catch (error) {
      if (!mounted || generation != _generation) return;
      final message = error.toString();
      if (!_urlRefreshDone && message.contains('HTTP 404')) {
        _urlRefreshDone = true;
        unawaited(_loadEpisode(keepPage: _current));
        return;
      }
      setState(() => _errors[index] = message);
    } finally {
      _loading.remove(index);
      _activeLoads = math.max(0, _activeLoads - 1);
      if (mounted && generation == _generation) _pumpQueue();
    }
  }

  void _resolveImageSize(int index, String path, int generation) {
    final stream = FileImage(File(path)).resolve(const ImageConfiguration());
    late final ImageStreamListener listener;
    listener = ImageStreamListener((info, _) {
      stream.removeListener(listener);
      if (!mounted || generation != _generation) return;
      setState(() {
        _imageSizes[index] = Size(
          info.image.width.toDouble(),
          info.image.height.toDouble(),
        );
      });
    }, onError: (_, _) => stream.removeListener(listener));
    stream.addListener(listener);
  }

  void _retryPage(int index) {
    setState(() => _errors.remove(index));
    _requestPage(index, priority: true);
  }

  void _setCurrent(int index, {bool jump = false}) {
    if (_pages.isEmpty) return;
    final target = index.clamp(0, _pages.length - 1);
    if (target != _current) {
      setState(() {
        _current = target;
        _zoomed = false;
        _scale = 1;
      });
    }
    _requestAround(target);
    _scrollThumbnailsTo(target);
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 700), _saveProgress);
    final controller = _pageController;
    if (jump && controller != null && controller.hasClients) {
      controller.jumpToPage(target);
    }
  }

  void _step(int delta) {
    if (_pages.isEmpty) return;
    final target = (_current + delta).clamp(0, _pages.length - 1);
    if (target == _current) return;
    final controller = _pageController;
    if (controller != null && controller.hasClients) {
      unawaited(
        controller.animateToPage(
          target,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOut,
        ),
      );
    } else {
      _setCurrent(target);
    }
  }

  void _scrollThumbnailsTo(int index, {bool animate = true}) {
    void scroll(ScrollController controller, double itemExtent) {
      if (!controller.hasClients) return;
      final position = controller.position;
      final viewport = position.viewportDimension;
      final target = (index * itemExtent - viewport / 2 + itemExtent / 2).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (animate) {
        unawaited(
          controller.animateTo(
            target,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOut,
          ),
        );
      } else {
        controller.jumpTo(target);
      }
    }

    // 縮圖列每項 84 + 8 間距；左格仔三欄，每行約 110 高。
    scroll(_stripController, 92);
    if (_gridController.hasClients) {
      final position = _gridController.position;
      final row = index ~/ 3;
      final target = (row * 110 - position.viewportDimension / 2 + 55).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (animate) {
        unawaited(
          _gridController.animateTo(
            target,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOut,
          ),
        );
      } else {
        _gridController.jumpTo(target);
      }
    }
  }

  void _saveProgress() {
    if (_pages.isEmpty || widget.episodes.isEmpty) return;
    unawaited(
      widget.store.saveWatch(
        WatchEntry(
          drama: widget.drama,
          episode: _episode.number,
          position: _current.toDouble(),
          duration: _pages.length.toDouble(),
          updatedAt: DateTime.now(),
        ),
        quiet: true,
      ),
    );
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
  }

  Future<void> _toggleFullscreen() async {
    final next = !_fullscreen;
    setState(() {
      _fullscreen = next;
      _controlsVisible = true;
    });
    await setWindowFullScreen(next);
    await SystemChrome.setEnabledSystemUIMode(
      next ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    if (mounted) _focusNode.requestFocus();
  }

  void _zoomBy(double factor) {
    _canvasKeys[_current]?.currentState?.zoomBy(factor);
  }

  void _resetZoom() {
    _canvasKeys[_current]?.currentState?.resetZoom();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowRight:
      case LogicalKeyboardKey.pageDown:
      case LogicalKeyboardKey.space:
        _step(1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowLeft:
      case LogicalKeyboardKey.pageUp:
        _step(-1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.home:
        _setCurrent(0, jump: true);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.end:
        _setCurrent(_pages.length - 1, jump: true);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.equal:
      case LogicalKeyboardKey.numpadAdd:
        _zoomBy(1.25);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.minus:
      case LogicalKeyboardKey.numpadSubtract:
        _zoomBy(0.8);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.digit0:
        _resetZoom();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.keyF:
        unawaited(_toggleFullscreen());
        return KeyEventResult.handled;
      case LogicalKeyboardKey.escape:
        if (_fullscreen) {
          unawaited(_toggleFullscreen());
        } else {
          Navigator.of(context).maybePop();
        }
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(zh(text))));
  }

  Future<void> _toggleFavorite() async {
    await widget.store.toggleFavorite(widget.drama);
    if (mounted) setState(() {});
  }

  Future<void> _copyLink() async {
    if (_pages.isEmpty) return;
    final url = _pages[_current].url.trim();
    if (url.isEmpty) {
      _say('这一张没有可复制的链接');
      return;
    }
    await Clipboard.setData(ClipboardData(text: url));
    _say('图片链接已复制');
  }

  String _saveFileName(String path) {
    final dot = path.lastIndexOf('.');
    final slash = math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'));
    var extension = dot > slash ? path.substring(dot).toLowerCase() : '.jpg';
    if (!const {
      '.jpg',
      '.jpeg',
      '.png',
      '.webp',
      '.gif',
      '.bmp',
      '.avif',
    }.contains(extension)) {
      extension = '.jpg';
    }
    final title = widget.drama.title
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .trim();
    final base = title.isEmpty ? 'image' : title;
    return '$base-${_current + 1}$extension';
  }

  String _mimeType(String fileName) {
    if (fileName.endsWith('.png')) return 'image/png';
    if (fileName.endsWith('.webp')) return 'image/webp';
    if (fileName.endsWith('.gif')) return 'image/gif';
    if (fileName.endsWith('.bmp')) return 'image/bmp';
    if (fileName.endsWith('.avif')) return 'image/avif';
    return 'image/jpeg';
  }

  Future<void> _saveCurrent() async {
    final path = _paths[_current];
    if (path == null) {
      _requestPage(_current, priority: true);
      _say('图片还在加载');
      return;
    }
    try {
      final bytes = await File(path).readAsBytes();
      final fileName = _saveFileName(path);
      final saved = await FilePicker.saveFile(
        fileName: fileName,
        bytes: bytes,
        mimeType: _mimeType(fileName),
        dialogTitle: zh('保存原图'),
      );
      if (saved != null) _say('原图已保存');
    } catch (error) {
      _say('保存失败：$error');
    }
  }

  Future<void> _showEpisodes() async {
    if (widget.episodes.length <= 1) return;
    final selected = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final height = math.min(
          MediaQuery.sizeOf(sheetContext).height * 0.72,
          560.0,
        );
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: GlassSurface(
              borderRadius: BorderRadius.circular(26),
              child: SizedBox(
                height: height,
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 18, 12, 10),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                zh('选择图片组'),
                                style: Theme.of(sheetContext)
                                    .textTheme
                                    .titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            IconButton(
                              tooltip: zh('关闭'),
                              onPressed: () => Navigator.of(sheetContext).pop(),
                              icon: const Icon(Icons.close_rounded),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: ListView.builder(
                          itemCount: widget.episodes.length,
                          itemBuilder: (context, index) {
                            final episode = widget.episodes[index];
                            final current = index == _episodeIndex;
                            return ListTile(
                              leading: Icon(
                                current
                                    ? Icons.check_circle_rounded
                                    : Icons.photo_library_outlined,
                                color: current
                                    ? Theme.of(context).colorScheme.primary
                                    : null,
                              ),
                              title: Text(
                                episode.named
                                    ? zhContent(episode.title.trim())
                                    : zh('第 ${episode.number} 组'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              selected: current,
                              onTap: () =>
                                  Navigator.of(sheetContext).pop(index),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    if (selected != null && mounted) _switchEpisode(selected);
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  String get _currentMeta {
    final parts = <String>[];
    final size = _imageSizes[_current];
    if (size != null) {
      parts.add('${size.width.round()} × ${size.height.round()}');
    }
    final bytes = _formatBytes(_fileSizes[_current] ?? 0);
    if (bytes.isNotEmpty) parts.add(bytes);
    if (parts.isEmpty) {
      parts.add(_paths.containsKey(_current) ? zh('原图') : zh('加载中'));
    }
    return parts.join(' · ');
  }

  Widget _glassIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    Key? key,
    bool selected = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    return GlassSurface(
      borderRadius: BorderRadius.circular(999),
      blurSigma: 18,
      showShadow: false,
      child: Material(
        type: MaterialType.transparency,
        child: IconButton(
          key: key,
          tooltip: zh(tooltip),
          onPressed: onPressed,
          style: IconButton.styleFrom(
            fixedSize: const Size.square(40),
            minimumSize: const Size.square(40),
            foregroundColor: selected ? colors.primary : colors.onSurface,
            disabledForegroundColor: colors.onSurface.withValues(alpha: 0.32),
          ),
          icon: Icon(icon, size: 20),
        ),
      ),
    );
  }

  Widget _counterPill({bool compact = false}) {
    return GlassSurface(
      key: const ValueKey('image-viewer-counter'),
      borderRadius: BorderRadius.circular(999),
      blurSigma: 18,
      showShadow: false,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 12 : 8,
            vertical: 4,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!compact)
                IconButton(
                  tooltip: zh('上一张'),
                  visualDensity: VisualDensity.compact,
                  onPressed: _current > 0 ? () => _step(-1) : null,
                  icon: const Icon(Icons.chevron_left_rounded, size: 20),
                ),
              Text(
                _pages.isEmpty ? '0 / 0' : '${_current + 1} / ${_pages.length}',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              if (!compact)
                IconButton(
                  tooltip: zh('下一张'),
                  visualDensity: VisualDensity.compact,
                  onPressed: _current + 1 < _pages.length
                      ? () => _step(1)
                      : null,
                  icon: const Icon(Icons.chevron_right_rounded, size: 20),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _zoomBar() {
    return GlassSurface(
      key: const ValueKey('image-viewer-zoom-bar'),
      borderRadius: BorderRadius.circular(999),
      blurSigma: 18,
      showShadow: false,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                key: const ValueKey('image-viewer-zoom-out'),
                tooltip: zh('缩小'),
                visualDensity: VisualDensity.compact,
                onPressed: _pages.isEmpty ? null : () => _zoomBy(0.8),
                icon: const Icon(Icons.remove_rounded, size: 19),
              ),
              SizedBox(
                width: 52,
                child: Text(
                  '${(_scale * 100).round()}%',
                  key: const ValueKey('image-viewer-scale'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('image-viewer-zoom-in'),
                tooltip: zh('放大'),
                visualDensity: VisualDensity.compact,
                onPressed: _pages.isEmpty ? null : () => _zoomBy(1.25),
                icon: const Icon(Icons.add_rounded, size: 19),
              ),
              TextButton(
                key: const ValueKey('image-viewer-fit'),
                onPressed: _pages.isEmpty ? null : _resetZoom,
                child: Text(zh('适应视窗')),
              ),
              IconButton(
                key: const ValueKey('image-viewer-fullscreen'),
                tooltip: zh(_fullscreen ? '退出全屏' : '全屏'),
                visualDensity: VisualDensity.compact,
                onPressed: () => unawaited(_toggleFullscreen()),
                icon: Icon(
                  _fullscreen
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  size: 20,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pageError(int index, [Object? detail]) {
    final message = _errors[index] ?? detail?.toString();
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.broken_image_outlined,
              size: 44,
              color: Colors.white.withValues(alpha: 0.72),
            ),
            const SizedBox(height: 14),
            Text(
              zh('这一张加载失败'),
              style: const TextStyle(color: Colors.white, fontSize: 16),
            ),
            if (message != null && message.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                message,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.58),
                  fontSize: 12,
                ),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.tonalIcon(
              key: ValueKey('image-viewer-retry-$index'),
              onPressed: () => _retryPage(index),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(zh('重试')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _canvasPage(int index) {
    final path = _paths[index];
    if (path == null) {
      _requestPage(index, priority: index == _current);
      if (_errors.containsKey(index)) return _pageError(index);
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(color: Colors.white70),
            const SizedBox(height: 14),
            Text(
              zh('原图加载中'),
              style: TextStyle(color: Colors.white.withValues(alpha: 0.72)),
            ),
          ],
        ),
      );
    }
    final key = _canvasKeys.putIfAbsent(
      index,
      () => GlobalKey<_ZoomableImageState>(),
    );
    return _ZoomableImage(
      key: key,
      onTap: _toggleControls,
      onScaleChanged: (scale) {
        if (!mounted || index != _current) return;
        final zoomed = scale > 1.01;
        if (zoomed == _zoomed && (scale - _scale).abs() < 0.005) return;
        setState(() {
          _scale = scale;
          _zoomed = zoomed;
        });
      },
      child: Image.file(
        File(path),
        fit: BoxFit.contain,
        gaplessPlayback: true,
        filterQuality: FilterQuality.high,
        errorBuilder: (context, error, stack) => _pageError(index, error),
      ),
    );
  }

  Widget _mainCanvas({required bool phone}) {
    final radius = phone ? BorderRadius.zero : BorderRadius.circular(24);
    return ClipRRect(
      borderRadius: radius,
      child: ColoredBox(
        color: const Color(0xFF05070D),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_loadingPages)
              const Center(
                child: CircularProgressIndicator(color: Colors.white70),
              )
            else if (_error != null)
              _fatalError()
            else
              PageView.builder(
                key: const ValueKey('image-viewer-pages'),
                controller: _pageController,
                physics: _zoomed
                    ? const NeverScrollableScrollPhysics()
                    : const PageScrollPhysics(),
                itemCount: _pages.length,
                onPageChanged: _setCurrent,
                itemBuilder: (context, index) => _canvasPage(index),
              ),
            if (_controlsVisible && !_loadingPages && _error == null) ...[
              Positioned(
                top: 12,
                left: 12,
                right: 12,
                child: SafeArea(
                  bottom: false,
                  child: Row(
                    children: [
                      _glassIconButton(
                        key: const ValueKey('image-viewer-back'),
                        icon: Icons.arrow_back_rounded,
                        tooltip: '返回',
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      const SizedBox(width: 10),
                      _counterPill(compact: phone),
                      const Spacer(),
                      _glassIconButton(
                        key: const ValueKey('image-viewer-favorite'),
                        icon: widget.store.isFavorite(widget.drama.id)
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        tooltip: widget.store.isFavorite(widget.drama.id)
                            ? '取消收藏'
                            : '收藏',
                        selected: widget.store.isFavorite(widget.drama.id),
                        onPressed: () => unawaited(_toggleFavorite()),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 12,
                right: 12,
                // 手機底部另有資訊列同縮圖列，縮放列放喺兩者上面，
                // 唔好疊住縮圖。
                bottom: phone ? 176 : 16,
                child: SafeArea(top: false, child: Center(child: _zoomBar())),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _fatalError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.photo_library_outlined,
              size: 46,
              color: Colors.white.withValues(alpha: 0.72),
            ),
            const SizedBox(height: 14),
            Text(
              zh('图片加载失败'),
              style: const TextStyle(color: Colors.white, fontSize: 17),
            ),
            if (_error != null && _error!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.58),
                  fontSize: 12,
                ),
              ),
            ],
            const SizedBox(height: 18),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: Text(zh('返回')),
                ),
                const SizedBox(width: 10),
                FilledButton.tonalIcon(
                  onPressed: () => unawaited(_loadEpisode()),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(zh('重试')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _thumbnail(
    int index, {
    required double width,
    required double height,
  }) {
    final selected = index == _current;
    final path = _paths[index];
    if (path == null && !_errors.containsKey(index)) {
      _requestPage(index);
    }
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: zh('第 ${index + 1} 张'),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('image-viewer-thumb-$index'),
          borderRadius: BorderRadius.circular(12),
          onTap: () => _setCurrent(index, jump: true),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: width,
            height: height,
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest.withValues(alpha: 0.42),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected
                    ? colors.primary
                    : colors.outlineVariant.withValues(alpha: 0.42),
                width: selected ? 2 : 0.8,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: path == null
                ? Center(
                    child: _errors.containsKey(index)
                        ? Icon(
                            Icons.broken_image_outlined,
                            size: 18,
                            color: colors.onSurfaceVariant,
                          )
                        : SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colors.primary,
                            ),
                          ),
                  )
                : Image.file(
                    File(path),
                    fit: BoxFit.cover,
                    cacheWidth: 220,
                    gaplessPlayback: true,
                    errorBuilder: (context, error, stack) => Center(
                      child: Icon(
                        Icons.broken_image_outlined,
                        size: 18,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _thumbnailStrip({bool compact = false}) {
    if (_pages.isEmpty) return const SizedBox.shrink();
    return GlassSurface(
      key: const ValueKey('image-viewer-strip'),
      borderRadius: BorderRadius.circular(20),
      blurSigma: 18,
      showShadow: false,
      child: SizedBox(
        height: compact ? 76 : 92,
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 14, right: 4),
              child: Text(
                zh('缩图'),
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Expanded(
              child: ListView.separated(
                controller: _stripController,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 10,
                ),
                itemCount: _pages.length,
                separatorBuilder: (context, index) => const SizedBox(width: 8),
                itemBuilder: (context, index) => _thumbnail(
                  index,
                  width: compact ? 68 : 84,
                  height: compact ? 56 : 72,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _leftPanel() {
    final colors = Theme.of(context).colorScheme;
    return GlassSurface(
      key: const ValueKey('image-viewer-left-panel'),
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    zh('图片集'),
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (widget.episodes.length > 1)
                  IconButton(
                    key: const ValueKey('image-viewer-episodes'),
                    tooltip: zh('选择图片组'),
                    onPressed: () => unawaited(_showEpisodes()),
                    icon: const Icon(Icons.grid_view_rounded),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '$_episodeLabel · ${zh('共 ${_pages.length} 张')}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12.5),
            ),
            const SizedBox(height: 14),
            Expanded(
              child: _pages.isEmpty
                  ? Center(child: Text(zh('暂时没有图片')))
                  : GridView.builder(
                      key: const ValueKey('image-viewer-grid'),
                      controller: _gridController,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 8,
                            childAspectRatio: 0.82,
                          ),
                      itemCount: _pages.length,
                      itemBuilder: (context, index) =>
                          _thumbnail(index, width: 84, height: 102),
                    ),
            ),
            const SizedBox(height: 10),
            Center(
              child: Text(
                zh('共 ${_pages.length} 张'),
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 12.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _actionButton({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
    Key? key,
  }) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.tonalIcon(
        key: key,
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          alignment: Alignment.centerLeft,
          minimumSize: const Size(0, 46),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        icon: Icon(icon, size: 19),
        label: Text(zh(label)),
      ),
    );
  }

  Widget _infoPanel({bool compact = false}) {
    final colors = Theme.of(context).colorScheme;
    final favorite = widget.store.isFavorite(widget.drama.id);
    return GlassSurface(
      key: const ValueKey('image-viewer-info-panel'),
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: EdgeInsets.all(compact ? 16 : 20),
        child: ListView(
          shrinkWrap: compact,
          physics: compact ? const NeverScrollableScrollPhysics() : null,
          children: [
            Text(
              zhContent(widget.drama.title),
              maxLines: compact ? 2 : 4,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
                height: 1.25,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '$_episodeLabel · ${_pages.isEmpty ? 0 : _current + 1} / ${_pages.length}',
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
            ),
            const SizedBox(height: 4),
            Text(
              _currentMeta,
              key: const ValueKey('image-viewer-meta'),
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
            ),
            if (widget.drama.description.trim().isNotEmpty && !compact) ...[
              const SizedBox(height: 14),
              Text(
                zhContent(widget.drama.description.trim()),
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 13,
                  height: 1.55,
                ),
              ),
            ],
            const SizedBox(height: 18),
            _actionButton(
              key: const ValueKey('image-viewer-save'),
              icon: Icons.download_rounded,
              label: '保存原图',
              onPressed: _pages.isEmpty
                  ? null
                  : () => unawaited(_saveCurrent()),
            ),
            const SizedBox(height: 10),
            _actionButton(
              key: const ValueKey('image-viewer-copy'),
              icon: Icons.link_rounded,
              label: '复制链接',
              onPressed: _pages.isEmpty ? null : () => unawaited(_copyLink()),
            ),
            const SizedBox(height: 10),
            _actionButton(
              icon: favorite
                  ? Icons.favorite_rounded
                  : Icons.favorite_border_rounded,
              label: favorite ? '取消收藏' : '收藏',
              onPressed: () => unawaited(_toggleFavorite()),
            ),
            if (widget.episodes.length > 1) ...[
              const SizedBox(height: 10),
              _actionButton(
                icon: Icons.photo_library_outlined,
                label: '选择图片组',
                onPressed: () => unawaited(_showEpisodes()),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _hasPreviousEpisode
                          ? () => _switchEpisode(_episodeIndex - 1)
                          : null,
                      icon: const Icon(Icons.skip_previous_rounded),
                      label: Text(zh('上一组')),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _hasNextEpisode
                          ? () => _switchEpisode(_episodeIndex + 1)
                          : null,
                      icon: const Icon(Icons.skip_next_rounded),
                      label: Text(zh('下一组')),
                    ),
                  ),
                ],
              ),
            ],
            if (!compact) ...[
              const SizedBox(height: 22),
              Divider(color: colors.outlineVariant.withValues(alpha: 0.5)),
              const SizedBox(height: 14),
              Text(
                zh('快捷键'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Text(
                zh('← → 切换 · 滚轮缩放\nF 全屏 · Esc 返回'),
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 12.5,
                  height: 1.6,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _phoneInfoBar() {
    final colors = Theme.of(context).colorScheme;
    return GlassSurface(
      key: const ValueKey('image-viewer-phone-info'),
      borderRadius: BorderRadius.circular(22),
      blurSigma: 18,
      showShadow: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    zhContent(widget.drama.title),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '$_episodeLabel · $_currentMeta',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: const ValueKey('image-viewer-save'),
              tooltip: zh('保存原图'),
              onPressed: _pages.isEmpty
                  ? null
                  : () => unawaited(_saveCurrent()),
              icon: const Icon(Icons.download_rounded),
            ),
            IconButton(
              key: const ValueKey('image-viewer-copy'),
              tooltip: zh('复制链接'),
              onPressed: _pages.isEmpty ? null : () => unawaited(_copyLink()),
              icon: const Icon(Icons.link_rounded),
            ),
            if (widget.episodes.length > 1)
              IconButton(
                key: const ValueKey('image-viewer-episodes-phone'),
                tooltip: zh('选择图片组'),
                onPressed: () => unawaited(_showEpisodes()),
                icon: const Icon(Icons.photo_library_outlined),
              ),
          ],
        ),
      ),
    );
  }

  Widget _background() {
    final path = _paths[_current];
    final colors = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        const GlassAmbientBackdrop(child: SizedBox.expand()),
        if (path != null)
          Image.file(
            File(path),
            fit: BoxFit.cover,
            cacheWidth: 360,
            gaplessPlayback: true,
            errorBuilder: (context, error, stack) => const SizedBox.shrink(),
          ),
        ColoredBox(
          color: colors.surface.withValues(
            alpha: Theme.of(context).brightness == Brightness.dark
                ? 0.72
                : 0.62,
          ),
        ),
        if (path != null)
          BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 28, sigmaY: 28),
            child: const SizedBox.expand(),
          ),
      ],
    );
  }

  Widget _wideLayout(double width) {
    final threeColumns = width >= 1180;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (threeColumns) ...[
            SizedBox(width: 300, child: _leftPanel()),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Column(
              children: [
                Expanded(child: _mainCanvas(phone: false)),
                const SizedBox(height: 12),
                _thumbnailStrip(),
              ],
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(width: 300, child: _infoPanel()),
        ],
      ),
    );
  }

  Widget _phoneLayout(Size size) {
    final landscape = size.width > size.height;
    return Stack(
      fit: StackFit.expand,
      children: [
        _mainCanvas(phone: true),
        if (_controlsVisible && !_loadingPages && _error == null)
          Positioned(
            left: 12,
            right: 12,
            bottom: landscape ? 76 : 92,
            child: SafeArea(top: false, child: _phoneInfoBar()),
          ),
        if (_controlsVisible && !_loadingPages && _error == null)
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: SafeArea(top: false, child: _thumbnailStrip(compact: true)),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullscreen) unawaited(_toggleFullscreen());
      },
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Scaffold(
          body: Stack(
            fit: StackFit.expand,
            children: [
              _background(),
              LayoutBuilder(
                builder: (context, constraints) {
                  final size = Size(
                    constraints.maxWidth,
                    constraints.maxHeight,
                  );
                  if (_fullscreen || size.width < 760) {
                    return _phoneLayout(size);
                  }
                  return _wideLayout(size.width);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ZoomableImage extends StatefulWidget {
  const _ZoomableImage({
    super.key,
    required this.child,
    required this.onTap,
    required this.onScaleChanged,
  });

  final Widget child;
  final VoidCallback onTap;
  final ValueChanged<double> onScaleChanged;

  @override
  State<_ZoomableImage> createState() => _ZoomableImageState();
}

class _ZoomableImageState extends State<_ZoomableImage>
    with SingleTickerProviderStateMixin {
  static const _minScale = 1.0;
  static const _maxScale = 5.0;
  static const _doubleTapScale = 2.5;

  final _controller = TransformationController();
  late final AnimationController _animation;
  Matrix4 _from = Matrix4.identity();
  Matrix4 _to = Matrix4.identity();
  Offset? _doubleTapPosition;
  bool _zoomed = false;

  double get _scale => _controller.value.getMaxScaleOnAxis();

  @override
  void initState() {
    super.initState();
    _animation =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 240),
        )..addListener(() {
          final t = Curves.easeOut.transform(_animation.value);
          _controller.value = _lerpMatrix(_from, _to, t);
          _syncScale();
        });
    _controller.addListener(_syncScale);
  }

  @override
  void dispose() {
    _controller.removeListener(_syncScale);
    _animation.dispose();
    _controller.dispose();
    super.dispose();
  }

  Matrix4 _lerpMatrix(Matrix4 from, Matrix4 to, double t) {
    final result = Matrix4.identity();
    for (var i = 0; i < 16; i++) {
      result.storage[i] =
          from.storage[i] + (to.storage[i] - from.storage[i]) * t;
    }
    return result;
  }

  void _syncScale() {
    final scale = _scale;
    final zoomed = scale > 1.01;
    if (zoomed != _zoomed && mounted) {
      setState(() => _zoomed = zoomed);
    }
    widget.onScaleChanged(scale);
  }

  void _animateTo(Matrix4 target) {
    _from = _controller.value.clone();
    _to = target;
    _animation.forward(from: 0);
  }

  Matrix4 _matrixFor(double scale, Offset offset) {
    return Matrix4.identity()
      ..translateByDouble(offset.dx, offset.dy, 0, 1)
      ..scaleByDouble(scale, scale, scale, 1);
  }

  Offset _clampOffset(Offset offset, double scale, Size size) {
    return Offset(
      offset.dx.clamp(size.width * (1 - scale), 0.0).toDouble(),
      offset.dy.clamp(size.height * (1 - scale), 0.0).toDouble(),
    );
  }

  void zoomBy(double factor) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final size = box.size;
    final next = (_scale * factor).clamp(_minScale, _maxScale).toDouble();
    if (next <= _minScale + 0.001) {
      resetZoom();
      return;
    }
    final center = Offset(size.width / 2, size.height / 2);
    final currentOffset = Offset(
      _controller.value.storage[12],
      _controller.value.storage[13],
    );
    final focal = (center - currentOffset) / _scale;
    final offset = _clampOffset(center - focal * next, next, size);
    _animateTo(_matrixFor(next, offset));
  }

  void resetZoom() => _animateTo(Matrix4.identity());

  void _toggleDoubleTap() {
    if (_zoomed) {
      resetZoom();
      return;
    }
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final size = box.size;
    final tap = _doubleTapPosition ?? Offset(size.width / 2, size.height / 2);
    final offset = _clampOffset(
      Offset(size.width / 2, size.height / 2) - tap * _doubleTapScale,
      _doubleTapScale,
      size,
    );
    _animateTo(_matrixFor(_doubleTapScale, offset));
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onDoubleTapDown: (details) => _doubleTapPosition = details.localPosition,
      onDoubleTap: _toggleDoubleTap,
      child: InteractiveViewer(
        transformationController: _controller,
        minScale: _minScale,
        maxScale: _maxScale,
        panEnabled: _zoomed,
        scaleEnabled: true,
        boundaryMargin: EdgeInsets.zero,
        clipBehavior: Clip.hardEdge,
        onInteractionStart: (_) => _animation.stop(),
        child: SizedBox.expand(child: widget.child),
      ),
    );
  }
}

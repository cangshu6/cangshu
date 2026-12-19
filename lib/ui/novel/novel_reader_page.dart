import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../models.dart';
import '../../zh_script.dart';
import '../widgets/glass.dart';
import '../app_scope.dart';
import 'epub_book.dart';

/// 小說閱讀器背景主題（紙白／護眼／羊皮／夜間）：bg/fg 成對，
/// 套用到成頁（包括頂欄同底欄）。
class _NovelTheme {
  const _NovelTheme(this.name, this.background, this.foreground);
  final String name;
  final Color background;
  final Color foreground;
}

const _novelThemes = [
  _NovelTheme('纸白', Color(0xFFF7F3EA), Color(0xFF2B2B2B)),
  _NovelTheme('护眼', Color(0xFFDCE8D2), Color(0xFF2F3A2A)),
  _NovelTheme('羊皮', Color(0xFFE8D9B8), Color(0xFF4A3A20)),
  _NovelTheme('夜间', Color(0xFF161616), Color(0xFFC9C9C9)),
];

/// 小說閱讀器：段落 ListView 上下滾動，章節經 novelText 攞正文；
/// 字體大小／行距／主題存 LocalStore（settings 同步），閱讀進度
/// （當前章＋章內段落）寫入 history，續讀自動跳返嗰段。
class NovelReaderPage extends StatefulWidget {
  const NovelReaderPage({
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
  State<NovelReaderPage> createState() => _NovelReaderPageState();
}

class _NovelReaderPageState extends State<NovelReaderPage> {
  late int _chapterIndex = widget.episodes.isEmpty
      ? 0
      : widget.initialIndex.clamp(0, widget.episodes.length - 1);
  NovelChapter? _chapter;
  String? _error;
  bool _loading = true;
  int _currentParagraph = 0;
  int _generation = 0;
  final _paragraphKeys = <int, GlobalKey>{};

  /// 章節記憶體快取（最多留當前章＋下一章）：讀到章尾 80% 時
  /// 背景預攞下一章，切章即用唔使等。
  final _cache = <int, NovelChapter>{};
  final _preloading = <int>{};
  final _scrollController = ScrollController();
  final _drawerController = ScrollController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  Timer? _saveTimer;

  late double _fontSize = widget.store.novelFontSize;
  late double _lineHeight = widget.store.novelLineHeight;
  late int _themeIndex = widget.store.novelTheme;

  bool _started = false;

  /// EPUB 模式：第一集 URL 以 .epub 結尾時，下載全書解析後展開
  /// 做分集（_epubEpisodes）同章節（_epubChapters），閱讀器
  /// 其餘邏輯（段落／進度／書架）照用，唔經 novelText。
  List<Episode>? _epubEpisodes;
  Map<int, NovelChapter>? _epubChapters;

  /// EPUB 連續展開失敗次數：壞檔／死連結唔好俾用戶無限撳
  /// 重試同一份壞檔，連續失敗到上限就停低出錯誤，離開再入
  /// 先重新計。成功展開即清零。
  int _epubFailures = 0;
  static const int _maxEpubFailures = 3;

  /// 空章節重試時重新向站源攞詳情得到嘅分集。
  List<Episode>? _reloadedEpisodes;
  bool _retryingEmpty = false;
  String? _emptyError;

  /// EPUB 展開後嘅分集；空章節重試攞到新分集用新嘅；否則
  /// 就係傳入嘅分集。
  List<Episode> get _episodes =>
      _epubEpisodes ?? _reloadedEpisodes ?? widget.episodes;

  static bool _isEpub(Episode episode) =>
      episode.fileUrl.toLowerCase().split('?').first.endsWith('.epub');

  Episode get _episode => _episodes[_chapterIndex];
  bool get _hasPrevious => _chapterIndex > 0;
  bool get _hasNext => _chapterIndex + 1 < _episodes.length;
  _NovelTheme get _theme =>
      _novelThemes[_themeIndex.clamp(0, _novelThemes.length - 1)];

  /// 章內閱讀比例（0–1）：以當前段落計。
  double get _inChapterRatio {
    final paragraphs = _chapter?.paragraphs ?? const <String>[];
    if (paragraphs.isEmpty) return 0;
    return ((_currentParagraph + 1) / paragraphs.length).clamp(0, 1).toDouble();
  }

  /// 全書進度（0–1）：（當前章序＋章內比例）／總章數。
  double get _bookProgress {
    final total = _episodes.length;
    if (total == 0) return 0;
    return ((_chapterIndex + _inChapterRatio) / total).clamp(0, 1).toDouble();
  }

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
    if (widget.episodes.isNotEmpty) unawaited(_start());
  }

  /// EPUB 先下載展開全書（失敗就停，唔跌去 novelText），
  /// 普通小說直接讀第一章。
  Future<void> _start() async {
    if (_isEpub(widget.episodes.first)) {
      final ok = await _expandEpub();
      if (!mounted || !ok) return;
    }
    _loadChapter(resume: widget.resume);
  }

  bool get _epubMode =>
      widget.episodes.isNotEmpty && _isEpub(widget.episodes.first);

  /// 錯誤狀態重試：EPUB 未展開成功時要重新下載展開，唔可以
  /// 跌去 _loadChapter 經 novelText 讀 .epub 分集（永遠失敗）。
  Future<void> _retryFromError() async {
    if (_epubMode && _epubChapters == null) {
      setState(() {
        _loading = true;
        _error = null;
      });
      final ok = await _expandEpub();
      if (!mounted || !ok) return;
      await _loadChapter(resume: widget.resume);
      return;
    }
    await _loadChapter();
  }

  /// 下載 EPUB 並解析做分集＋章節；續讀時按已存進度跳去對應章。
  Future<bool> _expandEpub() async {
    final episode = widget.episodes.first;
    if (_epubFailures >= _maxEpubFailures) {
      setState(() {
        _loading = false;
        _error = zh('EPUB 多次加载失败，请稍后再试');
      });
      return false;
    }
    String? downloadedPath;
    try {
      final path = await AppScope.of(
        context,
      ).repository.downloadEpubFile(widget.drama, episode);
      downloadedPath = path;
      final book = EpubBook.parse(await File(path).readAsBytes());
      _epubFailures = 0;
      if (!mounted) return false;
      setState(() {
        _epubChapters = {
          for (var i = 0; i < book.chapters.length; i++) i: book.chapters[i],
        };
        _epubEpisodes = [
          for (var i = 0; i < book.chapters.length; i++)
            Episode({
              'id': 'epub:${i + 1}',
              'title': book.chapters[i].title,
              'currentEpisode': i + 1,
            }, i + 1),
        ];
        if (widget.resume && _epubEpisodes!.isNotEmpty) {
          final watch = widget.store.watched(widget.drama.id);
          if (watch != null) {
            _chapterIndex = (watch.episode - 1).clamp(
              0,
              _epubEpisodes!.length - 1,
            );
          }
        }
      });
      return true;
    } catch (error) {
      _epubFailures++;
      // 壞檔要刪走下載快取：核心下載以 URL 雜湊快取，唔刪嘅話
      // 每次重試都攞返同一份壞檔解析，永遠好唔返。刪咗下次
      // 重試先會真係重新下載。
      final path = downloadedPath;
      if (path != null && path.isNotEmpty) {
        try {
          await File(path).delete();
        } catch (_) {}
      }
      if (!mounted) return false;
      setState(() {
        _loading = false;
        _error = _epubFailures >= _maxEpubFailures
            ? zh('EPUB 多次加载失败，请稍后再试')
            : error.toString();
      });
      return false;
    }
  }

  /// 攞一章正文：EPUB 模式用已解析嘅章節，否則經 novelText 問模組。
  Future<NovelChapter> _loadChapterText(int index) async {
    final parsed = _epubChapters?[index];
    if (parsed != null) return parsed;
    final repository = AppScope.of(context).repository;
    // 由歷史／追劇直入閱讀器會繞過目錄／詳情嘅按需驗證：
    // 攞正文之前確保橋接已恢復登記（重啟後靜默恢復，見
    // bridge_restore.dart），唔使再入瀏覽器登入撳保存。
    await repository.ensureVerified(widget.drama.source);
    return repository.novelText(widget.drama, _episodes[index]);
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _saveProgress();
    _scrollController.dispose();
    _drawerController.dispose();
    super.dispose();
  }

  /// 空章節重試：EPUB 重新下載展開；普通小說重新向站源攞
  /// 詳情分集（傳入嗰陣冇章節可能係站源當時回空）。
  Future<void> _retryEmpty() async {
    if (_retryingEmpty) return;
    setState(() {
      _retryingEmpty = true;
      _emptyError = null;
    });
    try {
      if (widget.episodes.isNotEmpty && _isEpub(widget.episodes.first)) {
        _epubEpisodes = null;
        _epubChapters = null;
        final ok = await _expandEpub();
        if (!mounted) return;
        if (ok && _episodes.isNotEmpty) {
          _chapterIndex = _chapterIndex.clamp(0, _episodes.length - 1);
          await _loadChapter(resume: widget.resume);
        } else {
          setState(() => _emptyError = _error ?? zh('仍未取得章节，请稍后重试。'));
        }
        return;
      }
      // force 繞過 90 秒詳情快取：快取嗰份正係冇章節嗰份。
      final detail = await AppScope.of(
        context,
      ).repository.detail(widget.drama, force: true);
      if (!mounted) return;
      if (detail.episodes.isEmpty) {
        setState(() => _emptyError = zh('站源仍未返回章节，请稍后重试。'));
        return;
      }
      setState(() {
        _reloadedEpisodes = detail.episodes;
        _chapterIndex = widget.initialIndex.clamp(
          0,
          detail.episodes.length - 1,
        );
      });
      await _loadChapter(resume: widget.resume);
    } catch (error) {
      if (!mounted) return;
      setState(() => _emptyError = '$error');
    } finally {
      if (mounted) setState(() => _retryingEmpty = false);
    }
  }

  Future<void> _loadChapter({bool resume = false}) async {
    if (_episodes.isEmpty) return;
    final generation = ++_generation;
    final index = _chapterIndex;
    final cached = _cache[index];
    setState(() {
      _loading = cached == null;
      _error = null;
      _chapter = cached;
      _paragraphKeys.clear();
      _currentParagraph = 0;
    });
    try {
      final chapter = cached ?? await _loadChapterText(index);
      if (!mounted || generation != _generation) return;
      _cache[index] = chapter;
      _evictCache();
      var startParagraph = 0;
      if (resume && chapter.paragraphs.isNotEmpty) {
        final watch = widget.store.watched(widget.drama.id);
        if (watch != null && watch.episode == _episode.number) {
          startParagraph = watch.position.round().clamp(
            0,
            chapter.paragraphs.length - 1,
          );
        }
      }
      setState(() {
        _chapter = chapter;
        _loading = false;
        _currentParagraph = startParagraph;
      });
      _saveProgress();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _generation) return;
        if (startParagraph > 0) {
          _scrollToParagraph(startParagraph, animate: false);
        } else if (_scrollController.hasClients) {
          _scrollController.jumpTo(0);
        }
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  void _switchChapter(int index) {
    if (index < 0 || index >= _episodes.length) return;
    if (index == _chapterIndex && _chapter != null) return;
    _saveProgress();
    setState(() => _chapterIndex = index);
    _loadChapter();
  }

  /// 只保留當前章同下一章，唔畀快取無限大。
  void _evictCache() {
    _cache.removeWhere(
      (index, _) => index != _chapterIndex && index != _chapterIndex + 1,
    );
  }

  /// 背景預攞下一章入快取（失敗唔出聲，切章時再正常攞）。
  /// EPUB 全書已解析，唔使預載。
  Future<void> _preloadNext() async {
    if (_epubChapters != null) return;
    if (!_hasNext) return;
    final next = _chapterIndex + 1;
    if (_cache.containsKey(next) || _preloading.contains(next)) return;
    _preloading.add(next);
    try {
      final repository = AppScope.of(context).repository;
      await repository.ensureVerified(widget.drama.source);
      final chapter = await repository.novelText(widget.drama, _episodes[next]);
      _cache[next] = chapter;
      _evictCache();
    } catch (_) {
      // 預載失敗唔影響閱讀，切章時會再試。
    } finally {
      _preloading.remove(next);
    }
  }

  void _setCurrentParagraph(int paragraph) {
    final paragraphs = _chapter?.paragraphs ?? const <String>[];
    if (paragraph == _currentParagraph ||
        paragraph < 0 ||
        paragraph >= paragraphs.length) {
      return;
    }
    setState(() => _currentParagraph = paragraph);
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), _saveProgress);
  }

  void _saveProgress() {
    final chapter = _chapter;
    if (chapter == null || chapter.paragraphs.isEmpty) return;
    if (_episodes.isEmpty) return;
    unawaited(
      widget.store.saveWatch(
        WatchEntry(
          drama: widget.drama,
          episode: _episode.number,
          position: _currentParagraph.toDouble(),
          duration: chapter.paragraphs.length.toDouble(),
          updatedAt: DateTime.now(),
        ),
        quiet: true,
      ),
    );
  }

  void _onScroll() {
    final chapter = _chapter;
    if (chapter == null || chapter.paragraphs.isEmpty) return;
    // 讀到章尾 80%：背景預攞下一章。
    if (_scrollController.hasClients) {
      final position = _scrollController.position;
      if (position.maxScrollExtent > 0 &&
          position.pixels / position.maxScrollExtent >= 0.8) {
        unawaited(_preloadNext());
      }
    }
    final viewportTop = MediaQuery.paddingOf(context).top + kToolbarHeight;
    var current = _currentParagraph;
    for (var i = 0; i < chapter.paragraphs.length; i++) {
      final keyContext = _paragraphKeys[i]?.currentContext;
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
    if (current != _currentParagraph) _setCurrentParagraph(current);
  }

  void _scrollToParagraph(
    int paragraph, {
    bool animate = true,
    bool jumped = false,
  }) {
    final keyContext = _paragraphKeys[paragraph]?.currentContext;
    if (keyContext != null) {
      Scrollable.ensureVisible(
        keyContext,
        alignment: 0,
        duration: animate ? const Duration(milliseconds: 300) : Duration.zero,
      );
      return;
    }
    // 目標段落未建出嚟（ListView 懶載）：先按比例估算跳過去，
    // 下一幀再精準對位。
    if (jumped || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    final count = _chapter?.paragraphs.length ?? 0;
    if (count <= 0 || position.maxScrollExtent <= 0) return;
    _scrollController.jumpTo(position.maxScrollExtent * paragraph / count);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _scrollToParagraph(paragraph, animate: false, jumped: true),
    );
  }

  String _chapterLabel(Episode episode) =>
      episode.named ? zhContent(episode.title.trim()) : '第 ${episode.number} 章';

  String get _chapterTitle {
    final title = _chapter?.title.trim() ?? '';
    return title.isNotEmpty ? zhContent(title) : _chapterLabel(_episode);
  }

  void _openDrawer() {
    _scaffoldKey.currentState?.openDrawer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_drawerController.hasClients) return;
      final position = _drawerController.position;
      _drawerController.jumpTo(
        (_chapterIndex * 52).clamp(0, position.maxScrollExtent).toDouble(),
      );
    });
  }

  void _openSettings() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final theme = _theme;
          final foreground = theme.foreground;
          final muted = foreground.withValues(alpha: .65);
          TextStyle heading() => TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: muted,
          );
          return Container(
            decoration: BoxDecoration(
              color: theme.background,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(18),
              ),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${zh('字体大小')} ${_fontSize.round()}',
                      style: heading(),
                    ),
                    Row(
                      children: [
                        Text(
                          'A',
                          style: TextStyle(fontSize: 13, color: foreground),
                        ),
                        Expanded(
                          child: Slider(
                            value: _fontSize,
                            min: 14,
                            max: 26,
                            divisions: 12,
                            activeColor: foreground,
                            inactiveColor: foreground.withValues(alpha: .25),
                            onChanged: (value) {
                              setState(() => _fontSize = value);
                              setSheetState(() {});
                            },
                            onChangeEnd: (value) =>
                                unawaited(widget.store.setNovelFontSize(value)),
                          ),
                        ),
                        Text(
                          'A',
                          style: TextStyle(fontSize: 19, color: foreground),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(zh('行距'), style: heading()),
                    const SizedBox(height: 8),
                    SegmentedButton<double>(
                      segments: [
                        ButtonSegment(value: 1.6, label: Text(zh('紧凑'))),
                        ButtonSegment(value: 1.9, label: Text(zh('标准'))),
                        ButtonSegment(value: 2.2, label: Text(zh('宽松'))),
                      ],
                      selected: {_lineHeight},
                      showSelectedIcon: false,
                      style: SegmentedButton.styleFrom(
                        foregroundColor: foreground,
                        selectedForegroundColor: theme.background,
                        selectedBackgroundColor: foreground,
                        side: BorderSide(
                          color: foreground.withValues(alpha: .4),
                        ),
                      ),
                      onSelectionChanged: (selection) {
                        final value = selection.first;
                        setState(() => _lineHeight = value);
                        setSheetState(() {});
                        unawaited(widget.store.setNovelLineHeight(value));
                      },
                    ),
                    const SizedBox(height: 16),
                    Text(zh('背景主题'), style: heading()),
                    const SizedBox(height: 8),
                    Row(
                      spacing: 12,
                      children: [
                        for (var i = 0; i < _novelThemes.length; i++)
                          _themeSwatch(i, setSheetState),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _themeSwatch(int index, StateSetter setSheetState) {
    final theme = _novelThemes[index];
    final selected = index == _themeIndex;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            setState(() => _themeIndex = index);
            setSheetState(() {});
            unawaited(widget.store.setNovelTheme(index));
          },
          child: Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: theme.background,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected
                    ? const Color(0xFFE8833A)
                    : theme.foreground.withValues(alpha: .3),
                width: selected ? 2 : 1,
              ),
            ),
            child: Text(
              '字',
              style: TextStyle(fontSize: 14, color: theme.foreground),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          zh(theme.name),
          style: TextStyle(fontSize: 11, color: _theme.foreground),
        ),
      ],
    );
  }

  Widget _drawer() {
    final theme = _theme;
    final foreground = theme.foreground;
    final accent = Theme.of(context).colorScheme.primary;
    return Drawer(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: GlassSurface(
        borderRadius: const BorderRadius.horizontal(right: Radius.circular(24)),
        blurSigma: 24,
        child: Material(
          type: MaterialType.transparency,
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 16, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${zh('目录')} · ${zhContent(widget.drama.title)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: foreground,
                        ),
                      ),
                      Text(
                        zh('共 ${_episodes.length} 章'),
                        style: TextStyle(
                          fontSize: 12,
                          color: foreground.withValues(alpha: .6),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    controller: _drawerController,
                    padding: const EdgeInsets.fromLTRB(12, 2, 12, 16),
                    itemExtent: 48,
                    itemCount: _episodes.length,
                    itemBuilder: (context, index) {
                      final episode = _episodes[index];
                      final current = index == _chapterIndex;
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: current
                                ? accent.withValues(alpha: 0.22)
                                : foreground.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: current
                                  ? accent.withValues(alpha: 0.55)
                                  : foreground.withValues(alpha: 0.10),
                              width: 0.8,
                            ),
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () {
                              Navigator.of(context).pop();
                              _switchChapter(index);
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      _chapterLabel(episode),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: current
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: foreground,
                                      ),
                                    ),
                                  ),
                                  if (current)
                                    Text(
                                      zh('阅读中'),
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: accent,
                                      ),
                                    )
                                  else if (index < _chapterIndex)
                                    Text(
                                      zh('已读'),
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: foreground.withValues(alpha: .5),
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
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _chapterFooter() {
    final theme = _theme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 108),
      child: Row(
        spacing: 12,
        children: [
          Expanded(
            child: OutlinedButton(
              onPressed: _hasPrevious
                  ? () => _switchChapter(_chapterIndex - 1)
                  : null,
              style: OutlinedButton.styleFrom(
                foregroundColor: theme.foreground,
                side: BorderSide(color: theme.foreground.withValues(alpha: .4)),
              ),
              child: Text(zh('上一章')),
            ),
          ),
          Expanded(
            child: FilledButton(
              onPressed: _hasNext
                  ? () => _switchChapter(_chapterIndex + 1)
                  : null,
              style: FilledButton.styleFrom(
                backgroundColor: theme.foreground,
                foregroundColor: theme.background,
              ),
              child: Text(zh('下一章')),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    final theme = _theme;
    final foreground = theme.foreground;
    if (_loading) {
      return Center(child: CircularProgressIndicator(color: foreground));
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline_rounded,
                size: 44,
                color: foreground.withValues(alpha: .7),
              ),
              const SizedBox(height: 16),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: foreground.withValues(alpha: .7)),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: () => unawaited(_retryFromError()),
                style: FilledButton.styleFrom(
                  backgroundColor: foreground,
                  foregroundColor: theme.background,
                ),
                child: Text(zh('重试')),
              ),
            ],
          ),
        ),
      );
    }
    final paragraphs = _chapter?.paragraphs ?? const <String>[];
    return ListView.builder(
      controller: _scrollController,
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top + 58),
      itemCount: paragraphs.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(22, 12, 22, 18),
            child: Text(
              _chapterTitle,
              style: TextStyle(
                fontSize: _fontSize * 1.25,
                fontWeight: FontWeight.w700,
                height: 1.5,
                color: foreground,
              ),
            ),
          );
        }
        if (index == paragraphs.length + 1) return _chapterFooter();
        final paragraph = index - 1;
        _paragraphKeys[paragraph] ??= GlobalKey();
        return KeyedSubtree(
          key: _paragraphKeys[paragraph],
          child: Padding(
            padding: EdgeInsets.fromLTRB(22, 0, 22, _fontSize),
            child: Text(
              // 首行縮進兩字（全形空格）。正文跟全域繁簡設定顯示轉換，
              // 原文不改（zhContent 僅顯示層）。
              '　　${zhContent(paragraphs[paragraph])}',
              style: TextStyle(
                fontSize: _fontSize,
                height: _lineHeight,
                color: foreground,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _glassPillButton({
    required Widget child,
    required VoidCallback? onPressed,
    String? tooltip,
    double? width,
  }) => GlassSurface(
    borderRadius: BorderRadius.circular(999),
    blurSigma: 20,
    showShadow: false,
    child: Material(
      type: MaterialType.transparency,
      child: Tooltip(
        message: tooltip ?? '',
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(999),
          child: SizedBox(
            width: width,
            height: 38,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: width == null ? 13 : 0),
              child: Center(child: child),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _topHud() {
    final foreground = _theme.foreground;
    return Positioned(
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
              _glassPillButton(
                width: 38,
                tooltip: zh('返回'),
                onPressed: () => Navigator.of(context).maybePop(),
                child: Icon(
                  Icons.arrow_back_rounded,
                  size: 20,
                  color: foreground,
                ),
              ),
              Expanded(
                child: GlassSurface(
                  borderRadius: BorderRadius.circular(999),
                  blurSigma: 20,
                  showShadow: false,
                  child: SizedBox(
                    height: 38,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Row(
                        spacing: 8,
                        children: [
                          Expanded(
                            child: Text(
                              zhContent(widget.drama.title),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: foreground,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Text(
                            '${_chapterIndex + 1}/${_episodes.length}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: foreground.withValues(alpha: 0.68),
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              _glassPillButton(
                width: 38,
                tooltip: zh('目录'),
                onPressed: _openDrawer,
                child: Icon(Icons.list_rounded, size: 20, color: foreground),
              ),
              _glassPillButton(
                tooltip: zh('阅读设置'),
                onPressed: _openSettings,
                child: Text(
                  'Aa',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: foreground,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bottomHud() {
    final foreground = _theme.foreground;
    final primary = Theme.of(context).colorScheme.primary;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: GlassSurface(
                borderRadius: BorderRadius.circular(999),
                blurSigma: 22,
                child: Material(
                  type: MaterialType.transparency,
                  child: SizedBox(
                    height: 46,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Row(
                        spacing: 6,
                        children: [
                          TextButton(
                            onPressed: _hasPrevious
                                ? () => _switchChapter(_chapterIndex - 1)
                                : null,
                            style: TextButton.styleFrom(
                              foregroundColor: foreground,
                              textStyle: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            child: Text(zh('上一章')),
                          ),
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(999),
                              child: LinearProgressIndicator(
                                value: _bookProgress,
                                minHeight: 4,
                                backgroundColor: foreground.withValues(
                                  alpha: .18,
                                ),
                                valueColor: AlwaysStoppedAnimation(primary),
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: _hasNext
                                ? () => _switchChapter(_chapterIndex + 1)
                                : null,
                            style: TextButton.styleFrom(
                              foregroundColor: foreground,
                              textStyle: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            child: Text(zh('下一章')),
                          ),
                        ],
                      ),
                    ),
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
    final theme = _theme;
    if (_episodes.isEmpty) {
      return Scaffold(
        backgroundColor: theme.background,
        appBar: AppBar(
          backgroundColor: theme.background,
          foregroundColor: theme.foreground,
          surfaceTintColor: Colors.transparent,
          titleTextStyle: TextStyle(
            color: theme.foreground,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
          title: Text(
            zhContent(widget.drama.title),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  zh('暂时没有可阅读的章节'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.foreground),
                ),
                if (_emptyError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    zh(_emptyError!),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: theme.foreground),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton.tonal(
                  onPressed: _retryingEmpty
                      ? null
                      : () => unawaited(_retryEmpty()),
                  style: FilledButton.styleFrom(
                    backgroundColor: theme.foreground,
                    foregroundColor: theme.background,
                  ),
                  child: _retryingEmpty
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 8),
                            Text(zh('重试中…')),
                          ],
                        )
                      : Text(zh('重试')),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: theme.background,
      drawer: _drawer(),
      body: Stack(
        fit: StackFit.expand,
        children: [_body(), _topHud(), if (_chapter != null) _bottomHud()],
      ),
    );
  }
}

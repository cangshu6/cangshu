import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../novel/legado_engine.dart';
import '../../novel/local_book.dart';
import '../../novel/novel_models.dart';
import '../../novel/novel_store.dart';
import '../../novel/novel_tts.dart';
import '../../zh_script.dart';

/// 阅读主题：store.themeName 存中文名，bg/fg 成对。
class _ReaderTheme {
  const _ReaderTheme(this.name, this.background, this.foreground);
  final String name;
  final Color background;
  final Color foreground;
}

const _readerThemes = <_ReaderTheme>[
  _ReaderTheme('纸白', Color(0xFFF7F3EA), Color(0xFF2B2B2B)),
  _ReaderTheme('护眼', Color(0xFFDCE8D2), Color(0xFF2F3A2A)),
  _ReaderTheme('羊皮纸', Color(0xFFF3E9D2), Color(0xFF4A3A20)),
  _ReaderTheme('静谧暗夜', Color(0xFF1E2430), Color(0xFFC9D1D9)),
  _ReaderTheme('OLED纯黑', Color(0xFF000000), Color(0xFFBDBDBD)),
];

_ReaderTheme _themeByName(String name) {
  for (final theme in _readerThemes) {
    if (theme.name == name) return theme;
  }
  return _readerThemes[2]; // 默认羊皮纸
}

/// 仓鼠小说阅读器：在线书走 LegadoEngine，本地 txt/epub 走 local_book。
///
/// - scroll 模式上下滚动，page 模式左右翻页（按屏宽高/字号/行距估算
///   每页字数切页），store.pageMode 切换即时生效。
/// - 进度以「章内比例 0~1」存 chapterOffset，两种模式共用，恢复时
///   scroll 跳滚动位置、page 跳对应页。
/// - 听书逐句朗读（splitSentences），章完自动续下一章；退出停 TTS。
class NovelBookReaderPage extends StatefulWidget {
  const NovelBookReaderPage({
    super.key,
    required this.store,
    required this.book,
  });

  final NovelStore store;
  final NovelBook book;

  @override
  State<NovelBookReaderPage> createState() => _NovelBookReaderPageState();
}

class _NovelBookReaderPageState extends State<NovelBookReaderPage> {
  late NovelBook _book = widget.book;
  late final LegadoEngine _engine = LegadoEngine(widget.store);

  List<NovelChapterRef> _chapters = const [];
  List<NovelLocalChapter> _localChapters = const [];
  bool get _isLocal => _book.localType.isNotEmpty;

  int _chapterIndex = 0;
  List<String> _paragraphs = const [];
  bool _loadingToc = true;
  bool _loadingContent = false;
  String? _error;
  int _generation = 0;

  /// 章内进度比例 0~1（与 chapterOffset 同义）。
  double _fraction = 0;
  bool _showBars = false;
  bool _showSettings = false;

  final ScrollController _scrollController = ScrollController();
  PageController _pageController = PageController();
  int _pageIndex = 0;
  List<String> _pages = const [];
  String _pagesKey = '';
  bool _restoring = false;

  /// 正文缓存（章 index -> 原文），预加载下一章也走这里。
  final Map<int, String> _contentCache = <int, String>{};
  final Map<int, GlobalKey> _paragraphKeys = <int, GlobalKey>{};

  // ---- 听书状态 ----
  bool _ttsActive = false;
  bool _ttsPaused = false;
  List<String> _ttsSentences = const [];
  List<int> _ttsSentencePara = const [];
  int _ttsIndex = 0;
  int _ttsSpeakingIndex = -1;
  int _ttsTimerMinutes = 0; // 0 不定时，-1 本章结束停，其余为分钟数
  Timer? _ttsTimer;
  StreamSubscription<Map<String, dynamic>>? _ttsSub;

  static final Set<String> _loadedFonts = <String>{};

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStoreChanged);
    _chapterIndex = _book.chapterIndex < 0 ? 0 : _book.chapterIndex;
    _fraction = _book.chapterOffset.clamp(0.0, 1.0).toDouble();
    _loadImportedFonts();
    _ttsSub = NovelTts.instance.events.listen(_onTtsEvent);
    _loadToc();
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    _ttsTimer?.cancel();
    _ttsSub?.cancel();
    // 退出阅读器停听书（不 await，dispose 里发出去即可）。
    unawaited(NovelTts.instance.stop().catchError((_) {}));
    _saveProgress();
    _scrollController.dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  /// 导入字体注册：family 名 = importedFonts 里的 name，文件在
  /// rootDir/fonts/ 下（与音乐模块同约定）。
  Future<void> _loadImportedFonts() async {
    for (final font in widget.store.importedFonts) {
      final name = font['name'] ?? '';
      final file = font['file'] ?? '';
      if (name.isEmpty || file.isEmpty || _loadedFonts.contains(name)) {
        continue;
      }
      try {
        final bytes =
            await File('${widget.store.rootDir.path}/fonts/$file')
                .readAsBytes();
        final loader = FontLoader(name)
          ..addFont(Future.value(ByteData.sublistView(bytes)));
        await loader.load();
        _loadedFonts.add(name);
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  // ---------------- 目录与正文加载 ----------------

  Future<void> _loadToc() async {
    final generation = ++_generation;
    setState(() {
      _loadingToc = true;
      _error = null;
    });
    try {
      if (_isLocal) {
        final bytes = await File(_book.localPath).readAsBytes();
        if (_book.localType == 'epub') {
          final (title, chapters) = parseEpub(bytes);
          _localChapters = chapters;
          if (_book.name.isEmpty && title.isNotEmpty) {
            _book = _book.copyWith(name: title);
          }
        } else {
          _localChapters = parseTxt(bytes);
        }
        _chapters = [
          for (var i = 0; i < _localChapters.length; i++)
            NovelChapterRef(title: _localChapters[i].title, url: '$i'),
        ];
      } else {
        if (_book.tocUrl.isEmpty) {
          _book = await _engine.bookInfo(_book);
        }
        _chapters = await _engine.toc(_book);
      }
      if (!mounted || generation != _generation) return;
      if (_chapters.isEmpty) {
        setState(() {
          _loadingToc = false;
          _error = zh('没有找到章节目录');
        });
        return;
      }
      _chapterIndex = _chapterIndex.clamp(0, _chapters.length - 1).toInt();
      widget.store.updateBook(_book.copyWith(
        knownChapterCount: _chapters.length,
        hasUpdate: false,
        lastChapter: _chapters.last.title,
      ));
      setState(() => _loadingToc = false);
      await _loadChapter(_chapterIndex, restoreFraction: _fraction);
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loadingToc = false;
        _error = '$e';
      });
    }
  }

  Future<String> _fetchContent(int index) async {
    final cached = _contentCache[index];
    if (cached != null) return cached;
    final String text;
    if (_isLocal) {
      text = _localChapters[index].content;
    } else {
      text = await _engine.content(_book, _chapters[index]);
    }
    if (_contentCache.length > 12) _contentCache.clear();
    _contentCache[index] = text;
    return text;
  }

  Future<void> _loadChapter(int index, {double restoreFraction = 0}) async {
    if (_chapters.isEmpty) return;
    final target = index.clamp(0, _chapters.length - 1).toInt();
    final generation = ++_generation;
    setState(() {
      _chapterIndex = target;
      _loadingContent = true;
      _error = null;
      _fraction = restoreFraction.clamp(0.0, 1.0).toDouble();
      _pages = const [];
      _pagesKey = '';
      _pageIndex = 0;
    });
    try {
      final text = await _fetchContent(target);
      if (!mounted || generation != _generation) return;
      _paragraphs = _splitParagraphs(text);
      _paragraphKeys.clear();
      setState(() => _loadingContent = false);
      _restorePosition();
      _saveProgress();
      // 预加载下一章（走缓存，失败静默，真正翻到时再报）。
      if (target + 1 < _chapters.length) {
        unawaited(_fetchContent(target + 1).catchError((_) => ''));
      }
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loadingContent = false;
        _error = '$e';
      });
    }
  }

  List<String> _splitParagraphs(String text) {
    final result = <String>[];
    for (final line in text.replaceAll('\r\n', '\n').split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) result.add(trimmed);
    }
    return result;
  }

  /// 按 _fraction 恢复位置：scroll 跳滚动偏移，page 跳对应页。
  void _restorePosition() {
    _restoring = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.store.pageMode == 'page') {
        if (_pages.isNotEmpty) {
          _pageIndex =
              (_fraction * (_pages.length - 1)).round().clamp(0, _pages.length - 1).toInt();
          if (_pageController.hasClients) {
            _pageController.jumpToPage(_pageIndex);
          }
        }
      } else if (_scrollController.hasClients) {
        final max = _scrollController.position.maxScrollExtent;
        _scrollController.jumpTo(_fraction * max);
      }
      // 再等一帧让 jump 引起的通知过去，避免把恢复位置误存。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _restoring = false;
      });
    });
  }

  void _saveProgress() {
    if (_chapters.isEmpty) return;
    widget.store.updateProgress(
      _book.id,
      _chapterIndex,
      _fraction.clamp(0.0, 1.0).toDouble(),
      _chapters[_chapterIndex].title,
    );
  }

  void _goChapter(int index) {
    if (index < 0 || index >= _chapters.length) return;
    _stopTtsForChapterChange();
    _loadChapter(index);
  }

  // ---------------- 分页（page 模式） ----------------

  /// 按屏宽高、字号、行距估算每页字数，再按段落切页（长段落硬切）。
  List<String> _buildPages(Size size) {
    final store = widget.store;
    final key =
        '${size.width}x${size.height}/${store.fontSize}/${store.lineHeight}/$_chapterIndex/${_paragraphs.length}';
    if (key == _pagesKey && _pages.isNotEmpty) return _pages;
    final charsPerLine =
        ((size.width - 40) / store.fontSize).floor().clamp(8, 80).toInt();
    final linesPerPage = ((size.height - 120) /
            (store.fontSize * store.lineHeight + 6))
        .floor()
        .clamp(5, 60)
        .toInt();
    final charsPerPage = (charsPerLine * linesPerPage * 0.92).floor();
    final pages = <String>[];
    var current = StringBuffer();
    var currentLength = 0;
    void flush() {
      if (currentLength > 0) {
        pages.add(current.toString());
        current = StringBuffer();
        currentLength = 0;
      }
    }

    for (final paragraph in _paragraphs) {
      var rest = '　　$paragraph';
      while (rest.isNotEmpty) {
        final room = charsPerPage - currentLength;
        if (room <= 0) {
          flush();
          continue;
        }
        if (rest.length <= room) {
          if (currentLength > 0) current.write('\n\n');
          current.write(rest);
          currentLength += rest.length + 2;
          rest = '';
        } else if (currentLength == 0) {
          current.write(rest.substring(0, room));
          currentLength = room;
          rest = rest.substring(room);
          flush();
        } else {
          flush();
        }
      }
    }
    flush();
    if (pages.isEmpty) pages.add('');
    _pages = pages;
    _pagesKey = key;
    return pages;
  }

  // ---------------- 听书 ----------------

  int get _currentParagraph {
    if (_paragraphs.isEmpty) return 0;
    return (_fraction * (_paragraphs.length - 1))
        .round()
        .clamp(0, _paragraphs.length - 1)
        .toInt();
  }

  int get _ttsParagraph {
    if (_ttsIndex < 0 || _ttsIndex >= _ttsSentencePara.length) return -1;
    return _ttsSentencePara[_ttsIndex];
  }

  Future<void> _startTts({bool keepTimer = false}) async {
    if (_paragraphs.isEmpty) return;
    final sentences = <String>[];
    final paras = <int>[];
    for (var i = 0; i < _paragraphs.length; i++) {
      for (final sentence in splitSentences(_paragraphs[i])) {
        sentences.add(sentence);
        paras.add(i);
      }
    }
    if (sentences.isEmpty) return;
    var start = 0;
    final fromPara = _currentParagraph;
    while (start < paras.length && paras[start] < fromPara) {
      start++;
    }
    setState(() {
      _ttsActive = true;
      _ttsPaused = false;
      _ttsSentences = sentences;
      _ttsSentencePara = paras;
      _ttsIndex = start;
      _showBars = true;
    });
    if (!keepTimer) _armTtsTimer();
    await _speakCurrent();
  }

  Future<void> _speakCurrent() async {
    if (!_ttsActive || _ttsIndex >= _ttsSentences.length) return;
    try {
      _ttsSpeakingIndex = await NovelTts.instance.speak(
        _ttsSentences[_ttsIndex],
        rate: widget.store.ttsRate,
        pitch: widget.store.ttsPitch,
        title:
            '${_book.name} · ${_chapters[_chapterIndex].title}',
      );
      _followTtsParagraph();
    } on NovelTtsException catch (e) {
      _showMessage(e.message);
      setState(() {
        _ttsActive = false;
        _ttsPaused = false;
      });
    }
  }

  void _onTtsEvent(Map<String, dynamic> event) {
    if (!mounted) return;
    final type = '${event['type'] ?? ''}';
    if (type == 'action') {
      // 通知栏按钮经原生广播回来。
      final action = '${event['action'] ?? ''}';
      if (action == 'pause' && _ttsActive && !_ttsPaused) {
        setState(() => _ttsPaused = true);
      } else if (action == 'resume' && _ttsActive && _ttsPaused) {
        setState(() => _ttsPaused = false);
        unawaited(NovelTts.instance.resume().catchError((_) {}));
      } else if (action == 'stop') {
        _stopTts();
      }
      return;
    }
    if (!_ttsActive || _ttsPaused) return;
    if (type == 'done' && event['index'] == _ttsSpeakingIndex) {
      _advanceTts();
    } else if (type == 'error' && event['index'] == _ttsSpeakingIndex) {
      final message = '${event['message'] ?? ''}'.trim();
      _showMessage(message.isEmpty ? zh('听书出错，已停止') : message);
      _stopTts();
    }
    // progress / stopped 不推进：stopped 是 pause/stop 打断的回执。
  }

  Future<void> _advanceTts() async {
    if (_ttsIndex + 1 < _ttsSentences.length) {
      setState(() => _ttsIndex++);
      await _speakCurrent();
      return;
    }
    // 本章读完。
    if (_ttsTimerMinutes == -1 || _chapterIndex + 1 >= _chapters.length) {
      _stopTts();
      _showMessage(zh('听书结束'));
      return;
    }
    // 自动下一章续读：先切章加载，再从头听。
    await _loadChapter(_chapterIndex + 1);
    if (!mounted || !_ttsActive) return;
    if (_error != null || _paragraphs.isEmpty) {
      _stopTts();
      return;
    }
    _fraction = 0;
    await _startTts(keepTimer: true);
  }

  void _armTtsTimer() {
    _ttsTimer?.cancel();
    if (_ttsTimerMinutes > 0) {
      _ttsTimer = Timer(Duration(minutes: _ttsTimerMinutes), () {
        if (!mounted) return;
        _stopTts();
        _showMessage(zh('定时关闭，听书已停止'));
      });
    }
  }

  Future<void> _toggleTtsPause() async {
    try {
      if (_ttsPaused) {
        setState(() => _ttsPaused = false);
        await NovelTts.instance.resume();
      } else {
        setState(() => _ttsPaused = true);
        await NovelTts.instance.pause();
      }
    } on NovelTtsException catch (e) {
      _showMessage(e.message);
    }
  }

  void _stopTts() {
    _ttsTimer?.cancel();
    unawaited(NovelTts.instance.stop().catchError((_) {}));
    if (mounted) {
      setState(() {
        _ttsActive = false;
        _ttsPaused = false;
      });
    }
  }

  /// 手动切章时停听书（自动续读走 _advanceTts，不经过这里）。
  void _stopTtsForChapterChange() {
    if (_ttsActive) _stopTts();
  }

  void _followTtsParagraph() {
    if (widget.store.pageMode != 'scroll') return;
    final para = _ttsParagraph;
    if (para < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = _paragraphKeys[para]?.currentContext;
      if (context != null) {
        Scrollable.ensureVisible(
          context,
          alignment: 0.3,
          duration: const Duration(milliseconds: 300),
        );
      }
    });
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  // ---------------- 界面 ----------------

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final theme = _themeByName(store.themeName);
    return Scaffold(
      backgroundColor: theme.background,
      body: Stack(
        children: [
          Positioned.fill(child: _buildBody(theme)),
          // 点按区域：中央唤出/收起上下栏；page 模式左右点按翻页。
          // 只认 tap，拖动仍归滚动/翻页手势。
          Positioned.fill(
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () => _tapSide(-1),
                  ),
                ),
                Expanded(
                  flex: 4,
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () => setState(() {
                      _showBars = !_showBars;
                      if (!_showBars) _showSettings = false;
                    }),
                  ),
                ),
                Expanded(
                  flex: 3,
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () => _tapSide(1),
                  ),
                ),
              ],
            ),
          ),
          if (_showBars) _buildTopBar(theme),
          if (_showBars) _buildBottomBar(theme),
          if (_ttsActive) _buildTtsBar(theme),
        ],
      ),
    );
  }

  void _tapSide(int direction) {
    if (widget.store.pageMode != 'page' || _pages.isEmpty) {
      setState(() {
        _showBars = !_showBars;
        if (!_showBars) _showSettings = false;
      });
      return;
    }
    final target = _pageIndex + direction;
    if (target < 0) {
      if (_chapterIndex > 0) _goChapter(_chapterIndex - 1);
      return;
    }
    if (target > _pages.length) return; // 末尾哨兵页之后没有了
    if (_pageController.hasClients) {
      _pageController.animateToPage(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    }
  }

  Widget _buildBody(_ReaderTheme theme) {
    if (_loadingToc || _loadingContent) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: theme.foreground),
            const SizedBox(height: 12),
            Text(
              _loadingToc ? zh('正在加载目录…') : zh('正在加载正文…'),
              style: TextStyle(color: theme.foreground),
            ),
          ],
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 44, color: theme.foreground),
              const SizedBox(height: 12),
              Text(
                zh('加载失败'),
                style: TextStyle(
                  color: theme.foreground,
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.foreground, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Text(
                zh('多次失败可以回详情页换源再试'),
                style: TextStyle(
                  color: theme.foreground.withValues(alpha: 0.65),
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () {
                  if (_chapters.isEmpty) {
                    _loadToc();
                  } else {
                    _loadChapter(_chapterIndex,
                        restoreFraction: _fraction);
                  }
                },
                child: Text(zh('重试')),
              ),
            ],
          ),
        ),
      );
    }
    if (widget.store.pageMode == 'page') return _buildPageView(theme);
    return _buildScrollView(theme);
  }

  TextStyle _bodyStyle(_ReaderTheme theme) {
    final store = widget.store;
    return TextStyle(
      color: theme.foreground,
      fontSize: store.fontSize,
      height: store.lineHeight,
      fontFamily: store.fontName.isEmpty ? null : store.fontName,
    );
  }

  Widget _buildScrollView(_ReaderTheme theme) {
    final style = _bodyStyle(theme);
    final highlightPara = _ttsActive ? _ttsParagraph : -1;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (_restoring) return false;
        if (notification is ScrollUpdateNotification &&
            _scrollController.hasClients) {
          final max = _scrollController.position.maxScrollExtent;
          if (max > 0) {
            final value =
                (_scrollController.offset / max).clamp(0.0, 1.0).toDouble();
            if ((value - _fraction).abs() > 0.01) {
              setState(() => _fraction = value);
            } else {
              _fraction = value;
            }
          }
        }
        if (notification is ScrollEndNotification) _saveProgress();
        return false;
      },
      child: SingleChildScrollView(
        controller: _scrollController,
        padding: const EdgeInsets.fromLTRB(20, 56, 20, 72),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              zhContent(_chapters[_chapterIndex].title),
              style: style.copyWith(
                fontSize: widget.store.fontSize + 4,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 18),
            for (var i = 0; i < _paragraphs.length; i++)
              Container(
                key: _paragraphKeys.putIfAbsent(i, () => GlobalKey()),
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: i == highlightPara
                    ? BoxDecoration(
                        color: theme.foreground.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(4),
                      )
                    : null,
                child: Text(
                  '　　${zhContent(_paragraphs[i])}',
                  style: style,
                ),
              ),
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _chapterIndex > 0
                        ? () => _goChapter(_chapterIndex - 1)
                        : null,
                    child: Text(zh('上一章')),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton(
                    onPressed: _chapterIndex + 1 < _chapters.length
                        ? () => _goChapter(_chapterIndex + 1)
                        : null,
                    child: Text(zh('下一章')),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPageView(_ReaderTheme theme) {
    final size = MediaQuery.sizeOf(context);
    final pages = _buildPages(size);
    final style = _bodyStyle(theme);
    // 页数变化（切章/改字号）后把控制器对齐到当前比例对应的页。
    if (!_pageController.hasClients) {
      _pageIndex =
          (_fraction * (pages.length - 1)).round().clamp(0, pages.length - 1).toInt();
      _pageController.dispose();
      _pageController = PageController(initialPage: _pageIndex);
    }
    if (_pageController.hasClients && _pageIndex > pages.length - 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController.hasClients) {
          _pageController.jumpToPage(pages.length - 1);
        }
      });
    }
    return PageView.builder(
      controller: _pageController,
      // 多一页哨兵：滑到它自动进下一章（最后一章显示已读完）。
      itemCount: pages.length + 1,
      onPageChanged: (page) {
        if (page >= pages.length) {
          if (_chapterIndex + 1 < _chapters.length) {
            _goChapter(_chapterIndex + 1);
          } else {
            setState(() => _pageIndex = page);
          }
          return;
        }
        setState(() {
          _pageIndex = page;
          _fraction =
              pages.length <= 1 ? 0 : page / (pages.length - 1);
        });
        if (!_restoring) _saveProgress();
      },
      itemBuilder: (context, page) {
        if (page >= pages.length) {
          return Center(
            child: Text(
              _chapterIndex + 1 < _chapters.length
                  ? zh('正在进入下一章…')
                  : zh('已经是最后一章'),
              style: TextStyle(color: theme.foreground),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 56, 20, 48),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (page == 0) ...[
                Text(
                  zhContent(_chapters[_chapterIndex].title),
                  style: style.copyWith(
                    fontSize: widget.store.fontSize + 4,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 14),
              ],
              Expanded(
                child: Text(zhContent(pages[page]), style: style),
              ),
              Text(
                '${_chapterIndex + 1}/${_chapters.length} · '
                '${page + 1}/${pages.length}',
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: theme.foreground.withValues(alpha: 0.55),
                  fontSize: 12,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTopBar(_ReaderTheme theme) {
    final barColor = theme.background.withValues(alpha: 0.97);
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Material(
        color: barColor,
        child: SafeArea(
          bottom: false,
          child: Row(
            children: [
              IconButton(
                icon: Icon(Icons.arrow_back, color: theme.foreground),
                onPressed: () => Navigator.of(context).pop(),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      zhContent(_book.name),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: theme.foreground,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (_chapters.isNotEmpty)
                      Text(
                        zhContent(_chapters[_chapterIndex].title),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: theme.foreground.withValues(alpha: 0.65),
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                icon: Icon(Icons.list, color: theme.foreground),
                tooltip: zh('目录'),
                onPressed: _chapters.isEmpty ? null : _showToc,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomBar(_ReaderTheme theme) {
    final store = widget.store;
    final isNight = store.themeName == '静谧暗夜';
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Material(
        color: theme.background.withValues(alpha: 0.97),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_showSettings) _buildSettingsPanel(theme),
              Row(
                children: [
                  TextButton(
                    onPressed: _chapterIndex > 0
                        ? () => _goChapter(_chapterIndex - 1)
                        : null,
                    child: Text(zh('上一章')),
                  ),
                  Expanded(
                    child: Slider(
                      value: _fraction.clamp(0.0, 1.0).toDouble(),
                      onChanged: (value) =>
                          setState(() => _fraction = value),
                      onChangeEnd: (value) {
                        _fraction = value;
                        _restorePosition();
                        _saveProgress();
                      },
                    ),
                  ),
                  Text(
                    '${(_fraction * 100).round()}%',
                    style: TextStyle(color: theme.foreground, fontSize: 12),
                  ),
                  TextButton(
                    onPressed: _chapterIndex + 1 < _chapters.length
                        ? () => _goChapter(_chapterIndex + 1)
                        : null,
                    child: Text(zh('下一章')),
                  ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _barAction(theme, Icons.list, zh('目录'),
                      _chapters.isEmpty ? null : _showToc),
                  _barAction(
                    theme,
                    _ttsActive ? Icons.headphones : Icons.headset_outlined,
                    zh('听书'),
                    _paragraphs.isEmpty
                        ? null
                        : () {
                            if (_ttsActive) {
                              _stopTts();
                            } else {
                              _startTts();
                            }
                          },
                  ),
                  _barAction(theme, Icons.text_fields, zh('设置'), () {
                    setState(() => _showSettings = !_showSettings);
                  }),
                  _barAction(
                    theme,
                    isNight ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
                    isNight ? zh('日间') : zh('夜间'),
                    () => store.updateSettings(
                      (s) => s.themeName = isNight ? '羊皮纸' : '静谧暗夜',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _barAction(
    _ReaderTheme theme,
    IconData icon,
    String label,
    VoidCallback? onTap,
  ) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: theme.foreground, size: 22),
            const SizedBox(height: 2),
            Text(label,
                style: TextStyle(color: theme.foreground, fontSize: 12)),
          ],
        ),
      ),
    );
  }

  Widget _buildSettingsPanel(_ReaderTheme theme) {
    final store = widget.store;
    final labelStyle = TextStyle(color: theme.foreground, fontSize: 13);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(zh('字号'), style: labelStyle),
              IconButton(
                icon: Icon(Icons.remove, color: theme.foreground),
                onPressed: () => store.updateSettings(
                  (s) => s.fontSize =
                      (s.fontSize - 1).clamp(12.0, 32.0).toDouble(),
                ),
              ),
              Text('${store.fontSize.round()}', style: labelStyle),
              IconButton(
                icon: Icon(Icons.add, color: theme.foreground),
                onPressed: () => store.updateSettings(
                  (s) => s.fontSize =
                      (s.fontSize + 1).clamp(12.0, 32.0).toDouble(),
                ),
              ),
              const SizedBox(width: 12),
              Text(zh('行距'), style: labelStyle),
              Expanded(
                child: Slider(
                  value: store.lineHeight.clamp(1.2, 2.4).toDouble(),
                  min: 1.2,
                  max: 2.4,
                  divisions: 12,
                  onChanged: (value) =>
                      store.updateSettings((s) => s.lineHeight = value),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            children: [
              for (final item in _readerThemes)
                ChoiceChip(
                  label: Text(zh(item.name)),
                  selected: store.themeName == item.name,
                  backgroundColor: item.background,
                  labelStyle: TextStyle(color: item.foreground),
                  onSelected: (_) =>
                      store.updateSettings((s) => s.themeName = item.name),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(zh('翻页'), style: labelStyle),
              const SizedBox(width: 8),
              ChoiceChip(
                label: Text(zh('上下滚动')),
                selected: store.pageMode == 'scroll',
                onSelected: (_) {
                  store.updateSettings((s) => s.pageMode = 'scroll');
                  _restorePosition();
                },
              ),
              const SizedBox(width: 8),
              ChoiceChip(
                label: Text(zh('左右翻页')),
                selected: store.pageMode == 'page',
                onSelected: (_) {
                  store.updateSettings((s) => s.pageMode = 'page');
                  _pagesKey = '';
                  _restorePosition();
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(zh('字体'), style: labelStyle),
              const SizedBox(width: 8),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: Text(zh('系统默认')),
                      selected: store.fontName.isEmpty,
                      onSelected: (_) =>
                          store.updateSettings((s) => s.fontName = ''),
                    ),
                    for (final font in store.importedFonts)
                      ChoiceChip(
                        label: Text(font['name'] ?? ''),
                        selected: store.fontName == (font['name'] ?? ''),
                        onSelected: (_) => store.updateSettings(
                          (s) => s.fontName = font['name'] ?? '',
                        ),
                      ),
                    ActionChip(
                      avatar: const Icon(Icons.file_upload_outlined, size: 16),
                      label: Text(zh('导入字体')),
                      onPressed: _importFont,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  Future<void> _importFont() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['ttf', 'otf'],
      );
      if (files.isEmpty) return;
      final file = files.first;
      if (file.path == null) {
        _showMessage(zh('无法读取所选字体文件'));
        return;
      }
      final name =
          await widget.store.importFontFile(file.path!, file.name);
      await _loadImportedFonts();
      if (name.isNotEmpty) {
        widget.store.updateSettings((s) => s.fontName = name);
      }
    } catch (e) {
      _showMessage('${zh('导入字体失败')}：$e');
    }
  }

  void _showToc() {
    var reversed = false;
    final scrollController = ScrollController(
      initialScrollOffset: (_chapterIndex * 52.0).clamp(0.0, 1e9).toDouble(),
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final indices = List<int>.generate(_chapters.length, (i) => i);
            final ordered = reversed ? indices.reversed.toList() : indices;
            return SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.82,
              child: Column(
                children: [
                  ListTile(
                    title: Text(
                      '${zhContent(_book.name)} · '
                      '${zh('共')} ${_chapters.length} ${zh('章')}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: TextButton.icon(
                      icon: const Icon(Icons.swap_vert, size: 18),
                      label: Text(reversed ? zh('正序') : zh('倒序')),
                      onPressed: () =>
                          setSheetState(() => reversed = !reversed),
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: ListView.builder(
                      controller: scrollController,
                      itemExtent: 52,
                      itemCount: ordered.length,
                      itemBuilder: (context, position) {
                        final index = ordered[position];
                        final current = index == _chapterIndex;
                        return ListTile(
                          dense: true,
                          selected: current,
                          title: Text(
                            zhContent(_chapters[index].title),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: current
                                  ? FontWeight.w700
                                  : FontWeight.normal,
                            ),
                          ),
                          trailing: current
                              ? const Icon(Icons.menu_book, size: 18)
                              : null,
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            if (index != _chapterIndex) _goChapter(index);
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    ).whenComplete(scrollController.dispose);
  }

  Widget _buildTtsBar(_ReaderTheme theme) {
    final store = widget.store;
    return Positioned(
      left: 12,
      right: 12,
      bottom: _showBars ? 148 : 16,
      child: Material(
        color: theme.foreground.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.headphones, color: theme.background, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _ttsPaused
                          ? zh('听书已暂停')
                          : '${zh('正在听书')} '
                              '${_ttsIndex + 1}/${_ttsSentences.length}',
                      style: TextStyle(color: theme.background, fontSize: 13),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      _ttsPaused ? Icons.play_arrow : Icons.pause,
                      color: theme.background,
                    ),
                    tooltip: _ttsPaused ? zh('继续') : zh('暂停'),
                    onPressed: _toggleTtsPause,
                  ),
                  IconButton(
                    icon: Icon(Icons.stop, color: theme.background),
                    tooltip: zh('停止'),
                    onPressed: _stopTts,
                  ),
                ],
              ),
              Row(
                children: [
                  Text(zh('语速'),
                      style:
                          TextStyle(color: theme.background, fontSize: 12)),
                  Expanded(
                    child: Slider(
                      value: store.ttsRate.clamp(0.5, 2.0).toDouble(),
                      min: 0.5,
                      max: 2.0,
                      divisions: 15,
                      onChanged: (value) {
                        store.updateSettings((s) => s.ttsRate = value);
                        unawaited(NovelTts.instance
                            .setRate(value)
                            .catchError((_) {}));
                      },
                    ),
                  ),
                  Text(
                    '${store.ttsRate.toStringAsFixed(1)}x',
                    style: TextStyle(color: theme.background, fontSize: 12),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                children: [
                  for (final option in <(int, String)>[
                    (0, zh('不定时')),
                    (15, zh('15分钟')),
                    (30, zh('30分钟')),
                    (60, zh('60分钟')),
                    (-1, zh('本章结束')),
                  ])
                    ChoiceChip(
                      label: Text(option.$2),
                      selected: _ttsTimerMinutes == option.$1,
                      onSelected: (_) {
                        setState(() => _ttsTimerMinutes = option.$1);
                        _armTtsTimer();
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../novel/legado_engine.dart';
import '../../novel/local_book.dart';
import '../../novel/novel_models.dart';
import '../../novel/novel_store.dart';
import '../../novel/novel_tts.dart';
import '../../zh_script.dart';

/// 阅读主题：store.themeName 存内部名，label 为照 PureRead 的显示名。
class _ReaderTheme {
  const _ReaderTheme(this.name, this.label, this.background, this.foreground);
  final String name;
  final String label;
  final Color background;
  final Color foreground;
}

const _readerThemes = <_ReaderTheme>[
  _ReaderTheme('OLED纯黑', 'OLED纯黑', Color(0xFF000000), Color(0xFFBDBDBD)),
  _ReaderTheme('纸白', '米白护眼', Color(0xFFF7F3EA), Color(0xFF2B2B2B)),
  _ReaderTheme('羊皮纸', '羊皮纸感', Color(0xFFF3E9D2), Color(0xFF4A3A20)),
  _ReaderTheme('静谧暗夜', '静谧暗夜', Color(0xFF1E2430), Color(0xFFC9D1D9)),
];

_ReaderTheme _themeByName(String name, NovelStore store) {
  if (name == '自定义') {
    return _ReaderTheme(
      '自定义',
      '自定义配色',
      Color(store.customBg),
      Color(store.customFg),
    );
  }
  for (final theme in _readerThemes) {
    if (theme.name == name) return theme;
  }
  return _readerThemes[2]; // 默认羊皮纸感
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

  /// 自动阅读（滚动模式自动滚屏 / 翻页模式定时翻页）。
  bool _autoReading = false;
  Timer? _autoTimer;

  /// 页脚时钟（照 PureRead 右下角百分比+时间）。
  DateTime _now = DateTime.now();
  Timer? _clockTimer;

  bool _downloading = false;
  bool _downloadCancel = false;

  /// 书内搜索高亮词（当前章段落底色标记）。
  String _highlight = '';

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

  /// 听书会话代次：停/切章/退出即递增，迟到的 speak 回调直接丢弃。
  int _ttsSession = 0;
  bool _ttsAdvancing = false;

  static final Set<String> _loadedFonts = <String>{};

  /// 进度比例消毒：存档 NaN/Infinity 会让 Slider 断言崩。
  static double _safeFraction(double value) =>
      value.isFinite ? value.clamp(0.0, 1.0).toDouble() : 0;

  /// 设置值消毒：字号/行距等存档异常（0/NaN）会让分页除零、TextStyle 断言。
  static double _safeSetting(double value, double fallback,
          {double min = 0.1, double max = 200}) =>
      value.isFinite && value > 0
          ? value.clamp(min, max).toDouble()
          : fallback;

  String get _chapterTitleSafe =>
      _chapterIndex >= 0 && _chapterIndex < _chapters.length
          ? _chapters[_chapterIndex].title
          : '';

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStoreChanged);
    _chapterIndex = _book.chapterIndex < 0 ? 0 : _book.chapterIndex;
    _fraction = _safeFraction(_book.chapterOffset);
    _loadImportedFonts();
    _ttsSub = NovelTts.instance.events.listen(
      _onTtsEvent,
      // 事件通道异常不冒泡成未捕获异步错误。
      onError: (Object _) {},
    );
    HardwareKeyboard.instance.addHandler(_onKeyEvent);
    _clockTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
    _applyScreenSettings();
    _loadToc();
  }

  @override
  void dispose() {
    _generation++;
    _ttsSession++;
    HardwareKeyboard.instance.removeHandler(_onKeyEvent);
    _clockTimer?.cancel();
    _autoTimer?.cancel();
    // 退出阅读器恢复常亮/沉浸设置，不影响其他页面。
    unawaited(WakelockPlus.disable().catchError((_) {}));
    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)
          .catchError((_) {}),
    );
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
    if (!mounted) return;
    // store 可能在 build/layout 阶段 notify，此时 setState 会抛错，延到帧后。
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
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
        final fontFile = File('${widget.store.rootDir.path}/fonts/$file');
        if (await fontFile.length() > 32 * 1024 * 1024) continue;
        final bytes = await fontFile.readAsBytes();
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
    if (!mounted) return;
    final generation = ++_generation;
    setState(() {
      _loadingToc = true;
      _error = null;
    });
    try {
      if (_isLocal) {
        final localFile = File(_book.localPath);
        final limit =
            _book.localType == 'epub' ? maxEpubBytes : maxTxtBytes;
        if (await localFile.length() > limit) {
          throw FormatException(
            '${zh('本地书文件过大，无法打开')}'
            '（>${limit ~/ (1024 * 1024)}MB）',
          );
        }
        final bytes = await localFile.readAsBytes();
        // 解析放 isolate：大 TXT/EPUB 同步解析会卡死 UI 甚至被系统杀。
        if (_book.localType == 'epub') {
          final (title, chapters) = await compute(parseEpub, bytes);
          _localChapters = chapters;
          if (_book.name.isEmpty && title.isNotEmpty) {
            _book = _book.copyWith(name: title);
          }
        } else {
          _localChapters = await compute(parseTxt, bytes);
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
    if (index < 0 ||
        index >= _chapters.length ||
        (_isLocal && index >= _localChapters.length)) {
      throw StateError(zh('章节不存在'));
    }
    final String text;
    if (_isLocal) {
      text = _localChapters[index].content;
    } else {
      text = await _engine.content(
        _book,
        _chapters[index],
        nextChapterUrl:
            index + 1 < _chapters.length ? _chapters[index + 1].url : '',
        prevChapterUrl: index > 0 ? _chapters[index - 1].url : '',
      );
    }
    if (_contentCache.length > 12) _contentCache.clear();
    _contentCache[index] = text;
    return text;
  }

  Future<void> _loadChapter(int index, {double restoreFraction = 0}) async {
    if (!mounted || _chapters.isEmpty) return;
    final target = index.clamp(0, _chapters.length - 1).toInt();
    final generation = ++_generation;
    setState(() {
      _chapterIndex = target;
      _loadingContent = true;
      _error = null;
      _fraction = _safeFraction(restoreFraction);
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
    final normalized =
        text.contains('\r') ? text.replaceAll('\r\n', '\n') : text;
    for (final line in normalized.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      // 超长单段（整章无换行）切块：单个 Text 排几十万字会爆内存。
      if (trimmed.length <= 4000) {
        result.add(trimmed);
      } else {
        for (var i = 0; i < trimmed.length; i += 4000) {
          final end = i + 4000 > trimmed.length ? trimmed.length : i + 4000;
          result.add(trimmed.substring(i, end));
        }
      }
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
      } else if (_scrollController.hasClients &&
          _scrollController.position.hasContentDimensions) {
        final max = _scrollController.position.maxScrollExtent;
        if (max.isFinite && max > 0) {
          _scrollController.jumpTo(_safeFraction(_fraction) * max);
        }
      }
      // 再等一帧让 jump 引起的通知过去，避免把恢复位置误存。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _restoring = false;
      });
    });
  }

  void _saveProgress() {
    if (_chapters.isEmpty) return;
    try {
      final index =
          _chapterIndex.clamp(0, _chapters.length - 1).toInt();
      widget.store.updateProgress(
        _book.id,
        index,
        _safeFraction(_fraction),
        _chapters[index].title,
      );
    } catch (_) {
      // dispose/滚动回调里存进度失败不能拖垮阅读器。
    }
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
        '${size.width}x${size.height}/${store.fontSize}/${store.lineHeight}/'
        '${store.marginHorizontal}/${store.marginVertical}/'
        '${store.paragraphSpacing}/${store.letterSpacing}/'
        '${store.columnMode}/${store.firstLineIndent}/'
        '$_chapterIndex/${_paragraphs.length}';
    if (key == _pagesKey && _pages.isNotEmpty) return _pages;
    final columns = _columnCount(context);
    final fontSize = _safeSetting(store.fontSize, 18, min: 8, max: 64);
    final lineHeight = _safeSetting(store.lineHeight, 1.8, min: 0.8, max: 4);
    final letterSpacing = store.letterSpacing.isFinite
        ? store.letterSpacing.clamp(0.0, 10.0).toDouble()
        : 0.0;
    final marginH = _safeSetting(store.marginHorizontal, 20, max: 200);
    final marginV = _safeSetting(store.marginVertical, 20, max: 200);
    final paragraphSpacing = store.paragraphSpacing.isFinite
        ? store.paragraphSpacing.clamp(0.0, 100.0).toDouble()
        : 0.0;
    final usableWidth =
        (size.width - marginH * 2) / columns - (columns == 2 ? 14 : 0);
    final charsPerLine = (usableWidth / (fontSize + letterSpacing))
        .floor()
        .clamp(8, 80)
        .toInt();
    final linesPerPage =
        ((size.height - marginV * 2 - 60) /
                (fontSize * lineHeight + paragraphSpacing / 3))
            .floor()
            .clamp(5, 60)
            .toInt();
    final charsPerPage =
        (charsPerLine * linesPerPage * columns * 0.92).floor();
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
      var rest = _formatParagraph(paragraph);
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
    if (!mounted || _paragraphs.isEmpty) return;
    _ttsSession++;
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
    if (!_ttsActive ||
        _ttsIndex < 0 ||
        _ttsIndex >= _ttsSentences.length) {
      return;
    }
    final session = _ttsSession;
    try {
      final speakingIndex = await NovelTts.instance.speak(
        _ttsSentences[_ttsIndex],
        rate: widget.store.ttsRate,
        pitch: widget.store.ttsPitch,
        title: '${_book.name} · $_chapterTitleSafe',
      );
      // 等原生返回期间已退出/停听书/切章：迟到回调不许 setState。
      if (!mounted || session != _ttsSession || !_ttsActive) return;
      _ttsSpeakingIndex = speakingIndex;
      _followTtsParagraph();
    } on NovelTtsException catch (e) {
      if (!mounted || session != _ttsSession) return;
      _showMessage(e.message);
      unawaited(NovelTts.instance.stop().catchError((_) {}));
      setState(() {
        _ttsActive = false;
        _ttsPaused = false;
      });
    } catch (_) {
      if (!mounted || session != _ttsSession) return;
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
    // done 事件重复/并发到达时只推进一次，免得跳句或重复切章。
    if (_ttsAdvancing || !mounted || !_ttsActive) return;
    _ttsAdvancing = true;
    _ttsSpeakingIndex = -1;
    try {
      await _advanceTtsInner();
    } finally {
      _ttsAdvancing = false;
    }
  }

  Future<void> _advanceTtsInner() async {
    if (_ttsIndex + 1 < _ttsSentences.length) {
      if (!mounted) return;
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
    if (!mounted) return;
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
    } catch (_) {
      _showMessage(zh('听书服务未就绪'));
    }
  }

  void _stopTts() {
    _ttsSession++;
    _ttsSpeakingIndex = -1;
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
      if (!mounted) return;
      final context = _paragraphKeys[para]?.currentContext;
      if (context != null && context.mounted) {
        unawaited(
          Scrollable.ensureVisible(
            context,
            alignment: 0.3,
            duration: const Duration(milliseconds: 300),
          ).catchError((_) {}),
        );
      }
    });
  }

  /// 保持屏幕常亮 + 全屏沉浸，按设置即时生效。
  void _applyScreenSettings() {
    final store = widget.store;
    unawaited(
      (store.keepScreenOn ? WakelockPlus.enable() : WakelockPlus.disable())
          .catchError((_) {}),
    );
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        store.immersiveMode
            ? SystemUiMode.immersiveSticky
            : SystemUiMode.edgeToEdge,
      ).catchError((_) {}),
    );
  }

  /// 音量键翻页（Android）：开启时拦截音量上下键翻页/滚屏。
  bool _onKeyEvent(KeyEvent event) {
    if (!widget.store.volumeKeyTurn || event is! KeyDownEvent) return false;
    if (event.logicalKey == LogicalKeyboardKey.audioVolumeUp) {
      _tapSide(-1);
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.audioVolumeDown) {
      _tapSide(1);
      return true;
    }
    return false;
  }

  /// 自动阅读开关：滚动模式匀速滚屏（到底自动下一章），
  /// 翻页模式每 8 秒翻一页。
  void _toggleAutoReading() {
    setState(() => _autoReading = !_autoReading);
    _autoTimer?.cancel();
    if (!_autoReading) return;
    _autoTimer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (!mounted || !_autoReading) return;
      if (_loadingToc || _loadingContent || _error != null) return;
      if (widget.store.pageMode == 'page') return;
      if (!_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (!position.hasContentDimensions) return;
      final target = position.pixels + 2.2;
      if (target >= position.maxScrollExtent) {
        if (_chapterIndex + 1 < _chapters.length) {
          _goChapter(_chapterIndex + 1);
        } else {
          _toggleAutoReading();
        }
        return;
      }
      _scrollController.jumpTo(target);
    });
    if (widget.store.pageMode == 'page') {
      _autoTimer?.cancel();
      _autoTimer = Timer.periodic(const Duration(seconds: 8), (_) {
        if (!mounted || !_autoReading) return;
        if (_loadingToc || _loadingContent || _error != null) return;
        _tapSide(1);
      });
    }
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
    final theme = _themeByName(store.themeName, store);
    return Scaffold(
      backgroundColor: theme.background,
      body: Stack(
        children: [
          // 点按区域：中央唤出/收起上下栏，左右点按翻页/滚屏。
          // 必须包住正文而不是盖一层在上面：盖层会抢先赢下点击
          // 手势竞技场，章末上一章/下一章按钮点了没反应。包住时
          // 深层按钮先入场、优先获胜；拖动仍归滚动/翻页手势。
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTapUp: (details) {
                final width = MediaQuery.sizeOf(context).width;
                final x = details.globalPosition.dx;
                if (x < width * 0.3) {
                  _tapSide(-1);
                } else if (x > width * 0.7) {
                  _tapSide(1);
                } else {
                  setState(() => _showBars = !_showBars);
                }
              },
              child: store.safeAreaPadding
                  ? SafeArea(child: _buildBody(theme))
                  : _buildBody(theme),
            ),
          ),
          if (!_showBars && _error == null && !_loadingToc)
            _buildFooterInfo(theme),
          if (_showBars) _buildTopBar(theme),
          if (_showBars) _buildBottomBar(theme),
          if (_ttsActive) _buildTtsBar(theme),
        ],
      ),
    );
  }

  void _tapSide(int direction) {
    if (widget.store.pageMode != 'page' || _pages.isEmpty) {
      // 滚动模式左右点按滚一屏；菜单开着时先收菜单。
      if (_showBars) {
        setState(() => _showBars = false);
        return;
      }
      if (_scrollController.hasClients &&
          _scrollController.position.hasContentDimensions) {
        final position = _scrollController.position;
        final target = (position.pixels +
                direction * position.viewportDimension * 0.9)
            .clamp(0.0, position.maxScrollExtent)
            .toDouble();
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOut,
        );
      }
      return;
    }
    // _pageIndex 可能因改字号后页数变少而过期，先钳制再算目标页，
    // 免得 animateToPage 跳到不存在的页。
    final current = _pageIndex.clamp(0, _pages.length).toInt();
    final target = current + direction;
    if (target < 0) {
      if (_chapterIndex > 0) _goChapter(_chapterIndex - 1);
      return;
    }
    if (target > _pages.length) return; // 末尾哨兵页之后没有了
    if (_pageController.hasClients) {
      if (widget.store.pageTurnMode == 'none') {
        _pageController.jumpToPage(target);
      } else {
        _pageController.animateToPage(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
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
      fontSize: _safeSetting(store.fontSize, 18, min: 8, max: 64),
      height: _safeSetting(store.lineHeight, 1.8, min: 0.8, max: 4),
      letterSpacing: store.letterSpacing.isFinite
          ? store.letterSpacing.clamp(0.0, 10.0).toDouble()
          : 0.0,
      fontWeight: switch (store.fontWeightName) {
        '细' => FontWeight.w300,
        '中' => FontWeight.w500,
        '粗' => FontWeight.w700,
        _ => FontWeight.w400,
      },
      fontFamily: store.fontName.isEmpty ? null : store.fontName,
    );
  }

  /// 段落排版（照 PureRead）：段首双字缩进、中英文混排微距、
  /// 行尾标点避头尾（关闭标点前加词连接符，不落行首）。
  String _formatParagraph(String text) {
    final store = widget.store;
    var result = zhContent(text);
    if (store.mixedSpacing) {
      result = result
          .replaceAllMapped(
            RegExp(r'([\u4e00-\u9fff])([A-Za-z0-9])'),
            (m) => '${m[1]}\u2009${m[2]}',
          )
          .replaceAllMapped(
            RegExp(r'([A-Za-z0-9])([\u4e00-\u9fff])'),
            (m) => '${m[1]}\u2009${m[2]}',
          );
    }
    if (store.punctuationRules) {
      result = result.replaceAllMapped(
        RegExp(r'([，。、；：？！…—·」』】》”’%])'),
        (m) => '\u2060${m[1]}',
      );
    }
    return store.firstLineIndent ? '　　$result' : result;
  }

  /// 页脚信息（照 PureRead）：左 页码/总页，右 进度% + 时间。
  Widget _buildFooterInfo(_ReaderTheme theme) {
    final store = widget.store;
    final totalPages = store.pageMode == 'page' && _pages.isNotEmpty
        ? _pages.length
        : _estimatedPages();
    final page = store.pageMode == 'page'
        ? (_pageIndex + 1).clamp(1, totalPages)
        : (_fraction * totalPages).ceil().clamp(1, totalPages);
    final clock =
        '${_now.hour.toString().padLeft(2, '0')}:${_now.minute.toString().padLeft(2, '0')}';
    final style = TextStyle(
      color: theme.foreground.withValues(alpha: 0.55),
      fontSize: 12,
    );
    return Positioned(
      left: 16,
      right: 16,
      bottom: 6,
      child: SafeArea(
        top: false,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('$page / $totalPages', style: style),
            Text(
              '${(_fraction * 100).toStringAsFixed(1)}%  $clock',
              style: style,
            ),
          ],
        ),
      ),
    );
  }

  int _estimatedPages() {
    final chars = _paragraphs.fold<int>(0, (sum, p) => sum + p.length);
    final fontSize = _safeSetting(widget.store.fontSize, 18, min: 8, max: 64);
    final perPage = (fontSize * 45).round().clamp(200, 2000);
    return (chars / perPage).ceil().clamp(1, 9999);
  }

  Widget _buildScrollView(_ReaderTheme theme) {
    final store = widget.store;
    final style = _bodyStyle(theme);
    final highlightPara = _ttsActive ? _ttsParagraph : -1;
    final columns = _columnCount(context);
    Widget paragraph(int i) {
      final hit = _highlight.isNotEmpty &&
          _paragraphs[i].contains(_highlight);
      return Container(
        key: _paragraphKeys.putIfAbsent(i, () => GlobalKey()),
        margin: EdgeInsets.only(bottom: store.paragraphSpacing),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: i == highlightPara || hit
            ? BoxDecoration(
                color: theme.foreground.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(4),
              )
            : null,
        child: Text(_formatParagraph(_paragraphs[i]), style: style),
      );
    }

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 页眉：书名 · 章名（照 PureRead 小字页眉，不重复大标题）。
        Text(
          '${zhContent(_book.name)} · '
          '${zhContent(_chapterTitleSafe)}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: theme.foreground.withValues(alpha: 0.55),
            fontSize: 13,
          ),
        ),
        const SizedBox(height: 18),
        if (columns == 2)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < (_paragraphs.length + 1) ~/ 2; i++)
                      paragraph(i),
                  ],
                ),
              ),
              const SizedBox(width: 28),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = (_paragraphs.length + 1) ~/ 2;
                        i < _paragraphs.length;
                        i++)
                      paragraph(i),
                  ],
                ),
              ),
            ],
          )
        else
          for (var i = 0; i < _paragraphs.length; i++) paragraph(i),
        const SizedBox(height: 28),
        // 章末上一章/下一章（照 PureRead 胶囊按钮）。
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            OutlinedButton(
              onPressed: _chapterIndex > 0
                  ? () => _goChapter(_chapterIndex - 1)
                  : null,
              style: OutlinedButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 36, vertical: 14),
                shape: const StadiumBorder(),
              ),
              child: Text(zh('上一章')),
            ),
            const SizedBox(width: 20),
            FilledButton.tonal(
              onPressed: _chapterIndex + 1 < _chapters.length
                  ? () => _goChapter(_chapterIndex + 1)
                  : null,
              style: FilledButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 36, vertical: 14),
                shape: const StadiumBorder(),
              ),
              child: Text(zh('下一章')),
            ),
          ],
        ),
        const SizedBox(height: 12),
      ],
    );
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (_restoring) return false;
        if (notification is ScrollUpdateNotification &&
            _scrollController.hasClients &&
            _scrollController.position.hasContentDimensions) {
          final max = _scrollController.position.maxScrollExtent;
          if (max > 0 && max.isFinite) {
            final value =
                (_scrollController.offset / max).clamp(0.0, 1.0).toDouble();
            final changed = (value - _fraction).abs() > 0.01;
            _fraction = value;
            if (changed && mounted) {
              // 通知可能在 layout 阶段派发，此时 setState 会抛错。
              if (WidgetsBinding.instance.schedulerPhase ==
                  SchedulerPhase.persistentCallbacks) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) setState(() {});
                });
              } else {
                setState(() {});
              }
            }
          }
        }
        if (notification is ScrollEndNotification) _saveProgress();
        return false;
      },
      child: SingleChildScrollView(
        controller: _scrollController,
        padding: EdgeInsets.fromLTRB(
          store.marginHorizontal,
          store.marginVertical + 12,
          store.marginHorizontal,
          store.marginVertical + 36,
        ),
        child: content,
      ),
    );
  }

  /// 分栏数：自动按屏宽（>=700 双栏），单/双栏手动。
  int _columnCount(BuildContext context) {
    return switch (widget.store.columnMode) {
      'single' => 1,
      'double' => 2,
      _ => MediaQuery.sizeOf(context).width >= 700 ? 2 : 1,
    };
  }

  Widget _buildPageView(_ReaderTheme theme) {
    final store = widget.store;
    final size = MediaQuery.sizeOf(context);
    final pages = _buildPages(size);
    final style = _bodyStyle(theme);
    // 不在 build 里 dispose/重建 PageController：旧页的
    // AnimatedBuilder 还订阅着它，build 阶段 dispose 会触发
    // 「used after dispose / setState during build」。
    // 切章/改模式的对齐由 _restorePosition 在帧后 jumpToPage 完成；
    // 这里只兜底页码越界（改字号后页数变少）。
    if (_pageIndex > pages.length - 1 || _pageIndex < 0) {
      final target = _pageIndex.clamp(0, pages.length - 1).toInt();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController.hasClients) {
          _pageIndex = target;
          _pageController.jumpToPage(target);
        }
      });
    }
    Widget pageContent(int page) {
      final text = pages[page];
      final columns = _columnCount(context);
      Widget body;
      if (columns == 2 && text.length > 40) {
        final mid = text.length ~/ 2;
        final split = text.indexOf('\n', mid);
        final cut = split < 0 ? mid : split;
        body = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: Text(text.substring(0, cut), style: style)),
            const SizedBox(width: 28),
            Expanded(
              child: Text(
                text.substring(cut).trimLeft(),
                style: style,
              ),
            ),
          ],
        );
      } else {
        body = Text(text, style: style);
      }
      return Container(
        color: theme.background,
        padding: EdgeInsets.fromLTRB(
          store.marginHorizontal,
          store.marginVertical + 12,
          store.marginHorizontal,
          store.marginVertical + 36,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${zhContent(_book.name)} · '
              '${zhContent(_chapterTitleSafe)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.foreground.withValues(alpha: 0.55),
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 18),
            Expanded(child: body),
          ],
        ),
      );
    }

    return PageView.builder(
      controller: _pageController,
      // 无动画模式禁止滑动翻页（点按/音量键跳页）。
      physics: store.pageTurnMode == 'none'
          ? const NeverScrollableScrollPhysics()
          : null,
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
        final content = pageContent(page);
        // 覆盖/仿真翻页：按页面偏移做变换（平移为默认滑动）。
        if (store.pageTurnMode != 'cover' &&
            store.pageTurnMode != 'simulation') {
          return content;
        }
        return AnimatedBuilder(
          animation: _pageController,
          builder: (context, child) {
            var offset = 0.0;
            if (_pageController.hasClients &&
                _pageController.position.hasContentDimensions) {
              offset = (_pageController.page ?? page.toDouble()) - page;
            }
            if (offset == 0) return child!;
            if (store.pageTurnMode == 'simulation') {
              // 仿真：绕左边缘翻折（rotateY + 透视）。
              final angle = offset.clamp(-1.0, 1.0) * 1.1;
              return Transform(
                alignment: Alignment.centerLeft,
                transform: Matrix4.identity()
                  ..setEntry(3, 2, 0.0012)
                  ..rotateY(angle),
                child: child,
              );
            }
            // 覆盖：新页盖在旧页上滑入，带阴影与轻微缩放。
            final t = offset.clamp(-1.0, 1.0).abs();
            return Transform.translate(
              offset: Offset(offset * 24, 0),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.25 * t),
                      blurRadius: 18,
                      offset: const Offset(-6, 0),
                    ),
                  ],
                ),
                child: child,
              ),
            );
          },
          child: content,
        );
      },
    );
  }

  /// 顶栏（照 PureRead）：返回/换源/下载/搜索/书签/全屏/隐藏。
  Widget _buildTopBar(_ReaderTheme theme) {
    Widget action(IconData icon, String tip, VoidCallback? onTap) {
      return IconButton(
        icon: Icon(icon, color: theme.foreground),
        tooltip: zh(tip),
        onPressed: onTap,
      );
    }

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Material(
        color: theme.background.withValues(alpha: 0.97),
        elevation: 2,
        child: SafeArea(
          bottom: false,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              action(Icons.arrow_back, '返回',
                  () => Navigator.of(context).pop()),
              action(Icons.swap_horiz, '换源',
                  _isLocal ? null : _changeSource),
              action(
                Icons.download_outlined,
                '下载',
                _isLocal || _chapters.isEmpty ? null : _downloadChapters,
              ),
              action(Icons.search, '搜索',
                  _paragraphs.isEmpty ? null : _showBookSearch),
              action(Icons.bookmark_border, '书签', _showBookmarks),
              action(
                widget.store.immersiveMode
                    ? Icons.fullscreen_exit
                    : Icons.fullscreen,
                '全屏',
                () {
                  widget.store.updateSettings(
                    (s) => s.immersiveMode = !s.immersiveMode,
                  );
                  _applyScreenSettings();
                  setState(() => _showBars = false);
                },
              ),
              action(Icons.visibility_off_outlined, '隐藏',
                  () => setState(() => _showBars = false)),
            ],
          ),
        ),
      ),
    );
  }

  /// 底栏（照 PureRead）：上一章+进度条+下一章，
  /// 目录/夜间/听书/自动/书签/设置六钮。
  Widget _buildBottomBar(_ReaderTheme theme) {
    final store = widget.store;
    final isNight = store.themeName == '静谧暗夜' || store.themeName == 'OLED纯黑';
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Material(
        color: theme.background.withValues(alpha: 0.97),
        elevation: 2,
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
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
                      value: _safeFraction(_fraction),
                      onChanged: (value) =>
                          setState(() => _fraction = value),
                      onChangeEnd: (value) {
                        _fraction = value;
                        _restorePosition();
                        _saveProgress();
                      },
                    ),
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
                    isNight
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                    zh('夜间'),
                    () => store.updateSettings(
                      (s) => s.themeName = isNight ? '羊皮纸' : '静谧暗夜',
                    ),
                  ),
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
                  _barAction(
                    theme,
                    _autoReading
                        ? Icons.pause_circle_outline
                        : Icons.menu_book_outlined,
                    zh('自动'),
                    _paragraphs.isEmpty ? null : _toggleAutoReading,
                  ),
                  _barAction(theme, Icons.bookmark_add_outlined, zh('书签'),
                      _showBookmarks),
                  _barAction(theme, Icons.tune, zh('设置'),
                      () => _showReaderSettings(theme)),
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

  /// 排版与主题设置弹窗（照 PureRead 截图，全部真接 store）。
  void _showReaderSettings(_ReaderTheme theme) {
    final store = widget.store;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      builder: (sheetContext) {
        return ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final current = _themeByName(store.themeName, store);
            Widget sliderRow(
              String label,
              double value,
              double min,
              double max,
              String display,
              void Function(double) onChanged,
            ) {
              return Row(
                children: [
                  SizedBox(width: 72, child: Text(zh(label))),
                  Expanded(
                    child: Slider(
                      value: value.clamp(min, max).toDouble(),
                      min: min,
                      max: max,
                      onChanged: (v) =>
                          store.updateSettings((_) {
                            onChanged(v);
                          }),
                    ),
                  ),
                  SizedBox(
                    width: 44,
                    child: Text(display, textAlign: TextAlign.right),
                  ),
                ],
              );
            }

            Widget segmented(
              String label,
              List<(String, String)> options,
              String selected,
              void Function(String) onPick,
            ) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    if (label.isNotEmpty)
                      SizedBox(width: 72, child: Text(zh(label))),
                    Expanded(
                      child: SegmentedButton<String>(
                        segments: [
                          for (final option in options)
                            ButtonSegment(
                              value: option.$1,
                              label: Text(
                                zh(option.$2),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        selected: {selected},
                        showSelectedIcon: false,
                        onSelectionChanged: (values) =>
                            store.updateSettings((_) {
                              onPick(values.first);
                            }),
                      ),
                    ),
                  ],
                ),
              );
            }

            Widget toggle(String label, bool value, void Function(bool) set) {
              return SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(zh(label)),
                value: value,
                onChanged: (v) {
                  store.updateSettings((_) {
                    set(v);
                  });
                  _applyScreenSettings();
                },
              );
            }

            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.88,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              zh('排版与主题设置'),
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () =>
                                Navigator.of(sheetContext).pop(),
                          ),
                        ],
                      ),
                      Text(zh('阅读主题')),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          for (final item in _readerThemes)
                            ChoiceChip(
                              avatar: CircleAvatar(
                                backgroundColor: item.background,
                                radius: 9,
                              ),
                              label: Text(zh(item.label)),
                              selected: store.themeName == item.name,
                              onSelected: (_) => store.updateSettings(
                                (s) => s.themeName = item.name,
                              ),
                            ),
                          ChoiceChip(
                            avatar: const Icon(Icons.palette_outlined,
                                size: 18),
                            label: Text(zh('自定义配色')),
                            selected: store.themeName == '自定义',
                            onSelected: (_) => _showCustomColors(current),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      sliderRow('字号', store.fontSize, 12, 32,
                          '${store.fontSize.round()}',
                          (v) => store.fontSize = v),
                      sliderRow('行高倍率', store.lineHeight, 1.2, 2.4,
                          store.lineHeight.toStringAsFixed(2),
                          (v) => store.lineHeight = v),
                      sliderRow('段间距', store.paragraphSpacing, 0, 32,
                          '${store.paragraphSpacing.round()}',
                          (v) => store.paragraphSpacing = v),
                      sliderRow('字间距', store.letterSpacing, 0, 2,
                          store.letterSpacing.toStringAsFixed(1),
                          (v) => store.letterSpacing = v),
                      sliderRow('左右边距', store.marginHorizontal, 8, 48,
                          '${store.marginHorizontal.round()}',
                          (v) => store.marginHorizontal = v),
                      sliderRow('上下边距', store.marginVertical, 8, 56,
                          '${store.marginVertical.round()}',
                          (v) => store.marginVertical = v),
                      segmented(
                        '字重',
                        const [
                          ('细', '细'),
                          ('标准', '标准'),
                          ('中', '中'),
                          ('粗', '粗'),
                        ],
                        store.fontWeightName,
                        (v) => store.fontWeightName = v,
                      ),
                      segmented(
                        '分栏布局',
                        const [
                          ('auto', '自动'),
                          ('single', '单栏'),
                          ('double', '双栏'),
                        ],
                        store.columnMode,
                        (v) => store.columnMode = v,
                      ),
                      const SizedBox(height: 6),
                      Text(zh('翻页模式')),
                      segmented(
                        '',
                        const [
                          ('none', '无'),
                          ('slide', '平移'),
                          ('cover', '覆盖'),
                          ('simulation', '仿真'),
                          ('scroll', '滚动'),
                        ],
                        store.pageTurnMode,
                        (v) {
                          store.pageTurnMode = v;
                          store.pageMode = v == 'scroll' ? 'scroll' : 'page';
                          _pagesKey = '';
                          _restorePosition();
                        },
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${zh('当前字体')}：'
                              '${store.fontName.isEmpty ? zh('系统默认') : store.fontName}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.text_fields, size: 18),
                            label: Text(zh('导入 .ttf/.otf')),
                            onPressed: _importFont,
                          ),
                        ],
                      ),
                      if (store.importedFonts.isNotEmpty)
                        Wrap(
                          spacing: 8,
                          children: [
                            ChoiceChip(
                              label: Text(zh('系统默认')),
                              selected: store.fontName.isEmpty,
                              onSelected: (_) => store.updateSettings(
                                (s) => s.fontName = '',
                              ),
                            ),
                            for (final font in store.importedFonts)
                              ChoiceChip(
                                label: Text(font['name'] ?? ''),
                                selected:
                                    store.fontName == (font['name'] ?? ''),
                                onSelected: (_) => store.updateSettings(
                                  (s) => s.fontName = font['name'] ?? '',
                                ),
                              ),
                          ],
                        ),
                      toggle('段首双字缩进', store.firstLineIndent,
                          (v) => store.firstLineIndent = v),
                      toggle('中文行尾标点避头尾禁则', store.punctuationRules,
                          (v) => store.punctuationRules = v),
                      toggle('中英文与数字混排微距', store.mixedSpacing,
                          (v) => store.mixedSpacing = v),
                      toggle('音量键翻页（Android）', store.volumeKeyTurn,
                          (v) => store.volumeKeyTurn = v),
                      toggle('阅读时保持屏幕常亮', store.keepScreenOn,
                          (v) => store.keepScreenOn = v),
                      toggle('全面屏安全区边距', store.safeAreaPadding,
                          (v) => store.safeAreaPadding = v),
                      toggle('全屏沉浸模式（F11）', store.immersiveMode,
                          (v) => store.immersiveMode = v),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// 自定义配色：背景/文字色板点选，即时生效。
  void _showCustomColors(_ReaderTheme current) {
    final store = widget.store;
    const backgrounds = <int>[
      0xFFF7F3EA, 0xFFF3E9D2, 0xFFDCE8D2, 0xFFE8EEF5, 0xFFF5E6E0,
      0xFF1E2430, 0xFF000000, 0xFF2B2118,
    ];
    const foregrounds = <int>[
      0xFF2B2B2B, 0xFF4A3A20, 0xFF2F3A2A, 0xFF333F50, 0xFF5A2E2E,
      0xFFC9D1D9, 0xFFBDBDBD, 0xFFE8DCC8,
    ];
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            Widget swatches(
              String label,
              List<int> colors,
              int selected,
              void Function(int) pick,
            ) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(zh(label)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 12,
                    children: [
                      for (final color in colors)
                        InkWell(
                          onTap: () => store.updateSettings((s) {
                            pick(color);
                            s.themeName = '自定义';
                          }),
                          customBorder: const CircleBorder(),
                          child: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: Color(color),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: selected == color
                                    ? Theme.of(context).colorScheme.primary
                                    : Colors.grey.withValues(alpha: 0.5),
                                width: selected == color ? 3 : 1,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                ],
              );
            }

            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zh('自定义配色'),
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 16),
                    swatches('背景色', backgrounds, store.customBg,
                        (c) => store.customBg = c),
                    swatches('文字色', foregrounds, store.customFg,
                        (c) => store.customFg = c),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Color(store.customBg),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        zh('预览：仓鼠小说，夜读正好。'),
                        style: TextStyle(color: Color(store.customFg)),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// 书签弹窗（照 PureRead）：书签(N)、可选备注+添加书签、列表跳转删除。
  void _showBookmarks() {
    final store = widget.store;
    final noteController = TextEditingController();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        return ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final marks = store.bookmarksOf(_book.id);
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.82,
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${zh('书签')} (${marks.length})',
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () =>
                                Navigator.of(sheetContext).pop(),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: noteController,
                              decoration: InputDecoration(
                                hintText: zh('可选备注...'),
                                border: const OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          FilledButton.icon(
                            icon: const Icon(Icons.bookmark_add_outlined),
                            label: Text(zh('添加书签')),
                            onPressed: _chapters.isEmpty
                                ? null
                                : () {
                                    final para = _paragraphs.isEmpty
                                        ? 0
                                        : _currentParagraph.clamp(
                                            0, _paragraphs.length - 1);
                                    final excerpt = _paragraphs.isEmpty
                                        ? ''
                                        : _paragraphs[para];
                                    store.addBookmark(
                                      NovelBookmark(
                                        id: '${DateTime.now().millisecondsSinceEpoch}',
                                        bookId: _book.id,
                                        bookName: _book.name,
                                        chapterIndex: _chapterIndex,
                                        chapterTitle: _chapterTitleSafe,
                                        offset: _fraction,
                                        note: noteController.text.trim(),
                                        excerpt: excerpt.length > 60
                                            ? excerpt.substring(0, 60)
                                            : excerpt,
                                        createdAt: DateTime.now()
                                            .millisecondsSinceEpoch,
                                      ),
                                    );
                                    noteController.clear();
                                  },
                          ),
                        ],
                      ),
                      const Divider(height: 28),
                      if (marks.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 48),
                          child: Center(child: Text(zh('暂无书签'))),
                        )
                      else
                        Flexible(
                          child: ListView.builder(
                            shrinkWrap: true,
                            itemCount: marks.length,
                            itemBuilder: (context, index) {
                              final mark = marks[index];
                              return ListTile(
                                leading: const Icon(Icons.bookmark),
                                title: Text(
                                  zhContent(
                                    mark.note.isEmpty
                                        ? mark.chapterTitle
                                        : mark.note,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  zhContent(
                                    '${mark.chapterTitle}'
                                    '${mark.excerpt.isEmpty ? '' : ' · ${mark.excerpt}'}',
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: IconButton(
                                  icon: const Icon(Icons.delete_outline),
                                  tooltip: zh('删除书签'),
                                  onPressed: () =>
                                      store.deleteBookmark(mark.id),
                                ),
                                onTap: () {
                                  Navigator.of(sheetContext).pop();
                                  _loadChapter(
                                    mark.chapterIndex,
                                    restoreFraction: mark.offset,
                                  );
                                },
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() {
      // 等退出动画结束再释放，免得 TextField 还在用已 dispose 的 controller。
      Future<void>.delayed(
        const Duration(milliseconds: 400),
        noteController.dispose,
      );
    });
  }

  /// 书内搜索：全书逐章查找，结果点选跳转并高亮。
  Future<void> _showBookSearch() async {
    final controller = TextEditingController(text: _highlight);
    final keyword = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh('书内搜索')),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: zh('输入关键词')),
          onSubmitted: (value) =>
              Navigator.of(dialogContext).pop(value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: Text(zh('搜索')),
          ),
        ],
      ),
    );
    Future<void>.delayed(
      const Duration(milliseconds: 400),
      controller.dispose,
    );
    if (keyword == null || keyword.isEmpty || !mounted) return;
    setState(() => _highlight = keyword);
    final results = <(int, String)>[];
    var cancelled = false;
    if (!mounted) return;
    // 记住进度弹窗自己的 context：用户按系统返回先关掉弹窗后，
    // 不能再 Navigator.pop()，那会把阅读器本身关掉。
    BuildContext? progressContext;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        progressContext = dialogContext;
        return AlertDialog(
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Expanded(child: Text(zh('正在全书搜索…'))),
            TextButton(
              onPressed: () {
                cancelled = true;
                Navigator.of(dialogContext).pop();
              },
              child: Text(zh('取消')),
            ),
          ],
        ),
        );
      },
    );
    for (var i = 0;
        i < _chapters.length && !cancelled && mounted;
        i++) {
      try {
        final text = await _fetchContent(i);
        final at = text.indexOf(keyword);
        if (at >= 0) {
          final start = (at - 20).clamp(0, text.length);
          final end = (at + keyword.length + 30).clamp(0, text.length);
          results.add((i, text.substring(start, end).replaceAll('\n', ' ')));
          if (results.length >= 100) break;
        }
      } catch (_) {}
    }
    if (!mounted) return;
    if (!cancelled &&
        progressContext != null &&
        progressContext!.mounted) {
      Navigator.of(progressContext!).pop();
    }
    if (results.isEmpty) {
      _showMessage(zh('全书没有找到这个词'));
      return;
    }
    final picked = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.75,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(
                  '${zh('搜索结果')} ${results.length}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: results.length,
                  itemBuilder: (context, index) {
                    final (chapter, excerpt) = results[index];
                    return ListTile(
                      title: Text(
                        zhContent(chapter >= 0 && chapter < _chapters.length
                            ? _chapters[chapter].title
                            : ''),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        zhContent(excerpt),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () =>
                          Navigator.of(sheetContext).pop(chapter),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked != null && mounted) _loadChapter(picked);
  }

  /// 下载：缓存当前章起后续 50 章（可取消），离线可读。
  Future<void> _downloadChapters() async {
    if (_downloading || _chapters.isEmpty) return;
    final end = (_chapterIndex + 50).clamp(0, _chapters.length);
    var done = 0;
    var failed = 0;
    _downloading = true;
    _downloadCancel = false;
    final progress = ValueNotifier<int>(0);
    BuildContext? progressContext;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        progressContext = dialogContext;
        return AlertDialog(
        title: Text(zh('下载章节')),
        content: ValueListenableBuilder<int>(
          valueListenable: progress,
          builder: (context, value, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LinearProgressIndicator(
                value: end == _chapterIndex
                    ? 1
                    : value / (end - _chapterIndex),
              ),
              const SizedBox(height: 12),
              Text('$value / ${end - _chapterIndex}'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              _downloadCancel = true;
              Navigator.of(dialogContext).pop();
            },
            child: Text(zh('取消')),
          ),
        ],
        );
      },
    );
    for (var i = _chapterIndex;
        i < end && !_downloadCancel && mounted;
        i++) {
      try {
        await _fetchContent(i);
        done++;
      } catch (_) {
        failed++;
      }
      progress.value = done + failed;
    }
    _downloading = false;
    if (!mounted) {
      Future<void>.delayed(
        const Duration(milliseconds: 400),
        progress.dispose,
      );
      return;
    }
    // 弹窗已被系统返回关掉时不再 pop，免得误关阅读器。
    if (!_downloadCancel &&
        progressContext != null &&
        progressContext!.mounted) {
      Navigator.of(progressContext!).pop();
    }
    Future<void>.delayed(
      const Duration(milliseconds: 400),
      progress.dispose,
    );
    _showMessage(
      '${zh('已下载')} $done ${zh('章')}'
      '${failed > 0 ? '，$failed ${zh('章失败')}' : ''}',
    );
  }

  /// 换源：多源搜同书名，点选后换来源续读当前章。
  Future<void> _changeSource() async {
    BuildContext? progressContext;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        progressContext = dialogContext;
        return AlertDialog(
          content: Row(
            children: [
              const CircularProgressIndicator(),
              const SizedBox(width: 16),
              Text(zh('正在其他书源搜索…')),
            ],
          ),
        );
      },
    );
    void closeProgress() {
      // 弹窗已被系统返回关掉时不再 pop，免得误关阅读器。
      if (progressContext != null && progressContext!.mounted) {
        Navigator.of(progressContext!).pop();
      }
    }

    List<NovelBook> results;
    try {
      results = await _engine.searchAll(_book.name);
    } catch (error) {
      if (!mounted) return;
      closeProgress();
      _showMessage('${zh('换源搜索失败')}：$error');
      return;
    }
    if (!mounted) return;
    closeProgress();
    final candidates =
        results.where((book) => book.sourceId != _book.sourceId).toList();
    if (candidates.isEmpty) {
      _showMessage(zh('其他书源没有搜到这本书'));
      return;
    }
    final picked = await showModalBottomSheet<NovelBook>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.7,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(
                  zh('选择书源'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text('${zh('共')} ${candidates.length} ${zh('个来源')}'),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: candidates.length,
                  itemBuilder: (context, index) {
                    final candidate = candidates[index];
                    return ListTile(
                      title: Text(
                        zhContent(
                          candidate.sourceName.isEmpty
                              ? candidate.name
                              : candidate.sourceName,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        zhContent(
                          [
                            if (candidate.author.isNotEmpty)
                              candidate.author,
                            if (candidate.lastChapter.isNotEmpty)
                              '${zh('最新')}：${candidate.lastChapter}',
                          ].join(' · '),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.of(sheetContext).pop(candidate),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final oldId = _book.id;
    final wasOnShelf = widget.store.isOnShelf(oldId);
    final keepChapter = _chapterIndex;
    final keepFraction = _fraction;
    _book = NovelBook(
      id: NovelBook.makeId(
        sourceId: picked.sourceId,
        bookUrl: picked.bookUrl,
      ),
      sourceId: picked.sourceId,
      sourceName: picked.sourceName,
      name: _book.name,
      author: _book.author.isNotEmpty ? _book.author : picked.author,
      cover: picked.cover.isNotEmpty ? picked.cover : _book.cover,
      intro: picked.intro.isNotEmpty ? picked.intro : _book.intro,
      kind: _book.kind,
      lastChapter:
          picked.lastChapter.isNotEmpty ? picked.lastChapter : _book.lastChapter,
      wordCount: _book.wordCount,
      bookUrl: picked.bookUrl,
      tocUrl: picked.tocUrl,
      group: _book.group,
      chapterIndex: keepChapter,
      chapterOffset: keepFraction,
      lastReadTitle: _book.lastReadTitle,
      addedAt: _book.addedAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    if (wasOnShelf) {
      widget.store.removeFromShelf(oldId);
      widget.store.addToShelf(_book);
    }
    _contentCache.clear();
    _chapterIndex = keepChapter;
    _fraction = keepFraction;
    _showMessage('${zh('已换源到')} ${picked.sourceName}');
    await _loadToc();
  }

  Future<void> _importFont() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['ttf', 'otf'],
      );
      if (files.isEmpty || !mounted) return;
      final file = files.first;
      if (file.path == null) {
        _showMessage(zh('无法读取所选字体文件'));
        return;
      }
      final name =
          await widget.store.importFontFile(file.path!, file.name);
      if (!mounted) return;
      await _loadImportedFonts();
      if (!mounted) return;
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
    ).whenComplete(() {
      Future<void>.delayed(
        const Duration(milliseconds: 400),
        scrollController.dispose,
      );
    });
  }

  Widget _buildTtsBar(_ReaderTheme theme) {
    final store = widget.store;
    return Positioned(
      left: 12,
      right: 12,
      bottom: _showBars ? 168 : 36,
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

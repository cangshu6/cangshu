import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'novel_models.dart';

/// 仓鼠小说独立存储：与影视/漫画/音乐物理分开，零内置书源。
/// 目录（应用支持目录下）：
///   novel/sources/    预留（书源本体存 store.json）
///   novel/books/      本地 txt/epub 文件
///   novel/cache/      章节正文缓存
///   novel/fonts/      导入字体
///   novel/store.json  书源/书架/净化规则/源变量/Cookie/设置
class NovelStore extends ChangeNotifier {
  NovelStore._(this.rootDir);

  final Directory rootDir;

  static NovelStore? _instance;
  static Future<NovelStore>? _instanceFuture;

  /// 单例入口：并发调用共享同一个 Future，避免建出两份 store
  /// 各自写盘互相覆盖（书架/书源随机回滚）。
  static Future<NovelStore> instance() {
    final existing = _instance;
    if (existing != null) return Future.value(existing);
    return _instanceFuture ??= _create();
  }

  static Future<NovelStore> _create() async {
    try {
      final support = await getApplicationSupportDirectory();
      final root = Directory(path.join(support.path, 'novel'));
      for (final sub in ['sources', 'books', 'cache', 'fonts']) {
        try {
          await Directory(path.join(root.path, sub))
              .create(recursive: true);
        } catch (_) {
          // 目录建不出来（权限/磁盘满）不挡启动：读不到按空状态，
          // 写盘失败在 _writeOnce 里吞掉，下轮变更再试。
        }
      }
      final store = NovelStore._(root);
      await store._load();
      return _instance = store;
    } catch (_) {
      // 创建失败清掉 Future，下次进入小说时重试而不是永久失败。
      _instanceFuture = null;
      rethrow;
    }
  }

  Directory get sourcesDir => Directory(path.join(rootDir.path, 'sources'));
  Directory get booksDir => Directory(path.join(rootDir.path, 'books'));
  Directory get cacheDir => Directory(path.join(rootDir.path, 'cache'));
  Directory get fontsDir => Directory(path.join(rootDir.path, 'fonts'));
  Directory get snapshotsDir =>
      Directory(path.join(rootDir.path, 'snapshots'));
  File get _storeFile => File(path.join(rootDir.path, 'store.json'));

  /// 用户导入的书源（首次为空，零内置）。
  List<BookSource> sources = [];

  /// 书架。
  List<NovelBook> shelf = [];

  /// 净化规则。
  List<PurifyRule> purifyRules = [];

  /// 阅读书签（全部书籍混存，按 bookId 过滤）。
  List<NovelBookmark> bookmarks = [];

  /// 书源变量：key = sourceId + '|' + 变量名（source.put/get、getVariable）。
  Map<String, String> sourceVars = {};

  /// 书源 Cookie：sourceId -> "k=v; k2=v2"。
  Map<String, String> sourceCookies = {};

  // ---------- 阅读设置 ----------
  double fontSize = 18;
  double lineHeight = 1.7;

  /// 纸白 / 护眼 / 羊皮纸 / 静谧暗夜 / OLED纯黑。
  String themeName = '羊皮纸';

  /// 空 = 系统默认字体，否则为导入字体 family 名。
  String fontName = '';

  /// scroll 上下滚动 / page 左右翻页。
  String pageMode = 'scroll';
  double ttsRate = 1.0;
  double ttsPitch = 1.0;

  // ---------- 排版与主题（照 PureRead 设置弹窗） ----------
  /// 段间距（逻辑像素）。
  double paragraphSpacing = 12;

  /// 字间距。
  double letterSpacing = 0.2;

  /// 左右 / 上下边距。
  double marginHorizontal = 20;
  double marginVertical = 24;

  /// 字重：细 / 标准 / 中 / 粗。
  String fontWeightName = '标准';

  /// 分栏：auto 自动 / single 单栏 / double 双栏。
  String columnMode = 'auto';

  /// 翻页模式：none 无 / slide 平移 / cover 覆盖 / simulation 仿真 /
  /// scroll 滚动。与 pageMode 同步（scroll=滚动，其余=左右翻页）。
  String pageTurnMode = 'scroll';

  /// 自定义配色（themeName='自定义' 时生效，ARGB 整数）。
  int customBg = 0xFFF3E9D2;
  int customFg = 0xFF4A3A20;

  /// 段首双字缩进。
  bool firstLineIndent = true;

  /// 中文行尾标点避头尾禁则（标点不落在行首）。
  bool punctuationRules = true;

  /// 中英文与数字混排微距。
  bool mixedSpacing = true;

  /// 音量键翻页（Android）。
  bool volumeKeyTurn = false;

  /// 阅读时保持屏幕常亮。
  bool keepScreenOn = false;

  /// 全面屏安全区边距。
  bool safeAreaPadding = true;

  /// 全屏沉浸模式。
  bool immersiveMode = false;

  /// 导入字体：[{name: family 名, file: novel/fonts/ 下文件名}]。
  List<Map<String, String>> importedFonts = [];

  static const List<String> themeNames = [
    '纸白',
    '护眼',
    '羊皮纸',
    '静谧暗夜',
    'OLED纯黑',
    '自定义',
  ];

  BookSource? sourceById(String id) {
    for (final source in sources) {
      if (source.id == id) return source;
    }
    return null;
  }

  // ---------- 持久化 ----------

  /// store.json 体积上限：正常书源/书架在 MB 级，超过说明文件已
  /// 损坏或被塞入异常内容，整段读入 jsonDecode 只会 OOM 闪退。
  static const int _maxStoreBytes = 96 * 1024 * 1024;

  Future<void> _load() async {
    try {
      if (!await _storeFile.exists()) return;
      if (await _storeFile.length() > _maxStoreBytes) {
        await _preserveCorruptStore();
        return;
      }
      final text = await _storeFile.readAsString();
      if (jsonNestingTooDeep(text)) {
        await _preserveCorruptStore();
        return;
      }
      final json = jsonDecode(text);
      if (json is! Map) {
        await _preserveCorruptStore();
        return;
      }
      _applyData({for (final e in json.entries) '${e.key}': e.value});
    } catch (_) {
      // 存储损坏时以空状态启动，不挡使用；但先把坏文件改名保留，
      // 否则下一次 save 会直接覆盖，用户书源/书架永久丢失且无从恢复。
      await _preserveCorruptStore();
    }
  }

  /// 损坏的 store.json 改名留存（store.json.corrupt-<时间戳>），
  /// 只保留最近一份，避免反复损坏堆积。
  Future<void> _preserveCorruptStore() async {
    try {
      if (!await _storeFile.exists()) return;
      final stamp = DateTime.now().millisecondsSinceEpoch;
      await _storeFile.rename('${_storeFile.path}.corrupt-$stamp');
      // 只保留最近一份损坏留存，避免反复损坏堆积占空间。
      final olds = <File>[];
      await for (final entity in rootDir.list()) {
        if (entity is File &&
            path.basename(entity.path).startsWith('store.json.corrupt-')) {
          olds.add(entity);
        }
      }
      olds.sort((a, b) => b.path.compareTo(a.path));
      for (final old in olds.skip(1)) {
        try {
          await old.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 应用一份 store/备份数据。所有字段安全强转 + 逐段逐项隔离：
  /// 旧写法 `(settings['fontSize'] as num?)` 在字段类型不对
  /// （手改/旧版本/备份损坏）时抛错，被 _load 整体吞掉后以空
  /// 状态启动并覆盖写盘——一个坏字段丢全部书源书架。现在坏
  /// 字段只回退默认值，坏条目只跳过该条，其余照常加载。
  void _applyData(Map<String, dynamic> json) {
    double numOf(Object? v, double fallback, double min, double max) {
      final n = v is num
          ? v.toDouble()
          : double.tryParse('${v ?? ''}'.trim()) ?? fallback;
      if (!n.isFinite) return fallback;
      if (n < min) return min;
      if (n > max) return max;
      return n;
    }

    bool boolOf(Object? v, bool fallback) {
      if (v is bool) return v;
      if (v is num) return v != 0;
      final text = '${v ?? ''}'.trim().toLowerCase();
      if (text == 'true' || text == '1') return true;
      if (text == 'false' || text == '0') return false;
      return fallback;
    }

    List<T> parseList<T>(
      String key,
      T Function(Map<String, dynamic>) fromJson,
      int cap,
    ) {
      final raw = json[key];
      if (raw is! List) return <T>[];
      final out = <T>[];
      for (final item in raw) {
        if (out.length >= cap) break;
        if (item is! Map) continue;
        try {
          out.add(fromJson({for (final e in item.entries) '${e.key}': e.value}));
        } catch (_) {
          // 单条损坏只跳过该条，不拖垮整表。
        }
      }
      return out;
    }

    if (json['sources'] is List) {
      sources = parseList('sources', BookSource.fromJson, 10000);
    }
    if (json['shelf'] is List) {
      shelf = parseList('shelf', NovelBook.fromJson, 10000);
    }
    if (json['purifyRules'] is List) {
      purifyRules = parseList('purifyRules', PurifyRule.fromJson, 5000);
    }
    if (json['bookmarks'] is List) {
      bookmarks = parseList('bookmarks', NovelBookmark.fromJson, 50000);
    }
    Map<String, String> stringMapOf(Object? raw) {
      if (raw is! Map) return <String, String>{};
      final out = <String, String>{};
      for (final entry in raw.entries) {
        if (out.length >= 10000) break;
        final value = '${entry.value ?? ''}';
        // 单值封顶 1MB：源变量/Cookie 正常在 KB 级，超大值只会
        // 让每次写盘与 JS shim 注入都背上巨型字符串。
        if (value.length > 1024 * 1024) continue;
        out['${entry.key}'] = value;
      }
      return out;
    }

    if (json['sourceVars'] is Map) {
      sourceVars = stringMapOf(json['sourceVars']);
    }
    if (json['sourceCookies'] is Map) {
      sourceCookies = stringMapOf(json['sourceCookies']);
    }
    final settings = json['settings'];
    if (settings is Map) {
      fontSize = numOf(settings['fontSize'], fontSize, 8, 72);
      lineHeight = numOf(settings['lineHeight'], lineHeight, 0.5, 4);
      final theme = '${settings['themeName'] ?? ''}';
      if (themeNames.contains(theme)) themeName = theme;
      fontName = '${settings['fontName'] ?? ''}';
      if (fontName.length > 256) fontName = '';
      final mode = '${settings['pageMode'] ?? ''}';
      if (mode == 'scroll' || mode == 'page') pageMode = mode;
      ttsRate = numOf(settings['ttsRate'], ttsRate, 0.1, 4);
      ttsPitch = numOf(settings['ttsPitch'], ttsPitch, 0.1, 4);
      paragraphSpacing =
          numOf(settings['paragraphSpacing'], paragraphSpacing, 0, 200);
      letterSpacing = numOf(settings['letterSpacing'], letterSpacing, -10, 50);
      marginHorizontal =
          numOf(settings['marginHorizontal'], marginHorizontal, 0, 500);
      marginVertical =
          numOf(settings['marginVertical'], marginVertical, 0, 500);
      final weight = '${settings['fontWeightName'] ?? ''}';
      if (const {'细', '标准', '中', '粗'}.contains(weight)) {
        fontWeightName = weight;
      }
      final columns = '${settings['columnMode'] ?? ''}';
      if (const {'auto', 'single', 'double'}.contains(columns)) {
        columnMode = columns;
      }
      final turn = '${settings['pageTurnMode'] ?? ''}';
      if (const {'none', 'slide', 'cover', 'simulation', 'scroll'}
          .contains(turn)) {
        pageTurnMode = turn;
        pageMode = turn == 'scroll' ? 'scroll' : 'page';
      } else {
        pageTurnMode = pageMode == 'page' ? 'slide' : 'scroll';
      }
      // ARGB 钳到 32 位：超范围整数进 Color 构造会截断/异常。
      customBg = numOf(settings['customBg'], customBg.toDouble(), 0, 4294967295)
          .toInt();
      customFg = numOf(settings['customFg'], customFg.toDouble(), 0, 4294967295)
          .toInt();
      firstLineIndent = boolOf(settings['firstLineIndent'], firstLineIndent);
      punctuationRules = boolOf(settings['punctuationRules'], punctuationRules);
      mixedSpacing = boolOf(settings['mixedSpacing'], mixedSpacing);
      volumeKeyTurn = boolOf(settings['volumeKeyTurn'], volumeKeyTurn);
      keepScreenOn = boolOf(settings['keepScreenOn'], keepScreenOn);
      safeAreaPadding = boolOf(settings['safeAreaPadding'], safeAreaPadding);
      immersiveMode = boolOf(settings['immersiveMode'], immersiveMode);
      final fonts = settings['importedFonts'];
      if (fonts is List) {
        importedFonts = [
          for (final item in fonts.take(100))
            if (item is Map &&
                '${item['name'] ?? ''}'.isNotEmpty &&
                path.basename('${item['file'] ?? ''}').isNotEmpty)
              {
                'name': '${item['name']}',
                // 只留文件名：备份/store 里 file 带 ../ 时，
                // 后续读/删字体会越出 novel/fonts/ 目录。
                'file': path.basename('${item['file']}'),
              },
        ];
      }
    }
  }

  Map<String, dynamic> _toData() => {
        'sources': [for (final source in sources) source.toJson()],
        'shelf': [for (final book in shelf) book.toJson()],
        'purifyRules': [for (final rule in purifyRules) rule.toJson()],
        'bookmarks': [for (final mark in bookmarks) mark.toJson()],
        'sourceVars': sourceVars,
        'sourceCookies': sourceCookies,
        'settings': {
          'fontSize': fontSize,
          'lineHeight': lineHeight,
          'themeName': themeName,
          'fontName': fontName,
          'pageMode': pageMode,
          'ttsRate': ttsRate,
          'ttsPitch': ttsPitch,
          'paragraphSpacing': paragraphSpacing,
          'letterSpacing': letterSpacing,
          'marginHorizontal': marginHorizontal,
          'marginVertical': marginVertical,
          'fontWeightName': fontWeightName,
          'columnMode': columnMode,
          'pageTurnMode': pageTurnMode,
          'customBg': customBg,
          'customFg': customFg,
          'firstLineIndent': firstLineIndent,
          'punctuationRules': punctuationRules,
          'mixedSpacing': mixedSpacing,
          'volumeKeyTurn': volumeKeyTurn,
          'keepScreenOn': keepScreenOn,
          'safeAreaPadding': safeAreaPadding,
          'immersiveMode': immersiveMode,
          'importedFonts': importedFonts,
        },
      };

  Timer? _saveTimer;

  /// 写盘串行队列：并发 save/_changed 排队执行，每次都写最新
  /// 状态；save() 的 Future 要等自己这一轮真正落盘才完成。
  Future<void> _writeQueue = Future<void>.value();

  Future<void> _write() {
    final run = _writeQueue.then((_) => _writeOnce());
    // 队列本身吞错保持链条不断；run 的错误仍传给等待者。
    _writeQueue = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<void> _writeOnce() async {
    final tmp = File('${_storeFile.path}.tmp');
    try {
      await rootDir.create(recursive: true);
      await tmp.writeAsString(jsonEncode(_toData()), flush: true);
      try {
        await tmp.rename(_storeFile.path);
      } catch (_) {
        // 个别平台 rename 不能覆盖已有文件：删旧再改名，
        // 还不行就退回直写（至少保证数据落盘）。
        try {
          if (await _storeFile.exists()) await _storeFile.delete();
          await tmp.rename(_storeFile.path);
        } catch (_) {
          await _storeFile.writeAsString(await tmp.readAsString(),
              flush: true);
        }
      }
    } catch (_) {
      // 写失败不抛，下一轮变更会再写；清掉残留 tmp。
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
  }

  /// 立即持久化并通知监听者。
  Future<void> save() async {
    _saveTimer?.cancel();
    notifyListeners();
    await _write();
  }

  void _changed() {
    notifyListeners();
    unawaited(_write());
  }

  /// 高频变更（阅读进度/源变量/Cookie）防抖写盘，不通知监听者。
  void _changedDebounced({bool notify = false}) {
    if (notify) notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), () {
      unawaited(_write());
    });
  }

  void updateSettings(void Function(NovelStore store) apply) {
    apply(this);
    _changed();
  }

  // ---------- 书源 ----------

  /// 从文本导入书源：单个对象或数组 JSON，容忍前后杂质。
  /// 按 url 去重：已存在则更新规则（保留原开关状态与导入时间）。
  /// 返回成功导入/更新的数量；解析不出任何书源时抛 FormatException。
  Future<int> importSourcesFromText(
    String text, {
    String origin = '文件导入',
  }) async {
    if (text.length > 32 * 1024 * 1024) {
      throw const FormatException('书源文件过大（超过 32MB）');
    }
    final decoded = _extractJson(text);
    final items = <Map<String, dynamic>>[];
    // 递归收集带深度/数量上限：深嵌套 JSON 递归爆栈、超大数组
    // 全量建 BookSource 都会闪退/卡死。
    void collect(Object? value, int depth) {
      if (depth > 8 || items.length >= 5000) return;
      if (value is Map) {
        final map = {for (final e in value.entries) '${e.key}': e.value};
        if ('${map['bookSourceUrl'] ?? ''}'.trim().isNotEmpty) {
          items.add(map);
          return;
        }
        // 包裹层：{"bookSources": [...]} 之类，找第一个对象数组。
        for (final inner in map.values) {
          if (inner is List) collect(inner, depth + 1);
        }
      } else if (value is List) {
        for (final item in value) {
          collect(item, depth + 1);
          if (items.length >= 5000) return;
        }
      }
    }

    collect(decoded, 0);
    if (items.isEmpty) {
      throw const FormatException('没有解析到书源（缺少 bookSourceUrl）');
    }
    final byUrl = {for (final source in sources) source.url: source};
    var count = 0;
    for (final item in items) {
      final BookSource incoming;
      try {
        incoming = BookSource.fromLegado(item, origin: origin);
      } catch (_) {
        continue; // 单条书源损坏只跳过该条。
      }
      if (incoming.url.isEmpty) continue;
      final existing = byUrl[incoming.url];
      if (existing != null) {
        byUrl[incoming.url] = incoming.copyWith(
          enabled: existing.enabled,
          enabledExplore: existing.enabledExplore,
          importedAt: existing.importedAt,
        );
      } else {
        byUrl[incoming.url] = incoming;
      }
      count++;
    }
    // 保持原有顺序，新源追加在后。
    final ordered = <BookSource>[];
    final seen = <String>{};
    for (final source in sources) {
      final next = byUrl[source.url];
      if (next != null && seen.add(next.url)) ordered.add(next);
    }
    for (final source in byUrl.values) {
      if (seen.add(source.url)) ordered.add(source);
    }
    sources = ordered;
    _changed();
    return count;
  }

  void deleteSource(String id) {
    sources = sources.where((source) => source.id != id).toList();
    sourceVars.removeWhere((key, _) => key.startsWith('$id|'));
    sourceCookies.remove(id);
    _changed();
  }

  void setSourceEnabled(String id, bool enabled) {
    sources = [
      for (final source in sources)
        source.id == id ? source.copyWith(enabled: enabled) : source,
    ];
    _changed();
  }

  void setSourceExploreEnabled(String id, bool enabled) {
    sources = [
      for (final source in sources)
        source.id == id ? source.copyWith(enabledExplore: enabled) : source,
    ];
    _changed();
  }

  /// 书源拖拽排序。
  void reorderSources(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= sources.length) return;
    final next = [...sources];
    final item = next.removeAt(oldIndex);
    next.insert(newIndex.clamp(0, next.length), item);
    sources = next;
    _changed();
  }

  /// 导出全部书源为 Legado JSON 数组文本。
  String exportSourcesJson() {
    return const JsonEncoder.withIndent('  ')
        .convert([for (final source in sources) source.toLegadoJson()]);
  }

  // ---------- 书架 ----------

  bool isOnShelf(String id) => shelf.any((book) => book.id == id);

  NovelBook? bookById(String id) {
    for (final book in shelf) {
      if (book.id == id) return book;
    }
    return null;
  }

  void addToShelf(NovelBook book) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final stamped = book.copyWith(
      addedAt: book.addedAt == 0 ? now : book.addedAt,
      updatedAt: now,
    );
    shelf = [stamped, ...shelf.where((item) => item.id != book.id)];
    _changed();
  }

  void removeFromShelf(String id) {
    shelf = shelf.where((book) => book.id != id).toList();
    bookmarks = bookmarks.where((mark) => mark.bookId != id).toList();
    _changed();
  }

  // ---------- 书签 ----------

  /// 某本书的书签，新的在前。
  List<NovelBookmark> bookmarksOf(String bookId) {
    final list = bookmarks.where((mark) => mark.bookId == bookId).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  void addBookmark(NovelBookmark mark) {
    bookmarks = [mark, ...bookmarks.where((item) => item.id != mark.id)];
    _changed();
  }

  void deleteBookmark(String id) {
    bookmarks = bookmarks.where((mark) => mark.id != id).toList();
    _changed();
  }

  /// 按 id 替换书架中的书并保存（不在书架则忽略）。
  void updateBook(NovelBook book) {
    final index = shelf.indexWhere((item) => item.id == book.id);
    if (index < 0) return;
    shelf = [...shelf]..[index] = book;
    _changed();
  }

  /// 批量写回书架变更，只通知/写盘一次（书架更新检查逐本
  /// updateBook 会连环 notify，五页+底栏反复重建切页拖影）。
  void updateBooks(Iterable<NovelBook> books) {
    final next = [...shelf];
    var any = false;
    for (final book in books) {
      final index = next.indexWhere((item) => item.id == book.id);
      if (index < 0) continue;
      next[index] = book;
      any = true;
    }
    if (!any) return;
    shelf = next;
    _changed();
  }

  /// 更新阅读进度（防抖写盘）。
  void updateProgress(
    String bookId,
    int chapterIndex,
    double offset,
    String title,
  ) {
    final index = shelf.indexWhere((book) => book.id == bookId);
    if (index < 0) return;
    shelf = [...shelf]
      ..[index] = shelf[index].copyWith(
        chapterIndex: chapterIndex < 0 ? 0 : chapterIndex,
        chapterOffset:
            offset.isFinite ? offset.clamp(0.0, 1.0).toDouble() : 0,
        lastReadTitle: title,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
    _changedDebounced(notify: true);
  }

  // ---------- 章节缓存 ----------

  File _cacheFile(String bookId, String chapterUrl) {
    final digest =
        md5.convert(utf8.encode('v5|$bookId|$chapterUrl')).toString();
    return File(path.join(cacheDir.path, '$digest.txt'));
  }

  /// 单章缓存上限：正常章节在百 KB 级，超大说明正文规则取到了
  /// 整页/整站内容，不进缓存也不整段读回。
  static const int _maxCacheChapterBytes = 8 * 1024 * 1024;

  Future<void> cacheChapter(
    String bookId,
    String chapterUrl,
    String content,
  ) async {
    if (content.length > _maxCacheChapterBytes) return;
    final target = _cacheFile(bookId, chapterUrl);
    // tmp 名带微秒戳：同一章并发缓存（预加载+打开）各写各的，
    // rename 原子替换，读方永远看到完整一章而不是截断残章。
    final tmp = File(
        '${target.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    try {
      await cacheDir.create(recursive: true);
      await tmp.writeAsString(content, flush: true);
      try {
        await tmp.rename(target.path);
      } catch (_) {
        if (await target.exists()) await target.delete();
        await tmp.rename(target.path);
      }
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
  }

  Future<String?> getCachedChapter(String bookId, String chapterUrl) async {
    try {
      final file = _cacheFile(bookId, chapterUrl);
      if (!await file.exists()) return null;
      if (await file.length() > _maxCacheChapterBytes) return null;
      final text = await file.readAsString();
      return text.isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  Future<int> cacheSize() async {
    var total = 0;
    var seen = 0;
    try {
      await for (final entity in cacheDir.list(recursive: true)) {
        if (++seen > 100000) break;
        if (entity is File) total += await entity.length();
      }
    } catch (_) {}
    return total;
  }

  Future<int> cacheFileCount() async {
    var count = 0;
    try {
      await for (final entity in cacheDir.list(recursive: true)) {
        if (entity is File) count++;
        if (count > 100000) break;
      }
    } catch (_) {}
    return count;
  }

  Future<void> clearCache() async {
    try {
      await cacheDir.delete(recursive: true);
    } catch (_) {}
    try {
      await cacheDir.create(recursive: true);
    } catch (_) {}
  }

  // ---------- 备份 ----------

  /// 导出备份 JSON：书架/书源/净化规则/源变量/Cookie/设置；
  /// includeFonts 时把导入字体文件 base64 一并打包。
  Future<String> exportBackup({bool includeFonts = false}) async {
    final data = _toData();
    data['app'] = 'cangshu-novel';
    data['version'] = 1;
    data['exportedAt'] = DateTime.now().millisecondsSinceEpoch;
    if (includeFonts && importedFonts.isNotEmpty) {
      final fonts = <Map<String, String>>[];
      for (final font in importedFonts.take(100)) {
        // basename：file 字段被污染成 ../ 时不能把任意文件读进备份。
        final fileName = path.basename(font['file'] ?? '');
        if (fileName.isEmpty) continue;
        final file = File(path.join(fontsDir.path, fileName));
        try {
          if (!await file.exists()) continue;
          if (await file.length() > 32 * 1024 * 1024) continue;
          fonts.add({
            'name': font['name'] ?? '',
            'file': fileName,
            'base64': base64Encode(await file.readAsBytes()),
          });
        } catch (_) {
          // 单个字体读失败跳过，不拖垮整份备份导出。
        }
      }
      if (fonts.isNotEmpty) data['fontsBase64'] = fonts;
    }
    return const JsonEncoder.withIndent('  ').convert(data);
  }

  /// 校验备份并返回内容摘要（书架/书源/规则数），格式不对抛错。
  Map<String, int> validateBackup(String text) {
    final decoded = _extractJson(text);
    if (decoded is! Map) {
      throw const FormatException('备份格式不对');
    }
    int countOf(String key) {
      final value = decoded[key];
      return value is List ? value.length : 0;
    }

    return {
      'shelf': countOf('shelf'),
      'sources': countOf('sources'),
      'purifyRules': countOf('purifyRules'),
      'fonts': countOf('fontsBase64'),
    };
  }

  /// 导入备份（覆盖现有书架/书源/规则/设置）；恢复前自动快照。
  Future<void> importBackup(String text) async {
    if (text.length > _maxStoreBytes) {
      throw const FormatException('备份文件过大');
    }
    final decoded = _extractJson(text);
    if (decoded is! Map) {
      throw const FormatException('备份格式不对');
    }
    await createSnapshot();
    final data = {for (final e in decoded.entries) '${e.key}': e.value};
    _applyData(data);
    final fonts = data['fontsBase64'];
    if (fonts is List) {
      try {
        await fontsDir.create(recursive: true);
      } catch (_) {}
      for (final font in fonts.take(100)) {
        if (font is! Map) continue;
        final fileName = path.basename('${font['file'] ?? ''}');
        final encoded = '${font['base64'] ?? ''}';
        if (fileName.isEmpty ||
            fileName == '.' ||
            fileName == '..' ||
            encoded.isEmpty ||
            encoded.length > 48 * 1024 * 1024) {
          continue;
        }
        // 只接受字体扩展名：备份文件不可信，不能往 fonts/ 里
        // 写任意类型文件。
        final ext = path.extension(fileName).toLowerCase();
        if (!const {'.ttf', '.otf', '.ttc', '.woff', '.woff2'}
            .contains(ext)) {
          continue;
        }
        try {
          await File(path.join(fontsDir.path, fileName))
              .writeAsBytes(base64Decode(encoded), flush: true);
        } catch (_) {}
      }
    }
    _changed();
  }

  // ---------- 数据库自动快照 ----------

  /// 生成一份整库快照（滚动保留最近 3 份），返回快照文件。
  Future<File?> createSnapshot() async {
    try {
      await snapshotsDir.create(recursive: true);
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final file = File(path.join(snapshotsDir.path, 'snapshot-$stamp.json'));
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(await exportBackup(), flush: true);
      await tmp.rename(file.path);
      final snapshots = await listSnapshots();
      for (final old in snapshots.skip(3)) {
        try {
          await old.delete();
        } catch (_) {}
      }
      return file;
    } catch (_) {
      return null;
    }
  }

  /// 快照列表，新的在前。
  Future<List<File>> listSnapshots() async {
    final files = <File>[];
    try {
      await for (final entity in snapshotsDir.list()) {
        if (entity is File && entity.path.endsWith('.json')) {
          files.add(entity);
        }
      }
    } catch (_) {}
    files.sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  /// 恢复最近一份快照；没有快照返回 false。
  Future<bool> restoreLatestSnapshot() async {
    final snapshots = await listSnapshots();
    // 最新一份损坏（写一半被杀）时回退更早的，而不是抛错/放弃：
    // 快照本就是恢复手段，不能自己成为闪退点。
    for (final snapshot in snapshots) {
      try {
        if (await snapshot.length() > _maxStoreBytes) continue;
        final text = await snapshot.readAsString();
        final decoded = _extractJson(text);
        if (decoded is! Map) continue;
        _applyData({for (final e in decoded.entries) '${e.key}': e.value});
        _changed();
        return true;
      } catch (_) {
        continue;
      }
    }
    return false;
  }

  // ---------- 字体 ----------

  /// 复制字体文件到 novel/fonts/ 并登记，返回 family 名（文件名去扩展名）。
  Future<String> importFontFile(String sourcePath, String name) async {
    final ext = path.extension(name).toLowerCase();
    if (!const {'.ttf', '.otf', '.ttc', '.woff', '.woff2'}.contains(ext)) {
      throw const FormatException('只支持 ttf/otf/ttc/woff/woff2 字体文件');
    }
    final source = File(sourcePath);
    if (await source.length() > 32 * 1024 * 1024) {
      throw const FormatException('字体文件过大（超过 32MB）');
    }
    await fontsDir.create(recursive: true);
    // family 清洗：去掉路径分隔符与首部点，避免 destName 越出
    // fonts/ 或变成隐藏文件；中文名保留。
    var family = path
        .basenameWithoutExtension(name)
        .replaceAll(RegExp(r'[/\\]'), '_')
        .replaceFirst(RegExp(r'^\.+'), '')
        .trim();
    if (family.isEmpty) family = 'font';
    if (family.length > 128) family = family.substring(0, 128);
    final destName = '$family$ext';
    final dest = File(path.join(fontsDir.path, destName));
    final tmp = File(
        '${dest.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    await source.copy(tmp.path);
    try {
      await tmp.rename(dest.path);
    } catch (_) {
      if (await dest.exists()) await dest.delete();
      await tmp.rename(dest.path);
    }
    importedFonts = [
      ...importedFonts.where((font) => font['name'] != family),
      {'name': family, 'file': destName},
    ];
    _changed();
    return family;
  }

  Future<void> removeFont(String family) async {
    final target =
        importedFonts.where((font) => font['name'] == family).firstOrNull;
    importedFonts =
        importedFonts.where((font) => font['name'] != family).toList();
    if (fontName == family) fontName = '';
    _changed();
    if (target != null) {
      try {
        final fileName = path.basename(target['file'] ?? '');
        if (fileName.isNotEmpty && fileName != '.' && fileName != '..') {
          await File(path.join(fontsDir.path, fileName)).delete();
        }
      } catch (_) {}
    }
  }

  // ---------- 源变量 / Cookie ----------

  String getSourceVar(String sourceId, String key) =>
      sourceVars['$sourceId|$key'] ?? '';

  void setSourceVar(String sourceId, String key, String value) {
    if (key.length > 1024 || value.length > 1024 * 1024) return;
    if (sourceVars.length >= 10000 &&
        !sourceVars.containsKey('$sourceId|$key')) {
      return;
    }
    sourceVars['$sourceId|$key'] = value;
    _changedDebounced();
  }

  /// 某源全部变量（JS source.get 预载用），key 已去掉 sourceId 前缀。
  Map<String, String> sourceVarsOf(String sourceId) {
    final prefix = '$sourceId|';
    return {
      for (final entry in sourceVars.entries)
        if (entry.key.startsWith(prefix))
          entry.key.substring(prefix.length): entry.value,
    };
  }

  String getCookie(String sourceId) => sourceCookies[sourceId] ?? '';

  void setCookie(String sourceId, String cookie) {
    if (cookie.length > 256 * 1024) return;
    if (cookie.isEmpty) {
      sourceCookies.remove(sourceId);
    } else {
      sourceCookies[sourceId] = cookie;
    }
    _changedDebounced();
  }

  // ---------- 净化 ----------

  /// 按启用的净化规则对正文做正则替换；坏正则跳过。
  String applyPurify(String content, NovelBook book) {
    return _purifyWith(content, (rule) {
      return switch (rule.scopeType) {
        'source' =>
          rule.scopeValue == book.sourceId || rule.scopeValue == book.sourceName,
        'book' => rule.scopeValue == book.id || rule.scopeValue == book.name,
        _ => true,
      };
    });
  }

  /// 净化预览：按模拟的书源/书籍作用域应用启用规则。
  /// sourceName/bookName 为空表示不限（只跑全局规则）。
  String previewPurify(
    String content, {
    String sourceName = '',
    String bookName = '',
  }) {
    return _purifyWith(content, (rule) {
      return switch (rule.scopeType) {
        'source' =>
          sourceName.isNotEmpty && rule.scopeValue == sourceName,
        'book' => bookName.isNotEmpty && rule.scopeValue == bookName,
        _ => true,
      };
    });
  }

  String _purifyWith(String content, bool Function(PurifyRule) inScope) {
    var result = content;
    // 正文异常巨大时不跑净化正则：回溯型正则在 MB 级文本上
    // 足以把主线程钉死（ANR 后被系统杀 = 闪退）。
    if (result.length > 2 * 1024 * 1024) return result;
    for (final rule in purifyRules) {
      if (!rule.enabled || rule.pattern.isEmpty) continue;
      if (!inScope(rule)) continue;
      if (rule.pattern.length > 4000 || isRiskyRegex(rule.pattern)) {
        continue;
      }
      RegExp regex;
      try {
        regex = RegExp(rule.pattern, multiLine: true);
      } catch (_) {
        continue;
      }
      result = result.replaceAllMapped(regex, (match) {
        return _expandReplacement(rule.replacement, match);
      });
      if (result.length > 4 * 1024 * 1024) break;
    }
    return result;
  }

  /// 灾难性回溯正则的保守识别（引擎与净化共用）。
  /// Dart RegExp 是回溯引擎且同步执行、无超时：`(a+)+$` 这类
  /// 嵌套量词在长文本上是指数级，跑起来只能等系统杀进程。
  /// 识别三类高危形态，命中则调用方跳过该规则（宁可少替换
  /// 一条，也不能整章卡死）：
  /// 1. 量词修饰的分组，组内又含量词（`(\s*)+`、`(a+)*`）；
  /// 2. 量词修饰的分组，组内交替分支首原子相同（`(a|aa)+`）；
  /// 3. 三个以上贪婪 `.*`/`.+` 串联（多项式回溯）。
  /// 扫描跳过转义与字符类，避免误判 `[(+)]+` 之类字面量。
  static bool isRiskyRegex(String pattern) {
    var greedyDots = 0;
    var prevWasGreedyDot = false;
    // 分组栈：每层记录组内是否出现量词、交替分支首原子集合、
    // 交替首原子是否重复（重复只在组被量词修饰时才爆炸，
    // 如 (a|aa)+；(foo|bar|baz) 无量词是安全的）。
    final groupHasQuantifier = <bool>[];
    final groupAltHeads = <Set<String>>[];
    final groupAltDup = <bool>[];
    var i = 0;
    String? lastAtomHead;
    while (i < pattern.length) {
      final char = pattern[i];
      if (char == r'\') {
        lastAtomHead = pattern.substring(i, i + 2 > pattern.length ? pattern.length : i + 2);
        prevWasGreedyDot = false;
        i += 2;
        continue;
      }
      if (char == '[') {
        // 字符类整体是一个原子，跳到闭合 ]（处理 []...] 与 [^]...]）。
        var j = i + 1;
        if (j < pattern.length && pattern[j] == '^') j++;
        if (j < pattern.length && pattern[j] == ']') j++;
        while (j < pattern.length && pattern[j] != ']') {
          if (pattern[j] == r'\') j++;
          j++;
        }
        lastAtomHead = '[';
        prevWasGreedyDot = false;
        i = j + 1;
        continue;
      }
      if (char == '(') {
        groupHasQuantifier.add(false);
        groupAltHeads.add(<String>{});
        groupAltDup.add(false);
        lastAtomHead = null;
        i++;
        // (?: (?= (?! (?<= (?<! (?<name> 前缀不算组内容；
        // (?i) 内联标志是自闭合的，要把刚压栈的组弹掉。
        if (i < pattern.length && pattern[i] == '?') {
          var j = i + 1;
          while (j < pattern.length &&
              RegExp(r'[a-zA-Z-]').hasMatch(pattern[j])) {
            j++;
          }
          if (j < pattern.length && pattern[j] == ')') {
            groupHasQuantifier.removeLast();
            groupAltHeads.removeLast();
            groupAltDup.removeLast();
            i = j + 1;
            continue;
          }
          i++;
          while (i < pattern.length &&
              !':=!<'.contains(pattern[i]) &&
              pattern[i] != '>') {
            i++;
          }
          if (i < pattern.length) i++;
        }
        continue;
      }
      if (char == ')') {
        final hadQuantifier =
            groupHasQuantifier.isEmpty ? false : groupHasQuantifier.removeLast();
        if (groupAltHeads.isNotEmpty) groupAltHeads.removeLast();
        final altDup =
            groupAltDup.isEmpty ? false : groupAltDup.removeLast();
        // 组后紧跟量词？
        var j = i + 1;
        var quantified = false;
        if (j < pattern.length &&
            (pattern[j] == '+' || pattern[j] == '*' || pattern[j] == '?')) {
          quantified = pattern[j] != '?';
          j++;
        } else if (j < pattern.length && pattern[j] == '{') {
          final close = pattern.indexOf('}', j);
          if (close > j &&
              RegExp(r'^\{\d+(,\d*)?\}$')
                  .hasMatch(pattern.substring(j, close + 1))) {
            quantified = true;
            j = close + 1;
          }
        }
        if (quantified && hadQuantifier) return true;
        if (quantified && altDup) return true;
        if (quantified && groupHasQuantifier.isNotEmpty) {
          groupHasQuantifier[groupHasQuantifier.length - 1] = true;
        }
        lastAtomHead = '(';
        i++;
        continue;
      }
      if (char == '|' && groupAltHeads.isNotEmpty) {
        // 记录本分支首原子：分支首原子在 '|' 前无法回看，改在
        // 分支开始时记录（见下方 lastAtomHead 为 null 的处理）。
        i++;
        lastAtomHead = null;
        continue;
      }
      if (char == '+' || char == '*' || char == '{') {
        if (groupHasQuantifier.isNotEmpty) {
          groupHasQuantifier[groupHasQuantifier.length - 1] = true;
        }
        final isGreedyDot = (char == '+' || char == '*') &&
            lastAtomHead == '.' &&
            (i + 1 >= pattern.length || pattern[i + 1] != '?');
        if (isGreedyDot) {
          // 只计相邻串联的 .*.*.*：中间隔着字面量锚点的
          // .*第(.*)章.* 是常见合法写法，不算高危。
          greedyDots = prevWasGreedyDot ? greedyDots + 1 : 1;
          if (greedyDots >= 3) return true;
          prevWasGreedyDot = true;
        } else if (char != '{') {
          prevWasGreedyDot = false;
        }
        i++;
        continue;
      }
      if (char != '.' ) prevWasGreedyDot = false;
      if (lastAtomHead == null && groupAltHeads.isNotEmpty) {
        final heads = groupAltHeads[groupAltHeads.length - 1];
        if (heads.contains(char)) {
          groupAltDup[groupAltDup.length - 1] = true;
        } else {
          heads.add(char);
        }
      }
      lastAtomHead = char;
      i++;
    }
    return false;
  }

  /// JSON 文本嵌套深度是否超限（字符串内的括号不计）。
  /// jsonDecode 对深嵌套（[[[[...]]]]）递归解析会爆栈闪退，
  /// 解码前先扫一遍深度，超限按坏数据处理。
  static bool jsonNestingTooDeep(String text, [int maxDepth = 256]) {
    var depth = 0;
    var inString = false;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (inString) {
        if (char == r'\') {
          i++;
        } else if (char == '"') {
          inString = false;
        }
        continue;
      }
      if (char == '"') {
        inString = true;
      } else if (char == '{' || char == '[') {
        depth++;
        if (depth > maxDepth) return true;
      } else if (char == '}' || char == ']') {
        if (depth > 0) depth--;
      }
    }
    return false;
  }

  static String _expandReplacement(String replacement, Match match) {
    final buffer = StringBuffer();
    for (var i = 0; i < replacement.length; i++) {
      final char = replacement[i];
      if (char == r'$' && i + 1 < replacement.length) {
        final next = replacement[i + 1];
        if (next == r'$') {
          buffer.write(r'$');
          i++;
          continue;
        }
        final group = int.tryParse(next);
        if (group != null && group <= match.groupCount) {
          buffer.write(match.group(group) ?? '');
          i++;
          continue;
        }
      }
      buffer.write(char);
    }
    return buffer.toString();
  }

  void savePurifyRule(PurifyRule rule) {
    final index = purifyRules.indexWhere((item) => item.id == rule.id);
    if (index >= 0) {
      purifyRules = [...purifyRules]..[index] = rule;
    } else {
      purifyRules = [...purifyRules, rule];
    }
    _changed();
  }

  void deletePurifyRule(String id) {
    purifyRules = purifyRules.where((rule) => rule.id != id).toList();
    _changed();
  }

  // ---------- 工具 ----------

  /// 容忍前后杂质地提取 JSON：先整段解，失败再截取首个 {/[ 到末个 }/]。
  static Object? _extractJson(String text) {
    if (text.length > _maxStoreBytes) {
      throw const FormatException('JSON 文本过大');
    }
    if (jsonNestingTooDeep(text)) {
      throw const FormatException('JSON 嵌套过深');
    }
    final trimmed = text.trim();
    try {
      return jsonDecode(trimmed);
    } catch (_) {}
    final firstObj = trimmed.indexOf('{');
    final firstArr = trimmed.indexOf('[');
    int start;
    if (firstObj < 0) {
      start = firstArr;
    } else if (firstArr < 0) {
      start = firstObj;
    } else {
      start = firstObj < firstArr ? firstObj : firstArr;
    }
    if (start < 0) {
      throw const FormatException('文本里没有 JSON');
    }
    final isArray = trimmed[start] == '[';
    final end = trimmed.lastIndexOf(isArray ? ']' : '}');
    if (end <= start) {
      throw const FormatException('JSON 不完整');
    }
    try {
      return jsonDecode(trimmed.substring(start, end + 1));
    } catch (e) {
      throw FormatException('JSON 解析失败：$e');
    }
  }
}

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
  static Future<NovelStore> instance() async {
    if (_instance != null) return _instance!;
    final support = await getApplicationSupportDirectory();
    final root = Directory(path.join(support.path, 'novel'));
    for (final sub in ['sources', 'books', 'cache', 'fonts']) {
      await Directory(path.join(root.path, sub)).create(recursive: true);
    }
    final store = NovelStore._(root);
    await store._load();
    return _instance = store;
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

  Future<void> _load() async {
    try {
      if (!await _storeFile.exists()) return;
      final json = jsonDecode(await _storeFile.readAsString());
      if (json is! Map) return;
      _applyData(json.cast<String, dynamic>());
    } catch (_) {
      // 存储损坏时以空状态启动，不挡使用。
    }
  }

  void _applyData(Map<String, dynamic> json) {
    List<T> parseList<T>(
      String key,
      T Function(Map<String, dynamic>) fromJson,
    ) => [
          for (final item in (json[key] as List? ?? const []))
            if (item is Map) fromJson(item.cast<String, dynamic>()),
        ];
    if (json['sources'] is List) {
      sources = parseList('sources', BookSource.fromJson);
    }
    if (json['shelf'] is List) {
      shelf = parseList('shelf', NovelBook.fromJson);
    }
    if (json['purifyRules'] is List) {
      purifyRules = parseList('purifyRules', PurifyRule.fromJson);
    }
    if (json['bookmarks'] is List) {
      bookmarks = parseList('bookmarks', NovelBookmark.fromJson);
    }
    if (json['sourceVars'] is Map) {
      sourceVars = {
        for (final entry in (json['sourceVars'] as Map).entries)
          '${entry.key}': '${entry.value ?? ''}',
      };
    }
    if (json['sourceCookies'] is Map) {
      sourceCookies = {
        for (final entry in (json['sourceCookies'] as Map).entries)
          '${entry.key}': '${entry.value ?? ''}',
      };
    }
    final settings = json['settings'];
    if (settings is Map) {
      fontSize = (settings['fontSize'] as num?)?.toDouble() ?? fontSize;
      lineHeight = (settings['lineHeight'] as num?)?.toDouble() ?? lineHeight;
      final theme = '${settings['themeName'] ?? ''}';
      if (themeNames.contains(theme)) themeName = theme;
      fontName = '${settings['fontName'] ?? ''}';
      final mode = '${settings['pageMode'] ?? ''}';
      if (mode == 'scroll' || mode == 'page') pageMode = mode;
      ttsRate = (settings['ttsRate'] as num?)?.toDouble() ?? ttsRate;
      ttsPitch = (settings['ttsPitch'] as num?)?.toDouble() ?? ttsPitch;
      paragraphSpacing =
          (settings['paragraphSpacing'] as num?)?.toDouble() ??
              paragraphSpacing;
      letterSpacing =
          (settings['letterSpacing'] as num?)?.toDouble() ?? letterSpacing;
      marginHorizontal =
          (settings['marginHorizontal'] as num?)?.toDouble() ??
              marginHorizontal;
      marginVertical =
          (settings['marginVertical'] as num?)?.toDouble() ?? marginVertical;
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
      customBg = (settings['customBg'] as num?)?.toInt() ?? customBg;
      customFg = (settings['customFg'] as num?)?.toInt() ?? customFg;
      firstLineIndent = settings['firstLineIndent'] as bool? ?? firstLineIndent;
      punctuationRules =
          settings['punctuationRules'] as bool? ?? punctuationRules;
      mixedSpacing = settings['mixedSpacing'] as bool? ?? mixedSpacing;
      volumeKeyTurn = settings['volumeKeyTurn'] as bool? ?? volumeKeyTurn;
      keepScreenOn = settings['keepScreenOn'] as bool? ?? keepScreenOn;
      safeAreaPadding = settings['safeAreaPadding'] as bool? ?? safeAreaPadding;
      immersiveMode = settings['immersiveMode'] as bool? ?? immersiveMode;
      final fonts = settings['importedFonts'];
      if (fonts is List) {
        importedFonts = [
          for (final item in fonts)
            if (item is Map)
              {
                'name': '${item['name'] ?? ''}',
                'file': '${item['file'] ?? ''}',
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
  bool _writing = false;
  bool _writeAgain = false;

  Future<void> _write() async {
    if (_writing) {
      _writeAgain = true;
      return;
    }
    _writing = true;
    try {
      await _storeFile.writeAsString(jsonEncode(_toData()));
    } catch (_) {
      // 写失败不抛，下一轮变更会再写。
    } finally {
      _writing = false;
      if (_writeAgain) {
        _writeAgain = false;
        unawaited(_write());
      }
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
    final decoded = _extractJson(text);
    final items = <Map<String, dynamic>>[];
    void collect(Object? value) {
      if (value is Map) {
        final map = value.cast<String, dynamic>();
        if ('${map['bookSourceUrl'] ?? ''}'.trim().isNotEmpty) {
          items.add(map);
          return;
        }
        // 包裹层：{"bookSources": [...]} 之类，找第一个对象数组。
        for (final inner in map.values) {
          if (inner is List) collect(inner);
        }
      } else if (value is List) {
        for (final item in value) {
          collect(item);
        }
      }
    }

    collect(decoded);
    if (items.isEmpty) {
      throw const FormatException('没有解析到书源（缺少 bookSourceUrl）');
    }
    final byUrl = {for (final source in sources) source.url: source};
    var count = 0;
    for (final item in items) {
      final incoming = BookSource.fromLegado(item, origin: origin);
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
        chapterIndex: chapterIndex,
        chapterOffset: offset.clamp(0.0, 1.0).toDouble(),
        lastReadTitle: title,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
    _changedDebounced(notify: true);
  }

  // ---------- 章节缓存 ----------

  File _cacheFile(String bookId, String chapterUrl) {
    final digest =
        md5.convert(utf8.encode('v2|$bookId|$chapterUrl')).toString();
    return File(path.join(cacheDir.path, '$digest.txt'));
  }

  Future<void> cacheChapter(
    String bookId,
    String chapterUrl,
    String content,
  ) async {
    try {
      await cacheDir.create(recursive: true);
      await _cacheFile(bookId, chapterUrl).writeAsString(content);
    } catch (_) {}
  }

  Future<String?> getCachedChapter(String bookId, String chapterUrl) async {
    try {
      final file = _cacheFile(bookId, chapterUrl);
      if (!await file.exists()) return null;
      final text = await file.readAsString();
      return text.isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  Future<int> cacheSize() async {
    var total = 0;
    try {
      await for (final entity in cacheDir.list(recursive: true)) {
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
      }
    } catch (_) {}
    return count;
  }

  Future<void> clearCache() async {
    try {
      await cacheDir.delete(recursive: true);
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
      for (final font in importedFonts) {
        final file = File(path.join(fontsDir.path, font['file'] ?? ''));
        if (await file.exists()) {
          fonts.add({
            'name': font['name'] ?? '',
            'file': font['file'] ?? '',
            'base64': base64Encode(await file.readAsBytes()),
          });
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
    final decoded = _extractJson(text);
    if (decoded is! Map) {
      throw const FormatException('备份格式不对');
    }
    await createSnapshot();
    final data = decoded.cast<String, dynamic>();
    _applyData(data);
    final fonts = data['fontsBase64'];
    if (fonts is List) {
      await fontsDir.create(recursive: true);
      for (final font in fonts) {
        if (font is! Map) continue;
        final fileName = path.basename('${font['file'] ?? ''}');
        final encoded = '${font['base64'] ?? ''}';
        if (fileName.isEmpty || encoded.isEmpty) continue;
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
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final file = File(path.join(snapshotsDir.path, 'snapshot-$stamp.json'));
      await file.writeAsString(await exportBackup(), flush: true);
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
    if (snapshots.isEmpty) return false;
    final text = await snapshots.first.readAsString();
    final decoded = _extractJson(text);
    if (decoded is! Map) return false;
    _applyData(decoded.cast<String, dynamic>());
    _changed();
    return true;
  }

  // ---------- 字体 ----------

  /// 复制字体文件到 novel/fonts/ 并登记，返回 family 名（文件名去扩展名）。
  Future<String> importFontFile(String sourcePath, String name) async {
    await fontsDir.create(recursive: true);
    final family = path.basenameWithoutExtension(name);
    final ext = path.extension(name).toLowerCase();
    final destName = '$family$ext';
    await File(sourcePath).copy(path.join(fontsDir.path, destName));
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
        await File(path.join(fontsDir.path, target['file'] ?? '')).delete();
      } catch (_) {}
    }
  }

  // ---------- 源变量 / Cookie ----------

  String getSourceVar(String sourceId, String key) =>
      sourceVars['$sourceId|$key'] ?? '';

  void setSourceVar(String sourceId, String key, String value) {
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
    var result = content;
    for (final rule in purifyRules) {
      if (!rule.enabled || rule.pattern.isEmpty) continue;
      final inScope = switch (rule.scopeType) {
        'source' =>
          rule.scopeValue == book.sourceId || rule.scopeValue == book.sourceName,
        'book' => rule.scopeValue == book.id || rule.scopeValue == book.name,
        _ => true,
      };
      if (!inScope) continue;
      RegExp regex;
      try {
        regex = RegExp(rule.pattern, multiLine: true);
      } catch (_) {
        continue;
      }
      result = result.replaceAllMapped(regex, (match) {
        return _expandReplacement(rule.replacement, match);
      });
    }
    return result;
  }

  /// 净化预览：按模拟的书源/书籍作用域应用启用规则。
  /// sourceName/bookName 为空表示不限（只跑全局规则）。
  String previewPurify(
    String content, {
    String sourceName = '',
    String bookName = '',
  }) {
    var result = content;
    for (final rule in purifyRules) {
      if (!rule.enabled || rule.pattern.isEmpty) continue;
      final inScope = switch (rule.scopeType) {
        'source' =>
          sourceName.isNotEmpty && rule.scopeValue == sourceName,
        'book' => bookName.isNotEmpty && rule.scopeValue == bookName,
        _ => true,
      };
      if (!inScope) continue;
      RegExp regex;
      try {
        regex = RegExp(rule.pattern, multiLine: true);
      } catch (_) {
        continue;
      }
      result = result.replaceAllMapped(regex, (match) {
        return _expandReplacement(rule.replacement, match);
      });
    }
    return result;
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

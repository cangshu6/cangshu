import 'dart:convert';

/// 仓鼠小说数据模型：Legado（阅读）书源、书架书籍、净化规则等。
/// 与影视/漫画/音乐完全独立存储（见 novel_store.dart）。

String _s(Object? v) => v == null ? '' : '$v';

int _i(Object? v, [int fallback = 0]) {
  if (v is num) {
    if (v is double && !v.isFinite) return fallback;
    // 超出安全整数范围的值钳制，避免平台差异（JS 编译会溢出）。
    final n = v.toDouble();
    if (n > 9007199254740991) return 9007199254740991;
    if (n < -9007199254740991) return -9007199254740991;
    return v.toInt();
  }
  return int.tryParse('${v ?? ''}'.trim()) ?? fallback;
}

double _d(Object? v, [double fallback = 0]) {
  if (v is num) {
    final n = v.toDouble();
    return n.isFinite ? n : fallback;
  }
  final parsed = double.tryParse('${v ?? ''}'.trim());
  return parsed != null && parsed.isFinite ? parsed : fallback;
}

/// 章节下标钳制：损坏数据里的负数/天文数字不能进阅读器下标运算。
int _chapterIndex(Object? v) {
  final n = _i(v);
  if (n < 0) return 0;
  if (n > 1000000) return 1000000;
  return n;
}

/// 章内偏移钳制到 0~1，非有限数回 0。
double _offset(Object? v) {
  final n = _d(v);
  if (n < 0) return 0;
  if (n > 1) return 1;
  return n;
}

bool _b(Object? v, [bool fallback = false]) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  final text = '${v ?? ''}'.trim().toLowerCase();
  if (text == 'true' || text == '1') return true;
  if (text == 'false' || text == '0') return false;
  return fallback;
}

/// rule* 字段归一化：Legado 里通常是对象，也可能是单个字符串，
/// 对象里的值可能是字符串，也可能是嵌套对象/数组（非字符串 jsonEncode）。
Map<String, String> _ruleMap(Object? v) {
  if (v == null) return <String, String>{};
  if (v is String) {
    return v.trim().isEmpty ? <String, String>{} : {'_raw': v};
  }
  if (v is Map) {
    final out = <String, String>{};
    v.forEach((key, value) {
      if (value == null) return;
      if (value is String) {
        out['$key'] = value;
        return;
      }
      try {
        out['$key'] = jsonEncode(value);
      } catch (_) {
        // 深嵌套/不可编码值：丢弃该键，不让一条坏规则拖垮整源导入。
      }
    });
    return out;
  }
  try {
    return {'_raw': jsonEncode(v)};
  } catch (_) {
    return <String, String>{};
  }
}

Map<String, String> _stringMap(Object? v) {
  if (v is! Map) return <String, String>{};
  final out = <String, String>{};
  v.forEach((key, value) {
    if (value == null) return;
    if (value is String) {
      out['$key'] = value;
    } else if (value is Map || value is List) {
      try {
        out['$key'] = jsonEncode(value);
      } catch (_) {}
    } else {
      out['$key'] = '$value';
    }
  });
  return out;
}

/// raw 原始 JSON 安全拷贝：键强制转 String。
/// 旧写法 `(map).cast<String, dynamic>()` 是惰性强转，键非字符串时
/// 要到导出/写盘 jsonEncode 才抛错，且离出错点很远。
Map<String, dynamic> _rawMap(Object? v) {
  if (v is! Map) return <String, dynamic>{};
  return {for (final entry in v.entries) '${entry.key}': entry.value};
}

/// 由书源 url 生成稳定 id（FNV-1a 64 位十六进制）。
/// url 先去空白、去尾部斜杠，同一书源重复导入 id 不变。
String bookSourceIdFromUrl(String url) {
  var normalized = url.trim();
  while (normalized.length > 1 && normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  var hash = 0xcbf29ce484222325;
  for (final byte in utf8.encode(normalized)) {
    hash ^= byte;
    hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return 'src-${hash.toRadixString(16).padLeft(16, '0')}';
}

/// Legado 书源。零内置：全部来自用户导入。
class BookSource {
  const BookSource({
    required this.id,
    required this.name,
    required this.url,
    this.group = '',
    this.type = 0,
    this.enabled = true,
    this.enabledExplore = true,
    this.weight = 0,
    this.searchUrl = '',
    this.exploreUrl = '',
    this.header = '',
    this.jsLib = '',
    this.loginUrl = '',
    this.ruleSearch = const {},
    this.ruleExplore = const {},
    this.ruleBookInfo = const {},
    this.ruleToc = const {},
    this.ruleContent = const {},
    this.raw = const {},
    this.origin = '文件导入',
    this.importedAt = 0,
    this.updatedAt = 0,
  });

  /// 由 url 生成（见 [bookSourceIdFromUrl]）。
  final String id;
  final String name;

  /// bookSourceUrl，相对链接补全的基准。
  final String url;
  final String group;

  /// bookSourceType：0 文本 / 1 音频 / 2 图片 / 3 文件。
  final int type;
  final bool enabled;
  final bool enabledExplore;
  final int weight;
  final String searchUrl;
  final String exploreUrl;

  /// header 字段原文（JSON 字符串或 @js: 代码），请求时解析合并。
  final String header;
  final String jsLib;
  final String loginUrl;
  final Map<String, String> ruleSearch;
  final Map<String, String> ruleExplore;
  final Map<String, String> ruleBookInfo;
  final Map<String, String> ruleToc;
  final Map<String, String> ruleContent;

  /// 导入时的原始 Legado JSON，导出书源时原样回吐（合并开关状态）。
  final Map<String, dynamic> raw;

  /// 导入来源标注（文件导入/链接导入/粘贴导入等）。
  final String origin;
  final int importedAt;
  final int updatedAt;

  bool get isText => type == 0;

  factory BookSource.fromLegado(
    Map<String, dynamic> json, {
    String origin = '文件导入',
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final url = _s(json['bookSourceUrl']).trim();
    return BookSource(
      id: bookSourceIdFromUrl(url),
      name: _s(json['bookSourceName']).trim(),
      url: url,
      group: _s(json['bookSourceGroup']).trim(),
      type: _i(json['bookSourceType']),
      enabled: _b(json['enabled'], true),
      enabledExplore: _b(json['enabledExplore'], true),
      weight: _i(json['weight']),
      searchUrl: _s(json['searchUrl']),
      exploreUrl: _s(json['exploreUrl']),
      header: _s(json['header']),
      jsLib: _s(json['jsLib']),
      loginUrl: _s(json['loginUrl']),
      ruleSearch: _ruleMap(json['ruleSearch']),
      ruleExplore: _ruleMap(json['ruleExplore']),
      ruleBookInfo: _ruleMap(json['ruleBookInfo']),
      ruleToc: _ruleMap(json['ruleToc']),
      ruleContent: _ruleMap(json['ruleContent']),
      raw: _rawMap(json),
      origin: origin,
      importedAt: now,
      updatedAt: now,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'group': group,
        'type': type,
        'enabled': enabled,
        'enabledExplore': enabledExplore,
        'weight': weight,
        'searchUrl': searchUrl,
        'exploreUrl': exploreUrl,
        'header': header,
        'jsLib': jsLib,
        'loginUrl': loginUrl,
        'ruleSearch': ruleSearch,
        'ruleExplore': ruleExplore,
        'ruleBookInfo': ruleBookInfo,
        'ruleToc': ruleToc,
        'ruleContent': ruleContent,
        'raw': raw,
        'origin': origin,
        'importedAt': importedAt,
        'updatedAt': updatedAt,
      };

  factory BookSource.fromJson(Map<String, dynamic> json) {
    final url = _s(json['url']).trim();
    return BookSource(
      id: _s(json['id']).isEmpty ? bookSourceIdFromUrl(url) : _s(json['id']),
      name: _s(json['name']),
      url: url,
      group: _s(json['group']),
      type: _i(json['type']),
      enabled: _b(json['enabled'], true),
      enabledExplore: _b(json['enabledExplore'], true),
      weight: _i(json['weight']),
      searchUrl: _s(json['searchUrl']),
      exploreUrl: _s(json['exploreUrl']),
      header: _s(json['header']),
      jsLib: _s(json['jsLib']),
      loginUrl: _s(json['loginUrl']),
      ruleSearch: _stringMap(json['ruleSearch']),
      ruleExplore: _stringMap(json['ruleExplore']),
      ruleBookInfo: _stringMap(json['ruleBookInfo']),
      ruleToc: _stringMap(json['ruleToc']),
      ruleContent: _stringMap(json['ruleContent']),
      raw: _rawMap(json['raw']),
      origin: _s(json['origin']).isEmpty ? '文件导入' : _s(json['origin']),
      importedAt: _i(json['importedAt']),
      updatedAt: _i(json['updatedAt']),
    );
  }

  /// 导出为 Legado 格式：以原始 JSON 为底，合并当前开关/权重状态。
  Map<String, dynamic> toLegadoJson() {
    final out = Map<String, dynamic>.from(raw);
    out['bookSourceName'] = name;
    out['bookSourceUrl'] = url;
    if (group.isNotEmpty) out['bookSourceGroup'] = group;
    out['bookSourceType'] = type;
    out['enabled'] = enabled;
    out['enabledExplore'] = enabledExplore;
    out['weight'] = weight;
    if (searchUrl.isNotEmpty) out['searchUrl'] = searchUrl;
    if (exploreUrl.isNotEmpty) out['exploreUrl'] = exploreUrl;
    if (header.isNotEmpty) out['header'] = header;
    if (jsLib.isNotEmpty) out['jsLib'] = jsLib;
    if (loginUrl.isNotEmpty) out['loginUrl'] = loginUrl;
    void putRule(String key, Map<String, String> rule) {
      if (rule.isEmpty) return;
      if (rule.length == 1 && rule.containsKey('_raw')) {
        out[key] = rule['_raw'];
      } else {
        out[key] = Map<String, String>.from(rule);
      }
    }

    putRule('ruleSearch', ruleSearch);
    putRule('ruleExplore', ruleExplore);
    putRule('ruleBookInfo', ruleBookInfo);
    putRule('ruleToc', ruleToc);
    putRule('ruleContent', ruleContent);
    return out;
  }

  BookSource copyWith({
    String? name,
    String? group,
    int? type,
    bool? enabled,
    bool? enabledExplore,
    int? weight,
    String? origin,
    int? importedAt,
    int? updatedAt,
  }) {
    return BookSource(
      id: id,
      name: name ?? this.name,
      url: url,
      group: group ?? this.group,
      type: type ?? this.type,
      enabled: enabled ?? this.enabled,
      enabledExplore: enabledExplore ?? this.enabledExplore,
      weight: weight ?? this.weight,
      searchUrl: searchUrl,
      exploreUrl: exploreUrl,
      header: header,
      jsLib: jsLib,
      loginUrl: loginUrl,
      ruleSearch: ruleSearch,
      ruleExplore: ruleExplore,
      ruleBookInfo: ruleBookInfo,
      ruleToc: ruleToc,
      ruleContent: ruleContent,
      raw: raw,
      origin: origin ?? this.origin,
      importedAt: importedAt ?? this.importedAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// 书架/搜索结果中的一本书（在线源或本地 txt/epub）。
class NovelBook {
  const NovelBook({
    required this.id,
    this.sourceId = '',
    this.sourceName = '',
    this.name = '',
    this.author = '',
    this.cover = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.wordCount = '',
    this.bookUrl = '',
    this.tocUrl = '',
    this.group = '未分组',
    this.localPath = '',
    this.localType = '',
    this.chapterIndex = 0,
    this.chapterOffset = 0,
    this.lastReadTitle = '',
    this.knownChapterCount = 0,
    this.hasUpdate = false,
    this.addedAt = 0,
    this.updatedAt = 0,
  });

  /// 在线书：sourceId + '|' + bookUrl；本地书：'local|' + localPath。
  final String id;
  final String sourceId;
  final String sourceName;
  final String name;
  final String author;
  final String cover;
  final String intro;
  final String kind;
  final String lastChapter;
  final String wordCount;
  final String bookUrl;
  final String tocUrl;
  final String group;

  /// 本地文件路径（novel/books/ 下），非空即本地书。
  final String localPath;

  /// '' 在线 / 'txt' / 'epub'。
  final String localType;

  /// 阅读进度：章节下标 + 章内偏移比例 0~1。
  final int chapterIndex;
  final double chapterOffset;
  final String lastReadTitle;

  /// 上次已知章节总数，用于更新提醒。
  final int knownChapterCount;
  final bool hasUpdate;
  final int addedAt;
  final int updatedAt;

  bool get isLocal => localPath.isNotEmpty;

  static String makeId({
    String sourceId = '',
    String bookUrl = '',
    String localPath = '',
  }) {
    if (localPath.isNotEmpty) return 'local|$localPath';
    return '$sourceId|$bookUrl';
  }

  factory NovelBook.online({
    required BookSource source,
    required String name,
    String author = '',
    String cover = '',
    String intro = '',
    String kind = '',
    String lastChapter = '',
    String wordCount = '',
    required String bookUrl,
    String tocUrl = '',
  }) {
    return NovelBook(
      id: makeId(sourceId: source.id, bookUrl: bookUrl),
      sourceId: source.id,
      sourceName: source.name,
      name: name,
      author: author,
      cover: cover,
      intro: intro,
      kind: kind,
      lastChapter: lastChapter,
      wordCount: wordCount,
      bookUrl: bookUrl,
      tocUrl: tocUrl,
    );
  }

  factory NovelBook.local({
    required String name,
    required String localPath,
    required String localType,
    String author = '',
    String cover = '',
    String intro = '',
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return NovelBook(
      id: makeId(localPath: localPath),
      sourceName: '本地',
      name: name,
      author: author,
      cover: cover,
      intro: intro,
      localPath: localPath,
      localType: localType,
      addedAt: now,
      updatedAt: now,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceId': sourceId,
        'sourceName': sourceName,
        'name': name,
        'author': author,
        'cover': cover,
        'intro': intro,
        'kind': kind,
        'lastChapter': lastChapter,
        'wordCount': wordCount,
        'bookUrl': bookUrl,
        'tocUrl': tocUrl,
        'group': group,
        'localPath': localPath,
        'localType': localType,
        'chapterIndex': chapterIndex,
        'chapterOffset': chapterOffset,
        'lastReadTitle': lastReadTitle,
        'knownChapterCount': knownChapterCount,
        'hasUpdate': hasUpdate,
        'addedAt': addedAt,
        'updatedAt': updatedAt,
      };

  factory NovelBook.fromJson(Map<String, dynamic> json) {
    final sourceId = _s(json['sourceId']);
    final bookUrl = _s(json['bookUrl']);
    final localPath = _s(json['localPath']);
    var id = _s(json['id']);
    if (id.isEmpty) {
      id = makeId(sourceId: sourceId, bookUrl: bookUrl, localPath: localPath);
    }
    final group = _s(json['group']);
    return NovelBook(
      id: id,
      sourceId: sourceId,
      sourceName: _s(json['sourceName']),
      name: _s(json['name']),
      author: _s(json['author']),
      cover: _s(json['cover']),
      intro: _s(json['intro']),
      kind: _s(json['kind']),
      lastChapter: _s(json['lastChapter']),
      wordCount: _s(json['wordCount']),
      bookUrl: bookUrl,
      tocUrl: _s(json['tocUrl']),
      group: group.isEmpty ? '未分组' : group,
      localPath: localPath,
      localType: _s(json['localType']),
      chapterIndex: _chapterIndex(json['chapterIndex']),
      chapterOffset: _offset(json['chapterOffset']),
      lastReadTitle: _s(json['lastReadTitle']),
      knownChapterCount: _chapterIndex(json['knownChapterCount']),
      hasUpdate: _b(json['hasUpdate']),
      addedAt: _i(json['addedAt']),
      updatedAt: _i(json['updatedAt']),
    );
  }

  NovelBook copyWith({
    String? sourceName,
    String? name,
    String? author,
    String? cover,
    String? intro,
    String? kind,
    String? lastChapter,
    String? wordCount,
    String? bookUrl,
    String? tocUrl,
    String? group,
    int? chapterIndex,
    double? chapterOffset,
    String? lastReadTitle,
    int? knownChapterCount,
    bool? hasUpdate,
    int? addedAt,
    int? updatedAt,
  }) {
    return NovelBook(
      id: id,
      sourceId: sourceId,
      sourceName: sourceName ?? this.sourceName,
      name: name ?? this.name,
      author: author ?? this.author,
      cover: cover ?? this.cover,
      intro: intro ?? this.intro,
      kind: kind ?? this.kind,
      lastChapter: lastChapter ?? this.lastChapter,
      wordCount: wordCount ?? this.wordCount,
      bookUrl: bookUrl ?? this.bookUrl,
      tocUrl: tocUrl ?? this.tocUrl,
      group: group ?? this.group,
      localPath: localPath,
      localType: localType,
      chapterIndex: chapterIndex == null
          ? this.chapterIndex
          : _chapterIndex(chapterIndex),
      chapterOffset:
          chapterOffset == null ? this.chapterOffset : _offset(chapterOffset),
      lastReadTitle: lastReadTitle ?? this.lastReadTitle,
      knownChapterCount: knownChapterCount ?? this.knownChapterCount,
      hasUpdate: hasUpdate ?? this.hasUpdate,
      addedAt: addedAt ?? this.addedAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// 目录中的一章（在线书）。
class NovelChapterRef {
  const NovelChapterRef({required this.title, required this.url});

  final String title;
  final String url;

  Map<String, dynamic> toJson() => {'title': title, 'url': url};

  factory NovelChapterRef.fromJson(Map<String, dynamic> json) =>
      NovelChapterRef(title: _s(json['title']), url: _s(json['url']));
}

/// 净化规则：正文正则替换。
class PurifyRule {
  const PurifyRule({
    required this.id,
    this.name = '',
    this.pattern = '',
    this.replacement = '',
    this.enabled = true,
    this.scopeType = 'global',
    this.scopeValue = '',
  });

  final String id;
  final String name;
  final String pattern;

  /// 替换文本，支持 $1..$9 引用捕获组、$$ 表示字面 $。
  final String replacement;
  final bool enabled;

  /// global 全局 / source 指定书源 / book 指定书籍。
  final String scopeType;

  /// scopeType=source 时为 sourceId 或书源名；
  /// scopeType=book 时为书籍 id 或书名。
  final String scopeValue;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'pattern': pattern,
        'replacement': replacement,
        'enabled': enabled,
        'scopeType': scopeType,
        'scopeValue': scopeValue,
      };

  factory PurifyRule.fromJson(Map<String, dynamic> json) {
    final scope = _s(json['scopeType']);
    return PurifyRule(
      id: _s(json['id']),
      name: _s(json['name']),
      pattern: _s(json['pattern']),
      replacement: _s(json['replacement']),
      enabled: _b(json['enabled'], true),
      scopeType:
          const {'global', 'source', 'book'}.contains(scope) ? scope : 'global',
      scopeValue: _s(json['scopeValue']),
    );
  }

  PurifyRule copyWith({
    String? name,
    String? pattern,
    String? replacement,
    bool? enabled,
    String? scopeType,
    String? scopeValue,
  }) {
    return PurifyRule(
      id: id,
      name: name ?? this.name,
      pattern: pattern ?? this.pattern,
      replacement: replacement ?? this.replacement,
      enabled: enabled ?? this.enabled,
      scopeType: scopeType ?? this.scopeType,
      scopeValue: scopeValue ?? this.scopeValue,
    );
  }
}

/// 本地书（txt/epub）解析出的一章。
class NovelLocalChapter {
  const NovelLocalChapter({required this.title, required this.content});

  final String title;
  final String content;
}

/// 阅读书签：某本书某章某位置（章内比例），带可选备注。
class NovelBookmark {
  const NovelBookmark({
    required this.id,
    required this.bookId,
    this.bookName = '',
    this.chapterIndex = 0,
    this.chapterTitle = '',
    this.offset = 0,
    this.note = '',
    this.excerpt = '',
    this.createdAt = 0,
  });

  final String id;
  final String bookId;
  final String bookName;
  final int chapterIndex;
  final String chapterTitle;

  /// 章内进度比例 0~1。
  final double offset;
  final String note;

  /// 书签处正文摘录（列表展示用）。
  final String excerpt;
  final int createdAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'bookId': bookId,
        'bookName': bookName,
        'chapterIndex': chapterIndex,
        'chapterTitle': chapterTitle,
        'offset': offset,
        'note': note,
        'excerpt': excerpt,
        'createdAt': createdAt,
      };

  factory NovelBookmark.fromJson(Map<String, dynamic> json) => NovelBookmark(
        id: _s(json['id']),
        bookId: _s(json['bookId']),
        bookName: _s(json['bookName']),
        chapterIndex: _chapterIndex(json['chapterIndex']),
        chapterTitle: _s(json['chapterTitle']),
        offset: _offset(json['offset']),
        note: _s(json['note']),
        excerpt: _s(json['excerpt']),
        createdAt: _i(json['createdAt']),
      );
}

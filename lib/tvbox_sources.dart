import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'core_bridge.dart' show AppFailure;
import 'models.dart';
import 'py_sources.dart';
import 'source_modules.dart';
import 'tv/tv_store.dart';
import 'zh_script.dart';

/// 仓鼠 TVBox 订阅 / 采集站 Dart 层。
///
/// 两件事：
/// 1. 采集站（MacCMS provide API，TVBox site type 0/1）：纯 Dart
///    HTTP 适配 categories/catalog/detail/resolve，不经 Go 核心、
///    不经 Python。存储 appSupport/tvbox/<scope>/<id>/manifest.json，
///    按子软件物理分开（video/comic/anime/shortdrama），与 py 源的
///    pymodules/ 同样不进核心 modules/ 目录。
///    id 形如 tvbox-<scope>-<sha256(api+name) 前 12 位>，全局唯一。
/// 2. TVBox 订阅导入：解析订阅 JSON（容忍 // 与 /* */ 注释、多仓
///    storeHouse/urls），sites 逐个分发——py 源下载后交
///    [PySources.importBytes]、采集站落盘 manifest、Jar/JS 爬虫
///    进跳过清单（仓鼠不运行 csp_ Jar 与 cat.js/drpy 格式）；
///    parses 保存供采集站 resolve 用，doh 只保存不启用，
///    lives 交电视子软件 [TvStore.addFromUrl]。
///
/// 品牌清理与 py 源一致：返回数据层过滤蝴蝶影视/TG/零宽字符，
/// 不进 UI；站名清完为空时退回订阅里的 key。
class TvBoxSiteInfo {
  const TvBoxSiteInfo({
    required this.id,
    required this.scope,
    required this.name,
    required this.api,
    required this.type,
    required this.dir,
    this.origin = '',
    this.adult = false,
  });
  final String id;
  final String scope;
  final String name;

  /// 采集站接口基址，可能已带 ?ac= 等参数，拼参数时见 _apiUrl。
  final String api;

  /// TVBox site type：0=XML、1=JSON。本层两种都先按 JSON 接口
  /// 尝试，响应是 XML 时走 XML 解析（见 _fetchMap / _xml*）。
  final int type;
  final String dir;

  /// 导入来源（订阅地址），仅记录，不参与请求。
  final String origin;
  final bool adult;
  bool get comic => scope == 'comic';
  bool get shortDrama => scope == 'shortdrama';

  SourceSite toSite() => SourceSite(
    id,
    name,
    'TVBox 采集站',
    available: true,
    pagedSearch: true,
    adult: adult,
    comic: comic,
    shortDrama: shortDrama,
    scope: scope,
    tvbox: true,
  );

  SourceModule toModule() => SourceModule(
    id: id,
    name: name,
    version: 'tvbox',
    description: 'TVBox 采集站',
    capabilities: const ['search'],
    adult: adult,
    comic: comic,
    shortDrama: shortDrama,
    installed: true,
    origin: origin,
    scope: scope,
    // 同 py 源：token = id，installModule 靠它识别，
    // 漏设会以空 token 落到 Go 核心报「安装包已失效」。
    token: id,
    tvbox: true,
  );
}

/// 订阅里一个 site 的分类（见 [TvBoxSources.classifySite]）。
enum TvBoxSiteKind { py, collect, jar, js, other }

/// 一份 TVBox 订阅解析后的纯数据（[TvBoxSources.parseSubscription]）。
///
/// 多仓格式（storeHouse/urls）只填 [warehouses]，其余为空；
/// 普通格式填 sites/parses/lives/doh/spider，[warehouses] 为空。
class TvBoxSubscription {
  const TvBoxSubscription({
    this.warehouses = const [],
    this.sites = const [],
    this.parses = const [],
    this.lives = const [],
    this.doh = const [],
    this.spider = '',
  });
  final List<({String name, String url})> warehouses;
  final List<Map<String, dynamic>> sites;
  final List<Map<String, dynamic>> parses;
  final List<Map<String, dynamic>> lives;

  /// DoH 条目原样保留（一般是 [{name,url}]），导入时只落盘不启用。
  final List<dynamic> doh;

  /// 订阅自带的 Jar spider 地址（仓鼠不运行，仅记录/报告跳过）。
  final String spider;
  bool get isWarehouse => warehouses.isNotEmpty;
}

/// 一次订阅导入的报告。失败/跳过逐条记录，不中断其余条目。
class TvBoxImportReport {
  final List<String> pyInstalled = [];
  final List<String> collectInstalled = [];
  final List<({String name, String reason})> skipped = [];
  final List<({String name, String error})> failed = [];
  int livesImported = 0;
  int parsesSaved = 0;
  int dohSaved = 0;
  int warehouses = 0;

  void merge(TvBoxImportReport other) {
    pyInstalled.addAll(other.pyInstalled);
    collectInstalled.addAll(other.collectInstalled);
    skipped.addAll(other.skipped);
    failed.addAll(other.failed);
    livesImported += other.livesImported;
    parsesSaved += other.parsesSaved;
    dohSaved += other.dohSaved;
    warehouses += other.warehouses;
  }

  /// 中文多行汇总，跳过/失败逐条列出（给导入完成弹窗直接显示）。
  String summaryText() {
    final lines = <String>[
      '导入完成',
      'py 源：${pyInstalled.length} 个',
      '采集站：${collectInstalled.length} 个',
      '直播源：$livesImported 个（已导入电视）',
      '解析接口：$parsesSaved 个（已保存，采集站非直链时用）',
      'DoH：$dohSaved 个（仅保存，未启用）',
      if (warehouses > 0) '多仓：$warehouses 个',
      '跳过：${skipped.length} 个',
      for (final item in skipped) '- ${item.name}：${item.reason}',
      '失败：${failed.length} 个',
      for (final item in failed) '- ${item.name}：${item.error}',
    ];
    return zh(lines.join('\n'));
  }
}

class TvBoxSources {
  TvBoxSources._();
  static final TvBoxSources instance = TvBoxSources._();
  static const scopes = ['video', 'comic', 'anime', 'shortdrama'];

  static const _userAgent =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
      'Chrome/120.0 Mobile Safari/537.36';
  static const _timeout = Duration(seconds: 25);
  static const _downloadTimeout = Duration(seconds: 30);
  static const _maxSubscriptionBytes = 8 * 1024 * 1024;
  static const _maxDownloadBytes = 16 * 1024 * 1024;

  /// 多仓递归深度上限（顶层订阅 depth=0，仓内再套仓逐层 +1）。
  static const _maxWarehouseDepth = 2;

  final Map<String, TvBoxSiteInfo> _byId = {};
  bool _loaded = false;

  static bool isTvBoxId(String id) => id.startsWith('tvbox-');
  bool isTvBox(String id) => _byId.containsKey(id);
  TvBoxSiteInfo? info(String id) => _byId[id];

  Future<Directory> _root() async {
    final support = await getApplicationSupportDirectory();
    return Directory(path.join(support.path, 'tvbox'));
  }

  static void _requireScope(String scope) {
    if (!scopes.contains(scope)) {
      throw AppFailure(zh('未知子软件 scope：$scope'));
    }
  }

  Future<Directory> _scopeDir(String scope) async {
    final root = await _root();
    return Directory(path.join(root.path, scope));
  }

  /// 扫描已装采集站并注册进 SourceSite（与 Go 源/py 源合并显示，
  /// 各注册表互不冲掉，见 SourceSite.installTvBox）。
  Future<void> refresh() async {
    final root = await _root();
    _byId.clear();
    for (final scope in scopes) {
      final dir = Directory(path.join(root.path, scope));
      if (!await dir.exists()) continue;
      await for (final entry in dir.list()) {
        if (entry is! Directory) continue;
        final manifestFile = File(path.join(entry.path, 'manifest.json'));
        if (!await manifestFile.exists()) continue;
        try {
          final json = jsonDecode(await manifestFile.readAsString());
          if (json is! Map) continue;
          final id = stringValue(json['id']);
          final api = stringValue(json['api']).trim();
          if (id.isEmpty || api.isEmpty) continue;
          _byId[id] = TvBoxSiteInfo(
            id: id,
            scope: scope,
            name: _cleanText(json['name']).isNotEmpty
                ? _cleanText(json['name'])
                : path.basename(entry.path),
            api: api,
            type: intValue(json['type']),
            dir: entry.path,
            origin: stringValue(json['origin']),
            adult: json['adult'] == true,
          );
        } catch (_) {
          // 坏 manifest 跳过，不拖垮整个列表。
        }
      }
    }
    _loaded = true;
    SourceSite.installTvBox([for (final info in _byId.values) info.toSite()]);
  }

  Future<void> ensureLoaded() async {
    if (!_loaded) await refresh();
  }

  List<TvBoxSiteInfo> list({String scope = ''}) => [
    for (final info in _byId.values)
      if (scope.isEmpty || info.scope == scope) info,
  ]..sort((a, b) => a.name.compareTo(b.name));

  Future<void> uninstall(String id) async {
    await ensureLoaded();
    final info = _byId[id];
    if (info == null) return;
    final dir = Directory(info.dir);
    if (await dir.exists()) await dir.delete(recursive: true);
    await refresh();
  }

  // ---- 品牌清理 ----

  /// 品牌词数据层过滤：蝴蝶影视/TG/零宽字符不进 UI（同 py 源，
  /// 另删独立出现的 TG 字样与清完后留下的空括号）。
  static String _cleanText(Object? value) {
    var text = stringValue(value);
    text = text
        .replaceAll(RegExp('[\\u200B-\\u200F\\uFEFF\\u2060]'), '')
        .replaceAll('蝴蝶影视', '')
        .replaceAll(RegExp(r't\.me/[\w]+', caseSensitive: false), '')
        .replaceAll(RegExp(r'TG\s*(群|频道|@[\w]+)', caseSensitive: false), '')
        .replaceAll(RegExp(r'\bTG\b', caseSensitive: false), '')
        .replaceAll(RegExp(r'【\s*】|\[\s*\]|\(\s*\)|（\s*）'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'^\s*[|·\-:：]\s*|\s*[|·\-:：]\s*$'), '')
        .trim();
    return text;
  }

  /// 订阅 site 显示名：name 清品牌后为空则用 key，再空给占位名。
  static String _siteName(Map<String, dynamic> site) {
    final name = _cleanText(site['name']);
    if (name.isNotEmpty) return name;
    final key = _cleanText(site['key']);
    return key.isNotEmpty ? key : '未命名站源';
  }

  static bool _looksAdult(String name, String key) => RegExp(
    r'成人|福利|伦理|色情|18\+|🔞|\bAV\b',
    caseSensitive: false,
  ).hasMatch('$name $key');

  // ---- HTTP ----

  /// GET 下载字节。移动 Chrome UA、gzip 自动解压（HttpClient 默认
  /// autoUncompress）、超时与大小上限；非 2xx/3xx 抛 AppFailure。
  Future<List<int>> _getBytes(
    String url, {
    Duration timeout = _timeout,
    int maxBytes = _maxDownloadBytes,
    Map<String, String> headers = const {},
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw AppFailure(zh('地址不是 http 链接：$url'));
    }
    final client = HttpClient()..connectionTimeout = timeout;
    client.userAgent = _userAgent;
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.acceptHeader, '*/*');
      headers.forEach(request.headers.set);
      final response = await request.close().timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 400) {
        throw AppFailure(zh('请求失败（HTTP ${response.statusCode}）'));
      }
      final bytes = <int>[];
      await for (final chunk in response.timeout(timeout)) {
        bytes.addAll(chunk);
        if (bytes.length > maxBytes) {
          throw AppFailure(
            zh('下载内容过大（超过 ${maxBytes ~/ (1024 * 1024)} MB）'),
          );
        }
      }
      return bytes;
    } on AppFailure {
      rethrow;
    } catch (error) {
      throw AppFailure(zh('联网请求失败：${_errorText(error)}'));
    } finally {
      client.close(force: true);
    }
  }

  Future<String> _getText(
    String url, {
    Duration timeout = _timeout,
    int maxBytes = _maxDownloadBytes,
    Map<String, String> headers = const {},
  }) async {
    final bytes = await _getBytes(
      url,
      timeout: timeout,
      maxBytes: maxBytes,
      headers: headers,
    );
    return utf8.decode(bytes, allowMalformed: true);
  }

  static String _errorText(Object error) {
    var text = error.toString().trim();
    // AppFailure.toString() 即 message；其余异常带类名前缀，保留
    // 原样方便定位，只截断防超长（如 SocketException 全文）。
    if (text.length > 200) text = '${text.substring(0, 200)}…';
    return text;
  }

  /// 接口基址拼参数：api 可能已带 ?ac=list 等参数，用 Uri 合并
  /// query（新参数覆盖同名旧参数，如 ac=list 改 ac=detail），
  /// 解析不了时退回 ?/& 字符串拼接。
  static String _apiUrl(String api, Map<String, String> params) {
    final base = api.trim();
    final uri = Uri.tryParse(base);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      final merged = <String, String>{...uri.queryParameters, ...params};
      return uri.replace(queryParameters: merged, fragment: '').toString();
    }
    final query = params.entries
        .map(
          (e) =>
              '${Uri.encodeQueryComponent(e.key)}='
              '${Uri.encodeQueryComponent(e.value)}',
        )
        .join('&');
    if (base.contains('?')) {
      return base.endsWith('?') || base.endsWith('&')
          ? '$base$query'
          : '$base&$query';
    }
    return '$base?$query';
  }

  static String _originOf(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) return '';
    return '${uri.origin}/';
  }

  Map<String, String> _headersFor(TvBoxSiteInfo info) => {
    HttpHeaders.userAgentHeader: _userAgent,
    if (_originOf(info.api).isNotEmpty)
      HttpHeaders.refererHeader: _originOf(info.api),
  };

  /// 响应文本尝试按 JSON 对象解析：剥 BOM、剥 // 与 /* */ 注释
  /// （状态机扫字符串，不误伤字符串里的 http://），前面有杂质时
  /// 从第一个 { 起截。不是 JSON 对象返回 null（调用方走 XML）。
  static Map<String, dynamic>? _tryJsonMap(String text) {
    var body = text.replaceFirst('\uFEFF', '').trim();
    if (body.startsWith('<')) return null;
    if (!body.startsWith('{')) {
      final start = body.indexOf('{');
      if (start < 0) return null;
      body = body.substring(start);
    }
    try {
      final decoded = jsonDecode(_stripTrailingCommas(_stripComments(body)));
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  Future<({Map<String, dynamic>? json, String text})> _fetchCollect(
    TvBoxSiteInfo info,
    Map<String, String> params,
  ) async {
    final text = await _getText(
      _apiUrl(info.api, params),
      headers: _headersFor(info),
    );
    return (json: _tryJsonMap(text), text: text);
  }

  // ---- XML（type 0 采集站 / JSON 接口回 XML 时） ----

  static String _decodeEntities(String text) {
    var result = text
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'");
    result = result.replaceAllMapped(RegExp(r'&#(\d+);'), (match) {
      final code = int.tryParse(match.group(1) ?? '');
      return code == null ? match.group(0)! : String.fromCharCode(code);
    });
    return result.replaceAll('&amp;', '&');
  }

  /// 取 XML 块里某标签的文本（剥 CDATA 与内层标签、解实体）。
  static String _xmlTag(String block, String tag) {
    final match = RegExp(
      '<$tag(?:\\s[^>]*)?>(.*?)</$tag>',
      dotAll: true,
    ).firstMatch(block);
    if (match == null) return '';
    var inner = match.group(1) ?? '';
    inner = inner.replaceAllMapped(
      RegExp(r'<!\[CDATA\[(.*?)\]\]>', dotAll: true),
      (m) => m.group(1) ?? '',
    );
    inner = inner.replaceAll(RegExp(r'<[^>]+>'), '');
    return _decodeEntities(inner).trim();
  }

  static String _xmlAttr(String tagText, String attr) {
    final match = RegExp(
      '$attr\\s*=\\s*"([^"]*)"',
    ).firstMatch(tagText);
    return match == null ? '' : _decodeEntities(match.group(1) ?? '');
  }

  static List<String> _xmlBlocks(String text, String tag) => [
    for (final match in RegExp(
      '<$tag(?:\\s[^>]*)?>.*?</$tag>',
      dotAll: true,
    ).allMatches(text))
      match.group(0)!,
  ];

  // ---- 采集站适配 ----

  TvBoxSiteInfo _require(String source) {
    final info = _byId[source];
    if (info == null) throw AppFailure(zh('TVBox 采集站未安装'));
    return info;
  }

  List<CatalogCategory> _categoriesFromJson(Map<String, dynamic> json) => [
    for (final row in listValue(json['class']))
      if (row is Map)
        CatalogCategory(
          stringValue(row['type_id'] ?? row['id']),
          _cleanText(row['type_name'] ?? row['name']),
        ),
  ];

  List<CatalogCategory> _categoriesFromXml(String text) => [
    for (final match in RegExp(
      r'<ty\s[^>]*>(.*?)</ty>',
      dotAll: true,
    ).allMatches(text))
      CatalogCategory(
        _xmlAttr(match.group(0)!, 'id'),
        _cleanText(_decodeEntities(
          (match.group(1) ?? '').replaceAll(RegExp(r'<[^>]+>'), ''),
        )),
      ),
  ];

  List<CatalogCategory> _tidyCategories(List<CatalogCategory> rows) {
    final seen = <String>{};
    return [
      for (final row in rows)
        if (row.id.isNotEmpty &&
            row.name.isNotEmpty &&
            row.id != '0' &&
            seen.add(row.id))
          row,
    ];
  }

  /// 分类：先 ac=list，拿不到 class 再试 ac=detail（无 ids 时
  /// MacCMS 同样回 class）；JSON 解析失败走 XML <ty> 解析。
  /// 两次都联网失败抛错，响应正常但没分类返回空表。
  Future<List<CatalogCategory>> categories(String source) async {
    await ensureLoaded();
    final info = _require(source);
    Object? lastError;
    var anySuccess = false;
    for (final params in [
      {'ac': 'list'},
      {'ac': 'detail', 'pg': '1'},
    ]) {
      try {
        final result = await _fetchCollect(info, params);
        final rows = _tidyCategories(
          result.json != null
              ? _categoriesFromJson(result.json!)
              : _categoriesFromXml(result.text),
        );
        anySuccess = true;
        if (rows.isNotEmpty) return rows;
      } catch (error) {
        lastError = error;
      }
    }
    if (!anySuccess && lastError != null) throw lastError;
    return const [];
  }

  String _absoluteCover(TvBoxSiteInfo info, String cover) {
    final text = cover.trim();
    if (text.isEmpty || text.startsWith('http')) return text;
    if (text.startsWith('//')) return 'https:$text';
    final base = Uri.tryParse(info.api);
    return base == null ? text : base.resolve(text).toString();
  }

  Drama _drama(TvBoxSiteInfo info, Map<String, dynamic> row) => Drama(
    id: stringValue(row['vod_id']),
    source: info.id,
    sourceId: stringValue(row['vod_id']),
    title: _cleanText(row['vod_name']),
    description: _cleanText(
      _decodeEntities(
        stringValue(row['vod_content'] ?? row['vod_blurb'])
            .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
            .replaceAll(RegExp(r'<[^>]+>'), ''),
      ),
    ),
    cover: _absoluteCover(info, stringValue(row['vod_pic'])),
    category: _cleanText(row['type_name']),
    score: stringValue(row['vod_score']),
    remark: _cleanText(row['vod_remarks'] ?? row['vod_note']),
    comic: info.comic,
  );

  Drama _dramaFromXml(TvBoxSiteInfo info, String block) => Drama(
    id: _xmlTag(block, 'id'),
    source: info.id,
    sourceId: _xmlTag(block, 'id'),
    title: _cleanText(_xmlTag(block, 'name')),
    description: _cleanText(_xmlTag(block, 'des')),
    cover: _absoluteCover(info, _xmlTag(block, 'pic')),
    category: _cleanText(_xmlTag(block, 'type')),
    remark: _cleanText(_xmlTag(block, 'note')),
    comic: info.comic,
  );

  /// 目录/搜索：query 非空走 wd 搜索，category 非空走 t 分类，
  /// 都空走最新列表。filters 采集站不支持，忽略（签名与 py 源一致）。
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    Map<String, String> filters = const {},
  }) async {
    await ensureLoaded();
    final info = _require(source);
    final params = <String, String>{'ac': 'detail', 'pg': '$page'};
    if (query.isNotEmpty) {
      params['wd'] = query;
    } else if (category.isNotEmpty) {
      params['t'] = category;
    }
    final result = await _fetchCollect(info, params);
    final List<Drama> items;
    var pageCount = 0;
    if (result.json != null) {
      final json = result.json!;
      pageCount = intValue(json['pagecount']);
      items = [
        for (final row in listValue(json['list']))
          if (row is Map) _drama(info, Map<String, dynamic>.from(row)),
      ];
    } else {
      final listTag = RegExp(r'<list\s[^>]*>').firstMatch(result.text);
      if (listTag != null) {
        pageCount = intValue(_xmlAttr(listTag.group(0)!, 'pagecount'));
      }
      items = [
        for (final block in _xmlBlocks(result.text, 'video'))
          _dramaFromXml(info, block),
      ];
    }
    final tidy = items
        .where((d) => d.id.isNotEmpty && d.title.isNotEmpty)
        .toList();
    return CatalogPage(
      tidy,
      // 没给 pagecount 时按满页（MacCMS 常见 20 条/页）猜还有下一页，
      // 下一页为空自然停。
      hasMore: pageCount > page || (pageCount == 0 && tidy.length >= 20),
      page: page,
    );
  }

  /// vod_play_from/vod_play_url 拆集：$$$ 分线路、# 分集、$ 分名址。
  /// 线路名/集名清品牌，多线路标题「线路名 · 集名」（同 py 源）。
  List<Episode> _episodes(List<String> froms, List<String> urls) {
    final episodes = <Episode>[];
    final multiLine = urls.where((u) => u.trim().isNotEmpty).length > 1;
    for (var i = 0; i < urls.length; i++) {
      var flag = i < froms.length ? _cleanText(froms[i]) : '';
      if (flag.isEmpty) flag = '线路${i + 1}';
      for (final part in urls[i].split('#')) {
        final seg = part.trim();
        if (seg.isEmpty) continue;
        final dollar = seg.indexOf(r'$');
        var title = dollar > 0 ? _cleanText(seg.substring(0, dollar)) : '';
        if (title.isEmpty) title = '正片';
        final epUrl = dollar > 0 ? seg.substring(dollar + 1).trim() : seg;
        if (epUrl.isEmpty) continue;
        episodes.add(
          Episode({
            'id': epUrl,
            'title': multiLine ? '$flag · $title' : title,
            'tvboxFlag': flag,
            'tvboxId': epUrl,
          }, episodes.length + 1),
        );
      }
    }
    return episodes;
  }

  Future<DramaDetail> detail(Drama drama) async {
    await ensureLoaded();
    final info = _require(drama.source);
    final sourceId = drama.sourceId.isNotEmpty ? drama.sourceId : drama.id;
    final result = await _fetchCollect(info, {
      'ac': 'detail',
      'ids': sourceId,
    });
    final Drama detailDrama;
    final List<Episode> episodes;
    if (result.json != null) {
      final rows = listValue(result.json!['list']);
      if (rows.isEmpty || rows.first is! Map) {
        throw AppFailure(zh('采集站详情为空'));
      }
      final row = Map<String, dynamic>.from(rows.first as Map);
      detailDrama = _drama(info, row);
      episodes = _episodes(
        stringValue(row['vod_play_from']).split(r'$$$'),
        stringValue(row['vod_play_url']).split(r'$$$'),
      );
    } else {
      final blocks = _xmlBlocks(result.text, 'video');
      if (blocks.isEmpty) throw AppFailure(zh('采集站详情为空'));
      final block = blocks.first;
      detailDrama = _dramaFromXml(info, block);
      final froms = <String>[];
      final urls = <String>[];
      for (final match in RegExp(
        r'<dd\s[^>]*>(.*?)</dd>',
        dotAll: true,
      ).allMatches(block)) {
        froms.add(_xmlAttr(match.group(0)!, 'flag'));
        var inner = match.group(1) ?? '';
        inner = inner.replaceAllMapped(
          RegExp(r'<!\[CDATA\[(.*?)\]\]>', dotAll: true),
          (m) => m.group(1) ?? '',
        );
        urls.add(_decodeEntities(inner).trim());
      }
      episodes = _episodes(froms, urls);
    }
    return DramaDetail(
      detailDrama.title.isEmpty ? drama : detailDrama,
      episodes,
    );
  }

  static final _directMedia = RegExp(
    r'\.(m3u8|mp4|mkv|flv|ts)(\?|#|$)',
    caseSensitive: false,
  );

  /// 播放解析：集址是直链媒体直接播；否则用已保存的 parses 逐个
  /// 拼 parse.url + encodeComponent(集址) 请求，响应 JSON 取 url
  /// 字段、或正则抽 m3u8/mp4。都失败如实抛错，不假装能播。
  Future<PlaybackPlan> resolve(Drama drama, Episode episode) async {
    await ensureLoaded();
    final info = _require(drama.source);
    final flag = stringValue(episode.raw['tvboxFlag']);
    var epUrl = stringValue(episode.raw['tvboxId']);
    if (epUrl.isEmpty) epUrl = episode.id;
    epUrl = epUrl.trim();
    if (epUrl.isEmpty) throw AppFailure(zh('这一集没有播放地址'));
    if (!epUrl.startsWith('http')) {
      final base = Uri.tryParse(info.api);
      if (base != null) epUrl = base.resolve(epUrl).toString();
    }
    final headers = _headersFor(info);
    if (_directMedia.hasMatch(epUrl)) {
      return PlaybackPlan(url: epUrl, headers: headers, label: flag);
    }
    if (!epUrl.startsWith('http')) {
      throw AppFailure(zh('这一集地址不是 http 链接，无法解析播放'));
    }
    final parses = await _loadParses(info.scope);
    if (parses.isEmpty) {
      throw AppFailure(
        zh('该集不是直链，需要解析，但还没有保存可用的解析接口'
            '（导入带 parses 的 TVBox 订阅后重试）'),
      );
    }
    // ext.flag 声明适用的解析排前面，其余作兜底逐个试。
    final ordered = [
      ...parses.where((p) => _parseApplies(p, flag)),
      ...parses.where((p) => !_parseApplies(p, flag)),
    ];
    for (final parse in ordered) {
      final parseUrl = stringValue(parse['url']).trim();
      if (!parseUrl.startsWith('http')) continue;
      try {
        final requestUrl = parseUrl.contains('{url}')
            ? parseUrl.replaceAll('{url}', Uri.encodeComponent(epUrl))
            : '$parseUrl${Uri.encodeComponent(epUrl)}';
        final text = await _getText(requestUrl, headers: headers);
        final resolved = _resolvedUrl(text, parseUrl);
        if (resolved.isNotEmpty && resolved != epUrl) {
          return PlaybackPlan(url: resolved, headers: headers, label: flag);
        }
      } catch (_) {
        // 单个解析接口失败继续试下一个，全部失败才抛错。
      }
    }
    throw AppFailure(
      zh('该集不是直链，需要解析，但已保存的 ${ordered.length} 个'
          '解析接口都没解析到播放地址'),
    );
  }

  bool _parseApplies(Map<String, dynamic> parse, String flag) {
    final ext = parse['ext'];
    if (ext is! Map) return true;
    final flags = listValue(ext['flag']).map(stringValue).toList();
    return flags.isEmpty || flags.contains(flag);
  }

  /// 解析接口响应里抽播放地址：JSON url 字段优先（data.url 兜底），
  /// 否则正则抽第一个 m3u8/mp4 直链。
  static String _resolvedUrl(String text, String parseUrl) {
    final json = _tryJsonMap(text);
    if (json != null) {
      var url = stringValue(json['url']).trim();
      if (url.isEmpty && json['data'] is Map) {
        url = stringValue((json['data'] as Map)['url']).trim();
      }
      if (url.isNotEmpty) {
        if (url.startsWith('//')) return 'https:$url';
        if (url.startsWith('http')) return url;
        final base = Uri.tryParse(parseUrl);
        if (base != null) return base.resolve(url).toString();
      }
    }
    final unescaped = text.replaceAll(r'\/', '/').replaceAll('&amp;', '&');
    final match = RegExp(
      r'''https?://[^\s"'<>\\]+?\.(?:m3u8|mp4)(?:\?[^\s"'<>\\]*)?''',
      caseSensitive: false,
    ).firstMatch(unescaped);
    return match?.group(0) ?? '';
  }

  /// 漫画 scope 的采集站：集址本身是图片直链时当单页图。
  /// （采集站漫画一般不走这里，仅作路由兜底。）
  Future<List<ComicPage>> comicPages(Drama drama, Episode episode) async {
    await ensureLoaded();
    final info = _require(drama.source);
    var epUrl = stringValue(episode.raw['tvboxId']);
    if (epUrl.isEmpty) epUrl = episode.id;
    final pages = [
      for (final part in epUrl.split(RegExp(r'[#,]')))
        if (part.trim().startsWith('http'))
          ComicPage(url: part.trim(), referer: _originOf(info.api)),
    ];
    if (pages.isEmpty) throw AppFailure(zh('采集站没解析到漫画页图'));
    return pages;
  }

  // ---- 订阅解析（纯逻辑，可单测） ----

  /// 剥 JSON 里的 // 行注释与 /* */ 块注释。状态机扫字符串：
  /// 双引号字符串内（含转义）原样保留，不误伤 "http://…" 里的
  /// 双斜杠；注释替换成空格（行注释保留换行）不粘连相邻 token。
  static String _stripComments(String text) {
    final out = StringBuffer();
    var i = 0;
    var inString = false;
    var escaped = false;
    while (i < text.length) {
      final char = text[i];
      if (inString) {
        out.write(char);
        if (escaped) {
          escaped = false;
        } else if (char == r'\') {
          escaped = true;
        } else if (char == '"') {
          inString = false;
        }
        i++;
        continue;
      }
      if (char == '"') {
        inString = true;
        out.write(char);
        i++;
        continue;
      }
      if (char == '/' && i + 1 < text.length && text[i + 1] == '/') {
        while (i < text.length && text[i] != '\n') {
          i++;
        }
        out.write(' ');
        continue;
      }
      if (char == '/' && i + 1 < text.length && text[i + 1] == '*') {
        i += 2;
        while (i + 1 < text.length &&
            !(text[i] == '*' && text[i + 1] == '/')) {
          i++;
        }
        i = i + 1 < text.length ? i + 2 : text.length;
        out.write(' ');
        continue;
      }
      out.write(char);
      i++;
    }
    return out.toString();
  }

  /// 修尾随逗号（部分订阅 JSON 不规范）：字符串外逗号后下一个
  /// 非空白字符是 ] 或 } 时删掉逗号，字符串内不动。
  static String _stripTrailingCommas(String text) {
    final out = StringBuffer();
    var inString = false;
    var escaped = false;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (inString) {
        out.write(char);
        if (escaped) {
          escaped = false;
        } else if (char == r'\') {
          escaped = true;
        } else if (char == '"') {
          inString = false;
        }
        continue;
      }
      if (char == '"') {
        inString = true;
        out.write(char);
        continue;
      }
      if (char == ',') {
        var j = i + 1;
        while (j < text.length && ' \t\r\n'.contains(text[j])) {
          j++;
        }
        if (j < text.length && (text[j] == ']' || text[j] == '}')) {
          continue;
        }
      }
      out.write(char);
    }
    return out.toString();
  }

  static List<Map<String, dynamic>> _mapList(Object? value) => [
    for (final row in listValue(value))
      if (row is Map) Map<String, dynamic>.from(row),
  ];

  /// 解析 TVBox 订阅文本。剥注释后 jsonDecode；
  /// storeHouse/urls 多仓格式只返回 warehouses（条目兼容
  /// {name,url} 与 {sourceName,sourceUrl}、纯字符串 url）；
  /// 普通格式返回 sites/parses/lives/doh/spider 原始数据。
  /// 不是 JSON 对象（或 sites 型数组）抛 FormatException。
  static TvBoxSubscription parseSubscription(String text) {
    final body = _stripTrailingCommas(
      _stripComments(text.replaceFirst('\uFEFF', '')),
    ).trim();
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException catch (error) {
      throw FormatException(zh('订阅不是有效的 JSON：${error.message}'));
    }
    if (decoded is List) {
      // 少数订阅顶层直接是数组：带 api/key 的当 sites，
      // 只有 name/url 的当多仓。
      final rows = _mapList(decoded);
      final looksLikeSites = rows.any(
        (row) => row.containsKey('api') || row.containsKey('key'),
      );
      if (looksLikeSites) return TvBoxSubscription(sites: rows);
      return TvBoxSubscription(warehouses: _warehousesFrom(decoded));
    }
    if (decoded is! Map) {
      throw FormatException(zh('订阅不是 JSON 对象'));
    }
    final json = Map<String, dynamic>.from(decoded);
    final warehouses = [
      ..._warehousesFrom(json['storeHouse']),
      ..._warehousesFrom(json['urls']),
    ];
    if (warehouses.isNotEmpty) {
      final seen = <String>{};
      return TvBoxSubscription(
        warehouses: [
          for (final warehouse in warehouses)
            if (seen.add(warehouse.url)) warehouse,
        ],
      );
    }
    return TvBoxSubscription(
      sites: _mapList(json['sites']),
      parses: _mapList(json['parses']),
      lives: _mapList(json['lives']),
      doh: listValue(json['doh']),
      spider: stringValue(json['spider']).trim(),
    );
  }

  static List<({String name, String url})> _warehousesFrom(Object? value) {
    final result = <({String name, String url})>[];
    for (final row in listValue(value)) {
      if (row is String) {
        if (row.trim().isNotEmpty) {
          result.add((name: '订阅仓', url: row.trim()));
        }
      } else if (row is Map) {
        final url = stringValue(
          row['url'] ?? row['sourceUrl'] ?? row['link'],
        ).trim();
        if (url.isEmpty) continue;
        final name = _cleanText(
          row['name'] ?? row['sourceName'] ?? row['title'],
        );
        result.add((name: name.isEmpty ? '订阅仓' : name, url: url));
      }
    }
    return result;
  }

  /// site 分类：
  /// - py：type=3 且 api 以 .py 结尾 / 含 .py? / py_ 开头
  /// - collect：type 0/1 且 api 是 http 链接（MacCMS 采集站）
  /// - jar：type=3 且 api csp_ 开头或带 jar 字段
  /// - js：type=3 且 api 以 .js 结尾或含 cat.js
  /// - other：其余
  /// 判定顺序 py → jar(csp_) → js → jar(字段) → collect：
  /// py 站偶尔也带 jar 字段，先认 py；csp_ 站的 ext 可能是 js
  /// 规则，先认 jar。
  static TvBoxSiteKind classifySite(Map<String, dynamic> site) {
    final type = intValue(site['type']);
    final api = stringValue(site['api']).trim();
    final lower = api.toLowerCase();
    final pathOnly = lower.split('?').first;
    if (type == 3 &&
        (pathOnly.endsWith('.py') ||
            lower.contains('.py?') ||
            lower.startsWith('py_'))) {
      return TvBoxSiteKind.py;
    }
    if (type == 3 && lower.startsWith('csp_')) return TvBoxSiteKind.jar;
    if (type == 3 && (pathOnly.endsWith('.js') || lower.contains('cat.js'))) {
      return TvBoxSiteKind.js;
    }
    if (type == 3 && stringValue(site['jar']).trim().isNotEmpty) {
      return TvBoxSiteKind.jar;
    }
    if ((type == 0 || type == 1) &&
        (lower.startsWith('http://') || lower.startsWith('https://'))) {
      return TvBoxSiteKind.collect;
    }
    return TvBoxSiteKind.other;
  }

  /// 跳过原因（中文，进导入报告）；py/collect 返回空串。
  static String skipReason(
    TvBoxSiteKind kind,
    Map<String, dynamic> site,
  ) {
    switch (kind) {
      case TvBoxSiteKind.py:
      case TvBoxSiteKind.collect:
        return '';
      case TvBoxSiteKind.jar:
        return 'Jar 爬虫（csp_）仓鼠不支持运行，已跳过';
      case TvBoxSiteKind.js:
        return 'TVBox JS 爬虫（cat.js/drpy）仓鼠不支持运行，已跳过';
      case TvBoxSiteKind.other:
        final type = intValue(site['type']);
        if (type == 0 || type == 1) {
          return '采集站地址不是 http 链接，已跳过';
        }
        if (type == 3) {
          return 'type=3 爬虫格式无法识别（不是 py/js/csp_），已跳过';
        }
        return '不支持的站源类型（type=$type），已跳过';
    }
  }

  /// 推导 py 源的下载地址：
  /// - api 是 http 直链直接用；相对路径按订阅地址 resolve。
  /// - api 是 py_xxx 形式：ext 是 http 且以 .py 结尾用 ext；
  ///   否则拼订阅同目录下 py/xxx.py（xxx 去 py_ 前缀）。
  ///   后者是 TVBox 订阅的惯例猜测（py 文件与订阅同仓、放 py/
  ///   子目录），猜错时下载失败会进导入报告的失败清单，不静默。
  static String resolvePyUrl(
    Map<String, dynamic> site,
    String subscriptionUrl,
  ) {
    final api = stringValue(site['api']).trim();
    final ext = stringValue(site['ext']).trim();
    final lower = api.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return api;
    }
    if (lower.startsWith('py_')) {
      final extLower = ext.toLowerCase();
      if ((extLower.startsWith('http://') ||
              extLower.startsWith('https://')) &&
          extLower.split('?').first.endsWith('.py')) {
        return ext;
      }
      var name = api.substring(3);
      if (!name.toLowerCase().endsWith('.py')) name = '$name.py';
      return _resolveRelative(subscriptionUrl, 'py/$name');
    }
    if (api.isNotEmpty) return _resolveRelative(subscriptionUrl, api);
    return ext;
  }

  static String _resolveRelative(String baseUrl, String relative) {
    final base = Uri.tryParse(baseUrl.trim());
    if (base == null ||
        (base.scheme != 'http' && base.scheme != 'https')) {
      return relative;
    }
    return base.resolve(relative).toString();
  }

  // ---- 采集站安装 / parses / doh 落盘 ----

  /// 安装一个采集站 site：落盘 manifest，同 id 覆盖（更新
  /// api/name）。[refreshAfter] 批量导入时传 false，全部装完
  /// 再统一 refresh 一次。
  Future<TvBoxSiteInfo> installCollect(
    Map<String, dynamic> site, {
    required String scope,
    String origin = '',
    bool refreshAfter = true,
  }) async {
    _requireScope(scope);
    final api = stringValue(site['api']).trim();
    final lower = api.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      throw AppFailure(zh('采集站地址不是 http 链接：$api'));
    }
    final name = _siteName(site);
    final hash = sha256.convert(utf8.encode('$api$name')).toString();
    final id = 'tvbox-$scope-${hash.substring(0, 12)}';
    final scopeDir = await _scopeDir(scope);
    final dir = Directory(path.join(scopeDir.path, id));
    await dir.create(recursive: true);
    final info = TvBoxSiteInfo(
      id: id,
      scope: scope,
      name: name,
      api: api,
      type: intValue(site['type']),
      dir: dir.path,
      origin: origin,
      adult: _looksAdult(name, stringValue(site['key'])),
    );
    await File(path.join(dir.path, 'manifest.json')).writeAsString(
      jsonEncode({
        'id': id,
        'name': name,
        'api': api,
        'type': info.type,
        'capabilities': ['search'],
        'version': 'tvbox',
        'scope': scope,
        'origin': origin,
        'adult': info.adult,
      }),
    );
    _byId[id] = info;
    if (refreshAfter) await refresh();
    return info;
  }

  Future<File> _scopeFile(String scope, String name) async {
    final dir = await _scopeDir(scope);
    await dir.create(recursive: true);
    return File(path.join(dir.path, name));
  }

  Future<List<Map<String, dynamic>>> _readJsonListFile(File file) async {
    try {
      if (!await file.exists()) return [];
      final decoded = jsonDecode(await file.readAsString());
      return _mapList(decoded);
    } catch (_) {
      return [];
    }
  }

  /// 保存解析接口到 tvbox/<scope>/parses.json，按 url 合并去重
  /// （同 url 以新条目覆盖）。返回本次订阅里有效且已落盘的条数。
  Future<int> _saveParses(
    String scope,
    List<Map<String, dynamic>> parses,
  ) async {
    final incoming = <String, Map<String, dynamic>>{};
    for (final parse in parses) {
      final url = stringValue(parse['url']).trim();
      if (!url.toLowerCase().startsWith('http')) continue;
      incoming[url] = {
        ...parse,
        'name': _cleanText(parse['name']),
        'url': url,
      };
    }
    if (incoming.isEmpty) return 0;
    final file = await _scopeFile(scope, 'parses.json');
    final merged = <String, Map<String, dynamic>>{
      for (final row in await _readJsonListFile(file))
        if (stringValue(row['url']).trim().isNotEmpty)
          stringValue(row['url']).trim(): row,
      ...incoming,
    };
    await file.writeAsString(jsonEncode(merged.values.toList()));
    return incoming.length;
  }

  Future<List<Map<String, dynamic>>> _loadParses(String scope) async {
    final dir = await _scopeDir(scope);
    final rows = await _readJsonListFile(
      File(path.join(dir.path, 'parses.json')),
    );
    return [
      for (final row in rows)
        if (stringValue(row['url']).trim().isNotEmpty) row,
    ];
  }

  /// 保存 DoH 到 tvbox/<scope>/doh.json（按 url/内容合并去重）。
  /// 只落盘备查，不启用——仓鼠网络层没有接 DoH 的入口，
  /// 不假装生效。返回本次订阅里已落盘的条数。
  Future<int> _saveDoh(String scope, List<dynamic> doh) async {
    String keyOf(Object? row) => row is Map
        ? stringValue(row['url']).trim()
        : stringValue(row).trim();
    final incoming = <String, dynamic>{};
    for (final row in doh) {
      final key = keyOf(row);
      if (key.isNotEmpty) incoming[key] = row;
    }
    if (incoming.isEmpty) return 0;
    final file = await _scopeFile(scope, 'doh.json');
    final existing = <String, dynamic>{};
    try {
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        for (final row in listValue(decoded)) {
          final key = keyOf(row);
          if (key.isNotEmpty) existing[key] = row;
        }
      }
    } catch (_) {
      // 坏文件当空表覆盖。
    }
    await file.writeAsString(
      jsonEncode({...existing, ...incoming}.values.toList()),
    );
    return incoming.length;
  }

  // ---- 订阅导入 ----

  /// 导入一份 TVBox 订阅到指定子软件 scope。
  ///
  /// 顶层订阅下载/解析失败直接抛 AppFailure（什么都没装）；
  /// 仓内子订阅与单个 site/lives 失败进报告清单，不中断其余。
  /// 全部装完 refresh 一次（py 源在 importBytes 内各自 refresh）。
  Future<TvBoxImportReport> importSubscription(
    String url, {
    required String scope,
  }) async {
    _requireScope(scope);
    final report = TvBoxImportReport();
    await _importSubscription(
      url.trim(),
      scope: scope,
      depth: 0,
      visited: <String>{},
      report: report,
      topLevel: true,
    );
    await refresh();
    return report;
  }

  Future<void> _importSubscription(
    String url, {
    required String scope,
    required int depth,
    required Set<String> visited,
    required TvBoxImportReport report,
    bool topLevel = false,
    String displayName = '',
  }) async {
    final label = displayName.isNotEmpty ? displayName : url;
    if (depth > _maxWarehouseDepth) {
      report.skipped.add((
        name: label,
        reason: '多仓嵌套超过 $_maxWarehouseDepth 层，已跳过',
      ));
      return;
    }
    if (!visited.add(url)) {
      report.skipped.add((name: label, reason: '订阅地址重复/循环引用，已跳过'));
      return;
    }
    final TvBoxSubscription subscription;
    try {
      final bytes = await _getBytes(
        url,
        timeout: _downloadTimeout,
        maxBytes: _maxSubscriptionBytes,
      );
      subscription = parseSubscription(
        utf8.decode(bytes, allowMalformed: true),
      );
    } catch (error) {
      if (topLevel) {
        throw error is AppFailure
            ? error
            : AppFailure(zh('订阅导入失败：${_errorText(error)}'));
      }
      report.failed.add((name: label, error: _errorText(error)));
      return;
    }

    if (subscription.isWarehouse) {
      for (final warehouse in subscription.warehouses) {
        report.warehouses++;
        final childUrl = warehouse.url.toLowerCase().startsWith('http')
            ? warehouse.url
            : _resolveRelative(url, warehouse.url);
        final child = TvBoxImportReport();
        await _importSubscription(
          childUrl,
          scope: scope,
          depth: depth + 1,
          visited: visited,
          report: child,
          displayName: warehouse.name,
        );
        report.merge(child);
      }
      return;
    }

    if (subscription.spider.isNotEmpty) {
      report.skipped.add((
        name: 'spider',
        reason: '订阅自带 Jar spider 仓鼠不支持运行，已跳过',
      ));
    }
    report.parsesSaved += await _saveParses(scope, subscription.parses);
    report.dohSaved += await _saveDoh(scope, subscription.doh);

    for (final site in subscription.sites) {
      final name = _siteName(site);
      try {
        switch (classifySite(site)) {
          case TvBoxSiteKind.py:
            final pyUrl = resolvePyUrl(site, url);
            if (!pyUrl.toLowerCase().startsWith('http')) {
              throw AppFailure(zh('推导不出 py 下载地址（api='
                  '${stringValue(site['api'])}）'));
            }
            final bytes = await _getBytes(
              pyUrl,
              timeout: _downloadTimeout,
              maxBytes: _maxSubscriptionBytes,
            );
            await PySources.instance.importBytes(
              bytes,
              scope: scope,
              fileName:
                  '${name.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_')}.py',
              origin: url,
              nameOverride: name,
            );
            report.pyInstalled.add(name);
          case TvBoxSiteKind.collect:
            final info = await installCollect(
              site,
              scope: scope,
              origin: url,
              refreshAfter: false,
            );
            report.collectInstalled.add(info.name);
          case TvBoxSiteKind.jar:
          case TvBoxSiteKind.js:
          case TvBoxSiteKind.other:
            report.skipped.add((
              name: name,
              reason: skipReason(classifySite(site), site),
            ));
        }
      } catch (error) {
        report.failed.add((name: name, error: _errorText(error)));
      }
    }

    if (subscription.lives.isNotEmpty) {
      await _importLives(subscription.lives, url, report);
    }
  }

  /// lives 逐个交电视子软件导入。TvStore.load() 是新实例落盘，
  /// 电视页下次 load 时读到；失败进 failed 并注明直播。
  Future<void> _importLives(
    List<Map<String, dynamic>> lives,
    String subscriptionUrl,
    TvBoxImportReport report,
  ) async {
    TvStore? store;
    for (final live in lives) {
      var name = _cleanText(live['name']);
      if (name.isEmpty) name = '直播源';
      try {
        var liveUrl = stringValue(live['url']).trim();
        if (liveUrl.isEmpty) {
          throw AppFailure(
            zh('直播「$name」没有 url（内嵌频道列表暂不支持导入）'),
          );
        }
        if (!liveUrl.toLowerCase().startsWith('http')) {
          liveUrl = _resolveRelative(subscriptionUrl, liveUrl);
        }
        store ??= await TvStore.load();
        final summary = await store.addFromUrl(name: name, url: liveUrl);
        if (summary.sources.isEmpty) {
          throw AppFailure(zh('直播「$name」没解析到频道'));
        }
        report.livesImported += summary.sources.length;
      } catch (error) {
        report.failed.add((
          name: '直播「$name」',
          error: _errorText(error),
        ));
      }
    }
  }
}

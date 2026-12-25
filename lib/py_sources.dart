import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'core_bridge.dart' show AppFailure;
import 'models.dart';
import 'source_modules.dart';
import 'zh_script.dart';

/// 仓鼠 py 源（TVBox/FongMi Python 爬虫）Dart 层。
///
/// 存储：appSupport/pymodules/<scope>/<id>/main.py + manifest.json，
/// 按子软件物理分开（video/comic/anime/shortdrama），不进 Go
/// 核心的 modules/ 目录（核心只认 JS 模块，混放会被误扫）。
/// id 形如 py-<scope>-<hash12>，全局唯一，路由靠 id 识别。
/// 运行：MethodChannel cangshu/py -> Kotlin Chaquopy -> py_runner。
class PySourceInfo {
  const PySourceInfo({
    required this.id,
    required this.scope,
    required this.name,
    required this.dir,
    this.origin = '',
    this.adult = false,
  });
  final String id;
  final String scope;
  final String name;
  final String dir;
  final String origin;
  final bool adult;
  String get scriptPath => path.join(dir, 'main.py');
  bool get comic => scope == 'comic';
  bool get shortDrama => scope == 'shortdrama';

  SourceSite toSite() => SourceSite(
    id,
    name,
    'Python 源',
    available: true,
    pagedSearch: true,
    adult: adult,
    comic: comic,
    shortDrama: shortDrama,
    scope: scope,
    python: true,
  );

  SourceModule toModule() => SourceModule(
    id: id,
    name: name,
    version: 'py',
    description: 'TVBox Python 源（内嵌 Python 运行）',
    capabilities: const ['search'],
    adult: adult,
    comic: comic,
    shortDrama: shortDrama,
    installed: true,
    origin: origin,
    scope: scope,
    // token 必须 = id：模块页确认后 applyModuleInstall 传
    // module.token 给 installModule，靠它识别 py 源。漏设时
    // token 为空串，落到 Go 核心报「安装包已失效」，
    // 但 prepare 已落盘，看起来像装上又报错（2026-12-25 真机）。
    token: id,
    python: true,
  );
}

class PySources {
  PySources._();
  static final PySources instance = PySources._();
  static const _channel = MethodChannel('cangshu/py');
  static const scopes = ['video', 'comic', 'anime', 'shortdrama'];

  final Map<String, PySourceInfo> _byId = {};
  bool _loaded = false;

  static bool isPyId(String id) => id.startsWith('py-');
  bool isPy(String id) => _byId.containsKey(id);
  PySourceInfo? info(String id) => _byId[id];

  Future<Directory> _root() async {
    final support = await getApplicationSupportDirectory();
    return Directory(path.join(support.path, 'pymodules'));
  }

  /// 扫描已装 py 源并注册进 SourceSite（与 Go 源合并显示）。
  Future<void> refresh() async {
    final root = await _root();
    _byId.clear();
    for (final scope in scopes) {
      final dir = Directory(path.join(root.path, scope));
      if (!await dir.exists()) continue;
      await for (final entry in dir.list()) {
        if (entry is! Directory) continue;
        final manifestFile = File(path.join(entry.path, 'manifest.json'));
        final script = File(path.join(entry.path, 'main.py'));
        if (!await manifestFile.exists() || !await script.exists()) continue;
        try {
          final json = jsonDecode(await manifestFile.readAsString());
          if (json is! Map) continue;
          final id = stringValue(json['id']);
          if (id.isEmpty) continue;
          _byId[id] = PySourceInfo(
            id: id,
            scope: scope,
            name: stringOr(json['name'], path.basename(entry.path)),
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
    SourceSite.installPython([for (final info in _byId.values) info.toSite()]);
  }

  Future<void> ensureLoaded() async {
    if (!_loaded) await refresh();
  }

  List<PySourceInfo> list({String scope = ''}) => [
    for (final info in _byId.values)
      if (scope.isEmpty || info.scope == scope) info,
  ]..sort((a, b) => a.name.compareTo(b.name));

  // ---- 导入 ----

  /// 判断 prepareModule 的 file/url 是否 py 源（.py 直链/文件，
  /// 或 zip 内含 .py 且无 manifest.json+main.js）。
  static bool looksLikePy(String fileOrUrl) {
    final lower = fileOrUrl.toLowerCase().split('?').first;
    return lower.endsWith('.py');
  }

  /// 导入一个 py 源（文件路径或下载好的字节）。返回 SourceModule
  /// 供模块页走原确认流程；token 即 id，installModule 时已落盘
  /// （py 导入无 Go 侧 prepare 阶段，prepare 即安装，卸载可删）。
  Future<SourceModule> importBytes(
    List<int> bytes, {
    required String scope,
    required String fileName,
    String origin = '',
    String nameOverride = '',
  }) async {
    var script = '';
    var name = path.basenameWithoutExtension(fileName);
    if (fileName.toLowerCase().endsWith('.zip')) {
      final archive = ZipDecoder().decodeBytes(bytes);
      ArchiveFile? picked;
      for (final file in archive.files) {
        if (!file.isFile) continue;
        final base = path.basename(file.name).toLowerCase();
        if (base == 'main.js' || base == 'manifest.json') {
          throw AppFailure(zh('这是小果 JS 模块，请按普通模块导入'));
        }
        if (base.endsWith('.py') &&
            (picked == null || file.size > picked.size)) {
          picked = file;
        }
      }
      if (picked == null) throw AppFailure(zh('压缩包里没有 py 源文件'));
      final content = picked.content;
      if (content is! List<int>) throw AppFailure(zh('py 源文件无法读取'));
      script = utf8.decode(content, allowMalformed: true);
      name = path.basenameWithoutExtension(picked.name);
    } else {
      script = utf8.decode(bytes, allowMalformed: true);
    }
    if (nameOverride.trim().isNotEmpty) name = nameOverride.trim();
    if (!script.contains('class Spider')) {
      throw AppFailure(zh('不是 TVBox py 源（没找到 Spider 类）'));
    }
    // 零宽字符清除：水印字符不影响语义，安全删除。
    // 品牌词不在源码层改（可能改坏字符串拼接逻辑），
    // 改在返回数据层过滤（见 _cleanText）。
    script = script.replaceAll(
      RegExp('[\\u200B-\\u200F\\uFEFF\\u2060]'),
      '',
    );
    final hash = sha256.convert(utf8.encode(script)).toString();
    final id = 'py-$scope-${hash.substring(0, 12)}';
    final root = await _root();
    final dir = Directory(path.join(root.path, scope, id));
    await dir.create(recursive: true);
    await File(path.join(dir.path, 'main.py')).writeAsString(script);
    final adult = _looksAdult(name, script);
    await File(path.join(dir.path, 'manifest.json')).writeAsString(
      jsonEncode({
        'id': id,
        'name': name,
        'type': 'python',
        'capabilities': ['search'],
        'scope': scope,
        'origin': origin,
        'adult': adult,
      }),
    );
    await refresh();
    final info = _byId[id];
    if (info == null) throw AppFailure(zh('py 源导入失败'));
    return info.toModule();
  }

  bool _looksAdult(String name, String script) {
    final head = script.length > 2000 ? script.substring(0, 2000) : script;
    return RegExp(r'成人|AV|福利|伦理|18\+', caseSensitive: false).hasMatch('$name $head');
  }

  Future<void> uninstall(String id) async {
    final info = _byId[id];
    if (info == null) return;
    try {
      await _channel.invokeMethod('evict', {'key': id});
    } catch (_) {}
    final dir = Directory(info.dir);
    if (await dir.exists()) await dir.delete(recursive: true);
    await refresh();
  }

  // ---- 运行 ----

  Future<Map<String, dynamic>> _call(
    PySourceInfo info,
    String action,
    List<dynamic> args, {
    int timeoutMs = 60000,
  }) async {
    final payload = jsonEncode({
      'path': info.scriptPath,
      'key': info.id,
      'action': action,
      'args': args,
    });
    String? raw;
    try {
      raw = await _channel.invokeMethod<String>('call', {
        'payload': payload,
        'timeoutMs': timeoutMs,
      });
    } on MissingPluginException {
      throw AppFailure(zh('当前平台不支持 py 源（仅 Android 内嵌 Python）'));
    }
    if (raw == null || raw.isEmpty) {
      throw AppFailure(zh('py 源无响应'));
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) throw AppFailure(zh('py 源返回格式异常'));
    final map = Map<String, dynamic>.from(decoded);
    if (map['ok'] != true) {
      throw AppFailure(zh(stringOr(map['error'], 'py 源运行出错')));
    }
    final result = map['result'];
    return result is Map ? Map<String, dynamic>.from(result) : {};
  }

  /// 品牌词数据层过滤：蝴蝶影视/TG 群字样不进 UI。
  static String _cleanText(Object? value) {
    var text = stringValue(value);
    text = text
        .replaceAll(RegExp('[\\u200B-\\u200F\\uFEFF\\u2060]'), '')
        .replaceAll('蝴蝶影视', '')
        .replaceAll(RegExp(r't\.me/[\w]+'), '')
        .replaceAll(RegExp(r'^\s*[|·\-]\s*|\s*[|·\-]\s*$'), '')
        .trim();
    return text;
  }

  Drama _drama(PySourceInfo info, Map<String, dynamic> row) => Drama(
    id: stringValue(row['vod_id']),
    source: info.id,
    sourceId: stringValue(row['vod_id']),
    title: _cleanText(row['vod_name']),
    description: _cleanText(row['vod_content']),
    cover: stringValue(row['vod_pic']),
    category: _cleanText(row['type_name']),
    score: stringValue(row['vod_score']),
    remark: _cleanText(row['vod_remarks']),
    comic: info.comic,
  );

  List<Drama> _items(PySourceInfo info, Map<String, dynamic> result) => [
    for (final row in listValue(result['list']))
      if (row is Map) _drama(info, Map<String, dynamic>.from(row)),
  ].where((d) => d.id.isNotEmpty && d.title.isNotEmpty).toList();

  Future<List<CatalogCategory>> categories(String source) async {
    await ensureLoaded();
    final info = _byId[source];
    if (info == null) throw AppFailure(zh('py 源未安装'));
    final result = await _call(info, 'homeContent', [true]);
    return [
      for (final row in listValue(result['class']))
        if (row is Map)
          CatalogCategory(
            stringValue(row['type_id']),
            _cleanText(row['type_name']),
          ),
    ].where((c) => c.id.isNotEmpty && c.name.isNotEmpty).toList();
  }

  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    Map<String, String> filters = const {},
  }) async {
    await ensureLoaded();
    final info = _byId[source];
    if (info == null) throw AppFailure(zh('py 源未安装'));
    final Map<String, dynamic> result;
    if (query.isNotEmpty) {
      result = await _call(info, 'searchContent', [query, false, '$page']);
    } else if (category.isEmpty) {
      result = await _call(info, 'homeVideoContent', []);
    } else {
      result = await _call(info, 'categoryContent', [
        category,
        '$page',
        filters.isNotEmpty,
        filters,
      ]);
    }
    final items = _items(info, result);
    // 这批 py 源失败时常回 {list: [], msg: 原因} 而不是抛错；
    // 把 msg 透出来，别让 UI 只剩骨架屏/空列表看不出原因。
    final msg = _cleanText(result['msg']);
    if (items.isEmpty && msg.isNotEmpty) throw AppFailure(zh(msg));
    final pageCount = intValue(result['pagecount']);
    return CatalogPage(items, hasMore: pageCount > page, page: page);
  }

  Future<DramaDetail> detail(Drama drama) async {
    await ensureLoaded();
    final info = _byId[drama.source];
    if (info == null) throw AppFailure(zh('py 源未安装'));
    final result = await _call(info, 'detailContent', [
      [drama.sourceId.isNotEmpty ? drama.sourceId : drama.id],
    ]);
    final rows = listValue(result['list']);
    if (rows.isEmpty || rows.first is! Map) {
      // 源失败时把原因放在 msg（如爱瓜详情解析失败），透出来
      // 代替笼统的「详情为空」，方便定位是源站还是垫片问题。
      final msg = _cleanText(result['msg']);
      throw AppFailure(zh(msg.isEmpty ? 'py 源详情为空' : msg));
    }
    final row = Map<String, dynamic>.from(rows.first as Map);
    final detailDrama = _drama(info, row);
    final froms = stringValue(row['vod_play_from']).split(r'$$$');
    final urls = stringValue(row['vod_play_url']).split(r'$$$');
    final episodes = <Episode>[];
    for (var i = 0; i < urls.length; i++) {
      final flag = i < froms.length ? _cleanText(froms[i]) : '线路${i + 1}';
      for (final part in urls[i].split('#')) {
        final seg = part.trim();
        if (seg.isEmpty) continue;
        final dollar = seg.indexOf(r'$');
        final title = dollar > 0 ? seg.substring(0, dollar) : '正片';
        final epId = dollar > 0 ? seg.substring(dollar + 1) : seg;
        episodes.add(
          Episode({
            'id': epId,
            'title': urls.length > 1 ? '$flag · $title' : title,
            'pyFlag': flag,
            'pyId': epId,
          }, episodes.length + 1),
        );
      }
    }
    return DramaDetail(
      detailDrama.title.isEmpty ? drama : detailDrama,
      episodes,
    );
  }

  Future<PlaybackPlan> resolve(Drama drama, Episode episode) async {
    await ensureLoaded();
    final info = _byId[drama.source];
    if (info == null) throw AppFailure(zh('py 源未安装'));
    final flag = stringValue(episode.raw['pyFlag']);
    final epId = stringValue(episode.raw['pyId']).isNotEmpty
        ? stringValue(episode.raw['pyId'])
        : episode.id;
    final result = await _call(info, 'playerContent', [flag, epId, []]);
    var url = stringValue(result['url']);
    if (url.isEmpty && result['urls'] is List) {
      final urls = listValue(result['urls']);
      if (urls.isNotEmpty) url = stringValue(urls.first);
    }
    if (url.isEmpty) {
      final msg = _cleanText(result['msg']);
      throw AppFailure(zh(msg.isEmpty ? 'py 源没解析到播放地址' : msg));
    }
    if (intValue(result['parse']) == 1 &&
        !RegExp(r'\.(m3u8|mp4|mkv|flv)(\?|$)').hasMatch(url)) {
      throw AppFailure(zh('该集需要网页解析（parse=1），py 源直链不可用'));
    }
    final headers = <String, String>{};
    final rawHeader = result['header'];
    if (rawHeader is Map) {
      rawHeader.forEach((k, v) => headers['$k'] = '$v');
    } else if (rawHeader is String && rawHeader.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawHeader);
        if (decoded is Map) {
          decoded.forEach((k, v) => headers['$k'] = '$v');
        }
      } catch (_) {}
    }
    return PlaybackPlan(url: url, headers: headers, label: flag);
  }

  /// 漫画 py 源：playerContent 返回图片列表时当页图用；
  /// 返回单 URL 时单页。非漫画 scope 不走这里。
  Future<List<ComicPage>> comicPages(Drama drama, Episode episode) async {
    await ensureLoaded();
    final info = _byId[drama.source];
    if (info == null) throw AppFailure(zh('py 源未安装'));
    final flag = stringValue(episode.raw['pyFlag']);
    final epId = stringValue(episode.raw['pyId']).isNotEmpty
        ? stringValue(episode.raw['pyId'])
        : episode.id;
    final result = await _call(info, 'playerContent', [flag, epId, []]);
    final urls = <String>[];
    if (result['urls'] is List) {
      urls.addAll(listValue(result['urls']).map(stringValue));
    }
    final url = stringValue(result['url']);
    if (url.isNotEmpty) {
      // TVBox 漫画惯例：url 里多图以 # 或 , 分隔。
      urls.addAll(url.split(RegExp(r'[#,]')).map((e) => e.trim()));
    }
    final pages = [
      for (final u in urls)
        if (u.startsWith('http')) ComicPage(url: u),
    ];
    if (pages.isEmpty) throw AppFailure(zh('py 源没解析到漫画页图'));
    return pages;
  }
}

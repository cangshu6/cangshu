import 'dart:convert';

import 'package:fast_gbk/fast_gbk.dart';

import 'tv_models.dart';

/// 直播源文本解析：M3U（group-title 分类 / tvg-logo 台标 /
/// tvg-id、tvg-name 配 EPG / 头部 x-tvg-url 节目单地址）、
/// TXT（「分类,#genre#」分行 +「台名,地址」）与 JSON（单源 /
/// TVBox lives / 多源数组，一次拆多个源）。全部按内容嗅探，
/// 不看扩展名（无扩展名、.php 接口都行），地址与文件导入共用。
class TvParseResult {
  const TvParseResult({required this.channels, required this.epgUrl});

  final List<TvChannel> channels;

  /// M3U 头声明的 EPG 地址，TXT 或未声明为空串。
  final String epgUrl;
}

/// 频道数上限，防超大/恶意列表把内存和列表拖死。
const _maxChannels = 30000;

final _attrPattern = RegExp(r'''([\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')''');
final _schemePattern = RegExp(r'^(https?|rtmps?|rtsp|udp|rtp)://', caseSensitive: false);

/// 字节转文本：先严格 UTF-8，失败退 GBK（国内 TXT 源常见 GBK 编码）。
String decodeTvText(List<int> bytes) {
  var data = bytes;
  // 去 UTF-8 BOM。
  if (data.length >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF) {
    data = data.sublist(3);
  }
  try {
    return utf8.decode(data);
  } catch (_) {
    return GbkCodec(allowMalformed: true).decode(data);
  }
}

TvParseResult parseTvSource(String text) {
  final head = text.length > 4096 ? text.substring(0, 4096) : text;
  final isM3u = head.contains('#EXTM3U') || text.contains('#EXTINF');
  return isM3u ? _parseM3u(text) : _parseTxt(text);
}

Map<String, String> _attrs(String line) {
  final result = <String, String>{};
  for (final match in _attrPattern.allMatches(line)) {
    result[match.group(1)!.toLowerCase()] =
        (match.group(2) ?? match.group(3) ?? '').trim();
  }
  return result;
}

/// #EXTINF 行里台名在引号外第一个逗号之后（属性值里可能带逗号）。
String _extinfName(String line) {
  var inQuote = false;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (ch == '"') inQuote = !inQuote;
    if (ch == ',' && !inQuote) return line.substring(i + 1).trim();
  }
  return '';
}

/// 清理播放地址：拆「地址|User-Agent=…&Referer=…」管道请求头，
/// 去 TVBox 风格「地址$线路名」后缀。返回 (地址, 请求头)。
(String, Map<String, String>) _cleanUrl(String raw) {
  var url = raw.trim();
  final headers = <String, String>{};
  final pipe = url.indexOf('|');
  if (pipe > 0) {
    final tail = url.substring(pipe + 1);
    if (tail.contains('=')) {
      url = url.substring(0, pipe).trim();
      for (final pair in tail.split('&')) {
        final eq = pair.indexOf('=');
        if (eq <= 0) continue;
        final key = pair.substring(0, eq).trim().toLowerCase();
        var value = pair.substring(eq + 1).trim();
        try {
          value = Uri.decodeComponent(value);
        } catch (_) {
          // 百分号编码写坏就按原文用，不挡导入。
        }
        if (value.isEmpty) continue;
        headers[switch (key) {
          'user-agent' || 'ua' => 'User-Agent',
          'referer' || 'referrer' => 'Referer',
          'origin' => 'Origin',
          'cookie' => 'Cookie',
          _ => pair.substring(0, eq).trim(),
        }] = value;
      }
    }
  }
  // $线路名 后缀：只在后缀明显是线路标注时剥，避免误伤 token 里的 $。
  final dollar = url.lastIndexOf('\$');
  if (dollar > 0 && dollar < url.length - 1) {
    final suffix = url.substring(dollar + 1);
    final looksLikeLine = RegExp(
      r'^(HD|FHD|UHD|4K|8K|1080P?|720P?|480P?|高清|标清|超清|蓝光|线路.*|备用.*|.*[\u4e00-\u9fff].*)$',
      caseSensitive: false,
    ).hasMatch(suffix);
    if (looksLikeLine && !suffix.contains(RegExp(r'[/.?&=%]'))) {
      url = url.substring(0, dollar);
    }
  }
  return (url, headers);
}

TvParseResult _parseM3u(String text) {
  final channels = <TvChannel>[];
  var epgUrl = '';
  var pendingAttrs = <String, String>{};
  var pendingName = '';
  var pendingGroup = '';
  var pendingHeaders = <String, String>{};

  void resetPending() {
    pendingAttrs = {};
    pendingName = '';
    pendingGroup = '';
    pendingHeaders = {};
  }

  for (final rawLine in text.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXTM3U')) {
      final attrs = _attrs(line);
      final declared =
          attrs['x-tvg-url'] ?? attrs['url-tvg'] ?? attrs['tvg-url'] ?? '';
      // 可能声明多个（逗号/空格分隔），取第一个 http 地址。
      for (final part in declared.split(RegExp(r'[\s,]+'))) {
        if (part.startsWith('http://') || part.startsWith('https://')) {
          epgUrl = part;
          break;
        }
      }
      continue;
    }
    if (line.startsWith('#EXTINF')) {
      pendingAttrs = _attrs(line);
      pendingName = _extinfName(line);
      continue;
    }
    if (line.startsWith('#EXTGRP:')) {
      pendingGroup = line.substring('#EXTGRP:'.length).trim();
      continue;
    }
    if (line.startsWith('#EXTVLCOPT:')) {
      final opt = line.substring('#EXTVLCOPT:'.length).trim();
      final eq = opt.indexOf('=');
      if (eq > 0) {
        final key = opt.substring(0, eq).trim().toLowerCase();
        final value = opt.substring(eq + 1).trim();
        if (value.isNotEmpty) {
          if (key == 'http-user-agent') pendingHeaders['User-Agent'] = value;
          if (key == 'http-referrer' || key == 'http-referer') {
            pendingHeaders['Referer'] = value;
          }
        }
      }
      continue;
    }
    if (line.startsWith('#')) continue;
    // 地址行。没有 #EXTINF 的裸地址也收，台名用主机名兜底。
    final (url, pipeHeaders) = _cleanUrl(line);
    if (!_schemePattern.hasMatch(url)) {
      resetPending();
      continue;
    }
    final tvgName = pendingAttrs['tvg-name'] ?? '';
    var name = pendingName.isNotEmpty ? pendingName : tvgName;
    if (name.isEmpty) name = Uri.tryParse(url)?.host ?? '未命名频道';
    var group = pendingAttrs['group-title'] ?? '';
    if (group.isEmpty) group = pendingGroup;
    // group-title 偶尔写多个分类（; 分隔），取第一个。
    group = group.split(';').first.trim();
    channels.add(
      TvChannel(
        name: name,
        url: url,
        group: group.isEmpty ? '未分组' : group,
        logo: pendingAttrs['tvg-logo'] ?? '',
        tvgId: pendingAttrs['tvg-id'] ?? '',
        tvgName: tvgName,
        headers: {...pendingHeaders, ...pipeHeaders},
      ),
    );
    resetPending();
    if (channels.length >= _maxChannels) break;
  }
  return TvParseResult(channels: channels, epgUrl: epgUrl);
}

TvParseResult _parseTxt(String text) {
  final channels = <TvChannel>[];
  var group = '未分组';
  for (final rawLine in text.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (line.contains('#genre#')) {
      final comma = line.indexOf(',');
      final name = (comma >= 0 ? line.substring(0, comma) : line)
          .replaceAll('#genre#', '')
          .trim();
      if (name.isNotEmpty) group = name;
      continue;
    }
    if (line.startsWith('#')) continue;
    // 台名与地址以第一个逗号（半角/全角）分隔；无逗号时认「台名|地址」。
    var comma = line.indexOf(',');
    final fullWidth = line.indexOf('，');
    if (comma < 0 || (fullWidth >= 0 && fullWidth < comma)) comma = fullWidth;
    if (comma < 0) {
      final pipe = line.indexOf('|');
      if (pipe > 0 && _schemePattern.hasMatch(line.substring(pipe + 1).trim())) {
        comma = pipe;
      }
    }
    if (comma <= 0) continue;
    final name = line.substring(0, comma).trim();
    final rest = line.substring(comma + 1).trim();
    if (name.isEmpty || rest.isEmpty) continue;
    // TVBox 写法同一台多线路以 # 分隔；只在每段都是地址时才拆，
    // 免得把地址里的 #fragment 误拆。
    final parts = rest.split('#').map((p) => p.trim()).toList();
    final urls = parts.length > 1 && parts.every(_schemePattern.hasMatch)
        ? parts
        : [rest];
    for (final rawUrl in urls) {
      final (url, headers) = _cleanUrl(rawUrl);
      if (!_schemePattern.hasMatch(url)) continue;
      channels.add(
        TvChannel(name: name, url: url, group: group, headers: headers),
      );
      if (channels.length >= _maxChannels) break;
    }
    if (channels.length >= _maxChannels) break;
  }
  return TvParseResult(channels: channels, epgUrl: '');
}

/// 一次导入拆出的一个直播源。[channels] 为空且 [url] 非空表示
/// 还要再拉这个地址（JSON 里只给了源地址，如 TVBox lives）。
class TvImportBundle {
  const TvImportBundle({
    this.name = '',
    this.url = '',
    this.epgUrl = '',
    this.channels = const [],
  });

  final String name;
  final String url;
  final String epgUrl;
  final List<TvChannel> channels;
}

/// 多源上限，防 JSON 里塞几千个源把导入拖死。
const _maxBundles = 200;

/// 导入解析入口：JSON / Base64 包裹 / M3U / TXT 按内容嗅探，
/// 返回一个或多个源。解析不到任何频道与源地址时返回空列表，
/// 调用方据此换 UA 重试或报错。
List<TvImportBundle> parseTvImport(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return const [];
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    final bundles = _parseJsonImport(trimmed);
    if (bundles.isNotEmpty) return bundles;
  }
  // Base64 包裹的订阅（整段无空白的长串）：解开再嗅探一遍。
  if (trimmed.length > 64 &&
      !trimmed.contains(RegExp(r'\s')) &&
      RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(trimmed)) {
    try {
      final decoded = decodeTvText(base64Decode(base64.normalize(trimmed)));
      if (decoded.contains('#EXT') || decoded.contains(',http')) {
        return parseTvImport(decoded);
      }
    } catch (_) {
      // 不是 Base64 就按普通文本走。
    }
  }
  final result = parseTvSource(text);
  if (result.channels.isEmpty) return const [];
  return [TvImportBundle(epgUrl: result.epgUrl, channels: result.channels)];
}

List<TvImportBundle> _parseJsonImport(String text) {
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    // TVBox 配置常带 // 注释行，去掉再试。
    try {
      decoded = jsonDecode(
        text
            .split(RegExp(r'\r?\n'))
            .where((line) => !line.trimLeft().startsWith('//'))
            .join('\n'),
      );
    } catch (_) {
      return const [];
    }
  }
  final bundles = _bundlesFromJson(decoded, 0);
  return bundles
      .where((b) => b.channels.isNotEmpty || b.url.isNotEmpty)
      .take(_maxBundles)
      .toList();
}

String _str(Map<dynamic, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final value = map[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
    if (value is num) return '$value';
  }
  return '';
}

const _nameKeys = ['name', 'title', 'channel_name', 'channelName', 'tvg-name'];
const _urlKeys = ['url', 'link', 'address', 'playUrl', 'play_url', 'src', 'href'];
const _groupKeys = ['group', 'category', 'group-title', 'groupTitle', 'type_name'];
const _logoKeys = ['logo', 'icon', 'pic', 'tvg-logo', 'image'];
const _epgKeys = ['epg', 'epgUrl', 'epg_url', 'tvgUrl', 'x-tvg-url'];
const _channelListKeys = ['channels', 'channelList', 'list', 'items', 'data'];

Map<String, String> _jsonHeaders(Map<dynamic, dynamic> map) {
  final headers = <String, String>{};
  final raw = map['headers'] ?? map['header'];
  if (raw is Map) {
    raw.forEach((k, v) {
      if ('$v'.trim().isNotEmpty) headers['$k'] = '$v'.trim();
    });
  }
  final ua = _str(map, ['ua', 'userAgent', 'user-agent']);
  if (ua.isNotEmpty) headers['User-Agent'] = ua;
  final referer = _str(map, ['referer', 'referrer']);
  if (referer.isNotEmpty) headers['Referer'] = referer;
  return headers;
}

/// 地址看起来是播放列表/订阅（还要再拉）而不是一条播放流。
bool _looksLikePlaylistUrl(String url) {
  final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
  return path.endsWith('.m3u') ||
      path.endsWith('.txt') ||
      path.endsWith('.json') ||
      path.endsWith('.php') ||
      path.endsWith('.xml');
}

List<TvChannel> _channelsFromJsonList(
  List<dynamic> list, {
  String group = '',
  Map<String, String> headers = const {},
}) {
  final channels = <TvChannel>[];
  for (final item in list) {
    if (item is String) {
      // 字符串条目按 TXT 一行「台名,地址」解析。
      channels.addAll(_parseTxt(item).channels);
      continue;
    }
    if (item is! Map) continue;
    final name = _str(item, _nameKeys);
    final itemGroup = _str(item, _groupKeys);
    final itemHeaders = {...headers, ..._jsonHeaders(item)};
    // 条目里还有子频道列表（分组写法）：递归，组名取条目名。
    var nested = false;
    for (final key in _channelListKeys) {
      final sub = item[key];
      if (sub is List && sub.isNotEmpty && sub.first is Map) {
        nested = true;
        channels.addAll(
          _channelsFromJsonList(
            sub,
            group: name.isNotEmpty ? name : group,
            headers: itemHeaders,
          ),
        );
        break;
      }
    }
    if (nested) continue;
    final rawUrls = <String>[];
    for (final key in _urlKeys) {
      final value = item[key];
      if (value is String && value.trim().isNotEmpty) {
        rawUrls.add(value.trim());
        break;
      }
      if (value is List) {
        rawUrls.addAll(
          value.whereType<String>().map((v) => v.trim()).where((v) => v.isNotEmpty),
        );
        if (rawUrls.isNotEmpty) break;
      }
    }
    for (final raw in rawUrls) {
      // 同一台多线路以 # 分隔（TVBox 写法），每段都是地址才拆。
      final parts = raw.split('#').map((p) => p.trim()).toList();
      final urls = parts.length > 1 && parts.every(_schemePattern.hasMatch)
          ? parts
          : [raw];
      for (final part in urls) {
        final (url, pipeHeaders) = _cleanUrl(part);
        if (!_schemePattern.hasMatch(url)) continue;
        channels.add(
          TvChannel(
            name: name.isEmpty ? (Uri.tryParse(url)?.host ?? '未命名频道') : name,
            url: url,
            group: itemGroup.isNotEmpty
                ? itemGroup
                : (group.isNotEmpty ? group : '未分组'),
            logo: _str(item, _logoKeys),
            tvgId: _str(item, ['tvg-id', 'tvgId', 'id']),
            tvgName: _str(item, ['tvg-name', 'tvgName']),
            headers: {...itemHeaders, ...pipeHeaders},
          ),
        );
        if (channels.length >= _maxChannels) return channels;
      }
    }
  }
  return channels;
}

/// JSON 里的一个源条目 → bundle（可能只有地址待拉取）。
TvImportBundle? _bundleFromEntry(Map<dynamic, dynamic> map) {
  final name = _str(map, _nameKeys);
  var epgUrl = _str(map, _epgKeys);
  // TVBox epg 有时是带 {name} 占位或 $ 后缀的模板，不是可拉地址。
  if (epgUrl.contains('{')) epgUrl = '';
  epgUrl = epgUrl.split('\$').first.trim();
  if (!_schemePattern.hasMatch(epgUrl)) epgUrl = '';
  final headers = _jsonHeaders(map);

  // 内嵌文本内容（M3U/TXT 字符串）。
  final content = _str(map, ['content', 'text', 'm3u', 'txt']);
  if (content.isNotEmpty) {
    final inner = parseTvImport(content);
    if (inner.isNotEmpty) {
      final first = inner.first;
      return TvImportBundle(
        name: name.isNotEmpty ? name : first.name,
        epgUrl: epgUrl.isNotEmpty ? epgUrl : first.epgUrl,
        channels: first.channels,
      );
    }
  }
  // 内嵌频道列表。
  for (final key in _channelListKeys) {
    final sub = map[key];
    if (sub is List && sub.isNotEmpty) {
      final channels = _channelsFromJsonList(sub, headers: headers);
      if (channels.isNotEmpty) {
        return TvImportBundle(name: name, epgUrl: epgUrl, channels: channels);
      }
    }
  }
  // 只有源地址（TVBox lives / 多源数组条目）。
  final url = _str(map, _urlKeys);
  if (_schemePattern.hasMatch(url)) {
    return TvImportBundle(name: name, url: url, epgUrl: epgUrl);
  }
  return null;
}

List<TvImportBundle> _bundlesFromJson(Object? node, int depth) {
  if (depth > 4 || node == null) return const [];
  if (node is List) {
    if (node.isEmpty) return const [];
    final maps = node.whereType<Map<dynamic, dynamic>>().toList();
    // 条目带频道列表/内嵌内容，或地址全是播放列表 → 多源数组。
    final asSources = maps.isNotEmpty &&
        maps.every(
          (m) =>
              _channelListKeys.any((k) => m[k] is List) ||
              _str(m, ['content', 'text']).isNotEmpty ||
              _looksLikePlaylistUrl(_str(m, _urlKeys)),
        );
    if (asSources) {
      return [
        for (final map in maps)
          if (_bundleFromEntry(map) case final bundle?) bundle,
      ];
    }
    // 否则整表就是频道列表，一个源。
    final channels = _channelsFromJsonList(node);
    return channels.isEmpty
        ? const []
        : [TvImportBundle(channels: channels)];
  }
  if (node is Map) {
    // TVBox lives / sources 多源键。
    for (final key in ['lives', 'sources', 'subscribes', 'playlists']) {
      final sub = node[key];
      if (sub is List && sub.isNotEmpty) {
        return [
          for (final item in sub)
            if (item is Map)
              if (_bundleFromEntry(item) case final bundle?) bundle,
        ];
      }
    }
    // data/result 包裹层。
    for (final key in ['data', 'result']) {
      final sub = node[key];
      if (sub is List || sub is Map) {
        final bundles = _bundlesFromJson(sub, depth + 1);
        if (bundles.isNotEmpty) {
          // 外层带源名/EPG 时补到单个源上。
          if (bundles.length == 1 && bundles.first.name.isEmpty) {
            final name = _str(node, _nameKeys);
            var epgUrl = _str(node, _epgKeys).split('\$').first.trim();
            if (!_schemePattern.hasMatch(epgUrl)) epgUrl = '';
            if (name.isNotEmpty || epgUrl.isNotEmpty) {
              final first = bundles.first;
              return [
                TvImportBundle(
                  name: name,
                  url: first.url,
                  epgUrl: epgUrl.isNotEmpty ? epgUrl : first.epgUrl,
                  channels: first.channels,
                ),
              ];
            }
          }
          return bundles;
        }
      }
    }
    // 单源对象（带频道列表/内嵌内容/源地址）。
    final single = _bundleFromEntry(node);
    if (single != null &&
        (single.channels.isNotEmpty || _looksLikePlaylistUrl(single.url))) {
      return [single];
    }
    // 分组对象：{"央视":[...], "卫视":[...]}。
    final grouped = <TvChannel>[];
    var groupCount = 0;
    node.forEach((key, value) {
      if (value is List && value.isNotEmpty && value.first is Map) {
        final channels = _channelsFromJsonList(value, group: '$key');
        if (channels.isNotEmpty) {
          groupCount++;
          grouped.addAll(channels);
        }
      }
    });
    if (groupCount > 0) {
      return [
        TvImportBundle(
          name: _str(node, _nameKeys),
          channels: grouped.take(_maxChannels).toList(),
        ),
      ];
    }
    if (single != null) return [single];
  }
  return const [];
}

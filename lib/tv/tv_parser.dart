import 'dart:convert';

import 'package:fast_gbk/fast_gbk.dart';

import 'tv_models.dart';

/// 直播源文本解析：M3U（group-title 分类 / tvg-logo 台标 /
/// tvg-id、tvg-name 配 EPG / 头部 x-tvg-url 节目单地址）与
/// TXT（「分类,#genre#」分行 +「台名,地址」）。两种格式自动识别，
/// 地址与文件导入共用这一条路。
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
    // 台名与地址以第一个逗号（半角/全角）分隔。
    var comma = line.indexOf(',');
    final fullWidth = line.indexOf('，');
    if (comma < 0 || (fullWidth >= 0 && fullWidth < comma)) comma = fullWidth;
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

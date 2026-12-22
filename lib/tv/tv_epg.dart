import 'dart:convert';
import 'dart:io';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter/foundation.dart';

import 'tv_fetch.dart';
import 'tv_models.dart';

/// 仓鼠电视节目单（EPG）：拉 M3U 头 x-tvg-url 声明的 XMLTV 解析。
/// XMLTV 文件常有几 MB 到几十 MB，不走 DOM 全量解析，用扫描式正则
/// 只抽 channel/programme，且只留「今天 0 点 ~ 明天之后 48 小时」
/// 窗口内的节目，内存和缓存都压得住。解析放 compute 后台 isolate。
class EpgProgramme {
const EpgProgramme({
required this.title,
required this.start,
required this.stop,
this.desc = '',
});

final String title;

/// 本地时间。
final DateTime start;
final DateTime stop;
final String desc;

bool isOnAt(DateTime now) =>!now.isBefore(start) && now.isBefore(stop);
}

class _EpgChannel {
_EpgChannel({required this.id, required this.names});

final String id;
final List<String> names;
final List<EpgProgramme> programmes = [];
}

class TvEpgGuide {
TvEpgGuide._(this._channels, this.fetchedAt) {
for (final channel in _channels) {
channel.programmes.sort((a, b) => a.start.compareTo(b.start));
if (channel.id.isNotEmpty) {
_byId.putIfAbsent(channel.id.toLowerCase(), () => channel);
}
for (final name in channel.names) {
final key = normalizeEpgName(name);
if (key.isNotEmpty) _byName.putIfAbsent(key, () => channel);
}
}
}

final List<_EpgChannel> _channels;
final Map<String, _EpgChannel> _byId = {};
final Map<String, _EpgChannel> _byName = {};

/// 拉取时间，判新鲜度（6 小时内不重复拉）。
final DateTime fetchedAt;

bool get isEmpty => _channels.isEmpty;
int get channelCount => _channels.length;

_EpgChannel? _match(TvChannel channel) {
if (channel.tvgId.isNotEmpty) {
final hit = _byId[channel.tvgId.toLowerCase()];
if (hit!= null) return hit;
}
// tvg-name 优先于台名（台名常带「高清」等后缀，规范化也会剥）。
for (final candidate in [channel.tvgName, channel.name]) {
if (candidate.isEmpty) continue;
final hit = _byName[normalizeEpgName(candidate)];
if (hit!= null) return hit;
}
return null;
}

/// 该台节目表（已按开始时间排序），没配上返回空表。
List<EpgProgramme> programmesFor(TvChannel channel) =>
_match(channel)?.programmes?? const [];

/// 正在播的节目，没有返回 null（UI 显示「暂无节目信息」）。
EpgProgramme? currentFor(TvChannel channel, [DateTime? at]) {
final now = at?? DateTime.now();
for (final programme in programmesFor(channel)) {
if (programme.isOnAt(now)) return programme;
if (programme.start.isAfter(now)) break;
}
return null;
}

/// 下一个节目（当前节目之后的第一档）。
EpgProgramme? nextFor(TvChannel channel, [DateTime? at]) {
final now = at?? DateTime.now();
for (final programme in programmesFor(channel)) {
if (programme.start.isAfter(now)) return programme;
}
return null;
}

Map<String, dynamic> toJson() => {
'fetchedAt': fetchedAt.millisecondsSinceEpoch,
'channels': [
for (final channel in _channels)
{
'id': channel.id,
'names': channel.names,
'programmes': [
for (final p in channel.programmes)
[
p.start.millisecondsSinceEpoch,
p.stop.millisecondsSinceEpoch,
p.title,
p.desc,
],
],
},
],
};

static TvEpgGuide? fromJson(dynamic v) {
if (v is! Map) return null;
final fetchedAt = (v['fetchedAt'] as num?)?.toInt()?? 0;
final rawChannels = v['channels'];
if (rawChannels is! List) return null;
final channels = <_EpgChannel>[];
for (final raw in rawChannels) {
if (raw is! Map) continue;
final channel = _EpgChannel(
id: '${raw['id']?? ''}',
names: raw['names'] is List
? (raw['names'] as List).map((n) => '$n').toList()
: const [],
);
final programmes = raw['programmes'];
if (programmes is List) {
for (final p in programmes) {
if (p is List && p.length >= 3) {
channel.programmes.add(
EpgProgramme(
start: DateTime.fromMillisecondsSinceEpoch(
(p[0] as num).toInt(),
),
stop: DateTime.fromMillisecondsSinceEpoch(
(p[1] as num).toInt(),
),
title: '${p[2]}',
desc: p.length > 3? '${p[3]}': '',
),
);
}
}
}
if (channel.programmes.isNotEmpty) channels.add(channel);
}
if (channels.isEmpty) return null;
return TvEpgGuide._(
channels,
DateTime.fromMillisecondsSinceEpoch(fetchedAt),
);
}
}

/// 台名规范化（EPG 配台用）：小写、去空格/连字符、剥「高清/HD/4K/
/// 频道」等后缀，让 CCTV-1综合 / CCTV1高清 / CCTV-1 能对上。
String normalizeEpgName(String name) {
var s = name.toLowerCase().replaceAll(RegExp(r'[\s\-_·・（）()\[\]]'), '');
const suffixes = [
'高清', '标清', '超清', '蓝光', '频道', '电视台',
'fhd', 'uhd', 'hd', '4k', '8k', '1080p', '720p',
];
var changed = true;
while (changed && s.length > 2) {
changed = false;
for (final suffix in suffixes) {
if (s.endsWith(suffix) && s.length > suffix.length) {
s = s.substring(0, s.length - suffix.length);
changed = true;
}
}
}
return s;
}

final _channelPattern = RegExp(
r'<channel\s+id="([^"]*)"[^>]*>(.*?)</channel>',
dotAll: true,
);
final _displayNamePattern = RegExp(
r'<display-name[^>]*>(.*?)</display-name>',
dotAll: true,
);
final _programmePattern = RegExp(
r'<programme\s+([^>]*)>(.*?)</programme>',
dotAll: true,
);
final _titlePattern = RegExp(r'<title[^>]*>(.*?)</title>', dotAll: true);
final _descPattern = RegExp(r'<desc[^>]*>(.*?)</desc>', dotAll: true);
final _attrPattern = RegExp(r'(\w+)="([^"]*)"');
final _timePattern = RegExp(
r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?\s*([+-]\d{4})?',
);

String _xmlText(String raw) {
var s = raw.trim();
if (s.startsWith('<![CDATA[') && s.endsWith(']]>')) {
s = s.substring(9, s.length - 3).trim();
}
return s
.replaceAll('&lt;', '<')
.replaceAll('&gt;', '>')
.replaceAll('&quot;', '"')
.replaceAll('&apos;', "'")
.replaceAll('&amp;', '&')
.trim();
}

/// XMLTV 时间「20261222190000 +0800」转本地时间。
/// 没带时区按 +0800 理解（国内 EPG 常见写法，标准默认 UTC 反而对不上）。
DateTime? _parseXmltvTime(String raw) {
final match = _timePattern.firstMatch(raw.trim());
if (match == null) return null;
int part(int i) => int.parse(match.group(i)!);
final utc = DateTime.utc(
part(1), part(2), part(3), part(4), part(5),
match.group(6) == null? 0: part(6),
);
final zone = match.group(7)?? '+0800';
final sign = zone.startsWith('-')? -1: 1;
final offset = Duration(
hours: int.parse(zone.substring(1, 3)),
minutes: int.parse(zone.substring(3, 5)),
);
return utc.subtract(offset * sign).toLocal();
}

/// 解析 XMLTV 文本（compute 入口，顶层函数）。
TvEpgGuide parseXmltv(String text) {
final now = DateTime.now();
final windowStart = DateTime(now.year, now.month, now.day);
final windowEnd = now.add(const Duration(hours: 48));
final byId = <String, _EpgChannel>{};
for (final match in _channelPattern.allMatches(text)) {
final id = match.group(1)!.trim();
if (id.isEmpty || byId.containsKey(id)) continue;
final names = _displayNamePattern
.allMatches(match.group(2)!)
.map((m) => _xmlText(m.group(1)!))
.where((n) => n.isNotEmpty)
.toList();
byId[id] = _EpgChannel(id: id, names: names);
if (byId.length >= 8000) break;
}
for (final match in _programmePattern.allMatches(text)) {
final attrs = <String, String>{
for (final a in _attrPattern.allMatches(match.group(1)!))
a.group(1)!: a.group(2)!,
};
final channelId = (attrs['channel']?? '').trim();
if (channelId.isEmpty) continue;
final start = _parseXmltvTime(attrs['start']?? '');
final stop = _parseXmltvTime(attrs['stop']?? '');
if (start == null || stop == null ||!stop.isAfter(start)) continue;
if (!stop.isAfter(windowStart) || start.isAfter(windowEnd)) continue;
final body = match.group(2)!;
final titleMatch = _titlePattern.firstMatch(body);
if (titleMatch == null) continue;
final title = _xmlText(titleMatch.group(1)!);
if (title.isEmpty) continue;
final descMatch = _descPattern.firstMatch(body);
final channel = byId.putIfAbsent(
channelId,
() => _EpgChannel(id: channelId, names: const []),
);
channel.programmes.add(
EpgProgramme(
title: title,
start: start,
stop: stop,
desc: descMatch == null? '': _xmlText(descMatch.group(1)!),
),
);
}
final channels = byId.values
.where((c) => c.programmes.isNotEmpty)
.toList();
return TvEpgGuide._(channels, now);
}

/// 拉取并解析 EPG。支持.gz 压缩包与 GBK 编码的 XMLTV。
Future<TvEpgGuide> fetchTvEpg(String url) async {
var bytes = await tvFetchBytes(url, maxBytes: 96 * 1024 * 1024);
// gzip 魔数：.gz 文件常以普通文件下发（非 Content-Encoding）。
if (bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B) {
bytes = GZipCodec().decode(bytes);
}
final head = String.fromCharCodes(
bytes.take(256).where((b) => b < 128),
).toLowerCase();
final String text;
if (head.contains('encoding="gb') || head.contains("encoding='gb")) {
text = GbkCodec(allowMalformed: true).decode(bytes);
} else {
text = utf8.decode(bytes, allowMalformed: true);
}
if (!text.contains('<programme')) {
throw const TvFetchException('节目单地址返回的内容不是 XMLTV');
}
return compute(parseXmltv, text);
}

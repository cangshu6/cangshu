import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'tv_epg.dart';
import 'tv_fetch.dart';
import 'tv_models.dart';
import 'tv_parser.dart';

/// 仓鼠电视个人库：导入的直播源与当前频道，存 app support 的 tv/
/// 目录，与其他子软件物理分开。零内置源，没导入就是空的。
///
/// - tv/store.json：源列表元数据 / 当前源 / 各源上次看的频道，原子写
/// - tv/channels/<源id>.json：该源频道列表（可能上万台，不进 store）
/// - tv/epg/<源id>.json：该源节目单缓存
class TvStore extends ChangeNotifier {
  TvStore._();

  List<TvSource> sources = [];
  String? activeSourceId;

  /// 当前源的频道列表（切源时从 tv/channels/ 读入）。
  List<TvChannel> channels = [];

  /// 当前源节目单（缓存或刚拉的），无 EPG / 没拉到为 null。
  TvEpgGuide? guide;
  var epgLoading = false;
  String? epgError;

  /// 正在拉节目单的源 id（切源后旧拉取结果丢弃、新源照常拉）。
  String? _epgLoadingFor;

  /// 各源上次看的频道 key（sourceId -> TvChannel.key）。
  Map<String, String> lastChannelKeys = {};

  /// 电视播放器设置（画面比例/静音/软件解码优先/内核/屏显/片名标识），
  /// 跟源数据一起存 tv/store.json，重启记住。
  String playerAspect = 'adapt';
  var playerMuted = false;
  var playerSoftwareDecode = false;

  /// 播放内核：mpv（media_kit）/ exo（Media3 ExoPlayer）。
  String playerKernel = 'mpv';

  /// 屏显多选：标题/网速/时间/迷你进度条（默认网速+时间，照参考图）。
  var playerOsdTitle = false;
  var playerOsdSpeed = true;
  var playerOsdTime = true;
  var playerOsdProgress = false;

  /// 片名标识：always 常显 / off 关闭 / topLeft 左上 / topRight 右上 /
  /// bottomLeft 左下。旧版 showNameTag 开关迁移：关→off，开→always。
  String playerNameTagMode = 'always';
  bool get playerShowNameTag => playerNameTagMode != 'off';

  Directory? _dir;
  Future<void> _writeChain = Future.value();
  var _idCounter = 0;

  TvSource? get activeSource {
    for (final source in sources) {
      if (source.id == activeSourceId) return source;
    }
    return null;
  }

  /// 分类名（按源里出现顺序）。
  List<String> get groupNames {
    final seen = <String>{};
    final result = <String>[];
    for (final channel in channels) {
      if (seen.add(channel.group)) result.add(channel.group);
    }
    return result;
  }

  List<TvChannel> channelsOf(String group) =>
      channels.where((c) => c.group == group).toList();

  /// 上次看的频道（当前源），不在列表里返回 null。
  TvChannel? get lastChannel {
    final key = lastChannelKeys[activeSourceId];
    if (key == null) return null;
    for (final channel in channels) {
      if (channel.key == key) return channel;
    }
    return null;
  }

  Directory get _root => _dir ?? Directory.systemTemp;
  File get _storeFile => File(p.join(_root.path, 'store.json'));
  File _channelsFile(String id) =>
      File(p.join(_root.path, 'channels', '$id.json'));
  File _epgFile(String id) => File(p.join(_root.path, 'epg', '$id.json'));

  static Future<TvStore> load() async {
    final store = TvStore._();
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'tv'));
    await dir.create(recursive: true);
    store._dir = dir;
    try {
      if (await store._storeFile.exists()) {
        final decoded = jsonDecode(await store._storeFile.readAsString());
        if (decoded is Map) {
          final rawSources = decoded['sources'];
          if (rawSources is List) {
            store.sources = rawSources
                .map(TvSource.fromJson)
                .whereType<TvSource>()
                .toList();
          }
          store.activeSourceId = '${decoded['activeSourceId'] ?? ''}';
          final last = decoded['lastChannelKeys'];
          if (last is Map) {
            store.lastChannelKeys = last.map((k, v) => MapEntry('$k', '$v'));
          }
          final player = decoded['player'];
          if (player is Map) {
            store.playerAspect = '${player['aspect'] ?? 'adapt'}';
            store.playerMuted = player['muted'] == true;
            store.playerSoftwareDecode = player['softwareDecode'] == true;
            store.playerKernel =
                player['kernel'] == 'exo' ? 'exo' : 'mpv';
            store.playerOsdTitle = player['osdTitle'] == true;
            store.playerOsdSpeed = player['osdSpeed'] != false;
            store.playerOsdTime = player['osdTime'] != false;
            store.playerOsdProgress = player['osdProgress'] == true;
            const tagModes = {'always', 'off', 'topLeft', 'topRight', 'bottomLeft'};
            final tagMode = '${player['nameTagMode'] ?? ''}';
            store.playerNameTagMode = tagModes.contains(tagMode)
                ? tagMode
                : (player['showNameTag'] == false ? 'off' : 'always');
          }
        }
      }
    } catch (_) {
      // 损坏就空库起步，不挡进电视。
    }
    if (store.activeSource == null) {
      store.activeSourceId = store.sources.firstOrNull?.id;
    }
    await store._loadActiveChannels();
    await store._loadCachedEpg();
    return store;
  }

  Future<void> _loadActiveChannels() async {
    final id = activeSourceId;
    channels = [];
    if (id == null) return;
    try {
      final file = _channelsFile(id);
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map && decoded['channels'] is List) {
        channels = (decoded['channels'] as List)
            .map(TvChannel.fromJson)
            .whereType<TvChannel>()
            .toList();
      }
    } catch (_) {
      channels = [];
    }
  }

  Future<void> _loadCachedEpg() async {
    guide = null;
    epgError = null;
    final id = activeSourceId;
    if (id == null) return;
    try {
      final file = _epgFile(id);
      if (!await file.exists()) return;
      guide = TvEpgGuide.fromJson(jsonDecode(await file.readAsString()));
    } catch (_) {
      guide = null;
    }
  }

  /// 原子写 JSON（tmp + rename），串行落盘防并发写坏。
  Future<void> _writeJson(File file, Object? data) {
    final snapshot = jsonEncode(data);
    _writeChain = _writeChain.then((_) async {
      try {
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(snapshot, flush: true);
        await tmp.rename(file.path);
      } catch (_) {}
    });
    return _writeChain;
  }

  void _save() {
    unawaited(
      _writeJson(_storeFile, {
        'sources': sources.map((s) => s.toJson()).toList(),
        'activeSourceId': activeSourceId ?? '',
        'lastChannelKeys': lastChannelKeys,
        'player': {
          'aspect': playerAspect,
          'muted': playerMuted,
          'softwareDecode': playerSoftwareDecode,
          'kernel': playerKernel,
          'osdTitle': playerOsdTitle,
          'osdSpeed': playerOsdSpeed,
          'osdTime': playerOsdTime,
          'osdProgress': playerOsdProgress,
          'nameTagMode': playerNameTagMode,
          'showNameTag': playerShowNameTag,
        },
      }),
    );
  }

  String _newId() =>
      '${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}${_idCounter++}';

  /// 导入结果落库并切为当前源。频道为空抛错，不落半截数据。
  Future<TvSource> _adopt({
    required String name,
    required String url,
    required bool fromFile,
    required TvParseResult result,
    TvSource? replacing,
  }) async {
    if (result.channels.isEmpty) {
      throw const TvFetchException(
        '没解析到频道，确认是 M3U/TXT 直播源（TXT 需「台名,地址」格式）',
      );
    }
    final source =
        (replacing ??
                TvSource(
                  id: _newId(),
                  name: name,
                  url: url,
                  epgUrl: '',
                  channelCount: 0,
                  updatedAt: 0,
                  fromFile: fromFile,
                ))
            .copyWith(
              name: name.isNotEmpty
                  ? name
                  : (replacing?.name ?? '直播源'),
              epgUrl: result.epgUrl,
              channelCount: result.channels.length,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            );
    await _writeJson(_channelsFile(source.id), {
      'channels': result.channels.map((c) => c.toJson()).toList(),
    });
    final index = sources.indexWhere((s) => s.id == source.id);
    if (index >= 0) {
      sources[index] = source;
    } else {
      sources.insert(0, source);
    }
    activeSourceId = source.id;
    channels = result.channels;
    // 源内容变了，旧节目单缓存作废，重新拉。
    guide = null;
    epgError = null;
    try {
      final epgFile = _epgFile(source.id);
      if (await epgFile.exists()) await epgFile.delete();
    } catch (_) {}
    _save();
    notifyListeners();
    unawaited(ensureEpg());
    return source;
  }

  /// 按地址导入（M3U/TXT 订阅）。同地址已导入则刷新它并切过去。
  Future<TvSource> addFromUrl({required String name, required String url}) async {
    final address = url.trim();
    final bytes = await tvFetchBytes(address);
    final result = parseTvSource(decodeTvText(bytes));
    TvSource? existing;
    for (final source in sources) {
      if (!source.fromFile && source.url == address) existing = source;
    }
    return _adopt(
      name: name.trim().isEmpty
          ? (existing?.name ?? Uri.tryParse(address)?.host ?? '直播源')
          : name.trim(),
      url: address,
      fromFile: false,
      result: result,
      replacing: existing,
    );
  }

  /// 按本地文件导入（M3U/TXT），[name] 一般传文件名去扩展名。
  Future<TvSource> addFromBytes({
    required String name,
    required List<int> bytes,
  }) async {
    final result = parseTvSource(decodeTvText(bytes));
    return _adopt(
      name: name.trim().isEmpty ? '本地直播源' : name.trim(),
      url: '',
      fromFile: true,
      result: result,
    );
  }

  /// 刷新一个地址源（重新拉订阅），并切为当前源。
  Future<TvSource> refreshSource(TvSource source) async {
    if (source.fromFile || source.url.isEmpty) {
      throw const TvFetchException('本地文件导入的源不能刷新，删了重新导入');
    }
    final bytes = await tvFetchBytes(source.url);
    final result = parseTvSource(decodeTvText(bytes));
    return _adopt(
      name: source.name,
      url: source.url,
      fromFile: false,
      result: result,
      replacing: source,
    );
  }

  /// 切换当前源：读它的频道与节目单缓存，过期则后台重拉 EPG。
  Future<void> setActive(String id) async {
    if (id == activeSourceId && channels.isNotEmpty) return;
    if (!sources.any((s) => s.id == id)) return;
    activeSourceId = id;
    await _loadActiveChannels();
    await _loadCachedEpg();
    _save();
    notifyListeners();
    unawaited(ensureEpg());
  }

  Future<void> removeSource(String id) async {
    final wasActive = id == activeSourceId;
    sources.removeWhere((s) => s.id == id);
    lastChannelKeys.remove(id);
    for (final file in [_channelsFile(id), _epgFile(id)]) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    if (wasActive) {
      activeSourceId = sources.firstOrNull?.id;
      await _loadActiveChannels();
      await _loadCachedEpg();
      unawaited(ensureEpg());
    }
    _save();
    notifyListeners();
  }

  /// 播放器设置改完落盘（不 notify，界面自己 setState）。
  void savePlayerPrefs() => _save();

  /// 记当前源上次看的频道，下次进来接着播。
  void rememberChannel(TvChannel channel) {
    final id = activeSourceId;
    if (id == null || lastChannelKeys[id] == channel.key) return;
    lastChannelKeys[id] = channel.key;
    _save();
  }

  /// 拉当前源节目单：无 EPG 地址直接无节目信息；缓存 6 小时内
  /// 不重复拉（[force] 除外，节目预告页手动重试用）。
  Future<void> ensureEpg({bool force = false}) async {
    final source = activeSource;
    if (source == null || source.epgUrl.isEmpty) return;
    if (epgLoading && _epgLoadingFor == source.id) return;
    final cached = guide;
    if (!force &&
        cached != null &&
        DateTime.now().difference(cached.fetchedAt) <
            const Duration(hours: 6)) {
      return;
    }
    epgLoading = true;
    _epgLoadingFor = source.id;
    notifyListeners();
    try {
      final fetched = await fetchTvEpg(source.epgUrl);
      // 拉取期间切了源，丢弃这次结果，别串到别的源上。
      if (activeSourceId != source.id) return;
      guide = fetched;
      epgError = null;
      unawaited(_writeJson(_epgFile(source.id), fetched.toJson()));
    } catch (e) {
      if (activeSourceId == source.id) epgError = '$e';
    } finally {
      if (_epgLoadingFor == source.id) {
        epgLoading = false;
        _epgLoadingFor = null;
      }
      notifyListeners();
    }
  }
}

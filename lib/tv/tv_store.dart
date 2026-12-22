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

/// 一次导入的结果：成功落库的源、频道总数、失败个数
/// （多源 JSON 里个别源拉不到不挡其他源）。
class TvImportSummary {
  const TvImportSummary({
    required this.sources,
    required this.channelCount,
    required this.failed,
  });

  final List<TvSource> sources;
  final int channelCount;
  final int failed;
}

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
  /// bottomLeft 左下 / bottomRight 右下。旧版 showNameTag 开关迁移：
  /// 关→off，开→always。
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
            const tagModes = {
              'always',
              'off',
              'topLeft',
              'topRight',
              'bottomLeft',
              'bottomRight',
            };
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

  /// 导入结果落库，默认切为当前源（多源导入时只切第一个）。
  /// 频道为空抛错，不落半截数据。
  Future<TvSource> _adopt({
    required String name,
    required String url,
    required bool fromFile,
    required TvParseResult result,
    TvSource? replacing,
    bool activate = true,
  }) async {
    if (result.channels.isEmpty) {
      throw const TvFetchException(
        '没解析到频道，确认是 M3U/TXT/JSON 直播源（TXT 需「台名,地址」格式）',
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
    // 源内容变了，旧节目单缓存作废。
    try {
      final epgFile = _epgFile(source.id);
      if (await epgFile.exists()) await epgFile.delete();
    } catch (_) {}
    if (activate) {
      activeSourceId = source.id;
      channels = result.channels;
      guide = null;
      epgError = null;
    }
    _save();
    notifyListeners();
    if (activate) unawaited(ensureEpg());
    return source;
  }

  /// 拉一个地址并解析成源列表。浏览器 UA 解析不到频道时换
  /// okhttp UA 重试——不少 .php 接口只认 okhttp，浏览器 UA
  /// 返回的是主机商 HTML 页。
  Future<List<TvImportBundle>> _fetchBundles(String address) async {
    final bytes = await tvFetchBytes(address);
    var bundles = parseTvImport(decodeTvText(bytes));
    if (bundles.isEmpty) {
      final retryBytes = await tvFetchBytes(
        address,
        userAgent: tvOkhttpUserAgent,
      );
      bundles = parseTvImport(decodeTvText(retryBytes));
    }
    return bundles;
  }

  /// 把拆出的源逐个落库：只有地址的先拉取（拉回多源再展开一层），
  /// 同地址已导入则刷新它。第一个成功的切为当前源。
  Future<TvImportSummary> _adoptBundles(
    List<TvImportBundle> bundles, {
    required String userName,
    required String originUrl,
    required bool fromFile,
    int depth = 0,
  }) async {
    final adopted = <TvSource>[];
    var failed = 0;
    for (var i = 0; i < bundles.length; i++) {
      final bundle = bundles[i];
      try {
        if (bundle.channels.isEmpty && bundle.url.isNotEmpty) {
          if (depth >= 2) {
            failed++;
            continue;
          }
          final inner = await _fetchBundles(bundle.url);
          if (inner.isEmpty) {
            failed++;
            continue;
          }
          final sub = await _adoptBundles(
            [
              for (final b in inner)
                TvImportBundle(
                  name: b.name.isNotEmpty ? b.name : bundle.name,
                  url: b.url.isNotEmpty ? b.url : bundle.url,
                  epgUrl: b.epgUrl.isNotEmpty ? b.epgUrl : bundle.epgUrl,
                  channels: b.channels,
                ),
            ],
            userName: bundles.length == 1 ? userName : '',
            originUrl: bundle.url,
            fromFile: false,
            depth: depth + 1,
          );
          adopted.addAll(sub.sources);
          failed += sub.failed;
          continue;
        }
        final url = bundle.url.isNotEmpty
            ? bundle.url
            : (bundles.length == 1 ? originUrl : '');
        TvSource? existing;
        if (url.isNotEmpty) {
          for (final source in sources) {
            if (!source.fromFile && source.url == url) existing = source;
          }
        }
        final name = bundles.length == 1 && userName.isNotEmpty
            ? userName
            : (bundle.name.isNotEmpty
                  ? bundle.name
                  : (existing?.name ??
                        Uri.tryParse(url)?.host ??
                        '直播源${i + 1}'));
        adopted.add(
          await _adopt(
            name: name,
            url: url,
            fromFile: fromFile && url.isEmpty,
            result: TvParseResult(
              channels: bundle.channels,
              epgUrl: bundle.epgUrl,
            ),
            replacing: existing,
            activate: adopted.isEmpty && depth == 0,
          ),
        );
      } catch (_) {
        failed++;
      }
    }
    if (adopted.isEmpty) {
      throw const TvFetchException(
        '没解析到频道，确认是 M3U/TXT/JSON 直播源（TXT 需「台名,地址」格式）',
      );
    }
    // 多源展开时第一个可能没切过去，这里统一切到第一个成功的。
    if (depth == 0 && activeSourceId != adopted.first.id) {
      await setActive(adopted.first.id);
    }
    return TvImportSummary(
      sources: adopted,
      channelCount: adopted.fold(0, (sum, s) => sum + s.channelCount),
      failed: failed,
    );
  }

  /// 按地址导入：M3U/TXT/JSON 按内容嗅探，一个地址含多个源
  /// （JSON 多源 / TVBox lives）全部拆开导入。同地址已导入则刷新。
  Future<TvImportSummary> addFromUrl({
    required String name,
    required String url,
  }) async {
    final address = url.trim();
    final bundles = await _fetchBundles(address);
    return _adoptBundles(
      bundles,
      userName: name.trim(),
      originUrl: address,
      fromFile: false,
    );
  }

  /// 按本地文件导入（M3U/TXT/JSON），[name] 一般传文件名去扩展名。
  /// 文件里是多源 JSON 同样拆开；条目只有地址的会联网拉取。
  Future<TvImportSummary> addFromBytes({
    required String name,
    required List<int> bytes,
  }) async {
    final bundles = parseTvImport(decodeTvText(bytes));
    return _adoptBundles(
      bundles,
      userName: name.trim().isEmpty ? '本地直播源' : name.trim(),
      originUrl: '',
      fromFile: true,
    );
  }

  /// 刷新一个地址源（重新拉订阅），并切为当前源。地址现在返回
  /// 多源时，与本源同名/同地址的那个刷新进本源，其余作为新源导入。
  Future<TvSource> refreshSource(TvSource source) async {
    if (source.fromFile || source.url.isEmpty) {
      throw const TvFetchException('本地文件导入的源不能刷新，删了重新导入');
    }
    final bundles = await _fetchBundles(source.url);
    if (bundles.isEmpty) {
      throw const TvFetchException('没解析到频道，源可能已失效');
    }
    var index = bundles.indexWhere(
      (b) => b.url == source.url || (b.name.isNotEmpty && b.name == source.name),
    );
    if (index < 0) index = 0;
    final main = bundles[index];
    final TvSource refreshed;
    if (main.channels.isNotEmpty) {
      refreshed = await _adopt(
        name: source.name,
        url: source.url,
        fromFile: false,
        result: TvParseResult(channels: main.channels, epgUrl: main.epgUrl),
        replacing: source,
      );
    } else {
      // 主条目只有地址：拉回来刷新进本源。
      final inner = await _fetchBundles(main.url);
      final first = inner.firstWhere(
        (b) => b.channels.isNotEmpty,
        orElse: () => const TvImportBundle(),
      );
      if (first.channels.isEmpty) {
        throw const TvFetchException('没解析到频道，源可能已失效');
      }
      refreshed = await _adopt(
        name: source.name,
        url: source.url,
        fromFile: false,
        result: TvParseResult(
          channels: first.channels,
          epgUrl: first.epgUrl.isNotEmpty ? first.epgUrl : main.epgUrl,
        ),
        replacing: source,
      );
    }
    final rest = [...bundles]..removeAt(index);
    if (rest.isNotEmpty) {
      try {
        await _adoptBundles(
          rest,
          userName: '',
          originUrl: '',
          fromFile: false,
        );
        await setActive(refreshed.id);
      } catch (_) {
        // 附带源导入失败不挡主源刷新成功。
      }
    }
    return refreshed;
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

import 'dart:convert';
import 'dart:math';

import '../live_http.dart';
import '../live_models.dart';

/// 抖音直播站点。接口/协议事实借鉴 Focus Live 学习笔记 §3.4，代码干净重写。
///
/// 云端实测（2026-12-21）：ttwid 游客注册接口通（Set-Cookie 下发），
/// live.douyin.com 首页通（下发 UIFID_TEMP、内嵌 recommendCategoryData
/// 分区）；但 partition/detail/room/v2 与 room/web/enter 云端一律返回
/// 200 空 body（疑云出口风控 / 缺 a_bogus），字段名按笔记与公开协议
/// 形状防御式解析，真机（住宅 IP）待验。
///
/// 搜索降级（v1）：a_bogus 签名太脆，不硬写假签名。searchRooms 只做
/// ①房间号/直播链接直达 ②分区名命中走分区列表 ③热门+主要分区
/// 首页房间按标题/主播名过滤。真正的关键词搜索等 a_bogus 移植。
class DouyinSite extends LiveSite {
  DouyinSite(this.http);

  final LiveHttp http;

  static const _referer = 'https://live.douyin.com/';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  /// 首页内嵌分区解析失败时的兜底分区（id_type，2026-12-21 实测首页）。
  static const _fallbackAreas = <LiveArea>[
    LiveArea(id: '103_4', name: '游戏'),
    LiveArea(id: '102_4', name: '音乐'),
    LiveArea(id: '105_4', name: '舞蹈'),
    LiveArea(id: '1010045_1', name: '王者荣耀', parentId: '103_4'),
    LiveArea(id: '1010032_1', name: '和平精英', parentId: '103_4'),
    LiveArea(id: '1010017_1', name: '无畏契约', parentId: '103_4'),
    LiveArea(id: '1010003_1', name: 'CSGO', parentId: '103_4'),
    LiveArea(id: '1011032_1', name: '三角洲行动', parentId: '103_4'),
  ];

  DateTime? _guestAt;
  List<LiveArea>? _areasCache;

  @override
  LivePlatform get platform => LivePlatform.douyin;

  // ---------- 基础工具 ----------

  static Map<String, dynamic> _asMap(dynamic v) =>
      v is Map ? v.cast<String, dynamic>() : <String, dynamic>{};

  static List<dynamic> _asList(dynamic v) => v is List ? v : const [];

  static String _str(dynamic v) => v == null ? '' : '$v';

  static int _int(dynamic v) {
    if (v is num) return v.toInt();
    return int.tryParse(_str(v).trim()) ?? 0;
  }

  static String _pic(dynamic v) {
    var s = _str(v).trim();
    if (s.startsWith('//')) s = 'https:$s';
    if (s.startsWith('http://')) s = 'https://${s.substring(7)}';
    return s;
  }

  /// {url_list: [...]} 或直接字符串取第一条。
  static String _firstUrl(dynamic v) {
    if (v is Map) {
      final list = _asList(v['url_list']);
      if (list.isNotEmpty) return _pic(list.first);
      return _pic(v['url']);
    }
    return _pic(v);
  }

  static String _randomToken(int length) {
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
    final rand = Random.secure();
    return List.generate(length, (_) => chars[rand.nextInt(chars.length)])
        .join();
  }

  // ---------- 游客凭证 ----------

  /// ttwid 游客凭证：注册接口优先，失败回退首页 Set-Cookie；缓存 6 小时。
  /// msToken 本地生成、UIFID_TEMP 首页下发（没有就本地生成占位），
  /// 全部进 cookie 罐由 LiveStore 持久化。
  Future<void> _ensureGuest() async {
    final at = _guestAt;
    if (at != null &&
        http.cookies.containsKey('ttwid') &&
        DateTime.now().difference(at) < const Duration(hours: 6)) {
      return;
    }
    if (!http.cookies.containsKey('msToken')) {
      http.cookies['msToken'] = '${_randomToken(107)}==';
    }
    var ok = http.cookies.containsKey('ttwid');
    if (!ok) {
      try {
        final r = await http.request(
          'https://ttwid.bytedance.com/ttwid/union/register/',
          method: 'POST',
          body: jsonEncode({
            'region': 'cn',
            'aid': 6383,
            'needFid': false,
            'service': 'live.douyin.com',
            'migrate_info': {'ticket': '', 'source': 'node'},
            'cbUrlProtocol': 'https',
            'union': true,
          }),
          headers: {
            'Content-Type': 'application/json',
            'Referer': _referer,
          },
        );
        ok = r.status == 200 && http.cookies.containsKey('ttwid');
      } catch (_) {
        ok = false;
      }
    }
    if (!ok || !http.cookies.containsKey('UIFID_TEMP')) {
      try {
        // 首页 Set-Cookie 兜底下发 ttwid / UIFID_TEMP。
        await http.request(_referer, headers: {'Referer': _referer});
      } catch (_) {
        // 首页也失败就裸奔，接口层会把风控错误抛给 UI。
      }
    }
    if (!http.cookies.containsKey('UIFID_TEMP')) {
      http.cookies['UIFID_TEMP'] = _randomToken(32).toLowerCase();
    }
    _guestAt = DateTime.now();
  }

  Map<String, String> _commonParams() => {
        'aid': '6383',
        'app_name': 'douyin_web',
        'live_id': '1',
        'device_platform': 'web',
        'language': 'zh-CN',
        'enter_from': 'link_share',
        'cookie_enabled': 'true',
        'screen_width': '1536',
        'screen_height': '864',
        'browser_language': 'zh-CN',
        'browser_platform': 'Win32',
        'browser_name': 'Chrome',
        'browser_version': '131.0.0.0',
        'browser_online': 'true',
        if (http.cookies['msToken'] != null)
          'msToken': http.cookies['msToken']!,
      };

  /// 调 webcast 接口。空 body / 非 JSON / status_code 非 0 统一抛
  /// StateError，让 UI 能提示风控而不是显示空白列表。
  Future<Map<String, dynamic>> _api(
      String path, Map<String, String> extra) async {
    await _ensureGuest();
    final params = {..._commonParams(), ...extra};
    final query = params.entries
        .map((e) =>
            '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    final r = await http.request('https://live.douyin.com$path?$query',
        headers: {'Referer': _referer});
    if (r.body.trim().isEmpty) {
      throw StateError('抖音接口无响应（可能被风控，换网络或稍后再试）');
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(r.body);
    } catch (_) {
      throw StateError('抖音接口返回异常（HTTP ${r.status}，可能被风控）');
    }
    final j = _asMap(decoded);
    final code = _int(j['status_code']);
    if (code != 0) {
      final msg = _str(_asMap(j['data'])['message']);
      throw StateError(
          '抖音接口错误 $code${msg.isEmpty ? '' : '：$msg'}（可能被风控）');
    }
    return j;
  }

  // ---------- 分类 / 列表 ----------

  @override
  Future<List<LiveCategory>> categories() async {
    final areas = await _areas();
    return [LiveCategory(id: 'partition', name: '分区', areas: areas)];
  }

  /// 分区列表：解析首页内嵌 recommendCategoryData，失败用兜底表。
  Future<List<LiveArea>> _areas() async {
    final cached = _areasCache;
    if (cached != null) return cached;
    var areas = <LiveArea>[];
    try {
      await _ensureGuest();
      final html =
          await http.getText(_referer, headers: {'Referer': _referer});
      final start = html.indexOf('recommendCategoryData');
      if (start >= 0) {
        final end = html.indexOf('isShowCategoryGameMenu', start);
        final seg =
            html.substring(start, end > start ? end : html.length);
        // 内嵌 JSON 是转义过的：\"id_str\":\"105\",\"type\":4,\"title\":\"舞蹈\"
        final re = RegExp(
            r'id_str\\?":\\?"(\d+)\\?",\\?"type\\?":(\d+),\\?"title\\?":\\?"([^"\\]+)');
        final seen = <String>{};
        for (final m in re.allMatches(seg)) {
          final id = '${m.group(1)}_${m.group(2)}';
          final name = m.group(3) ?? '';
          if (name.isEmpty || !seen.add(id)) continue;
          areas.add(LiveArea(id: id, name: name));
        }
      }
    } catch (_) {
      areas = [];
    }
    if (areas.isEmpty) areas = List.of(_fallbackAreas);
    _areasCache = areas;
    return areas;
  }

  LiveRoom _roomFromItem(Map<String, dynamic> item) {
    final room = _asMap(item['room']).isNotEmpty
        ? _asMap(item['room'])
        : item;
    final owner = _asMap(room['owner']);
    final stats = _asMap(room['stats']);
    var webRid = _str(item['web_rid']);
    if (webRid.isEmpty) webRid = _str(room['web_rid']);
    if (webRid.isEmpty) webRid = _str(owner['web_rid']);
    if (webRid.isEmpty) webRid = _str(room['id_str']);
    final watching = _str(stats['user_count_str']).isNotEmpty
        ? _str(stats['user_count_str'])
        : _str(stats['total_user_str']);
    return LiveRoom(
      platform: platform,
      roomId: webRid,
      title: _str(room['title']).isNotEmpty
          ? _str(room['title'])
          : _str(owner['nickname']),
      cover: _firstUrl(room['cover']),
      avatar: _firstUrl(owner['avatar_thumb']),
      nick: _str(owner['nickname']),
      watching: watching,
      online: _int(stats['user_count']),
      // status: 2 直播中；列表里缺省按直播中处理。
      isLive: room['status'] == null || _int(room['status']) == 2,
      categoryName: _str(_asMap(room['partition'])['title']).isNotEmpty
          ? _str(_asMap(room['partition'])['title'])
          : _str(room['category_name']),
      data: {'roomIdStr': _str(room['id_str'])},
    );
  }

  Future<List<LiveRoom>> _partitionRooms(
      String partition, String type, int page) async {
    final j = await _api('/webcast/web/partition/detail/room/v2/', {
      'partition': partition,
      'partition_type': type,
      'req_from': '2',
      'offset': '${(page - 1) * 15}',
      'count': '15',
    });
    final data = _asMap(j['data']);
    var items = _asList(data['data']);
    if (items.isEmpty) items = _asList(data['rooms']);
    if (items.isEmpty) items = _asList(data['list']);
    final rooms = <LiveRoom>[];
    final seen = <String>{};
    for (final e in items) {
      final room = _roomFromItem(_asMap(e));
      if (room.roomId.isEmpty || !seen.add(room.roomId)) continue;
      rooms.add(room);
    }
    return rooms;
  }

  @override
  Future<List<LiveRoom>> recommendRooms(int page) async {
    try {
      final rooms = await _partitionRooms('0', '0', page);
      if (rooms.isNotEmpty) return rooms;
    } catch (_) {
      // 热门分区不通就退游戏分区，至少有房可看；都失败再抛。
    }
    return _partitionRooms('103', '4', page);
  }

  @override
  Future<List<LiveRoom>> categoryRooms(LiveArea area, int page) {
    final parts = area.id.split('_');
    final partition = parts.isNotEmpty ? parts[0] : area.id;
    final type = parts.length > 1 ? parts[1] : '4';
    return _partitionRooms(partition, type, page);
  }

  // ---------- 搜索（降级，见类注释） ----------

  @override
  Future<List<LiveRoom>> searchRooms(String keyword, int page) async {
    final kw = keyword.trim();
    if (kw.isEmpty || page > 1) return const [];

    // ① 房间号 / 直播链接直达。
    final linkMatch =
        RegExp(r'live\.douyin\.com/([A-Za-z0-9_.-]+)').firstMatch(kw);
    final rid = linkMatch?.group(1) ??
        (RegExp(r'^\d{5,}$').hasMatch(kw) ? kw : null);
    if (rid != null) {
      final detail = await roomDetail(rid);
      return [detail.room];
    }

    // ② 分区名命中走分区列表。
    final areas = await _areas();
    for (final area in areas) {
      if (area.name == kw || area.name.contains(kw)) {
        return categoryRooms(area, 1);
      }
    }

    // ③ 热门 + 主要分区首页过滤标题/主播名（无 a_bogus 时的兜底）。
    final found = <LiveRoom>[];
    final seen = <String>{};
    Future<void> collect(Future<List<LiveRoom>> future) async {
      try {
        for (final room in await future) {
          if (!seen.add(room.roomId)) continue;
          if (room.title.contains(kw) || room.nick.contains(kw)) {
            found.add(room);
          }
        }
      } catch (_) {
        // 单个分区风控不阻断其他分区。
      }
    }

    await collect(recommendRooms(1));
    for (final area in _fallbackAreas.take(3)) {
      await collect(categoryRooms(area, 1));
    }
    return found;
  }

  // ---------- 详情 / 取流 ----------

  @override
  Future<LiveRoomDetail> roomDetail(String roomId,
      {bool light = false}) async {
    final rid = roomId.trim();
    final j = await _api('/webcast/room/web/enter/', {
      'web_rid': rid,
      'room_id_str': '',
      'enter_source': '',
      'is_need_double_stream': 'false',
    });
    final data = _asMap(j['data']);
    var items = _asList(data['data']);
    Map<String, dynamic> room;
    if (items.isNotEmpty) {
      final first = _asMap(items.first);
      room = _asMap(first['room']).isNotEmpty ? _asMap(first['room']) : first;
    } else if (_asMap(data['room']).isNotEmpty) {
      room = _asMap(data['room']);
    } else {
      throw StateError('抖音房间 $rid 不存在或未开播');
    }
    final owner = _asMap(room['owner']);
    final stats = _asMap(room['stats']);
    final watching = _str(stats['user_count_str']).isNotEmpty
        ? _str(stats['user_count_str'])
        : _str(stats['total_user_str']);
    final streamUrl = _asMap(room['stream_url']);
    final isLive = _int(room['status']) == 2 || streamUrl.isNotEmpty;
    return LiveRoomDetail(
      room: LiveRoom(
        platform: platform,
        roomId: rid,
        title: _str(room['title']).isNotEmpty
            ? _str(room['title'])
            : _str(owner['nickname']),
        cover: _firstUrl(room['cover']),
        avatar: _firstUrl(owner['avatar_thumb']),
        nick: _str(owner['nickname']),
        watching: watching,
        online: _int(stats['user_count']),
        isLive: isLive,
        categoryName: _str(_asMap(room['partition'])['title']),
        data: {'roomIdStr': _str(room['id_str'])},
      ),
      intro: _str(owner['signature']),
      data: {
        'streamUrl': streamUrl,
        'roomIdStr': _str(room['id_str']),
      },
    );
  }

  /// stream_data 多线路 JSON：data.{origin,uhd,hd,sd,ld}.main.{flv,hls}
  Map<String, dynamic> _streamData(Map<String, dynamic> streamUrl) {
    final sdk = _asMap(streamUrl['live_core_sdk_data']);
    final pull = _asMap(sdk['pull_data']);
    final raw = pull['stream_data'];
    if (raw is Map) return _asMap(_asMap(raw)['data']);
    if (raw is String && raw.isNotEmpty) {
      try {
        return _asMap(_asMap(jsonDecode(raw))['data']);
      } catch (_) {
        return {};
      }
    }
    return {};
  }

  static const _tierNames = <String, String>{
    'origin': '原画',
    'uhd': '蓝光',
    'hd': '超清',
    'sd': '高清',
    'ld': '流畅',
  };
  static const _tierFlvKey = <String, String>{
    'origin': 'FULL_HD1',
    'uhd': 'FULL_HD1',
    'hd': 'HD1',
    'sd': 'SD1',
    'ld': 'SD2',
  };
  static const _flvKeyNames = <String, String>{
    'FULL_HD1': '蓝光',
    'HD1': '超清',
    'SD1': '高清',
    'SD2': '流畅',
  };

  Future<Map<String, dynamic>> _streamUrlOf(LiveRoomDetail detail) async {
    var streamUrl = _asMap(detail.data['streamUrl']);
    if (streamUrl.isEmpty) {
      final fresh = await roomDetail(detail.room.roomId);
      streamUrl = _asMap(fresh.data['streamUrl']);
    }
    return streamUrl;
  }

  @override
  Future<List<LiveQuality>> playQualities(LiveRoomDetail detail) async {
    final streamUrl = await _streamUrlOf(detail);
    final tiers = _streamData(streamUrl);
    final out = <LiveQuality>[];
    if (tiers.isNotEmpty) {
      for (final tier in _tierNames.keys) {
        if (!tiers.containsKey(tier)) continue;
        out.add(LiveQuality(
          name: _tierNames[tier]!,
          data: {'tier': tier, 'flvKey': _tierFlvKey[tier]},
        ));
      }
    }
    if (out.isEmpty) {
      final flv = _asMap(streamUrl['flv_pull_url']);
      for (final key in _flvKeyNames.keys) {
        if (_str(flv[key]).isEmpty) continue;
        out.add(LiveQuality(
            name: _flvKeyNames[key]!, data: {'tier': '', 'flvKey': key}));
      }
    }
    if (out.isEmpty) {
      out.add(const LiveQuality(
          name: '原画', data: {'tier': 'origin', 'flvKey': 'FULL_HD1'}));
    }
    return out;
  }

  /// 递归收集节点下的 flv/m3u8 链接（stream_data 各 CDN 变体形状不一）。
  static void _collectUrls(dynamic v, List<String> flv, List<String> hls) {
    if (v is String) {
      if (v.contains('.flv')) {
        flv.add(v);
      } else if (v.contains('.m3u8')) {
        hls.add(v);
      }
    } else if (v is Map) {
      for (final e in v.values) {
        _collectUrls(e, flv, hls);
      }
    } else if (v is List) {
      for (final e in v) {
        _collectUrls(e, flv, hls);
      }
    }
  }

  @override
  Future<List<LiveStreamUrl>> playUrls(
      LiveRoomDetail detail, LiveQuality quality) async {
    final streamUrl = await _streamUrlOf(detail);
    final tier = _str(quality.data['tier']);
    final flvKey = _str(quality.data['flvKey']);
    final flv = <String>[];
    final hls = <String>[];

    final tiers = _streamData(streamUrl);
    if (tier.isNotEmpty && tiers.containsKey(tier)) {
      _collectUrls(tiers[tier], flv, hls);
    }
    final flvPull = _asMap(streamUrl['flv_pull_url']);
    final hlsPull = _asMap(streamUrl['hls_pull_url']);
    if (_str(flvPull[flvKey]).isNotEmpty) flv.add(_str(flvPull[flvKey]));
    if (_str(hlsPull[flvKey]).isNotEmpty) hls.add(_str(hlsPull[flvKey]));
    // 指定档全空时退任意档，别让播放器无路可走。
    if (flv.isEmpty && hls.isEmpty) {
      _collectUrls(tiers, flv, hls);
      for (final v in flvPull.values) {
        if (_str(v).isNotEmpty) flv.add(_str(v));
      }
      for (final v in hlsPull.values) {
        if (_str(v).isNotEmpty) hls.add(_str(v));
      }
    }

    final headers = <String, String>{
      'Referer': 'https://live.douyin.com/${detail.room.roomId}',
      'User-Agent': _ua,
    };
    final out = <LiveStreamUrl>[];
    final seen = <String>{};
    for (final url in [...flv, ...hls]) {
      final u = _pic(url);
      if (u.isEmpty || !seen.add(u)) continue;
      out.add(LiveStreamUrl(u, headers: headers));
    }
    return out;
  }
}

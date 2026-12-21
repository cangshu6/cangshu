import 'dart:convert';
import 'dart:math';

import '../live_http.dart';
import '../live_models.dart';

/// 抖音直播站点。接口/协议事实借鉴 Focus Live 学习笔记 §3.4，代码干净重写。
///
/// 云端实测（2026-12-21，修复轮）：
/// - 分区列表接口**必须带 a_bogus 签名**：无签名一律 200 空 body
///   （真机「Bad state: 抖音接口无响应」即此因，与住宅 IP 无关）；
///   带签名 + ttwid 游客凭证返回完整列表。详情 enter 接口无签名
///   也通，但与 Focus Live 一致统一签名。
/// - 推荐分区是 partition=720 / partition_type=1；0/0 返回空列表。
/// - 分区列表里 room.status 恒为 0（直播中也是 0），不能用它判
///   开播——列表房间一律直播中（Focus Live 同样写死）；详情
///   enter 的 room.status=2 才是直播中。旧版按 status==2 判列表，
///   故推荐列表全被误判「未开播」。
/// - UA / query browser_name / a_bogus 签名三处指纹必须一致，
///   统一 Edge 125（旧版 Chrome 131 + browser_name=Chrome）。
/// - 游客 cookie 只需 ttwid；旧版自造的 msToken/UIFID_TEMP 占位
///   值在游客模式下清掉，避免污染指纹。
///
/// 搜索降级（v1）：searchRooms 只做房间号/链接直达、分区名命中、
/// 热门+主要分区过滤。真正的关键词搜索等 a_bogus 搜索接口移植
/// （签名器已在本文件内，见 [_ABogus]）。
class DouyinSite extends LiveSite {
  DouyinSite(this.http);

  final LiveHttp http;

  static const _referer = 'https://live.douyin.com';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36 Edg/125.0.0.0';

  /// 首页内嵌分区解析失败时的兜底分区（id_type，2026-12-21 实测首页）。
  static const _fallbackAreas = <LiveArea>[
    LiveArea(id: '103_4', name: '游戏'),
    LiveArea(id: '102_4', name: '音乐'),
    LiveArea(id: '105_4', name: '舞蹈'),
    LiveArea(id: '101_4', name: '聊天'),
    LiveArea(id: '1010045_1', name: '王者荣耀', parentId: '103_4'),
    LiveArea(id: '1010032_1', name: '和平精英', parentId: '103_4'),
    LiveArea(id: '1010017_1', name: '无畏契约', parentId: '103_4'),
    LiveArea(id: '1010003_1', name: 'CSGO', parentId: '103_4'),
    LiveArea(id: '1011032_1', name: '三角洲行动', parentId: '103_4'),
  ];

  /// 本轮进程内游客 ttwid 的获取时间；null 表示还没在本进程刷新过
  /// （持久化罐里的旧 ttwid 年龄未知，首次请求前强制换新）。
  DateTime? _guestAt;
  DateTime? _guestFailedAt;
  Future<void>? _guestPending;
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

  Map<String, String> get _headers => {
        'Referer': _referer,
        'User-Agent': _ua,
      };

  bool get _loggedIn => const ['sessionid', 'sessionid_ss', 'sid_tt']
      .any((k) => (http.cookies[k] ?? '').trim().isNotEmpty);

  // ---------- 游客凭证 ----------

  /// 游客 ttwid：注册接口优先，失败回退首页 Set-Cookie。
  /// 缓存 6 小时；换新失败时保留旧凭证、1 分钟内不重试，
  /// 避免每个请求都撞注册接口。登录态不碰 cookie 罐。
  Future<void> _ensureGuest({bool force = false}) {
    if (_loggedIn) return Future.value();
    // 清掉旧版自造的占位凭证（游客模式下真实值用不上）。
    http.cookies.remove('msToken');
    http.cookies.remove('UIFID_TEMP');
    final now = DateTime.now();
    if (!force && http.cookies.containsKey('ttwid')) {
      final at = _guestAt;
      if (at != null && now.difference(at) < const Duration(hours: 6)) {
        return Future.value();
      }
      final failed = _guestFailedAt;
      if (failed != null &&
          now.difference(failed) < const Duration(minutes: 1)) {
        return Future.value();
      }
    }
    return _guestPending ??= _fetchGuest().whenComplete(() {
      _guestPending = null;
    });
  }

  Future<void> _fetchGuest() async {
    final hadOld = http.cookies.containsKey('ttwid');
    final old = http.cookies['ttwid'];
    // 先摘掉旧值，注册接口的 Set-Cookie 才能被确认为新凭证；
    // 失败再放回旧值顶着用。
    http.cookies.remove('ttwid');
    var ok = false;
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
          'User-Agent': _ua,
        },
      );
      ok = r.status == 200 && http.cookies.containsKey('ttwid');
    } catch (_) {
      ok = false;
    }
    if (!ok) {
      try {
        // 首页 Set-Cookie 兜底下发 ttwid。
        await http.request('https://live.douyin.com/?from_nav=1',
            headers: _headers);
        ok = http.cookies.containsKey('ttwid');
      } catch (_) {
        ok = false;
      }
      // 首页可能顺带下发 msToken/UIFID_TEMP，游客模式不留。
      http.cookies.remove('msToken');
      http.cookies.remove('UIFID_TEMP');
    }
    if (ok) {
      _guestAt = DateTime.now();
      _guestFailedAt = null;
    } else {
      if (hadOld && old != null) http.cookies['ttwid'] = old;
      _guestFailedAt = DateTime.now();
    }
  }

  /// 游客凭证疑似失效（接口空响应/报错）时作废，下一次请求换新。
  void _invalidateGuest() {
    if (_loggedIn) return;
    http.cookies.remove('ttwid');
    _guestAt = null;
    _guestFailedAt = null;
  }

  // ---------- 接口调用 ----------

  /// 与官方网页/Focus Live 一致的公共 query 指纹。
  Map<String, String> _commonParams() => {
        'aid': '6383',
        'app_name': 'douyin_web',
        'live_id': '1',
        'device_platform': 'web',
        'language': 'zh-CN',
        'cookie_enabled': 'true',
        'screen_width': '1980',
        'screen_height': '1080',
        'browser_language': 'zh-CN',
        'browser_platform': 'Win32',
        'browser_name': 'Edge',
        'browser_version': '125.0.0.0',
        'browser_online': 'true',
      };

  /// 调 webcast 接口：query 经 a_bogus 签名后发出。
  /// 空 body / 非 JSON / status_code 非 0 时，游客模式先换新
  /// ttwid 重试一次，再失败才抛 StateError 给 UI 提示风控。
  Future<Map<String, dynamic>> _api(
      String path, Map<String, String> extra) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      await _ensureGuest(force: attempt > 0);
      final params = {..._commonParams(), ...extra};
      final query = params.entries
          .map((e) =>
              '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
          .join('&');
      final signed = _ABogus(_ua).sign(query);
      final r = await http.request('https://live.douyin.com$path?$signed',
          headers: _headers);
      Map<String, dynamic>? j;
      if (r.body.trim().isNotEmpty) {
        try {
          j = _asMap(jsonDecode(r.body));
        } catch (_) {
          j = null;
        }
      }
      if (j != null && _int(j['status_code']) == 0) return j;
      if (attempt == 0 && !_loggedIn) {
        _invalidateGuest();
        continue;
      }
      if (j == null) {
        throw StateError('抖音接口无响应（HTTP ${r.status}，可能被风控，'
            '换网络或稍后再试）');
      }
      final code = _int(j['status_code']);
      final msg = _str(_asMap(j['data'])['message']);
      throw StateError(
          '抖音接口错误 $code${msg.isEmpty ? '' : '：$msg'}（可能被风控）');
    }
    throw StateError('抖音接口无响应（可能被风控，换网络或稍后再试）');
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
      final html = await http.getText('https://live.douyin.com/?from_nav=1',
          headers: _headers);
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
    final room =
        _asMap(item['room']).isNotEmpty ? _asMap(item['room']) : item;
    final owner = _asMap(room['owner']);
    final stats = _asMap(room['stats']);
    final viewStats = _asMap(room['room_view_stats']);
    final follow = _asMap(owner['follow_info']);
    var webRid = _str(item['web_rid']);
    if (webRid.isEmpty) webRid = _str(room['web_rid']);
    if (webRid.isEmpty) webRid = _str(owner['web_rid']);
    if (webRid.isEmpty) webRid = _str(room['id_str']);
    final online = _int(room['user_count']) > 0
        ? _int(room['user_count'])
        : _int(viewStats['display_value']);
    var watching = _str(stats['user_count_str']);
    if (watching.isEmpty) watching = _str(viewStats['display_short']);
    if (watching.isEmpty) watching = _str(stats['total_user_str']);
    final followers = _int(follow['follower_count']);
    final createTime = _int(room['create_time']);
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
      online: online,
      // 分区列表 room.status 恒为 0（2026-12-21 实测），列表里
      // 出现的房间即直播中；开播判定只认详情 enter 的 status=2。
      isLive: true,
      categoryName: _str(item['tag_name']).isNotEmpty
          ? _str(item['tag_name'])
          : _str(_asMap(room['partition'])['title']),
      followers: followers > 0 ? followers : null,
      followersText: _str(follow['follower_count_str']),
      heat: online > 0 ? online : null,
      heatText: watching,
      startTime: createTime > 0
          ? DateTime.fromMillisecondsSinceEpoch(createTime * 1000)
          : null,
      data: {'roomIdStr': _str(room['id_str'])},
    );
  }

  Future<List<LiveRoom>> _partitionRooms(
      String partition, String type, int page, int count) async {
    final j = await _api('/webcast/web/partition/detail/room/v2/', {
      'enter_from': 'link_share',
      'count': '$count',
      'offset': '${(page - 1) * count}',
      'partition': partition,
      'partition_type': type,
      'req_from': '2',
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
    // 热门推荐分区 720/1（Focus Live 同款；0/0 实测返回空列表）。
    final rooms = await _partitionRooms('720', '1', page, 20);
    if (rooms.isNotEmpty || page > 1) return rooms;
    return _partitionRooms('103', '4', page, 15);
  }

  @override
  Future<List<LiveRoom>> categoryRooms(LiveArea area, int page) {
    final parts = area.id.split('_');
    final partition = parts.isNotEmpty ? parts[0] : area.id;
    final type = parts.length > 1 ? parts[1] : '4';
    return _partitionRooms(partition, type, page, 15);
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

    // ③ 热门 + 主要分区首页过滤标题/主播名（无搜索接口时的兜底）。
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
      'enter_from': 'web_live',
      'web_rid': rid,
      'room_id_str': '',
      'enter_source': '',
      'Room-Enter-User-Login-Ab': '0',
      'is_need_double_stream': 'false',
      // 官方网页 enter 带 msToken；游客无真实值时空串占位。
      'msToken': http.cookies['msToken'] ?? '',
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
    final viewStats = _asMap(room['room_view_stats']);
    final follow = _asMap(owner['follow_info']);
    final online = _int(viewStats['display_value']) > 0
        ? _int(viewStats['display_value'])
        : _int(room['user_count']);
    var watching = _str(stats['user_count_str']);
    if (watching.isEmpty) watching = _str(viewStats['display_short']);
    if (watching.isEmpty) watching = _str(stats['total_user_str']);
    final streamUrl = _asMap(room['stream_url']);
    // 详情 status=2 为直播中（4 已结束）；字段缺失时才看取流数据。
    final isLive = room['status'] != null
        ? _int(room['status']) == 2
        : streamUrl.isNotEmpty;
    final followers = _int(follow['follower_count']);
    final createTime = _int(room['create_time']);
    final categoryName = _str(_asMap(room['partition'])['title']).isNotEmpty
        ? _str(_asMap(room['partition'])['title'])
        : _str(room['category_name']);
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
        online: online,
        isLive: isLive,
        categoryName: categoryName,
        // enter 接口的 follow_info 常被剥离到只剩 follow_status，
        // 拿不到就留空（列表页有完整 follower_count）。
        followers: followers > 0 ? followers : null,
        followersText: _str(follow['follower_count_str']),
        heat: online > 0 ? online : null,
        heatText: watching,
        startTime: createTime > 0
            ? DateTime.fromMillisecondsSinceEpoch(createTime * 1000)
            : null,
        data: {'roomIdStr': _str(room['id_str'])},
      ),
      intro: _str(owner['signature']),
      tags: [if (categoryName.isNotEmpty) categoryName],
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

/// 抖音 a_bogus 签名（bdms 网页签名协议的事实复刻，自有实现）。
///
/// 算法要点：query 与空 body 各做两轮 SM3（首轮拼盐 "cus"），
/// UA 经 RC4(key=[0,1,14]) 后用自定义字母表 base64 再 SM3；
/// 取各摘要的若干字节与时间戳、aid、浏览器指纹串组装成字节序，
/// 经 S 盒置换流加密后用另一套字母表 base64，拼为 a_bogus 参数。
/// 2026-12-21 云端实测：无签名分区接口 200 空 body，
/// 带此签名返回完整数据。
class _ABogus {
  _ABogus(this.userAgent);

  final String userAgent;

  static const _aid = 6383;
  static const _alphabet =
      'Dkdpgh2ZmsQB80/MfvV36XI1R45-WUAlEixNLwoqYTOPuzKFjJnry79HbGcaStCe';
  static const _alphabet2 =
      'ckdp1h4ZKsUB80/Mfvw36XIgR25+WQAlEi7NLboqYTOPuzmFjJnryx9HVGDaStCe';
  static const _sortIndex = [
    18, 20, 52, 26, 30, 34, 58, 38, 40, 53, 42, 21, 27, 54, 55, 31, //
    35, 57, 39, 41, 43, 22, 28, 32, 60, 36, 23, 29, 33, 37, 44, 45, //
    59, 46, 47, 48, 49, 50, 24, 25, 65, 66, 70, 71,
  ];
  static const _sortIndex2 = [
    18, 20, 26, 30, 34, 38, 40, 42, 21, 27, 31, 35, 39, 41, 43, 22, //
    28, 32, 36, 23, 29, 33, 37, 44, 45, 46, 47, 48, 49, 50, 24, 25, //
    52, 53, 54, 55, 57, 58, 59, 60, 65, 66, 70, 71,
  ];

  /// 对已拼好的 query 串追加 a_bogus，返回完整 query。
  String sign(String query) {
    final fp = _fingerprint();
    final start = DateTime.now().millisecondsSinceEpoch;
    final a1 = _paramsToArray(_paramsToArray(query));
    final a2 = _paramsToArray(_paramsToArray(''));
    final a3 = _paramsToArray(
      _base64Custom(_rc4(const [0, 1, 14], utf8.encode(userAgent)),
          _alphabet2),
      salt: false,
    );
    final end = DateTime.now().millisecondsSinceEpoch;

    final d = <int, int>{8: 3, 18: 44, 66: 0, 69: 0, 70: 0, 71: 0};
    void putTime(int base, int t) {
      d[base] = (t >> 24) & 255;
      d[base + 1] = (t >> 16) & 255;
      d[base + 2] = (t >> 8) & 255;
      d[base + 3] = t & 255;
    }

    putTime(20, start);
    d[24] = 0; // JS 32 位移位语义：高字节恒 0
    d[25] = 0;
    // options = [0, 1, 14]
    d[26] = 0;
    d[27] = 0;
    d[28] = 0;
    d[29] = 0;
    d[30] = 0;
    d[31] = 1;
    d[32] = 0;
    d[33] = 0;
    d[34] = 0;
    d[35] = 0;
    d[36] = 0;
    d[37] = 14;
    d[38] = a1[21];
    d[39] = a1[22];
    d[40] = a2[21];
    d[41] = a2[22];
    d[42] = a3[23];
    d[43] = a3[24];
    putTime(44, end);
    d[48] = d[8]!;
    d[49] = 0;
    d[50] = 0;
    // pageId = 0
    d[51] = 0;
    d[52] = 0;
    d[53] = 0;
    d[54] = 0;
    d[55] = 0;
    d[56] = _aid;
    d[57] = _aid & 255;
    d[58] = (_aid >> 8) & 255;
    d[59] = (_aid >> 16) & 255;
    d[60] = (_aid >> 24) & 255;
    d[64] = fp.length;
    d[65] = fp.length;

    final values = [for (final i in _sortIndex) d[i] ?? 0];
    var xor = 0;
    for (var i = 0; i < _sortIndex2.length; i++) {
      final v = d[_sortIndex2[i]] ?? 0;
      xor = i == 0 ? v : xor ^ v;
    }
    values.addAll(fp.codeUnits);
    values.add(xor);

    final raw = [..._randomPrefix(), ..._transform(values)];
    return '$query&a_bogus=${_encode(raw, _alphabet)}';
  }

  /// 首轮 SM3 前拼盐 "cus"（字符串入参时）；字节入参直接哈希。
  static List<int> _paramsToArray(Object param, {bool salt = true}) {
    if (param is String) {
      return _Sm3.hash(utf8.encode(salt ? '${param}cus' : param));
    }
    return _Sm3.hash(param as List<int>);
  }

  static List<int> _rc4(List<int> key, List<int> data) {
    final s = List<int>.generate(256, (i) => i);
    var j = 0;
    for (var i = 0; i < 256; i++) {
      j = (j + s[i] + key[i % key.length]) % 256;
      final t = s[i];
      s[i] = s[j];
      s[j] = t;
    }
    var i = 0;
    j = 0;
    final out = <int>[];
    for (final c in data) {
      i = (i + 1) % 256;
      j = (j + s[i]) % 256;
      final t = s[i];
      s[i] = s[j];
      s[j] = t;
      out.add(c ^ s[(s[i] + s[j]) % 256]);
    }
    return out;
  }

  /// 自定义字母表 base64（UA 摘要前用，带 '=' 填充）。
  static String _base64Custom(List<int> data, String alphabet) {
    final bits = StringBuffer();
    for (final c in data) {
      bits.write(c.toRadixString(2).padLeft(8, '0'));
    }
    var s = bits.toString();
    final pad = (6 - s.length % 6) % 6;
    s += '0' * pad;
    final out = StringBuffer();
    for (var i = 0; i < s.length; i += 6) {
      out.write(alphabet[int.parse(s.substring(i, i + 6), radix: 2)]);
    }
    out.write('=' * (pad ~/ 2));
    return out.toString();
  }

  /// 标准 base64 分组方式、自定义字母表（最终 a_bogus 编码）。
  static String _encode(List<int> data, String alphabet) {
    final out = StringBuffer();
    for (var i = 0; i < data.length; i += 3) {
      final rest = data.length - i;
      var n = data[i] << 16;
      if (rest > 1) n |= data[i + 1] << 8;
      if (rest > 2) n |= data[i + 2];
      out.write(alphabet[(n & 0xFC0000) >> 18]);
      out.write(alphabet[(n & 0x03F000) >> 12]);
      if (rest > 1) out.write(alphabet[(n & 0x0FC0) >> 6]);
      if (rest > 2) out.write(alphabet[n & 0x3F]);
    }
    while (out.length % 4 != 0) {
      out.write('=');
    }
    return out.toString();
  }

  /// S 盒置换流加密（bdms 固定 256 字节置换表）。
  static List<int> _transform(List<int> values) {
    final box = List<int>.of(_sBox);
    final out = <int>[];
    var indexB = box[1];
    var initial = 0;
    var valueE = 0;
    for (var index = 0; index < values.length; index++) {
      int sum;
      if (index == 0) {
        initial = box[indexB];
        sum = indexB + initial;
        box[1] = initial;
        box[indexB] = indexB;
      } else {
        sum = initial + valueE;
      }
      sum %= box.length;
      out.add(values[index] ^ box[sum]);
      valueE = box[(index + 2) % box.length];
      sum = (indexB + valueE) % box.length;
      initial = box[sum];
      box[sum] = box[(index + 2) % box.length];
      box[(index + 2) % box.length] = initial;
      indexB = sum;
    }
    return out;
  }

  /// 签名前缀 12 字节随机数（带固定位掩码）。
  static List<int> _randomPrefix() {
    final rand = Random();
    final out = <int>[];
    for (var i = 0; i < 3; i++) {
      final rd = rand.nextInt(10000);
      out.add(((rd & 255) & 170) | 1);
      out.add(((rd & 255) & 85) | 2);
      out.add(((rd >> 8) & 170) | 5);
      out.add(((rd >> 8) & 85) | 40);
    }
    return out;
  }

  /// 浏览器指纹串：窗口/屏幕尺寸随机组合 + Win32 平台。
  static String _fingerprint() {
    final rand = Random();
    int between(int lo, int hi) => lo + rand.nextInt(hi - lo + 1);
    final innerW = between(1024, 1920);
    final innerH = between(768, 1080);
    final outerW = innerW + between(24, 32);
    final outerH = innerH + between(75, 90);
    final screenY = rand.nextBool() ? 30 : 0;
    final sizeW = between(1024, 1920);
    final sizeH = between(768, 1080);
    final availW = between(1280, 1920);
    final availH = between(800, 1080);
    return '$innerW|$innerH|$outerW|$outerH|0|$screenY|0|0|'
        '$sizeW|$sizeH|$availW|$availH|$innerW|$innerH|24|24|Win32';
  }

  static const _sBox = <int>[
    121,243,55,234,103,36,47,228,30,231,106,6,115,95,78,101,
    250,207,198,50,139,227,220,105,97,143,34,28,194,215,18,100,
    159,160,43,8,169,217,180,120,247,45,90,11,27,197,46,3,
    84,72,5,68,62,56,221,75,144,79,73,161,178,81,64,187,
    134,117,186,118,16,241,130,71,89,147,122,129,65,40,88,150,
    110,219,199,255,181,254,48,4,195,248,208,32,116,167,69,201,
    17,124,125,104,96,83,80,127,236,108,154,126,204,15,20,135,
    112,158,13,1,188,164,210,237,222,98,212,77,253,42,170,202,
    26,22,29,182,251,10,173,152,58,138,54,141,185,33,157,31,
    252,132,233,235,102,196,191,223,240,148,39,123,92,82,128,109,
    57,24,38,113,209,245,2,119,153,229,189,214,230,174,232,63,
    52,205,86,140,66,175,111,171,246,133,238,193,99,60,74,91,
    225,51,76,37,145,211,166,151,213,206,0,200,244,176,218,44,
    184,172,49,216,93,168,53,21,183,41,67,85,224,155,226,242,
    87,177,146,70,190,12,162,19,137,114,25,165,163,192,23,59,
    9,94,179,107,35,7,142,131,239,203,149,136,61,249,14,156,
  ];
}

/// SM3 哈希（GB/T 32905 标准实现，a_bogus 签名用；无第三方依赖）。
class _Sm3 {
  static const _iv = [
    0x7380166F, 0x4914B2B9, 0x172442D7, 0xDA8A0600, //
    0xA96F30BC, 0x163138AA, 0xE38DEE4D, 0xB0FB0E4E,
  ];

  static int _rotl(int x, int n) =>
      ((x << n) | (x >>> (32 - n))) & 0xFFFFFFFF;

  static int _p0(int x) => x ^ _rotl(x, 9) ^ _rotl(x, 17);
  static int _p1(int x) => x ^ _rotl(x, 15) ^ _rotl(x, 23);

  static List<int> hash(List<int> input) {
    final bitLen = input.length * 8;
    final data = List<int>.of(input)..add(0x80);
    while (data.length % 64 != 56) {
      data.add(0);
    }
    for (var i = 7; i >= 0; i--) {
      data.add((bitLen >> (i * 8)) & 0xFF);
    }
    final v = List<int>.of(_iv);
    final w = List<int>.filled(68, 0);
    final wp = List<int>.filled(64, 0);
    for (var block = 0; block < data.length; block += 64) {
      for (var i = 0; i < 16; i++) {
        final o = block + i * 4;
        w[i] = (data[o] << 24) |
            (data[o + 1] << 16) |
            (data[o + 2] << 8) |
            data[o + 3];
      }
      for (var i = 16; i < 68; i++) {
        w[i] = (_p1(w[i - 16] ^ w[i - 9] ^ _rotl(w[i - 3], 15)) ^
                _rotl(w[i - 13], 7) ^
                w[i - 6]) &
            0xFFFFFFFF;
      }
      for (var i = 0; i < 64; i++) {
        wp[i] = w[i] ^ w[i + 4];
      }
      var a = v[0], b = v[1], c = v[2], d = v[3];
      var e = v[4], f = v[5], g = v[6], h = v[7];
      for (var i = 0; i < 64; i++) {
        final t = i < 16 ? 0x79CC4519 : 0x7A879D8A;
        final ss1 = _rotl((_rotl(a, 12) + e + _rotl(t, i % 32)) & 0xFFFFFFFF, 7);
        final ss2 = ss1 ^ _rotl(a, 12);
        final ff = i < 16
            ? (a ^ b ^ c)
            : ((a & b) | (a & c) | (b & c));
        final gg = i < 16 ? (e ^ f ^ g) : ((e & f) | (~e & g));
        final tt1 = (ff + d + ss2 + wp[i]) & 0xFFFFFFFF;
        final tt2 = (gg + h + ss1 + w[i]) & 0xFFFFFFFF;
        d = c;
        c = _rotl(b, 9);
        b = a;
        a = tt1;
        h = g;
        g = _rotl(f, 19);
        f = e;
        e = _p0(tt2);
      }
      v[0] ^= a;
      v[1] ^= b;
      v[2] ^= c;
      v[3] ^= d;
      v[4] ^= e;
      v[5] ^= f;
      v[6] ^= g;
      v[7] ^= h;
    }
    final out = <int>[];
    for (final x in v) {
      out.add((x >> 24) & 0xFF);
      out.add((x >> 16) & 0xFF);
      out.add((x >> 8) & 0xFF);
      out.add(x & 0xFF);
    }
    return out;
  }
}

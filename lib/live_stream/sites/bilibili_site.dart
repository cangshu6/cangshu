import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

import '../live_http.dart';
import '../live_models.dart';

/// B站直播站点。接口/协议事实借鉴 Focus Live 学习笔记 §3.1，代码干净重写。
///
/// 云端实测（2026-12-21）：分类/推荐/搜索/room_init/nav/取流免签名均通；
/// getInfoByRoom 免签名 -352、WBI 签名后通；second/getList 签名后云端仍 -352
/// （疑云出口风控，真机待验），失败时回退 room/v3/area/getRoomList 试一次。
/// 游客取流 qn 被压到 250（accept_qn 仍含更高档，登录 cookie 后才真正下发）。
class BilibiliSite extends LiveSite {
  BilibiliSite(this.http);

  final LiveHttp http;

  static const _referer = 'https://live.bilibili.com/';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const _headers = {'Referer': _referer};

  /// 标准清晰度档位（qn -> 名称），按接口返回的 accept_qn 过滤。
  static const _tiers = <(int, String)>[
    (10000, '原画'),
    (400, '蓝光'),
    (250, '超清'),
    (150, '高清'),
    (80, '流畅'),
  ];

  bool _buvidTried = false;
  String? _mixinKey;
  DateTime? _mixinAt;

  @override
  LivePlatform get platform => LivePlatform.bilibili;

  // ---------- 基础工具 ----------

  static Map<String, dynamic> _asMap(dynamic v) =>
      v is Map ? v.cast<String, dynamic>() : <String, dynamic>{};

  static List<dynamic> _asList(dynamic v) => v is List ? v : const [];

  static String _str(dynamic v) => v == null ? '' : '$v';

  static int _int(dynamic v) {
    if (v is num) return v.toInt();
    return int.tryParse(_str(v)) ?? 0;
  }

  static String _pic(dynamic v) {
    var s = _str(v).trim();
    if (s.startsWith('//')) s = 'https:$s';
    if (s.startsWith('http://')) s = 'https://${s.substring(7)}';
    return s;
  }

  static String _stripTags(String s) =>
      s.replaceAll(RegExp(r'<[^>]+>'), '').trim();

  static String _md5(String s) =>
      crypto.md5.convert(utf8.encode(s)).toString();

  /// buvid3/buvid4 设备标识：没有就从 finger/spi 取一份塞进 cookie 罐。
  /// 已登录 cookie 里通常自带，不覆盖。失败不阻断（多数接口免 buvid 也通）。
  Future<void> _ensureBuvid() async {
    if (http.cookies.containsKey('buvid3') || _buvidTried) return;
    _buvidTried = true;
    try {
      final j = _asMap(await http.getJson(
          'https://api.bilibili.com/x/frontend/finger/spi',
          headers: _headers));
      final data = _asMap(j['data']);
      final b3 = _str(data['b_3']);
      final b4 = _str(data['b_4']);
      if (b3.isNotEmpty) http.cookies['buvid3'] = b3;
      if (b4.isNotEmpty) http.cookies['buvid4'] = b4;
    } catch (_) {
      // 拿不到就裸奔，接口层还有签名/免签名兜底。
    }
  }

  // ---------- WBI 签名 ----------

  /// mixin key 重排表（WBI 协议固定表）。
  static const _mixinTable = <int>[
    46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, //
    27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13, //
    37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4, //
    22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
  ];

  Future<String?> _getMixinKey({bool forceRefresh = false}) async {
    final cached = _mixinKey;
    final at = _mixinAt;
    if (!forceRefresh &&
        cached != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 30)) {
      return cached;
    }
    try {
      // 未登录 nav 返回 code=-101，但 data.wbi_img 照样下发。
      final j = _asMap(await http.getJson(
          'https://api.bilibili.com/x/web-interface/nav',
          headers: _headers));
      final wbi = _asMap(_asMap(j['data'])['wbi_img']);
      String keyOf(String url) {
        final name = url.split('/').last;
        final dot = name.lastIndexOf('.');
        return dot > 0 ? name.substring(0, dot) : name;
      }

      final orig = keyOf(_str(wbi['img_url'])) + keyOf(_str(wbi['sub_url']));
      if (orig.length < 64) return cached;
      final mixin =
          _mixinTable.map((i) => orig[i]).join().substring(0, 32);
      _mixinKey = mixin;
      _mixinAt = DateTime.now();
      return mixin;
    } catch (_) {
      return cached;
    }
  }

  String _plainQuery(Map<String, String> params) => params.entries
      .map((e) =>
          '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}')
      .join('&');

  /// 给参数加 wts/w_rid。拿不到 mixin 时返回未签名 query（免签名兜底）。
  Future<String> _signedQuery(Map<String, String> params,
      {bool forceRefresh = false}) async {
    final mixin = await _getMixinKey(forceRefresh: forceRefresh);
    if (mixin == null) return _plainQuery(params);
    final p = Map<String, String>.of(params);
    p['wts'] = '${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
    final keys = p.keys.toList()..sort();
    final query = keys.map((k) {
      final v = p[k]!.replaceAll(RegExp(r"[!\'()*]"), '');
      return '${Uri.encodeComponent(k)}=${Uri.encodeComponent(v)}';
    }).join('&');
    p['w_rid'] = _md5('$query$mixin');
    return _plainQuery(p);
  }

  /// WBI 签名 GET。返回 -352（风控/签名过期）时强刷 mixin 重签一次。
  Future<Map<String, dynamic>> _getSigned(
      String base, Map<String, String> params) async {
    await _ensureBuvid();
    var j = _asMap(await http.getJson('$base?${await _signedQuery(params)}',
        headers: _headers));
    if (_int(j['code']) == -352) {
      j = _asMap(await http.getJson(
          '$base?${await _signedQuery(params, forceRefresh: true)}',
          headers: _headers));
    }
    return j;
  }

  // ---------- 房间卡片解析 ----------

  LiveRoom? _roomFromCard(Map<String, dynamic> j) {
    final roomId = _str(j['roomid'] ?? j['room_id']);
    if (roomId.isEmpty || roomId == '0') return null;
    if (j['is_ad'] == true) return null;
    final online = _int(j['online']);
    final watched = _asMap(j['watched_show']);
    final watching = _str(watched['text_small']).isNotEmpty
        ? _str(watched['text_small'])
        : (online > 0 ? formatWatching(online) : '');
    final liveStatus = j['live_status'];
    return LiveRoom(
      platform: platform,
      roomId: roomId,
      title: _stripTags(_str(j['title'])),
      cover: _pic(j['cover'] ?? j['user_cover'] ?? j['system_cover'] ??
          j['keyframe']),
      avatar: _pic(j['face'] ?? j['uface']),
      nick: _stripTags(_str(j['uname'])),
      watching: watching,
      online: online,
      isLive: liveStatus == null ? true : _int(liveStatus) == 1,
      categoryName: _stripTags(
          _str(j['area_v2_name'] ?? j['cate_name'] ?? j['area_name'])),
      data: {
        'uid': _str(j['uid']),
        'areaId': _str(j['area_v2_id'] ?? j['area_id']),
        'parentAreaId': _str(j['area_v2_parent_id'] ?? j['parent_id']),
      },
    );
  }

  List<LiveRoom> _roomsFromList(dynamic list) {
    final rooms = <LiveRoom>[];
    for (final e in _asList(list)) {
      final room = _roomFromCard(_asMap(e));
      if (room != null) rooms.add(room);
    }
    return rooms;
  }

  // ---------- LiveSite ----------

  @override
  Future<List<LiveCategory>> categories() async {
    await _ensureBuvid();
    final j = _asMap(await http.getJson(
        'https://api.live.bilibili.com/room/v1/Area/getList',
        headers: _headers));
    if (_int(j['code']) != 0) {
      throw StateError('B站分类接口错误 ${_int(j['code'])}');
    }
    final result = <LiveCategory>[];
    for (final e in _asList(j['data'])) {
      final cat = _asMap(e);
      final catId = _str(cat['id']);
      final areas = <LiveArea>[];
      for (final a in _asList(cat['list'])) {
        final area = _asMap(a);
        areas.add(LiveArea(
          id: _str(area['id']),
          name: _str(area['name']),
          parentId: _str(area['parent_id']).isEmpty
              ? catId
              : _str(area['parent_id']),
          pic: _pic(area['pic']),
        ));
      }
      result.add(LiveCategory(
          id: catId, name: _str(cat['name']), areas: areas));
    }
    return result;
  }

  @override
  Future<List<LiveRoom>> recommendRooms(int page) async {
    await _ensureBuvid();
    final j = _asMap(await http.getJson(
        'https://api.live.bilibili.com/xlive/web-interface/v1/webMain/getMoreRecList?platform=web&page=$page',
        headers: _headers));
    if (_int(j['code']) != 0) {
      throw StateError('B站推荐接口错误 ${_int(j['code'])}');
    }
    return _roomsFromList(_asMap(j['data'])['recommend_room_list']);
  }

  @override
  Future<List<LiveRoom>> categoryRooms(LiveArea area, int page) async {
    final parentId = area.parentId.isEmpty ? area.id : area.parentId;
    final j = await _getSigned(
      'https://api.live.bilibili.com/xlive/web-interface/v1/second/getList',
      {
        'platform': 'web',
        'parent_area_id': parentId,
        'area_id': area.id,
        'sort_type': 'online',
        'page': '$page',
      },
    );
    if (_int(j['code']) == 0) {
      return _roomsFromList(_asMap(j['data'])['list']);
    }
    // second/getList 被风控（云端实测 -352）时，旧分区接口再试一次；
    // 它对 v2 分区 id 多半返回空列表，拿到非空才用，否则把风控错误抛给 UI。
    try {
      final alt = _asMap(await http.getJson(
          'https://api.live.bilibili.com/room/v3/area/getRoomList'
          '?platform=web&parent_area_id=$parentId&area_id=${area.id}'
          '&sort_type=&page=$page&page_size=30',
          headers: _headers));
      if (_int(alt['code']) == 0) {
        final rooms = _roomsFromList(_asMap(alt['data'])['list']);
        if (rooms.isNotEmpty) return rooms;
      }
    } catch (_) {
      // 回退失败不掩盖原始错误。
    }
    throw StateError('B站分区房间接口错误 ${_int(j['code'])}（可能被风控）');
  }

  @override
  Future<List<LiveRoom>> searchRooms(String keyword, int page) async {
    await _ensureBuvid();
    final kw = Uri.encodeQueryComponent(keyword);
    final j = _asMap(await http.getJson(
        'https://api.bilibili.com/x/web-interface/search/type'
        '?search_type=live&keyword=$kw&page=$page',
        headers: const {'Referer': 'https://search.bilibili.com/'}));
    if (_int(j['code']) != 0) {
      throw StateError('B站搜索接口错误 ${_int(j['code'])}');
    }
    final result = _asMap(j['data'])['result'];
    if (result is Map) {
      return _roomsFromList(_asMap(result)['live_room']);
    }
    return _roomsFromList(result);
  }

  @override
  Future<LiveRoomDetail> roomDetail(String roomId,
      {bool light = false}) async {
    await _ensureBuvid();
    // 短号 -> 真实 room_id，同时拿开播状态。
    final init = _asMap(await http.getJson(
        'https://api.live.bilibili.com/room/v1/Room/room_init?id=$roomId',
        headers: _headers));
    if (_int(init['code']) != 0) {
      throw StateError('B站房间不存在或接口错误 ${_int(init['code'])}');
    }
    final initData = _asMap(init['data']);
    final realId = _str(initData['room_id']).isEmpty
        ? roomId
        : _str(initData['room_id']);
    final isLive = _int(initData['live_status']) == 1;
    final baseData = <String, dynamic>{
      'uid': _str(initData['uid']),
      'shortId': _str(initData['short_id']),
    };
    if (light) {
      // 轻量刷新（关注列表批量查状态）：只认开播状态，不拉详情。
      return LiveRoomDetail(
        room: LiveRoom(
          platform: platform,
          roomId: realId,
          title: '',
          isLive: isLive,
          data: baseData,
        ),
        data: baseData,
      );
    }
    final j = await _getSigned(
      'https://api.live.bilibili.com/xlive/web-room/v1/index/getInfoByRoom',
      {'room_id': realId},
    );
    if (_int(j['code']) != 0) {
      // 详情被风控也不阻断进房取流，标题等字段留空。
      return LiveRoomDetail(
        room: LiveRoom(
          platform: platform,
          roomId: realId,
          title: '',
          isLive: isLive,
          data: baseData,
        ),
        data: baseData,
      );
    }
    final data = _asMap(j['data']);
    final info = _asMap(data['room_info']);
    final anchor = _asMap(_asMap(data['anchor_info'])['base_info']);
    final online = _int(info['online']);
    final watched = _asMap(data['watched_show']);
    final detailData = <String, dynamic>{
      ...baseData,
      'areaId': _str(info['area_id']),
      'parentAreaId': _str(info['parent_area_id']),
    };
    return LiveRoomDetail(
      room: LiveRoom(
        platform: platform,
        roomId: realId,
        title: _stripTags(_str(info['title'])),
        cover: _pic(info['cover'] ?? info['keyframe']),
        avatar: _pic(anchor['face']),
        nick: _stripTags(_str(anchor['uname'])),
        watching: _str(watched['text_small']).isNotEmpty
            ? _str(watched['text_small'])
            : (online > 0 ? formatWatching(online) : ''),
        online: online,
        isLive: _int(info['live_status']) == 1,
        categoryName: _str(info['area_name']),
        data: detailData,
      ),
      intro: _stripTags(_str(info['description'])),
      data: detailData,
    );
  }

  /// getRoomPlayInfo：先 WBI 签名，失败（非 0 或无流）再免签名兜底一次。
  Future<Map<String, dynamic>> _playInfo(String roomId, int qn) async {
    final params = <String, String>{
      'room_id': roomId,
      'protocol': '0,1',
      'format': '0,1,2',
      'codec': '0,1,2',
      'qn': '$qn',
      'platform': 'web',
      'ptype': '8',
    };
    const base =
        'https://api.live.bilibili.com/xlive/web-room/v2/index/getRoomPlayInfo';
    var j = await _getSigned(base, params);
    if (_int(j['code']) != 0 || _streamsOf(j).isEmpty) {
      try {
        final unsigned = _asMap(await http.getJson(
            '$base?${_plainQuery(params)}',
            headers: _headers));
        if (_int(unsigned['code']) == 0 &&
            _streamsOf(unsigned).isNotEmpty) {
          j = unsigned;
        }
      } catch (_) {
        // 保留签名版结果，下面统一报错。
      }
    }
    if (_int(j['code']) != 0) {
      throw StateError('B站取流接口错误 ${_int(j['code'])}（可能被风控）');
    }
    return _asMap(j['data']);
  }

  List<dynamic> _streamsOf(Map<String, dynamic> j) {
    final playurl =
        _asMap(_asMap(_asMap(j['data'])['playurl_info'])['playurl']);
    return _asList(playurl['stream']);
  }

  Map<String, dynamic> _playurlOf(Map<String, dynamic> data) =>
      _asMap(_asMap(data['playurl_info'])['playurl']);

  @override
  Future<List<LiveQuality>> playQualities(LiveRoomDetail detail) async {
    if (!detail.room.isLive) return const [];
    final data = await _playInfo(detail.room.roomId, 10000);
    final playurl = _playurlOf(data);
    // accept_qn 并集（各 codec 档位不同，取并集再按标准档过滤）。
    final accept = <int>{};
    for (final s in _asList(playurl['stream'])) {
      for (final f in _asList(_asMap(s)['format'])) {
        for (final c in _asList(_asMap(f)['codec'])) {
          for (final q in _asList(_asMap(c)['accept_qn'])) {
            accept.add(_int(q));
          }
        }
      }
    }
    var qualities = <LiveQuality>[
      for (final (qn, name) in _tiers)
        if (accept.contains(qn)) LiveQuality(name: name, data: {'qn': qn}),
    ];
    if (qualities.isEmpty) {
      // accept_qn 为空/只有非常规档时，用 g_qn_desc 里的标准档兜底。
      final descQns = <int>{
        for (final e in _asList(playurl['g_qn_desc']))
          _int(_asMap(e)['qn']),
      };
      qualities = <LiveQuality>[
        for (final (qn, name) in _tiers)
          if (descQns.contains(qn)) LiveQuality(name: name, data: {'qn': qn}),
      ];
    }
    if (qualities.isEmpty) {
      qualities = const [LiveQuality(name: '原画', data: {'qn': 10000})];
    }
    return qualities;
  }

  @override
  Future<List<LiveStreamUrl>> playUrls(
      LiveRoomDetail detail, LiveQuality quality) async {
    final roomId = detail.room.roomId;
    final qn = _int(quality.data['qn']);
    final data = await _playInfo(roomId, qn == 0 ? 10000 : qn);
    final playurl = _playurlOf(data);

    // 线路排序：FLV/AVC 最稳，HLS 次之，HEVC/AV1 靠后（无画面风险）。
    int rankOf(String protocol, String format, String codec) {
      final codecRank = switch (codec) {
        'avc' => 0,
        'hevc' => 2,
        _ => 4, // av1 等
      };
      final formatRank = switch ((protocol, format)) {
        ('http_stream', 'flv') => 0,
        ('http_hls', 'ts') => 1,
        ('http_hls', 'fmp4') => 3,
        _ => 5,
      };
      return formatRank * 10 + codecRank;
    }

    final entries = <(int, int, String)>[]; // (rank, 序号, url)
    var seq = 0;
    for (final s in _asList(playurl['stream'])) {
      final stream = _asMap(s);
      final protocol = _str(stream['protocol_name']);
      for (final f in _asList(stream['format'])) {
        final format = _asMap(f);
        final formatName = _str(format['format_name']);
        for (final c in _asList(format['codec'])) {
          final codec = _asMap(c);
          final baseUrl = _str(codec['base_url']);
          if (baseUrl.isEmpty) continue;
          final rank = rankOf(protocol, formatName, _str(codec['codec_name']));
          for (final u in _asList(codec['url_info'])) {
            final info = _asMap(u);
            final host = _str(info['host']);
            final extra = _str(info['extra']);
            if (host.isEmpty) continue;
            var url = '$host$baseUrl';
            if (extra.isNotEmpty) {
              if (url.endsWith('?') || url.endsWith('&')) {
                url = '$url$extra';
              } else if (url.contains('?')) {
                url = '$url&$extra';
              } else {
                url = '$url?$extra';
              }
            }
            entries.add((rank, seq++, url));
          }
        }
      }
    }
    entries.sort((a, b) {
      final byRank = a.$1.compareTo(b.$1);
      return byRank != 0 ? byRank : a.$2.compareTo(b.$2);
    });
    final headers = <String, String>{
      'Referer': 'https://live.bilibili.com/$roomId',
      'User-Agent': _ua,
    };
    final seen = <String>{};
    final urls = <LiveStreamUrl>[];
    for (final e in entries) {
      if (seen.add(e.$3)) urls.add(LiveStreamUrl(e.$3, headers: headers));
      if (urls.length >= 12) break;
    }
    if (urls.isEmpty) {
      throw StateError('B站未取到播放地址（可能未开播或被风控）');
    }
    return urls;
  }
}

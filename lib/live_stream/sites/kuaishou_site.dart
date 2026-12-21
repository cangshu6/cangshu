import 'dart:convert';

import '../live_http.dart';
import '../live_models.dart';

/// 快手直播站点。接口/协议事实借鉴 Focus Live 学习笔记 §3.5，代码干净重写。
///
/// 云端实测（2026-12-21）：首页下发 did 等 cookie 后，category/data、
/// home/list、gameboard/list、non-gameboard/list、search/author 均通，
/// 列表项自带 playUrls 分档线路。liveroom/livedetail 与房间页 SSR
/// 云端被限流（result=2 /「请求过快」），所以详情优先走 livedetail，
/// 失败回退列表缓存的 playUrls，再回退房间页 __INITIAL_STATE__；
/// 真机住宅 IP 下 livedetail 应可通，待验。
/// 注意：列表/搜索里 author.living 云端恒为 false（直播中也 false），
/// 不可信；列表房一律按直播中，搜索房 isLive 只作参考。
class KuaishouSite extends LiveSite {
  KuaishouSite(this.http);

  final LiveHttp http;

  static const _referer = 'https://live.kuaishou.com/';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  bool _cookieTried = false;

  /// 列表/搜索见过的房间缓存（authorId -> 房间，data 里带 playUrls），
  /// livedetail 被限流时详情/取流靠它兜底。
  final Map<String, LiveRoom> _roomCache = {};

  @override
  LivePlatform get platform => LivePlatform.kuaishou;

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

  /// cookie 罐持久化靠 LiveHttp.cookies + LiveStore；这里只保证
  /// 首次请求前先访首页拿到 did/clientid 等游客 cookie。
  Future<void> _ensureCookies() async {
    if (_cookieTried || http.cookies.containsKey('did')) {
      _cookieTried = true;
      return;
    }
    _cookieTried = true;
    try {
      await http.request(_referer, headers: {'Referer': _referer});
    } catch (_) {
      // 拿不到 cookie 也继续，接口可能仍通或返回限流错误。
    }
  }

  Future<Map<String, dynamic>> _api(String path) async {
    await _ensureCookies();
    final j = _asMap(
        await http.getJson('https://live.kuaishou.com$path', headers: {
      'Referer': _referer,
    }));
    return _asMap(j['data']);
  }

  // ---------- 分类 / 列表 / 搜索 ----------

  @override
  Future<List<LiveCategory>> categories() async {
    final groups = <String, List<LiveArea>>{};
    final order = <String>[];
    // category/data 分页下发（实测 3 页 138 个），hasMore 控制翻页。
    for (var page = 1; page <= 5; page++) {
      final data = await _api('/live_api/category/data?page=$page');
      for (final e in _asList(data['list'])) {
        final c = _asMap(e);
        final id = _str(c['id']);
        final name = _str(c['name']);
        if (id.isEmpty || name.isEmpty) continue;
        final group = _str(c['categoryName']).isNotEmpty
            ? _str(c['categoryName'])
            : '其他';
        if (!groups.containsKey(group)) {
          groups[group] = [];
          order.add(group);
        }
        groups[group]!.add(LiveArea(
          id: id,
          name: name,
          parentId: _str(c['categoryAbbr']),
          pic: _pic(_str(c['poster']).isNotEmpty ? c['poster'] : c['iconUrl']),
        ));
      }
      if (data['hasMore'] != true) break;
    }
    return [
      for (final name in order)
        LiveCategory(id: name, name: name, areas: groups[name]!),
    ];
  }

  LiveRoom _roomFromLiveInfo(Map<String, dynamic> d) {
    final author = _asMap(d['author']);
    final game = _asMap(d['gameInfo']);
    final authorId = _str(author['id']);
    final watchingRaw = _str(d['watchingCount']);
    final online = _int(watchingRaw);
    var title = _str(d['caption']).trim();
    if (title.isEmpty) title = _str(author['name']);
    final room = LiveRoom(
      platform: platform,
      roomId: authorId,
      title: title,
      cover: _pic(d['poster']),
      avatar: _pic(author['avatar']),
      nick: _str(author['name']),
      watching: online > 0 ? formatWatching(online) : watchingRaw,
      online: online,
      isLive: true,
      categoryName: _str(game['name']),
      data: {
        'liveId': _str(d['id']),
        'playUrls': d['playUrls'],
      },
    );
    if (authorId.isNotEmpty) _roomCache[authorId] = room;
    return room;
  }

  @override
  Future<List<LiveRoom>> recommendRooms(int page) async {
    final data =
        await _api('/live_api/home/list?page=$page&pageSize=20');
    final rooms = <LiveRoom>[];
    final seen = <String>{};
    // home/list 是 label -> gameLiveInfo -> liveInfo 三层嵌套，拍平去重。
    for (final label in _asList(data['list'])) {
      for (final group in _asList(_asMap(label)['gameLiveInfo'])) {
        for (final e in _asList(_asMap(group)['liveInfo'])) {
          final room = _roomFromLiveInfo(_asMap(e));
          if (room.roomId.isEmpty || !seen.add(room.roomId)) continue;
          rooms.add(room);
        }
      }
    }
    return rooms;
  }

  @override
  Future<List<LiveRoom>> categoryRooms(LiveArea area, int page) async {
    // 实测：游戏分区 id < 1000000 走 gameboard，娱乐/综合等
    // id >= 1000000 走 non-gameboard；参数名都是 gameId。
    final board =
        _int(area.id) >= 1000000 ? 'non-gameboard' : 'gameboard';
    final data = await _api('/live_api/$board/list?filterType=0'
        '&pageSize=20&page=$page&gameId=${Uri.encodeQueryComponent(area.id)}');
    final rooms = <LiveRoom>[];
    final seen = <String>{};
    for (final e in _asList(data['list'])) {
      final room = _roomFromLiveInfo(_asMap(e));
      if (room.roomId.isEmpty || !seen.add(room.roomId)) continue;
      rooms.add(room);
    }
    return rooms;
  }

  @override
  Future<List<LiveRoom>> searchRooms(String keyword, int page) async {
    final q = Uri.encodeQueryComponent(keyword.trim());
    final data =
        await _api('/live_api/search/author?keyword=$q&page=$page&pageSize=20');
    final rooms = <LiveRoom>[];
    for (final e in _asList(data['list'])) {
      final a = _asMap(e);
      final id = _str(a['id']);
      if (id.isEmpty) continue;
      final desc = _str(a['description']).trim().split('\n').first.trim();
      final room = LiveRoom(
        platform: platform,
        roomId: id,
        title: desc.isNotEmpty ? desc : _str(a['name']),
        cover: _pic(a['avatar']),
        avatar: _pic(a['avatar']),
        nick: _str(a['name']),
        // living 云端不可信（恒 false），仅作参考，点进去以详情为准。
        isLive: a['living'] == true,
      );
      _roomCache.putIfAbsent(id, () => room);
      rooms.add(room);
    }
    return rooms;
  }

  // ---------- 详情 ----------

  @override
  Future<LiveRoomDetail> roomDetail(String roomId,
      {bool light = false}) async {
    final id = roomId.trim();
    // 主路：livedetail（result=1 才有完整 liveStream）。
    try {
      final data = await _api(
          '/live_api/liveroom/livedetail?principalId=${Uri.encodeQueryComponent(id)}');
      final detail = _detailFromLiveDetail(id, data);
      if (detail != null) return detail;
    } catch (_) {
      // 限流/风控时走缓存与房间页兜底。
    }
    final cached = _roomCache[id];
    if (cached != null && cached.data['playUrls'] != null) {
      return LiveRoomDetail(
        room: cached,
        data: {'playUrls': cached.data['playUrls']},
      );
    }
    if (!light) {
      try {
        final html = await http.getText(
            'https://live.kuaishou.com/u/${Uri.encodeComponent(id)}',
            headers: {'Referer': _referer});
        final detail = _detailFromRoomPage(id, html);
        if (detail != null) return detail;
      } catch (_) {
        // 房间页也限流就落到下面的离线详情。
      }
    }
    if (cached != null) {
      return LiveRoomDetail(room: cached.copyWith(isLive: false));
    }
    return LiveRoomDetail(
      room: LiveRoom(
          platform: platform, roomId: id, title: id, isLive: false),
    );
  }

  LiveRoomDetail? _detailFromLiveDetail(
      String roomId, Map<String, dynamic> data) {
    if (_int(data['result']) != 1) return null;
    final live = _asMap(data['liveStream']);
    final author = _asMap(data['author']);
    final game = _asMap(data['gameInfo']);
    final playUrls = live['playUrls'];
    final hasUrls = _representations(playUrls).isNotEmpty;
    final nick = _str(author['name']);
    if (nick.isEmpty && !hasUrls) return null;
    final watchingRaw = _str(live['watchingCount']);
    final online = _int(watchingRaw);
    var title = _str(live['caption']).trim();
    if (title.isEmpty) title = nick.isNotEmpty ? nick : roomId;
    final room = LiveRoom(
      platform: platform,
      roomId: roomId,
      title: title,
      cover: _pic(live['poster']),
      avatar: _pic(author['avatar']),
      nick: nick,
      watching: online > 0 ? formatWatching(online) : watchingRaw,
      online: online,
      isLive: hasUrls || data['isLiving'] == true,
      categoryName: _str(game['name']),
      data: {'liveId': _str(live['id']), 'playUrls': playUrls},
    );
    _roomCache[roomId] = room;
    return LiveRoomDetail(
      room: room,
      intro: _str(author['description']),
      data: {'playUrls': playUrls},
    );
  }

  LiveRoomDetail? _detailFromRoomPage(String roomId, String html) {
    final marker = 'window.__INITIAL_STATE__=';
    final at = html.indexOf(marker);
    if (at < 0) return null;
    final start = at + marker.length;
    // __INITIAL_STATE__ 后跟 </script>，JSON 里不含该串，直接截到它前面。
    final end = html.indexOf('</script>', start);
    if (end < 0) return null;
    dynamic decoded;
    try {
      decoded = jsonDecode(html.substring(start, end).trim());
    } catch (_) {
      return null;
    }
    final liveroom = _asMap(_asMap(decoded)['liveroom']);
    final playList = _asList(liveroom['playList']);
    if (playList.isEmpty) return null;
    final first = _asMap(playList.first);
    // 限流时 playList[0] 带 errorType 且 liveStream 为空。
    if (_asMap(first['errorType']).isNotEmpty) return null;
    final live = _asMap(first['liveStream']);
    final author = _asMap(first['author']);
    final playUrls = live['playUrls'];
    if (_representations(playUrls).isEmpty) return null;
    final watchingRaw = _str(live['watchingCount']);
    final online = _int(watchingRaw);
    var title = _str(live['caption']).trim();
    if (title.isEmpty) title = _str(author['name']);
    if (title.isEmpty) title = roomId;
    final room = LiveRoom(
      platform: platform,
      roomId: roomId,
      title: title,
      cover: _pic(live['poster']),
      avatar: _pic(author['avatar']),
      nick: _str(author['name']),
      watching: online > 0 ? formatWatching(online) : watchingRaw,
      online: online,
      isLive: true,
      categoryName: _str(_asMap(first['gameInfo'])['name']),
      data: {'liveId': _str(live['id']), 'playUrls': playUrls},
    );
    _roomCache[roomId] = room;
    return LiveRoomDetail(room: room, data: {'playUrls': playUrls});
  }

  // ---------- 取流 ----------

  /// 把两种 playUrls 形状统一成 representation 列表，每条带 codec 标记：
  /// 列表接口是 [{adaptationSet:{representation:[...]}}]，
  /// livedetail 是 {h264:{adaptationSet:...}, hevc:{...}}。
  static List<Map<String, dynamic>> _representations(dynamic playUrls) {
    final out = <Map<String, dynamic>>[];
    void addFrom(dynamic node, String codec) {
      final adaptation = _asMap(_asMap(node)['adaptationSet']);
      for (final e in _asList(adaptation['representation'])) {
        final r = _asMap(e);
        if (_str(r['url']).isEmpty) continue;
        out.add({...r, '_codec': codec});
      }
    }

    if (playUrls is List) {
      for (final e in playUrls) {
        addFrom(e, 'h264');
      }
    } else if (playUrls is Map) {
      addFrom(playUrls['h264'], 'h264');
      addFrom(playUrls['hevc'], 'hevc');
      // 形状再变体：直接挂 adaptationSet。
      if (out.isEmpty) addFrom(playUrls, 'h264');
    }
    return out;
  }

  Future<dynamic> _playUrlsOf(LiveRoomDetail detail) async {
    var playUrls = detail.data['playUrls'] ?? detail.room.data['playUrls'];
    if (_representations(playUrls).isEmpty) {
      final fresh = await roomDetail(detail.room.roomId);
      playUrls = fresh.data['playUrls'] ?? fresh.room.data['playUrls'];
    }
    return playUrls;
  }

  @override
  Future<List<LiveQuality>> playQualities(LiveRoomDetail detail) async {
    final reps = _representations(await _playUrlsOf(detail));
    final byType = <String, Map<String, dynamic>>{};
    for (final r in reps) {
      final type = _str(r['qualityType']).isNotEmpty
          ? _str(r['qualityType'])
          : _str(r['name']);
      if (type.isEmpty) continue;
      final existing = byType[type];
      if (existing == null || _int(r['level']) > _int(existing['level'])) {
        byType[type] = r;
      }
    }
    final sorted = byType.values.toList()
      ..sort((a, b) => _int(b['level']).compareTo(_int(a['level'])));
    final out = [
      for (final r in sorted)
        LiveQuality(
          name: _str(r['name']).isNotEmpty
              ? _str(r['name'])
              : _str(r['qualityType']),
          data: {
            'qualityType': _str(r['qualityType']),
            'name': _str(r['name']),
          },
        ),
    ];
    if (out.isEmpty) {
      out.add(const LiveQuality(name: '原画', data: {'qualityType': ''}));
    }
    return out;
  }

  @override
  Future<List<LiveStreamUrl>> playUrls(
      LiveRoomDetail detail, LiveQuality quality) async {
    final reps = _representations(await _playUrlsOf(detail));
    final type = _str(quality.data['qualityType']);
    final name = _str(quality.data['name']);
    var matched = reps.where((r) {
      if (type.isNotEmpty) return _str(r['qualityType']) == type;
      if (name.isNotEmpty) return _str(r['name']) == name;
      return true;
    }).toList();
    if (matched.isEmpty) matched = reps;
    // AVC 线路在前（兼容性好），HEVC 同档兜底；同 codec 内高码率在前。
    matched.sort((a, b) {
      final codecCmp = (_str(a['_codec']) == 'hevc' ? 1 : 0)
          .compareTo(_str(b['_codec']) == 'hevc' ? 1 : 0);
      if (codecCmp != 0) return codecCmp;
      return _int(b['bitrate']).compareTo(_int(a['bitrate']));
    });
    final headers = <String, String>{
      'Referer': 'https://live.kuaishou.com/u/${detail.room.roomId}',
      'User-Agent': _ua,
    };
    final out = <LiveStreamUrl>[];
    final seen = <String>{};
    for (final r in matched) {
      final url = _pic(r['url']);
      if (url.isEmpty || !seen.add(url)) continue;
      out.add(LiveStreamUrl(url, headers: headers));
    }
    return out;
  }
}

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;

import '../live_http.dart';
import '../live_models.dart';

/// 虎牙直播站点。接口/协议事实借鉴 Focus Live 学习笔记 §3.3，代码干净重写。
///
/// 云端实测（2026-12-21）：cache.php LiveList/Game、search.cdn.huya.com
/// 搜索、m.huya.com 详情页、udblgn 匿名登录、FLV/HLS 取流均通。
/// 注意详情页真实结构与笔记简写不同：m 页是 window.HNF_GLOBAL_INIT
/// （roomInfo.tLiveInfo.tLiveStreamInfo.vStreamInfo.value 线路 +
/// vBitRateInfo.value 档位），www 页是 hyPlayerConfig.stream
/// （data[0].gameStreamInfoList + vMultiStreamInfo）；两者都解析，
/// 另兼容 baseSteamInfoList/multiStreamInfo 字段名变体。
/// 云端 CDN 对 anticode 校验很松（假 wsSecret 也下发 FLV），
/// anticode 正确性只能真机验；这里按笔记公式正规重签。
///
/// 修复轮（2026-12-21，骚男二路 30764966 云端逐线实测）：
/// 3 CDN × FLV/HLS 共 6 条。旧签名用匿名观众 uid 重签且不分
/// wap 分支；现行公式对齐 Focus Live buildAntiCode：签名 uid
/// 用主播频道号 lChannelId（presenterUid），t=103（移动页
/// tars_mobile）时不做 uid 旋转、参数带 uid/uuid 而非 u，
/// fm 参数保留，FLV 追加 codec=264、ratio 只加 FLV。
/// AL 的 HLS 线两房间全变体 403（原始 anticode 也 403，
/// CDN 侧死线），不再下发；其余 5 条 https 均 200 出流。
/// http 原址 FLV 多 403，保留 _pic 的 https 升级。
class HuyaSite extends LiveSite {
  HuyaSite(this.http);

  final LiveHttp http;

  static const _headers = {'Referer': 'https://www.huya.com/'};
  static const _mobileUa =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 '
      'Mobile/15E148 Safari/604.1';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  int? _anonUid;
  DateTime? _anonAt;

  @override
  LivePlatform get platform => LivePlatform.huya;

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

  static String _md5(String s) =>
      crypto.md5.convert(utf8.encode(s)).toString();

  /// TARS 风格包装：{value: [...]} / {value: {...}} 解包一层。
  static dynamic _unwrap(dynamic v) {
    if (v is Map && v.containsKey('value')) return v['value'];
    return v;
  }

  /// 从 [marker] 之后第一个 { 或 [ 开始做括号配平（跳过字符串内括号），
  /// 截出完整 JSON 片段并解码。抓页面内嵌 JSON 用。
  static dynamic _extractJsonAfter(String html, String marker) {
    final at = html.indexOf(marker);
    if (at < 0) return null;
    var i = at + marker.length;
    while (i < html.length && html[i] != '{' && html[i] != '[') {
      i++;
    }
    if (i >= html.length) return null;
    final open = html[i];
    final close = open == '{' ? '}' : ']';
    var depth = 0;
    var inStr = false;
    var escaped = false;
    for (var j = i; j < html.length; j++) {
      final c = html[j];
      if (inStr) {
        if (escaped) {
          escaped = false;
        } else if (c == r'\') {
          escaped = true;
        } else if (c == '"') {
          inStr = false;
        }
        continue;
      }
      if (c == '"') {
        inStr = true;
      } else if (c == open) {
        depth++;
      } else if (c == close) {
        depth--;
        if (depth == 0) {
          try {
            return jsonDecode(html.substring(i, j + 1));
          } catch (_) {
            return null;
          }
        }
      }
    }
    return null;
  }

  // ---------- 分类 / 列表 / 搜索 ----------

  @override
  Future<List<LiveCategory>> categories() async {
    final j = _asMap(await http.getJson(
        'https://www.huya.com/cache.php?m=Game&do=getGameList',
        headers: _headers));
    // bussType: 1 网游 / 2 单机 / 3 手游 / 8 娱乐（按实测内容归类）。
    const groupNames = {'1': '网游', '2': '单机', '3': '手游', '8': '娱乐'};
    final groups = <String, List<LiveArea>>{};
    for (final e in _asList(j['gameList'])) {
      final g = _asMap(e);
      final gid = _str(g['gid']);
      final name = _str(g['gameFullName']);
      if (gid.isEmpty || name.isEmpty) continue;
      final buss = _str(g['bussType']);
      groups.putIfAbsent(buss, () => []).add(LiveArea(
            id: gid,
            name: name,
            parentId: buss,
            pic: _pic(g['imgUrl']),
          ));
    }
    final out = <LiveCategory>[];
    for (final buss in const ['1', '2', '3', '8']) {
      final areas = groups[buss];
      if (areas != null && areas.isNotEmpty) {
        out.add(LiveCategory(
            id: buss, name: groupNames[buss] ?? '分类$buss', areas: areas));
      }
    }
    // 未知 bussType 不丢，统一塞进「其他」。
    final rest = <LiveArea>[];
    groups.forEach((buss, areas) {
      if (!groupNames.containsKey(buss)) rest.addAll(areas);
    });
    if (rest.isNotEmpty) {
      out.add(LiveCategory(id: 'other', name: '其他', areas: rest));
    }
    return out;
  }

  LiveRoom _roomFromListItem(Map<String, dynamic> d) {
    final roomId = _str(d['profileRoom']).isNotEmpty
        ? _str(d['profileRoom'])
        : _str(d['privateHost']);
    final online = _int(d['totalCount']);
    var title = _str(d['introduction']).trim();
    if (title.isEmpty) title = _str(d['roomName']).trim();
    if (title.isEmpty) title = _str(d['nick']);
    return LiveRoom(
      platform: platform,
      roomId: roomId,
      title: title,
      cover: _pic(d['screenshot']),
      avatar: _pic(d['avatar180']),
      nick: _str(d['nick']),
      watching: online > 0 ? formatWatching(online) : '',
      online: online,
      isLive: true,
      categoryName: _str(d['gameFullName']),
      heat: online > 0 ? online : null,
      heatText: online > 0 ? formatWatching(online) : '',
      data: {
        'uid': _str(d['uid']),
        'gid': _str(d['gid']),
        'privateHost': _str(d['privateHost']),
      },
    );
  }

  Future<List<LiveRoom>> _liveList(String query, int page) async {
    final j = _asMap(await http.getJson(
        'https://www.huya.com/cache.php?m=LiveList&do=getLiveListByPage'
        '${query.isEmpty ? '' : '&$query'}&tagAll=0&page=$page',
        headers: _headers));
    final datas = _asList(_asMap(j['data'])['datas']);
    return [
      for (final e in datas)
        if (_roomFromListItem(_asMap(e)).roomId.isNotEmpty)
          _roomFromListItem(_asMap(e)),
    ];
  }

  @override
  Future<List<LiveRoom>> recommendRooms(int page) => _liveList('', page);

  @override
  Future<List<LiveRoom>> categoryRooms(LiveArea area, int page) =>
      _liveList('gameId=${Uri.encodeQueryComponent(area.id)}', page);

  @override
  Future<List<LiveRoom>> searchRooms(String keyword, int page) async {
    final q = Uri.encodeQueryComponent(keyword.trim());
    final start = (page - 1) * 20;
    final j = _asMap(await http.getJson(
        'https://search.cdn.huya.com/?m=Search&do=getSearchContent'
        '&q=$q&uid=0&v=4&typ=-5&livestate=0&rows=20&start=$start',
        headers: _headers));
    final resp = _asMap(j['response']);
    final rooms = <LiveRoom>[];
    final seen = <String>{};

    // response["3"].docs：直播间（带截图/标题）；response["1"].docs：主播。
    for (final e in _asList(_asMap(resp['3'])['docs'])) {
      final d = _asMap(e);
      final roomId = _str(d['room_id']);
      if (roomId.isEmpty || roomId == '0' || !seen.add(roomId)) continue;
      final online = _int(d['game_total_count']);
      var title = _str(d['game_introduction']).trim();
      if (title.isEmpty) title = _str(d['game_roomName']).trim();
      if (title.isEmpty) title = _str(d['game_nick']);
      rooms.add(LiveRoom(
        platform: platform,
        roomId: roomId,
        title: title,
        cover: _pic(d['game_screenshot']),
        avatar: _pic(d['game_imgUrl']),
        nick: _str(d['game_nick']),
        watching: online > 0 ? formatWatching(online) : '',
        online: online,
        isLive: true,
        categoryName: _str(d['gameName']),
        data: {'uid': _str(d['uid']), 'gid': _str(d['gameId'])},
      ));
    }
    if (rooms.isEmpty) {
      for (final e in _asList(_asMap(resp['1'])['docs'])) {
        final d = _asMap(e);
        final roomId = _str(d['room_id']);
        if (roomId.isEmpty || roomId == '0' || !seen.add(roomId)) continue;
        final online = _int(d['game_activityCount']);
        var title = _str(d['live_intro']).trim();
        if (title.isEmpty) title = _str(d['game_nick']);
        rooms.add(LiveRoom(
          platform: platform,
          roomId: roomId,
          title: title,
          avatar: _pic(d['game_avatarUrl180']),
          nick: _str(d['game_nick']),
          watching: online > 0 ? formatWatching(online) : '',
          online: online,
          isLive: d['gameLiveOn'] == true,
          categoryName: _str(d['game_name']),
          data: {'uid': _str(d['uid']), 'gid': _str(d['game_id'])},
        ));
      }
    }
    return rooms;
  }

  // ---------- 详情 ----------

  @override
  Future<LiveRoomDetail> roomDetail(String roomId,
      {bool light = false}) async {
    final id = Uri.encodeComponent(roomId.trim());
    // 主路：移动页 HNF_GLOBAL_INIT。
    try {
      final html = await http.getText('https://m.huya.com/$id', headers: {
        'Referer': 'https://m.huya.com/',
        'User-Agent': _mobileUa,
      });
      final detail = _detailFromMobile(roomId, html);
      if (detail != null) return detail;
    } catch (_) {
      // 落到 www 页兜底。
    }
    final html = await http.getText('https://www.huya.com/$id',
        headers: _headers);
    final detail = _detailFromWww(roomId, html) ??
        _detailFromGeneric(roomId, html);
    if (detail == null) {
      throw StateError('虎牙房间 $roomId 详情解析失败（可能未开播或被风控）');
    }
    return detail;
  }

  LiveRoomDetail? _detailFromMobile(String roomId, String html) {
    final root = _asMap(_extractJsonAfter(html, 'window.HNF_GLOBAL_INIT ='));
    if (root.isEmpty) return null;
    final roomInfo = _asMap(root['roomInfo']);
    final live = _asMap(roomInfo['tLiveInfo']);
    final profile = _asMap(roomInfo['tProfileInfo']);
    final streamInfo = _asMap(live['tLiveStreamInfo']);
    final lines = [
      for (final e in _asList(_unwrap(streamInfo['vStreamInfo'])))
        _asMap(e),
    ];
    final bitRates = [
      for (final e in _asList(_unwrap(streamInfo['vBitRateInfo'])))
        _asMap(e),
    ];
    final nick = _str(live['sNick']).isNotEmpty
        ? _str(live['sNick'])
        : _str(profile['sNick']);
    if (nick.isEmpty && lines.isEmpty) return null;
    var title = _str(live['sIntroduction']).trim();
    if (title.isEmpty) title = _str(live['sRoomName']).trim();
    if (title.isEmpty) title = nick;
    final online = _int(live['lTotalCount']) > 0
        ? _int(live['lTotalCount'])
        : _int(live['lUserCount']);
    final isLive = _int(roomInfo['eLiveStatus']) == 2 || lines.isNotEmpty;
    final startSec = _int(live['iStartTime']);
    final categoryName = _str(live['sGameFullName']);
    return LiveRoomDetail(
      room: LiveRoom(
        platform: platform,
        roomId: roomId,
        title: title,
        cover: _pic(live['sScreenshot']),
        avatar: _pic(_str(live['sAvatar180']).isNotEmpty
            ? live['sAvatar180']
            : profile['sAvatar180']),
        nick: nick,
        watching: online > 0 ? formatWatching(online) : '',
        online: online,
        isLive: isLive,
        categoryName: categoryName,
        // 移动页无粉丝数字段（www 页 TT_PROFILE_INFO 才有），留空。
        heat: online > 0 ? online : null,
        heatText: online > 0 ? formatWatching(online) : '',
        startTime: startSec > 0
            ? DateTime.fromMillisecondsSinceEpoch(startSec * 1000)
            : null,
        data: {'uid': _str(live['lUid']), 'gid': _str(live['iGid'])},
      ),
      intro: _str(root['welcomeText']),
      tags: [if (categoryName.isNotEmpty) categoryName],
      data: {
        'streamInfo': lines,
        'bitRates': [
          for (final b in bitRates)
            {
              'name': _str(b['sDisplayName']),
              'bitRate': _int(b['iBitRate']),
            },
        ],
      },
    );
  }

  LiveRoomDetail? _detailFromWww(String roomId, String html) {
    final root = _asMap(_extractJsonAfter(html, 'stream:'));
    final data = _asList(root['data']);
    if (data.isEmpty) return null;
    final first = _asMap(data.first);
    final live = _asMap(first['gameLiveInfo']);
    final lines = [
      for (final e in _asList(first['gameStreamInfoList'])) _asMap(e),
    ];
    final bitRates = [
      for (final e in _asList(root['vMultiStreamInfo'])) _asMap(e),
    ];
    final nick = _str(live['nick']);
    if (nick.isEmpty && lines.isEmpty) return null;
    var title = _str(live['introduction']).trim();
    if (title.isEmpty) title = _str(live['roomName']).trim();
    if (title.isEmpty) title = nick;
    final online = _int(live['totalCount']);
    final startSec = _int(live['startTime']);
    // 粉丝数在 TT_PROFILE_INFO.fans（2026-12-21 实测 www 页）。
    final profile = _asMap(_extractJsonAfter(html, 'TT_PROFILE_INFO ='));
    final fans = _int(profile['fans']);
    final categoryName = _str(live['gameFullName']);
    return LiveRoomDetail(
      room: LiveRoom(
        platform: platform,
        roomId: roomId,
        title: title,
        cover: _pic(live['screenshot']),
        avatar: _pic(live['avatar180']),
        nick: nick,
        watching: online > 0 ? formatWatching(online) : '',
        online: online,
        isLive: lines.isNotEmpty,
        categoryName: categoryName,
        followers: fans > 0 ? fans : null,
        followersText: fans > 0 ? formatWatching(fans) : '',
        heat: online > 0 ? online : null,
        heatText: online > 0 ? formatWatching(online) : '',
        startTime: startSec > 0
            ? DateTime.fromMillisecondsSinceEpoch(startSec * 1000)
            : null,
        data: {'uid': _str(live['uid']), 'gid': _str(live['gid'])},
      ),
      tags: [if (categoryName.isNotEmpty) categoryName],
      data: {
        'streamInfo': lines,
        'bitRates': [
          for (final b in bitRates)
            {
              'name': _str(b['sDisplayName']),
              'bitRate': _int(b['iBitRate']),
            },
        ],
      },
    );
  }

  /// 字段名变体兜底：baseSteamInfoList 线路 + multiStreamInfo 档位。
  LiveRoomDetail? _detailFromGeneric(String roomId, String html) {
    final lines = [
      for (final e in _asList(
          _extractJsonAfter(html, '"baseSteamInfoList":')))
        _asMap(e),
    ];
    if (lines.isEmpty) return null;
    final bitRates = [
      for (final e in _asList(
          _extractJsonAfter(html, '"multiStreamInfo":')))
        _asMap(e),
    ];
    return LiveRoomDetail(
      room: LiveRoom(
        platform: platform,
        roomId: roomId,
        title: roomId,
        isLive: true,
      ),
      data: {
        'streamInfo': lines,
        'bitRates': [
          for (final b in bitRates)
            {
              'name': _str(b['sDisplayName']),
              'bitRate': _int(b['iBitRate']),
            },
        ],
      },
    );
  }

  // ---------- 取流 ----------

  @override
  Future<List<LiveQuality>> playQualities(LiveRoomDetail detail) async {
    var d = detail;
    if (_asList(d.data['bitRates']).isEmpty &&
        _asList(d.data['streamInfo']).isEmpty) {
      d = await roomDetail(detail.room.roomId);
    }
    final out = <LiveQuality>[];
    final seenRates = <int>{};
    for (final e in _asList(d.data['bitRates'])) {
      final b = _asMap(e);
      final name = _str(b['name']).trim();
      final rate = _int(b['bitRate']);
      // 4K 为会员专属档，游客取流必失败，不展示（Focus Live 同策略）；
      // 同码率重复档只留第一个。
      if (name.isEmpty || name == '4K' || rate < 0) continue;
      if (!seenRates.add(rate)) continue;
      out.add(LiveQuality(name: name, data: {'bitRate': rate}));
    }
    if (!seenRates.contains(0)) {
      out.insert(
          0, const LiveQuality(name: '原画', data: {'bitRate': 0}));
    }
    return out;
  }

  /// 匿名登录取 uid 供 anticode 用，缓存 6 小时；失败退随机 uid。
  Future<int> _uid() async {
    final cached = _anonUid;
    final at = _anonAt;
    if (cached != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(hours: 6)) {
      return cached;
    }
    try {
      final r = await http.request(
        'https://udblgn.huya.com/web/anonymousLogin',
        method: 'POST',
        body: jsonEncode({
          'appId': 5002,
          'byPass': 3,
          'context': '',
          'version': '2.4',
          'data': <String, dynamic>{},
        }),
        headers: {
          'Content-Type': 'application/json',
          'Referer': 'https://www.huya.com/',
        },
      );
      final j = _asMap(jsonDecode(r.body));
      final uid = _int(_asMap(j['data'])['uid']);
      if (uid > 0) {
        _anonUid = uid;
        _anonAt = DateTime.now();
        return uid;
      }
    } catch (_) {
      // 匿名登录失败不阻断取流，下面用随机 uid。
    }
    final uid = 1400000000000 + Random().nextInt(9999999);
    _anonUid = uid;
    _anonAt = DateTime.now();
    return uid;
  }

  /// uid 变换：只旋转低 32 位（左旋 8 位），高位保留。
  /// 主播频道号可超过 2^32，旧版整体截断会把高位丢掉。
  static int _rotlUid(int uid) {
    final low = uid & 0xFFFFFFFF;
    final rotated = ((low << 8) | (low >> 24)) & 0xFFFFFFFF;
    return (uid & ~0xFFFFFFFF) | rotated;
  }

  /// anticode 重签（公式对齐 Focus Live buildAntiCode 的协议事实）：
  /// 签名 uid 用主播频道号 presenterUid（lChannelId），不是观众 uid；
  /// seqId = presenterUid + 当前毫秒；
  /// wsSecret = md5(prefix_calcUid_streamName_md5(seqId|ctype|t)_wsTime)，
  /// prefix 为 fm base64 解码后下划线前段；
  /// t=103（移动页 tars_mobile）为 wap 分支：calcUid 不旋转，
  /// 参数带 uid/uuid；其余分支 calcUid 旋转、参数带 u。
  /// fm 参数原样保留；ctype/t 缺失时按 pc_exe 口径兜底。
  /// [bitRate]（ratio）与 codec=264 只应加在 FLV 线路上。
  String _processAnticode(String antiCode, String streamName, int presenterUid,
      {int bitRate = 0, bool flv = true}) {
    Map<String, String> params;
    try {
      params = Uri.splitQueryString(antiCode);
    } catch (_) {
      params = {};
    }
    final fm = params['fm'] ?? '';
    final wsTime = params['wsTime'] ?? '';
    String tail() =>
        '${flv ? '&codec=264' : ''}${flv && bitRate > 0 ? '&ratio=$bitRate' : ''}';
    if (fm.isEmpty || wsTime.isEmpty) {
      // 没法重签就原样带上（页面下发的 wsSecret 短时内可用）。
      return '$antiCode${tail()}';
    }
    String prefix;
    try {
      var b64 = Uri.decodeComponent(fm)
          .replaceAll('-', '+')
          .replaceAll('_', '/');
      while (b64.length % 4 != 0) {
        b64 += '=';
      }
      prefix = utf8.decode(base64Decode(b64)).split('_').first;
    } catch (_) {
      return '$antiCode${tail()}';
    }
    final ctype = params['ctype'] ?? 'huya_pc_exe';
    final t = int.tryParse(params['t'] ?? '') ?? 0;
    final fs = params['fs'] ?? 'bgct';
    final isWap = t == 103;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final seqId = presenterUid + nowMs;
    final converted = _rotlUid(presenterUid);
    final calcUid = isWap ? presenterUid : converted;
    final ss = _md5('$seqId|$ctype|$t');
    final wsSecret =
        _md5('${prefix}_${calcUid}_${streamName}_${ss}_$wsTime');
    // uuid 由 wsTime（hex 秒）派生，与官方客户端口径一致。
    final wsSec = int.tryParse(wsTime, radix: 16) ?? 0;
    final ct = ((wsSec + Random().nextDouble()) * 1000).toInt();
    final uuid =
        (((ct % 10000000000) + Random().nextDouble()) * 1000 % 0xFFFFFFFF)
            .toInt();
    final query = <String, String>{
      'wsSecret': wsSecret,
      'wsTime': wsTime,
      'seqid': '$seqId',
      'ctype': ctype,
      'ver': '1',
      'fs': fs,
      'fm': Uri.encodeComponent(fm),
      't': '$t',
      if (isWap) 'uid': '$presenterUid',
      if (isWap) 'uuid': '$uuid',
      if (!isWap) 'u': '$converted',
    };
    final base = query.entries.map((e) => '${e.key}=${e.value}').join('&');
    return '$base${tail()}';
  }

  @override
  Future<List<LiveStreamUrl>> playUrls(
      LiveRoomDetail detail, LiveQuality quality) async {
    var d = detail;
    if (_asList(d.data['streamInfo']).isEmpty) {
      d = await roomDetail(detail.room.roomId);
    }
    final lines = [
      for (final e in _asList(d.data['streamInfo'])) _asMap(e),
    ];
    // 优先级高的线路排前（TX/HS 常见 50，AL 为 -1）。
    int priority(Map<String, dynamic> m) {
      final web = _int(m['iWebPriorityRate']);
      final mobile = _int(m['iMobilePriorityRate']);
      return web > mobile ? web : mobile;
    }

    lines.sort((a, b) => priority(b).compareTo(priority(a)));
    final bitRate = _int(quality.data['bitRate']);
    final headers = <String, String>{
      'Referer': 'https://www.huya.com/${detail.room.roomId}',
      'User-Agent': _ua,
    };
    final flv = <LiveStreamUrl>[];
    final hls = <LiveStreamUrl>[];
    final seen = <String>{};
    int? fallbackUid;
    for (final line in lines) {
      final streamName = _str(line['sStreamName']);
      if (streamName.isEmpty) continue;
      // 签名 uid = 主播频道号；缺失时退 streamName 首段，再退匿名 uid。
      var presenterUid = _int(line['lChannelId']);
      if (presenterUid <= 0) presenterUid = _int(line['lPresenterUid']);
      if (presenterUid <= 0) {
        presenterUid = int.tryParse(streamName.split('-').first) ?? 0;
      }
      if (presenterUid <= 0) {
        fallbackUid ??= await _uid();
        presenterUid = fallbackUid;
      }
      final flvBase = _pic(line['sFlvUrl']);
      if (flvBase.isNotEmpty) {
        final suffix = _str(line['sFlvUrlSuffix']).isNotEmpty
            ? _str(line['sFlvUrlSuffix'])
            : 'flv';
        final anti = _processAnticode(
            _str(line['sFlvAntiCode']), streamName, presenterUid,
            bitRate: bitRate, flv: true);
        final url = '$flvBase/$streamName.$suffix?$anti';
        if (seen.add(url)) flv.add(LiveStreamUrl(url, headers: headers));
      }
      // AL 的 HLS 线云端实测全变体 403（CDN 侧死线），不下发，
      // 免得线路列表里混一条必挂的；AL 的 FLV 正常保留。
      final cdnType = _str(line['sCdnType']).toUpperCase();
      final hlsBase = _pic(line['sHlsUrl']);
      if (hlsBase.isNotEmpty && cdnType != 'AL') {
        final suffix = _str(line['sHlsUrlSuffix']).isNotEmpty
            ? _str(line['sHlsUrlSuffix'])
            : 'm3u8';
        final anti = _processAnticode(
            _str(line['sHlsAntiCode']), streamName, presenterUid,
            flv: false);
        final url = '$hlsBase/$streamName.$suffix?$anti';
        if (seen.add(url)) hls.add(LiveStreamUrl(url, headers: headers));
      }
    }
    // FLV 多线路在前，HLS 兜底在后，播放器逐条试。
    return [...flv, ...hls];
  }
}

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;

import '../live_http.dart';
import '../live_models.dart';

/// 斗鱼直播站点。接口/协议事实借鉴 Focus Live 学习笔记 §3.2，代码干净重写。
///
/// 云端实测（2026-12-21）：分类/推荐（allpage）/分区房间（directory/2_）/
/// 搜索/betard 详情/getEncryption+md5 签名链/getH5PlayV1 全部通（error=0）；
/// 游客 rate=0 被降到 rate=4（蓝光4M），multirates 仍含原画，登录后才真正下发。
/// 注意斗鱼 FLV 地址约 5 分钟过期，播放器需支持断流后重新 playUrls 换线。
class DouyuSite extends LiveSite {
  DouyuSite(this.http);

  final LiveHttp http;

  static const _referer = 'https://www.douyu.com/';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  String? _did;
  Map<String, dynamic>? _enc;
  String? _encDid;
  DateTime? _encExpireAt;

  /// 最近一次取流拿到的线路表（roomId -> cdnsWithName），playUrls 复用。
  String _lastCdnRoom = '';
  List<Map<String, dynamic>> _lastCdns = const [];

  @override
  LivePlatform get platform => LivePlatform.douyu;

  // ---------- 基础工具 ----------

  static Map<String, dynamic> _asMap(dynamic v) =>
      v is Map ? v.cast<String, dynamic>() : <String, dynamic>{};

  static List<dynamic> _asList(dynamic v) => v is List ? v : const [];

  static String _str(dynamic v) => v == null ? '' : '$v';

  static int _int(dynamic v) {
    if (v is num) return v.toInt();
    return int.tryParse(_str(v)) ?? 0;
  }

  static String _stripTags(String s) =>
      s.replaceAll(RegExp(r'<[^>]+>'), '').trim();

  static String _md5(String s) =>
      crypto.md5.convert(utf8.encode(s)).toString();

  static String _pic(dynamic v) {
    var s = _str(v).trim();
    if (s.startsWith('//')) s = 'https:$s';
    if (s.startsWith('http://')) s = 'https://${s.substring(7)}';
    return s;
  }

  /// 列表接口 avatar 有时是相对路径 avatar_v3/xxx（无扩展名）。
  static String _avatar(dynamic v) {
    final s = _str(v).trim();
    if (s.isEmpty) return '';
    if (s.startsWith('http') || s.startsWith('//')) return _pic(s);
    final path = s.startsWith('/') ? s.substring(1) : s;
    final suffix = path.contains('.') ? '' : '_middle.jpg';
    return 'https://apic.douyucdn.cn/upload/$path$suffix';
  }

  /// 搜索 hot 是「394.6万」这类字符串，粗解析成数字供排序/展示。
  static int _parseHot(String s) {
    final m = RegExp(r'([\d.]+)\s*(万|亿)?').firstMatch(s);
    if (m == null) return 0;
    final n = double.tryParse(m.group(1) ?? '') ?? 0;
    final unit = m.group(2);
    if (unit == '亿') return (n * 100000000).round();
    if (unit == '万') return (n * 10000).round();
    return n.round();
  }

  String _newDid() {
    final rand = Random.secure();
    final hex = List.generate(
        32, (_) => rand.nextInt(16).toRadixString(16)).join();
    return hex;
  }

  String get _currentDid => _did ??= _newDid();

  // ---------- 房间卡片解析 ----------

  LiveRoom? _roomFromList(Map<String, dynamic> j) {
    final roomId = _str(j['rid']);
    if (roomId.isEmpty || roomId == '0') return null;
    final online = _int(j['ol']);
    return LiveRoom(
      platform: platform,
      roomId: roomId,
      title: _stripTags(_str(j['rn'])),
      cover: _pic(j['rs16'] ?? j['rs1']),
      avatar: _avatar(j['av']),
      nick: _stripTags(_str(j['nn'])),
      watching: online > 0 ? formatWatching(online) : '',
      online: online,
      isLive: true,
      categoryName: _str(j['c2name']),
      data: {
        'uid': _str(j['uid']),
        'cate2Id': _str(j['cid2']),
      },
    );
  }

  List<LiveRoom> _roomsFromList(dynamic list) {
    final rooms = <LiveRoom>[];
    for (final e in _asList(list)) {
      final room = _roomFromList(_asMap(e));
      if (room != null) rooms.add(room);
    }
    return rooms;
  }

  // ---------- LiveSite ----------

  @override
  Future<List<LiveCategory>> categories() async {
    final j = _asMap(await http.getJson('https://m.douyu.com/api/cate/list',
        headers: const {'Referer': 'https://m.douyu.com/'}));
    final data = _asMap(j['data']);
    if (data.isEmpty) throw StateError('斗鱼分类接口无数据');
    final areasByCate1 = <String, List<LiveArea>>{};
    for (final e in _asList(data['cate2Info'])) {
      final c2 = _asMap(e);
      final cate1Id = _str(c2['cate1Id']);
      areasByCate1.putIfAbsent(cate1Id, () => []).add(LiveArea(
            id: _str(c2['cate2Id']),
            name: _str(c2['cate2Name']),
            parentId: cate1Id,
            pic: _pic(c2['pic'] ?? c2['icon']),
          ));
    }
    final result = <LiveCategory>[];
    for (final e in _asList(data['cate1Info'])) {
      final c1 = _asMap(e);
      final id = _str(c1['cate1Id']);
      result.add(LiveCategory(
        id: id,
        name: _str(c1['cate1Name']),
        areas: areasByCate1[id] ?? const [],
      ));
    }
    return result;
  }

  @override
  Future<List<LiveRoom>> recommendRooms(int page) async {
    final j = _asMap(await http.getJson(
        'https://www.douyu.com/japi/weblist/apinc/allpage/6/$page',
        headers: const {'Referer': _referer}));
    if (_int(j['error']) != 0) {
      throw StateError('斗鱼推荐接口错误 ${_int(j['error'])}');
    }
    return _roomsFromList(_asMap(j['data'])['rl']);
  }

  @override
  Future<List<LiveRoom>> categoryRooms(LiveArea area, int page) async {
    // directory/2_{cate2Id}/{page}，一页约 120 间。
    final j = _asMap(await http.getJson(
        'https://www.douyu.com/gapi/rkc/directory/2_${area.id}/$page',
        headers: const {'Referer': _referer}));
    final rl = _asMap(j['data'])['rl'];
    if (rl == null) {
      throw StateError('斗鱼分区房间接口无数据（error=${j['error']}）');
    }
    return _roomsFromList(rl);
  }

  @override
  Future<List<LiveRoom>> searchRooms(String keyword, int page) async {
    final kw = Uri.encodeQueryComponent(keyword);
    final j = _asMap(await http.getJson(
        'https://www.douyu.com/japi/search/api/searchShow'
        '?kw=$kw&page=$page&pageSize=20',
        headers: const {'Referer': _referer}));
    if (_int(j['error']) != 0) {
      throw StateError('斗鱼搜索接口错误 ${_int(j['error'])}');
    }
    final rooms = <LiveRoom>[];
    for (final e in _asList(_asMap(j['data'])['relateShow'])) {
      final s = _asMap(e);
      final roomId = _str(s['rid']);
      if (roomId.isEmpty || roomId == '0') continue;
      final hot = _str(s['hot']);
      rooms.add(LiveRoom(
        platform: platform,
        roomId: roomId,
        title: _stripTags(_str(s['roomName'])),
        cover: _pic(s['roomSrc']),
        avatar: _avatar(s['avatar']),
        nick: _stripTags(_str(s['nickName'])),
        watching: hot,
        online: _parseHot(hot),
        isLive: _int(s['isLive']) == 1,
        categoryName: _str(s['cateName']),
        data: {'cate2Id': _str(s['cid'])},
      ));
    }
    return rooms;
  }

  @override
  Future<LiveRoomDetail> roomDetail(String roomId,
      {bool light = false}) async {
    // betard 本身就是一份请求拿全卡片字段，light 与完整详情同路。
    final j = _asMap(await http.getJson(
        'https://www.douyu.com/betard/$roomId',
        headers: {'Referer': 'https://www.douyu.com/$roomId'}));
    final room = _asMap(j['room']);
    if (room.isEmpty) {
      throw StateError('斗鱼房间不存在或详情接口无数据');
    }
    final realId =
        _str(room['room_id']).isEmpty ? roomId : _str(room['room_id']);
    final avatarMap = _asMap(room['avatar']);
    final detailData = <String, dynamic>{
      'uid': _str(room['owner_uid']),
      'cate2Id': _str(room['cate2_id'] ?? room['cate_id']),
      'videoLoop': _int(room['videoLoop']),
    };
    return LiveRoomDetail(
      room: LiveRoom(
        platform: platform,
        roomId: realId,
        title: _stripTags(_str(room['room_name'])),
        // room_pic 是 avif，coverSrc 是 jpg，优先 jpg 保证图片组件能解。
        cover: _pic(room['coverSrc'] ?? room['room_pic']),
        avatar: _avatar(room['owner_avatar'] ?? avatarMap['middle']),
        nick: _stripTags(
            _str(room['owner_name'] ?? room['nickname'])),
        // betard 不带人气数字，watching/online 留空，由列表卡片补。
        isLive: _int(room['show_status']) == 1,
        categoryName: _str(room['second_lvl_name']),
        data: detailData,
      ),
      intro: _stripTags(_str(room['show_details'])),
      data: detailData,
    );
  }

  // ---------- 取流签名 ----------

  /// getEncryption 描述符：按 did 缓存，到 expire_at 前 30s 失效；
  /// expire_at 解析不了时按 5 分钟缓存。
  Future<Map<String, dynamic>> _encryption(String did,
      {bool forceRefresh = false}) async {
    final cached = _enc;
    final expireAt = _encExpireAt;
    if (!forceRefresh &&
        cached != null &&
        _encDid == did &&
        expireAt != null &&
        DateTime.now().isBefore(expireAt)) {
      return cached;
    }
    final j = _asMap(await http.getJson(
        'https://www.douyu.com/wgapi/livenc/liveweb/websec/getEncryption'
        '?did=$did',
        headers: const {'Referer': _referer}));
    if (_int(j['error']) != 0) {
      throw StateError('斗鱼加密描述符接口错误 ${_int(j['error'])}');
    }
    final data = _asMap(j['data']);
    if (data.isEmpty) throw StateError('斗鱼加密描述符为空');
    _enc = data;
    _encDid = did;
    final expireSec = _int(data['expire_at']);
    _encExpireAt = expireSec > 0
        ? DateTime.fromMillisecondsSinceEpoch(expireSec * 1000)
            .subtract(const Duration(seconds: 30))
        : DateTime.now().add(const Duration(minutes: 5));
    return data;
  }

  /// 一次取流尝试：签名链 = rand_str 迭代 md5(secret+key) 共 enc_time 次，
  /// auth = md5(secret+key+roomId+tt)。成功返回 data，失败抛错。
  Future<Map<String, dynamic>> _playOnce(
      String roomId, String rate, String cdn, String did) async {
    final enc = await _encryption(did);
    final key = _str(enc['key']);
    var secret = _str(enc['rand_str']);
    var encTime = _int(enc['enc_time']);
    if (encTime < 0) encTime = 0;
    if (encTime > 100) encTime = 100;
    for (var i = 0; i < encTime; i++) {
      secret = _md5('$secret$key');
    }
    final tt = '${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
    final auth = _md5('$secret$key$roomId$tt');
    final j = _asMap(await http.postFormJson(
      'https://www.douyu.com/lapi/live/getH5PlayV1/$roomId',
      {
        'cdn': cdn,
        'did': did,
        'rate': rate,
        'hevc': '0',
        'fa': '0',
        'ive': '0',
        'ver': 'Douyu_new',
        'tt': tt,
        'auth': auth,
        'enc_data': _str(enc['enc_data']),
      },
      headers: {'Referer': 'https://www.douyu.com/$roomId'},
    ));
    final data = _asMap(j['data']);
    if (_int(j['error']) != 0 || _str(data['rtmp_live']).isEmpty) {
      throw StateError(
          '斗鱼取流失败 error=${j['error']} ${_str(j['msg'])}');
    }
    _rememberCdns(roomId, data);
    return data;
  }

  void _rememberCdns(String roomId, Map<String, dynamic> data) {
    final cdns = <Map<String, dynamic>>[
      for (final e in _asList(data['cdnsWithName'])) _asMap(e),
    ];
    if (cdns.isNotEmpty) {
      _lastCdnRoom = roomId;
      _lastCdns = cdns;
    }
  }

  /// 取流带游客兜底：正常尝试失败后，换新 did 重试；
  /// 再失败则临时摘掉 cookie 罐（失效登录 cookie 常是被拒原因）以游客身份重试，
  /// 结束后恢复 cookie。成功的 did 记为当前 did 复用。
  Future<Map<String, dynamic>> _fetchPlay(String roomId, String rate,
      {String cdn = ''}) async {
    Object? lastError;
    try {
      return await _playOnce(roomId, rate, cdn, _currentDid);
    } catch (e) {
      lastError = e;
    }
    // 换 did（描述符随 did 失效，强制刷新）。
    final freshDid = _newDid();
    _enc = null;
    _encDid = null;
    try {
      final data = await _playOnce(roomId, rate, cdn, freshDid);
      _did = freshDid;
      return data;
    } catch (e) {
      lastError = e;
    }
    // 游客兜底：摘 cookie + 再换 did。
    final savedCookies = Map<String, String>.of(http.cookies);
    http.cookies.clear();
    final guestDid = _newDid();
    _enc = null;
    _encDid = null;
    try {
      final data = await _playOnce(roomId, rate, cdn, guestDid);
      _did = guestDid;
      return data;
    } catch (e) {
      lastError = e;
      rethrow;
    } finally {
      http.cookies
        ..clear()
        ..addAll(savedCookies);
      if (lastError != null && _did != guestDid) {
        // 全失败时不保留游客 did，下次重新走正常路。
        _enc = null;
        _encDid = null;
      }
    }
  }

  String _streamUrlOf(Map<String, dynamic> data) {
    final live = _str(data['rtmp_live']);
    if (live.startsWith('http://') || live.startsWith('https://')) {
      return live;
    }
    final base = _str(data['rtmp_url']);
    if (base.isEmpty) return '';
    return live.startsWith('/') ? '$base$live' : '$base/$live';
  }

  @override
  Future<List<LiveQuality>> playQualities(LiveRoomDetail detail) async {
    if (!detail.room.isLive) return const [];
    // rate=-1 一次拿全档 multirates + 线路 cdnsWithName。
    final data = await _fetchPlay(detail.room.roomId, '-1');
    final rates = <Map<String, dynamic>>[
      for (final e in _asList(data['multirates'])) _asMap(e),
    ];
    // rate 码非数值序（0 原画/4·8 蓝光/3 超清/2 高清），按码率 bit 降序排。
    rates.sort((a, b) => _int(b['bit']).compareTo(_int(a['bit'])));
    final seen = <int>{};
    final qualities = <LiveQuality>[];
    for (final r in rates) {
      final rate = _int(r['rate']);
      if (!seen.add(rate)) continue;
      final name = _str(r['name']).isEmpty ? '档位$rate' : _str(r['name']);
      qualities.add(LiveQuality(name: name, data: {'rate': rate}));
    }
    if (qualities.isEmpty) {
      return const [
        LiveQuality(name: '原画', data: {'rate': 0}),
        LiveQuality(name: '蓝光', data: {'rate': 4}),
        LiveQuality(name: '超清', data: {'rate': 3}),
        LiveQuality(name: '高清', data: {'rate': 2}),
      ];
    }
    return qualities;
  }

  @override
  Future<List<LiveStreamUrl>> playUrls(
      LiveRoomDetail detail, LiveQuality quality) async {
    final roomId = detail.room.roomId;
    final rate = quality.data.containsKey('rate')
        ? '${_int(quality.data['rate'])}'
        : '-1';
    final headers = <String, String>{
      'Referer': 'https://www.douyu.com/$roomId',
      'User-Agent': _ua,
    };
    final seen = <String>{};
    final urls = <LiveStreamUrl>[];
    void addUrl(Map<String, dynamic> data) {
      final url = _streamUrlOf(data);
      if (url.isNotEmpty && seen.add(url)) {
        urls.add(LiveStreamUrl(url, headers: headers));
      }
    }

    // 第一发不指定 cdn（默认线路，同时刷新 cdnsWithName），带游客兜底。
    final first = await _fetchPlay(roomId, rate);
    addUrl(first);

    var cdns = _lastCdnRoom == roomId ? _lastCdns : const <Map<String, dynamic>>[];
    if (cdns.isEmpty) {
      cdns = <Map<String, dynamic>>[
        for (final e in _asList(first['cdnsWithName'])) _asMap(e),
      ];
    }
    // scdn 线路排最后，其余保持接口顺序。
    final ordered = <Map<String, dynamic>>[
      for (final c in cdns)
        if (!_str(c['cdn']).contains('scdn')) c,
      for (final c in cdns)
        if (_str(c['cdn']).contains('scdn')) c,
    ];
    for (final c in ordered) {
      if (urls.length >= 6) break;
      final cdn = _str(c['cdn']);
      if (cdn.isEmpty) continue;
      try {
        // 后续线路用已验证可用的 did 单发，不再走兜底重试，避免请求爆炸。
        addUrl(await _playOnce(roomId, rate, cdn, _currentDid));
      } catch (_) {
        // 单条线路失败不影响已有线路。
      }
    }
    if (urls.isEmpty) {
      throw StateError('斗鱼未取到播放地址（可能未开播或被风控）');
    }
    return urls;
  }
}

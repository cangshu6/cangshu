import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'live_models.dart';

/// 直播外观设置（只作用直播子软件）：主题模式 / 主色 / 背景壁纸 /
/// 字体与字号，存 store.json 的 'appearance' 键；背景与字体文件
/// 分别物理存 live/backgrounds/ 与 live/fonts/。
class LiveAppearance {
  /// 'system' / 'light' / 'dark'。
  String themeMode = 'system';

  /// 主色 ARGB，0 = 默认（跟随全局主题主色）。
  int seedColor = 0;

  /// 'none' / 'image' / 'video'。
  String bgType = 'none';

  /// 背景文件名（live/backgrounds/ 下，仅文件名不带路径）。
  String bgFile = '';

  /// 背景模糊强度 0..30。
  double bgBlur = 0;

  /// 已启用字体 family 名（空 = 默认字体）与文件名（live/fonts/ 下）。
  String fontName = '';
  String fontFile = '';

  /// 字号缩放 0.85..1.3。
  double fontScale = 1.0;

  static String _baseName(Object? value) =>
      '${value ?? ''}'.replaceAll('\\', '/').split('/').last.trim();

  /// 校验/钳制各字段，旧数据或手改坏值降级为默认值不崩。
  void normalize() {
    if (themeMode != 'light' && themeMode != 'dark') themeMode = 'system';
    if (bgType != 'image' && bgType != 'video') bgType = 'none';
    bgFile = _baseName(bgFile);
    fontFile = _baseName(fontFile);
    fontName = fontName.trim();
    if (bgType == 'none') bgFile = '';
    if (bgFile.isEmpty) bgType = 'none';
    if (fontFile.isEmpty) fontName = '';
    if (!bgBlur.isFinite) bgBlur = 0;
    bgBlur = bgBlur.clamp(0, 30).toDouble();
    if (!fontScale.isFinite) fontScale = 1.0;
    fontScale = fontScale.clamp(0.85, 1.3).toDouble();
  }

  static LiveAppearance fromJson(Object? raw) {
    final a = LiveAppearance();
    if (raw is Map) {
      a.themeMode = '${raw['themeMode'] ?? 'system'}';
      a.seedColor = (raw['seedColor'] as num?)?.toInt() ?? 0;
      a.bgType = '${raw['bgType'] ?? 'none'}';
      a.bgFile = '${raw['bgFile'] ?? ''}';
      a.bgBlur = (raw['bgBlur'] as num?)?.toDouble() ?? 0;
      a.fontName = '${raw['fontName'] ?? ''}';
      a.fontFile = '${raw['fontFile'] ?? ''}';
      a.fontScale = (raw['fontScale'] as num?)?.toDouble() ?? 1.0;
    }
    a.normalize();
    return a;
  }

  Map<String, dynamic> toJson() => {
    'themeMode': themeMode,
    'seedColor': seedColor,
    'bgType': bgType,
    'bgFile': bgFile,
    'bgBlur': bgBlur,
    'fontName': fontName,
    'fontFile': fontFile,
    'fontScale': fontScale,
  };
}

/// 遮挡块 1/2 状态：归一化坐标（相对视频区 0..1）。
/// hao 定案：只在当前播放页会话内有效——退出直播间返回列表即
/// 全部关闭、位置大小还原默认，再进同一个房间也是初始状态。
/// 不持久化、不按房间记，状态只活在播放页 State 里。
class LiveMask {
  LiveMask({
    this.enabled = false,
    required this.x,
    required this.y,
    this.w = defaultW,
    this.h = defaultH,
  });

  /// 默认尺寸：宽 40% / 高 22%，偏方形（照 Focus Live 实录：
  /// 竖屏全屏时约占屏宽四成、屏高两成多，两块纵向错开叠在中下部）。
  static const defaultW = 0.40;
  static const defaultH = 0.22;

  bool enabled;
  double x;
  double y;
  double w;
  double h;

  /// 只保留两块（hao 定案：移除原遮挡块 1，原 2/3 改名 1/2，
  /// 默认位置沿用原 2/3 的 y 错开）。
  static List<LiveMask> defaults() => [
    LiveMask(x: 0.30, y: 0.39),
    LiveMask(x: 0.30, y: 0.68),
  ];
}

/// 仓鼠直播本地数据：关注 / 历史 / 各平台 cookie，物理存 live/ 目录，
/// 与影视/漫画/音乐/小说完全分开。
/// 遮挡块不进这里：只在播放页会话内有效，退出直播间即还原。
class LiveStore extends ChangeNotifier {
  LiveStore._(this.rootDir);

  final Directory rootDir;
  final List<LiveRoom> favorites = [];
  final List<LiveRoom> history = [];
  final Map<String, Map<String, String>> cookies = {};
  LiveAppearance appearance = LiveAppearance();

  /// 导入字体目录 live/fonts/、背景壁纸目录 live/backgrounds/。
  Directory get fontsDir => Directory('${rootDir.path}/fonts');
  Directory get backgroundsDir => Directory('${rootDir.path}/backgrounds');

  File get _file => File('${rootDir.path}/store.json');

  static Future<LiveStore> load() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/live');
    await dir.create(recursive: true);
    final store = LiveStore._(dir);
    try {
      if (await store._file.exists()) {
        final j = jsonDecode(await store._file.readAsString());
        if (j is Map) {
          for (final e in (j['favorites'] as List? ?? const [])) {
            if (e is Map) {
              final r = LiveRoom.fromJson(e.cast<String, dynamic>());
              if (r != null) store.favorites.add(r);
            }
          }
          for (final e in (j['history'] as List? ?? const [])) {
            if (e is Map) {
              final r = LiveRoom.fromJson(e.cast<String, dynamic>());
              if (r != null) store.history.add(r);
            }
          }
          final ck = j['cookies'];
          if (ck is Map) {
            ck.forEach((k, v) {
              if (v is Map) {
                store.cookies['$k'] = v.map((a, b) => MapEntry('$a', '$b'));
              }
            });
          }
          // 旧 store.json 无 appearance 时走默认值。
          store.appearance = LiveAppearance.fromJson(j['appearance']);
        }
      }
    } catch (_) {
      // 损坏的 store 不阻断启动；下次保存覆盖。
    }
    return store;
  }

  /// 落盘串行化：外观滑杆连发 updateAppearance 时不并发写同一 tmp。
  Future<void> _saveChain = Future.value();

  Future<void> _save() {
    _saveChain = _saveChain.then((_) => _saveNow());
    return _saveChain;
  }

  Future<void> _saveNow() async {
    try {
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(jsonEncode({
        'favorites': favorites.map((e) => e.toJson()).toList(),
        'history': history.map((e) => e.toJson()).toList(),
        'cookies': cookies,
        'appearance': appearance.toJson(),
      }), flush: true);
      await tmp.rename(_file.path);
    } catch (_) {}
  }

  bool isFavorite(LiveRoom room) => favorites.any((e) => e.key == room.key);

  /// 占位标题（详情未加载完就关注/直达房间时存下的），合并时视为无标题。
  static bool isPlaceholderTitle(LiveRoom room) {
    final title = room.title.trim();
    return title.isEmpty ||
        title == '直播间' ||
        title == '${room.platform.label}房间 ${room.roomId}';
  }

  /// 核心字段是否缺失（封面/标题/主播名/分区），缺则需详情接口补全。
  static bool roomNeedsDetail(LiveRoom room) =>
      room.cover.isEmpty ||
      room.nick.isEmpty ||
      room.categoryName.isEmpty ||
      isPlaceholderTitle(room);

  /// 合并两份房间数据：[fresh] 的非空字段优先，空字段保留 [base]，
  /// 绝不让详情接口的稀疏返回（light 详情常只有开播状态）把已有
  /// 封面/标题/主播名冲成空。开播状态以 [fresh] 为准。
  static LiveRoom mergeRoom(LiveRoom base, LiveRoom fresh) {
    String pick(String a, String b) => b.trim().isNotEmpty ? b : a;
    return LiveRoom(
      platform: base.platform,
      roomId: base.roomId,
      title: isPlaceholderTitle(fresh) ? base.title : fresh.title,
      cover: pick(base.cover, fresh.cover),
      avatar: pick(base.avatar, fresh.avatar),
      nick: pick(base.nick, fresh.nick),
      watching: pick(base.watching, fresh.watching),
      online: fresh.online > 0 ? fresh.online : base.online,
      isLive: fresh.isLive,
      categoryName: pick(base.categoryName, fresh.categoryName),
      followers: fresh.followers ?? base.followers,
      followersText: pick(base.followersText, fresh.followersText),
      heat: fresh.heat ?? base.heat,
      heatText: pick(base.heatText, fresh.heatText),
      startTime: fresh.startTime ?? base.startTime,
      liveDurationText: pick(base.liveDurationText, fresh.liveDurationText),
      data: fresh.data.isNotEmpty ? fresh.data : base.data,
    );
  }

  Future<void> toggleFavorite(LiveRoom room) async {
    if (isFavorite(room)) {
      favorites.removeWhere((e) => e.key == room.key);
    } else {
      // 关注时存全字段：入参可能是详情未加载完的占位 room，
      // 历史里有同房间的详情记录时先合并补齐再存。
      var merged = room;
      for (final h in history) {
        if (h.key == room.key) {
          merged = mergeRoom(h, room);
          break;
        }
      }
      favorites.insert(0, merged);
    }
    notifyListeners();
    await _save();
  }

  /// 关注页刷新回写：逐条与现有记录合并（空字段不覆盖），
  /// 开播排前面，落盘。旧关注记录缺字段靠这里补全。
  Future<void> applyFavoriteUpdates(Map<String, LiveRoom> updates) async {
    for (var i = 0; i < favorites.length; i++) {
      final fresh = updates[favorites[i].key];
      if (fresh != null) favorites[i] = mergeRoom(favorites[i], fresh);
    }
    favorites.sort((a, b) {
      if (a.isLive != b.isLive) return a.isLive ? -1 : 1;
      return b.online.compareTo(a.online);
    });
    notifyListeners();
    await _save();
  }

  Future<void> addHistory(LiveRoom room) async {
    // 历史存详情全字段；同房间已关注时顺带把关注记录补全回写。
    var merged = room;
    for (final h in history) {
      if (h.key == room.key) {
        merged = mergeRoom(h, room);
        break;
      }
    }
    history.removeWhere((e) => e.key == room.key);
    history.insert(0, merged);
    if (history.length > 100) history.removeRange(100, history.length);
    for (var i = 0; i < favorites.length; i++) {
      if (favorites[i].key == room.key) {
        favorites[i] = mergeRoom(favorites[i], room);
      }
    }
    notifyListeners();
    await _save();
  }

  Future<void> clearHistory() async {
    history.clear();
    notifyListeners();
    await _save();
  }

  Map<String, String> cookiesFor(LivePlatform p) =>
      cookies.putIfAbsent(p.id, () => {});

  Future<void> persistCookies() => _save();

  /// 修改外观设置：原地改字段后校验、通知界面实时生效并落盘。
  Future<void> updateAppearance(void Function(LiveAppearance) mutate) async {
    mutate(appearance);
    appearance.normalize();
    notifyListeners();
    await _save();
  }

  /// 手动填入 cookie 字符串（k=v; k2=v2），登录入口用。
  Future<void> setCookieString(LivePlatform p, String raw) async {
    final map = cookiesFor(p);
    map.clear();
    for (final part in raw.split(';')) {
      final i = part.indexOf('=');
      if (i > 0) map[part.substring(0, i).trim()] = part.substring(i + 1).trim();
    }
    notifyListeners();
    await _save();
  }

  /// 各平台「已登录」的标志 cookie 名（任一非空即视为已登录）。
  /// 只是本地状态判断，不向平台校验；cookie 过期后仍显示已登录，
  /// 重新网页登录即可刷新。
  static const Map<LivePlatform, List<String>> loginCookieNames = {
    LivePlatform.bilibili: ['SESSDATA', 'DedeUserID'],
    LivePlatform.douyu: ['acf_auth'],
    LivePlatform.huya: ['yyuid', 'udb_uid', 'udb_biztoken'],
    LivePlatform.douyin: ['sessionid', 'sessionid_ss', 'sid_tt'],
    LivePlatform.kuaishou: [
      'kuaishou.server.webday7_st',
      'kuaishou.live.bfb1s',
      'userId',
    ],
  };

  static bool hasLoginCookie(
    LivePlatform p,
    Map<String, String> cookies,
  ) => (loginCookieNames[p] ?? const []).any(
    (name) => (cookies[name] ?? '').trim().isNotEmpty,
  );

  bool isLoggedIn(LivePlatform p) => hasLoginCookie(p, cookiesFor(p));

  /// 网页登录回读的 cookie 合并写入（同名覆盖、其余保留）。
  /// 原地修改 map：站点 LiveHttp 与 store 共享同一引用，立即生效。
  /// 只存本机 live/store.json，不外传。
  Future<void> mergeCookies(
    LivePlatform p,
    Map<String, String> values,
  ) async {
    final map = cookiesFor(p);
    values.forEach((name, value) {
      final key = name.trim();
      if (key.isNotEmpty && value.isNotEmpty) map[key] = value;
    });
    notifyListeners();
    await _save();
  }

  /// 退出登录：清掉该平台全部本地 cookie（原地清，站点立即回游客）。
  Future<void> clearCookies(LivePlatform p) async {
    cookiesFor(p).clear();
    notifyListeners();
    await _save();
  }
}

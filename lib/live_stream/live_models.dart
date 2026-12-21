/// 仓鼠直播数据模型。接口划分借鉴 Focus Live 的 LiveSite 设计，
/// 代码为仓鼠自有实现（AGPL 项目只借鉴接口/协议事实，不复制代码）。
enum LivePlatform { bilibili, douyu, huya, douyin, kuaishou }

extension LivePlatformX on LivePlatform {
  String get id => name;
  String get label => switch (this) {
        LivePlatform.bilibili => 'B站',
        LivePlatform.douyu => '斗鱼',
        LivePlatform.huya => '虎牙',
        LivePlatform.douyin => '抖音',
        LivePlatform.kuaishou => '快手',
      };
  static LivePlatform? fromId(String id) {
    for (final p in LivePlatform.values) {
      if (p.name == id) return p;
    }
    return null;
  }
}

class LiveArea {
  const LiveArea({required this.id, required this.name, this.parentId = '', this.pic = ''});
  final String id;
  final String name;
  final String parentId;
  final String pic;
}

class LiveCategory {
  const LiveCategory({required this.id, required this.name, this.areas = const []});
  final String id;
  final String name;
  final List<LiveArea> areas;
}

class LiveRoom {
  const LiveRoom({
    required this.platform,
    required this.roomId,
    required this.title,
    this.cover = '',
    this.avatar = '',
    this.nick = '',
    this.watching = '',
    this.online = 0,
    this.isLive = true,
    this.categoryName = '',
    this.followers,
    this.followersText = '',
    this.heat,
    this.heatText = '',
    this.startTime,
    this.liveDurationText = '',
    this.data = const {},
  });
  final LivePlatform platform;
  final String roomId;
  final String title;
  final String cover;
  final String avatar;
  final String nick;
  final String watching;
  final int online;
  final bool isLive;
  final String categoryName;

  /// 粉丝数（数值）。站点拿不到时留 null，UI 不显示粉丝 chip；
  /// 只有平台格式化文本时填 [followersText]（如「12.3万」），UI 优先用文本。
  final int? followers;
  final String followersText;

  /// 热度值（与 [online]/[watching] 的人气区分，平台有独立热度才填）。
  /// 拿不到留 null / 空串，UI 防御式不显示。
  final int? heat;
  final String heatText;

  /// 开播时间。UI 据此实时算「已开播时长」；站点只有时长文本
  /// （如「已开播2小时」）时填 [liveDurationText] 兜底。两者都无则不显示。
  final DateTime? startTime;
  final String liveDurationText;
  final Map<String, dynamic> data;

  String get key => '${platform.id}:$roomId';

  // 注：followers/heat/startTime 传 null 表示保持原值（不能用 copyWith 清空，
  // 站点填充走构造函数即可）。
  LiveRoom copyWith({String? title, String? cover, String? avatar, String? nick,
      String? watching, int? online, bool? isLive, String? categoryName,
      int? followers, String? followersText, int? heat, String? heatText,
      DateTime? startTime, String? liveDurationText,
      Map<String, dynamic>? data}) =>
      LiveRoom(
        platform: platform, roomId: roomId,
        title: title ?? this.title, cover: cover ?? this.cover,
        avatar: avatar ?? this.avatar, nick: nick ?? this.nick,
        watching: watching ?? this.watching, online: online ?? this.online,
        isLive: isLive ?? this.isLive,
        categoryName: categoryName ?? this.categoryName,
        followers: followers ?? this.followers,
        followersText: followersText ?? this.followersText,
        heat: heat ?? this.heat, heatText: heatText ?? this.heatText,
        startTime: startTime ?? this.startTime,
        liveDurationText: liveDurationText ?? this.liveDurationText,
        data: data ?? this.data,
      );

  Map<String, dynamic> toJson() => {
        'platform': platform.id, 'roomId': roomId, 'title': title,
        'cover': cover, 'avatar': avatar, 'nick': nick,
        'watching': watching, 'online': online, 'isLive': isLive,
        'categoryName': categoryName,
        if (followers != null) 'followers': followers,
        if (followersText.isNotEmpty) 'followersText': followersText,
        if (heat != null) 'heat': heat,
        if (heatText.isNotEmpty) 'heatText': heatText,
        if (startTime != null)
          'startTimeMs': startTime!.millisecondsSinceEpoch,
        if (liveDurationText.isNotEmpty)
          'liveDurationText': liveDurationText,
      };

  static LiveRoom? fromJson(Map<String, dynamic> j) {
    final p = LivePlatformX.fromId('${j['platform'] ?? ''}');
    final roomId = '${j['roomId'] ?? ''}';
    if (p == null || roomId.isEmpty) return null;
    return LiveRoom(
      platform: p, roomId: roomId, title: '${j['title'] ?? ''}',
      cover: '${j['cover'] ?? ''}', avatar: '${j['avatar'] ?? ''}',
      nick: '${j['nick'] ?? ''}', watching: '${j['watching'] ?? ''}',
      online: (j['online'] as num?)?.toInt() ?? 0,
      isLive: j['isLive'] != false,
      categoryName: '${j['categoryName'] ?? ''}',
      followers: (j['followers'] as num?)?.toInt(),
      followersText: '${j['followersText'] ?? ''}',
      heat: (j['heat'] as num?)?.toInt(),
      heatText: '${j['heatText'] ?? ''}',
      startTime: (j['startTimeMs'] as num?) == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              (j['startTimeMs'] as num).toInt()),
      liveDurationText: '${j['liveDurationText'] ?? ''}',
    );
  }
}

class LiveRoomDetail {
  const LiveRoomDetail({
    required this.room,
    this.intro = '',
    this.tags = const [],
    this.data = const {},
  });
  final LiveRoom room;

  /// 直播间简介（信息页简介卡；空则显示「暂无简介」）。
  final String intro;

  /// 直播间标签（可选，信息页 chips 追加显示；无则不显示）。
  final List<String> tags;
  final Map<String, dynamic> data;
}

class LiveQuality {
  const LiveQuality({required this.name, this.data = const {}});
  final String name;
  final Map<String, dynamic> data;
}

class LiveStreamUrl {
  const LiveStreamUrl(this.url, {this.headers = const {}});
  final String url;
  final Map<String, String> headers;
}

/// 每平台一个站点实现。UI 只认此接口。
abstract class LiveSite {
  LivePlatform get platform;
  Future<List<LiveCategory>> categories();
  Future<List<LiveRoom>> recommendRooms(int page);
  Future<List<LiveRoom>> categoryRooms(LiveArea area, int page);
  Future<List<LiveRoom>> searchRooms(String keyword, int page);
  Future<LiveRoomDetail> roomDetail(String roomId, {bool light = false});
  Future<List<LiveQuality>> playQualities(LiveRoomDetail detail);
  Future<List<LiveStreamUrl>> playUrls(LiveRoomDetail detail, LiveQuality quality);
}

String formatWatching(num n) {
  if (n >= 100000000) return '${_trimZero(n / 100000000)}亿';
  if (n >= 10000) return '${_trimZero(n / 10000)}万';
  return '${n.toInt()}';
}

String _trimZero(double v) {
  final s = v.toStringAsFixed(1);
  return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

/// 「已开播」时长文本：不足 1 小时显示分钟，超过显示「X小时Y分」，
/// 超过 1 天显示「X天Y小时」。startTime 在未来/无效时返回空串。
String formatLiveDuration(DateTime startTime, {DateTime? now}) {
  final diff = (now ?? DateTime.now()).difference(startTime);
  if (diff.isNegative) return '';
  final minutes = diff.inMinutes;
  if (minutes < 1) return '刚刚开播';
  if (minutes < 60) return '$minutes分钟';
  final hours = diff.inHours;
  if (hours < 24) {
    final rest = minutes % 60;
    return rest == 0 ? '$hours小时' : '$hours小时$rest分';
  }
  final days = diff.inDays;
  final restHours = hours % 24;
  return restHours == 0 ? '$days天' : '$days天$restHours小时';
}

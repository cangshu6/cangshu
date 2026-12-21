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
  final Map<String, dynamic> data;

  String get key => '${platform.id}:$roomId';

  LiveRoom copyWith({String? title, String? cover, String? avatar, String? nick,
      String? watching, int? online, bool? isLive, String? categoryName,
      Map<String, dynamic>? data}) =>
      LiveRoom(
        platform: platform, roomId: roomId,
        title: title ?? this.title, cover: cover ?? this.cover,
        avatar: avatar ?? this.avatar, nick: nick ?? this.nick,
        watching: watching ?? this.watching, online: online ?? this.online,
        isLive: isLive ?? this.isLive,
        categoryName: categoryName ?? this.categoryName,
        data: data ?? this.data,
      );

  Map<String, dynamic> toJson() => {
        'platform': platform.id, 'roomId': roomId, 'title': title,
        'cover': cover, 'avatar': avatar, 'nick': nick,
        'watching': watching, 'online': online, 'isLive': isLive,
        'categoryName': categoryName,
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
    );
  }
}

class LiveRoomDetail {
  const LiveRoomDetail({required this.room, this.intro = '', this.data = const {}});
  final LiveRoom room;
  final String intro;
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
  if (n >= 10000) return '${(n / 10000).toStringAsFixed(1)}万';
  return '${n.toInt()}';
}

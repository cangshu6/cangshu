/// 仓鼠电视数据模型：直播源（M3U/TXT 导入）与频道。
/// 零内置源，全部由用户导入，存 tv/ 物理分开（见 tv_store.dart）。
class TvChannel {
  const TvChannel({
    required this.name,
    required this.url,
    this.group = '未分组',
    this.logo = '',
    this.tvgId = '',
    this.tvgName = '',
    this.headers = const {},
  });

  /// 台名（M3U #EXTINF 逗号后 / TXT 逗号前）。
  final String name;

  /// 播放地址（HLS/FLV 等，media_kit 直播）。
  final String url;

  /// 分类（M3U group-title / TXT #genre#），无分类为「未分组」。
  final String group;

  /// 台标地址（M3U tvg-logo），可空。
  final String logo;

  /// EPG 匹配 id（M3U tvg-id），可空。
  final String tvgId;

  /// EPG 匹配名（M3U tvg-name），可空；匹配时优先于台名。
  final String tvgName;

  /// 播放请求头（#EXTVLCOPT / 地址后 |User-Agent=… 管道写法解析而来）。
  final Map<String, String> headers;

  /// 频道唯一键（同名多线路靠地址区分），记上次观看用。
  String get key => '$name\n$url';

  Map<String, dynamic> toJson() => {
        'name': name,
        'url': url,
        'group': group,
        'logo': logo,
        'tvgId': tvgId,
        'tvgName': tvgName,
        if (headers.isNotEmpty) 'headers': headers,
      };

  static TvChannel? fromJson(dynamic v) {
    if (v is! Map) return null;
    final name = '${v['name'] ?? ''}'.trim();
    final url = '${v['url'] ?? ''}'.trim();
    if (name.isEmpty || url.isEmpty) return null;
    final rawHeaders = v['headers'];
    return TvChannel(
      name: name,
      url: url,
      group: '${v['group'] ?? ''}'.trim().isEmpty
          ? '未分组'
          : '${v['group']}'.trim(),
      logo: '${v['logo'] ?? ''}'.trim(),
      tvgId: '${v['tvgId'] ?? ''}'.trim(),
      tvgName: '${v['tvgName'] ?? ''}'.trim(),
      headers: rawHeaders is Map
          ? rawHeaders.map((k, value) => MapEntry('$k', '$value'))
          : const {},
    );
  }
}

/// 一个导入的直播源。频道列表本身不进 store.json（可能上万台），
/// 单独存 tv/channels/<id>.json，store.json 只留这里的元数据。
class TvSource {
  const TvSource({
    required this.id,
    required this.name,
    required this.url,
    required this.epgUrl,
    required this.channelCount,
    required this.updatedAt,
    required this.fromFile,
  });

  final String id;
  final String name;

  /// 订阅地址；本地文件导入为空串（不可刷新，只能删了重导）。
  final String url;

  /// EPG（XMLTV）地址，来自 M3U 头 x-tvg-url，可空（无节目单）。
  final String epgUrl;

  final int channelCount;

  /// 上次导入/刷新时间（毫秒时间戳）。
  final int updatedAt;

  final bool fromFile;

  TvSource copyWith({
    String? name,
    String? epgUrl,
    int? channelCount,
    int? updatedAt,
  }) =>
      TvSource(
        id: id,
        name: name ?? this.name,
        url: url,
        epgUrl: epgUrl ?? this.epgUrl,
        channelCount: channelCount ?? this.channelCount,
        updatedAt: updatedAt ?? this.updatedAt,
        fromFile: fromFile,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'epgUrl': epgUrl,
        'channelCount': channelCount,
        'updatedAt': updatedAt,
        'fromFile': fromFile,
      };

  static TvSource? fromJson(dynamic v) {
    if (v is! Map) return null;
    final id = '${v['id'] ?? ''}'.trim();
    if (id.isEmpty) return null;
    return TvSource(
      id: id,
      name: '${v['name'] ?? ''}'.trim().isEmpty
          ? '未命名直播源'
          : '${v['name']}'.trim(),
      url: '${v['url'] ?? ''}'.trim(),
      epgUrl: '${v['epgUrl'] ?? ''}'.trim(),
      channelCount: (v['channelCount'] as num?)?.toInt() ?? 0,
      updatedAt: (v['updatedAt'] as num?)?.toInt() ?? 0,
      fromFile: v['fromFile'] == true,
    );
  }
}

/// 仓鼠音乐数据模型。歌曲字段按 LX Music 自定义源的 musicInfo 规范组装，
/// 播放时原样喂给音源脚本取 musicUrl。
library;

/// 音质档（LX 规范名）。酷狗 catalog 只给到 flac，脚本声明更高档时
/// 按用户选择传给脚本，失败自动降档。
const musicQualities = <String>[
  '128k',
  '320k',
  'flac',
  'flac24bit',
  'hires',
  'atmos',
  'master',
];

String qualityLabel(String quality) => switch (quality) {
  '128k' => '标准 128k',
  '320k' => '高品质 320k',
  'flac' => '无损 FLAC',
  'flac24bit' => 'Hi-Res 24bit',
  'hires' => 'Hi-Res',
  'atmos' => '全景声',
  'master' => '母带',
  _ => quality,
};

class MusicSong {
  const MusicSong({
    required this.id,
    required this.name,
    required this.singer,
    this.albumName = '',
    this.albumId = '',
    this.durationSeconds = 0,
    this.coverUrl = '',
    this.source = 'kg',
    this.hash = '',
    this.hash320 = '',
    this.hashFlac = '',
    this.albumAudioId = '',
    this.localPath = '',
    this.types = const {},
    this.platformId = '',
    this.mediaMid = '',
  });

  /// 本地唯一键：kg:<hash> 或 local:<path>。
  final String id;
  final String name;
  final String singer;
  final String albumName;
  final String albumId;
  final int durationSeconds;
  final String coverUrl;

  /// LX 平台代号：kg 酷狗 / kw 酷我 / tx QQ / wy 网易 / mg 咪咕。
  final String source;
  final String hash;
  final String hash320;
  final String hashFlac;
  final String albumAudioId;

  /// 本地文件路径，非空即本地音乐，不走音源取链。
  final String localPath;

  /// 各音质体积（字节），脚本拿来做假无损校验。
  final Map<String, int> types;

  /// 平台歌曲 id：tx songmid / kw rid / wy id / mg copyrightId。
  final String platformId;

  /// QQ strMediaMid。
  final String mediaMid;

  bool get isLocal => localPath.isNotEmpty;

  String get durationText {
    if (durationSeconds <= 0) return '';
    final m = durationSeconds ~/ 60;
    final s = (durationSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  /// LX musicInfo：字段名照洛雪规范，脚本按 source 取对应 id。
  /// 空字段必须省略而不是给空串：脚本常用 `hash ?? songmid ?? id`
  /// 取 id，空串不是 null 会被当成有效 id，导致「缺少 songId」。
  Map<String, Object?> toMusicInfo() {
    final songId = platformId.isNotEmpty ? platformId : hash;
    // kg 各音质有各自 hash，脚本按 _types[quality].hash 取。
    final qualityHash = <String, String>{
      if (hash.isNotEmpty) '128k': hash,
      if (hash320.isNotEmpty) '320k': hash320,
      if (hashFlac.isNotEmpty) 'flac': hashFlac,
    };
    final qualitys = <Map<String, Object?>>[
      for (final entry in types.entries)
        if (entry.value > 0)
          {
            'type': entry.key,
            'size': _sizeText(entry.value),
            if (qualityHash[entry.key] != null)
              'hash': qualityHash[entry.key],
          },
    ];
    final qualityMap = <String, Object?>{
      for (final entry in types.entries)
        if (entry.value > 0)
          entry.key: {
            'size': _sizeText(entry.value),
            if (qualityHash[entry.key] != null)
              'hash': qualityHash[entry.key],
          },
    };
    return {
      'name': name,
      'title': name,
      'singer': singer,
      'artist': singer,
      if (albumName.isNotEmpty) 'albumName': albumName,
      if (albumId.isNotEmpty) 'albumId': albumId,
      if (durationText.isNotEmpty) 'interval': durationText,
      'duration': durationSeconds,
      'source': source,
      if (songId.isNotEmpty) 'songmid': songId,
      if (mediaMid.isNotEmpty) 'strMediaMid': mediaMid,
      if (platformId.isNotEmpty) 'id': platformId,
      if (hash.isNotEmpty) 'hash': hash,
      if (songId.isNotEmpty) 'rid': songId,
      if (songId.isNotEmpty) 'musicrid': songId,
      if (songId.isNotEmpty) 'copyrightId': songId,
      if (albumAudioId.isNotEmpty) 'albumAudioId': albumAudioId,
      if (coverUrl.isNotEmpty) 'img': coverUrl,
      if (coverUrl.isNotEmpty) 'pic': coverUrl,
      'types': qualitys,
      '_types': qualityMap,
      if (hash320.isNotEmpty) 'hash320': hash320,
      if (hashFlac.isNotEmpty) 'hashFlac': hashFlac,
      // 洛雪桌面端格式：id 在 meta 下，部分脚本只认 meta。
      'meta': {
        if (songId.isNotEmpty) 'songId': songId,
        if (albumName.isNotEmpty) 'albumName': albumName,
        if (albumId.isNotEmpty) 'albumId': albumId,
        if (coverUrl.isNotEmpty) 'picUrl': coverUrl,
        if (hash.isNotEmpty) 'hash': hash,
        if (mediaMid.isNotEmpty) 'strMediaMid': mediaMid,
        'qualitys': qualitys,
        '_qualitys': qualityMap,
      },
    };
  }

  static String _sizeText(int bytes) {
    if (bytes <= 0) return '';
    return '${(bytes / 1024 / 1024).toStringAsFixed(2)} MB';
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'singer': singer,
    'albumName': albumName,
    'albumId': albumId,
    'durationSeconds': durationSeconds,
    'coverUrl': coverUrl,
    'source': source,
    'hash': hash,
    'hash320': hash320,
    'hashFlac': hashFlac,
    'albumAudioId': albumAudioId,
    'localPath': localPath,
    'types': types,
    'platformId': platformId,
    'mediaMid': mediaMid,
  };

  factory MusicSong.fromJson(Map<String, dynamic> json) => MusicSong(
    id: '${json['id'] ?? ''}',
    name: '${json['name'] ?? ''}',
    singer: '${json['singer'] ?? ''}',
    albumName: '${json['albumName'] ?? ''}',
    albumId: '${json['albumId'] ?? ''}',
    durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 0,
    coverUrl: '${json['coverUrl'] ?? ''}',
    source: '${json['source'] ?? 'kg'}',
    hash: '${json['hash'] ?? ''}',
    hash320: '${json['hash320'] ?? ''}',
    hashFlac: '${json['hashFlac'] ?? ''}',
    albumAudioId: '${json['albumAudioId'] ?? ''}',
    localPath: '${json['localPath'] ?? ''}',
    types: {
      for (final entry in ((json['types'] as Map?) ?? const {}).entries)
        '${entry.key}': (entry.value as num?)?.toInt() ?? 0,
    },
    platformId: '${json['platformId'] ?? ''}',
    mediaMid: '${json['mediaMid'] ?? ''}',
  );
}

class MusicPlaylist {
  const MusicPlaylist({
    required this.id,
    required this.name,
    this.coverUrl = '',
    this.playCount = 0,
    this.songCount = 0,
    this.intro = '',
    this.songs = const [],
    this.local = false,
    this.platform = 'kg',
    this.creator = '',
    this.creatorAvatar = '',
    this.tags = const [],
  });

  /// 酷狗 specialid 或本地歌单 id（local-<时间戳>）。
  final String id;
  final String name;
  final String coverUrl;
  final int playCount;
  final int songCount;
  final String intro;

  /// 本地歌单的歌曲；酷狗歌单进详情时再拉。
  final List<MusicSong> songs;
  final bool local;

  /// 平台代号 kg/kw/tx/wy/mg。
  final String platform;

  /// 歌单作者 / 专辑歌手（搜索结果展示用）。
  final String creator;
  final String creatorAvatar;

  /// 歌单标签（网易/QQ 详情给，如 欧美/流行/怀旧）。
  final List<String> tags;

  String get playCountText {
    if (playCount <= 0) return '';
    if (playCount >= 100000000) {
      return '${(playCount / 100000000).toStringAsFixed(1)}亿';
    }
    if (playCount >= 10000) {
      return '${(playCount / 10000).toStringAsFixed(1)}万';
    }
    return '$playCount';
  }

  MusicPlaylist copyWith({
    String? name,
    List<MusicSong>? songs,
    String? coverUrl,
    String? intro,
    String? creator,
    String? creatorAvatar,
    int? playCount,
    int? songCount,
    List<String>? tags,
  }) => MusicPlaylist(
    id: id,
    name: name ?? this.name,
    coverUrl: coverUrl ?? this.coverUrl,
    playCount: playCount ?? this.playCount,
    songCount: songs?.length ?? songCount ?? this.songCount,
    intro: intro ?? this.intro,
    songs: songs ?? this.songs,
    local: local,
    platform: platform,
    creator: creator ?? this.creator,
    creatorAvatar: creatorAvatar ?? this.creatorAvatar,
    tags: tags ?? this.tags,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'coverUrl': coverUrl,
    'playCount': playCount,
    'songCount': songCount,
    'intro': intro,
    'platform': platform,
    'creator': creator,
    'creatorAvatar': creatorAvatar,
    'tags': tags,
    'songs': [for (final song in songs) song.toJson()],
  };

  factory MusicPlaylist.fromJson(Map<String, dynamic> json) => MusicPlaylist(
    id: '${json['id'] ?? ''}',
    name: '${json['name'] ?? ''}',
    coverUrl: '${json['coverUrl'] ?? ''}',
    playCount: (json['playCount'] as num?)?.toInt() ?? 0,
    songCount: (json['songCount'] as num?)?.toInt() ?? 0,
    intro: '${json['intro'] ?? ''}',
    platform: '${json['platform'] ?? ''}',
    creator: '${json['creator'] ?? ''}',
    creatorAvatar: '${json['creatorAvatar'] ?? ''}',
    tags: [
      for (final tag in (json['tags'] as List? ?? const [])) '$tag',
    ],
    local: true,
    songs: [
      for (final song in (json['songs'] as List? ?? const []))
        if (song is Map) MusicSong.fromJson(song.cast<String, dynamic>()),
    ],
  );
}

class MusicRank {
  const MusicRank({
    required this.id,
    required this.name,
    this.coverUrl = '',
    this.intro = '',
    this.platform = 'wy',
    this.playCount = 0,
    this.songCount = 0,
    this.updateFrequency = '',
    this.topSongs = const [],
  });

  final String id;
  final String name;
  final String coverUrl;
  final String intro;

  /// 平台代号 wy/kg/kw/tx。
  final String platform;
  final int playCount;
  final int songCount;

  /// 更新频率文案，如「每天」「每周四更新」「刚刚更新」。
  final String updateFrequency;

  /// 前几名歌曲（首页榜单卡展示用，可为空）。
  final List<MusicSong> topSongs;

  String get playCountText {
    if (playCount <= 0) return '';
    if (playCount >= 100000000) {
      return '${(playCount / 100000000).toStringAsFixed(1)}亿';
    }
    if (playCount >= 10000) {
      return '${(playCount / 10000).toStringAsFixed(1)}万';
    }
    return '$playCount';
  }

  MusicRank copyWith({List<MusicSong>? topSongs}) => MusicRank(
    id: id,
    name: name,
    coverUrl: coverUrl,
    intro: intro,
    platform: platform,
    playCount: playCount,
    songCount: songCount,
    updateFrequency: updateFrequency,
    topSongs: topSongs ?? this.topSongs,
  );
}

/// 歌手（网易/酷狗歌手列表）。
class MusicArtist {
  const MusicArtist({
    required this.id,
    required this.name,
    this.coverUrl = '',
    this.platform = 'wy',
    this.intro = '',
    this.songCount = 0,
    this.albumCount = 0,
  });

  final String id;
  final String name;
  final String coverUrl;

  /// 平台代号 wy/kg/kw/tx。
  final String platform;

  /// 简介与歌曲/专辑数（歌手详情接口补齐，列表可为空）。
  final String intro;
  final int songCount;
  final int albumCount;

  MusicArtist copyWith({
    String? name,
    String? coverUrl,
    String? intro,
    int? songCount,
    int? albumCount,
  }) => MusicArtist(
    id: id,
    name: name ?? this.name,
    coverUrl: coverUrl ?? this.coverUrl,
    platform: platform,
    intro: intro ?? this.intro,
    songCount: songCount ?? this.songCount,
    albumCount: albumCount ?? this.albumCount,
  );
}

/// 歌单广场分类（各平台自己的分类，id 含义随平台）。
class MusicPlaylistCategory {
  const MusicPlaylistCategory(this.id, this.name);
  final String id;
  final String name;
}

/// MV（搜索结果，点开取链播放）。
class MusicMv {
  const MusicMv({
    required this.id,
    required this.name,
    this.singer = '',
    this.coverUrl = '',
    this.durationSeconds = 0,
    this.platform = 'kg',
  });

  final String id;
  final String name;
  final String singer;
  final String coverUrl;
  final int durationSeconds;
  final String platform;

  String get durationText {
    if (durationSeconds <= 0) return '';
    final m = durationSeconds ~/ 60;
    final s = (durationSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

/// 已导入的 LX 音源脚本（空壳，音源由用户导入，不内置）。
class MusicSourceScript {
  const MusicSourceScript({
    required this.id,
    required this.name,
    required this.fileName,
    this.version = '',
    this.author = '',
    this.description = '',
    this.enabled = true,
    this.platforms = const [],
    this.qualities = const [],
    this.origin = '',
    this.importedAt = 0,
    this.updatedAt = 0,
  });

  final String id;
  final String name;

  /// music/sources/ 下的文件名。
  final String fileName;
  final String version;
  final String author;
  final String description;
  final bool enabled;

  /// 脚本 inited 声明的平台与音质（导入时解析，失败为空）。
  final List<String> platforms;
  final List<String> qualities;

  /// 导入来源（文件导入/链接导入/粘贴代码）与导入/更新时间（毫秒），
  /// 音源详情弹窗显示；旧数据为空/0，详情里回退文件修改时间。
  final String origin;
  final int importedAt;
  final int updatedAt;

  MusicSourceScript copyWith({
    bool? enabled,
    List<String>? platforms,
    List<String>? qualities,
  }) => MusicSourceScript(
    id: id,
    name: name,
    fileName: fileName,
    version: version,
    author: author,
    description: description,
    enabled: enabled ?? this.enabled,
    platforms: platforms ?? this.platforms,
    qualities: qualities ?? this.qualities,
    origin: origin,
    importedAt: importedAt,
    updatedAt: updatedAt,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'fileName': fileName,
    'version': version,
    'author': author,
    'description': description,
    'enabled': enabled,
    'platforms': platforms,
    'qualities': qualities,
    'origin': origin,
    'importedAt': importedAt,
    'updatedAt': updatedAt,
  };

  factory MusicSourceScript.fromJson(Map<String, dynamic> json) =>
      MusicSourceScript(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        fileName: '${json['fileName'] ?? ''}',
        version: '${json['version'] ?? ''}',
        author: '${json['author'] ?? ''}',
        description: '${json['description'] ?? ''}',
        enabled: json['enabled'] != false,
        platforms: [
          for (final item in (json['platforms'] as List? ?? const [])) '$item',
        ],
        qualities: [
          for (final item in (json['qualities'] as List? ?? const [])) '$item',
        ],
        origin: '${json['origin'] ?? ''}',
        importedAt: (json['importedAt'] as num?)?.toInt() ?? 0,
        updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      );
}

/// 歌曲评论（网易评论接口，酷狗等平台按歌名歌手匹配网易同曲）。
class MusicComment {
  const MusicComment({
    required this.userName,
    required this.content,
    this.avatarUrl = '',
    this.timeMillis = 0,
    this.likedCount = 0,
    this.replyCount = 0,
  });
  final String userName;
  final String content;
  final String avatarUrl;
  final int timeMillis;
  final int likedCount;
  final int replyCount;
}

class MusicCommentPage {
  const MusicCommentPage({required this.total, required this.comments});
  final int total;
  final List<MusicComment> comments;
}

class LyricLine {
  const LyricLine(this.time, this.text);
  final Duration time;
  final String text;
}

/// 解析 LRC 歌词文本。
List<LyricLine> parseLrc(String lrc) {
  final lines = <LyricLine>[];
  final pattern = RegExp(r'\[(\d+):(\d+)(?:[.:](\d+))?\]');
  for (final raw in lrc.split('\n')) {
    final matches = pattern.allMatches(raw).toList();
    if (matches.isEmpty) continue;
    final text = raw.replaceAll(pattern, '').trim();
    if (text.isEmpty) continue;
    for (final match in matches) {
      final minutes = int.parse(match.group(1)!);
      final seconds = int.parse(match.group(2)!);
      var millis = 0;
      final fraction = match.group(3);
      if (fraction != null) {
        millis = int.parse(fraction.padRight(3, '0').substring(0, 3));
      }
      lines.add(
        LyricLine(
          Duration(minutes: minutes, seconds: seconds, milliseconds: millis),
          text,
        ),
      );
    }
  }
  lines.sort((a, b) => a.time.compareTo(b.time));
  return lines;
}

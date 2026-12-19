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
  Map<String, Object?> toMusicInfo() => {
    'name': name,
    'title': name,
    'singer': singer,
    'artist': singer,
    'albumName': albumName,
    'albumId': albumId,
    'interval': durationText,
    'duration': durationSeconds,
    'source': source,
    'songmid': platformId.isNotEmpty ? platformId : hash,
    'strMediaMid': mediaMid,
    'id': platformId,
    'hash': hash,
    'rid': platformId.isNotEmpty ? platformId : hash,
    'musicrid': platformId.isNotEmpty ? platformId : hash,
    'copyrightId': platformId.isNotEmpty ? platformId : hash,
    'albumAudioId': albumAudioId,
    'img': coverUrl,
    'pic': coverUrl,
    'types': [
      for (final entry in types.entries)
        {'type': entry.key, 'size': _sizeText(entry.value)},
    ],
    '_types': {
      for (final entry in types.entries)
        entry.key: {'size': _sizeText(entry.value)},
    },
    'hash320': hash320,
    'hashFlac': hashFlac,
  };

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

  String get playCountText {
    if (playCount <= 0) return '';
    if (playCount >= 10000) {
      return '${(playCount / 10000).toStringAsFixed(1)}万';
    }
    return '$playCount';
  }

  MusicPlaylist copyWith({String? name, List<MusicSong>? songs}) =>
      MusicPlaylist(
        id: id,
        name: name ?? this.name,
        coverUrl: coverUrl,
        playCount: playCount,
        songCount: songs?.length ?? songCount,
        intro: intro,
        songs: songs ?? this.songs,
        local: local,
        platform: platform,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'coverUrl': coverUrl,
    'songs': [for (final song in songs) song.toJson()],
  };

  factory MusicPlaylist.fromJson(Map<String, dynamic> json) => MusicPlaylist(
    id: '${json['id'] ?? ''}',
    name: '${json['name'] ?? ''}',
    coverUrl: '${json['coverUrl'] ?? ''}',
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
  });

  final String id;
  final String name;
  final String coverUrl;
  final String intro;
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
      );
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

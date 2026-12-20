import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'music_models.dart';

/// 仓鼠音乐独立存储：与影视/漫画物理分开。
/// 目录（应用支持目录下）：
///   music/sources/*.js   用户导入的 LX 音源脚本（空壳，不内置）
///   music/store.json     歌单/我喜欢/最近/下载记录/设置/源索引
///   music/downloads/     下载的歌曲文件
class MusicStore extends ChangeNotifier {
  MusicStore._(this.rootDir);

  final Directory rootDir;

  static MusicStore? _instance;
  static Future<MusicStore> instance() async {
    if (_instance != null) return _instance!;
    final support = await getApplicationSupportDirectory();
    final root = Directory(path.join(support.path, 'music'));
    await Directory(path.join(root.path, 'sources')).create(recursive: true);
    await Directory(path.join(root.path, 'downloads')).create(recursive: true);
    final store = MusicStore._(root);
    await store._load();
    return _instance = store;
  }

  Directory get sourcesDir => Directory(path.join(rootDir.path, 'sources'));
  Directory get downloadsDir =>
      Directory(path.join(rootDir.path, 'downloads'));
  File get _storeFile => File(path.join(rootDir.path, 'store.json'));

  List<MusicSourceScript> sources = [];
  List<MusicPlaylist> playlists = [];
  List<MusicSong> favorites = [];
  List<MusicSong> recent = [];
  List<MusicSong> downloads = [];
  List<String> searchHistory = [];

  // 设置
  String themeMode = 'dark'; // light / dark / system
  String fontName = ''; // 空 = 系统默认
  String quality = '320k';
  String downloadNaming = 'name-singer'; // name-singer/singer-name/name
  bool downloadLyricFile = false;
  bool lyricTranslation = true;
  String lyricAlign = 'left'; // left/center/right
  String lyricHighlight = 'line'; // line/word
  String playerStyle = 'classic'; // classic/vinyl/immersive
  String eqPreset = '原声';
  List<double> eqGains = [0, 0, 0, 0, 0]; // 50/230/910/3.6k/14k dB
  double playSpeed = 1.0;
  double playPitch = 1.0;
  String homePlatform = 'kw';

  bool isFavorite(String songId) => favorites.any((s) => s.id == songId);

  Future<void> _load() async {
    try {
      if (!await _storeFile.exists()) return;
      final json = jsonDecode(await _storeFile.readAsString());
      if (json is! Map) return;
      List<T> parseList<T>(
        String key,
        T Function(Map<String, dynamic>) fromJson,
      ) => [
        for (final item in (json[key] as List? ?? const []))
          if (item is Map) fromJson(item.cast<String, dynamic>()),
      ];
      sources = parseList('sources', MusicSourceScript.fromJson);
      playlists = parseList('playlists', MusicPlaylist.fromJson);
      favorites = parseList('favorites', MusicSong.fromJson);
      recent = parseList('recent', MusicSong.fromJson);
      downloads = parseList('downloads', MusicSong.fromJson);
      searchHistory = [
        for (final item in (json['searchHistory'] as List? ?? const []))
          if ('$item'.trim().isNotEmpty) '$item',
      ];
      final settings = json['settings'];
      if (settings is Map) {
        themeMode = '${settings['themeMode'] ?? themeMode}';
        fontName = '${settings['fontName'] ?? ''}';
        quality = '${settings['quality'] ?? quality}';
        downloadNaming = '${settings['downloadNaming'] ?? downloadNaming}';
        downloadLyricFile = settings['downloadLyricFile'] == true;
        lyricTranslation = settings['lyricTranslation'] != false;
        lyricAlign = '${settings['lyricAlign'] ?? lyricAlign}';
        lyricHighlight = '${settings['lyricHighlight'] ?? lyricHighlight}';
        playerStyle = '${settings['playerStyle'] ?? playerStyle}';
        eqPreset = '${settings['eqPreset'] ?? eqPreset}';
        final gains = settings['eqGains'];
        if (gains is List && gains.length == 5) {
          eqGains = [for (final g in gains) (g as num?)?.toDouble() ?? 0];
        }
        playSpeed = (settings['playSpeed'] as num?)?.toDouble() ?? 1.0;
        playPitch = (settings['playPitch'] as num?)?.toDouble() ?? 1.0;
        homePlatform = '${settings['homePlatform'] ?? homePlatform}';
      }
    } catch (_) {
      // 存储损坏时以空状态启动，不挡使用。
    }
  }

  Future<void> _save() async {
    final data = {
      'sources': [for (final source in sources) source.toJson()],
      'playlists': [for (final playlist in playlists) playlist.toJson()],
      'favorites': [for (final song in favorites) song.toJson()],
      'recent': [for (final song in recent) song.toJson()],
      'downloads': [for (final song in downloads) song.toJson()],
      'searchHistory': searchHistory,
      'settings': {
        'themeMode': themeMode,
        'fontName': fontName,
        'quality': quality,
        'downloadNaming': downloadNaming,
        'downloadLyricFile': downloadLyricFile,
        'lyricTranslation': lyricTranslation,
        'lyricAlign': lyricAlign,
        'lyricHighlight': lyricHighlight,
        'playerStyle': playerStyle,
        'eqPreset': eqPreset,
        'eqGains': eqGains,
        'playSpeed': playSpeed,
        'playPitch': playPitch,
        'homePlatform': homePlatform,
      },
    };
    await _storeFile.writeAsString(jsonEncode(data));
  }

  void _changed() {
    notifyListeners();
    unawaited(_save());
  }

  // ---------- 音源 ----------

  /// 解析脚本头注释 @name/@version/@author/@description。
  static Map<String, String> parseScriptHeader(String script) {
    final header = <String, String>{};
    final head = script.length > 4000 ? script.substring(0, 4000) : script;
    for (final key in ['name', 'version', 'author', 'description']) {
      final match = RegExp('@$key\\s+([^\\n\\r*]+)').firstMatch(head);
      if (match != null) header[key] = match.group(1)!.trim();
    }
    return header;
  }

  Future<MusicSourceScript> importSource(String scriptText) async {
    final header = parseScriptHeader(scriptText);
    final id = 'src-${DateTime.now().millisecondsSinceEpoch}';
    final fileName = '$id.js';
    await File(path.join(sourcesDir.path, fileName))
        .writeAsString(scriptText);
    final source = MusicSourceScript(
      id: id,
      name: header['name'] ?? '未命名音源',
      fileName: fileName,
      version: header['version'] ?? '',
      author: header['author'] ?? '',
      description: header['description'] ?? '',
    );
    sources = [...sources, source];
    _changed();
    return source;
  }

  Future<String> readSourceScript(MusicSourceScript source) =>
      File(path.join(sourcesDir.path, source.fileName)).readAsString();

  void updateSource(MusicSourceScript source) {
    sources = [
      for (final item in sources) item.id == source.id ? source : item,
    ];
    _changed();
  }

  Future<void> removeSource(MusicSourceScript source) async {
    sources = sources.where((item) => item.id != source.id).toList();
    _changed();
    try {
      await File(path.join(sourcesDir.path, source.fileName)).delete();
    } catch (_) {}
  }

  // ---------- 歌单 / 收藏 / 最近 / 下载 ----------

  MusicPlaylist createPlaylist(String name) {
    final playlist = MusicPlaylist(
      id: 'local-${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      local: true,
    );
    playlists = [...playlists, playlist];
    _changed();
    return playlist;
  }

  void savePlaylist(MusicPlaylist playlist) {
    final index = playlists.indexWhere((item) => item.id == playlist.id);
    if (index >= 0) {
      playlists = [...playlists]..[index] = playlist;
    } else {
      playlists = [...playlists, playlist];
    }
    _changed();
  }

  void removePlaylist(String id) {
    playlists = playlists.where((item) => item.id != id).toList();
    _changed();
  }

  void addToPlaylist(String playlistId, MusicSong song) {
    playlists = [
      for (final playlist in playlists)
        if (playlist.id == playlistId &&
            !playlist.songs.any((item) => item.id == song.id))
          playlist.copyWith(songs: [...playlist.songs, song])
        else
          playlist,
    ];
    _changed();
  }

  void toggleFavorite(MusicSong song) {
    if (isFavorite(song.id)) {
      favorites = favorites.where((item) => item.id != song.id).toList();
    } else {
      favorites = [song, ...favorites];
    }
    _changed();
  }

  void recordRecent(MusicSong song) {
    recent = [
      song,
      ...recent.where((item) => item.id != song.id),
    ].take(100).toList();
    _changed();
  }

  void clearRecent() {
    if (recent.isEmpty) return;
    recent = [];
    _changed();
  }

  void recordDownload(MusicSong song) {
    downloads = [
      song,
      ...downloads.where((item) => item.id != song.id),
    ];
    _changed();
  }

  // ---------- 搜索历史 ----------

  void recordSearch(String keyword) {
    final word = keyword.trim();
    if (word.isEmpty) return;
    searchHistory = [
      word,
      ...searchHistory.where((item) => item != word),
    ].take(20).toList();
    _changed();
  }

  void removeSearch(String keyword) {
    searchHistory = searchHistory.where((item) => item != keyword).toList();
    _changed();
  }

  void clearSearchHistory() {
    if (searchHistory.isEmpty) return;
    searchHistory = [];
    _changed();
  }

  void updateSettings(void Function(MusicStore store) apply) {
    apply(this);
    _changed();
  }
}

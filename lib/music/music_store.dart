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
    await Directory(path.join(root.path, 'fonts')).create(recursive: true);
    await Directory(path.join(root.path, 'cache')).create(recursive: true);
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
  String themeMode = 'light'; // light / dark / system（默认浅色）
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
  // 主题自定义颜色（0 = 默认，存 ARGB int；照慕夏深色模式生效）。
  int themeTextColor = 0;
  int themeBgColor = 0;
  int themeAccentColor = 0;
  // 导入字体：[{name: family 名, file: music/fonts/ 下文件名}]。
  List<Map<String, String>> importedFonts = [];
  // 下载设置（照慕夏）。
  String downloadDir = ''; // 空 = 默认 music/downloads
  bool embedLyric = false;
  bool embedCover = false;
  bool downloadCoverFile = false;
  bool downloadWithTranslation = true;
  bool overwriteSameName = true;
  // 歌词逐字跳动（先选逐字高亮才能开）。
  bool lyricBounce = false;
  // 更多设置（照慕夏）。
  String audioInterrupt = 'pause'; // pause/duck/ignore
  bool fadeEnabled = true;
  double fadeSeconds = 0.5;
  bool sleepFinishCurrent = false;
  bool sleepExitApp = false;
  String pageTransition = 'system';
  bool predictiveBack = true;
  bool preloadNext = true;
  bool filterRecordings = true;

  Directory get fontsDir => Directory(path.join(rootDir.path, 'fonts'));
  Directory get cacheDir => Directory(path.join(rootDir.path, 'cache'));
  Directory get effectiveDownloadsDir => downloadDir.isEmpty
      ? downloadsDir
      : Directory(downloadDir);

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
        final savedThemeMode = '${settings['themeMode'] ?? ''}';
        // 无设置/值无效时保持默认浅色；已保存的选择不覆盖。
        if (const {'light', 'dark', 'system'}.contains(savedThemeMode)) {
          themeMode = savedThemeMode;
        }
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
        themeTextColor = (settings['themeTextColor'] as num?)?.toInt() ?? 0;
        themeBgColor = (settings['themeBgColor'] as num?)?.toInt() ?? 0;
        themeAccentColor =
            (settings['themeAccentColor'] as num?)?.toInt() ?? 0;
        final fonts = settings['importedFonts'];
        if (fonts is List) {
          importedFonts = [
            for (final item in fonts)
              if (item is Map)
                {
                  'name': '${item['name'] ?? ''}',
                  'file': '${item['file'] ?? ''}',
                },
          ];
        }
        downloadDir = '${settings['downloadDir'] ?? ''}';
        embedLyric = settings['embedLyric'] == true;
        embedCover = settings['embedCover'] == true;
        downloadCoverFile = settings['downloadCoverFile'] == true;
        downloadWithTranslation =
            settings['downloadWithTranslation'] != false;
        overwriteSameName = settings['overwriteSameName'] != false;
        lyricBounce = settings['lyricBounce'] == true;
        audioInterrupt = '${settings['audioInterrupt'] ?? audioInterrupt}';
        fadeEnabled = settings['fadeEnabled'] != false;
        fadeSeconds = (settings['fadeSeconds'] as num?)?.toDouble() ?? 0.5;
        sleepFinishCurrent = settings['sleepFinishCurrent'] == true;
        sleepExitApp = settings['sleepExitApp'] == true;
        pageTransition = '${settings['pageTransition'] ?? pageTransition}';
        predictiveBack = settings['predictiveBack'] != false;
        preloadNext = settings['preloadNext'] != false;
        filterRecordings = settings['filterRecordings'] != false;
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
        'themeTextColor': themeTextColor,
        'themeBgColor': themeBgColor,
        'themeAccentColor': themeAccentColor,
        'importedFonts': importedFonts,
        'downloadDir': downloadDir,
        'embedLyric': embedLyric,
        'embedCover': embedCover,
        'downloadCoverFile': downloadCoverFile,
        'downloadWithTranslation': downloadWithTranslation,
        'overwriteSameName': overwriteSameName,
        'lyricBounce': lyricBounce,
        'audioInterrupt': audioInterrupt,
        'fadeEnabled': fadeEnabled,
        'fadeSeconds': fadeSeconds,
        'sleepFinishCurrent': sleepFinishCurrent,
        'sleepExitApp': sleepExitApp,
        'pageTransition': pageTransition,
        'predictiveBack': predictiveBack,
        'preloadNext': preloadNext,
        'filterRecordings': filterRecordings,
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

  Future<MusicSourceScript> importSource(
    String scriptText, {
    String origin = '文件导入',
  }) async {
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
      origin: origin,
      importedAt: DateTime.now().millisecondsSinceEpoch,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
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
      platform: '',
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

  /// 音源拖拽排序（顺序即取链竞速优先级参考）。
  void reorderSources(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= sources.length) return;
    final next = [...sources];
    final item = next.removeAt(oldIndex);
    next.insert(newIndex.clamp(0, next.length), item);
    sources = next;
    _changed();
  }

  /// 导入字体文件到 music/fonts/ 并登记（family 名 = 文件名）。
  Future<String> importFontFile(String sourcePath, String fileName) async {
    await fontsDir.create(recursive: true);
    final name = path.basenameWithoutExtension(fileName);
    final ext = path.extension(fileName).toLowerCase();
    final destName = '$name$ext';
    await File(sourcePath).copy(path.join(fontsDir.path, destName));
    importedFonts = [
      ...importedFonts.where((f) => f['name'] != name),
      {'name': name, 'file': destName},
    ];
    _changed();
    return name;
  }

  Future<void> removeFont(String name) async {
    final target = importedFonts.where((f) => f['name'] == name).firstOrNull;
    importedFonts = importedFonts.where((f) => f['name'] != name).toList();
    if (fontName == name) fontName = '';
    _changed();
    if (target != null) {
      try {
        await File(path.join(fontsDir.path, target['file'] ?? '')).delete();
      } catch (_) {}
    }
  }

  static Future<int> _dirSize(Directory dir) async {
    var total = 0;
    try {
      await for (final entity in dir.list(recursive: true)) {
        if (entity is File) total += await entity.length();
      }
    } catch (_) {}
    return total;
  }

  /// 缓存分项大小（字节）：图片/歌词/解析/磁盘，照慕夏弹窗。
  /// 图片 = 系统临时目录里的图片缓存文件 + music/cache/images；
  /// 磁盘 = 临时目录其余 + music/cache 其余。不含下载/音源/收藏。
  Future<Map<String, int>> cacheSizes() async {
    final temp = await getTemporaryDirectory();
    var image = 0;
    var disk = 0;
    try {
      await for (final entity in temp.list(recursive: true)) {
        if (entity is! File) continue;
        final size = await entity.length();
        final lower = entity.path.toLowerCase();
        if (lower.contains('image') ||
            lower.endsWith('.jpg') ||
            lower.endsWith('.png') ||
            lower.endsWith('.webp')) {
          image += size;
        } else {
          disk += size;
        }
      }
    } catch (_) {}
    image += await _dirSize(Directory(path.join(cacheDir.path, 'images')));
    final lyric = await _dirSize(Directory(path.join(cacheDir.path, 'lyrics')));
    final parse = await _dirSize(Directory(path.join(cacheDir.path, 'parse')));
    disk += await _dirSize(cacheDir) - lyric - parse;
    if (disk < 0) disk = 0;
    return {'image': image, 'lyric': lyric, 'parse': parse, 'disk': disk};
  }

  /// 清理缓存：只清临时目录与 music/cache，不动收藏/下载/音源。
  Future<void> clearCache() async {
    final temp = await getTemporaryDirectory();
    try {
      await for (final entity in temp.list()) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
    try {
      await cacheDir.delete(recursive: true);
      await cacheDir.create(recursive: true);
    } catch (_) {}
  }

  void updateSettings(void Function(MusicStore store) apply) {
    apply(this);
    _changed();
  }
}

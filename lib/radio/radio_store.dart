import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'radio_models.dart';


/// 仓鼠电台外观：主题模式/主色/背景壁纸/字体与字号/播放器背景，
/// 存 radio/store.json 的 appearance 键，文件存 radio/backgrounds/
/// 与 radio/fonts/，只作用电台子软件（照直播外观划分）。
class RadioAppearance {
  String themeMode = 'system'; // system/light/dark
  int seedColor = 0; // 0 = 电台默认深青
  String bgType = 'none'; // none/image/video
  String bgFile = '';
  double bgBlur = 0;
  String fontName = '';
  String fontFile = '';
  double fontScale = 1.0;

  /// 播放器卡背景图文件名（radio/backgrounds/ 下），空 = 内置仓鼠山景图。
  String playerBgFile = '';

  static String _baseName(Object? v) =>
      '${v ?? ''}'.replaceAll('\\', '/').split('/').last.trim();

  void normalize() {
    if (themeMode != 'light' && themeMode != 'dark') themeMode = 'system';
    if (bgType != 'image' && bgType != 'video') bgType = 'none';
    bgFile = _baseName(bgFile);
    fontFile = _baseName(fontFile);
    playerBgFile = _baseName(playerBgFile);
    fontName = fontName.trim();
    if (bgType == 'none') bgFile = '';
    if (bgFile.isEmpty) bgType = 'none';
    if (fontFile.isEmpty) fontName = '';
    if (!bgBlur.isFinite) bgBlur = 0;
    bgBlur = bgBlur.clamp(0, 30).toDouble();
    if (!fontScale.isFinite) fontScale = 1.0;
    fontScale = fontScale.clamp(0.85, 1.3).toDouble();
  }

  static RadioAppearance fromJson(Object? raw) {
    final a = RadioAppearance();
    if (raw is Map) {
      a.themeMode = '${raw['themeMode'] ?? 'system'}';
      a.seedColor = (raw['seedColor'] as num?)?.toInt() ?? 0;
      a.bgType = '${raw['bgType'] ?? 'none'}';
      a.bgFile = '${raw['bgFile'] ?? ''}';
      a.bgBlur = (raw['bgBlur'] as num?)?.toDouble() ?? 0;
      a.fontName = '${raw['fontName'] ?? ''}';
      a.fontFile = '${raw['fontFile'] ?? ''}';
      a.fontScale = (raw['fontScale'] as num?)?.toDouble() ?? 1.0;
      a.playerBgFile = '${raw['playerBgFile'] ?? ''}';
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
        'playerBgFile': playerBgFile,
      };
}

/// 仓鼠电台个人库：收藏 / 最近收听 / 自建电台，存 radio/store.json，
/// 与其他子软件物理分开。原子写（tmp+rename），串行落盘。
class RadioStore extends ChangeNotifier {
  RadioStore._();

  List<RadioStation> favorites = [];
  List<RadioStation> recent = [];
  List<RadioStation> custom = [];

  /// 上次播通的线路下标（station.key -> index），下次优先连。
  Map<String, int> lastSourceIndex = {};

  RadioAppearance appearance = RadioAppearance();

  /// 设定：发现页返回大厅时停止播放（默认开，hao 要求加的设定；
  /// 关掉则回大厅后电台继续后台播）。
  bool stopOnBackToLobby = true;

  Directory? _dir;

  Directory get rootDir => _dir ?? Directory.systemTemp;
  Directory get fontsDir => Directory(p.join(rootDir.path, 'fonts'));
  Directory get backgroundsDir => Directory(p.join(rootDir.path, 'backgrounds'));

  /// 播放器背景图文件（null = 用内置图）。
  File? get playerBgImage {
    final name = appearance.playerBgFile;
    if (name.isEmpty) return null;
    final file = File(p.join(backgroundsDir.path, name));
    return file.existsSync() ? file : null;
  }

  Future<void> updateAppearance(void Function(RadioAppearance) mutate) async {
    mutate(appearance);
    appearance.normalize();
    notifyListeners();
    _save();
  }

  void setStopOnBackToLobby(bool value) {
    stopOnBackToLobby = value;
    notifyListeners();
    _save();
  }
  Future<void> _writeChain = Future.value();

  bool isFavorite(RadioStation s) => favorites.any((f) => f.key == s.key);

  static Future<RadioStore> load() async {
    final store = RadioStore._();
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'radio'));
    await dir.create(recursive: true);
    store._dir = dir;
    try {
      final file = File(p.join(dir.path, 'store.json'));
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          List<RadioStation> parseList(dynamic v) => v is List
              ? v.map(RadioStation.fromJson).whereType<RadioStation>().toList()
              : [];
          store.favorites = parseList(decoded['favorites']);
          store.recent = parseList(decoded['recent']);
          store.custom = parseList(decoded['custom']);
          store.appearance = RadioAppearance.fromJson(decoded['appearance']);
          store.stopOnBackToLobby = decoded['stopOnBackToLobby'] != false;
          final last = decoded['lastSourceIndex'];
          if (last is Map) {
            store.lastSourceIndex = last.map(
              (k, v) => MapEntry('$k', (v as num?)?.toInt() ?? 0),
            );
          }
        }
      }
    } catch (_) {
      // 损坏就空库起步，不挡进电台。
    }
    return store;
  }

  void _save() {
    final dir = _dir;
    if (dir == null) return;
    final snapshot = jsonEncode({
      'favorites': favorites.map((s) => s.toJson()).toList(),
      'recent': recent.map((s) => s.toJson()).toList(),
      'custom': custom.map((s) => s.toJson()).toList(),
      'lastSourceIndex': lastSourceIndex,
      'appearance': appearance.toJson(),
      'stopOnBackToLobby': stopOnBackToLobby,
    });
    _writeChain = _writeChain.then((_) async {
      try {
        final tmp = File(p.join(dir.path, 'store.json.tmp'));
        await tmp.writeAsString(snapshot, flush: true);
        await tmp.rename(p.join(dir.path, 'store.json'));
      } catch (_) {}
    });
  }

  void toggleFavorite(RadioStation s) {
    if (isFavorite(s)) {
      favorites.removeWhere((f) => f.key == s.key);
    } else {
      favorites.insert(0, s);
    }
    notifyListeners();
    _save();
  }

  void recordRecent(RadioStation s) {
    recent.removeWhere((r) => r.key == s.key);
    recent.insert(0, s);
    if (recent.length > 60) recent = recent.sublist(0, 60);
    notifyListeners();
    _save();
  }

  void clearRecent() {
    recent = [];
    notifyListeners();
    _save();
  }

  void rememberSource(RadioStation s, int index) {
    if (lastSourceIndex[s.key] == index) return;
    lastSourceIndex[s.key] = index;
    _save();
  }

  /// 加自建台（同名覆盖）。返回是否成功。
  bool addCustom(String name, String url) {
    final n = name.trim();
    final u = url.trim();
    if (n.isEmpty || !(u.startsWith('http://') || u.startsWith('https://'))) {
      return false;
    }
    custom.removeWhere((c) => c.name == n);
    custom.insert(
      0,
      RadioStation(
        name: n,
        code: '',
        area: '',
        genre: '',
        sources: [RadioSource(url: u)],
        custom: true,
      ),
    );
    notifyListeners();
    _save();
    return true;
  }

  void removeCustom(RadioStation s) {
    custom.removeWhere((c) => c.key == s.key);
    favorites.removeWhere((f) => f.key == s.key);
    notifyListeners();
    _save();
  }

  /// 解析 M3U 文本导入自建台，返回导入数量（上限 1000）。
  int importM3u(String text) {
    var count = 0;
    String? pendingName;
    for (final rawLine in text.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXTINF')) {
        final comma = line.lastIndexOf(',');
        pendingName = comma >= 0 ? line.substring(comma + 1).trim() : null;
        continue;
      }
      if (line.startsWith('#')) continue;
      if (!(line.startsWith('http://') || line.startsWith('https://'))) {
        pendingName = null;
        continue;
      }
      final name = (pendingName == null || pendingName.isEmpty)
          ? (Uri.tryParse(line)?.host ?? '自建电台')
          : pendingName;
      pendingName = null;
      if (addCustom(name, line)) count++;
      if (count >= 1000) break;
    }
    return count;
  }
}

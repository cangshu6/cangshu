import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'radio_models.dart';

/// 仓鼠电台个人库：收藏 / 最近收听 / 自建电台，存 radio/store.json，
/// 与其他子软件物理分开。原子写（tmp+rename），串行落盘。
class RadioStore extends ChangeNotifier {
  RadioStore._();

  List<RadioStation> favorites = [];
  List<RadioStation> recent = [];
  List<RadioStation> custom = [];

  /// 上次播通的线路下标（station.key -> index），下次优先连。
  Map<String, int> lastSourceIndex = {};

  Directory? _dir;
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

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'live_models.dart';

/// 仓鼠直播本地数据：关注 / 历史 / 各平台 cookie，物理存 live/ 目录，
/// 与影视/漫画/音乐/小说完全分开。
class LiveStore extends ChangeNotifier {
  LiveStore._(this.rootDir);

  final Directory rootDir;
  final List<LiveRoom> favorites = [];
  final List<LiveRoom> history = [];
  final Map<String, Map<String, String>> cookies = {};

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
        }
      }
    } catch (_) {
      // 损坏的 store 不阻断启动；下次保存覆盖。
    }
    return store;
  }

  Future<void> _save() async {
    try {
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(jsonEncode({
        'favorites': favorites.map((e) => e.toJson()).toList(),
        'history': history.map((e) => e.toJson()).toList(),
        'cookies': cookies,
      }), flush: true);
      await tmp.rename(_file.path);
    } catch (_) {}
  }

  bool isFavorite(LiveRoom room) => favorites.any((e) => e.key == room.key);

  Future<void> toggleFavorite(LiveRoom room) async {
    if (isFavorite(room)) {
      favorites.removeWhere((e) => e.key == room.key);
    } else {
      favorites.insert(0, room);
    }
    notifyListeners();
    await _save();
  }

  Future<void> addHistory(LiveRoom room) async {
    history.removeWhere((e) => e.key == room.key);
    history.insert(0, room);
    if (history.length > 100) history.removeRange(100, history.length);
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
}

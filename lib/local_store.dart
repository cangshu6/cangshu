import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catalog_sort.dart';
import 'diary_service.dart';
import 'download_preferences.dart';
import 'follow_state.dart';
import 'hongguo_series.dart';
import 'javbus.dart';
import 'local_files.dart';
import 'local_snapshot.dart';
import 'models.dart';
import 'onboarding_state.dart';
import 'playback_preferences.dart';
import 'sync_models.dart';
import 'theme_color.dart';
import 'zh_script.dart';

const _usersFile = LocalFiles.marker;
const _settingsFile = 'settings.json';
// 單用戶佈局（+155 起）：資料檔直接放 store 根目錄。舊多用戶
// 佈局的 users/<profile>/ 目錄遷移後原地保留做備份，唔刪除。
const _historyFile = 'history.json';
const _favoritesFile = 'favorites.json';
const _followStatesFile = 'followStates.json';
const _followChecksFile = 'followChecks.json';
const _librarySyncFile = 'librarySync.json';
const _librarySiteFile = 'librarySite.json';
const _userSettingsFile = 'userSettings.json';
const _syncMetaFile = 'syncMeta.json';
const _syncStateFile = 'syncState.json';
const _moduleOriginsFile = 'moduleOrigins.json';
const _moduleAdultFile = 'moduleAdult.json';
const _searchCacheFile = 'searchCache.json';
const _displayModes = {'auto', 'television', 'phone', 'pad', 'window'};
const _themeModes = {'light', 'dark', 'system'};
const _themeStyles = {'classic', 'neon'};

/// 設定選項顯示標籤：每次讀取都經 zh() 即時轉換，唔用 const 免鎖死語系。
Map<String, String> get coverBlurLaunchModes => {
  'off': zh('关闭'),
  'adult': zh('仅限制级'),
  'all': zh('全部'),
};
Map<String, String> get coverCardAspectModes => {
  'portrait': zh('直图'),
  'landscape': zh('横图'),
};
Map<String, String> get glassModes => {
  'standard': zh('标准（含实时模糊）'),
  'lightweight': zh('轻量省电（关闭背景模糊）'),
};
Map<String, String> get heroModes => {
  'featured': zh('今日推荐'),
  'resume': zh('继续观看'),
};
Map<int, String> get autoCleanCacheLimits => {
  0: zh('关闭'),
  256: '256 MB',
  512: '512 MB',
  1024: '1 GB',
  2048: '2 GB',
};
const _movedFlags = {
  'followSystemColor': 'followSystemColor',
  'checkUpdates': 'checkUpdates',
  'shareUsage': 'shareUsage',
  'autoExport': 'exportAfterDownload',
  'deleteAfterAutoExport': 'deleteAfterAutoExport',
  'deleteAfterManualExport': 'deleteAfterManualExport',
  'televisionKeyboard': 'televisionKeyboard',
};
const _movedTexts = {'themeColor', 'ignoredUpdate'};
const _backupFlags = {
  'checkUpdates',
  'shareUsage',
  'exportAfterDownload',
  'deleteAfterAutoExport',
  'deleteAfterManualExport',
  'televisionKeyboard',
  'historyTab',
  'pureBlack',
  'blurCoversButton',
  'blurCoversOnLaunch',
  'blurAllCovers',
  'tabBarMaccms',
  'tabBarLive',
  'tabBarFollow',
  'tabBarTmdb',
  'tabBarJavbus',
  'showAdultContent',
};
String get _blocked => zh('本地用户配置损坏，已锁定访问。原始记录已保留，请重新读取或从备份恢复。');
String get _unreadable =>
    zh('读写本地记录时系统报错，已锁定访问，原有记录已保留。请稍后重新读取；反复出现时请查看日记里的报错内容。');

/// 舊多用戶佈局的 per-profile 檔案路徑（只供遷移/舊備份讀取）。
String _legacyUserFile(String id, String name) => 'users/$id/$name.json';

/// 舊備份/舊佈局入面的一個 profile 記錄（遷移用，寬容解析）。
class _LegacyProfile {
  const _LegacyProfile(this.id, this.admin, this.row);
  final String id;
  final bool admin;
  final Map<String, dynamic> row;
}

/// 一個 profile 的完整資料（遷移合併用）。
typedef _LibraryData = ({
  Map<String, WatchEntry> history,
  Map<String, Drama> favorites,
  Map<String, FollowState> states,
  Map<String, FollowCheck> checks,
  Map<String, Set<String>> librarySynced,
  Map<String, List<Drama>> librarySite,
  Map<String, Object?> userSettings,
});

List<Object?> _list(Object? value) => value is List ? value : const [];
Map<String, Object?> _map(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : {};
Iterable<Map<String, dynamic>> _rows(Object? value) =>
    _list(value).whereType<Map>().map(Map<String, dynamic>.from);

class LocalStore extends ChangeNotifier {
  LocalStore._(this.preferences, this.files);

  static Future<LocalStore> open(
    SharedPreferences preferences,
    LocalFiles files,
  ) async {
    final store = LocalStore._(preferences, files);
    await store._initialize();
    return store;
  }

  final SharedPreferences preferences;
  final LocalFiles files;
  final Map<String, WatchEntry> _history = {};
  final Map<String, Drama> _favorites = {};
  final Map<String, FollowState> _followStates = {};
  Map<String, FollowCheck> _followChecks = {};
  // 站方收藏同步的已同步 id 集合（source → drama id 集合）：同步引擎
  // 用它分辨「本地新加」同「網站已刪」，做雙向 diff。存
  // librarySync.json。
  Map<String, Set<String>> _librarySynced = {};
  // 站方帳號收藏清單（source → 站方收藏 Drama 列表，次序跟站方
  // 拉取次序）：pull-only 同步拉齊後成份替換，詳情頁「收藏」掣
  // write-through 成功後逐項更新。與本地追劇完全分開，唔入
  // _favorites。存 librarySite.json，結構為
  // {sourceId: [dramaJson, ...]}。
  Map<String, List<Drama>> _librarySite = {};
  Map<String, Object?> _settings = {};
  Map<String, Object?> _userSettings = {};
  Map<String, Object?> _searchCache = {};
  Future<void> _writes = Future<void>.value();
  bool _disposed = false;
  bool _erased = false;
  String? _configurationError;
  // 資料世代：備份還原/重新讀取時遞增，令 in-flight 非同步操作
  // （播放、下載、同步）自動作廢。沿用舊名 profileEpoch。
  int _epoch = 0;

  // ---- 帳號同步書記（syncMeta.json / syncState.json）----
  SyncMeta _syncMeta = SyncMeta();
  SyncState _syncState = SyncState();
  bool _applyingSync = false;

  // 模組安裝來源記錄（moduleOrigins.json，裝置本地、唔同步）：
  // module id → store / builtin / local。安裝時由
  // applyModuleInstall 寫入；冇記錄的舊安裝由同步引擎按核心
  // origin 同商店索引推斷。同步只支援 store/builtin，local
  // 模組（本機 zip/URL 側載）一律排除。
  Map<String, String> _moduleOrigins = {};

  // 模組成人旗標快照（moduleAdult.json，裝置本地、唔同步）：
  // module id → adult（含未申報 livePublic 的直播模組）。模組
  // 已安裝時由 sourcesChanged / 安裝流程寫入；卸載唔清，令
  // 綠色模式下卸載模組的下載/缺源提示仍可判斷係咪成人源。
  // 冇快照的舊記錄判斷唔到，顯示層 fail-closed（見
  // recordSourceVisible 的 unknownVisible）。
  Map<String, bool> _moduleAdultSnapshot = {};

  /// 同步引擎註冊的 dirty 回調：本地改動標 dirty 後通知引擎
  /// 做 debounce push。未配對時引擎會自行忽略。
  void Function()? onSyncDirty;

  Future<void> _initialize() async {
    try {
      await _load();
    } on FileSystemException catch (error) {
      DiaryService.add(zh('[存储] 读写本地记录失败，原有记录已保留：$error'));
      _block(_unreadable);
    }
  }

  Future<void> _load() async {
    try {
      if (!await files.exists()) await _migrate();
    } on FileSystemException {
      rethrow;
    } catch (error) {
      DiaryService.add(zh('[存储] 旧本地配置无法迁移：$error'));
      // 首次安裝／卸載殘留：只有殘缺設定、冇任何追劇歷史等
      // 實質資料時唔好鎖死，救返設定後按全新安裝建立。
      // 有實質資料先鎖定保護，等備份還原。
      if (!await _recoverFreshResidual()) {
        _block(_blocked);
        return;
      }
    }
    _settings = await _readMap(_settingsFile);
    SourceSite.arrange(sourceOrder);
    try {
      final users = await files.read(_usersFile);
      if (users is! Map) throw FormatException(zh('用户配置无效'));
      if (users['version'] != 2) {
        // 舊多用戶佈局：將當前 profile 資料遷入單用戶佈局，
        // 其他 profile 按 updatedAt/union 合併；舊目錄原地保留。
        await _migrateProfiles(Map<String, dynamic>.from(users));
      }
    } on FileSystemException {
      rethrow;
    } catch (error) {
      DiaryService.add(zh('[存储] 用户配置无效：$error'));
      if (!await _recoverFreshStore()) {
        _block(_blocked);
        return;
      }
    }
    _configurationError = null;
    await _loadUser();
  }

  static bool _meaningfulRecord(Object? value) =>
      value is String && !const {'', '[]', '{}', 'null'}.contains(value.trim());

  static bool _isLibraryKey(String key) {
    final base = key.split('.').last;
    return const {
          'history',
          'favorites',
          'followStates',
          'seriesCandidates',
          'mediaHistory',
          'recentSearches',
          'catalogView',
        }.contains(base) ||
        key.startsWith('followChecks.') ||
        key.startsWith('seriesCandidates.');
  }

  /// 舊 SharedPreferences 殘留入面有冇實質資料（追劇／歷史等）。
  /// 只有設定類殘留唔算，首次安裝可以自癒。
  bool _legacyHasLibraryData() {
    for (final key in preferences.getKeys()) {
      if (_isLibraryKey(key) && _meaningfulRecord(preferences.get(key))) {
        return true;
      }
    }
    final raw = preferences.getString(LocalSnapshot.storageKey);
    if (raw == null) return false;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['values'] is Map) {
        for (final entry in (decoded['values'] as Map).entries) {
          if (entry.key is String &&
              _isLibraryKey(entry.key as String) &&
              _meaningfulRecord(entry.value)) {
            return true;
          }
        }
      }
    } catch (_) {}
    return false;
  }

  /// 殘缺舊配置自癒：救返可讀設定、清走殘缺 profile 記錄，
  /// 再按全新安裝遷移。有實質資料回 false，交鎖定保護。
  Future<bool> _recoverFreshResidual() async {
    if (await files.exists()) return true;
    if (_legacyHasLibraryData()) return false;
    final salvaged = <String, Object>{};
    final raw = preferences.getString(LocalSnapshot.storageKey);
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['values'] is Map) {
          for (final entry in (decoded['values'] as Map).entries) {
            final key = entry.key;
            if (key is! String ||
                key.startsWith('profile.') ||
                const {'profiles', 'activeProfile'}.contains(key) ||
                !LocalSnapshot.owns(key)) {
              continue;
            }
            final value = entry.value;
            if (value is String || value is bool) {
              salvaged[key] = value as Object;
            }
          }
        }
      } catch (_) {}
    }
    for (final key in preferences.getKeys().toList()) {
      if (LocalSnapshot.legacy(key)) await preferences.remove(key);
    }
    for (final entry in salvaged.entries) {
      final value = entry.value;
      if (value is String) {
        await preferences.setString(entry.key, value);
      } else if (value is bool) {
        await preferences.setBool(entry.key, value);
      }
    }
    try {
      await _migrate();
    } on FileSystemException {
      rethrow;
    } catch (error) {
      DiaryService.add(zh('[存储] 全新配置建立失败：$error'));
      return false;
    }
    DiaryService.add(zh('[存储] 残缺旧配置无实质资料，已按首次安装建立'));
    return true;
  }

  /// store 目錄入面有冇實質資料檔（根目錄或舊 profile 目錄）。
  Future<bool> _storeHasLibraryData() async {
    final contents = await files.dump();
    for (final entry in contents.entries) {
      final name = entry.key.split('/').last;
      if (!const {
        'history.json',
        'favorites.json',
        'librarySite.json',
        'userSettings.json',
      }.contains(name)) {
        continue;
      }
      Object? decoded;
      try {
        decoded = jsonDecode(entry.value);
      } catch (_) {
        // 檔案存在但解唔開：當有資料，唔好自癒覆蓋。
        if (_meaningfulRecord(entry.value)) return true;
        continue;
      }
      if (name == 'userSettings.json') {
        // 設定檔自癒後原地保留照讀，只有追蹤類資料先阻自癒。
        if (decoded is Map &&
            ((decoded['actressFollows'] is List &&
                    (decoded['actressFollows'] as List).isNotEmpty) ||
                (decoded['favoriteTags'] is List &&
                    (decoded['favoriteTags'] as List).isNotEmpty))) {
          return true;
        }
        continue;
      }
      if (decoded is List && decoded.isNotEmpty) return true;
      if (decoded is Map && decoded.isNotEmpty) return true;
    }
    return false;
  }

  /// users.json 損壞但冇任何實質資料（首次安裝中途殘留）：
  /// 隔離損壞 marker、寫全新單用戶 marker 繼續。有資料回
  /// false，交鎖定保護同備份還原。
  Future<bool> _recoverFreshStore() async {
    if (await _storeHasLibraryData()) return false;
    await files.quarantine(_usersFile).catchError((Object _) {});
    await _write(_usersFile, {
      'version': 2,
      'singleUser': true,
      'recoveredFresh': true,
      'migratedAt': DateTime.now().millisecondsSinceEpoch,
    });
    DiaryService.add(zh('[存储] 用户配置损坏但无实质资料，已按首次安装建立'));
    return true;
  }

  /// 舊多用戶 → 單用戶遷移（一次性、冪等）：users.json 改寫成
  /// version 2 marker 後唔會再行。寫入次序係先寫資料檔、最後
  /// 寫 marker，中途失敗重開會重做（舊目錄未郁過，安全）。
  Future<void> _migrateProfiles(Map<String, dynamic> users) async {
    final profiles = _readLegacyProfiles(users['profiles']);
    var active = users['active'] is String
        ? users['active'] as String
        : profiles.firstWhere((profile) => profile.admin).id;
    if (!profiles.any((profile) => profile.id == active)) {
      active = profiles.firstWhere((profile) => profile.admin).id;
    }
    var merged = await _readLegacyLibrary(active);
    for (final profile in profiles) {
      if (profile.id == active) continue;
      merged = _mergeLibraries(merged, await _readLegacyLibrary(profile.id));
    }
    await _writeLibraryFiles(merged);
    await _write(_usersFile, {
      'version': 2,
      'singleUser': true,
      'migratedFrom': active,
      'migratedAt': DateTime.now().millisecondsSinceEpoch,
      'legacyProfiles': [for (final profile in profiles) profile.id],
    });
    DiaryService.add(zh('[存储] 已将多用户资料迁移为单用户（原 profile 目录保留）'));
  }

  static List<_LegacyProfile> _readLegacyProfiles(dynamic records) {
    if (records is! List || records.isEmpty || records.length > 20) {
      throw FormatException(zh('用户配置无效'));
    }
    final profiles = <_LegacyProfile>[];
    final seen = <String>{};
    for (final row in records) {
      if (row is! Map) throw FormatException(zh('用户配置无效'));
      final map = Map<String, dynamic>.from(row);
      final id = map['id'];
      if (id is! String ||
          !RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(id) ||
          !seen.add(id)) {
        throw FormatException(zh('用户配置无效'));
      }
      profiles.add(_LegacyProfile(id, map['admin'] == true, map));
    }
    if (!profiles.any((profile) => profile.admin)) {
      final index = profiles.indexWhere((profile) => profile.id == 'default');
      final at = index < 0 ? 0 : index;
      final old = profiles[at];
      profiles[at] = _LegacyProfile(old.id, true, old.row);
    }
    return profiles;
  }

  Future<_LibraryData> _readLegacyLibrary(String profileId) async =>
      _parseLibrary(
        history: await _readFile(_legacyUserFile(profileId, 'history')),
        favorites: await _readFile(_legacyUserFile(profileId, 'favorites')),
        states: await _readFile(_legacyUserFile(profileId, 'followStates')),
        checks: await _readFile(_legacyUserFile(profileId, 'followChecks')),
        synced: await _readFile(_legacyUserFile(profileId, 'librarySync')),
        site: await _readFile(_legacyUserFile(profileId, 'librarySite')),
        userSettings: await _readFile(_legacyUserFile(profileId, 'settings')),
      );

  _LibraryData _parseLibrary({
    required Object? history,
    required Object? favorites,
    required Object? states,
    required Object? checks,
    required Object? synced,
    required Object? site,
    required Object? userSettings,
  }) {
    final parsedHistory = <String, WatchEntry>{};
    for (final row in _rows(history)) {
      try {
        final entry = WatchEntry.fromJson(row);
        parsedHistory[entry.drama.id] = entry;
      } catch (_) {}
    }
    final parsedFavorites = <String, Drama>{};
    for (final row in _rows(favorites)) {
      try {
        final drama = Drama.fromJson(row);
        parsedFavorites[drama.id] = drama;
      } catch (_) {}
    }
    final stateRows = _map(states);
    final parsedStates = <String, FollowState>{};
    for (final drama in parsedFavorites.values) {
      try {
        parsedStates[drama.id] = FollowState.fromJson(
          Map<String, dynamic>.from(stateRows[drama.id] as Map),
        );
      } catch (_) {
        parsedStates[drama.id] = FollowState.initial(drama);
      }
    }
    final parsedChecks = <String, FollowCheck>{};
    for (final entry in _map(checks).entries) {
      try {
        parsedChecks[entry.key] = FollowCheck.fromJson(entry.value);
      } catch (_) {}
    }
    final parsedSynced = <String, Set<String>>{};
    for (final entry in _map(synced).entries) {
      try {
        parsedSynced[entry.key] = {
          for (final value in entry.value as List)
            if (value is String && value.isNotEmpty) value,
        };
      } catch (_) {}
    }
    final parsedSite = <String, List<Drama>>{};
    for (final entry in _map(site).entries) {
      try {
        final items = <Drama>[];
        final seen = <String>{};
        for (final row in _rows(entry.value)) {
          try {
            final drama = Drama.fromJson(row);
            if (drama.id.isNotEmpty && seen.add(drama.id)) items.add(drama);
          } catch (_) {}
        }
        if (items.isNotEmpty) parsedSite[entry.key] = items;
      } catch (_) {}
    }
    return (
      history: parsedHistory,
      favorites: parsedFavorites,
      states: parsedStates,
      checks: parsedChecks,
      librarySynced: parsedSynced,
      librarySite: parsedSite,
      userSettings: _map(userSettings),
    );
  }

  /// 合併兩個 profile 的資料：history 按 updatedAt 取新；
  /// 追劇/站方收藏 union（primary 優先，唔覆蓋）；followChecks
  /// 取較新 checkedAt；favoriteTags union；其餘設定 primary 優先。
  _LibraryData _mergeLibraries(_LibraryData primary, _LibraryData other) {
    final history = Map.of(primary.history);
    for (final entry in other.history.values) {
      final current = history[entry.drama.id];
      if (current == null || entry.updatedAt.isAfter(current.updatedAt)) {
        history[entry.drama.id] = entry;
      }
    }
    final favorites = Map.of(primary.favorites);
    final states = Map.of(primary.states);
    for (final drama in other.favorites.values) {
      if (favorites.containsKey(drama.id)) continue;
      favorites[drama.id] = drama;
      states[drama.id] = other.states[drama.id] ?? FollowState.initial(drama);
    }
    final checks = Map.of(primary.checks);
    for (final entry in other.checks.entries) {
      final current = checks[entry.key];
      if (current == null || entry.value.checkedAt.isAfter(current.checkedAt)) {
        checks[entry.key] = entry.value;
      }
    }
    final synced = {
      for (final entry in primary.librarySynced.entries)
        entry.key: {...entry.value},
    };
    for (final entry in other.librarySynced.entries) {
      (synced[entry.key] ??= {}).addAll(entry.value);
    }
    final site = {
      for (final entry in primary.librarySite.entries)
        entry.key: [...entry.value],
    };
    for (final entry in other.librarySite.entries) {
      final items = site[entry.key] ??= [];
      final seen = {for (final drama in items) drama.id};
      for (final drama in entry.value) {
        if (seen.add(drama.id)) items.add(drama);
      }
    }
    final userSettings = Map.of(primary.userSettings);
    final tags = <String, Object?>{
      for (final row in _rows(userSettings['favoriteTags']))
        '${row['source']}:${row['tag']}': row,
    };
    for (final row in _rows(other.userSettings['favoriteTags'])) {
      tags.putIfAbsent('${row['source']}:${row['tag']}', () => row);
    }
    if (tags.isNotEmpty) userSettings['favoriteTags'] = tags.values.toList();
    final searches = <String>[
      ..._list(userSettings['recentSearches']).whereType<String>(),
    ];
    for (final value in _list(
      other.userSettings['recentSearches'],
    ).whereType<String>()) {
      if (!searches.contains(value)) searches.add(value);
    }
    if (searches.isNotEmpty) {
      userSettings['recentSearches'] = searches.take(20).toList();
    }
    return (
      history: history,
      favorites: favorites,
      states: states,
      checks: checks,
      librarySynced: synced,
      librarySite: site,
      userSettings: userSettings,
    );
  }

  Future<void> _writeLibraryFiles(_LibraryData data) async {
    final history = data.history.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    await _write(_historyFile, [
      for (final entry in history.take(300)) entry.toJson(),
    ]);
    await _write(_favoritesFile, [
      for (final drama in data.favorites.values) drama.toJson(),
    ]);
    await _write(_followStatesFile, {
      for (final entry in data.states.entries)
        if (data.favorites.containsKey(entry.key))
          entry.key: entry.value.toJson(),
    });
    await _write(_followChecksFile, {
      for (final entry in data.checks.entries)
        if (data.favorites.containsKey(entry.key))
          entry.key: entry.value.toJson(),
    });
    await _write(_librarySyncFile, {
      for (final entry in data.librarySynced.entries)
        entry.key: entry.value.toList(),
    });
    await _write(_librarySiteFile, {
      for (final entry in data.librarySite.entries)
        entry.key: [for (final drama in entry.value) drama.toJson()],
    });
    await _write(_userSettingsFile, data.userSettings);
  }

  Future<void> _migrate() async {
    final snapshot = LocalSnapshot(preferences);
    String? text(String key) => snapshot.getString(key);
    T decoded<T>(String? raw, T fallback) {
      try {
        final value = raw == null ? null : jsonDecode(raw);
        return value is T ? value : fallback;
      } catch (_) {
        return fallback;
      }
    }

    String key(String name, String id) =>
        id == 'default' ? name : 'profile.$id.$name';
    final rawProfiles = text('profiles');
    if (rawProfiles == null &&
        (text('activeProfile') != null ||
            snapshot.values.keys.any((key) => key.startsWith('profile.')))) {
      throw FormatException(zh('已有用户配置缺失'));
    }
    final profiles = rawProfiles == null
        ? [
            _LegacyProfile('default', true, {
              'id': 'default',
              'name': zh('管理员'),
              'admin': true,
              'sources': <String>[],
              'download': true,
              'salt': '',
              'pinHash': '',
            }),
          ]
        : _readLegacyProfiles(jsonDecode(rawProfiles));
    final contents = <String, Object?>{
      _settingsFile: {
        'displayMode': ?text('displayMode'),
        'themeMode': ?text('themeMode'),
        'sourceSwitches': decoded<Map>(text('sourceSwitches'), {}),
        for (final entry in _movedFlags.entries)
          if (preferences.get(entry.key) case final bool value)
            entry.value: value,
        for (final name in _movedTexts)
          if (preferences.get(name) case final String value) name: value,
      },
      _usersFile: {
        'profiles': [for (final profile in profiles) profile.row],
        'active': text('activeProfile') ?? 'default',
        'forceLogin': ?snapshot.getBool('forceLogin'),
      },
    };
    for (final profile in profiles) {
      final id = profile.id;
      final checks = preferences.get('followChecks.$id');
      contents.addAll({
        _legacyUserFile(id, 'history'): readJsonList(text(key('history', id))),
        _legacyUserFile(id, 'favorites'): readJsonList(
          text(key('favorites', id)),
        ),
        _legacyUserFile(id, 'followStates'): decoded<Map>(
          text(key('followStates', id)),
          {},
        ),
        _legacyUserFile(id, 'followChecks'): decoded<Map>(
          checks is String ? checks : null,
          {},
        ),
        _legacyUserFile(id, 'settings'): {
          'source': ?text(key('source', id)),
          'playback': decoded<Map>(text(key('playback', id)), {}),
          'downloadPreferences': decoded<Map>(
            text(key('downloadPreferences', id)),
            {},
          ),
          'recentSearches': decoded<List>(text(key('recentSearches', id)), []),
        },
      });
    }
    await files.replaceAll(contents);
    await _removeLegacy();
  }

  Future<void> _removeLegacy() async {
    for (final key in preferences.getKeys().toList()) {
      if (LocalSnapshot.legacy(key) ||
          _movedFlags.containsKey(key) ||
          _movedTexts.contains(key)) {
        await preferences.remove(key);
      }
    }
  }

  Future<Object?> _readFile(String name) async {
    try {
      return await files.read(name);
    } on FormatException {
      DiaryService.add(zh('[存储] $name 内容无法解析，已改名保留，按空记录继续'));
      await files.quarantine(name).catchError((Object _) {});
      return null;
    }
  }

  Future<Map<String, Object?>> _readMap(String name) async =>
      _map(await _readFile(name));

  Future<void> _loadUser() async {
    _history.clear();
    _favorites.clear();
    _followStates.clear();
    _followChecks = {};
    _librarySynced = {};
    _librarySite = {};
    _userSettings = {};
    if (_configurationError != null) return;
    final data = _parseLibrary(
      history: await _readFile(_historyFile),
      favorites: await _readFile(_favoritesFile),
      states: await _readFile(_followStatesFile),
      checks: await _readFile(_followChecksFile),
      synced: await _readFile(_librarySyncFile),
      site: await _readFile(_librarySiteFile),
      userSettings: await _readFile(_userSettingsFile),
    );
    _history.addAll(data.history);
    _favorites.addAll(data.favorites);
    _followStates.addAll(data.states);
    _followChecks = data.checks;
    _librarySynced = data.librarySynced;
    _librarySite = data.librarySite;
    _userSettings = data.userSettings;
    _searchCache = await _readMap(_searchCacheFile);
    await _loadSyncFiles();
  }

  Future<void> _loadSyncFiles() async {
    final stateRaw = await _readFile(_syncStateFile);
    _syncState = stateRaw is Map
        ? SyncState.fromJson(Map<String, dynamic>.from(stateRaw))
        : SyncState();
    if (_syncState.deviceId.isEmpty) {
      _syncState.deviceId = DateTime.now().microsecondsSinceEpoch.toRadixString(
        16,
      );
    }
    final originsRaw = await _readFile(_moduleOriginsFile);
    if (originsRaw is Map) {
      _moduleOrigins = {
        for (final entry in originsRaw.entries)
          if (entry.key is String &&
              entry.value is String &&
              const {'store', 'builtin', 'local'}.contains(entry.value))
            entry.key as String: entry.value as String,
      };
    }
    final adultRaw = await _readFile(_moduleAdultFile);
    if (adultRaw is Map) {
      _moduleAdultSnapshot = {
        for (final entry in adultRaw.entries)
          if (entry.key is String && entry.value is bool)
            entry.key as String: entry.value as bool,
        // sourcesChanged 可能喺 load 完成前已寫入現行站源旗標，
        // 現行值優先，唔好俾舊檔蓋返。
        ..._moduleAdultSnapshot,
      };
    }
    _recordAdultSnapshot();
    final metaRaw = await _readFile(_syncMetaFile);
    if (metaRaw is Map) {
      _syncMeta = SyncMeta.fromJson(Map<String, dynamic>.from(metaRaw));
      return;
    }
    // 首次啟用同步書記：為現有資料賦 updatedAt（history 用
    // WatchEntry 自身時間、favoriteTags 用 addedAt、其餘用
    // 遷移時刻 T0）並全部標 dirty，首次配對時全量推送。
    final t0 = DateTime.now().millisecondsSinceEpoch;
    final meta = SyncMeta(lastIssuedMs: t0, migratedAt: t0);
    for (final entry in _history.values) {
      meta.touch(
        'history',
        entry.drama.id,
        updatedAt: entry.updatedAt.millisecondsSinceEpoch,
      );
    }
    for (final drama in _favorites.values) {
      meta.touch('tracking', drama.id, updatedAt: t0);
    }
    for (final entry in _librarySite.entries) {
      for (final drama in entry.value) {
        meta.touch(
          'favorites',
          syncFavoriteId(entry.key, drama.id),
          updatedAt: t0,
        );
      }
    }
    for (final key in _settings.keys) {
      if (syncExcludedGlobalKeys.contains(key)) continue;
      if (key == 'moduleSettings') {
        for (final source in moduleSettingsMap.entries) {
          for (final settingId in source.value.keys) {
            meta.touch(
              'settings',
              syncModuleSettingId(source.key, settingId),
              updatedAt: t0,
            );
          }
        }
      } else {
        meta.touch('settings', syncGlobalSettingId(key), updatedAt: t0);
      }
    }
    for (final key in _userSettings.keys) {
      if (syncExcludedUserKeys.contains(key) || key == 'favoriteTags') {
        continue;
      }
      meta.touch('settings', syncUserSettingId(key), updatedAt: t0);
    }
    for (final tag in _allStoredFavoriteTags()) {
      meta.touch(
        'settings',
        syncFavoriteTagId(tag.source, tag.tag),
        updatedAt: tag.addedAt > 0 ? tag.addedAt : t0,
      );
    }
    _syncMeta = meta;
    await _write(_syncMetaFile, meta.toJson());
  }

  void _block(String message) {
    _configurationError = message;
    _history.clear();
    _favorites.clear();
    _followStates.clear();
    _followChecks = {};
    _librarySynced = {};
    _librarySite = {};
    _userSettings = {};
    _epoch++;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void sourcesChanged() {
    _recordAdultSnapshot();
    _notify();
  }

  /// 將現行已註冊站源同 MacCMS 伺服器清單的成人旗標寫入快照
  /// （有變先寫檔）。卸載後快照保留，綠色模式判斷卸載模組的
  /// 記錄靠佢；重新安裝/更新會覆寫成最新旗標。
  void _recordAdultSnapshot() {
    final next = {..._moduleAdultSnapshot};
    var changed = false;
    void put(String id, bool adult) {
      if (id.isEmpty || next[id] == adult) return;
      next[id] = adult;
      changed = true;
    }

    for (final site in SourceSite.allValues) {
      put(site.id, site.adult || (site.live && !site.livePublic));
    }
    for (final row in macCmsServerSources) {
      final id = row['id'] as String? ?? '';
      if (id.isNotEmpty) put(id, adultFlagOf(id) ?? row['adult'] == true);
    }
    if (!changed) return;
    _moduleAdultSnapshot = next;
    // 快照寫檔失敗唔阻站源刷新；下次 sourcesChanged 會再試。
    _queue(() => _write(_moduleAdultFile, next)).catchError((Object _) {});
  }

  /// 安裝流程直接記錄單一模組的成人旗標（同快照同一份檔）。
  Future<void> recordAdultSnapshot(String id, bool adult) => _queue(() async {
    if (id.isEmpty || _moduleAdultSnapshot[id] == adult) return;
    _moduleAdultSnapshot = {..._moduleAdultSnapshot, id: adult};
    await _write(_moduleAdultFile, _moduleAdultSnapshot);
  });

  /// 已記錄的成人旗標快照；冇記錄回 null。
  bool? adultSnapshotOf(String source) => _moduleAdultSnapshot[source];

  ({Map<String, int> follows, Map<String, int> history})
  missingSourceRecords() {
    Map<String, int> count(Iterable<String> sources) {
      final counts = <String, int>{};
      for (final source in sources) {
        if (!SourceSite.isAvailable(source)) {
          counts[source] = (counts[source] ?? 0) + 1;
        }
      }
      return counts;
    }

    if (locked) return (follows: const {}, history: const {});
    // 綠色模式：成人源同判斷唔到（冇快照）的缺源記錄唔入提示，
    // 數量同源名都唔洩露；已知正常源照出。
    bool hintVisible(String source) =>
        recordSourceVisible(source, unknownVisible: false);
    return (
      follows: count(
        _favorites.values.map((drama) => drama.source).where(hintVisible),
      ),
      history: count(
        _history.values.map((entry) => entry.drama.source).where(hintVisible),
      ),
    );
  }

  Future<void> _write(String name, Object? value) async {
    try {
      await files.write(name, value);
    } catch (_) {
      throw StateError(zh('未能保存，原有记录已保留；请检查存储空间和权限后重试'));
    }
  }

  /// ⇄ 跨模組搜尋持久快取（fix25，7 日）：獨立檔存本機，
  /// 唔入同步。key 由呼叫方定（番號／劇名），value 係
  /// 可 JSON 化嘅 Map，入面要有 at 毫秒時間戳俾過期判斷。
  Map<String, Object?> get searchCache => Map.unmodifiable(_searchCache);

  Future<void> saveSearchCacheEntry(String key, Map<String, Object?> value) {
    return _queue(() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      _searchCache[key] = value;
      // 剪走過期（>7 日）同超量條目，唔好無限脹。
      _searchCache.removeWhere((_, entry) {
        final at = entry is Map ? entry['at'] : null;
        return at is! num || now - at > 7 * 24 * 3600 * 1000;
      });
      while (_searchCache.length > 200) {
        _searchCache.remove(_searchCache.keys.first);
      }
      await _write(_searchCacheFile, _searchCache);
    });
  }

  String? get configurationError => _configurationError;

  /// 本地記錄鎖定狀態：只喺配置損壞待恢復時成立（單用戶後
  /// 已冇登入閘門）。
  bool get locked => _configurationError != null;
  int get profileEpoch => _epoch;

  bool get canDownload => !locked;

  Future<List<String>> eraseAll(Future<List<String>> Function() wipe) async {
    var leftover = const <String>[];
    await _queue(() async {
      _requireWritable();
      leftover = await wipe();
      _erased = true;
      await preferences.clear();
    });
    return leftover;
  }

  bool allowsSource(String source) =>
      !locked &&
      // fix25：日本AV 內建源唔入 SourceSite 清單，收藏作品
      // 要認佢，唔係 toggleFavorite 靜默 no-op。
      (source == 'javbus' ||
          source == 'tmdb' ||
          SourceSite.isAvailable(source)) &&
      sourceEnabled(source);

  /// 綠色模式（顯示成人內容關閉）。
  bool get greenMode => !showAdultContent;

  /// 站源的成人旗標：true 成人、false 正常、null 判斷唔到
  /// （未安裝又冇快照）。判斷次序：TMDB 豁免（綠色刻意保留，
  /// 跟贊助門檻）、日本AV 內建源當成人、已註冊站源的 adult
  /// 或未申報 livePublic 的直播模組、MacCMS 伺服器清單 adult
  /// 同核心註冊取聯集（任一邊標成人即成人）、最後用卸載快照。
  bool? adultFlagOf(String source) {
    if (source == 'tmdb') return false;
    if (source == javbusSourceId) return true;
    bool? known;
    for (final site in SourceSite.allValues) {
      if (site.id != source) continue;
      known = site.adult || (site.live && !site.livePublic);
      break;
    }
    for (final row in macCmsServerSources) {
      if (row['id'] != source) continue;
      if (row['adult'] == true) return true;
      known ??= false;
    }
    if (known == true) return true;
    return known ?? _moduleAdultSnapshot[source];
  }

  bool isAdultSource(String source) => adultFlagOf(source) ?? false;

  /// 記錄層綠色模式 predicate：成人記錄成條隱藏（標題、來源
  /// chips、counts、badge、空狀態數量一律唔出），記錄本身保留，
  /// 關閉綠色模式即刻返嚟。只過濾清單/counts 顯示，唔改
  /// isFavorite/watched 真值，同步同內部寫入行未過濾路徑。
  /// [unknownVisible] 決定判斷唔到（卸載又冇快照）的源點處理：
  /// 已安裝記錄本身已俾 allowsSource 擋走，唔受影響；下載、
  /// 缺源提示、同步 counts 等卸載記錄仍會出嘅面傳 false
  /// fail-closed，寧願綠色下暫時唔出都唔洩露。
  bool recordSourceVisible(String source, {bool unknownVisible = true}) {
    if (showAdultContent) return true;
    final adult = adultFlagOf(source);
    if (adult == null) return unknownVisible;
    return !adult;
  }

  List<SourceSite> get sources {
    final pinned = pinnedSources;
    final latency = sortSourcesByLatency ? sourceLatency : const {};
    final list = SourceSite.values
        .where((site) => allowsSource(site.id))
        .toList();
    if (pinned.isEmpty && latency.isEmpty) return list;
    list.sort((a, b) {
      final ai = pinned.indexOf(a.id);
      final bi = pinned.indexOf(b.id);
      if (ai >= 0 && bi >= 0) return ai.compareTo(bi);
      if (ai >= 0) return -1;
      if (bi >= 0) return 1;
      final al = latency[a.id];
      final bl = latency[b.id];
      if (al != null && bl != null) return al.compareTo(bl);
      if (al != null) return -1;
      if (bl != null) return 1;
      return 0;
    });
    return list;
  }

  /// 探索頁可選的來源：申報了 live 的直播模組改由直播區進入，
  /// 唔喺探索頁來源清單重複出現（模組商店照舊列出）；MacCMS
  /// 通用源只喺影視庫分頁出現，唔入發現頁；收起嘅源亦唔出現
  /// （搜尋仍可揀，見 [sources]）。綠色模式（成人內容關閉）下
  /// adult 源唔入清單：當前源係 adult 時 [source] 自然跌返
  /// 第一個可用源，發現頁目錄唔會照出成人源。
  List<SourceSite> get exploreSources => sources
      .where(
        (site) =>
            (showAdultContent || !site.adult) &&
            !site.live &&
            !site.macCms &&
            !site.tabOnly &&
            !collapsedSources.contains(site.id),
      )
      .toList();
  List<SourceSite> get permittedSources => [if (!locked) ...SourceSite.values];

  bool sourceEnabled(String source) => switch (_settings['sourceSwitches']) {
    final Map switches when switches[source] is bool =>
      switches[source] as bool,
    _ => true,
  };

  Future<void> setSourceEnabled(String source, bool enabled) {
    if (!SourceSite.isAvailable(source)) {
      return Future.error(StateError(zh('站源无效')));
    }
    final epoch = _epoch;
    return _queue(() async {
      _requireWritable();
      if (epoch != _epoch) throw StateError(zh('数据已变更，请重试'));
      final switches = {..._map(_settings['sourceSwitches']), source: enabled};
      await _saveSettings({..._settings, 'sourceSwitches': switches});
    });
  }

  List<String> get sourceOrder =>
      _list(_settings['sourceOrder']).whereType<String>().toList();

  /// 源欄置頂：排喺所有站源最前（按清單次序）。
  List<String> get pinnedSources =>
      _list(_settings['pinnedSources']).whereType<String>().toList();

  /// 源欄收起：唔喺探索選源出現，但搜尋仍可揀。
  List<String> get collapsedSources =>
      _list(_settings['collapsedSources']).whereType<String>().toList();

  Future<void> setPinnedSources(List<String> ids) =>
      _setting('pinnedSources', ids);
  Future<void> setCollapsedSources(List<String> ids) =>
      _setting('collapsedSources', ids);

  /// 健康檢查量到嘅站源延遲（毫秒）：冇量過嘅唔喺入面。
  Map<String, int> get sourceLatency => switch (_settings['sourceLatency']) {
    final Map raw => {
      for (final entry in raw.entries)
        if (entry.key is String && entry.value is num)
          entry.key as String: (entry.value as num).round(),
    },
    _ => const {},
  };

  Future<void> setSourceLatency(Map<String, int> value) =>
      _setting('sourceLatency', value);

  /// 按健康檢查延遲排站源（置頂仍然最前）。
  bool get sortSourcesByLatency => _flag('sortSourcesByLatency', false);
  Future<void> setSortSourcesByLatency(bool value) =>
      _setting('sortSourcesByLatency', value);

  /// 本機登入/驗證完成時間（裝置/IP 綁定，唔同步，見
  /// syncExcludedGlobalKeys）：{source: {verified, loginSaved}}，
  /// 值係 epoch 毫秒。登入與驗證中心用嚟顯示「已驗證 · 時間」同
  /// 模組查唔到登入狀態時嘅「已保存登入狀態」。
  Map<String, Map<String, int>> get _authStatusAt =>
      switch (_settings['authStatusAt']) {
        final Map raw => {
          for (final entry in raw.entries)
            if (entry.key is String && entry.value is Map)
              entry.key as String: {
                for (final inner in (entry.value as Map).entries)
                  if (inner.key is String && inner.value is num)
                    inner.key as String: (inner.value as num).round(),
              },
        },
        _ => const {},
      };

  DateTime? _authTime(String source, String kind) {
    final ms = _authStatusAt[source]?[kind];
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  DateTime? verifiedAt(String source) => _authTime(source, 'verified');
  DateTime? loginSavedAt(String source) => _authTime(source, 'loginSaved');

  /// 呢個 source 之前登記過 WebView 橋接（撞挑戰驗證過）嘅時間：
  /// 持久旗，restore 當 browserFetch 處理。跟 authStatusAt 一齊
  /// 本機唔同步；清除登入狀態（clearAuthStatus）一併清走。
  DateTime? bridgeNeededAt(String source) => _authTime(source, 'bridgeNeeded');

  Future<void> _markAuthStatus(String source, String kind) {
    final all = {
      for (final entry in _authStatusAt.entries) entry.key: {...entry.value},
    };
    (all[source] ??= {})[kind] = DateTime.now().millisecondsSinceEpoch;
    return _setting('authStatusAt', all);
  }

  Future<void> markVerified(String source) =>
      _markAuthStatus(source, 'verified');
  Future<void> markLoginSaved(String source) =>
      _markAuthStatus(source, 'loginSaved');
  Future<void> markBridgeNeeded(String source) =>
      _markAuthStatus(source, 'bridgeNeeded');

  /// 清除 Cookie / 登出時清走該站源嘅本機登入/驗證時間。
  Future<void> clearAuthStatus(String source) {
    if (!_authStatusAt.containsKey(source)) return Future.value();
    final all = {
      for (final entry in _authStatusAt.entries)
        if (entry.key != source) entry.key: {...entry.value},
    };
    return _setting('authStatusAt', all);
  }

  /// 演員頭像外部補完用嘅 TMDB API Key（用戶自備，裝置本地、
  /// 唔同步，見 syncExcludedGlobalKeys）。空 = 唔用 TMDB。
  String get tmdbApiKey => switch (_settings['tmdbApiKey']) {
    final String key => key,
    _ => '',
  };

  Future<void> setTmdbApiKey(String key) async {
    await _setting('tmdbApiKey', key.trim());
    // 入咗新 key 之後，之前查唔到嘅名要重新查（唔清負快取
    // 會永久出佔位圖）。
    await _clearNegativeCastAvatars();
  }

  /// 演員頭像外部補完用嘅 ThePornDB token（用戶自備，裝置
  /// 本地、唔同步）。空 = 唔用 ThePornDB。
  String get theporndbToken => switch (_settings['theporndbToken']) {
    final String token => token,
    _ => '',
  };

  Future<void> setTheporndbToken(String token) async {
    await _setting('theporndbToken', token.trim());
    await _clearNegativeCastAvatars();
  }

  /// 演員頭像查詢快取（演員名 → 頭像 URL）。負結果存
  /// `@<epochMs>`，7 日後過期自動重查——之前存空字串永久
  /// 有效，網絡失敗一次／未入 key 時查過就永遠出佔位圖。
  /// 裝置本地、唔同步，上限 500 條，超出淘汰最舊。
  /// [webdav]：WebDAV 專用鏈用獨立 key（`webdav:<名>`），唔同
  /// 其他鏈共用——正常鏈查錯咗嘅相（正快取無過期）唔可以漏入
  /// WebDAV；WebDAV 查到嘅相亦唔寫入共用 key。
  static const _castAvatarNegativeTtl = Duration(days: 7);

  static String _castAvatarCacheKey(String name, {bool webdav = false}) {
    final key = name.trim();
    return webdav ? 'webdav:$key' : key;
  }

  Map<String, String> get _castAvatarCache =>
      switch (_settings['castAvatarCache']) {
        final Map raw => {
          for (final entry in raw.entries)
            if (entry.key is String && entry.value is String)
              entry.key as String: entry.value as String,
        },
        _ => const {},
      };

  static bool _isNegativeCastAvatar(String value) =>
      value.isEmpty || value.startsWith('@');

  /// 未查過（或負快取已過期）回 null；查過冇回空字串；有回 URL。
  String? castAvatarCached(String name, {bool webdav = false}) {
    final value = _castAvatarCache[_castAvatarCacheKey(name, webdav: webdav)];
    if (value == null) return null;
    if (!value.startsWith('@')) {
      // 舊版空字串負快取：當已過期，畀佢重查一次。
      return value.isEmpty ? null : value;
    }
    final at = int.tryParse(value.substring(1));
    if (at == null) return null;
    final age = DateTime.now().millisecondsSinceEpoch - at;
    return age < _castAvatarNegativeTtl.inMilliseconds ? '' : null;
  }

  Future<void> cacheCastAvatar(String name, String url, {bool webdav = false}) {
    if (name.trim().isEmpty) return Future<void>.value();
    final key = _castAvatarCacheKey(name, webdav: webdav);
    final value = url.isEmpty
        ? '@${DateTime.now().millisecondsSinceEpoch}'
        : url;
    final all = {..._castAvatarCache, key: value};
    while (all.length > 500) {
      all.remove(all.keys.first);
    }
    return _setting('castAvatarCache', all);
  }

  /// 清走所有負快取（改 TMDB key／ThePornDB token 時用）。
  Future<void> _clearNegativeCastAvatars() {
    final all = {..._castAvatarCache}
      ..removeWhere((_, value) => _isNegativeCastAvatar(value));
    if (all.length == _castAvatarCache.length) return Future<void>.value();
    return _setting('castAvatarCache', all);
  }

  Future<void> setSourceOrder(List<String> order) {
    if (order.any((id) => !validSourceId(id))) {
      return Future.error(StateError(zh('站源无效')));
    }
    final epoch = _epoch;
    return _queue(() async {
      _requireWritable();
      if (epoch != _epoch) throw StateError(zh('数据已变更，请重试'));
      final merged = {...order, ...sourceOrder}.take(1000).toList();
      await _saveSettings({..._settings, 'sourceOrder': merged});
    });
  }

  List<String> _restoredModules = const [];

  List<String> takeRestoredModules() {
    final modules = _restoredModules;
    _restoredModules = const [];
    return modules;
  }

  Map<String, FollowCheck> get followChecks => Map.of(_followChecks);

  /// 指定站源的已同步收藏 id 集合（同步引擎 diff 用）。
  Set<String> librarySyncedIds(String source) => {...?_librarySynced[source]};

  /// 指定站源的本地收藏（未經 allowsSource 過濾，同步引擎 diff 用）。
  List<Drama> favoritesOfSource(String source) =>
      _favorites.values.where((drama) => drama.source == source).toList();

  /// 將站方收藏合併入本地追劇：addOrUpdate 新增（連 FollowState）或
  /// 以 Drama.merge 更新元數據；removeIds 移除（只應傳入已同步過的
  /// id）。20000 部上限：超額的新項目跳過不加（已存在的更新照做）。
  /// epoch 不符（已切換用戶）時不寫入。
  Future<void> applyLibraryMerge(
    String source, {
    required List<Drama> addOrUpdate,
    required Set<String> removeIds,
    required int epoch,
  }) {
    return _queue(() async {
      if (locked || epoch != _epoch || !allowsSource(source)) return;
      final entries = Map.of(_favorites);
      final states = Map.of(_followStates);
      var changed = false;
      for (final drama in addOrUpdate) {
        if (drama.source != source || drama.id.isEmpty) continue;
        final existing = entries[drama.id];
        if (existing == null) {
          if (entries.length >= 20000) continue;
          entries[drama.id] = drama;
          states[drama.id] = FollowState.initial(drama);
          changed = true;
        } else {
          entries[drama.id] = existing.merge(drama);
          changed = true;
        }
      }
      for (final id in removeIds) {
        if (entries[id]?.source == source) {
          entries.remove(id);
          states.remove(id);
          changed = true;
        }
      }
      if (!changed) return;
      await _saveStates(states);
      await _saveFavorites(entries);
      _notify();
    });
  }

  /// 儲存指定站源的已同步 id 集合。
  Future<void> saveLibrarySynced(
    String source,
    Set<String> ids, {
    required int epoch,
  }) => _queue(() async {
    if (locked || epoch != _epoch) return;
    final next = Map.of(_librarySynced);
    if (ids.isEmpty) {
      next.remove(source);
    } else {
      next[source] = {...ids};
    }
    await _write(_librarySyncFile, {
      for (final entry in next.entries) entry.key: entry.value.toList(),
    });
    _librarySynced = next;
  });

  /// 指定站源的帳號收藏清單（site list；站源被停用/未允許時回空）。
  List<Drama> librarySiteItems(String source) =>
      allowsSource(source) && recordSourceVisible(source)
      ? List.unmodifiable(_librarySite[source] ?? const <Drama>[])
      : const [];

  /// 指定項目是否在站源帳號收藏清單入面（詳情頁「收藏」掣狀態用；
  /// 不經 allowsSource 過濾，掣本身只在 library 站源顯示）。
  bool inLibrarySite(String source, String dramaId) =>
      _librarySite[source]?.any((drama) => drama.id == dramaId) ?? false;

  /// 成份替換指定站源的帳號收藏清單（pull-only 同步拉齊後呼叫；
  /// 拉取失敗時唔好呼叫，保留舊清單）。20000 部上限，同追劇一致。
  Future<void> saveLibrarySite(
    String source,
    List<Drama> items, {
    required int epoch,
  }) => _queue(() async {
    if (locked || epoch != _epoch || !allowsSource(source)) return;
    final seen = <String>{};
    final kept = <Drama>[];
    for (final drama in items) {
      if (drama.source != source || drama.id.isEmpty) continue;
      if (!seen.add(drama.id)) continue;
      kept.add(drama);
      if (kept.length >= 20000) break;
    }
    final next = Map.of(_librarySite);
    if (kept.isEmpty) {
      next.remove(source);
    } else {
      next[source] = kept;
    }
    if (!_applyingSync) {
      final previous = _librarySite[source] ?? const <Drama>[];
      final newIds = {for (final drama in kept) drama.id};
      for (final drama in kept) {
        // 站方拉取刷新一律 bump：收藏以最新拉取為準（LWW）。
        _syncMeta.touch(
          'favorites',
          syncFavoriteId(source, drama.id),
          nowMs: _nowMs(),
        );
      }
      for (final drama in previous) {
        if (!newIds.contains(drama.id)) {
          _syncMeta.tombstone(
            'favorites',
            syncFavoriteId(source, drama.id),
            nowMs: _nowMs(),
          );
        }
      }
    }
    await _write(_librarySiteFile, {
      for (final entry in next.entries)
        entry.key: [for (final drama in entry.value) drama.toJson()],
    });
    _librarySite = next;
    if (!_applyingSync) await _saveSyncMeta();
    _notify();
  });

  /// 逐項更新帳號收藏清單（詳情頁「收藏」掣 write-through 成功後
  /// 呼叫）：present=true 加入（已在清單則以新元數據更新），
  /// false 移除。
  Future<void> setLibrarySiteItem(
    String source,
    Drama drama, {
    required bool present,
    required int epoch,
  }) => _queue(() async {
    if (locked || epoch != _epoch || !allowsSource(source)) return;
    if (drama.source != source || drama.id.isEmpty) return;
    final items = [...?_librarySite[source]];
    final index = items.indexWhere((item) => item.id == drama.id);
    if (present) {
      if (index >= 0) {
        items[index] = items[index].merge(drama);
      } else {
        if (items.length >= 20000) return;
        items.add(drama);
      }
    } else {
      if (index < 0) return;
      items.removeAt(index);
    }
    final next = Map.of(_librarySite);
    if (items.isEmpty) {
      next.remove(source);
    } else {
      next[source] = items;
    }
    if (!_applyingSync) {
      final id = syncFavoriteId(source, drama.id);
      if (present) {
        _syncMeta.touch('favorites', id, nowMs: _nowMs());
      } else {
        _syncMeta.tombstone('favorites', id, nowMs: _nowMs());
      }
    }
    await _write(_librarySiteFile, {
      for (final entry in next.entries)
        entry.key: [for (final item in entry.value) item.toJson()],
    });
    _librarySite = next;
    if (!_applyingSync) await _saveSyncMeta();
    _notify();
  });

  Future<void> saveFollowChecks(
    Map<String, FollowCheck> checks, {
    required int epoch,
  }) => _queue(() async {
    if (locked || epoch != _epoch) return;
    final kept = {
      for (final entry in checks.entries)
        if (_favorites.containsKey(entry.key)) entry.key: entry.value,
    };
    await _write(_followChecksFile, {
      for (final entry in kept.entries) entry.key: entry.value.toJson(),
    });
    _followChecks = kept;
  });

  List<WatchEntry> get history =>
      _history.values
          .where(
            (entry) =>
                allowsSource(entry.drama.source) &&
                recordSourceVisible(entry.drama.source),
          )
          .toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  List<Drama> get favorites => _favorites.values
      .where(
        (drama) =>
            allowsSource(drama.source) && recordSourceVisible(drama.source),
      )
      .toList()
      .reversed
      .toList();
  List<Drama> get follows => favorites;
  WatchEntry? watched(String id) {
    final entry = _history[id];
    return entry != null && allowsSource(entry.drama.source) ? entry : null;
  }

  bool isFavorite(String id) =>
      _favorites[id] != null && allowsSource(_favorites[id]!.source);
  FollowState? following(String id) =>
      isFavorite(id) ? _followStates[id] : null;

  bool _flag(String key, bool fallback) => switch (_settings[key]) {
    final bool value => value,
    _ => fallback,
  };

  String get displayMode {
    final value = _settings['displayMode'];
    return _displayModes.contains(value) ? value as String : 'auto';
  }

  String get themeMode {
    final value = _settings['themeMode'];
    return _themeModes.contains(value) ? value as String : 'system';
  }

  /// 主題風格：classic 原版／neon 新版霓虹。新裝（無記錄）預設新版。
  String get themeStyle {
    final value = _settings['themeStyle'];
    return _themeStyles.contains(value) ? value as String : 'neon';
  }

  String get chineseScript {
    final value = _settings['chineseScript'];
    return chineseScriptModes.containsKey(value)
        ? value as String
        : 'traditional';
  }

  bool get followSystemColor => _flag('followSystemColor', true);
  ThemeColor get themeColor =>
      ThemeColor.byName(_settings['themeColor']) ?? ThemeColor.olive;
  bool get sideBarExpanded => preferences.getBool('sideBarExpanded') ?? true;
  bool get playerWide => preferences.getBool('playerWide') ?? false;
  double get playerVolume => preferences.getDouble('playerVolume') ?? 100;
  ({double left, double top, double extent})? get miniWindow {
    final values = preferences
        .getString('miniWindow')
        ?.split(',')
        .map(double.tryParse)
        .toList();
    if (values == null || values.length != 3 || values.contains(null)) {
      return null;
    }
    return (left: values[0]!, top: values[1]!, extent: values[2]!);
  }

  bool get televisionKeyboard => _flag('televisionKeyboard', false);
  bool get historyTab => _flag('historyTab', true);
  bool get heroResume => _flag('heroResume', true);
  bool get heroFeatured => _flag('heroFeatured', true);

  /// 進入模組時首頁頂部 hero 顯示邊種：'featured' 今日推薦（預設，
  /// 同舊行為一致）或 'resume' 繼續觀看。只決定優先次序，兩個
  /// hero 各自嘅開關（heroResume／heroFeatured）仍然有效。
  String get heroMode {
    final value = _settings['heroMode'];
    return heroModes.containsKey(value) ? value as String : 'featured';
  }

  bool get pureBlack => _flag('pureBlack', false);
  String get glassMode {
    final value = _settings['glassMode'];
    return glassModes.containsKey(value) ? value as String : 'standard';
  }

  Future<void> togglePinnedSource(String id) {
    final next = List<String>.of(pinnedSources);
    if (!next.remove(id)) next.add(id);
    return _setting('pinnedSources', next);
  }

  int get autoCleanCacheLimitMb {
    final raw = _settings['autoCleanCacheLimitMb'];
    final value = raw is num ? raw.toInt() : 512;
    return autoCleanCacheLimits.containsKey(value) ? value : 512;
  }

  /// 顯示成人內容（18+ 片源）：關閉即綠色模式——限制級站源喺
  /// 選源/搜尋/直播入面隱藏。預設開（同舊行為一致）。
  bool get showAdultContent => _flag('showAdultContent', true);

  /// 底部欄收納開關（預設開＝喺底部欄顯示；關＝收納去「我的」
  /// 頁入口行）。全域 settings，自動同步＋入備份白名單。
  bool tabBarShown(StowableTab tab) => _flag(stowSettingKey(tab), true);
  bool get tabBarMaccms => tabBarShown(StowableTab.maccms);
  bool get tabBarLive => tabBarShown(StowableTab.live);
  bool get tabBarFollow => tabBarShown(StowableTab.follow);
  bool get tabBarTmdb => tabBarShown(StowableTab.tmdb);
  bool get tabBarJavbus => tabBarShown(StowableTab.javbus);

  /// 底部 tab 次序（fix25 第 15 樣）：拖拉排序，存全域
  /// settings 自動同步＋入備份。未知/重複名剔走，缺嘅
  /// 按預設次序補返尾，唔會唔見 tab。
  static const defaultTabOrder = [
    'explore',
    'maccms',
    'live',
    'follow',
    'tmdb',
    'javbus',
    'mine',
  ];
  List<String> get tabOrder {
    final raw = _settings['tabOrder'];
    final seen = <String>{};
    return [
      if (raw is List)
        for (final name in raw)
          if (name is String &&
              defaultTabOrder.contains(name) &&
              seen.add(name))
            name,
      for (final name in defaultTabOrder)
        if (seen.add(name)) name,
    ];
  }

  /// 女優追蹤記錄：user settings list，自動同步（唔喺
  /// syncExcludedUserKeys）＋入備份 library 白名單。
  List<ActressFollow> get actressFollows => [
    for (final row in _list(_userSettings['actressFollows']))
      ?ActressFollow.fromJson(row),
  ];

  Future<void> setActressFollows(List<ActressFollow> follows) => _userSetting(
    'actressFollows',
    [for (final follow in follows) follow.toJson()],
  );

  // 追蹤清單所有寫入都喺 queue 入面讀最新清單先計，唔喺
  // queue 外面影低舊清單再成份寫回：新作檢查查好耐，期間
  // 用戶 toggle TMDB 演員，舊清單寫回會覆蓋嗰次 toggle。
  Future<void> _writeActressFollows(List<ActressFollow> follows) async {
    await _writeUserSettings({
      ..._userSettings,
      'actressFollows': [for (final follow in follows) follow.toJson()],
    });
    _notify();
  }

  Future<void> toggleActressFollow({
    required String id,
    required String name,
    String avatar = '',
  }) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final follows = actressFollows;
      await _writeActressFollows(
        follows.any((follow) => follow.id == id)
            ? [
                for (final follow in follows)
                  if (follow.id != id) follow,
              ]
            : [...follows, ActressFollow(id: id, name: name, avatar: avatar)],
      );
    });
  }

  Future<void> markActressSeen(String id) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final follows = actressFollows;
      if (!follows.any((follow) => follow.id == id && follow.hasNew)) return;
      await _writeActressFollows([
        for (final follow in follows)
          follow.id == id ? markActressSeenFollow(follow) : follow,
      ]);
    });
  }

  /// 日本AV新作檢查結果寫回：喺 queue 入面以最新清單合併
  /// （見 mergeActressCheckResults），檢查期間嘅 toggle／
  /// 標記已睇唔會俾舊 snapshot 覆蓋。
  Future<void> applyActressCheckResults({
    required List<ActressFollow> snapshot,
    required Map<String, ActressFollow> checked,
  }) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch || checked.isEmpty) return;
      final current = actressFollows;
      final merged = mergeActressCheckResults(current, snapshot, checked);
      if (jsonEncode([for (final f in merged) f.toJson()]) ==
          jsonEncode([for (final f in current) f.toJson()])) {
        return;
      }
      await _writeActressFollows(merged);
    });
  }

  /// 內置思源黑體：關閉改用系統原生字體。
  bool get useBundledFont => _flag('useBundledFont', true);

  /// 漫畫閱讀模式：'single' 單頁 / 'dual' 雙頁 / 'scroll' 條漫。
  String get comicReadMode {
    final value = _settings['comicReadMode'];
    return value == 'single' || value == 'dual' ? value as String : 'scroll';
  }

  /// 漫畫自動翻頁間隔（秒）。（自動播放功能已移除，保留讀取兼容舊設定。）
  int get comicAutoInterval {
    final value = _settings['comicAutoInterval'];
    return value is int && value >= 2 && value <= 30 ? value : 5;
  }

  /// 漫畫顯示比例：0 = 適應寬度，否則為固定比例（1.0 / 1.25 / 1.5 / 2.0）。
  double get comicZoomRatio {
    final value = _settings['comicZoomRatio'];
    return value is num && value >= 0 && value <= 4 ? value.toDouble() : 0;
  }

  bool get blurCoversButton => _flag('blurCoversButton', false);

  /// 分頁專用「模糊限制級封面」開關：按分頁鍵（探索頁 'explore'、
  /// 影視庫 scopeKey）分開記，存 settings（跟同步／備份走）。
  bool blurAdultCoversFor(String tab) {
    final tabs = _settings['blurAdultCoversTabs'];
    return tabs is Map && tabs[tab] == true;
  }

  String get blurCoversLaunch => switch (_settings['blurCoversLaunch']) {
    final String mode when coverBlurLaunchModes.containsKey(mode) => mode,
    _ => _flag('blurCoversOnLaunch', false) ? 'all' : 'off',
  };
  bool get blurAllCovers => _flag('blurAllCovers', true);
  String get coverCardAspect {
    final value = _settings['coverCardAspect'];
    return coverCardAspectModes.containsKey(value)
        ? value as String
        : 'portrait';
  }

  /// 目錄顯示方式（全域，預設 'grid' 卡片網格；'list' 一行一行）。
  /// 存 settings，跟同步／備份走；重開 app 後維持；所有用
  /// DramaSliverGrid 嘅目錄（探索頁、文件夾、搜尋、演員作品）共用。
  String get catalogDisplayMode =>
      _settings['catalogDisplayMode'] == 'list' ? 'list' : 'grid';

  /// 小說閱讀器字體大小（14–26，預設 18）；存 settings 同步，
  /// 全裝置一致。
  double get novelFontSize => switch (_settings['novelReaderFontSize']) {
    final num value => value.toDouble().clamp(14, 26).toDouble(),
    _ => 18,
  };

  /// 小說閱讀器行距（緊湊 1.6／標準 1.9／寬鬆 2.2，預設 1.9）。
  double get novelLineHeight => switch (_settings['novelReaderLineHeight']) {
    final num value when {1.6, 1.9, 2.2}.contains(value.toDouble()) =>
      value.toDouble(),
    _ => 1.9,
  };

  /// 小說閱讀器背景主題序號（0 紙白／1 護眼／2 羊皮／3 夜間，
  /// 預設 0）。
  int get novelTheme => switch (_settings['novelReaderTheme']) {
    final int value when value >= 0 && value <= 3 => value,
    _ => 0,
  };

  /// 豎屏短視頻 feed 全域靜音（預設有聲）。
  bool get shortVideoMuted => _flag('shortVideoMuted', false);

  /// 卡片封面比例可按「站源|分類」逐頁覆蓋，未設定時用模組
  /// manifest 申報的 coverAspect 預設，再冇先用全域預設。
  String coverCardAspectFor(String sourceId, String categoryId) {
    final aspects = _settings['coverCardAspects'];
    if (aspects is Map) {
      final value = aspects['$sourceId|$categoryId'];
      if (coverCardAspectModes.containsKey(value)) return value as String;
    }
    final declared = SourceSite.byId(sourceId).coverAspect;
    if (coverCardAspectModes.containsKey(declared)) return declared;
    return coverCardAspect;
  }

  /// 模組設定值（manifest settings 申報）：按站源存
  /// {source: {settingId: value}}，入 settings.json 跟備份走；
  /// 核心經 syncModuleSettings 同步後供 host.settings() 讀取。
  Map<String, Map<String, dynamic>> get moduleSettingsMap {
    final raw = _settings['moduleSettings'];
    if (raw is! Map) return const {};
    return {
      for (final entry in raw.entries)
        if (entry.key is String && entry.value is Map)
          entry.key as String: Map<String, dynamic>.from(entry.value as Map),
    };
  }

  Map<String, dynamic> moduleSettingValues(String source) =>
      moduleSettingsMap[source] ?? const {};

  /// 伺服器派落嚟嘅 MacCMS 預置清單快取（GET /maccms/sources）：
  /// [{id, name, api, adult}]。開 app/登入時由 StoreGate 刷新，
  /// 攞唔到就用返快取；未攞過就係空（模組用內置預設地址）。
  List<Map<String, dynamic>> get macCmsServerSources {
    final raw = _settings['maccmsServerSources'];
    if (raw is! List) return const [];
    return [
      for (final row in raw)
        if (row is Map) Map<String, dynamic>.from(row),
    ];
  }

  Future<void> setMacCmsServerSources(
    List<Map<String, dynamic>> sources,
  ) async {
    await _setting('maccmsServerSources', sources);
    _recordAdultSnapshot();
  }

  /// 搜尋頁專用比例，未設定時跟全域預設，唔會改動全域值。
  String get coverCardAspectSearch {
    final value = _settings['coverCardAspectSearch'];
    return coverCardAspectModes.containsKey(value)
        ? value as String
        : coverCardAspect;
  }

  bool get checkUpdates => _flag('checkUpdates', true);

  /// 背景自動驗證（+210，第 9 項按需為主）：開模組嗰陣自動驗證，
  /// 加 403 補驗。預設開；裝置本地設定，唔同步。
  bool get backgroundAutoVerify => _flag('backgroundAutoVerify', true);
  bool get autoExport => _flag('exportAfterDownload', false);
  bool get deleteAfterAutoExport => _flag('deleteAfterAutoExport', false);
  bool get deleteAfterManualExport => _flag('deleteAfterManualExport', false);
  bool get shareUsage => _flag('shareUsage', true);
  int get acceptedTerms => switch (_settings['acceptedTerms']) {
    final int version => version,
    _ => 0,
  };

  /// 新手教學（+217）：已睇過嘅教學版本同各錨定引導標記，
  /// 本機唔同步（見 syncExcludedGlobalKeys）。
  int get onboardingSeenVersion => switch (_settings['onboardingVersion']) {
    final int version => version,
    _ => 0,
  };
  bool coachSeen(CoachTip tip) => _flag(tip.settingsKey, false);
  String get ignoredUpdate => switch (_settings['ignoredUpdate']) {
    final String version => version,
    _ => '',
  };

  String get source {
    if (locked) return '';
    final value = _userSettings['source'];
    if (value is String && value.isNotEmpty) {
      if (exploreSources.any((site) => site.id == value)) return value;
      // 冷啟動註冊表未齊（加密模組 key 未到／同步未完成）時，
      // 上次源未註冊或未可用：保留上次源，ExploreFeed 會停喺
      // pending skeleton 等註冊表，唔好跌去第一個探索源
      // （內置紅果）閃一下再跳返去，開 App 感覺卡。
      if (!SourceSite.byId(value).available) return value;
    }
    // 探索頁當前來源唔可以係直播模組（改由直播區入）或 MacCMS
    // 通用源（只喺影視庫入）：舊設定指住呢啲源（已知而且可用
    // 但唔入探索清單）時退回第一個探索來源。
    return exploreSources.firstOrNull?.id ?? '';
  }

  DownloadPreferences get downloadPreferences {
    if (locked) return const DownloadPreferences();
    try {
      return DownloadPreferences.fromJson(
        Map<String, dynamic>.from(_userSettings['downloadPreferences'] as Map),
      );
    } catch (_) {
      return const DownloadPreferences();
    }
  }

  PlaybackPreferences get playbackPreferences {
    if (locked) return const PlaybackPreferences();
    try {
      return PlaybackPreferences.fromJson(
        Map<String, dynamic>.from(_userSettings['playback'] as Map),
      );
    } catch (_) {
      return const PlaybackPreferences();
    }
  }

  /// 未過濾的搜尋歷史（內部寫入路徑用：綠色模式下搜尋/刪除
  /// 單條唔可以清走成份記錄）。
  List<String> get _storedRecentSearches {
    if (locked) return const [];
    return _list(
      _userSettings['recentSearches'],
    ).whereType<String>().take(20).toList();
  }

  /// 綠色模式下成個「最近搜索」唔出（搜尋詞本身可能係成人
  /// 內容，冇來源可以逐條判斷）；記錄保留，關閉綠色即返嚟。
  List<String> get recentSearches =>
      greenMode ? const [] : _storedRecentSearches;

  List<FavoriteTag> get favoriteTags {
    if (locked) return const [];
    final entries = <FavoriteTag>[];
    for (final row in _rows(_userSettings['favoriteTags'])) {
      try {
        final item = FavoriteTag.fromJson(row);
        if (item.source.isNotEmpty &&
            item.tag.isNotEmpty &&
            allowsSource(item.source) &&
            recordSourceVisible(item.source)) {
          entries.add(item);
        }
      } catch (_) {}
    }
    entries.sort((a, b) => b.addedAt.compareTo(a.addedAt));
    return entries;
  }

  List<FavoriteTag> _allStoredFavoriteTags() {
    final entries = <FavoriteTag>[];
    for (final row in _rows(_userSettings['favoriteTags'])) {
      try {
        final item = FavoriteTag.fromJson(row);
        if (item.source.isNotEmpty && item.tag.isNotEmpty) {
          entries.add(item);
        }
      } catch (_) {}
    }
    return entries;
  }

  bool isFavoriteTag(String source, String tag) {
    final clean = tag.trim();
    if (clean.isEmpty || !allowsSource(source)) return false;
    // 真值語意同 isFavorite 一致：綠色模式只隱藏清單顯示，
    // 詳情頁星標狀態唔跟住變，唔好誤刪已收藏標籤。
    return _allStoredFavoriteTags().any(
      (item) => item.source == source && item.tag == clean,
    );
  }

  // ---- 同步 diff 捕捉（寫入層 old-vs-new 對比，唔改呼叫點）----

  int _nowMs() => DateTime.now().millisecondsSinceEpoch;

  Future<void> _saveSyncMeta() async {
    await _write(_syncMetaFile, _syncMeta.toJson());
    if (_syncMeta.hasDirty) onSyncDirty?.call();
  }

  void _diffGlobalSettings(
    Map<String, Object?> oldSettings,
    Map<String, Object?> newSettings,
  ) {
    final keys = {...oldSettings.keys, ...newSettings.keys};
    for (final key in keys) {
      if (syncExcludedGlobalKeys.contains(key)) continue;
      if (key == 'moduleSettings') {
        final oldMap = _map(oldSettings[key]);
        final newMap = _map(newSettings[key]);
        for (final source in {...oldMap.keys, ...newMap.keys}) {
          final oldValues = _map(oldMap[source]);
          final newValues = _map(newMap[source]);
          for (final settingId in {...oldValues.keys, ...newValues.keys}) {
            final id = syncModuleSettingId(source, settingId);
            if (!newValues.containsKey(settingId)) {
              _syncMeta.tombstone('settings', id, nowMs: _nowMs());
            } else if (jsonEncode(oldValues[settingId]) !=
                jsonEncode(newValues[settingId])) {
              _syncMeta.touch('settings', id, nowMs: _nowMs());
            }
          }
        }
        continue;
      }
      if (!newSettings.containsKey(key)) {
        _syncMeta.tombstone(
          'settings',
          syncGlobalSettingId(key),
          nowMs: _nowMs(),
        );
      } else if (jsonEncode(oldSettings[key]) != jsonEncode(newSettings[key])) {
        _syncMeta.touch('settings', syncGlobalSettingId(key), nowMs: _nowMs());
      }
      if (key == 'sourceSwitches' || key == 'sourceOrder') {
        final ids = <String>{
          ..._map(oldSettings['sourceSwitches']).keys,
          ..._map(newSettings['sourceSwitches']).keys,
          ..._list(oldSettings['sourceOrder']).whereType<String>(),
          ..._list(newSettings['sourceOrder']).whereType<String>(),
        };
        for (final id in ids) {
          _syncMeta.touch('modules', id, nowMs: _nowMs());
        }
      }
    }
  }

  void _diffUserSettings(
    Map<String, Object?> oldSettings,
    Map<String, Object?> newSettings,
  ) {
    final keys = {...oldSettings.keys, ...newSettings.keys};
    for (final key in keys) {
      if (syncExcludedUserKeys.contains(key)) continue;
      if (key == 'favoriteTags') {
        Map<String, FavoriteTag> byId(Object? raw) {
          final result = <String, FavoriteTag>{};
          for (final row in _rows(raw)) {
            try {
              final tag = FavoriteTag.fromJson(row);
              if (tag.source.isNotEmpty && tag.tag.isNotEmpty) {
                result[tag.id] = tag;
              }
            } catch (_) {}
          }
          return result;
        }

        final oldTags = byId(oldSettings[key]);
        final newTags = byId(newSettings[key]);
        for (final tag in newTags.values) {
          final id = syncFavoriteTagId(tag.source, tag.tag);
          final previous = oldTags[tag.id];
          if (previous == null || previous.addedAt != tag.addedAt) {
            _syncMeta.touch(
              'settings',
              id,
              updatedAt: tag.addedAt > 0 ? tag.addedAt : _nowMs(),
            );
          }
        }
        for (final tag in oldTags.values) {
          if (!newTags.containsKey(tag.id)) {
            _syncMeta.tombstone(
              'settings',
              syncFavoriteTagId(tag.source, tag.tag),
              nowMs: _nowMs(),
            );
          }
        }
        continue;
      }
      if (!newSettings.containsKey(key)) {
        _syncMeta.tombstone(
          'settings',
          syncUserSettingId(key),
          nowMs: _nowMs(),
        );
      } else if (jsonEncode(oldSettings[key]) != jsonEncode(newSettings[key])) {
        _syncMeta.touch('settings', syncUserSettingId(key), nowMs: _nowMs());
      }
    }
  }

  Future<void> _writeUserSettings(Map<String, Object?> settings) async {
    if (!_applyingSync) _diffUserSettings(_userSettings, settings);
    await _write(_userSettingsFile, settings);
    _userSettings = settings;
    if (!_applyingSync) await _saveSyncMeta();
  }

  Future<void> _saveSettings(Map<String, Object?> settings) async {
    if (!_applyingSync) _diffGlobalSettings(_settings, settings);
    await _write(_settingsFile, settings);
    _settings = settings;
    SourceSite.arrange(sourceOrder);
    if (!_applyingSync) await _saveSyncMeta();
    _notify();
  }

  Future<void> _setting(String key, Object value) =>
      _queue(() => _saveSettings({..._settings, key: value}));

  Future<void> _userSetting(String key, Object value) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(zh('数据已变更，请重试'));
      await _writeUserSettings({..._userSettings, key: value});
      _notify();
    });
  }

  Future<void> rememberSearch(String text) {
    final query = text.trim();
    if (query.isEmpty || query.runes.length > 80) return Future.value();
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final entries = [
        query,
        ..._storedRecentSearches.where(
          (entry) => normalizedSearchText(entry) != normalizedSearchText(query),
        ),
      ].take(20).toList();
      await _writeUserSettings({..._userSettings, 'recentSearches': entries});
      _notify();
    });
  }

  Future<void> clearRecentSearches() =>
      _userSetting('recentSearches', const <String>[]);

  Future<void> forgetSearch(String query) => _userSetting('recentSearches', [
    for (final entry in _storedRecentSearches)
      if (entry != query) entry,
  ]);

  Future<bool> toggleFavoriteTag(String source, String tag) {
    final clean = tag.trim();
    if (clean.isEmpty || clean.runes.length > 80 || !allowsSource(source)) {
      return Future.value(false);
    }
    final epoch = _epoch;
    var added = false;
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final existing = _allStoredFavoriteTags();
      final id = '$source:$clean';
      final had = existing.any((item) => item.id == id);
      final updated = [
        for (final item in existing)
          if (item.id != id) item,
        if (!had)
          FavoriteTag(
            source: source,
            tag: clean,
            addedAt: DateTime.now().millisecondsSinceEpoch,
          ),
      ];
      if (!had && updated.length > 500) {
        throw StateError(zh('收藏标签数量已达上限，请先整理'));
      }
      await _writeUserSettings({
        ..._userSettings,
        'favoriteTags': [for (final item in updated) item.toJson()],
      });
      added = !had;
      _notify();
    }).then((_) => added);
  }

  Future<void> removeFavoriteTags(Set<String> ids) {
    if (ids.isEmpty) return Future.value();
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final existing = _allStoredFavoriteTags();
      final updated = [
        for (final item in existing)
          if (!ids.contains(item.id)) item,
      ];
      if (updated.length == existing.length) return;
      await _writeUserSettings({
        ..._userSettings,
        'favoriteTags': [for (final item in updated) item.toJson()],
      });
      _notify();
    });
  }

  Future<void> setSource(String value) {
    if (!allowsSource(value)) return Future.error(StateError('站源不可用'));
    return _userSetting('source', value);
  }

  /// 分頁專用站源選擇（例如 MacCMS 分頁）：同探索頁嘅全域 [source]
  /// 分開存（鍵 `source:<key>`），只喺 [scope] 入面揀；存咗嘅值唔喺
  /// scope 或者站源唔可用時退回 scope 入面第一個可用站源。
  String scopedSource(String key, List<String> scope) {
    if (locked) return '';
    final value = _userSettings['source:$key'];
    if (value is String && scope.contains(value) && allowsSource(value)) {
      return value;
    }
    return scope.where(allowsSource).firstOrNull ?? '';
  }

  Future<void> setScopedSource(String key, String value) {
    if (!allowsSource(value)) return Future.error(StateError('站源不可用'));
    return _userSetting('source:$key', value);
  }

  Future<void> setDisplayMode(String value) => _displayModes.contains(value)
      ? _setting('displayMode', value)
      : Future.value();
  Future<void> setThemeMode(String value) => _themeModes.contains(value)
      ? _setting('themeMode', value)
      : Future.value();
  Future<void> setThemeStyle(String value) => _themeStyles.contains(value)
      ? _setting('themeStyle', value)
      : Future.value();
  Future<void> setChineseScript(String value) =>
      chineseScriptModes.containsKey(value)
      ? _setting('chineseScript', value)
      : Future.value();
  Future<void> setFollowSystemColor(bool value) =>
      _setting('followSystemColor', value);
  Future<void> setThemeColor(ThemeColor value) =>
      _setting('themeColor', value.name);
  Future<void> setSideBarExpanded(bool value) => _queue(() async {
    await preferences.setBool('sideBarExpanded', value);
    _notify();
  });
  Future<void> setPlayerWide(bool value) => _queue(() async {
    await preferences.setBool('playerWide', value);
    _notify();
  });
  Future<void> setPlayerVolume(double value) =>
      _queue(() => preferences.setDouble('playerVolume', value));
  Future<void> setMiniWindow(
    ({double left, double top, double extent}) value,
  ) => _queue(
    () => preferences.setString(
      'miniWindow',
      '${value.left},${value.top},${value.extent}',
    ),
  );
  Future<void> setTelevisionKeyboard(bool value) =>
      _setting('televisionKeyboard', value);
  Future<void> setHistoryTab(bool value) => _setting('historyTab', value);
  Future<void> setHeroResume(bool value) => _setting('heroResume', value);
  Future<void> setHeroFeatured(bool value) => _setting('heroFeatured', value);
  Future<void> setHeroMode(String value) => heroModes.containsKey(value)
      ? _setting('heroMode', value)
      : Future.value();
  Future<void> setPureBlack(bool value) => _setting('pureBlack', value);
  Future<void> setGlassMode(String value) => glassModes.containsKey(value)
      ? _setting('glassMode', value)
      : Future.value();
  Future<void> setAutoCleanCacheLimitMb(int value) =>
      autoCleanCacheLimits.containsKey(value)
      ? _setting('autoCleanCacheLimitMb', value)
      : Future.value();
  Future<void> setShowAdultContent(bool value) =>
      _setting('showAdultContent', value);
  Future<void> setTabBarShown(StowableTab tab, bool value) =>
      _setting(stowSettingKey(tab), value);
  Future<void> setTabOrder(List<String> order) => _setting('tabOrder', order);
  Future<void> setUseBundledFont(bool value) =>
      _setting('useBundledFont', value);
  Future<void> setComicReadMode(String value) =>
      _setting('comicReadMode', value);
  Future<void> setComicAutoInterval(int value) =>
      _setting('comicAutoInterval', value);
  Future<void> setComicZoomRatio(double value) =>
      _setting('comicZoomRatio', value);
  Future<void> setBlurCoversButton(bool value) =>
      _setting('blurCoversButton', value);
  Future<void> setBlurAdultCoversFor(String tab, bool value) => _setting(
    'blurAdultCoversTabs',
    {..._map(_settings['blurAdultCoversTabs']), tab: value},
  );
  Future<void> setBlurCoversLaunch(String value) =>
      coverBlurLaunchModes.containsKey(value)
      ? _setting('blurCoversLaunch', value)
      : Future.value();
  Future<void> setBlurAllCovers(bool value) => _setting('blurAllCovers', value);
  Future<void> setCoverCardAspect(String value) =>
      coverCardAspectModes.containsKey(value)
      ? _setting('coverCardAspect', value)
      : Future.value();
  Future<void> setCatalogDisplayMode(String value) =>
      value == 'grid' || value == 'list'
      ? _setting('catalogDisplayMode', value)
      : Future.value();
  Future<void> setNovelFontSize(double value) =>
      _setting('novelReaderFontSize', value.clamp(14, 26).toDouble());
  Future<void> setNovelLineHeight(double value) =>
      {1.6, 1.9, 2.2}.contains(value)
      ? _setting('novelReaderLineHeight', value)
      : Future.value();
  Future<void> setNovelTheme(int value) => value >= 0 && value <= 3
      ? _setting('novelReaderTheme', value)
      : Future.value();
  Future<void> setShortVideoMuted(bool value) =>
      _setting('shortVideoMuted', value);
  Future<void> setCoverCardAspectFor(
    String sourceId,
    String categoryId,
    String value,
  ) => coverCardAspectModes.containsKey(value)
      ? _queue(
          () => _saveSettings({
            ..._settings,
            'coverCardAspects': {
              ..._map(_settings['coverCardAspects']),
              '$sourceId|$categoryId': value,
            },
          }),
        )
      : Future.value();
  Future<void> setCoverCardAspectSearch(String value) =>
      coverCardAspectModes.containsKey(value)
      ? _setting('coverCardAspectSearch', value)
      : Future.value();

  /// 搜尋頁勾選嘅站源 id 清單。null 表示從未設定（搜尋頁用
  /// 全部已開啟站源做預設）；空清單表示使用者明確全不選。
  List<String>? get searchSources {
    final value = _settings['searchSources'];
    if (value is! List) return null;
    return value.whereType<String>().toList();
  }

  Future<void> setSearchSources(List<String> ids) =>
      _setting('searchSources', ids);

  /// 搜尋結果「合併季數」：開（預設）同 seriesId 嘅多季／
  /// 多版本合併成一張卡；關就逐條獨立顯示。存 settings，
  /// 同其他搜尋偏好（searchSources、coverCardAspectSearch）
  /// 一樣跟同步／備份走，唔入排除清單。
  bool get searchMergeSeasons => _flag('searchMergeSeasons', true);

  Future<void> setSearchMergeSeasons(bool value) =>
      _setting('searchMergeSeasons', value);
  Future<void> setModuleSetting(String source, String id, Object? value) =>
      _queue(
        () => _saveSettings({
          ..._settings,
          'moduleSettings': {
            ...moduleSettingsMap,
            source: {...moduleSettingValues(source), id: value},
          },
        }),
      );
  Future<void> setCheckUpdates(bool value) => _setting('checkUpdates', value);

  Future<void> setBackgroundAutoVerify(bool value) =>
      _setting('backgroundAutoVerify', value);
  Future<void> setAutoExport(bool value) =>
      _setting('exportAfterDownload', value);
  Future<void> setDeleteAfterAutoExport(bool value) =>
      _setting('deleteAfterAutoExport', value);
  Future<void> setDeleteAfterManualExport(bool value) =>
      _setting('deleteAfterManualExport', value);
  Future<void> setShareUsage(bool value) => _setting('shareUsage', value);
  Future<void> setAcceptedTerms(int version) =>
      _setting('acceptedTerms', version);
  Future<void> setOnboardingSeenVersion(int version) =>
      _setting('onboardingVersion', version);
  Future<void> setCoachSeen(CoachTip tip) => _setting(tip.settingsKey, true);

  /// 老用戶升級：教學同全部引導一次過標記睇過，唔騷擾。
  Future<void> markOnboardingSeenForExistingUser() => _queue(
    () => _saveSettings({
      ..._settings,
      'onboardingVersion': onboardingVersion,
      for (final tip in CoachTip.values) tip.settingsKey: true,
    }),
  );

  /// 說明頁「重看新手教學」：重置引導標記，教學頁由呼叫方
  /// 推出；睇完會再寫返版本標記。
  Future<void> resetCoachTips() => _queue(
    () => _saveSettings({
      ..._settings,
      for (final tip in CoachTip.values) tip.settingsKey: false,
    }),
  );
  Future<void> setIgnoredUpdate(String version) =>
      _setting('ignoredUpdate', version);
  Future<void> setPlaybackPreferences(PlaybackPreferences value) {
    PlaybackPreferences.fromJson(value.toJson());
    return _userSetting('playback', value.toJson());
  }

  Future<void> setDownloadPreferences(DownloadPreferences value) {
    DownloadPreferences.fromJson(value.toJson());
    return _userSetting('downloadPreferences', value.toJson());
  }

  Future<void> _saveStates(Map<String, FollowState> states) async {
    if (!_applyingSync) {
      for (final entry in states.entries) {
        final previous = _followStates[entry.key];
        if (previous == null ||
            previous.knownEpisodes != entry.value.knownEpisodes ||
            previous.readEpisodes != entry.value.readEpisodes ||
            jsonEncode(previous.seriesSeasons) !=
                jsonEncode(entry.value.seriesSeasons)) {
          // 只追劇狀態變化先 bump；drama 元數據（標題/封面）
          // 刷新唔 bump（_saveFavorites 只處理增刪）。
          _syncMeta.touch('tracking', entry.key, nowMs: _nowMs());
        }
      }
    }
    await _write(_followStatesFile, {
      for (final entry in states.entries) entry.key: entry.value.toJson(),
    });
    _followStates
      ..clear()
      ..addAll(states);
    if (!_applyingSync) await _saveSyncMeta();
  }

  Future<void> _saveFavorites(Map<String, Drama> favorites) async {
    if (!_applyingSync) {
      for (final id in favorites.keys) {
        if (!_favorites.containsKey(id)) {
          _syncMeta.touch('tracking', id, nowMs: _nowMs());
        }
      }
      for (final id in _favorites.keys) {
        if (!favorites.containsKey(id)) {
          _syncMeta.tombstone('tracking', id, nowMs: _nowMs());
        }
      }
    }
    await _write(_favoritesFile, [
      for (final drama in favorites.values) drama.toJson(),
    ]);
    _favorites
      ..clear()
      ..addAll(favorites);
    if (!_applyingSync) await _saveSyncMeta();
  }

  Future<void> _saveHistory(
    Iterable<WatchEntry> entries, {
    bool tombstoneRemoved = false,
  }) async {
    final rows = entries.toList();
    if (!_applyingSync) {
      final newById = {for (final entry in rows) entry.drama.id: entry};
      for (final entry in rows) {
        final previous = _history[entry.drama.id];
        if (previous == null ||
            previous.episode != entry.episode ||
            previous.position != entry.position ||
            previous.duration != entry.duration) {
          _syncMeta.touch(
            'history',
            entry.drama.id,
            updatedAt: entry.updatedAt.millisecondsSinceEpoch,
          );
        }
      }
      for (final id in _history.keys) {
        if (newById.containsKey(id)) continue;
        if (tombstoneRemoved) {
          _syncMeta.tombstone('history', id, nowMs: _nowMs());
        } else {
          // 300 項截斷唔係刪除：只清書記，唔發墓碑。
          _syncMeta.forget('history', id);
        }
      }
    }
    await _write(_historyFile, [for (final entry in rows) entry.toJson()]);
    _history
      ..clear()
      ..addEntries(rows.map((entry) => MapEntry(entry.drama.id, entry)));
    if (!_applyingSync) await _saveSyncMeta();
  }

  Future<void> toggleFavorite(Drama drama) {
    final epoch = _epoch;
    return _queue(() async {
      if (!allowsSource(drama.source) || epoch != _epoch) return;
      final entries = Map.of(_favorites);
      final states = Map.of(_followStates);
      if (entries.containsKey(drama.id)) {
        entries.remove(drama.id);
        states.remove(drama.id);
      } else {
        if (entries.length >= 20000) throw StateError(zh('追剧数量已达上限，请先整理追剧'));
        entries[drama.id] = drama;
        states[drama.id] = FollowState.initial(drama);
      }
      await _saveStates(states);
      await _saveFavorites(entries);
      _notify();
    });
  }

  /// 已收藏項目 category 自癒：舊 TMDB 動漫收藏可能存咗
  /// 「剧集」（收藏嗰陣冇 genre 資料），詳情載完知正確分類
  /// 後回寫，追劇頁先入啱格。只改已存在項目嘅 category，
  /// 唔新增、唔郁追劇狀態；相同就唔寫。
  Future<void> healFavoriteCategory(String id, String category) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch || category.isEmpty) return;
      final existing = _favorites[id];
      if (existing == null || existing.category == category) return;
      final merged = existing.merge(
        Drama(id: id, source: existing.source, title: '', category: category),
      );
      await _saveFavorites(Map.of(_favorites)..[id] = merged);
      _notify();
    });
  }

  Future<void> removeFavorites(Set<String> ids) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) return;
      final removed = {
        for (final id in ids)
          if (_favorites[id] case final drama? when allowsSource(drama.source))
            id,
      };
      if (removed.isEmpty) return;
      await _saveStates(
        Map.of(_followStates)..removeWhere((id, _) => removed.contains(id)),
      );
      await _saveFavorites(
        Map.of(_favorites)..removeWhere((id, _) => removed.contains(id)),
      );
      _notify();
    });
  }

  Future<void> markUpdatesRead(String id) {
    final epoch = _epoch;
    return _queue(() async {
      if (!isFavorite(id) || epoch != _epoch) return;
      // 同步/備份嚟嘅收藏可能冇 followState：補建，唔好 ! 冧。
      final state = _followStates[id] ?? FollowState.initial(_favorites[id]!);
      await _saveStates(Map.of(_followStates)..[id] = state.markRead());
      _notify();
    });
  }

  Future<void> markSeriesSeasonRead(String id, String seasonId) {
    final epoch = _epoch;
    return _queue(() async {
      if (!isFavorite(id) || epoch != _epoch) return;
      final current = _followStates[id] ?? FollowState.initial(_favorites[id]!);
      final updated = current.markSeriesSeasonRead(seasonId);
      if (identical(current, updated)) return;
      await _saveStates(Map.of(_followStates)..[id] = updated);
      _notify();
    });
  }

  Future<void> saveWatch(WatchEntry entry, {bool quiet = false}) {
    final epoch = _epoch;
    return _queue(() async {
      if (!allowsSource(entry.drama.source) || epoch != _epoch) return;
      final id = entry.drama.id;
      // 跨裝置進度衝突：最新時間戳贏。舊裝置遲到嘅寫入（例如
      // 同步拉咗新進度之後，本地播放器嘅定期保存先到）唔可以
      // 覆蓋較新進度，否則手機睇一半、電腦接續嗰陣會倒退。
      final existing = _history[id];
      if (existing != null && existing.updatedAt.isAfter(entry.updatedAt)) {
        return;
      }
      final latest = _history.values.firstOrNull;
      final previous = _history[id]?.drama;
      final current = previous == null
          ? entry
          : WatchEntry(
              drama: previous.merge(entry.drama),
              episode: entry.episode,
              position: entry.position,
              duration: entry.duration,
              updatedAt: entry.updatedAt,
            );
      final sorted = [
        for (final other in _history.values)
          if (other.drama.id != id) other,
        current,
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      await _saveHistory(sorted.take(300));
      var changed =
          !quiet ||
          latest == null ||
          latest.drama.id != id ||
          latest.episode != current.episode ||
          jsonEncode(latest.drama) != jsonEncode(current.drama);
      if (_followStates[id] case final following?) {
        final state = following.observe(current.drama);
        if (jsonEncode(state) != jsonEncode(following)) {
          await _saveStates(Map.of(_followStates)..[id] = state);
          changed = true;
        }
        final favorite = _favorites[id]!;
        final merged = favorite.merge(current.drama);
        if (jsonEncode(merged) != jsonEncode(favorite)) {
          await _saveFavorites(Map.of(_favorites)..[id] = merged);
          changed = true;
        }
      }
      if (changed) _notify();
    });
  }

  Future<void> clearHistory() {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      await _saveHistory(const [], tombstoneRemoved: true);
      _notify();
    });
  }

  Future<void> removeHistory(Set<String> ids) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) return;
      final removed = {
        for (final id in ids)
          if (_history[id] case final entry?
              when allowsSource(entry.drama.source))
            id,
      };
      if (removed.isEmpty) return;
      await _saveHistory(
        _history.values.where((entry) => !removed.contains(entry.drama.id)),
        tombstoneRemoved: true,
      );
      _notify();
    });
  }

  Future<void> refreshDrama(Drama drama) => refreshDramas([drama]);

  Future<void> refreshDramas(Iterable<Drama> dramas) {
    final epoch = _epoch;
    final updates = dramas.toList();
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final favorites = Map.of(_favorites);
      final history = Map.of(_history);
      final states = Map.of(_followStates);
      var favoritesChanged = false, historyChanged = false;
      for (final drama in updates) {
        if (!allowsSource(drama.source)) continue;
        if (favorites[drama.id] case final favorite?) {
          final merged = favorite.merge(drama);
          if (jsonEncode(merged) != jsonEncode(favorite)) {
            favorites[drama.id] = merged;
            favoritesChanged = true;
          }
          states[drama.id] = (states[drama.id] ?? FollowState.initial(merged))
              .observe(merged);
        }
        if (history[drama.id] case final watched?) {
          final merged = watched.drama.merge(drama);
          if (jsonEncode(merged) != jsonEncode(watched.drama)) {
            history[drama.id] = WatchEntry(
              drama: merged,
              episode: watched.episode,
              position: watched.position,
              duration: watched.duration,
              updatedAt: watched.updatedAt,
            );
            historyChanged = true;
          }
        }
      }
      final candidates = <String, Drama>{
        for (final entry in history.values) entry.drama.id: entry.drama,
        ...favorites,
        for (final drama in updates)
          if (allowsSource(drama.source)) drama.id: drama,
      };
      for (final state in states.values) {
        for (final notice in state.seriesSeasons.values) {
          candidates.putIfAbsent(
            notice.id,
            () => Drama(
              id: notice.id,
              source: hongguoSourceId,
              sourceId: notice.id.substring(hongguoSourceId.length + 1),
              title: notice.title,
            ),
          );
        }
      }
      final favoriteIds = favorites.keys.toSet();
      for (final favorite in favorites.values) {
        if (favorite.source != hongguoSourceId || states[favorite.id] == null) {
          continue;
        }
        states[favorite.id] = observeHongguoSeriesSeasons(
          anchor: favorite,
          state: states[favorite.id]!,
          candidates: candidates.values,
          favoriteIds: favoriteIds,
        );
      }
      final statesChanged = jsonEncode(states) != jsonEncode(_followStates);
      if (!favoritesChanged && !historyChanged && !statesChanged) return;
      if (statesChanged) await _saveStates(states);
      if (favoritesChanged) await _saveFavorites(favorites);
      if (historyChanged) await _saveHistory(history.values);
      _notify();
    });
  }

  void _requireWritable() {
    if (locked) throw StateError(zh('记录已锁定'));
  }

  Future<String> exportBackup({Iterable<String> modules = const []}) async {
    await _writes.catchError((Object _) {});
    _requireWritable();
    final favorites = _list(await _readFile(_favoritesFile));
    final ids = {
      for (final row in favorites)
        if (row is Map) row['id'],
    };
    final content = jsonEncode({
      'schema': 2,
      'app': 'zhenguojian',
      'displayMode': displayMode,
      'themeMode': themeMode,
      'themeStyle': themeStyle,
      'chineseScript': chineseScript,
      'followSystemColor': followSystemColor,
      'themeColor': themeColor.name,
      'pureBlack': pureBlack,
      'glassMode': glassMode,
      'autoCleanCacheLimitMb': autoCleanCacheLimitMb,
      'pinnedSources': pinnedSources,
      'blurCoversButton': blurCoversButton,
      'blurCoversLaunch': blurCoversLaunch,
      'blurAllCovers': blurAllCovers,
      'blurAdultCoversTabs': _map(_settings['blurAdultCoversTabs']),
      'coverCardAspect': coverCardAspect,
      'coverCardAspects': _map(_settings['coverCardAspects']),
      'coverCardAspectSearch': coverCardAspectSearch,
      'checkUpdates': checkUpdates,
      'shareUsage': shareUsage,
      'exportAfterDownload': autoExport,
      'deleteAfterAutoExport': deleteAfterAutoExport,
      'deleteAfterManualExport': deleteAfterManualExport,
      'televisionKeyboard': televisionKeyboard,
      'tabBarMaccms': tabBarMaccms,
      'tabBarLive': tabBarLive,
      'tabBarFollow': tabBarFollow,
      'tabBarTmdb': tabBarTmdb,
      'tabBarJavbus': tabBarJavbus,
      'showAdultContent': showAdultContent,
      'tabOrder': tabOrder,
      'sourceSwitches': _map(_settings['sourceSwitches']),
      'sourceOrder': sourceOrder,
      'modules': modules.where(validSourceId).toSet().toList(),
      'library': {
        'history': _list(await _readFile(_historyFile)),
        'favorites': favorites,
        'followStates': _map(await _readFile(_followStatesFile))
          ..removeWhere((id, _) => !ids.contains(id)),
        'source': _userSettings['source'] is String
            ? _userSettings['source']
            : '',
        'playback': _map(_userSettings['playback']),
        'downloadPreferences': _map(_userSettings['downloadPreferences']),
        'recentSearches': _list(_userSettings['recentSearches']),
        'favoriteTags': _list(_userSettings['favoriteTags']),
        'actressFollows': _list(_userSettings['actressFollows']),
      },
    });
    if (utf8.encode(content).length > 8 * 1024 * 1024) {
      throw StateError(zh('备份超过 8 MiB 保存上限，请先整理记录；尚未写出备份文件'));
    }
    validateBackup(content);
    return content;
  }

  static bool? _backupBool(Object? value) => switch (value) {
    final bool v => v,
    final num v => v != 0,
    'true' || 'on' || '1' => true,
    'false' || 'off' || '0' => false,
    _ => null,
  };

  static List<String> _backupSourceIds(List<dynamic> raw) {
    final seen = <String>{};
    return [
      for (final id in raw)
        if (id is String && validSourceId(id) && seen.add(id)) id,
    ];
  }

  Map<String, dynamic> validateBackup(String content) {
    if (utf8.encode(content).length > 8 * 1024 * 1024) {
      throw FormatException(zh('备份文件过大'));
    }
    final data = jsonDecode(content) as Map<String, dynamic>;
    if (data['app'] != 'zhenguojian' ||
        (data['schema'] != 1 && data['schema'] != 2)) {
      throw FormatException(zh('不支持的备份格式'));
    }
    if (data['schema'] == 1) _readLegacyProfiles(data['profiles']);
    if (data.containsKey('themeMode') &&
        !_themeModes.contains(data['themeMode'])) {
      throw FormatException(zh('备份主题设置无效'));
    }
    if (data.containsKey('themeStyle') &&
        !_themeStyles.contains(data['themeStyle'])) {
      throw FormatException(zh('备份主题设置无效'));
    }
    if (data.containsKey('chineseScript') &&
        !chineseScriptModes.containsKey(data['chineseScript'])) {
      throw FormatException(zh('备份语言设置无效'));
    }
    if (data.containsKey('followSystemColor') &&
            data['followSystemColor'] is! bool ||
        data.containsKey('themeColor') &&
            ThemeColor.byName(data['themeColor']) == null) {
      throw FormatException(zh('备份主题色设置无效'));
    }
    if (data.containsKey('blurCoversLaunch') &&
        !coverBlurLaunchModes.containsKey(data['blurCoversLaunch'])) {
      throw FormatException(zh('备份封面模糊设置无效'));
    }
    if (data['blurAdultCoversTabs'] case final Object tabs) {
      if (tabs is! Map ||
          tabs.length > 20 ||
          tabs.entries.any(
            (entry) => entry.key is! String || entry.value is! bool,
          )) {
        throw FormatException(zh('备份封面模糊设置无效'));
      }
    }
    if (data.containsKey('coverCardAspect') &&
        !coverCardAspectModes.containsKey(data['coverCardAspect'])) {
      throw FormatException(zh('备份卡片封面设置无效'));
    }
    if (data.containsKey('coverCardAspectSearch') &&
        !coverCardAspectModes.containsKey(data['coverCardAspectSearch'])) {
      throw FormatException(zh('备份卡片封面设置无效'));
    }
    if (data['coverCardAspects'] case final Object aspects) {
      if (aspects is! Map ||
          aspects.length > 200 ||
          aspects.entries.any(
            (entry) =>
                entry.key is! String ||
                !(entry.key as String).contains('|') ||
                !coverCardAspectModes.containsKey(entry.value),
          )) {
        throw FormatException(zh('备份卡片封面设置无效'));
      }
    }
    if (_backupFlags.any(
      (key) => data.containsKey(key) && data[key] is! bool,
    )) {
      throw FormatException(zh('备份设置无效'));
    }
    // 舊版備份兼容：站源數目早已過百（商店 147 個），舊上限
    // 100 會令自己匯出嘅備份還原唔到；舊格式值（0/1、字串）
    // 同無效項逐項清洗跳過，唔好成份備份拒收。
    if (data['sourceSwitches'] case final Object switches) {
      if (switches is! Map || switches.length > 1000) {
        throw FormatException(zh('备份站源设置无效'));
      }
      data['sourceSwitches'] = <String, bool>{
        for (final entry in switches.entries)
          if (entry.key is String &&
              validSourceId(entry.key as String) &&
              _backupBool(entry.value) != null)
            entry.key as String: _backupBool(entry.value)!,
      };
    }
    if (data['sourceOrder'] case final Object order) {
      if (order is! List || order.length > 1000) {
        throw FormatException(zh('备份站源顺序无效'));
      }
      data['sourceOrder'] = _backupSourceIds(order);
    }
    if (data['pinnedSources'] case final Object pinned) {
      // 同 sourceOrder 一致：形狀壞就拒收，唔好原封不動存入
      // 設定俾之後嘅讀取逐處兜。
      if (pinned is! List || pinned.length > 1000) {
        throw FormatException(zh('备份置顶站源无效'));
      }
      data['pinnedSources'] = _backupSourceIds(pinned);
    }
    if (data['tabOrder'] case final Object order) {
      if (order is! List ||
          order.length > defaultTabOrder.length ||
          order.toSet().length != order.length ||
          order.any(
            (name) => name is! String || !defaultTabOrder.contains(name),
          )) {
        throw FormatException(zh('备份分頁顺序无效'));
      }
    }
    if (data['modules'] case final Object modules) {
      if (modules is! List || modules.length > 1000) {
        throw FormatException(zh('备份模块列表无效'));
      }
      data['modules'] = _backupSourceIds(modules);
    }
    if (data['schema'] == 2) {
      if (data['library'] is! Map) {
        throw FormatException(zh('备份记录无效'));
      }
      _validateLibrary(data['library'] as Map);
    } else {
      if (data['libraries'] is! Map) {
        throw FormatException(zh('备份记录无效'));
      }
      final libraries = data['libraries'] as Map;
      for (final profile in _readLegacyProfiles(data['profiles'])) {
        if (libraries[profile.id] is! Map) {
          throw FormatException(zh('备份记录无效'));
        }
        _validateLibrary(libraries[profile.id] as Map);
      }
    }
    return data;
  }

  void _validateLibrary(Map<dynamic, dynamic> library) {
    if (library['history'] is! List || library['favorites'] is! List) {
      throw FormatException(zh('备份记录无效'));
    }
    final history = library['history'] as List,
        favorites = library['favorites'] as List;
    if (history.length > 300 || favorites.length > 20000) {
      throw FormatException(zh('备份记录过多'));
    }
    for (final row in history) {
      WatchEntry.fromJson(Map<String, dynamic>.from(row as Map));
    }
    for (final row in favorites) {
      Drama.fromJson(Map<String, dynamic>.from(row as Map));
    }
    final states = library['followStates'] as Map? ?? {};
    final favoriteIds = favorites.map((row) => (row as Map)['id']).toSet();
    if (states.length > 20000 ||
        states.keys.any((id) => id is! String || !favoriteIds.contains(id))) {
      throw FormatException(zh('备份追剧状态无效'));
    }
    for (final row in states.values) {
      FollowState.fromJson(Map<String, dynamic>.from(row as Map));
    }
    if (library['source'] is! String) {
      throw FormatException(zh('备份设置无效'));
    }
    PlaybackPreferences.fromJson(
      Map<String, dynamic>.from(library['playback'] as Map? ?? {}),
    );
    DownloadPreferences.fromJson(
      Map<String, dynamic>.from(library['downloadPreferences'] as Map? ?? {}),
    );
    final searches = library['recentSearches'] as List? ?? [];
    if (searches.length > 20 ||
        searches.any((value) => value is! String || value.runes.length > 80)) {
      throw FormatException(zh('备份搜索记录无效'));
    }
    final savedTags = library['favoriteTags'] as List? ?? [];
    if (savedTags.length > 500) {
      throw FormatException(zh('备份收藏标签过多'));
    }
    for (final row in savedTags) {
      final item = FavoriteTag.fromJson(Map<String, dynamic>.from(row as Map));
      if (item.source.isEmpty ||
          !validSourceId(item.source) ||
          item.tag.isEmpty ||
          item.tag.runes.length > 80) {
        throw FormatException(zh('备份收藏标签无效'));
      }
    }
    // 女優/演員追蹤之前完全冇驗證：壞行入到追劇頁先出事，
    // 重複 id 令 counts 同 toggle 全部亂。驗證＋去重後先存。
    if (library['actressFollows'] case final Object rawFollows) {
      if (rawFollows is! List || rawFollows.length > 5000) {
        throw FormatException(zh('备份追踪记录无效'));
      }
      final seen = <String>{};
      final follows = <Map<String, dynamic>>[];
      for (final row in rawFollows) {
        final ActressFollow? follow;
        try {
          follow = ActressFollow.fromJson(row);
        } catch (_) {
          throw FormatException(zh('备份追踪记录无效'));
        }
        if (follow == null ||
            follow.knownSlugs.length > 5000 ||
            follow.newSlugs.length > 5000) {
          throw FormatException(zh('备份追踪记录无效'));
        }
        if (seen.add(follow.id)) follows.add(follow.toJson());
      }
      library['actressFollows'] = follows;
    }
  }

  Future<void> _installBackup(Map<String, dynamic> data) async {
    _LibraryData library;
    if (data['schema'] == 2) {
      final raw = data['library'] as Map;
      library = _parseLibrary(
        history: raw['history'],
        favorites: raw['favorites'],
        states: raw['followStates'] ?? {},
        checks: const {},
        synced: const {},
        site: const {},
        userSettings: {
          'source': raw['source'],
          'playback': raw['playback'] ?? {},
          'downloadPreferences': raw['downloadPreferences'] ?? {},
          'recentSearches': raw['recentSearches'] ?? [],
          'favoriteTags': raw['favoriteTags'] ?? [],
          'actressFollows': raw['actressFollows'] ?? [],
        },
      );
    } else {
      // 舊版多用戶備份：以管理員 profile 為主、其餘合併。
      final profiles = _readLegacyProfiles(data['profiles']);
      final libraries = data['libraries'] as Map;
      _LibraryData parse(_LegacyProfile profile) {
        final raw = libraries[profile.id] as Map;
        return _parseLibrary(
          history: raw['history'],
          favorites: raw['favorites'],
          states: raw['followStates'] ?? {},
          checks: const {},
          synced: const {},
          site: const {},
          userSettings: {
            'source': raw['source'],
            'playback': raw['playback'] ?? {},
            'downloadPreferences': raw['downloadPreferences'] ?? {},
            'recentSearches': raw['recentSearches'] ?? [],
            'favoriteTags': raw['favoriteTags'] ?? [],
          },
        );
      }

      library = parse(profiles.firstWhere((profile) => profile.admin));
      for (final profile in profiles) {
        if (profile.admin) continue;
        library = _mergeLibraries(library, parse(profile));
      }
    }
    final history = library.history.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final contents = <String, Object?>{
      _settingsFile: {
        ..._settings,
        'displayMode': _displayModes.contains(data['displayMode'])
            ? data['displayMode']
            : 'auto',
        if (data['themeMode'] case final String mode) 'themeMode': mode,
        if (data['themeStyle'] case final String style
            when _themeStyles.contains(style))
          'themeStyle': style,
        if (data['glassMode'] case final String gm
            when glassModes.containsKey(gm))
          'glassMode': gm,
        if (data['heroMode'] case final String hm
            when heroModes.containsKey(hm))
          'heroMode': hm,
        if (data['autoCleanCacheLimitMb'] case final num limit
            when autoCleanCacheLimits.containsKey(limit.toInt()))
          'autoCleanCacheLimitMb': limit.toInt(),
        if (data['chineseScript'] case final String script)
          'chineseScript': script,
        if (data['followSystemColor'] case final bool follow)
          'followSystemColor': follow,
        if (ThemeColor.byName(data['themeColor']) case final color?)
          'themeColor': color.name,
        for (final key in _backupFlags)
          if (data[key] case final bool value) key: value,
        if (data['sourceSwitches'] case final Map switches)
          'sourceSwitches': switches,
        if (data['sourceOrder'] case final List order) 'sourceOrder': order,
        if (data['tabOrder'] case final List order) 'tabOrder': order,
        if (data['pinnedSources'] case final List pinned)
          'pinnedSources': pinned,
        if (data['blurCoversLaunch'] case final String mode)
          'blurCoversLaunch': mode
        else if (data['blurCoversOnLaunch'] case final bool launch)
          'blurCoversLaunch': launch ? 'all' : 'off',
        if (data['blurAdultCoversTabs'] case final Map tabs)
          'blurAdultCoversTabs': tabs,
        if (data['coverCardAspect'] case final String aspect)
          'coverCardAspect': aspect,
        if (data['coverCardAspects'] case final Map aspects)
          'coverCardAspects': aspects,
        if (data['coverCardAspectSearch'] case final String aspect)
          'coverCardAspectSearch': aspect,
      },
      _usersFile: {
        'version': 2,
        'singleUser': true,
        'migratedFrom': 'backup',
        'migratedAt': DateTime.now().millisecondsSinceEpoch,
      },
      _historyFile: [for (final entry in history.take(300)) entry.toJson()],
      _favoritesFile: [
        for (final drama in library.favorites.values) drama.toJson(),
      ],
      _followStatesFile: {
        for (final entry in library.states.entries)
          if (library.favorites.containsKey(entry.key))
            entry.key: entry.value.toJson(),
      },
      _followChecksFile: const {},
      _librarySyncFile: const {},
      _librarySiteFile: const {},
      _userSettingsFile: library.userSettings,
    };
    try {
      // replaceAll 會清走同步書記檔：還原後需重新配對、全量推送。
      await files.replaceAll(contents);
    } catch (_) {
      throw StateError(zh('未能保存，原有记录已保留；请检查存储空间和权限后重试'));
    }
    await _removeLegacy();
    await _initialize();
    _restoredModules = [
      if (data['modules'] case final List modules) ...modules.cast<String>(),
    ];
    _epoch++;
    _notify();
  }

  Future<void> importBackup(String content) => _queue(() async {
    _requireWritable();
    await _installBackup(validateBackup(content));
  });

  Future<void> recoverBackup(String content) => _queue(() async {
    if (_configurationError == null) throw StateError(zh('请从设置中恢复备份'));
    await _installBackup(validateBackup(content));
  });

  Future<String> exportRecoveryData() async {
    if (_configurationError == null) throw StateError(zh('请从设置中导出备份'));
    return jsonEncode({
      'app': 'zhenguojian',
      'recovery': true,
      'values': {
        for (final key in preferences.getKeys())
          if (LocalSnapshot.legacy(key)) key: preferences.get(key),
      },
      'files': await files.dump(),
    });
  }

  // ---- 帳號同步 API（同步引擎用）----

  SyncState get syncState => _syncState;

  Future<void> saveSyncState(SyncState state) => _queue(() async {
    _syncState = state;
    await _write(_syncStateFile, state.toJson());
    _notify();
  });

  /// 各 collection 目前活項目數（同步狀態頁顯示）。
  /// 設定頁同步 counts。綠色模式下成人源的記錄唔計（數量都
  /// 唔洩露），判斷唔到來源的同樣唔計；同步本身照行未過濾
  /// 路徑，呢度只係顯示口徑。
  Map<String, int> syncCounts() {
    int count(String collection) {
      final ids = _syncMeta.items[collection]?.keys ?? const <String>[];
      if (!greenMode) return ids.length;
      var visible = 0;
      for (final id in ids) {
        // 女優追蹤係單一設定項：全部係日本AV女優時綠色下唔計，
        // 有 TMDB 演員先計（TMDB 綠色豁免）。
        if (collection == 'settings' && id == 'user:actressFollows') {
          if (actressFollows.any(
            (follow) => follow.id.startsWith('tmdb:person:'),
          )) {
            visible++;
          }
          continue;
        }
        final source = _syncItemSource(collection, id);
        if (source == null ||
            recordSourceVisible(source, unknownVisible: false)) {
          visible++;
        }
      }
      return visible;
    }

    return {
      'tracking': count('tracking'),
      'favorites': count('favorites'),
      'history': count('history'),
      'settings': count('settings'),
      'modules': count('modules'),
    };
  }

  /// 記錄模組安裝來源（安裝成功後由 applyModuleInstall 呼叫）。
  /// 卸載唔清記錄：該源的追劇/歷史記錄之後仍可按原來源判斷
  /// 可唔可以同步；重新安裝會覆寫。
  Future<void> recordModuleOrigin(String id, String origin) => _queue(() async {
    if (id.isEmpty || !const {'store', 'builtin', 'local'}.contains(origin)) {
      return;
    }
    if (_moduleOrigins[id] == origin) return;
    _moduleOrigins[id] = origin;
    await _write(_moduleOriginsFile, _moduleOrigins);
  });

  /// 已記錄的安裝來源；冇記錄回 null（舊安裝，待推斷）。
  String? moduleOriginOf(String id) => _moduleOrigins[id];

  /// 全部安裝來源記錄（同步引擎解析可同步源集合用）。
  Map<String, String> get moduleOrigins => Map.unmodifiable(_moduleOrigins);

  /// 已同步模組 payload（對賬用）：記錄咗但未裝到嘅模組要重試安裝，
  /// 唔可以當刪除出墓碑。
  Map<String, String> get syncedModulePayloads =>
      Map.unmodifiable(_syncMeta.modulePayloads);

  /// 模組清單變化時由引擎呼叫：以 payload JSON 做 diff，
  /// 有變才 touch（payload 存書記檔，下次 diff 用）。
  /// [excludedIds] 係唔同步的模組（本機側載）：唔入 payload，
  /// 亦唔出墓碑——佢哋唔屬於同步範圍，唔可以因為排除而
  /// 喺其他裝置被刪。
  Future<void> syncTouchModules(
    Map<String, String> payloads, {
    Set<String> excludedIds = const {},
  }) => _queue(() async {
    if (locked) return;
    // 防呆：瞬時空讀取（例如 modules() 暫時回空）唔可以
    // 觸發全量墓碑，否則會 mass-delete 所有模組。
    if (payloads.isEmpty && _syncMeta.modulePayloads.isNotEmpty) {
      return;
    }
    var changed = false;
    for (final entry in payloads.entries) {
      if (_syncMeta.modulePayloads[entry.key] != entry.value) {
        _syncMeta.modulePayloads[entry.key] = entry.value;
        _syncMeta.touch('modules', entry.key, nowMs: _nowMs());
        changed = true;
      }
    }
    for (final id in _syncMeta.modulePayloads.keys.toList()) {
      if (!payloads.containsKey(id)) {
        if (excludedIds.contains(id)) continue;
        _syncMeta.modulePayloads.remove(id);
        _syncMeta.tombstone('modules', id, nowMs: _nowMs());
        changed = true;
      }
    }
    if (changed) await _saveSyncMeta();
  });

  /// 由 drama id 抽來源（核心格式 `source:sourceId`）；抽唔到
  /// 回 null（當作無來源限制，照常同步，唔好誤殺舊格式記錄）。
  String? _dramaSourceFromId(String id) {
    final at = id.indexOf(':');
    if (at <= 0) return null;
    return id.substring(0, at);
  }

  /// 同步項目所屬來源；null 代表同模組來源無關（全域/用戶設定），
  /// 永遠同步。
  String? _syncItemSource(String collection, String id) {
    switch (collection) {
      case 'modules':
        return id;
      case 'tracking':
        return _favorites[id]?.source ?? _dramaSourceFromId(id);
      case 'history':
        return _history[id]?.drama.source ?? _dramaSourceFromId(id);
      case 'favorites':
        return parseSyncFavoriteId(id)?.source;
      case 'settings':
        final parsed = parseSyncSettingId(id);
        if (parsed == null) return null;
        return switch (parsed.scope) {
          'moduleSetting' || 'favoriteTag' => parsed.source,
          _ => null,
        };
      default:
        return null;
    }
  }

  /// 組出要推送的 dirty 項目（data 由現行資料即時生成；
  /// 已不存在的項目轉墓碑）。[syncableSources] 係可同步的
  /// 模組來源集合（store/builtin）：本機側載模組的模組項目、
  /// 追劇/收藏/歷史記錄同模組設定一律唔推送（連墓碑都唔出，
  /// 佢哋唔屬於同步範圍）。
  List<SyncItem> syncSnapshot({required Set<String> syncableSources}) {
    final items = <SyncItem>[];
    final tombstoned = {
      for (final item in _syncMeta.tombstones)
        '${item.collection}\u0000${item.id}',
    };
    for (final entry in _syncMeta.dirty.entries) {
      final collection = entry.key;
      for (final id in entry.value) {
        final source = _syncItemSource(collection, id);
        if (source != null && !syncableSources.contains(source)) {
          continue;
        }
        final ts = _syncMeta.localUpdatedAt(collection, id);
        final deleted = tombstoned.contains('$collection\u0000$id');
        Object? data;
        if (!deleted) {
          data = switch (collection) {
            'tracking' => switch (_favorites[id]) {
              final Drama drama => {
                'drama': drama.toJson(),
                'state':
                    _followStates[id]?.toJson() ??
                    FollowState.initial(drama).toJson(),
              },
              _ => null,
            },
            'history' => _history[id]?.toJson(),
            'favorites' => switch (parseSyncFavoriteId(id)) {
              final parsed? =>
                _librarySite[parsed.source]
                    ?.where((drama) => drama.id == parsed.dramaId)
                    .firstOrNull
                    ?.toJson(),
              _ => null,
            },
            'settings' => _settingPayload(id),
            'modules' => switch (_syncMeta.modulePayloads[id]) {
              final String payload => jsonDecode(payload),
              _ => null,
            },
            _ => null,
          };
        }
        // modules 冇 payload 又唔係明確墓碑時跳過成項：
        // payload 未 populate（例如 installed 標記缺失）唔可以
        // 被當成刪除，否則會 mass-tombstone 所有模組。
        if (collection == 'modules' && data == null && !deleted) {
          continue;
        }
        items.add(
          SyncItem(
            collection: collection,
            id: id,
            data: data,
            updatedAt: ts,
            deleted: deleted || data == null,
          ),
        );
      }
    }
    return items;
  }

  Object? _settingPayload(String id) {
    final parsed = parseSyncSettingId(id);
    if (parsed == null) return null;
    return switch (parsed.scope) {
      'global' => _settings[parsed.key],
      'user' => _userSettings[parsed.key],
      'moduleSetting' => moduleSettingsMap[parsed.source]?[parsed.sub],
      'favoriteTag' =>
        _allStoredFavoriteTags()
            .where(
              (tag) => tag.source == parsed.source && tag.tag == parsed.sub,
            )
            .firstOrNull
            ?.toJson(),
      _ => null,
    };
  }

  /// 套用遠端項目（LWW，書記 applyRemote 把關 echo 抑制）：
  /// 回傳模組套用計劃（install/uninstall 清單）畀引擎執行。
  Future<({List<SyncItem> install, List<String> uninstall})> applySyncItems(
    List<SyncItem> remote, {
    required int epoch,
  }) async {
    var plan = (install: <SyncItem>[], uninstall: <String>[]);
    await _queue(() async {
      if (locked || epoch != _epoch) return;
      final winners = <SyncItem>[];
      for (final item in remote) {
        if (!syncRemoteWins(
          _syncMeta.localUpdatedAt(item.collection, item.id),
          item.updatedAt,
        )) {
          continue;
        }
        _syncMeta.applyRemote(item);
        winners.add(item);
      }
      if (winners.isEmpty) return;
      _applyingSync = true;
      try {
        final favorites = Map.of(_favorites);
        final states = Map.of(_followStates);
        var favoritesChanged = false;
        var statesChanged = false;
        final history = Map.of(_history);
        var historyChanged = false;
        final site = Map.of(_librarySite);
        var siteChanged = false;
        var global = Map.of(_settings);
        var globalChanged = false;
        var user = Map.of(_userSettings);
        var userChanged = false;
        final install = <SyncItem>[];
        final uninstall = <String>[];
        for (final item in winners) {
          try {
            switch (item.collection) {
              case 'tracking':
                if (item.deleted) {
                  if (favorites.remove(item.id) != null) {
                    favoritesChanged = true;
                  }
                  if (states.remove(item.id) != null) statesChanged = true;
                } else if (item.data is Map) {
                  final map = Map<String, dynamic>.from(item.data as Map);
                  final drama = Drama.fromJson(
                    Map<String, dynamic>.from(map['drama'] as Map),
                  );
                  // item id 同 drama id 對唔上就成項唔收：收咗
                  // 之後 tombstone 用 item id 刪唔走，記錄永遠留低。
                  if (drama.id.isEmpty || drama.id != item.id) break;
                  final previous = favorites[drama.id];
                  favorites[drama.id] = previous?.merge(drama) ?? drama;
                  favoritesChanged = true;
                  if (map['state'] is Map) {
                    states[drama.id] = FollowState.fromJson(
                      Map<String, dynamic>.from(map['state'] as Map),
                    );
                    statesChanged = true;
                  }
                }
              case 'history':
                if (item.deleted) {
                  if (history.remove(item.id) != null) historyChanged = true;
                } else if (item.data is Map) {
                  final entry = WatchEntry.fromJson(
                    Map<String, dynamic>.from(item.data as Map),
                  );
                  if (entry.drama.id != item.id) break;
                  final previous = history[entry.drama.id];
                  history[entry.drama.id] = previous == null
                      ? entry
                      : WatchEntry(
                          drama: previous.drama.merge(entry.drama),
                          episode: entry.episode,
                          position: entry.position,
                          duration: entry.duration,
                          updatedAt: entry.updatedAt,
                        );
                  historyChanged = true;
                }
              case 'favorites':
                final parsed = parseSyncFavoriteId(item.id);
                if (parsed == null) break;
                final list = [...?site[parsed.source]];
                if (item.deleted) {
                  final before = list.length;
                  list.removeWhere((drama) => drama.id == parsed.dramaId);
                  if (list.length != before) siteChanged = true;
                } else if (item.data is Map) {
                  final drama = Drama.fromJson(
                    Map<String, dynamic>.from(item.data as Map),
                  );
                  if (drama.id != parsed.dramaId ||
                      drama.source != parsed.source) {
                    break;
                  }
                  final index = list.indexWhere((d) => d.id == drama.id);
                  if (index >= 0) {
                    list[index] = list[index].merge(drama);
                  } else {
                    list.add(drama);
                  }
                  siteChanged = true;
                }
                if (list.isEmpty) {
                  site.remove(parsed.source);
                } else {
                  site[parsed.source] = list;
                }
              case 'settings':
                final parsed = parseSyncSettingId(item.id);
                if (parsed == null) break;
                switch (parsed.scope) {
                  case 'global':
                    if (syncExcludedGlobalKeys.contains(parsed.key)) break;
                    if (item.deleted) {
                      if (global.remove(parsed.key) != null) {
                        globalChanged = true;
                      }
                    } else {
                      global[parsed.key] = item.data;
                      globalChanged = true;
                    }
                  case 'user':
                    if (syncExcludedUserKeys.contains(parsed.key)) break;
                    if (parsed.key == 'playback' && !item.deleted) {
                      PlaybackPreferences.fromJson(
                        Map<String, dynamic>.from(item.data as Map),
                      );
                    }
                    if (item.deleted) {
                      if (user.remove(parsed.key) != null) userChanged = true;
                    } else {
                      user[parsed.key] = item.data;
                      userChanged = true;
                    }
                  case 'moduleSetting':
                    // 由今批已累積嘅 global 攞，唔好每次由舊
                    // _settings 重建：同批多個模組設定會互相覆蓋，
                    // 得最後一個留低。
                    final modules = <String, Map<String, dynamic>>{
                      for (final entry in _map(
                        global['moduleSettings'] ?? moduleSettingsMap,
                      ).entries)
                        entry.key: Map<String, dynamic>.from(_map(entry.value)),
                    };
                    final values = modules[parsed.source] ??= {};
                    if (item.deleted) {
                      values.remove(parsed.sub);
                    } else {
                      values[parsed.sub] = item.data;
                    }
                    global['moduleSettings'] = modules;
                    globalChanged = true;
                  case 'favoriteTag':
                    // 同 moduleSetting：由今批累積嘅 user 攞，
                    // 同批多個標籤先唔會互相覆蓋。
                    final tags = user.containsKey('favoriteTags')
                        ? <FavoriteTag>[
                            for (final row in _rows(user['favoriteTags']))
                              FavoriteTag.fromJson(row),
                          ]
                        : _allStoredFavoriteTags().toList();
                    tags.removeWhere(
                      (tag) =>
                          tag.source == parsed.source && tag.tag == parsed.sub,
                    );
                    if (!item.deleted && item.data is Map) {
                      tags.add(
                        FavoriteTag.fromJson(
                          Map<String, dynamic>.from(item.data as Map),
                        ),
                      );
                    }
                    user['favoriteTags'] = [
                      for (final tag in tags) tag.toJson(),
                    ];
                    userChanged = true;
                }
              case 'modules':
                if (item.deleted) {
                  uninstall.add(item.id);
                } else {
                  install.add(item);
                }
            }
          } catch (_) {}
        }
        if (statesChanged) await _saveStates(states);
        if (favoritesChanged) await _saveFavorites(favorites);
        if (historyChanged) {
          final sorted = history.values.toList()
            ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
          await _saveHistory(sorted.take(300));
        }
        if (siteChanged) {
          await _write(_librarySiteFile, {
            for (final entry in site.entries)
              entry.key: [for (final drama in entry.value) drama.toJson()],
          });
          _librarySite = site;
        }
        if (globalChanged) await _saveSettings(global);
        if (userChanged) await _writeUserSettings(user);
        plan = (install: install, uninstall: uninstall);
      } finally {
        _applyingSync = false;
      }
      await _saveSyncMeta();
      _notify();
    });
    return plan;
  }

  /// 引擎推送成功後清除 dirty（只清 ts 未變的）。
  Future<void> syncClearPushed(List<SyncItem> pushed) => _queue(() async {
    _syncMeta.clearPushed(pushed);
    await _write(_syncMetaFile, _syncMeta.toJson());
  });

  Future<void> reload() => _queue(() async {
    await preferences.reload();
    await _initialize();
    _epoch++;
    _notify();
  });

  Future<void> _queue(Future<void> Function() action) {
    _writes = _writes
        .catchError((Object _) {})
        .then((_) => _erased ? null : action());
    return _writes;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

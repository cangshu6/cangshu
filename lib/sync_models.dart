import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'trial_status.dart';

/// 帳號同步的純邏輯層（唔依賴 Flutter / 檔案系統，方便單元測試）。
///
/// Server 契約（hopeapp-sync-server/server.py）：collections 固定
/// {tracking, favorites, history, settings, modules}；item 形狀
/// {collection, id, data, updatedAt(ms), deleted}；merge 規則係
/// per (collection,id) 嚴格大於的 updatedAt 先贏，相等保留舊行；
/// tombstone（deleted=true）會保留並喺 pull 回傳；每 request
/// ≤1000 items、data ≤64KB、body ≤2MB。

const syncCollections = {
  'tracking',
  'favorites',
  'history',
  'settings',
  'modules',
};

const defaultSyncServerUrl = 'https://sync.happyav.eu.org';

/// 舊版預設伺服器地址（IP 直連）的 SHA-256（hex）。載入 syncState 時
/// 將存咗的地址 hash 後比對，命中就自動遷移到域名版（見
/// [SyncState.fromJson]）。只存 hash，客戶端唔留明文 IP。
const legacySyncServerUrlSha256 =
    'ab2d09b4f7dfb44f783a084abdb2f5c93f912f17438b989d40eb2a2f25d231dd';

/// [url] 係咪舊版 IP 直連地址（hash 比對，唔使明文）。
bool isLegacySyncServerUrl(String url) =>
    url.isNotEmpty &&
    sha256.convert(utf8.encode(url)).toString() == legacySyncServerUrlSha256;

/// 全域設定入面唔同步的 key（裝置/版本級狀態）。
const syncExcludedGlobalKeys = {
  'acceptedTerms',
  // 新手教學（+217）：裝置本地狀態，唔同步（每部裝置各自
  // 決定出唔出教學同引導）。
  'onboardingVersion',
  'coachStoreSeen',
  'coachPlayerSeen',
  'coachSponsorGateSeen',
  'ignoredUpdate',
  'authStatusAt',
  'tmdbApiKey',
  'theporndbToken',
  'castAvatarCache',
  // 背景自動驗證開關（+210）：裝置本地，唔同步（唔同裝置嘅
  // WebView 可靠程度唔同，各自決定開唔開）。
  'backgroundAutoVerify',
  // 伺服器派落嚟嘅 MacCMS 清單快取：每部裝置開 app 自己攞，
  // 同步傳播只會將舊/部分清單蓋過新清單（影視庫源消失）。
  'maccmsServerSources',
  // 成人旗標快照：裝置本地記錄，唔同步。
  'adultSnapshots',
};

/// 單用戶設定入面唔同步的 key（裝置級：當前探索來源、搜尋記錄）。
const syncExcludedUserKeys = {'source', 'recentSearches'};

class SyncItem {
  const SyncItem({
    required this.collection,
    required this.id,
    this.data,
    required this.updatedAt,
    this.deleted = false,
  });

  final String collection;
  final String id;
  final Object? data;
  final int updatedAt;
  final bool deleted;

  Map<String, dynamic> toJson() => {
    'collection': collection,
    'id': id,
    'data': data,
    'updatedAt': updatedAt,
    'deleted': deleted,
  };

  factory SyncItem.fromJson(Map<String, dynamic> json) => SyncItem(
    collection: json['collection'] as String? ?? '',
    id: json['id'] as String? ?? '',
    data: json['data'],
    updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    deleted: json['deleted'] == true,
  );

  bool get valid =>
      syncCollections.contains(collection) &&
      id.isNotEmpty &&
      id.length <= 256 &&
      updatedAt >= 0;

  @override
  String toString() =>
      'SyncItem($collection/$id@$updatedAt${deleted ? ' deleted' : ''})';
}

/// LWW 判斷：遠端嚴格大於本地先贏，相等保留本地（同 server 一致）。
bool syncRemoteWins(int localMs, int remoteMs) => remoteMs > localMs;

/// 純函數 union merge：同 (collection,id) 以 updatedAt 大者勝，
/// 相等保留本地。首次配對的 union 語意同 tombstone 蓋過舊
/// upsert 都係呢條規則的自然結果。
List<SyncItem> mergeSyncItems(List<SyncItem> local, List<SyncItem> remote) {
  final byKey = <String, SyncItem>{};
  for (final item in local) {
    byKey['${item.collection}\u0000${item.id}'] = item;
  }
  for (final item in remote) {
    final key = '${item.collection}\u0000${item.id}';
    final current = byKey[key];
    if (current == null || syncRemoteWins(current.updatedAt, item.updatedAt)) {
      byKey[key] = item;
    }
  }
  return byKey.values.toList();
}

/// 單項 data 超過 server 64KB 上限：推上去成批會俾拒，
/// 之後每一輪同步都卡喺同一批。引擎推送前逐項隔離呢啲項，
/// 其餘照推，唔好俾一項壞資料塞死成個同步。
bool syncItemDataTooLarge(SyncItem item) =>
    utf8.encode(jsonEncode(item.data)).length > 64 * 1024;

/// Push 分批：每批 ≤[maxItems] 項且 JSON 估算 ≤[maxBytes]，
/// 避免撞 server 的 1000 items / 2MB 上限。
List<List<SyncItem>> chunkSyncItems(
  List<SyncItem> items, {
  int maxItems = 1000,
  int maxBytes = 1500000,
}) {
  final chunks = <List<SyncItem>>[];
  var current = <SyncItem>[];
  var bytes = 0;
  for (final item in items) {
    final size = utf8.encode(jsonEncode(item.toJson())).length + 1;
    if (current.isNotEmpty &&
        (current.length >= maxItems || bytes + size > maxBytes)) {
      chunks.add(current);
      current = <SyncItem>[];
      bytes = 0;
    }
    current.add(item);
    bytes += size;
  }
  if (current.isNotEmpty) chunks.add(current);
  return chunks;
}

/// 本地 sync 書記（syncMeta.json）：per-item updatedAt、待推
/// tombstone、dirty 集合。唔改現有資料檔形狀，全部放呢度。
class SyncMeta {
  SyncMeta({
    this.lastIssuedMs = 0,
    this.migratedAt,
    Map<String, Map<String, int>>? items,
    List<SyncItem>? tombstones,
    Map<String, Set<String>>? dirty,
    Map<String, String>? modulePayloads,
  }) : items = items ?? {},
       tombstones = tombstones ?? [],
       dirty = dirty ?? {},
       modulePayloads = modulePayloads ?? {};

  int lastIssuedMs;
  int? migratedAt;
  final Map<String, Map<String, int>> items;
  final List<SyncItem> tombstones;
  final Map<String, Set<String>> dirty;

  /// modules collection 上次見到的 payload（JSON 字串，key 為
  /// module id）：diff 已安裝清單時用嚟判斷邊個模組真係變咗，
  /// 避免每次啟動全量 bump 令已卸載模組復活。
  final Map<String, String> modulePayloads;

  /// 嚴格遞增的時間戳發生器：同毫秒內多次改動唔會撞車俾
  /// server 靜默丟棄。
  int nextUpdatedAt(int nowMs) {
    final value = nowMs > lastIssuedMs ? nowMs : lastIssuedMs + 1;
    lastIssuedMs = value;
    return value;
  }

  int localUpdatedAt(String collection, String id) =>
      items[collection]?[id] ?? 0;

  bool isDirty(String collection, String id) =>
      dirty[collection]?.contains(id) ?? false;

  bool get hasDirty => dirty.values.any((ids) => ids.isNotEmpty);

  int get dirtyCount => dirty.values.fold(0, (sum, ids) => sum + ids.length);

  /// 記錄一次使用者意圖改動。 [updatedAt] 唔傳就用嚴格遞增
  /// 發生器出新時間；history 用 WatchEntry 自身時間傳入。
  void touch(String collection, String id, {int? updatedAt, int? nowMs}) {
    var ts = updatedAt ?? nextUpdatedAt(nowMs ?? 0);
    // 時間戳唔可以倒退：history 用 entry 自身時間 touch，
    // 同步拉過較新記錄之後本地舊時間寫入若將書記改細，
    // 之後較舊嘅遠端項會誤贏、覆蓋新資料；相等亦會俾
    // server LWW 靜默丟棄。倒退/相等一律 bump 到既有+1。
    final existing = localUpdatedAt(collection, id);
    if (ts <= existing) ts = existing + 1;
    if (ts > lastIssuedMs) lastIssuedMs = ts;
    (items[collection] ??= {})[id] = ts;
    tombstones.removeWhere(
      (item) => item.collection == collection && item.id == id,
    );
    (dirty[collection] ??= {}).add(id);
  }

  /// 記錄刪除：出 tombstone 並標 dirty，push 成功後由
  /// [clearPushed] 清走 dirty（tombstone 記錄保留一段時間）。
  void tombstone(String collection, String id, {int? nowMs}) {
    final ts = nextUpdatedAt(nowMs ?? 0);
    (items[collection] ??= {})[id] = ts;
    tombstones.removeWhere(
      (item) => item.collection == collection && item.id == id,
    );
    tombstones.add(
      SyncItem(collection: collection, id: id, updatedAt: ts, deleted: true),
    );
    (dirty[collection] ??= {}).add(id);
  }

  /// 套用遠端 item 後更新書記：用遠端 updatedAt，唔標 dirty
  /// （echo 抑制）。遠端 tombstone 同步記入。
  void applyRemote(SyncItem item) {
    if (item.updatedAt > lastIssuedMs) lastIssuedMs = item.updatedAt;
    (items[item.collection] ??= {})[item.id] = item.updatedAt;
    dirty[item.collection]?.remove(item.id);
    tombstones.removeWhere(
      (entry) => entry.collection == item.collection && entry.id == item.id,
    );
    if (item.deleted) tombstones.add(item);
    if (item.collection == 'modules' && item.deleted) {
      modulePayloads.remove(item.id);
    }
  }

  /// 移除書記（例如 history 300 截斷：唔出 tombstone，
  /// 只清走本地記錄）。
  void forget(String collection, String id) {
    items[collection]?.remove(id);
    dirty[collection]?.remove(id);
    tombstones.removeWhere(
      (item) => item.collection == collection && item.id == id,
    );
  }

  /// Push 成功後清 dirty：只清 updatedAt 同推送時一致的項
  /// （推送期間又有新改動的保留 dirty，下輪再推）。
  void clearPushed(List<SyncItem> pushed) {
    for (final item in pushed) {
      if (localUpdatedAt(item.collection, item.id) == item.updatedAt) {
        dirty[item.collection]?.remove(item.id);
      }
    }
    // 已推 tombstone 保留最多 500 條，避免無限增長；server 側
    // 本身保留 tombstone，清走舊的唔影響正確性。
    if (tombstones.length > 500) {
      tombstones.removeRange(0, tombstones.length - 500);
    }
  }

  Map<String, dynamic> toJson() => {
    'version': 1,
    'lastIssuedMs': lastIssuedMs,
    'migratedAt': migratedAt,
    'items': {for (final entry in items.entries) entry.key: entry.value},
    'tombstones': [for (final item in tombstones) item.toJson()],
    'dirty': {
      for (final entry in dirty.entries) entry.key: entry.value.toList(),
    },
    'modulePayloads': modulePayloads,
  };

  factory SyncMeta.fromJson(Map<String, dynamic> json) {
    final items = <String, Map<String, int>>{};
    final rawItems = json['items'];
    if (rawItems is Map) {
      for (final entry in rawItems.entries) {
        if (entry.key is! String || entry.value is! Map) continue;
        items[entry.key as String] = {
          for (final row in (entry.value as Map).entries)
            if (row.key is String && row.value is num)
              row.key as String: (row.value as num).toInt(),
        };
      }
    }
    final dirty = <String, Set<String>>{};
    final rawDirty = json['dirty'];
    if (rawDirty is Map) {
      for (final entry in rawDirty.entries) {
        if (entry.key is! String || entry.value is! List) continue;
        dirty[entry.key as String] = {
          for (final value in entry.value as List)
            if (value is String) value,
        };
      }
    }
    final payloads = <String, String>{};
    final rawPayloads = json['modulePayloads'];
    if (rawPayloads is Map) {
      for (final entry in rawPayloads.entries) {
        if (entry.key is String && entry.value is String) {
          payloads[entry.key as String] = entry.value as String;
        }
      }
    }
    return SyncMeta(
      lastIssuedMs: (json['lastIssuedMs'] as num?)?.toInt() ?? 0,
      migratedAt: (json['migratedAt'] as num?)?.toInt(),
      items: items,
      tombstones: [
        for (final row in json['tombstones'] as List? ?? const [])
          if (row is Map) SyncItem.fromJson(Map<String, dynamic>.from(row)),
      ],
      dirty: dirty,
      modulePayloads: payloads,
    );
  }
}

/// 模組 id 格式（同 StoreGate 的 _moduleIdPattern 一致）：免費
/// 名單快取寫入／讀取時只收呢個格式，避免舊檔／伺服器壞數據入庫。
final _freeModuleIdPattern = RegExp(r'^[a-z0-9][a-z0-9_-]{0,31}$');

/// 同步連線狀態（syncState.json）：配對憑證同同步進度。
/// 唔入備份；備份還原後會重置（見 LocalStore）。
class SyncState {
  SyncState({
    this.token = '',
    this.username = '',
    this.serverUrl = defaultSyncServerUrl,
    this.lastPullTs = 0,
    this.lastSyncAt = 0,
    this.deviceId = '',
    this.autoSync = true,
    this.lastError = '',
    this.adultUnlocked = false,
    this.sponsored = false,
    this.moduleKey = '',
    this.trialUntilMs = 0,
    this.trialExpiredPromptShownForMs = 0,
    this.trialOneDayPromptShownForMs = 0,
    List<String>? freeModuleIds,
  }) : freeModuleIds = freeModuleIds ?? <String>[];

  String token;

  /// 登入/註冊時存低的用戶名（帳號頁顯示用）。舊配對帳號冇用戶名，
  /// 顯示時退回「同步帳號」。
  String username;

  /// 同步伺服器地址。+160 起 UI 唔再提供編輯，預設域名版；欄位保留
  /// 做內部覆寫路徑（改 syncState.json 即可，StoreGate 同引擎共用）。
  String serverUrl;
  int lastPullTs;
  int lastSyncAt;
  String deviceId;

  /// 舊版自動同步開關，+160 起同步登入後永遠自動、冇開關。
  /// 欄位保留只為 syncState.json 相容；載入時一律當 true，
  /// 存咗 false 都唔會停同步，引擎亦唔再讀呢個欄位。
  bool autoSync;
  String lastError;

  /// 限制級模組權益快取（GET /entitlements 的 adult）：登入/同步時
  /// 由伺服器刷新，離線時用快取判斷鎖定顯示；真正下載仍以伺服器
  /// /store/file 的 403 為準。解除配對時重置。
  bool adultUnlocked;

  /// 真贊助快取（GET /entitlements 的 sponsored）：純試用
  /// 帳號為 false。日本AV tab 只贊助先見，唔認試用。舊伺服器
  /// 冇呢個欄位時由 StoreGate fallback 推算。登出時重置。
  bool sponsored;

  /// 免費模組名單快取（GET /entitlements 的 freeModuleIds，+202）：
  /// 伺服器為準；未登入／從未攞到（舊伺服器）時為空，判斷改用
  /// StoreGate 的內置後備名單。登出時清除。
  List<String> freeModuleIds;

  /// 帳號模組密鑰（base64，GET /store/key）：解密加密派送的限制級
  /// 模組檔案。登入後攞取並傳俾核心，登出時清除。
  String moduleKey;

  /// 試用到期時間快取（epoch 毫秒，GET /entitlements 的 trial 資料，
  /// 見 trial_status.dart）。0 = 伺服器未俾過試用資訊（舊伺服器 /
  /// 非試用帳號）。顯示用 [trialStatus] 還原，唔好直接用呢個數計日數。
  int trialUntilMs;

  /// 試用到期提示已彈過嘅試用期（存當時嘅 trialUntilMs）：同一個
  /// 試用期只彈一次；新試用（新註冊、trialUntilMs 唔同）可再彈。
  /// 登出時清零。
  int trialExpiredPromptShownForMs;

  /// 試用剩 1 日提示已彈過嘅試用期（存當時嘅 trialUntilMs）：
  /// 同一個試用期只彈一次。登出時清零。
  int trialOneDayPromptShownForMs;

  /// 由快取還原嘅試用狀態（用而家時間計剩餘日數 / 是否到期）。
  TrialStatus get trialStatus => TrialStatus.fromStored(trialUntilMs);

  bool get paired => token.isNotEmpty;

  /// 贊助狀態顯示同贊助碼入口只認真贊助 [sponsored]：試用期內
  /// [adultUnlocked] 都係 true，用佢判斷會顯示「已贊助」兼收埋
  /// 贊助碼入口，試用用戶冇得提前兌換。
  bool get showsSponsored => sponsored;
  bool get showRedeemEntry => !sponsored;

  SyncState copyWith({
    String? token,
    String? username,
    String? serverUrl,
    int? lastPullTs,
    int? lastSyncAt,
    String? deviceId,
    String? lastError,
    bool? adultUnlocked,
    bool? sponsored,
    String? moduleKey,
    int? trialUntilMs,
    int? trialExpiredPromptShownForMs,
    int? trialOneDayPromptShownForMs,
    List<String>? freeModuleIds,
  }) => SyncState(
    token: token ?? this.token,
    username: username ?? this.username,
    serverUrl: serverUrl ?? this.serverUrl,
    lastPullTs: lastPullTs ?? this.lastPullTs,
    lastSyncAt: lastSyncAt ?? this.lastSyncAt,
    deviceId: deviceId ?? this.deviceId,
    autoSync: true,
    lastError: lastError ?? this.lastError,
    adultUnlocked: adultUnlocked ?? this.adultUnlocked,
    sponsored: sponsored ?? this.sponsored,
    moduleKey: moduleKey ?? this.moduleKey,
    trialUntilMs: trialUntilMs ?? this.trialUntilMs,
    trialExpiredPromptShownForMs:
        trialExpiredPromptShownForMs ?? this.trialExpiredPromptShownForMs,
    trialOneDayPromptShownForMs:
        trialOneDayPromptShownForMs ?? this.trialOneDayPromptShownForMs,
    freeModuleIds: freeModuleIds ?? this.freeModuleIds,
  );

  Map<String, dynamic> toJson() => {
    'version': 1,
    'token': token,
    'username': username,
    'serverUrl': serverUrl,
    'lastPullTs': lastPullTs,
    'lastSyncAt': lastSyncAt,
    'deviceId': deviceId,
    'autoSync': autoSync,
    'lastError': lastError,
    'adultUnlocked': adultUnlocked,
    'sponsored': sponsored,
    'moduleKey': moduleKey,
    'trialUntilMs': trialUntilMs,
    'trialExpiredPromptShownForMs': trialExpiredPromptShownForMs,
    'trialOneDayPromptShownForMs': trialOneDayPromptShownForMs,
    'freeModuleIds': freeModuleIds,
  };

  factory SyncState.fromJson(Map<String, dynamic> json) => SyncState(
    token: json['token'] as String? ?? '',
    username: json['username'] as String? ?? '',
    // 舊 IP 地址自動遷移到域名版（+160）；空值同樣用預設。
    serverUrl: () {
      final stored = json['serverUrl'] as String? ?? '';
      return (stored.isEmpty || isLegacySyncServerUrl(stored))
          ? defaultSyncServerUrl
          : stored;
    }(),
    lastPullTs: (json['lastPullTs'] as num?)?.toInt() ?? 0,
    lastSyncAt: (json['lastSyncAt'] as num?)?.toInt() ?? 0,
    deviceId: json['deviceId'] as String? ?? '',
    // 同步永遠自動：舊檔存咗 false 都忽略，一律 true。
    autoSync: true,
    lastError: json['lastError'] as String? ?? '',
    adultUnlocked: json['adultUnlocked'] == true,
    sponsored: json['sponsored'] == true,
    moduleKey: json['moduleKey'] as String? ?? '',
    trialUntilMs: (json['trialUntilMs'] as num?)?.toInt() ?? 0,
    trialExpiredPromptShownForMs:
        (json['trialExpiredPromptShownForMs'] as num?)?.toInt() ?? 0,
    trialOneDayPromptShownForMs:
        (json['trialOneDayPromptShownForMs'] as num?)?.toInt() ?? 0,
    freeModuleIds: () {
      final ids = <String>[];
      for (final value in json['freeModuleIds'] as List? ?? const []) {
        if (value is String &&
            _freeModuleIdPattern.hasMatch(value) &&
            !ids.contains(value)) {
          ids.add(value);
        }
      }
      return ids;
    }(),
  );
}

/// settings collection 的 item id 規則。
String syncGlobalSettingId(String key) => 'global:$key';
String syncUserSettingId(String key) => 'user:$key';
String syncModuleSettingId(String source, String settingId) =>
    'global:moduleSettings:$source:$settingId';
String syncFavoriteTagId(String source, String tag) =>
    'user:favoriteTag:$source:$tag';

/// 解析 settings item id。回傳 scope：
/// global / user / moduleSetting / favoriteTag，解析唔到回 null。
({String scope, String key, String source, String sub})? parseSyncSettingId(
  String id,
) {
  if (id.startsWith('global:moduleSettings:')) {
    final rest = id.substring('global:moduleSettings:'.length);
    final at = rest.indexOf(':');
    if (at <= 0 || at == rest.length - 1) return null;
    return (
      scope: 'moduleSetting',
      key: 'moduleSettings',
      source: rest.substring(0, at),
      sub: rest.substring(at + 1),
    );
  }
  if (id.startsWith('user:favoriteTag:')) {
    final rest = id.substring('user:favoriteTag:'.length);
    final at = rest.indexOf(':');
    if (at <= 0 || at == rest.length - 1) return null;
    return (
      scope: 'favoriteTag',
      key: 'favoriteTags',
      source: rest.substring(0, at),
      sub: rest.substring(at + 1),
    );
  }
  if (id.startsWith('global:')) {
    final key = id.substring('global:'.length);
    if (key.isEmpty) return null;
    return (scope: 'global', key: key, source: '', sub: '');
  }
  if (id.startsWith('user:')) {
    final key = id.substring('user:'.length);
    if (key.isEmpty) return null;
    return (scope: 'user', key: key, source: '', sub: '');
  }
  return null;
}

/// favorites（站方收藏）collection 的 item id：源 + drama id，
/// 以 \u0000 分隔（drama id 本身已含源前綴，加源前綴防撞名）。
String syncFavoriteId(String source, String dramaId) => '$source\u0000$dramaId';

({String source, String dramaId})? parseSyncFavoriteId(String id) {
  final at = id.indexOf('\u0000');
  if (at <= 0 || at == id.length - 1) return null;
  return (source: id.substring(0, at), dramaId: id.substring(at + 1));
}

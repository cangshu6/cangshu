import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'app_http.dart';
import 'app_update.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'javbus.dart';
import 'local_store.dart';
import 'module_errors.dart';
import 'source_modules.dart';
import 'trial_status.dart';
import 'zh_script.dart';

/// 模組商店閘門（+159 起）：線上倉庫經同步伺服器攞索引同檔案，
/// Bearer 用同步 token。未登入只可瀏覽內置清單、下載會提示
/// 登入；限制級模組要帳號權益（贊助碼兌換）先下載得。舊公開
/// 倉庫鏡像 fallback 已刪除（repo 轉私有後全數失效，錯誤仲會
/// 洩露帳號路徑）：伺服器失敗淨出內置清單＋通用文案。手動加
/// 模組（本地檔案/自訂地址）唔經呢度，行為不變。
///
/// 伺服器契約（hopeapp-sync-server，Bearer = 同步 token）：
///   GET  /entitlements            -> {adult: bool, freeModuleIds: [id]}
///                                    （+202：免費模組名單；舊伺服器
///                                    冇呢個欄位，App 保留舊快取／
///                                    用內置後備名單）
///                                    試用帳號另附 trial 資料（見
///                                    trial_status.dart：trial_until /
///                                    trial_days_left / trial_expired
///                                    或巢狀 trial map；到期後 adult
///                                    應為 false）。
///   POST /redeem {code}           -> {adult: true} 或錯誤
///   GET  /store/index             -> module-store/index.json 形狀
///                                    + 每模組 locked bool
///   GET  /store/file?tag=&path=   -> 檔案 bytes；限制級未解鎖 403；
///                                    伺服器未設定 GitHub token 503；
///                                    限制級檔案以帳號密鑰 AES-256-GCM
///                                    加密（HENC1），回應帶
///                                    X-Hopeapp-Encrypted: 1 同
///                                    X-Hopeapp-Sha256（所派 bytes）
///   GET  /store/key               -> {key: base64} 帳號模組密鑰
///   GET  /store/release/latest    -> {tag: vX.Y.Z+build, version,
///                                    build, publishedAt,
///                                    assets:[{id,name,size,digest,
///                                    platform,abi}]}
///                                    （auth 可選，未登入照查）
///   GET  /store/release/asset/<id> -> {url}（伺服器簽名下載地址，
///                                    auth 可選）
///   GET  /maccms/sources          -> {sources: [{id, name, api, adult}]}
///                                    （伺服器管理嘅 MacCMS 預置清單）
/// /store/file 額外帶 repo 參數俾伺服器定位倉庫（伺服器可忽略，
/// 只用 tag+path 都得）。
enum StoreGateFailure {
  notLoggedIn,
  locked,
  serverUnconfigured,
  unreachable,
  authFailed,
  updateRequired,
  other,
}

class StoreGateException implements Exception {
  // 伺服器 detail 可能帶 URL／帳號路徑，出街前統一遮蔽。
  StoreGateException(this.failure, String message)
    : message = maskErrorText(message);
  final StoreGateFailure failure;
  final String message;
  @override
  String toString() => message;
}

const _manifestName = 'manifest.json';
const _entryName = 'main.js';
const _manifestLimit = 64 << 10;
const _entryLimit = 4 << 20;
const _requestTimeout = Duration(seconds: 15);
// 檔案下載（/store/file，main.js 最大 4 MB）專用較長預算：
// 伺服器要先向 GitHub 攞檔再轉發，慢裝置/慢網絡下 15 秒唔夠。
// 用於連線、回應頭同 body 閒置（逐 chunk 重置）三處。
const _fileTimeout = Duration(seconds: 60);

/// 免費模組內置後備名單（+202，唯一寫死名單嘅地方）：伺服器
/// /entitlements 回 freeModuleIds 之前／未登入／從未攞到名單嗰陣
/// 用。伺服器快取非空時以快取為準（見 [StoreGate.isFreeModule]）。
/// 內置三個（baozimh／hongguo／kkys）全部免費；xbook 掛成人標記
/// 但照入名單，免費凌駕成人門檻。
const fallbackFreeModuleIds = <String>{
  'fourkvm',
  'guipian',
  'hanxiaoquan',
  'ikanbot',
  'baozimh',
  'fanqie',
  'xbook',
  'ptwxz',
  '69shuba',
  'wenku8',
  'hongguo',
  'kkys',
};

final _moduleIdPattern = RegExp(r'^[a-z0-9][a-z0-9_-]{0,31}$');
final _repoPattern = RegExp(r'^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$');
final _tagPattern = RegExp(r'^v\d+\.\d+\.\d+$');
final _hashPattern = RegExp(r'^[0-9a-f]{64}$');

class StoreGate {
  StoreGate(this.store, this.repository);

  final LocalStore store;
  final AppRepository repository;

  bool get loggedIn => store.syncState.paired;
  bool get adultUnlocked => store.syncState.adultUnlocked;

  String get _serverUrl {
    final raw = store.syncState.serverUrl.trim();
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  /// 呢個索引項目而家下載得未：內置唔使下載，永遠得；線上項目
  /// 要已登入且（非限制級或已解鎖）。+202：未解鎖帳號只下載到
  /// 免費名單內嘅模組（見 [needsRedeem]）。
  bool canDownload(ModuleIndexEntry entry) =>
      entry.bundled || (loggedIn && !needsRedeem(entry));

  /// 呢個索引項目係咪要贊助碼先下載得：非內置、未解鎖、唔係免費
  /// 模組就要兌換。免費名單凌駕一切——就算模組掛咗 adult 標記
  /// （例如 xbook）或者伺服器索引標咗 locked，入咗免費名單就
  /// 唔使兌換。注意：唔好寫成
  /// `(locked || adult || !isFreeModule(id))`——adult 為 true
  /// 嗰陣嗰條式永遠為 true，xbook 永遠豁免唔到；免費檢查必須
  /// 喺最外層先擋走。
  bool needsRedeem(ModuleIndexEntry entry) =>
      !entry.bundled && !adultUnlocked && !isFreeModule(entry.id);

  /// 呢個模組 id 係咪免費名單入面：伺服器快取（SyncState
  /// .freeModuleIds）非空就用快取，否則用內置後備名單。
  bool isFreeModule(String id) =>
      isFreeModuleId(id, store.syncState.freeModuleIds);

  /// 免費名單判斷（唔使 StoreGate 實例，卡片標示用）：
  /// 伺服器快取名單非空用快取，否則內置後備 12 個。
  static bool isFreeModuleId(String id, List<String> cachedFreeIds) =>
      cachedFreeIds.isNotEmpty
      ? cachedFreeIds.contains(id)
      : fallbackFreeModuleIds.contains(id);

  /// 呢個模組而家用得未：有權益（已贊助／試用期內）任用，否則
  /// 只用到免費名單。下載閘門（[needsRedeem]）、播放閘門同切源
  /// 閘門一律行呢度，唔好周圍各自寫判斷。
  bool canUseModule(String id) => adultUnlocked || isFreeModule(id);

  // ---- 權益 ----

  // 兌換贊助碼成功專用：成人權益同真贊助一齊置 true，
  // 日本AV tab 即刻出現，唔使等下次 entitlements 刷新。
  Future<void> _saveAdult(bool value) => store.saveSyncState(
    store.syncState.copyWith(adultUnlocked: value, sponsored: value),
  );

  /// 由伺服器刷新權益快取。失敗靜默保留舊快取（離線照樣顯示
  /// 鎖定狀態；真正下載以伺服器 403 為準）。同一個回應入面嘅
  /// trial 資料一併存入 SyncState（試用顯示 / 提示用）：
  /// 只有伺服器真係俾咗 trial 資料先更新快取，冇 trial 欄位
  /// （舊伺服器）就保留舊快取，唔好用「未知」蓋過已知。
  /// 免費名單（freeModuleIds）同理：回應有呢個欄位先存入
  /// SyncState，只收模組 id 格式嘅字串；舊伺服器冇呢個欄位就
  /// 保留舊快取（未登入／從未攞到時判斷用內置後備名單）。
  Future<void> refreshEntitlements() async {
    if (!loggedIn) return;
    // 記低發請求嗰陣嘅帳號：等回應期間登出/換帳號，舊帳號
    // 嘅權益唔可以寫入新帳號狀態（贊助/免費名單/密鑰清除）。
    final token = store.syncState.token;
    try {
      final result = await _getJson('/entitlements');
      if (store.syncState.token != token) return;
      final adult = result['adult'] == true;
      final wasAdult = adultUnlocked;
      // sponsored：伺服器有俾就用真值；舊伺服器冇欄位就
      // fallback（成人權益＋唔喺試用期內當贊助，試用中唔計）。
      final trialForSponsor = TrialStatus.fromEntitlements(result);
      final sponsored = result['sponsored'] is bool
          ? result['sponsored'] == true
          : sponsoredFallback(
              adultUnlocked: adult,
              trialActive: trialForSponsor.active,
            );
      final trial = TrialStatus.fromEntitlements(result);
      final state = store.syncState;
      var next = state;
      if (adult != adultUnlocked) {
        next = next.copyWith(adultUnlocked: adult);
      }
      if (sponsored != state.sponsored) {
        next = next.copyWith(sponsored: sponsored);
      }
      if (wasAdult && !adult) {
        // 試用／贊助到期：清走本地帳號密鑰，等同登出（見
        // SyncEngine.logout），加密模組即時變不可用。只喺由有
        // 變冇嗰陣清一次，唔好每次刷新都清，否則正常用戶每次
        // 同步都要重新攞 key。
        next = next.copyWith(moduleKey: '');
      }
      final parsedUntilMs = trial.trialUntilMs;
      if (trial.hasTrial && parsedUntilMs != 0) {
        if (trial.untilIsExact) {
          // 真實到期時間：伺服器改期就跟住改。
          if (parsedUntilMs != state.trialUntilMs) {
            next = next.copyWith(trialUntilMs: parsedUntilMs);
          }
        } else if (state.trialUntilMs == 0) {
          // 推算值（只有日數 / 只有「已到期」）：只喺未有快取時
          // 存一次，之後唔好每次刷新都用新嘅「而家」覆蓋，
          // 否則到期提示嘅去重標記（以 trialUntilMs 為 key）
          // 會對唔上而不停重彈。
          next = next.copyWith(trialUntilMs: parsedUntilMs);
        }
      }
      final rawFree = result['freeModuleIds'];
      if (rawFree is List) {
        final ids = <String>[];
        for (final value in rawFree) {
          if (value is String &&
              _moduleIdPattern.hasMatch(value) &&
              !ids.contains(value)) {
            ids.add(value);
          }
        }
        if (!_sameStringList(ids, state.freeModuleIds)) {
          next = next.copyWith(freeModuleIds: ids);
        }
      }
      if (!identical(next, state)) await store.saveSyncState(next);
      if (wasAdult && !adult) {
        // 通知核心忘記舊密鑰：本地檔案清咗都唔夠，核心記憶體入面
        // 嘅 key 唔清，加密模組照樣解密到。
        try {
          await repository.setModuleKey('');
        } catch (_) {}
        DiaryService.add(zh('[权益] 试用／赞助已到期，已清除本地模块密钥'));
      }
    } catch (_) {}
  }

  /// 由伺服器攞 MacCMS 站源清單（GET /maccms/sources）：存快取，
  /// 再同步入核心動態註冊（MacCMS 源唔係模組，核心按清單逐個
  /// 實例化；加減改源即時生效，唔使出新版 app）。失敗靜默保留
  /// 快取；從未攞到就用核心內置預設五源。
  Future<void> fetchMacCmsSources() async {
    if (!loggedIn) return;
    try {
      final result = await _getJson('/maccms/sources');
      final rows = result['sources'];
      if (rows is! List) return;
      final sources = <Map<String, dynamic>>[];
      for (final row in rows) {
        if (row is! Map) continue;
        final id = row['id'] as String? ?? '';
        final api = (row['api'] as String? ?? '').trim();
        if (!_moduleIdPattern.hasMatch(id) ||
            !(api.startsWith('http://') || api.startsWith('https://'))) {
          continue;
        }
        sources.add({
          'id': id,
          'name': row['name'] as String? ?? '',
          'api': api,
          'adult': row['adult'] == true,
        });
      }
      if (sources.isEmpty) return;
      await store.setMacCmsServerSources(sources);
      await repository.syncMacCmsSources(sources);
    } catch (_) {}
  }

  /// 由伺服器攞帳號模組密鑰（GET /store/key），存入同步狀態並傳
  /// 俾核心解密加密模組。失敗靜默（核心會以「需要登入」報錯）。
  Future<void> fetchModuleKey() async {
    if (!loggedIn) return;
    final token = store.syncState.token;
    try {
      final result = await _getJson('/store/key');
      // 換咗帳號就唔好將舊帳號密鑰存入/傳俾核心。
      if (store.syncState.token != token) return;
      final key = result['key'] as String? ?? '';
      if (key.isEmpty) return;
      if (key != store.syncState.moduleKey) {
        await store.saveSyncState(store.syncState.copyWith(moduleKey: key));
      }
      await repository.setModuleKey(key);
    } catch (_) {}
  }

  /// 啟動時將已存密鑰傳俾核心（唔上網）：加密模組即時可用，
  /// 之後再背景 fetchModuleKey 刷新（密鑰輪換後自動跟上）。
  Future<void> applyStoredModuleKey() async {
    final key = store.syncState.moduleKey;
    if (key.isEmpty) return;
    try {
      await repository.setModuleKey(key);
    } catch (_) {}
  }

  /// 兌換贊助碼解鎖限制級。成功後更新本地快取；呼叫方負責刷新
  /// 商店索引。錯誤以 StoreGateException/StateError 拋出俾 UI 顯示。
  Future<void> redeem(String code) async {
    final clean = code.trim();
    if (clean.isEmpty) throw StateError(zh('请输入赞助码'));
    if (!loggedIn) {
      throw StoreGateException(StoreGateFailure.notLoggedIn, zh('登入後才可使用贊助碼'));
    }
    final result = await _postJson('/redeem', {'code': clean});
    if (result['adult'] == true) {
      await _saveAdult(true);
    } else {
      await refreshEntitlements();
      if (!adultUnlocked) throw StateError(zh('赞助码无效，请检查后重试'));
    }
  }

  // ---- 商店索引 ----

  /// 伺服器攞索引：登入時行 /store/index（locked 由伺服器按
  /// 權益計），內置清單由核心俾。伺服器任何失敗都淨出內置
  /// 清單＋通用文案（登入失效出登入提示），唔再退回公開倉庫
  /// 鏡像，唔將逐條鏡像錯誤串埋拋俾用戶。
  Future<ModuleStore> fetchIndex() async {
    if (loggedIn) {
      try {
        final result = await _getJson('/store/index');
        final entries = _parseServerIndex(result);
        var bundled = const <ModuleIndexEntry>[];
        try {
          bundled = await repository.bundledIndex();
        } catch (_) {}
        unawaited(refreshEntitlements());
        return ModuleStore([...bundled, ...entries]);
      } on StoreGateException catch (failure) {
        if (failure.failure == StoreGateFailure.authFailed) {
          return _bundledOnly(zh('登入已失效，請到「設定 → 帳號同步」重新登入後再下載'));
        }
        DiaryService.add(zh('[商店] 服务器索引失败：$failure'));
        return _bundledOnly(zh('讀取模組索引失敗，請檢查網絡後重試'));
      }
    }
    return _bundledOnly(zh('登入同步帳號後才可瀏覽線上倉庫'));
  }

  Future<ModuleStore> _bundledOnly(String warning) async {
    var bundled = const <ModuleIndexEntry>[];
    try {
      bundled = await repository.bundledIndex();
    } catch (_) {}
    return ModuleStore(bundled, warning: warning);
  }

  List<ModuleIndexEntry> _parseServerIndex(Map<String, dynamic> json) {
    final format = (json['format'] as num?)?.toInt();
    if (format != null && format != 1) {
      throw StoreGateException(
        StoreGateFailure.other,
        zh('仓库索引格式为第 $format 版，请更新应用'),
      );
    }
    final rows = json['modules'] ?? json['items'];
    if (rows is! List) {
      throw StoreGateException(StoreGateFailure.other, zh('仓库索引格式无效，请稍后重试'));
    }
    final byId = <String, ModuleIndexEntry>{};
    for (final row in rows) {
      if (row is! Map) continue;
      final entry = ModuleIndexEntry.fromJson(Map<String, dynamic>.from(row));
      if (!_moduleIdPattern.hasMatch(entry.id) || entry.name.trim().isEmpty) {
        continue;
      }
      // 同 id 重複行（索引生成出錯/合併殘留）只留新版，
      // 唔好商店出兩張一樣嘅卡、安裝全部裝兩次。
      final previous = byId[entry.id];
      if (previous == null ||
          isNewerModuleVersion(entry.version, previous.version)) {
        byId[entry.id] = entry;
      }
    }
    return byId.values.toList();
  }

  // ---- 模組下載 ----

  /// 下載並準備一個索引模組（回 SourceModule，之後照舊行
  /// applyModuleInstall）。內置模組直行核心；線上模組先過閘門，
  /// 再經伺服器 /store/file 逐檔下載＋SHA256 驗證，打包成 zip
  /// 交核心 prepareModule(file:) 解析。伺服器連唔到直接出通用
  /// 文案，唔退回公開倉庫鏡像，唔靜默繞過閘門。
  Future<SourceModule> prepareIndexed(ModuleIndexEntry entry) async {
    if (entry.bundled) {
      return repository.prepareModule(indexed: entry.id, bundled: true);
    }
    if (!loggedIn) {
      throw StoreGateException(StoreGateFailure.notLoggedIn, zh('登入後才可下載'));
    }
    if (needsRedeem(entry)) {
      throw StoreGateException(StoreGateFailure.locked, zh('此站源需要贊助碼解鎖'));
    }
    try {
      return await _prepareViaServer(entry);
    } on StoreGateException catch (failure) {
      if (failure.failure == StoreGateFailure.unreachable) {
        DiaryService.add(zh('[商店] 服务器下载失败：${entry.id}'));
        throw StoreGateException(
          StoreGateFailure.unreachable,
          zh('下載模組失敗，請檢查網絡後重試'),
        );
      }
      rethrow;
    }
  }

  Future<SourceModule> _prepareViaServer(ModuleIndexEntry entry) async {
    if (!_repoPattern.hasMatch(entry.repo) ||
        !_tagPattern.hasMatch(entry.tag) ||
        !_hashPattern.hasMatch(entry.sha256[_manifestName] ?? '') ||
        !_hashPattern.hasMatch(entry.sha256[_entryName] ?? '')) {
      throw StoreGateException(
        StoreGateFailure.other,
        zh('仓库索引缺少 ${entry.name} 的校验信息，请稍后重试'),
      );
    }
    // 加密模組要核心有帳號密鑰先驗證到（prepare 會解密解析）；
    // 先攞/刷新密鑰，失敗就等核心以「需要登入」報錯。
    if (entry.encrypted || entry.adult) await fetchModuleKey();
    final manifest = await _downloadChecked(
      entry,
      _manifestName,
      _manifestLimit,
    );
    final code = await _downloadChecked(entry, _entryName, _entryLimit);
    final zip = _zipModuleFiles(manifest, code);
    final directory = await getApplicationCacheDirectory();
    final file = File(
      path.join(
        directory.path,
        'gate-${entry.id}-${DateTime.now().microsecondsSinceEpoch}.zip',
      ),
    );
    await file.writeAsBytes(zip, flush: true);
    try {
      return await repository.prepareModule(file: file.path);
    } finally {
      await file.delete().catchError((_) => file);
    }
  }

  Future<Uint8List> _downloadChecked(
    ModuleIndexEntry entry,
    String name,
    int limit,
  ) async {
    final uri = Uri.parse('$_serverUrl/store/file').replace(
      queryParameters: {'tag': entry.tag, 'path': name, 'repo': entry.repo},
    );
    final (data, headers) = await _getBytes(uri, limit, fileDownload: true);
    final digest = sha256.convert(data).toString();
    if (headers['x-hopeapp-encrypted'] == '1') {
      // 加密派送：索引 sha256 是明文 hash，改驗伺服器回應頭帶的
      // 密文 hash；明文完整性由核心解密時 GCM tag 保證。
      if (digest != headers['x-hopeapp-sha256']) {
        throw StoreGateException(
          StoreGateFailure.other,
          zh('下载 ${entry.name} 的 $name 校验不符，请重试'),
        );
      }
      return data;
    }
    if (entry.encrypted) {
      // 索引標記加密但伺服器冇加密標記：唔接受明文，避免靜默降級。
      throw StoreGateException(
        StoreGateFailure.other,
        zh('下载 ${entry.name} 的 $name 校验不符，请重试'),
      );
    }
    if (digest != entry.sha256[name]) {
      throw StoreGateException(
        StoreGateFailure.other,
        zh('下载 ${entry.name} 的 $name 校验不符，请重试'),
      );
    }
    return data;
  }

  // ---- 應用更新 ----

  /// 經同步伺服器查更新：登入與否都行同一條路（未登入唔送
  /// Bearer、照送 build header；伺服器 release 路 auth 可選兼
  /// 豁免逼更新閘）。repo 已轉私有，唔再退回任何公開路徑；
  /// 失敗一律通用遮蔽文案，唔出伺服器/倉庫地址。
  Future<AppUpdate?> checkUpdate(String currentVersion) => checkUpdateOnServer(
    serverUrl: _serverUrl,
    token: loggedIn ? store.syncState.token : '',
    currentVersion: currentVersion,
  );

  /// 冇 LocalStore 嗰陣（手動檢查 syncStore 為 null）用預設
  /// 伺服器地址行同一條路，唔好跌返核心公開檢查。
  static Future<AppUpdate?> checkUpdateOnServer({
    required String serverUrl,
    String token = '',
    required String currentVersion,
  }) async {
    final gate = _ServerUpdateCheck(serverUrl, token);
    try {
      final latest = await gate.getJson('/store/release/latest');
      final version = _latestVersion(latest);
      final current = AppVersion.tryParse(currentVersion);
      if (version == null || current == null) {
        throw StoreGateException(StoreGateFailure.other, zh('检查更新失败，请稍后再试'));
      }
      if (version.compareTo(current) <= 0) return null;
      final rawAssets = latest['assets'];
      final assets = <AppUpdateAsset>[
        if (rawAssets is List)
          for (final row in rawAssets)
            if (row is Map)
              AppUpdateAsset.fromJson(Map<String, dynamic>.from(row)),
      ];
      final chosen = selectPlatformAsset(
        assets,
        platform: currentUpdatePlatform(),
        androidAbis: currentAndroidAbis(),
      );
      final resolved = <AppUpdateAsset>[];
      if (chosen != null && chosen.id > 0) {
        final mint = await gate.getJson('/store/release/asset/${chosen.id}');
        final url = _resolveServerUrl(serverUrl, mint['url']);
        if (url == null) {
          throw StoreGateException(StoreGateFailure.other, zh('检查更新失败，请稍后再试'));
        }
        // digest 一齊傳去下載驗證（update_prompt 下載後驗 sha256）。
        resolved.add(chosen.withUrl(url));
      }
      return AppUpdate(version: version.toString(), url: '', assets: resolved);
    } catch (failure) {
      DiaryService.add(zh('[更新] 服务器查更新失败'));
      if (failure is StoreGateException &&
          failure.failure == StoreGateFailure.updateRequired) {
        rethrow;
      }
      throw StoreGateException(
        StoreGateFailure.unreachable,
        zh('检查更新失败，请稍后再试'),
      );
    }
  }

  /// 伺服器 latest 回應 -> 版本：version+build 欄位優先，
  /// 冇就解析合成 tag（vX.Y.Z+build / 純 semver）。
  static AppVersion? _latestVersion(Map<String, dynamic> latest) {
    final rawVersion = latest['version'];
    final version = rawVersion is String ? rawVersion.trim() : '';
    final rawBuild = latest['build'];
    final build = rawBuild is num ? rawBuild.toInt() : null;
    if (version.isNotEmpty) {
      // version 可能已帶 +build，唔好再拼一次；冇 build 欄位
      // 就用純 semver，唔好因為缺 build 成個檢查失敗。
      if (version.contains('+') || build == null) {
        return AppVersion.tryParse(version);
      }
      return AppVersion.tryParse('$version+$build');
    }
    final tag = latest['tag'];
    return AppVersion.tryParse(tag is String ? tag : '');
  }

  /// 簽名下載地址只接受同伺服器同 host 嘅 http(s) 地址
  /// （相對路徑 resolve 返伺服器）；其他一律拒，唔好俾
  /// 回應帶去第三方/倉庫地址下載。
  static String? _resolveServerUrl(String serverUrl, Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return null;
    final base = Uri.tryParse(serverUrl);
    final uri = Uri.tryParse(raw.trim());
    if (base == null || uri == null) return null;
    final resolved = uri.hasScheme ? uri : base.resolveUri(uri);
    if (resolved.scheme != 'http' && resolved.scheme != 'https') {
      return null;
    }
    if (resolved.host != base.host || resolved.port != base.port) {
      return null;
    }
    if (resolved.userInfo.isNotEmpty) return null;
    return resolved.toString();
  }

  // ---- HTTP ----

  Future<Map<String, dynamic>> _getJson(String requestPath) async {
    final (status, bytes, _) = await _request(
      'GET',
      Uri.parse('$_serverUrl$requestPath'),
    );
    return _decodeJson(status, bytes);
  }

  Future<Map<String, dynamic>> _postJson(
    String requestPath,
    Map<String, Object?> body,
  ) async {
    final (status, bytes, _) = await _request(
      'POST',
      Uri.parse('$_serverUrl$requestPath'),
      body: body,
    );
    return _decodeJson(status, bytes);
  }

  Future<(Uint8List, Map<String, String>)> _getBytes(
    Uri uri,
    int limit, {
    bool fileDownload = false,
  }) async {
    final (status, bytes, headers) = await _request(
      'GET',
      uri,
      limit: limit,
      timeout: fileDownload ? _fileTimeout : _requestTimeout,
    );
    if (status >= 200 && status < 300) return (bytes, headers);
    throw _statusFailure(status, bytes, fileDownload: fileDownload);
  }

  Map<String, dynamic> _decodeJson(int status, Uint8List bytes) {
    if (status < 200 || status >= 300) {
      throw _statusFailure(status, bytes);
    }
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      return decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
    } catch (_) {
      throw StoreGateException(
        StoreGateFailure.other,
        zh('服务器返回了无法识别的数据，请稍后重试'),
      );
    }
  }

  StoreGateException _statusFailure(
    int status,
    Uint8List bytes, {
    bool fileDownload = false,
  }) {
    var detail = '';
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map && decoded['error'] is String) {
        detail = decoded['error'] as String;
      }
    } catch (_) {}
    return switch (status) {
      503 => StoreGateException(
        StoreGateFailure.serverUnconfigured,
        zh('伺服器未設定完成，請稍後再試'),
      ),
      426 => StoreGateException(
        StoreGateFailure.updateRequired,
        zh('需要更新 Hopeapp 至最新版本先可以繼續用'),
      ),
      401 => StoreGateException(
        StoreGateFailure.authFailed,
        zh('登入已失效，請重新登入同步帳號'),
      ),
      403 when fileDownload => StoreGateException(
        StoreGateFailure.locked,
        zh('此站源需要贊助碼解鎖'),
      ),
      403 => StoreGateException(
        StoreGateFailure.authFailed,
        zh('登入已失效，請重新登入同步帳號'),
      ),
      _ => StoreGateException(
        StoreGateFailure.other,
        detail.isEmpty ? zh('服务器返回 $status') : zh('服务器返回 $status：$detail'),
      ),
    };
  }

  Future<(int, Uint8List, Map<String, String>)> _request(
    String method,
    Uri uri, {
    Map<String, Object?>? body,
    int limit = 1 << 20,
    Duration timeout = _requestTimeout,
  }) async {
    final client = HttpClient(context: appSecurityContext);
    try {
      final request =
          await (method == 'GET' ? client.getUrl(uri) : client.postUrl(uri))
              .timeout(timeout);
      final token = store.syncState.token.trim();
      if (loggedIn && token.isNotEmpty) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      // 逼更新標記：伺服器開咗最低版本檢查嗰陣，冇標記／舊 build
      // 會回 426。標記由 +197 起送出。
      request.headers.set('X-Hopeapp-Build', '${await currentBuildNumber()}');
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        request.headers.contentType = ContentType.json;
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close().timeout(timeout);
      final headers = <String, String>{};
      response.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join(',');
      });
      final builder = BytesBuilder(copy: false);
      var total = 0;
      // body 閒置超時：逐 chunk 重置，慢但有進度唔會誤殺，
      // 完全停頓先當 unreachable（TimeoutException 由下面接）。
      await for (final chunk in response.timeout(timeout)) {
        total += chunk.length;
        if (total > limit) {
          throw StoreGateException(
            StoreGateFailure.other,
            zh('服务器返回的数据过大，请稍后重试'),
          );
        }
        builder.add(chunk);
      }
      return (response.statusCode, builder.takeBytes(), headers);
    } on StoreGateException {
      rethrow;
    } on SocketException {
      throw StoreGateException(
        StoreGateFailure.unreachable,
        zh('连不上同步服务器，请检查网络后重试'),
      );
    } on TimeoutException {
      throw StoreGateException(
        StoreGateFailure.unreachable,
        zh('同步服务器响应超时，请稍后重试'),
      );
    } on HttpException {
      throw StoreGateException(
        StoreGateFailure.unreachable,
        zh('连不上同步服务器，请检查网络后重试'),
      );
    } finally {
      client.close(force: true);
    }
  }
}

/// 更新檢查專用 HTTP（static 路用）：同 StoreGate._request 一樣
/// 送 build header，token 有先送 Bearer；錯誤一律通用文案。
class _ServerUpdateCheck {
  _ServerUpdateCheck(String serverUrl, this.token)
    : serverUrl = serverUrl.endsWith('/')
          ? serverUrl.substring(0, serverUrl.length - 1)
          : serverUrl;

  final String serverUrl;
  final String token;

  Future<Map<String, dynamic>> getJson(String requestPath) async {
    final client = HttpClient(context: appSecurityContext);
    try {
      final request = await client
          .getUrl(Uri.parse('$serverUrl$requestPath'))
          .timeout(_requestTimeout);
      if (token.trim().isNotEmpty) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${token.trim()}',
        );
      }
      request.headers.set('X-Hopeapp-Build', '${await currentBuildNumber()}');
      final response = await request.close().timeout(_requestTimeout);
      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in response.timeout(_requestTimeout)) {
        total += chunk.length;
        if (total > (1 << 20)) {
          throw StoreGateException(StoreGateFailure.other, zh('检查更新失败，请稍后再试'));
        }
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      if (response.statusCode == 426) {
        throw StoreGateException(
          StoreGateFailure.updateRequired,
          zh('需要更新 Hopeapp 至最新版本先可以繼續用'),
        );
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw StoreGateException(StoreGateFailure.other, zh('检查更新失败，请稍后再试'));
      }
      final decoded = jsonDecode(utf8.decode(bytes));
      return decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
    } on StoreGateException {
      rethrow;
    } catch (_) {
      throw StoreGateException(
        StoreGateFailure.unreachable,
        zh('检查更新失败，请稍后再试'),
      );
    } finally {
      client.close(force: true);
    }
  }
}

// ---- 最小 zip 寫入（stored，無壓縮；核心 zip reader 照收）----

/// 兩個 id 清單內容係咪相同（次序不計）：免費名單快取比對用，
/// 相同就唔寫 syncState.json，避免每次刷新都觸發寫檔／通知。
bool _sameStringList(List<String> a, List<String> b) =>
    a.length == b.length && a.every(b.contains);

final _crcTable = () {
  final table = Uint32List(256);
  for (var i = 0; i < 256; i++) {
    var c = i;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    table[i] = c;
  }
  return table;
}();

int _crc32(Uint8List data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc = _crcTable[(crc ^ byte) & 0xFF] ^ (crc >> 8);
  }
  return crc ^ 0xFFFFFFFF;
}

Uint8List _zipModuleFiles(Uint8List manifest, Uint8List code) {
  final files = [(_manifestName, manifest), (_entryName, code)];
  final out = BytesBuilder(copy: false);
  final central = BytesBuilder(copy: false);
  const dosTime = 0;
  const dosDate = 0x21; // 1980-01-01
  for (final (name, data) in files) {
    final nameBytes = utf8.encode(name);
    final crc = _crc32(data);
    final offset = out.length;
    final local = ByteData(30);
    local.setUint32(0, 0x04034B50, Endian.little);
    local.setUint16(4, 20, Endian.little);
    local.setUint16(6, 0x0800, Endian.little); // UTF-8 names
    local.setUint16(8, 0, Endian.little); // stored
    local.setUint16(10, dosTime, Endian.little);
    local.setUint16(12, dosDate, Endian.little);
    local.setUint32(14, crc, Endian.little);
    local.setUint32(18, data.length, Endian.little);
    local.setUint32(22, data.length, Endian.little);
    local.setUint16(26, nameBytes.length, Endian.little);
    local.setUint16(28, 0, Endian.little);
    out.add(local.buffer.asUint8List());
    out.add(nameBytes);
    out.add(data);
    final entry = ByteData(46);
    entry.setUint32(0, 0x02014B50, Endian.little);
    entry.setUint16(4, 20, Endian.little);
    entry.setUint16(6, 20, Endian.little);
    entry.setUint16(8, 0x0800, Endian.little);
    entry.setUint16(10, 0, Endian.little);
    entry.setUint16(12, dosTime, Endian.little);
    entry.setUint16(14, dosDate, Endian.little);
    entry.setUint32(16, crc, Endian.little);
    entry.setUint32(20, data.length, Endian.little);
    entry.setUint32(24, data.length, Endian.little);
    entry.setUint16(28, nameBytes.length, Endian.little);
    entry.setUint32(42, offset, Endian.little);
    central.add(entry.buffer.asUint8List());
    central.add(nameBytes);
  }
  final centralOffset = out.length;
  final centralBytes = central.takeBytes();
  out.add(centralBytes);
  final end = ByteData(22);
  end.setUint32(0, 0x06054B50, Endian.little);
  end.setUint16(8, files.length, Endian.little);
  end.setUint16(10, files.length, Endian.little);
  end.setUint32(12, centralBytes.length, Endian.little);
  end.setUint32(16, centralOffset, Endian.little);
  out.add(end.buffer.asUint8List());
  return out.takeBytes();
}

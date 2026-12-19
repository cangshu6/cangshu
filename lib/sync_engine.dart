import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_device.dart';
import 'app_http.dart';
import 'app_update.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'local_store.dart';
import 'module_errors.dart';
import 'maccms_sources.dart';
import 'source_modules.dart';
import 'store_gate.dart';
import 'sync_models.dart';
import 'ui/modules/module_install.dart';
import 'zh_script.dart';

/// 帳號同步引擎：pull→套用→push 循環。失敗一律靜默重試
/// （寫診斷日誌 + lastError），唔阻 UI。下載檔案唔同步。
/// 登入後同步永遠自動（啟動/回到前台/本地修改/定時），冇開關。
class SyncEngine extends ChangeNotifier {
  SyncEngine(this.store, this.repository);

  final LocalStore store;
  final AppRepository repository;

  bool _busy = false;
  bool _authFailed = false;
  bool _updateRequired = false;
  bool _disposed = false;
  Timer? _debounce;
  Timer? _periodic;
  Timer? _moduleRetry;
  String _moduleSyncFailure = '';
  final _failedModuleIds = <String>{};

  /// 呢次啟動內啱啱註冊成功：帳號頁用嚟彈一次「註冊成功，
  /// 3 日試用」提示（見 [consumeJustRegistered]）。只係
  /// 註冊成功嗰陣先 set，登入 / 重設密碼唔 set。
  bool _justRegistered = false;

  /// 攞走「啱啱註冊成功」旗標（彈提示嗰陣用）：第一次回 true，
  /// 之後回 false，確保註冊提示只彈一次。
  bool consumeJustRegistered() {
    if (!_justRegistered) return false;
    _justRegistered = false;
    return true;
  }

  /// 攞走「伺服器要求更新」旗標（收到 426 嗰陣用）：第一次回 true，
  /// 之後回 false，確保更新提示唔會同一次同步重複彈；下次同步
  /// 再收到 426 會再 set 旗標。
  bool consumeUpdateRequired() {
    if (!_updateRequired) return false;
    _updateRequired = false;
    return true;
  }

  /// 模組同步安裝失敗提示（shell 彈 SnackBar 用）：攞走即清，
  /// 同一輪失敗只彈一次；自動重試再失敗會再 set。
  String consumeModuleSyncFailure() {
    final message = _moduleSyncFailure;
    _moduleSyncFailure = '';
    return message;
  }

  bool get busy => _busy;
  bool get authFailed => _authFailed;
  bool get updateRequired => _updateRequired;
  SyncState get state => store.syncState;
  bool get paired => state.paired;

  StoreGate get _gate => StoreGate(store, repository);

  /// 刷新商店權益快取（限制級解鎖狀態）：登入/配對/同步成功後
  /// 背景行，失敗靜默保留舊快取。
  void _refreshEntitlements() {
    if (_disposed) return;
    unawaited(_gate.refreshEntitlements());
  }

  /// 兌換贊助碼後由帳號頁呼叫，即時刷新權益快取。
  Future<void> refreshEntitlements() => _gate.refreshEntitlements();

  void start() {
    // +160 遷移：舊 IP 伺服器地址換域名版（fromJson 已處理載入時
    // 遷移，呢度確保寫返檔案，之後唔再出現舊地址）。
    if (isLegacySyncServerUrl(state.serverUrl)) {
      unawaited(
        store.saveSyncState(state.copyWith(serverUrl: defaultSyncServerUrl)),
      );
    }
    // 已登入：先用已存密鑰令加密模組即時可用，再背景刷新密鑰
    // （管理員輪換密鑰後自動跟上）。
    if (paired) {
      unawaited(
        _gate.applyStoredModuleKey().then((_) => _gate.fetchModuleKey()),
      );
    }
    store.onSyncDirty = _schedulePush;
    _periodic ??= Timer.periodic(const Duration(minutes: 15), (_) {
      if (paired) unawaited(syncNow());
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _periodic?.cancel();
    _moduleRetry?.cancel();
    if (store.onSyncDirty == _schedulePush) store.onSyncDirty = null;
    super.dispose();
  }

  /// 本輪 dirty 開始時間（push 上限用）。
  int _dirtySinceMs = 0;

  void _schedulePush() {
    if (_disposed || !paired || _authFailed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_dirtySinceMs == 0) _dirtySinceMs = now;
    // 播放進度每 5 秒 quiet 保存一次，30 秒 debounce 會俾佢
    // 無限推遲，播緊嗰陣其他裝置永遠攞唔到最新進度。dirty
    // 超過 60 秒就即刻 push，唔再等 debounce。
    if (now - _dirtySinceMs >= 60000) {
      _debounce?.cancel();
      unawaited(syncNow());
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 30), () => unawaited(syncNow()));
  }

  void onResume() {
    if (paired && !_authFailed) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(seconds: 3), () => unawaited(syncNow()));
    }
  }

  /// 上次由分頁開啟觸發同步嘅時間（記憶體，節流用）。
  int _lastTabSyncAt = 0;

  /// 開追劇分頁時觸發一次同步，入頁即見其他裝置最新追劇/收藏/
  /// 歷史。節流：距上次成功同步（lastSyncAt）或上次分頁觸發
  /// 不足 60 秒就跳過，頻繁切換分頁唔會重複觸發；未登入、
  /// 登入失效或同步進行中直接跳過（syncNow 本身亦有同樣防護）。
  void onFollowTabOpened() {
    if (_disposed || !paired || _authFailed || _busy) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = state.lastSyncAt > _lastTabSyncAt
        ? state.lastSyncAt
        : _lastTabSyncAt;
    if (now - last < const Duration(seconds: 60).inMilliseconds) return;
    _lastTabSyncAt = now;
    unawaited(syncNow());
  }

  /// App 入背景前盡力推送（唔等結果）。
  void flush() {
    if (paired && !_busy) unawaited(syncNow());
  }

  // ---- 帳號操作（UI 呼叫，錯誤以 StateError 拋出）----
  //
  // +160 起帳號頁只剩登入/註冊/登出：配對碼、設定碼、設定登入密碼
  // 同伺服器地址編輯全部移除。伺服器地址固定用預設域名
  // （defaultSyncServerUrl），syncState 欄位保留做內部覆寫。

  /// 密碼政策（同伺服器一致）：至少 8 位，包含大小寫字母及數字。
  /// 只喺設定/更改密碼時檢查；舊密碼登入不受影響。
  static bool passwordMeetsPolicy(String password) {
    if (password.length < 8 || password.length > 128) return false;
    var upper = false, lower = false, digit = false;
    for (final unit in password.codeUnits) {
      if (unit >= 0x41 && unit <= 0x5A) upper = true;
      if (unit >= 0x61 && unit <= 0x7A) lower = true;
      if (unit >= 0x30 && unit <= 0x39) digit = true;
    }
    return upper && lower && digit;
  }

  static String get passwordPolicyHint => zh('密码至少 8 位，包含大小写字母及数字');

  /// 登入時俾伺服器登記嘅裝置名（後台裝置清單顯示用）。
  String get _deviceName => kIsWeb
      ? 'Web'
      : switch (defaultTargetPlatform) {
          TargetPlatform.android => 'Android',
          TargetPlatform.iOS => 'iOS',
          TargetPlatform.windows => 'Windows',
          TargetPlatform.macOS => 'macOS',
          TargetPlatform.linux => 'Linux',
          TargetPlatform.fuchsia => 'Fuchsia',
        };

  /// 平台穩定裝置 ID（3 日試用防濫用鍵）：Android ANDROID_ID、
  /// iOS identifierForVendor；攞唔到或 Windows/macOS 冇平台
  /// 穩定 ID 時用現有 deviceId 頂住（重裝會再生，防濫用較弱）。
  /// 伺服器優先用 stableDeviceId，後備 deviceId。
  Future<String> _stableDeviceId() async {
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      final stable = await AppDevice.stableDeviceId();
      if (stable != null && stable.isNotEmpty) return stable;
    }
    return state.deviceId;
  }

  /// 用帳號密碼登入（伺服器回 per-device token，之後照常 pull）。
  Future<void> login(String username, String password) =>
      _authenticate('/login', username, password);

  /// 建立新帳號（POST /register，回覆同 /login 一樣），成功即當登入。
  Future<void> register(String username, String password) {
    if (!passwordMeetsPolicy(password)) {
      throw StateError(passwordPolicyHint);
    }
    return _authenticate('/register', username, password, isRegister: true);
  }

  /// 忘記密碼：用管理員發出嘅重設碼重設密碼，成功即當登入。
  Future<void> resetPassword(
    String username,
    String resetCode,
    String newPassword,
  ) async {
    final name = username.trim();
    if (name.isEmpty) throw StateError(zh('请输入用户名'));
    if (resetCode.trim().isEmpty) throw StateError(zh('请输入重设码'));
    if (!passwordMeetsPolicy(newPassword)) {
      throw StateError(passwordPolicyHint);
    }
    final Map<String, dynamic> result;
    try {
      result = await _request(
        'POST',
        '/reset-password',
        auth: false,
        body: {
          'username': name,
          'resetCode': resetCode.trim(),
          'newPass'
                  'word':
              newPassword,
          'deviceId': state.deviceId,
          'stableDeviceId': await _stableDeviceId(),
          'deviceName': _deviceName,
        },
      );
    } on StateError catch (failure) {
      throw StateError(_friendlyAuthError(failure.message, '/reset-password'));
    }
    await _acceptToken(result, name);
  }

  Future<void> _authenticate(
    String path,
    String username,
    String password, {
    bool isRegister = false,
  }) async {
    final name = username.trim();
    if (name.isEmpty) throw StateError(zh('请输入用户名'));
    if (password.isEmpty) throw StateError(zh('请输入密码'));
    final Map<String, dynamic> result;
    try {
      result = await _request(
        'POST',
        path,
        auth: false,
        body: {
          'username': name,
          'pass'
                  'word':
              password,
          'deviceId': state.deviceId,
          'stableDeviceId': await _stableDeviceId(),
          'deviceName': _deviceName,
        },
      );
    } on StateError catch (failure) {
      throw StateError(_friendlyAuthError(failure.message, path));
    }
    await _acceptToken(result, name, isRegister: isRegister);
  }

  /// 登入/註冊/重設成功後嘅共同收尾：存 token、刷新權益、觸發同步。
  /// [isRegister] 為 true（註冊成功）時 set 旗標，等帳號頁彈一次
  /// 試用提示（伺服器派咗試用先彈，見 trial_prompts.dart）；失敗唔 set。
  Future<void> _acceptToken(
    Map<String, dynamic> result,
    String name, {
    bool isRegister = false,
  }) async {
    final token = result['token'] as String? ?? '';
    if (token.isEmpty) throw StateError(zh('登录失败，请稍后再试'));
    await store.saveSyncState(
      state.copyWith(
        token: token,
        username: result['username'] as String? ?? name,
        lastError: '',
      ),
    );
    _authFailed = false;
    _justRegistered = isRegister;
    // 全新登入競態：權益同模組密鑰要等刷新完先同步安裝，
    // 否則贊助模組會因權益快取未更新安裝失敗又唔重試。
    try {
      await _gate.refreshEntitlements();
    } catch (_) {}
    try {
      await _gate.fetchModuleKey();
    } catch (_) {}
    unawaited(syncNow());
  }

  /// 將伺服器錯誤訊息轉成人話俾帳號頁 inline 顯示。
  String _friendlyAuthError(String message, String path) {
    if (message.contains('device limit')) {
      return zh('已达装置上限（最多 5 部装置），请联系管理员移除旧装置后再登录');
    }
    if (message.contains('409')) return zh('用户名已被使用');
    if (message.contains('429')) return zh('尝试太多次，请稍后再试');
    if (message.contains('401')) {
      if (path == '/reset-password') {
        if (message.contains('expired')) return zh('重设码已过期，请向管理员索取新码');
        if (message.contains('already used')) return zh('重设码已使用，请向管理员索取新码');
        return zh('用户名或重设码不正确');
      }
      return zh('登录失败，请检查用户名同密码');
    }
    if (message.contains('400')) {
      return path == '/login' ? zh('登录失败，请检查用户名同密码') : passwordPolicyHint;
    }
    return message;
  }

  /// 登出：清 token 同用戶名，本機資料保留（同舊解除配對一樣）。
  /// 模組密鑰一併清除，加密模組即時變不可用。試用快取同提示
  /// 去重標記一併清除，換帳號登入唔會沿用上個帳號嘅試用狀態。
  Future<void> logout() async {
    await store.saveSyncState(
      state.copyWith(
        token: '',
        username: '',
        lastPullTs: 0,
        lastSyncAt: 0,
        adultUnlocked: false,
        sponsored: false,
        moduleKey: '',
        trialUntilMs: 0,
        trialExpiredPromptShownForMs: 0,
        trialOneDayPromptShownForMs: 0,
        freeModuleIds: const [],
        lastError: '',
      ),
    );
    _justRegistered = false;
    try {
      await repository.setModuleKey('');
    } catch (_) {}
    _authFailed = false;
    notifyListeners();
  }

  // ---- 同步循環 ----

  Future<void> syncNow() async {
    if (_busy || _disposed || !paired || store.locked) return;
    if (_authFailed) return;
    _dirtySinceMs = 0;
    _busy = true;
    notifyListeners();
    final epoch = store.profileEpoch;
    // 今輪同步綁定發起嗰陣嘅帳號：中途登出/換帳號就停，
    // 唔好將舊帳號拉到嘅資料推去新帳號、或者將 lastPullTs
    // 同錯誤寫入新帳號狀態。
    final token = state.token;
    bool sameAccount() => state.token == token;
    try {
      // 安裝模組前先刷新權益，避免用舊快取誤判鎖定。
      try {
        await _gate.refreshEntitlements();
      } catch (_) {}
      // 1) Pull + 套用（遠端 LWW 勝出項）。
      final pulled = await _request('GET', '/sync?since=${state.lastPullTs}');
      final remote = [
        for (final row in pulled['items'] as List? ?? const [])
          if (row is Map) SyncItem.fromJson(Map<String, dynamic>.from(row)),
      ].where((item) => item.valid).toList();
      final serverTime =
          (pulled['serverTime'] as num?)?.toInt() ?? state.lastPullTs;
      if (!sameAccount()) return;
      final plan = await store.applySyncItems(remote, epoch: epoch);
      final moduleFailures = await _applyModulePlan(plan, epoch);
      // 2) 本地模組清單 diff（有變先標 dirty）。同步只支援
      // 商店/內置模組：本機側載模組唔入 payload、唔出墓碑，
      // 佢哋的追劇/收藏/歷史/設定記錄亦唔推送。
      final resolved = await _resolveSyncableSources();
      await _refreshModulePayloads(resolved);
      // 3) Push dirty（分批）。
      if (!sameAccount()) return;
      final snapshot = store.syncSnapshot(syncableSources: resolved.syncable);
      // 單項 data 超 server 64KB 上限嘅隔離唔推：推咗成批
      // 俾拒、之後每輪都卡死；其餘項照推，超大項留 dirty
      // 兼出錯誤提示俾用戶知有項同步唔到。
      final oversized = [
        for (final item in snapshot)
          if (syncItemDataTooLarge(item)) item,
      ];
      final pushable = [
        for (final item in snapshot)
          if (!syncItemDataTooLarge(item)) item,
      ];
      for (final chunk in chunkSyncItems(pushable)) {
        if (!sameAccount()) return;
        await _request(
          'POST',
          '/sync',
          body: {
            'items': [for (final item in chunk) item.toJson()],
          },
        );
        await store.syncClearPushed(chunk);
      }
      if (!sameAccount()) return;
      final problems = [
        if (moduleFailures.isNotEmpty)
          zh('有 ${moduleFailures.length} 个模块同步安装失败，将自动重试'),
        if (oversized.isNotEmpty) zh('有 ${oversized.length} 项记录过大，无法同步'),
      ];
      await store.saveSyncState(
        state.copyWith(
          lastPullTs: serverTime,
          lastSyncAt: DateTime.now().millisecondsSinceEpoch,
          lastError: problems.join('；'),
        ),
      );
      if (oversized.isNotEmpty) {
        DiaryService.add(
          zh(
            '[同步] 超大項隔離唔推：${oversized.map((item) => '${item.collection}/${item.id}').join(', ')}',
          ),
        );
      }
      if (moduleFailures.isNotEmpty) {
        _moduleSyncFailure = zh('有 ${moduleFailures.length} 个模块同步安装失败，将自动重试');
        DiaryService.add(zh('[同步] 模組安裝失敗待重試：${moduleFailures.join(', ')}'));
        _moduleRetry?.cancel();
        _moduleRetry = Timer(
          const Duration(seconds: 60),
          () => unawaited(syncNow()),
        );
      }
      _authFailed = false;
      _refreshEntitlements();
    } on _SyncUpdateRequired {
      // 伺服器逼更新（426）：set 旗標等 AppShell 彈更新提示，
      // 同步錯誤欄都寫明要更新，唔靜默失敗。
      _updateRequired = true;
      if (sameAccount()) {
        await _recordError(zh('需要更新 Hopeapp 至最新版本先可以继续同步'));
      }
    } on _SyncAuthFailure {
      if (sameAccount()) {
        _authFailed = true;
        await _recordError(zh('登录已失效，请重新登录'));
      }
    } catch (error) {
      if (sameAccount()) await _recordError(zh('同步失败：$error'));
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _recordError(String message) async {
    DiaryService.add(zh('[同步] $message'));
    try {
      await store.saveSyncState(state.copyWith(lastError: message));
    } catch (_) {}
  }

  /// 解析可同步的模組來源集合：內置永遠可同步；有安裝來源
  /// 記錄（本地記錄優先，其次核心記錄）按記錄；冇記錄的舊
  /// 安裝按商店索引推斷（喺索引入面當 store，唔喺當 local）。
  /// 商店索引攞唔到時退回記錄+內置，推斷唔到的舊安裝今輪
  /// 當 local 排除（唔出墓碑，唔會誤刪其他裝置的模組）。
  Future<
    ({Set<String> syncable, Set<String> excluded, List<SourceModule> modules})
  >
  _resolveSyncableSources() async {
    var modules = const <SourceModule>[];
    try {
      modules = await repository.modules();
    } catch (_) {}
    var storeIds = <String>{};
    try {
      storeIds = {
        for (final entry in (await _gate.fetchIndex()).entries) entry.id,
      };
    } catch (_) {}
    final syncable = <String>{...storeIds};
    final excluded = <String>{};
    // MacCMS 伺服器站源唔係模組：追劇/歷史照常同步（入 syncable），
    // 但唔出模組 payload/墓碑（入 excluded，唔好將舊裝置嘅模組
    // 記錄當刪除傳播）。
    for (final id in macCmsSourceIds(store)) {
      syncable.add(id);
      excluded.add(id);
    }
    // 日本AV JavBus 內建源同 MacCMS 一樣：追劇／歷史照同步，
    // 唔出模組 payload／墓碑。（女優追蹤行 user settings 同步。）
    syncable.add('javbus');
    excluded.add('javbus');
    for (final entry in store.moduleOrigins.entries) {
      if (entry.value == 'local') {
        syncable.remove(entry.key);
      } else {
        syncable.add(entry.key);
      }
    }
    for (final module in modules) {
      if (!module.installed || module.id.isEmpty) continue;
      final origin = module.bundled
          ? 'builtin'
          : (store.moduleOriginOf(module.id) ??
                (module.origin.isNotEmpty
                    ? module.origin
                    : (storeIds.contains(module.id) ? 'store' : 'local')));
      if (origin == 'local') {
        excluded.add(module.id);
        syncable.remove(module.id);
      } else {
        syncable.add(module.id);
      }
    }
    return (syncable: syncable, excluded: excluded, modules: modules);
  }

  Future<void> _refreshModulePayloads(
    ({Set<String> syncable, Set<String> excluded, List<SourceModule> modules})
    resolved,
  ) async {
    try {
      final modules = resolved.modules;
      // 防呆：空清單唔好行 diff，瞬時空讀取唔可以 mass-tombstone。
      if (modules.isEmpty) return;
      final order = store.sourceOrder;
      final payloads = <String, String>{};
      for (final module in modules) {
        if (!module.installed || module.id.isEmpty) continue;
        if (!resolved.syncable.contains(module.id)) continue;
        payloads[module.id] = jsonEncode({
          'version': module.version,
          'enabled': store.sourceEnabled(module.id),
          'order': order.indexOf(module.id),
        });
      }
      // 對賬保留：已同步記錄但未裝到（安裝失敗待重試）嘅模組，
      // payload 照留，唔好出墓碑刪埋其他裝置嗰份。
      for (final entry in store.syncedModulePayloads.entries) {
        if (!payloads.containsKey(entry.key) &&
            resolved.syncable.contains(entry.key) &&
            !resolved.excluded.contains(entry.key)) {
          payloads[entry.key] = entry.value;
        }
      }
      await store.syncTouchModules(payloads, excludedIds: resolved.excluded);
    } catch (_) {}
  }

  Future<List<String>> _applyModulePlan(
    ({List<SyncItem> install, List<String> uninstall}) plan,
    int epoch,
  ) async {
    final failures = <String>[];
    // 對賬：已同步記錄但本機未裝（之前安裝失敗）嘅模組，
    // 今輪一齊重試，唔靠 pull 再派（lastPullTs 已推進）。
    final installItems = [...plan.install];
    final plannedIds = {for (final item in plan.install) item.id};
    // 只對賬之前失敗過嘅（記憶體名單／上次錯誤記錄），
    // 用戶本機主動卸載嘅唔好裝返。
    final reconcile =
        _failedModuleIds.isNotEmpty || state.lastError.contains(zh('模块同步安装失败'));
    for (final entry in store.syncedModulePayloads.entries) {
      if (!reconcile) break;
      if (_failedModuleIds.isNotEmpty &&
          !_failedModuleIds.contains(entry.key)) {
        continue;
      }
      if (plannedIds.contains(entry.key)) continue;
      Object? data;
      try {
        data = jsonDecode(entry.value);
      } catch (_) {}
      installItems.add(
        SyncItem(
          collection: 'modules',
          id: entry.key,
          data: data,
          updatedAt: 0,
          deleted: false,
        ),
      );
    }
    if (installItems.isEmpty && plan.uninstall.isEmpty) return failures;
    try {
      final installedModules = {
        for (final module in await repository.modules()) module.id: module,
      };
      final installed = installedModules.keys.toSet();
      for (final id in plan.uninstall) {
        // 內置模組唔跟同步刪除：每部機都有，舊版本裝置嘅墓碑唔可以
        // 卸載咗佢（核心亦會拒絕）；停用狀態經 enabled payload 同步。
        if (installedModules[id]?.bundled ?? false) continue;
        // 本機側載模組唔受同步管理：其他裝置（舊版）嘅墓碑唔可以
        // 卸載咗佢。
        final localOrigin =
            store.moduleOriginOf(id) ?? installedModules[id]?.origin ?? '';
        if (localOrigin == 'local') continue;
        if (!installed.contains(id)) continue;
        try {
          await repository.uninstallModule(id);
        } catch (error) {
          DiaryService.add(zh('[同步] 卸载模块 $id 失败：$error'));
        }
      }
      // 同步自動安裝行商店閘門（伺服器優先）：鎖定模組會失敗入
      // 日誌，唔會繞過權益。公開倉庫鏡像已刪，索引攞唔到
      // 就跳過，唔退回任何公開路徑。
      Map<String, ModuleIndexEntry> gated = const {};
      try {
        gated = {
          for (final entry in (await _gate.fetchIndex()).entries)
            entry.id: entry,
        };
      } catch (_) {}
      for (final item in installItems) {
        if (store.profileEpoch != epoch || store.locked) return failures;
        if (installed.contains(item.id)) continue;
        final entry = gated[item.id];
        // 同步只支援商店/內置模組：索引入面冇的模組（其他裝置
        // 側載的，或者伺服器索引今次攞唔到）靜默跳過，唔嘗試
        // 安裝、唔寫錯誤日誌，下次同步再試。
        if (entry == null) continue;
        try {
          final prepared = await _gate.prepareIndexed(entry);
          final payload = item.data is Map
              ? Map<String, dynamic>.from(item.data as Map)
              : const <String, dynamic>{};
          await applyModuleInstall(
            repository,
            store,
            prepared,
            enable: payload['enabled'] != false,
            origin: entry.bundled ? 'builtin' : 'store',
          );
        } catch (error) {
          failures.add(item.id);
          _failedModuleIds.add(item.id);
          DiaryService.add(zh('[同步] 安装模块 ${item.id} 失败：$error'));
        }
      }
    } catch (_) {}
    return failures;
  }

  // ---- HTTP ----

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, Object?>? body,
    bool auth = true,
  }) async {
    final client = HttpClient(context: appSecurityContext);
    try {
      final uri = Uri.parse('${state.serverUrl}$path');
      final request =
          await (method == 'GET' ? client.getUrl(uri) : client.postUrl(uri))
              .timeout(const Duration(seconds: 15));
      if (auth) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${state.token}',
        );
      }
      // 逼更新標記：伺服器開咗最低版本檢查嗰陣，冇標記／舊 build
      // 會回 426。標記由 +197 起送出。
      request.headers.set('X-Hopeapp-Build', '${await currentBuildNumber()}');
      if (body != null) {
        // Explicit Content-Length: some servers (incl. Python
        // BaseHTTPRequestHandler) do not decode chunked request bodies.
        final bytes = utf8.encode(jsonEncode(body));
        request.headers.contentType = ContentType.json;
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      final text = await response.transform(utf8.decoder).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        if (response.statusCode == 426) {
          throw _SyncUpdateRequired();
        }
        if (auth &&
            (response.statusCode == 401 || response.statusCode == 403)) {
          throw const _SyncAuthFailure();
        }
        var detail = '';
        try {
          final decodedError = jsonDecode(text);
          if (decodedError is Map && decodedError['error'] is String) {
            detail = decodedError['error'] as String;
          }
        } catch (_) {}
        throw StateError(
          detail.isEmpty
              ? zh('服务器返回 ${response.statusCode}')
              : zh('服务器返回 ${response.statusCode}：${maskErrorText(detail)}'),
        );
      }
      final decoded = jsonDecode(text);
      return decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
    } on StateError {
      rethrow;
    } on TimeoutException {
      throw StateError(zh('同步服务器响应超时，请稍后重试'));
    } on SocketException {
      throw StateError(zh('连不上同步服务器，请检查网络后重试'));
    } on HttpException {
      throw StateError(zh('连不上同步服务器，请检查网络后重试'));
    } on HandshakeException {
      throw StateError(zh('同步服务器安全连接失败，请检查网络后重试'));
    } finally {
      client.close(force: true);
    }
  }
}

class _SyncAuthFailure implements Exception {
  const _SyncAuthFailure();
}

/// 伺服器要求更新（HTTP 426：冇版本標記／build 低過最低要求）。
/// 用 StateError 子類，等登入／註冊嗰邊嘅 _friendlyAuthError 照
/// 原文顯示「需要更新」提示，唔會被改寫做登入失敗。
class _SyncUpdateRequired extends StateError {
  _SyncUpdateRequired() : super(zh('需要更新 Hopeapp 至最新版本先可以继续用'));
}

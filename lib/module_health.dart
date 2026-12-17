import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'core_bridge.dart';
import 'models.dart';
import 'source_modules.dart';

/// 模組健康檢查（2.0.2）：用戶喺「我的 → 模組健康檢查」手動觸發，
/// 逐個已安裝模組行 load → categories → catalog → detail 四個階段，
/// 邊個階段死就停喺邊度，唔會逐個分類/逐部作品爆打站方。
/// 並行有界（預設 3 個模組同時），每階段有 timeout；已停用／
/// 未解鎖／本地模組預檢跳過，auth/timeout/network/rate_limit
/// 只算暫時無法確認，唔上傳唔計故障。
///
/// 失敗回報去同步伺服器 POST /module-health/report（見
/// hopeapp-sync-server server.py handle_module_health_report）：
/// 只送 moduleId/moduleVersion/stage/errorCode/已清洗 error 同計數，
/// 唔送帳號密碼、觀看紀錄、作品標題或成功清單。Server 去重鍵
/// (module_id, app_version, stage, error_hash)；本地再加一層去重，
/// 同模組同版本同錯誤上傳過就唔再上傳（見 LocalStore
/// moduleHealthReportedKeys）。

/// 一個模組喺某個階段失敗。
class ModuleHealthFailure {
  const ModuleHealthFailure({
    required this.moduleId,
    required this.moduleVersion,
    required this.stage,
    required this.errorCode,
    required this.error,
  });

  final String moduleId;
  final String moduleVersion;

  /// load / categories / catalog / detail（同 server HEALTH_STAGES 一致）。
  final String stage;

  /// timeout / network / http / parse / empty / auth / rate_limit /
  /// load_error / unknown（同 server HEALTH_ERROR_CODES 一致）。
  final String errorCode;

  /// 已清洗錯誤文字（冇 URL、憑證、標題；截斷 300 字）。
  final String error;

  /// 本地去重鍵：同模組同版本同階段同錯誤只上傳一次。
  String get dedupeKey =>
      '$moduleId|$moduleVersion|$stage|'
      '${sha256.convert(utf8.encode('$errorCode\n$error'))}';

  Map<String, Object?> toJson() => {
    'moduleId': moduleId,
    'moduleVersion': moduleVersion,
    'stage': stage,
    'errorCode': errorCode,
    'error': error,
  };
}

/// 單個模組檢查結果：ok / skipped（預檢跳過）/ inconclusive
/// （auth/timeout/network/rate_limit，唔當故障、唔上傳）/ failure
/// （真故障先入 failures 上傳）。
class ModuleHealthResult {
  const ModuleHealthResult({
    required this.module,
    this.failure,
    this.skippedReason = '',
    this.inconclusiveReason = '',
    this.inconclusiveCode = '',
  });

  final SourceModule module;
  final ModuleHealthFailure? failure;
  final String skippedReason;

  /// 暫時無法確認原因（用戶可見文案，書面語）。
  final String inconclusiveReason;

  /// auth / timeout / network / rate_limit。
  final String inconclusiveCode;

  bool get ok =>
      failure == null && skippedReason.isEmpty && inconclusiveReason.isEmpty;
  bool get skipped => skippedReason.isNotEmpty;
  bool get inconclusive => inconclusiveReason.isNotEmpty;
}

/// 唔當真故障嘅分類：要登入/驗證、逾時、網絡、限流（含核心
/// read registry 爆上限嘅 busy 句）。呢啲唔上傳、唔計「有問題」。
const nonReportableHealthCodes = {'auth', 'timeout', 'network', 'rate_limit'};

bool isReportableHealthCode(String code) =>
    !nonReportableHealthCodes.contains(code);

class ModuleHealthSummary {
  const ModuleHealthSummary(this.results);

  final List<ModuleHealthResult> results;

  int get checkedCount => results.where((r) => !r.skipped).length;
  int get okCount => results.where((r) => r.ok).length;
  int get skippedCount => results.where((r) => r.skipped).length;
  int get inconclusiveCount => results.where((r) => r.inconclusive).length;
  List<ModuleHealthFailure> get failures => [
    for (final result in results) ?result.failure,
  ];
}

/// 將錯誤分類做 server 認得嘅 errorCode。transient（timeout/network/
/// rate_limit）同 auth（要登入/驗證）同真故障分開，排程嗰邊先唔會
/// 將一時網絡問題當模組壞咗去改 code。
String classifyHealthError(Object error) {
  if (error is TimeoutException) return 'timeout';
  final text = error.toString().toLowerCase();
  bool has(List<String> needles) => needles.any(text.contains);
  if (has([
    '429',
    'too many',
    'rate limit',
    'rate_limit',
    '限流',
    '頻繁',
    '频繁',
    // Go read registry 爆上限（app_requests.go）同站方同義句：
    // 係暫時 busy，唔係模組壞。2026-12-17 100 條回報 95 條係
    // 呢句假陽性，之前冇認到跌落 unknown 照上傳。
    '正在处理的请求较多',
    '正在處理的請求較多',
    '请求较多',
    '請求較多',
    '请稍后重试',
    '請稍後重試',
    '稍后再试',
    '稍後再試',
    'context canceled',
    'context cancelled',
  ])) {
    return 'rate_limit';
  }
  if (has([
    '401',
    '403',
    'unauthorized',
    'forbidden',
    'login',
    'sign in',
    '登录',
    '登入',
    '验证',
    '驗證',
    'captcha',
    'cloudflare',
    '人机',
    '人機',
    // 未贊助/未解鎖模組（加密模組冇密鑰）唔係模組壞，歸 auth，
    // 唔上傳唔計問題（預檢亦會先 skip 未解鎖）。
    'decrypt',
    '解密',
    '赞助',
    '贊助',
    '解锁',
    '解鎖',
    '锁定',
    '鎖定',
    'entitlement',
  ])) {
    return 'auth';
  }
  if (has(['timeout', 'timed out', '超时', '超時'])) return 'timeout';
  if (has([
    'socket',
    'network',
    'connection',
    'dns',
    'host lookup',
    '网络',
    '網絡',
    '连接',
    '連接',
  ])) {
    return 'network';
  }
  if (has(['format', 'parse', 'json', '解析', '格式'])) return 'parse';
  if (has([
    'http',
    'statuscode',
    '服务器返回',
    '伺服器返回',
    '502',
    '503',
    '504',
    '500',
  ])) {
    return 'http';
  }
  return 'unknown';
}

/// 清洗錯誤文字先上傳：剔走 URL（可能含 token/標題）、憑證樣式、
/// 長 hex/base64 串同已知作品標題，截斷 300 字。Server 會再清洗
/// 一次，呢度係第一道，確保標題/憑證唔離開裝置。
String sanitizeHealthErrorText(String raw, {List<String> strip = const []}) {
  var text = raw;
  for (final needle in strip) {
    if (needle.trim().isNotEmpty) text = text.replaceAll(needle, '…');
  }
  text = text
      .replaceAll(RegExp(r'https?://\S+'), '[url]')
      .replaceAll(
        RegExp(
          r'(bearer|token|password|passwd|cookie|authorization)\s*[:=]?\s*\S+',
          caseSensitive: false,
        ),
        r'$1=[redacted]',
      )
      .replaceAll(RegExp(r'\b[0-9a-fA-F]{32,}\b'), '[hex]')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return text.length <= 300 ? text : text.substring(0, 300);
}

/// 砌 server payload。欄位同 server.py handle_module_health_report
/// 對齊：appVersion 必填（<2.0.1 server ignore）、platform 只收
/// windows/ios/android/macos/unknown、failures ≤200。
Map<String, Object?> buildHealthReportPayload({
  required String appVersion,
  required int appBuild,
  required String platform,
  required ModuleHealthSummary summary,
  required List<ModuleHealthFailure> failuresToReport,
}) => {
  'appVersion': appVersion,
  'appBuild': appBuild,
  'platform': platform,
  'checkedCount': summary.checkedCount,
  'okCount': summary.okCount,
  // 舊 server 只認 skippedCount：預檢跳過＋暫時無法確認都唔係
  // 故障，一齊計入 skipped；inconclusiveCount 俾新 server/日誌。
  'skippedCount': summary.skippedCount + summary.inconclusiveCount,
  'inconclusiveCount': summary.inconclusiveCount,
  'failures': [
    for (final failure in failuresToReport.take(200)) failure.toJson(),
  ],
};

/// 行一輪健康檢查。預檢 [skipReason] 回非空就跳過唔檢唔上傳
/// （已停用／未解鎖／本地模組由 UI 傳入判斷）。每 worker 用
/// 固定 health-N lane，categories/catalog 共用同一 read scope，
/// 檢幾多模組都只佔 concurrency 個 Go session，唔爆 128 上限。
/// busy/限流/網絡錯誤退避重試（[retryDelays]），重試後仍係
/// auth/timeout/network/rate_limit 就 inconclusive，唔上傳。
/// [onProgress] 每完成一個模組回報（done/total/result），UI 即時更新。
/// [cancelled] 回 true 後唔再開始新模組（進行中嗰啲等佢完）。
Future<ModuleHealthSummary> runModuleHealthCheck({
  required AppRepository repository,
  int concurrency = 3,
  Duration stageTimeout = const Duration(seconds: 20),
  void Function(int done, int total, ModuleHealthResult result)? onProgress,
  bool Function()? cancelled,
  String Function(SourceModule module)? skipReason,
  List<Duration> retryDelays = const [
    Duration(milliseconds: 400),
    Duration(milliseconds: 1200),
  ],
  Future<void> Function(Duration delay)? delay,
}) async {
  final modules = [
    for (final module in await repository.modules())
      if (module.installed && module.id.isNotEmpty) module,
  ];
  final results = List<ModuleHealthResult?>.filled(modules.length, null);
  var next = 0;
  var done = 0;

  Future<ModuleHealthResult> check(SourceModule module, String lane) async {
    final skip = skipReason?.call(module).trim() ?? '';
    if (skip.isNotEmpty) {
      return ModuleHealthResult(module: module, skippedReason: skip);
    }
    // 本地模組唔上傳：就算 UI 冇傳 skipReason 都兜底。
    if (module.origin == 'local') {
      return ModuleHealthResult(
        module: module,
        skippedReason: '本地模块跳过（不回报）',
      );
    }
    ModuleHealthResult fail(String stage, String code, String error) =>
        ModuleHealthResult(
          module: module,
          failure: ModuleHealthFailure(
            moduleId: module.id,
            moduleVersion: module.version,
            stage: stage,
            errorCode: code,
            error: sanitizeHealthErrorText(error),
          ),
        );
    ModuleHealthResult inconclusive(String code) => ModuleHealthResult(
      module: module,
      inconclusiveCode: code,
      inconclusiveReason: switch (code) {
        'auth' => '需要登录或验证，暂时无法确认（不回报）',
        'timeout' => '请求超时，暂时无法确认（不回报）',
        'network' => '网络异常，暂时无法确认（不回报）',
        _ => '请求较多或站点限流，暂时无法确认（不回报）',
      },
    );
    // 單階段退避重試：只重試 busy/限流/網絡（timeout 已等足
    // stageTimeout，唔再等；auth 重試冇用）。重試用盡先拋出，
    // 由 caller 分類做 inconclusive。
    Future<T> stage<T>(Future<T> Function() run) async {
      var attempt = 0;
      while (true) {
        try {
          return await run().timeout(stageTimeout);
        } catch (error) {
          final code = classifyHealthError(error);
          final retryable = code == 'rate_limit' || code == 'network';
          if (!retryable || attempt >= retryDelays.length) rethrow;
          final wait = retryDelays[attempt++];
          await (delay?.call(wait) ?? Future<void>.delayed(wait));
          if (cancelled?.call() ?? false) rethrow;
        }
      }
    }

    ModuleHealthResult stageFailure(String stageName, Object error) {
      final code = classifyHealthError(error);
      return isReportableHealthCode(code)
          ? fail(stageName, code, '$error')
          : inconclusive(code);
    }

    // load：核心載入模組時已經記低嘅錯誤（JS 語法/解密失敗等）。
    // 解密/未解鎖類歸 auth 跳過唔上傳，其餘 load_error 先回報。
    if (module.error.trim().isNotEmpty) {
      final code = classifyHealthError(module.error);
      if (!isReportableHealthCode(code)) return inconclusive(code);
      return fail(
        'load',
        code == 'unknown' ? 'load_error' : code,
        module.error,
      );
    }
    // categories
    final List<CatalogCategory> categories;
    try {
      categories = await stage(
        () => repository.categories(module.id, lane: lane),
      );
    } catch (error) {
      return stageFailure('categories', error);
    }
    if (categories.isEmpty) {
      return fail('categories', 'empty', 'categories empty');
    }
    var categoryId = '';
    for (final category in categories) {
      if (!category.local && category.id.isNotEmpty) {
        categoryId = category.id;
        break;
      }
    }
    // catalog：第一個真分類第一頁。
    final CatalogPage page;
    try {
      page = await stage(
        () => repository.catalog(
          module.id,
          page: 1,
          category: categoryId,
          lane: lane,
        ),
      );
    } catch (error) {
      return stageFailure('catalog', error);
    }
    if (page.items.isEmpty) {
      final warning = page.warning.trim();
      if (warning.isNotEmpty) {
        final code = classifyHealthError(warning);
        if (!isReportableHealthCode(code)) return inconclusive(code);
      }
      return fail(
        'catalog',
        'empty',
        warning.isEmpty ? 'catalog empty' : warning,
      );
    }
    // detail：第一部作品。直播源冇詳情頁概念，跳過呢階段。
    if (!module.live) {
      final first = page.items.first;
      try {
        final detail = await stage(() => repository.detail(first));
        if (detail.episodes.isEmpty) {
          final warning = detail.warning.trim();
          if (warning.isNotEmpty) {
            final code = classifyHealthError(warning);
            if (!isReportableHealthCode(code)) return inconclusive(code);
          }
          return ModuleHealthResult(
            module: module,
            failure: ModuleHealthFailure(
              moduleId: module.id,
              moduleVersion: module.version,
              stage: 'detail',
              errorCode: 'empty',
              error: sanitizeHealthErrorText(
                warning.isEmpty ? 'detail episodes empty' : warning,
                strip: [first.title],
              ),
            ),
          );
        }
      } catch (error) {
        final code = classifyHealthError(error);
        if (!isReportableHealthCode(code)) return inconclusive(code);
        return ModuleHealthResult(
          module: module,
          failure: ModuleHealthFailure(
            moduleId: module.id,
            moduleVersion: module.version,
            stage: 'detail',
            errorCode: code,
            error: sanitizeHealthErrorText('$error', strip: [first.title]),
          ),
        );
      }
    }
    return ModuleHealthResult(module: module);
  }

  Future<void> worker(int workerIndex) async {
    final lane = 'health-$workerIndex';
    while (true) {
      if (cancelled?.call() ?? false) return;
      final index = next++;
      if (index >= modules.length) return;
      final result = await check(modules[index], lane);
      results[index] = result;
      done++;
      onProgress?.call(done, modules.length, result);
    }
  }

  final workers = concurrency < 1 ? 1 : concurrency;
  await Future.wait([for (var i = 0; i < workers; i++) worker(i)]);
  return ModuleHealthSummary([for (final result in results) ?result]);
}

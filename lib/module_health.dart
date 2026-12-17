import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'core_bridge.dart';
import 'models.dart';
import 'source_modules.dart';

/// 模組健康檢查（2.0.2）：用戶喺「我的 → 模組健康檢查」手動觸發，
/// 逐個已安裝模組行 load → categories → catalog → detail 四個階段，
/// 邊個階段死就停喺邊度，唔會逐個分類/逐部作品爆打站方。
/// 並行有界（預設 3 個模組同時），每階段有 timeout。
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

/// 單個模組檢查結果：ok / skipped（已停用等，唔上傳）/ failure。
class ModuleHealthResult {
  const ModuleHealthResult({
    required this.module,
    this.failure,
    this.skippedReason = '',
  });

  final SourceModule module;
  final ModuleHealthFailure? failure;
  final String skippedReason;

  bool get ok => failure == null && skippedReason.isEmpty;
  bool get skipped => skippedReason.isNotEmpty;
}

class ModuleHealthSummary {
  const ModuleHealthSummary(this.results);

  final List<ModuleHealthResult> results;

  int get checkedCount => results.where((r) => !r.skipped).length;
  int get okCount => results.where((r) => r.ok).length;
  int get skippedCount => results.where((r) => r.skipped).length;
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
  if (has(['429', 'too many', 'rate limit', 'rate_limit', '限流', '頻繁', '频繁'])) {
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
    // 排程唔會當真故障去修；但照檢照回報，唔排除成人/非免費。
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
  'skippedCount': summary.skippedCount,
  'failures': [
    for (final failure in failuresToReport.take(200)) failure.toJson(),
  ],
};

/// 行一輪健康檢查：全部已安裝模組都檢，唔排除成人/非免費/已停用
/// （確保已上架模組壞咗有人報、排程修得返）。
/// [onProgress] 每完成一個模組回報（done/total/result），UI 即時更新。
/// [cancelled] 回 true 後唔再開始新模組（進行中嗰啲等佢完）。
Future<ModuleHealthSummary> runModuleHealthCheck({
  required AppRepository repository,
  int concurrency = 3,
  Duration stageTimeout = const Duration(seconds: 20),
  void Function(int done, int total, ModuleHealthResult result)? onProgress,
  bool Function()? cancelled,
}) async {
  final modules = [
    for (final module in await repository.modules())
      if (module.installed && module.id.isNotEmpty) module,
  ];
  final results = List<ModuleHealthResult?>.filled(modules.length, null);
  var next = 0;
  var done = 0;

  Future<ModuleHealthResult> check(SourceModule module) async {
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
    // load：核心載入模組時已經記低嘅錯誤（JS 語法/解密失敗等）。
    // 解密/未解鎖類歸 auth（唔係模組壞），其餘 load_error。
    if (module.error.trim().isNotEmpty) {
      final code = classifyHealthError(module.error);
      return fail(
        'load',
        code == 'unknown' ? 'load_error' : code,
        module.error,
      );
    }
    // categories
    final List<CatalogCategory> categories;
    try {
      categories = await repository.categories(module.id).timeout(stageTimeout);
    } catch (error) {
      return fail('categories', classifyHealthError(error), '$error');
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
      page = await repository
          .catalog(module.id, page: 1, category: categoryId)
          .timeout(stageTimeout);
    } catch (error) {
      return fail('catalog', classifyHealthError(error), '$error');
    }
    if (page.items.isEmpty) {
      return fail(
        'catalog',
        'empty',
        page.warning.trim().isEmpty ? 'catalog empty' : page.warning,
      );
    }
    // detail：第一部作品。直播源冇詳情頁概念，跳過呢階段。
    if (!module.live) {
      final first = page.items.first;
      try {
        final detail = await repository.detail(first).timeout(stageTimeout);
        if (detail.episodes.isEmpty) {
          return ModuleHealthResult(
            module: module,
            failure: ModuleHealthFailure(
              moduleId: module.id,
              moduleVersion: module.version,
              stage: 'detail',
              errorCode: 'empty',
              error: sanitizeHealthErrorText(
                detail.warning.trim().isEmpty
                    ? 'detail episodes empty'
                    : detail.warning,
                strip: [first.title],
              ),
            ),
          );
        }
      } catch (error) {
        return ModuleHealthResult(
          module: module,
          failure: ModuleHealthFailure(
            moduleId: module.id,
            moduleVersion: module.version,
            stage: 'detail',
            errorCode: classifyHealthError(error),
            error: sanitizeHealthErrorText('$error', strip: [first.title]),
          ),
        );
      }
    }
    return ModuleHealthResult(module: module);
  }

  Future<void> worker() async {
    while (true) {
      if (cancelled?.call() ?? false) return;
      final index = next++;
      if (index >= modules.length) return;
      final result = await check(modules[index]);
      results[index] = result;
      done++;
      onProgress?.call(done, modules.length, result);
    }
  }

  final workers = concurrency < 1 ? 1 : concurrency;
  await Future.wait([for (var i = 0; i < workers; i++) worker()]);
  return ModuleHealthSummary([for (final result in results) ?result]);
}

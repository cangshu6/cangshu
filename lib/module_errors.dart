import 'zh_script.dart';

/// 用戶可見錯誤遮蔽：URL 一律收窄做「[地址]」（跟播放層
/// _diagnostic 先例），裸寫嘅 GitHub 帳號路徑淨留 host，
/// 再截長。搜尋／詳情／更新／商店／手動入 URL 裝模組嘅
/// 錯誤經 AppFailure／StoreGateException 統一過呢度，
/// 唔可以原樣拋站源 URL 或者帳號 repo 路徑出街。
final _errorUrlPattern = RegExp(
  r'[a-zA-Z][a-zA-Z0-9+.-]*://[^\s\u3000-\u9fff\uff00-\uffef，。；：、）】」』]+',
);
final _errorBareGitHubPattern = RegExp(
  r'(raw\.githubusercontent\.com|github\.com|cdn\.jsdelivr\.net/gh)/[^\s\u3000-\u9fff\uff00-\uffef，。；：、）】」』]+',
);

String maskErrorText(String text) {
  var masked = text.replaceAll(_errorUrlPattern, '[地址]');
  masked = masked.replaceAllMapped(
    _errorBareGitHubPattern,
    (match) => '${match.group(1)}/[地址]',
  );
  return masked.length > 300 ? masked.substring(0, 300) : masked;
}

/// 診斷日記遮蔽：日記會俾用戶匯出分享，詳細錯誤淨留
/// scheme://host 同原文嘅 HTTP status，帳號／repo／檔案
/// 路徑、query、userinfo 一律剝走。
String maskDiaryText(String text) {
  var masked = text.replaceAllMapped(_errorUrlPattern, (match) {
    final uri = Uri.tryParse(match.group(0)!);
    if (uri == null || uri.host.isEmpty) return '[地址]';
    return '${uri.scheme}://${uri.host}';
  });
  masked = masked.replaceAllMapped(
    _errorBareGitHubPattern,
    (match) => '${match.group(1)}/[地址]',
  );
  return masked.length > 500 ? masked.substring(0, 500) : masked;
}

/// Go 核心 errModuleKeyMissing 的原文（native/core/module_crypto.go:22）。
/// 模組錯誤只係字串由核心傳過嚟，Dart 側用字串對照認。
const moduleKeyMissingError = '此模組需要登入帳號後才可使用';

/// 按登入／贊助狀態改寫模組錯誤文案：
/// - 未登入：經 zh() 轉換顯示（Go 原文係繁體，簡體模式要轉做簡體）。
/// - 已登入但未贊助（例如試用過期）：改做贊助提示。
/// - 其他錯誤：原樣返回。
String displayModuleError(
  String error, {
  required bool loggedIn,
  required bool adultUnlocked,
}) {
  if (error == moduleKeyMissingError && !loggedIn) {
    return zh('此模組需要登入帳號後才可使用');
  }
  if (error == moduleKeyMissingError && loggedIn && !adultUnlocked) {
    return zh('需要赞助才可以使用');
  }
  return maskErrorText(error);
}

/// 「需要贊助才可以使用」標示判斷（fix26 第 12 樣）：未贊助
/// 狀態下所有非免費模組都要顯示，唔淨限限制級（非限制級
/// 非免費模組一樣要贊助先可用，之前冇加密錯誤就冇標示）。
/// 免費模組唔出、已贊助（adultUnlocked）唔出。
bool moduleNeedsSponsorLabel({
  required bool adultUnlocked,
  required bool isFreeModule,
}) => !adultUnlocked && !isFreeModule;

/// 限流／暫時性錯誤判定：429／503、請求太頻繁、Cloudflare
/// 挑戰、網絡逾時等。呢類錯誤唔係未登入，UI 唔可以出
/// 「需要登入」＋登入掣（MissAV 分類載入撞限流時 tabs 空，
/// 舊版誤報登入，要重開 App 先正常）。
bool isRateLimitError(String error) {
  final lower = error.toLowerCase();
  return lower.contains('429') ||
      lower.contains('503') ||
      lower.contains('too many requests') ||
      lower.contains('rate limit') ||
      lower.contains('rate-limit') ||
      error.contains('限流') ||
      error.contains('请求太频繁') ||
      error.contains('請求太頻繁') ||
      error.contains('访问太频繁') ||
      error.contains('訪問太頻繁') ||
      error.contains('稍后再试') ||
      error.contains('稍後再試');
}

/// 暫時性錯誤（限流／網絡／Cloudflare）：值得自動退避重試，
/// 唔使用戶重開 App 或手動刷新。
bool isTransientModuleError(String error) {
  if (isRateLimitError(error)) return true;
  final lower = error.toLowerCase();
  return lower.contains('timeout') ||
      lower.contains('timed out') ||
      lower.contains('connection') ||
      lower.contains('socket') ||
      lower.contains('dns') ||
      lower.contains('cloudflare') ||
      lower.contains('cf_challenge') ||
      lower.contains('waf_challenge') ||
      lower.contains('safeline') ||
      lower.contains('chaitin') ||
      lower.contains('just a moment') ||
      error.contains('超时') ||
      error.contains('逾時') ||
      error.contains('网络') ||
      error.contains('網絡') ||
      error.contains('连接') ||
      error.contains('連接') ||
      error.contains('人机验证') ||
      error.contains('人機驗證');
}

/// 明確要求登入嘅錯誤。限流錯誤就算同時含登入字眼都唔算
/// （站方限流頁常帶登入連結字樣）。
bool isLoginRequiredError(String error) {
  if (error.isEmpty || isRateLimitError(error)) return false;
  final lower = error.toLowerCase();
  return error.contains('需要登入') ||
      error.contains('需要登录') ||
      error.contains('请先登录') ||
      error.contains('請先登入') ||
      error.contains('未授权') ||
      error.contains('未授權') ||
      error.contains('需要账号') ||
      error.contains('需要帳號') ||
      lower.contains('login required') ||
      lower.contains('unauthorized') ||
      lower.contains('401');
}

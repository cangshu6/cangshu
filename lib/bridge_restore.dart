/// 開模組／讀內容之前，橋接要做啲乜嘅純邏輯決策。
///
/// 背景：WebView 橋接登記（回環端口、域名、Cookie、UA）只存在
/// 程序記憶體（Dart HttpServer＋Go 核心全域 map），關 App 重開就
/// 冇咗；但登入 Cookie 本身持久化咗（WebView Cookie store＋模組
/// setCookies 狀態），所以重開後只要靜默重新登記一次就恢復，
/// 唔使用戶再入瀏覽器登入撳「保存」。
///
/// - [BridgeEnsureAction.restore]：已保存登入＋申報 auth.bridge
///   嘅模組，今個程序未登記過橋接——靜默無頭載入一次重新登記，
///   唔彈任何 UI（未登入用戶唔會被騷擾，呢條路只喺保存過登入
///   先行）。唔受「背景自動驗證」開關影響：呢個係用戶主動開
///   模組嗰陣嘅按需恢復，唔係背景驗證。
/// - [BridgeEnsureAction.verify]：原有按需驗證（browserFetch／
///   verifyUrl 模組驗證過期先行，探到互動挑戰先彈驗證頁），
///   受背景自動驗證開關控制。
/// - [BridgeEnsureAction.none]：乜都唔使做。
enum BridgeEnsureAction { none, verify, restore }

BridgeEnsureAction bridgeEnsureAction({
  required bool browserFetch,
  required bool hasVerifyUrl,
  required bool authBridge,
  required bool loginSaved,
  required bool bridgeRegistered,
  required bool verifiedFresh,
  required bool autoVerifyEnabled,
}) {
  final needsRestore = authBridge && loginSaved && !bridgeRegistered;
  // 驗證仲新鮮但橋接未登記（典型重啟後）：只靜默恢復登記，
  // 唔好因為 verifiedAt 未過期就跳過——橋接登記唔跨重啟，
  // verifiedAt 跨，兩者唔可以互相代替。
  if (needsRestore && verifiedFresh) return BridgeEnsureAction.restore;
  final eligible = browserFetch || hasVerifyUrl || needsRestore;
  if (!eligible || verifiedFresh) return BridgeEnsureAction.none;
  if (autoVerifyEnabled) return BridgeEnsureAction.verify;
  // 背景自動驗證關咗：唔彈驗證頁，但已保存登入嘅橋接恢復照做。
  return needsRestore ? BridgeEnsureAction.restore : BridgeEnsureAction.none;
}

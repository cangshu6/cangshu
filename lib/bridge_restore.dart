/// 開模組／讀內容之前，橋接要做啲乜嘅純邏輯決策。
///
/// 背景：WebView 橋接登記（回環端口、域名、Cookie、UA）只存在
/// 程序記憶體（Dart HttpServer＋Go 核心全域 map），關 App 重開就
/// 冇咗；但登入 Cookie 本身持久化咗（WebView Cookie store＋模組
/// setCookies 狀態），所以重開後只要靜默重新登記一次就恢復，
/// 唔使用戶再入瀏覽器登入撳「保存」。
///
/// - [BridgeEnsureAction.restore]：兩種模組今個程序未登記過橋接
///   ——靜默無頭載入一次重新登記，唔彈任何 UI，唔受「背景自動
///   驗證」開關影響（用戶主動開模組嗰陣嘅按需恢復，唔係背景
///   驗證）：(1) 已保存登入＋申報 auth.bridge 嘅登入型；
///   (2) 申報 browserFetch 而 verifiedAt 仲新鮮嘅攞頁型——呢類
///   模組每頁都靠橋接真瀏覽器攞，未登記就跌返 Go 直連，站方
///   回 403 驗證頁（2026-12-16 櫻之空 skr 重開 App 中招：
///   verifiedAt 跨重啟仲新鮮，舊邏輯當乜都唔使做，橋接永遠
///   冇重新登記）。browserFetch 未驗過／驗證過期就行 verify
///   原路，唔喺呢度改。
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
  // 持久記低呢個 source 需要橋接（冇申報 browserFetch，但之前
  // 撞挑戰驗證過並登記過橋接）：restore 當 browserFetch 處理，
  // 重啟後靜默重新登記，唔好跌返直連撞牆再 loop 出驗證入口。
  bool persistedBridgeNeeded = false,
}) {
  final effectiveBrowserFetch = browserFetch || persistedBridgeNeeded;
  final needsRestore = authBridge && loginSaved && !bridgeRegistered;
  // 驗證仲新鮮但橋接未登記（典型重啟後）：只靜默恢復登記，
  // 唔好因為 verifiedAt 未過期就跳過——橋接登記唔跨重啟，
  // verifiedAt 跨，兩者唔可以互相代替。browserFetch 型同理：
  // 佢冇登入保存呢回事，verifiedAt 新鮮＋未登記就要恢復。
  if (effectiveBrowserFetch && verifiedFresh && !bridgeRegistered) {
    return BridgeEnsureAction.restore;
  }
  if (needsRestore && verifiedFresh) return BridgeEnsureAction.restore;
  final eligible = effectiveBrowserFetch || hasVerifyUrl || needsRestore;
  if (!eligible || verifiedFresh) return BridgeEnsureAction.none;
  if (autoVerifyEnabled) return BridgeEnsureAction.verify;
  // 背景自動驗證關咗：唔彈驗證頁，但已保存登入嘅橋接恢復照做。
  return needsRestore ? BridgeEnsureAction.restore : BridgeEnsureAction.none;
}

/// 在途驗證 job 係咪覆蓋到另一個驗證請求嘅參數。
///
/// 同一源同時多個 ensureVerified 只跑一次驗證，但參數唔同唔可以
/// 互相頂替：
/// - restoreOnly 嘅 job 探到互動挑戰會安靜收起、唔彈驗證頁，
///   覆蓋唔到需要 verify（彈頁）嘅請求；反過來 verify job
///   覆蓋到 restore 請求。
/// - registerBridgeOnNoChallenge=false 嘅 job 無挑戰嗰陣唔登記
///   橋接，覆蓋唔到需要登記嘅請求；true 覆蓋到 false。
/// 唔覆蓋嗰陣呼叫方要等在途 job 完，再重新評估自己仲需唔需要
/// 跑（狀態可能已經俾在途 job 滿足咗）。
bool verifyJobCovers({
  required bool ongoingRestoreOnly,
  required bool ongoingRegisterBridgeOnNoChallenge,
  required bool restoreOnly,
  required bool registerBridgeOnNoChallenge,
}) {
  if (!restoreOnly && ongoingRestoreOnly) return false;
  if (registerBridgeOnNoChallenge &&
      !ongoingRegisterBridgeOnNoChallenge) {
    return false;
  }
  return true;
}

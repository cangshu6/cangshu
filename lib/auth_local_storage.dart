import 'dart:convert';

/// 瀏覽器登入擷取 localStorage token 的純邏輯（manifest
/// auth.localStorage 申報驅動）：站方用 Bearer JWT 認證而
/// token 存 localStorage（非 Cookie）時，模組申報要擷取的
/// key，App 保存登入時在 WebView 讀取，跟 Cookie 一齊經
/// account('setCookies', {cookie, ua, localStorage}) 交回
/// 模組；模組自己存入狀態（只存本機，不入同步／備份，
/// 跟 Cookie 同一待遇），之後請求帶 Authorization header。
/// 清除登入狀態時 App 經 clearCookies 通知模組清走，並在
/// WebView 刪走申報 key。

/// 讀取申報 key 的 JS：回 JSON 字串，只含存在且非空的值；
/// localStorage 不可用（私隱模式等）時回空物件，不拋錯。
String localStorageCaptureScript(List<String> keys) {
  final encoded = jsonEncode(keys);
  return '(()=>{const out={};'
      'for(const k of $encoded){'
      'try{const v=localStorage.getItem(k);'
      'if(v!==null&&v!=="")out[k]=v;}catch(e){}}'
      'return JSON.stringify(out);})()';
}

/// 刪走申報 key 的 JS（清除登入狀態時用），失敗安靜跳過。
String localStorageClearScript(List<String> keys) {
  final encoded = jsonEncode(keys);
  return '(()=>{for(const k of $encoded){'
      'try{localStorage.removeItem(k);}catch(e){}}})()';
}

/// 解碼 WebView evaluateJavascript 的回傳：平台可能回 JSON
/// 字串、帶引號的 JSON 字串或已解碼的 Map。只保留申報了
/// 的 key 與非空字串值，其餘一律丟棄；解不到回空 map，
/// 不阻保存流程。
Map<String, String> decodeLocalStorageCapture(
  Object? raw,
  List<String> declaredKeys,
) {
  Object? value = raw;
  // 部分平台把字串結果再包一層引號／跳脫，先剝到 JSON 物件。
  for (var depth = 0; depth < 3 && value is String; depth++) {
    final text = value.trim();
    if (text.isEmpty) return const {};
    try {
      value = jsonDecode(text);
    } catch (_) {
      return const {};
    }
  }
  if (value is! Map) return const {};
  final declared = declaredKeys.toSet();
  final out = <String, String>{};
  value.forEach((key, entry) {
    final name = '$key';
    if (!declared.contains(name)) return;
    if (entry is String && entry.isNotEmpty) out[name] = entry;
  });
  return out;
}

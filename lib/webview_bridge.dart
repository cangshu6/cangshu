import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'auth_local_storage.dart';
import 'core_bridge.dart';
import 'models.dart';
import 'zh_script.dart';

/// 应用内 WebView 验证桥接。
///
/// Cloudflare 这类人机验证只有真实浏览器内核能通过，普通 HTTP 请求永远拿回
/// 「Just a moment」。这里的做法是：
///   1. 起一个只监听 127.0.0.1 的 HTTP 服务，暴露 `/fetch`；
///   2. 把端口登记给 Go 核心，核心遇到需要验证的域名时改走这个回环地址；
///   3. 用户在应用内浏览器完成验证后，把 Cookie / UA 一并交给核心，后续请求
///      带着同一套指纹直连，不再被拦。
///
/// 端口只绑回环地址，且只在应用进程内有效。
///
/// 与上游实现的区别：上游用原生 MethodChannel（Android/iOS/macOS）开验证页与
/// 无头抓取；这里改用 flutter_inappwebview 实现同一套协议，Windows 也能用，
/// 不需要额外的原生代码。
abstract final class WebViewBridge {
  static HttpServer? _server;

  /// 今個程序已經登記過橋接嘅站源。橋接登記只喺記憶體，重啟
  /// 後呢個集合同 Go 核心嗰邊一齊清空；ensureVerified 靠佢判斷
  /// 要唔要靜默重新登記（見 bridge_restore.dart）。
  static final _registeredSources = <String>{};

  static bool isRegistered(String source) =>
      _registeredSources.contains(source);
  static Future<void> _fetchLock = Future<void>.value();

  /// 应用根导航器，由 app.dart 注入；验证页靠它推到最上层。
  static GlobalKey<NavigatorState>? navigatorKey;

  static const _fallbackUA =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static const _androidUA =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  /// 各 WebView 建立點實際使用的 UA。
  ///
  /// WKWebView 平台（iOS/macOS）不可以用上面偽裝的 Windows Chrome UA：
  /// UA 字串與 JS/TLS 指紋不一致會被 Cloudflare 拒絕挑戰（Turnstile 官方
  /// 要求 iOS 維持預設 UA）。這些平台回 null＝不設定 userAgent，用平台
  /// 預設 UA。Android 用真實 Android Chrome UA（與引擎指紋一致，同
  /// iOS 一樣避免偽裝 Windows UA 被拒）；Windows 維持 Windows Chrome UA。
  static String? get webViewUserAgent {
    if (Platform.isIOS || Platform.isMacOS) return null;
    if (Platform.isAndroid) return _androidUA;
    return _fallbackUA;
  }

  /// 应用内浏览器验证支持的平台（flutter_inappwebview 覆盖的平台）。
  static bool get supported =>
      !kIsWeb &&
      (Platform.isAndroid ||
          Platform.isIOS ||
          Platform.isMacOS ||
          Platform.isWindows);

  /// 判断一条报错是不是「被 WAF 人机验证拦了」（Cloudflare /
  /// SafeLine 等產品層面，唔分模組）。
  ///
  /// WAF_CHALLENGE / CF_CHALLENGE 是 ASCII 标记：报错经过 URL 编码
  /// 后中文会变成 %E8..，只有纯 ASCII 能稳定穿过那一层，Go 核心
  /// 挑战错误一律带 WAF_CHALLENGE。SafeLine 另有产品名标记与
  /// 非标准状态码 468（裸码即挑战，错误文案可能只有「HTTP 468」）。
  static bool isChallengeError(String message) {
    final lower = message.toLowerCase();
    return lower.contains('waf_challenge') ||
        lower.contains('cf_challenge') ||
        lower.contains('safeline') ||
        lower.contains('chaitin') ||
        lower.contains('cloudflare') ||
        lower.contains('just a moment') ||
        message.contains('完成人机验证') ||
        message.contains('手动完成验证') ||
        message.contains('人机验证') ||
        RegExp(r'(^|\D)468(\D|$)').hasMatch(message);
  }

  /// Go 核心通知橋接登記已因挑戰註銷（回環 /deregister）：清走
  /// 該 source 嘅已登記記錄，之後 ensureVerified 先會重新恢復／
  /// 驗證，唔會一直以為仲登記緊而跌直連撞牆。
  static void markDeregistered(String source) {
    _registeredSources.remove(source);
  }

  static Future<int> _ensureServer() async {
    final existing = _server;
    if (existing != null) return existing.port;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen((request) async {
      try {
        if (request.uri.path == '/deregister' && request.method == 'POST') {
          final bytes = await request.fold<List<int>>(
            <int>[],
            (acc, chunk) => acc..addAll(chunk),
          );
          try {
            final payload = jsonDecode(utf8.decode(bytes));
            if (payload is Map) {
              final sources = payload['sources'];
              if (sources is List) {
                for (final source in sources) {
                  markDeregistered('$source');
                }
              }
              final single = payload['source'];
              if (single is String && single.isNotEmpty) {
                markDeregistered(single);
              }
            }
          } catch (_) {}
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode({'ok': true}));
          return;
        }
        if (request.uri.path != '/fetch') {
          request.response.statusCode = HttpStatus.notFound;
          return;
        }
        if (request.method == 'POST') {
          final bytes = await request.fold<List<int>>(
            <int>[],
            (acc, chunk) => acc..addAll(chunk),
          );
          final payload = jsonDecode(utf8.decode(bytes));
          if (payload is! Map) {
            request.response.statusCode = HttpStatus.badRequest;
            return;
          }
          final target = payload['url'] as String? ?? '';
          if (target.isEmpty) {
            request.response.statusCode = HttpStatus.badRequest;
            return;
          }
          final headers = <String, String>{};
          final rawHeaders = payload['headers'];
          if (rawHeaders is Map) {
            rawHeaders.forEach((key, value) {
              headers['$key'] = '$value';
            });
          }
          final res = await _fetchRequest(
            target,
            method: payload['method'] as String? ?? 'POST',
            headers: headers,
            bodyBase64: payload['body'] as String? ?? '',
            followRedirects: payload['followRedirects'] == true,
          );
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'ok': res['ok'] == true,
              'status': res['status'] as int? ?? 0,
              'headers': res['headers'] as Map? ?? const {},
              'body': res['body'] as String? ?? '',
              'url': res['url'] as String? ?? target,
              if (res['error'] != null) 'error': res['error'],
            }),
          );
          return;
        }
        final target = request.uri.queryParameters['url'] ?? '';
        if (target.isEmpty) {
          request.response.statusCode = HttpStatus.badRequest;
          return;
        }
        final res = await _fetchHtml(target);
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'ok': res['ok'] == true,
            'status': res['status'] as int? ?? 0,
            'html': res['html'] as String? ?? '',
            'url': res['url'] as String? ?? target,
            if (res['error'] != null) 'error': res['error'],
          }),
        );
      } catch (error) {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'ok': false, 'error': '$error'}));
      } finally {
        await request.response.close();
      }
    });
    return server.port;
  }

  /// 无头 WebView 抓页面：等加载完成再多等一小段时间让挑战脚本跑完，
  /// 然后取渲染后的 HTML 与最终地址。并发请求串行化，避免多个无头实例打架。
  static Future<Map<String, dynamic>> _fetchHtml(String target) {
    final completer = Completer<Map<String, dynamic>>();
    _fetchLock = _fetchLock.then((_) async {
      try {
        completer.complete(await _fetchHtmlOnce(target));
      } catch (error) {
        completer.complete({'ok': false, 'error': '$error'});
      }
    });
    return completer.future;
  }

  static Future<Map<String, dynamic>> _fetchHtmlOnce(String target) async {
    final loaded = Completer<void>();
    var httpStatus = 0;
    HeadlessInAppWebView? headless;
    try {
      headless = HeadlessInAppWebView(
        initialUrlRequest: URLRequest(url: WebUri(target)),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          thirdPartyCookiesEnabled: true,
          userAgent: webViewUserAgent,
          mediaPlaybackRequiresUserGesture: true,
        ),
        initialUserScripts: UnmodifiableListView(
          VerifyPageGuard.hiddenMuteScripts,
        ),
        onLoadStop: (controller, url) {
          if (!loaded.isCompleted) loaded.complete();
        },
        onReceivedError: (controller, request, error) {
          if (request.isForMainFrame == true && !loaded.isCompleted) {
            loaded.complete();
          }
        },
        // 主框架 HTTP 狀態碼（403/468 挑戰頁）：唔記低嘅話狀態碼
        // 喺橋接層丟失，Go 核心被逼當 200 正常頁交模組解析。
        onReceivedHttpError: (controller, request, errorResponse) {
          if (request.isForMainFrame == true) {
            httpStatus = errorResponse.statusCode ?? httpStatus;
          }
        },
      );
      await headless.run();
      await loaded.future.timeout(const Duration(seconds: 20));
      // 挑战脚本通常在 load 之后还要跑一会儿，给它一点时间落地。
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final controller = headless.webViewController;
      if (controller == null) {
        return {'ok': false, 'error': zh('浏览器内核没有就绪')};
      }
      final html = await controller.evaluateJavascript(
        source: 'document.documentElement.outerHTML',
      );
      final url = await controller.getUrl();
      return {
        'ok': true,
        'status': httpStatus,
        'html': html?.toString() ?? '',
        'url': url?.toString() ?? target,
      };
    } finally {
      await headless?.dispose();
    }
  }

  static Future<Map<String, dynamic>> _fetchRequest(
    String target, {
    required String method,
    required Map<String, String> headers,
    required String bodyBase64,
    required bool followRedirects,
  }) {
    final completer = Completer<Map<String, dynamic>>();
    _fetchLock = _fetchLock.then((_) async {
      try {
        completer.complete(
          await _fetchRequestOnce(
            target,
            method: method,
            headers: headers,
            bodyBase64: bodyBase64,
            followRedirects: followRedirects,
          ),
        );
      } catch (error) {
        completer.complete({'ok': false, 'error': '$error'});
      }
    });
    return completer.future;
  }

  static Future<Map<String, dynamic>> _fetchRequestOnce(
    String target, {
    required String method,
    required Map<String, String> headers,
    required String bodyBase64,
    required bool followRedirects,
  }) async {
    final uri = Uri.tryParse(target);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return {'ok': false, 'error': zh('请求地址无效')};
    }
    const forbidden = {
      'cookie',
      'host',
      'content-length',
      'user-agent',
      'origin',
      'connection',
      'referer',
    };
    final filtered = <String, String>{};
    var referrer = '';
    headers.forEach((name, value) {
      final lower = name.toLowerCase();
      if (lower == 'referer') {
        referrer = value;
      } else if (!forbidden.contains(lower)) {
        filtered[name] = value;
      }
    });
    if (referrer.isNotEmpty && Uri.tryParse(referrer)?.origin != uri.origin) {
      referrer = '';
    }
    final loaded = Completer<void>();
    HeadlessInAppWebView? headless;
    try {
      headless = HeadlessInAppWebView(
        initialUrlRequest: URLRequest(url: WebUri('${uri.origin}/')),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          thirdPartyCookiesEnabled: true,
          userAgent: webViewUserAgent,
          mediaPlaybackRequiresUserGesture: true,
        ),
        initialUserScripts: UnmodifiableListView(
          VerifyPageGuard.hiddenMuteScripts,
        ),
        onLoadStop: (controller, url) {
          if (!loaded.isCompleted) loaded.complete();
        },
        onReceivedError: (controller, request, error) {
          if (request.isForMainFrame == true && !loaded.isCompleted) {
            loaded.complete();
          }
        },
      );
      await headless.run();
      await loaded.future.timeout(const Duration(seconds: 20));
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final controller = headless.webViewController;
      if (controller == null) {
        return {'ok': false, 'error': zh('浏览器内核没有就绪')};
      }
      final result = await controller.callAsyncJavaScript(
        functionBody: r'''
const raw = atob(bodyBase64 || '');
const bytes = new Uint8Array(raw.length);
for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
const abort = new AbortController();
const timer = setTimeout(() => abort.abort(), 20000);
try {
  const res = await fetch(url, {
    method: method,
    headers: headers,
    body: bytes.length ? bytes : undefined,
    credentials: 'include',
    redirect: followRedirects ? 'follow' : 'manual',
    referrer: referrer ? referrer : undefined,
    signal: abort.signal
  });
  clearTimeout(timer);
  const buf = await res.arrayBuffer();
  const arr = new Uint8Array(buf);
  let binary = '';
  const chunk = 0x8000;
  for (let i = 0; i < arr.length; i += chunk) {
    binary += String.fromCharCode.apply(null, arr.subarray(i, i + chunk));
  }
  const hdrs = {};
  res.headers.forEach((v, k) => { hdrs[k] = v; });
  return {status: res.status, type: res.type, url: res.url, headers: hdrs, body: btoa(binary)};
} catch (e) {
  clearTimeout(timer);
  throw e;
}
''',
        arguments: {
          'url': target,
          'method': method,
          'headers': filtered,
          'bodyBase64': bodyBase64,
          'followRedirects': followRedirects,
          'referrer': referrer,
        },
      );
      if (result == null || result.error != null) {
        return {'ok': false, 'error': result?.error ?? zh('浏览器请求失败')};
      }
      final value = result.value;
      if (value is! Map) {
        return {'ok': false, 'error': zh('浏览器请求失败')};
      }
      var status = (value['status'] as num?)?.toInt() ?? 0;
      if (value['type'] == 'opaqueredirect') status = 302;
      if (status == 0) {
        return {'ok': false, 'error': zh('浏览器请求失败')};
      }
      final respHeaders = <String, String>{};
      final rawRespHeaders = value['headers'];
      if (rawRespHeaders is Map) {
        rawRespHeaders.forEach((key, val) {
          respHeaders['$key'] = '$val';
        });
      }
      return {
        'ok': true,
        'status': status,
        'headers': respHeaders,
        'body': value['body'] as String? ?? '',
        'url': value['url'] as String? ?? target,
      };
    } finally {
      await headless?.dispose();
    }
  }

  /// 打开应用内验证页，通过后把 Cookie / UA 与回环端口交给核心。
  ///
  /// 返回 false 表示当前平台不支持、没有可用验证地址，或用户取消了验证。
  /// 页面载入后发现根本没有挑战（无 clearance 也无挑战迹象）同样
  /// 返回 true：该站无需验证，调用方应记下已验证，不用再排队。
  static Future<bool> verifySource(
    AppRepository repo,
    String source, {
    bool manual = true,
  }) async {
    final outcome = await verifySourceDetailed(repo, source, manual: manual);
    return outcome == VerifyOutcome.success ||
        outcome == VerifyOutcome.noChallenge;
  }

  /// [verifySource] 的詳細版：分清成功／無需驗證／跳過／逾時／
  /// 取消／不可用，供「一鍵驗證」逐個排隊時決定繼續定停。
  ///
  /// [timeout] 非 null 時驗證頁逾時自動收起回 [VerifyOutcome.timedOut]；
  /// [progressLabel] 非 null 時驗證頁標題顯示進度（如「正在驗證 3/38 ·
  /// 模組名」）並多一個「跳過」掣回 [VerifyOutcome.skipped]。用戶撳
  /// 取消／系統返回回 [VerifyOutcome.cancelled]（排隊方應停隊）。
  /// 無挑戰回 [VerifyOutcome.noChallenge]：唔會登記橋接（冇
  /// clearance Cookie 可登記），排隊方應記低已驗證、唔計失敗。
  ///
  /// [manual] true＝用戶手動撳入嘅驗證頁（模組卡「瀏覽器驗證」、
  /// 自愈「完成人機驗證」等）：唔自動 noChallenge 收起——有啲
  /// 模組（紅果）verifyUrl 係普通搜尋頁冇挑戰標記，用戶要喺
  /// 頁面操作完自己撳「完成验证」先登記橋接，自動收起會令
  /// 簽名未建立就閂頁。排隊／背景自動驗證傳 false，保留自動
  /// 探測收起。
  static Future<VerifyOutcome> verifySourceDetailed(
    AppRepository repo,
    String source, {
    Duration? timeout,
    String? progressLabel,
    bool manual = false,
  }) async {
    if (!supported) return VerifyOutcome.unavailable;
    final url = await repo.sourceChallengeUrl(source);
    if (url.isEmpty) return VerifyOutcome.unavailable;
    final navigator = navigatorKey?.currentState;
    if (navigator == null) return VerifyOutcome.unavailable;
    final result = await navigator.push<ChallengeResult>(
      MaterialPageRoute<ChallengeResult>(
        builder: (_) => ChallengePage(
          url: url,
          source: source,
          timeout: timeout,
          progressLabel: progressLabel,
          manual: manual,
        ),
      ),
    );
    if (result == null) return VerifyOutcome.cancelled;
    if (result.outcome != VerifyOutcome.success) return result.outcome;
    final port = await _ensureServer();
    await repo.registerWebViewBridge(
      port: port,
      url: url,
      source: source,
      cookies: result.cookies,
      userAgent: result.userAgent,
    );
    _registeredSources.add(source);
    return VerifyOutcome.success;
  }

  /// 把已经在别的验证页拿到的 Cookie / UA 登记给核心桥接（例如模块卡上的
  /// 浏览器验证页手动保存时），之后该域名的主机请求会改走桥接抓页。
  static Future<void> registerVerified(
    AppRepository repo, {
    required String url,
    required String source,
    required String cookies,
    required String userAgent,
  }) async {
    final port = await _ensureServer();
    await repo.registerWebViewBridge(
      port: port,
      url: url,
      source: source,
      cookies: cookies,
      userAgent: userAgent,
    );
    _registeredSources.add(source);
  }

  /// 無頭背景驗證（BackgroundVerifier 用）：唔開全屏驗證頁，用一個
  /// 無頭 WebView 載入驗證地址，每 2 秒 poll 一次 Cookie。
  ///
  /// - 攞到 clearance → 登記橋接，回 [HeadlessVerifyOutcome.success]；
  /// - 連續 3 次 poll 無 clearance 且探測唔到挑戰跡象 → 當無需驗證，
  ///   回 [HeadlessVerifyOutcome.noChallenge]（唔登記橋接）；
  /// - 探到挑戰跡象但 [budget] 內都無 clearance → 停低，回
  ///   [HeadlessVerifyOutcome.needsInteraction]，等用戶人手撳；
  /// - 載入失敗／探唔出 → [HeadlessVerifyOutcome.timedOut]，唔標記。
  ///
  /// 絕對唔會用 JS 撳驗證框／填嘢／自動過人機挑戰：探測只讀頁面
  /// 狀態。經 [_fetchLock] 串行化，同無頭攞頁（_fetchHtml／
  /// _fetchRequest）唔會同時開多個無頭實例打架。
  /// [registerBridgeOnNoChallenge]：申報 auth.bridge 又保存過
  /// 登入嘅模組用——頁面正常載入、無挑戰嗰陣，一樣用現有
  /// Cookie（登入 session）登記橋接。呢類模組靠橋接真瀏覽器
  /// 渲染攞正文，冇 cf_clearance 唔代表唔使登記；唔登記嘅話
  /// 重啟後永遠恢復唔到（之前就係咁：noChallenge 唔登記，
  /// 之後 verifiedAt 新鮮又跳過）。一般 CF 驗證型模組唔開
  /// 呢個旗：無挑戰即直連可用，登記反而令攞頁改走串行橋接。
  static Future<HeadlessVerifyOutcome> verifyHeadless(
    AppRepository repo,
    String source, {
    Duration budget = const Duration(seconds: 30),
    bool registerBridgeOnNoChallenge = false,
  }) async {
    if (!supported) return HeadlessVerifyOutcome.unavailable;
    final url = await repo.sourceChallengeUrl(source);
    if (url.isEmpty) return HeadlessVerifyOutcome.unavailable;
    final completer = Completer<HeadlessVerifyOutcome>();
    _fetchLock = _fetchLock.then((_) async {
      try {
        completer.complete(
          await _verifyHeadlessOnce(
            repo,
            source,
            url,
            budget,
            registerBridgeOnNoChallenge: registerBridgeOnNoChallenge,
          ),
        );
      } catch (_) {
        completer.complete(HeadlessVerifyOutcome.timedOut);
      }
    });
    return completer.future;
  }

  static Future<HeadlessVerifyOutcome> _verifyHeadlessOnce(
    AppRepository repo,
    String source,
    String url,
    Duration budget, {
    bool registerBridgeOnNoChallenge = false,
  }) async {
    final started = DateTime.now();
    HeadlessInAppWebView? headless;
    try {
      final loaded = Completer<void>();
      headless = HeadlessInAppWebView(
        initialUrlRequest: URLRequest(url: WebUri(url)),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          domStorageEnabled: true,
          thirdPartyCookiesEnabled: true,
          userAgent: webViewUserAgent,
          mediaPlaybackRequiresUserGesture: true,
        ),
        initialUserScripts: UnmodifiableListView([
          ...VerifyPageGuard.hiddenMuteScripts,
          ...VerifyPageGuard.dialogBlockerScripts,
        ]),
        onLoadStop: (controller, url) {
          if (!loaded.isCompleted) loaded.complete();
        },
        onReceivedError: (controller, request, error) {
          if (request.isForMainFrame == true && !loaded.isCompleted) {
            loaded.complete();
          }
        },
        onJsAlert: VerifyPageGuard.dismissAlert,
        onJsConfirm: VerifyPageGuard.dismissConfirm,
        onJsPrompt: VerifyPageGuard.dismissPrompt,
      );
      await headless.run();
      await loaded.future.timeout(const Duration(seconds: 20));
      final controller = headless.webViewController;
      if (controller == null) return HeadlessVerifyOutcome.timedOut;
      var calmPolls = 0;
      var challengeSeen = false;
      var lastCookieHeader = '';
      while (DateTime.now().difference(started) < budget) {
        await Future<void>.delayed(const Duration(seconds: 2));
        lastCookieHeader = await VerifyPageGuard.captureCookieHeader(
          controller,
          url,
        );
        if (VerifyPageGuard.hasClearance(lastCookieHeader)) {
          final ua = await _headlessUserAgent(controller);
          final port = await _ensureServer();
          await repo.registerWebViewBridge(
            port: port,
            url: url,
            source: source,
            cookies: lastCookieHeader,
            userAgent: ua,
          );
          _registeredSources.add(source);
          return HeadlessVerifyOutcome.success;
        }
        final verdict = await VerifyPageGuard.probeChallenge(controller);
        if (verdict == 'challenge') challengeSeen = true;
        if (verdict == 'ok') {
          calmPolls++;
          if (calmPolls >= 3) {
            if (registerBridgeOnNoChallenge) {
              // 無挑戰但模組申報要橋接（登入型）：用現有登入
              // Cookie 登記，之後攞頁改走真瀏覽器渲染。
              final ua = await _headlessUserAgent(controller);
              final port = await _ensureServer();
              await repo.registerWebViewBridge(
                port: port,
                url: url,
                source: source,
                cookies: lastCookieHeader,
                userAgent: ua,
              );
              _registeredSources.add(source);
              return HeadlessVerifyOutcome.success;
            }
            return HeadlessVerifyOutcome.noChallenge;
          }
        } else {
          calmPolls = 0;
        }
      }
      return challengeSeen
          ? HeadlessVerifyOutcome.needsInteraction
          : HeadlessVerifyOutcome.timedOut;
    } on TimeoutException {
      return HeadlessVerifyOutcome.timedOut;
    } catch (_) {
      return HeadlessVerifyOutcome.timedOut;
    } finally {
      await headless?.dispose();
    }
  }

  /// 無頭驗證讀 UA：同 _ChallengePage._readUserAgent 一樣，優先 JS
  /// 讀 navigator.userAgent，讀唔到先用 WebView 設定／平台預設；
  /// WKWebView 平台唔用偽裝 UA（回空字串，核心唔採用）。
  static Future<String> _headlessUserAgent(
    InAppWebViewController controller,
  ) async {
    try {
      final jsUa = await controller.evaluateJavascript(
        source: 'navigator.userAgent',
      );
      var text = jsUa == null ? '' : jsUa.toString().trim();
      if (text.startsWith('"') && text.endsWith('"') && text.length > 2) {
        text = text.substring(1, text.length - 1);
      }
      if (text.isNotEmpty) return text;
    } catch (_) {}
    try {
      final settings = await controller.getSettings();
      if (settings?.userAgent != null && settings!.userAgent!.isNotEmpty) {
        return settings.userAgent!;
      }
    } catch (_) {}
    return webViewUserAgent ?? '';
  }
}

/// 驗證頁防劫持守衛（_ChallengePage 與 BrowserAuthView 共用）。
///
/// 有些站（ncat/kkys 的 cdndefend 站）頁面帶反偵測腳本：偵測到
/// WebView 就彈 alert("devtool opened!")，原生彈窗擋住「完成驗證」
/// 掣，用戶一撳走個彈窗就跳轉去 baidu.com，驗證永遠完唔到。對策：
/// 1. JS 對話框（alert/confirm/prompt）由客戶端即時自動關閉，
///    唔出原生彈窗，唔擋 UI；
/// 2. 主框架導航只准去模組申報的域名（hosts/baseUrl/verifyUrl）
///    與人機驗證基建域名，跳去外站一律取消，頁面留喺原地；
/// 3. 自動完成唔再只認 cf_clearance：cdndefend 的
///    cdndefend_js_cookie 同樣視為已通過驗證，輪詢到就自動保存。
abstract final class VerifyPageGuard {
  /// 已知人機驗證產品的「已通過」Cookie 名（WAF 產品層面，非模組層面）：
  /// Cloudflare cf_clearance、cdndefend cdndefend_js_cookie、
  /// SafeLine sl-challenge-jwt。
  static const clearanceCookies = [
    'cf_clearance',
    'cdndefend_js_cookie',
    'sl-challenge-jwt',
  ];

  /// 人機驗證基建域名：挑戰流程可能主框架跳去呢啲域名，放行。
  static const challengeInfraHosts = [
    'challenges.cloudflare.com',
    'hcaptcha.com',
    '*.hcaptcha.com',
    'recaptcha.net',
    'www.recaptcha.net',
    // SafeLine 挑戰流程可能主框架跳去呢個精確 host，唔放行嘅話
    // 導航守衛會取消，驗證永遠行唔完。只加精確 host，唔加
    // *.chaitin.cn 通配。
    'challenge.rivers.chaitin.cn',
  ];

  /// 挑戰跡象探測腳本（_ChallengePage 與無頭背景驗證共用同一份）：
  /// 回 'challenge'（主機係驗證基建／頁面有驗證 iframe／內文有挑戰
  /// 字眼）、'ok'（探唔到任何跡象）或 'unknown'（探測唔到，分唔出）。
  /// 只讀頁面狀態，絕對唔撳任何驗證框、唔填任何嘢。
  /// SafeLine 挑戰標記（script/iframe src、innerHTML）：真站挑戰頁
  /// 載入 waf-ce.chaitin.cn 腳本，正文未必有挑戰字眼，淨睇標題／
  /// 內文會漏判做無挑戰。Dart 純函數 [htmlHasChallengeMarker] 共用
  /// 同一份 pattern，方便 test。
  static const challengeMarkerPattern = 'sl-challenge|chaitin';

  static bool htmlHasChallengeMarker(String html) =>
      RegExp(challengeMarkerPattern, caseSensitive: false).hasMatch(html);

  static const challengeProbeScript =
      '(function(){try{'
      'var h=(location.hostname||"");'
      'if(/challenges\\.cloudflare\\.com|hcaptcha\\.com|recaptcha\\.net|chaitin\\.cn/.test(h))return "challenge";'
      'var t=(document.title||"")+" "+(document.body?document.body.textContent.slice(0,2000):"");'
      'var f=!!document.querySelector(\'iframe[src*="challenges.cloudflare.com"],iframe[src*="hcaptcha"],iframe[src*="recaptcha"],iframe[src*="turnstile"],iframe[src*="chaitin"],iframe[src*="sl-challenge"],script[src*="chaitin"],script[src*="sl-challenge"]\');'
      'var m=/cloudflare|checking your browser|verify you are human|attention required|just a moment|human verification|please verify|are you a robot/i.test(t);'
      'var s=false;'
      'try{s=/$challengeMarkerPattern/i.test(document.documentElement.innerHTML.slice(0,200000));}catch(e){}'
      'return (f||m||s)?"challenge":"ok";'
      '}catch(e){return "unknown";}})()';

  /// 喺指定 WebView 控制器上跑一次挑戰探測，回 'challenge'／'ok'／
  /// 'unknown'。探測失敗一律回 'unknown'，唔肯定就唔當無挑戰。
  static Future<String> probeChallenge(
    InAppWebViewController controller,
  ) async {
    try {
      final result = await controller.evaluateJavascript(
        source: challengeProbeScript,
      );
      if (result == null) return 'unknown';
      var verdict = result.toString().trim();
      if (verdict.startsWith('"') &&
          verdict.endsWith('"') &&
          verdict.length > 1) {
        verdict = verdict.substring(1, verdict.length - 1);
      }
      return verdict == 'challenge' || verdict == 'ok' ? verdict : 'unknown';
    } catch (_) {
      return 'unknown';
    }
  }

  /// Cookie 串入面有冇任一已知驗證通過 Cookie：逐對精確匹配
  /// 名稱且值非空，唔好子字串誤中（例如 xcf_clearance=、或值
  /// 喺其他 cookie 入面含 cf_clearance= 字樣、或空值）。
  static bool hasClearance(String cookieHeader) {
    for (final name in clearanceCookies) {
      if (hasNamedCookie(cookieHeader, name)) return true;
    }
    return false;
  }

  /// Cookie 串入面有冇指定名稱且值非空嘅一對（精確匹配）。
  static bool hasNamedCookie(String cookieHeader, String name) {
    for (final pair in cookieHeader.split(';')) {
      final at = pair.indexOf('=');
      if (at <= 0) continue;
      if (pair.substring(0, at).trim() != name) continue;
      var value = pair.substring(at + 1).trim();
      if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
        value = value.substring(1, value.length - 1).trim();
      }
      if (value.isNotEmpty) return true;
    }
    return false;
  }

  /// 三條驗證擷取路（無頭背景驗證／全屏驗證頁／BrowserAuth）
  /// 共用嘅合併擷取：poll 當前頁 URL，登入頁、當前頁、站點根
  /// 三處 cookie 合併（當前頁優先，見 cookieCaptureUrls /
  /// mergeCookieHeaders），document.cookie 放最低優先做後備
  /// （攞唔到 HttpOnly），jar 逐 URL 覆蓋。getCookies 帶
  /// webViewController——Windows WebView2 partition cookie、
  /// iOS/macOS session-only cookie 只喺嗰個 WebView jar 度攞到。
  /// 淨問驗證頁 URL 會漏咗跳轉後綁喺當前頁／根路徑嘅
  /// clearance（SafeLine JWT 等）。
  static Future<String> captureCookieHeader(
    InAppWebViewController controller,
    String authUrl,
  ) async {
    String? currentUrl;
    try {
      final current = await controller.getUrl();
      if (current != null && current.toString().isNotEmpty) {
        currentUrl = current.toString();
      }
    } catch (_) {}
    final headers = <String>[];
    try {
      final raw = await controller.evaluateJavascript(
        source: 'document.cookie',
      );
      var text = raw == null ? '' : raw.toString().trim();
      if (text.startsWith('"') && text.endsWith('"') && text.length > 2) {
        text = text.substring(1, text.length - 1);
      }
      if (text.isNotEmpty) headers.add(text);
    } catch (_) {}
    for (final url in cookieCaptureUrls(authUrl, currentUrl)) {
      try {
        final cookies = await CookieManager.instance().getCookies(
          url: WebUri(url),
          webViewController: controller,
        );
        final pairs = <String>[];
        for (final cookie in cookies) {
          final name = cookie.name.trim();
          if (name.isEmpty) continue;
          pairs.add('$name=${cookie.value}');
        }
        if (pairs.isNotEmpty) headers.add(pairs.join('; '));
      } catch (_) {}
    }
    return mergeCookieHeaders(headers);
  }

  /// 模組申報域名清單（hosts，支援 `*.` 前綴）+ baseUrl/verifyUrl/
  /// 實際驗證地址的主機 + 驗證基建域名，全部小寫。
  static List<String> allowedHostsFor(String source, String url) {
    final patterns = <String>{...challengeInfraHosts};
    void addHost(String raw) {
      final host = _hostOf(raw);
      if (host.isNotEmpty) patterns.add(host);
    }

    addHost(url);
    final site = SourceSite.byId(source);
    addHost(site.verifyUrl);
    addHost(site.baseUrl);
    for (final entry in site.hosts) {
      final pattern = entry.trim().toLowerCase();
      if (pattern.isEmpty || pattern == '*') continue;
      patterns.add(pattern);
    }
    return patterns.toList();
  }

  static String _hostOf(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return '';
    final uri = Uri.tryParse(text);
    if (uri != null && uri.host.isNotEmpty) return uri.host.toLowerCase();
    return text.toLowerCase();
  }

  /// 主機係咪喺放行清單：精確匹配、`*.' 後綴匹配，或係清單主機的
  /// 子域名（www↔裸域跳轉常見）。
  static bool hostAllowed(String host, List<String> patterns) {
    final name = host.trim().toLowerCase();
    if (name.isEmpty) return false;
    for (final pattern in patterns) {
      if (pattern.startsWith('*.')) {
        if (name.endsWith(pattern.substring(1))) return true;
      } else if (name == pattern || name.endsWith('.$pattern')) {
        return true;
      }
    }
    return false;
  }

  /// 主框架導航政策：只攔 http/https 主框架跳去清單外主機的導航；
  /// 子框架（驗證 iframe）、非 http(s) scheme 一律放行。
  static NavigationActionPolicy navigationPolicy(
    NavigationAction action,
    List<String> patterns,
  ) {
    if (action.isForMainFrame != true) {
      return NavigationActionPolicy.ALLOW;
    }
    final uri = action.request.url;
    if (uri == null) return NavigationActionPolicy.ALLOW;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return NavigationActionPolicy.ALLOW;
    }
    if (uri.host.isEmpty) return NavigationActionPolicy.ALLOW;
    return hostAllowed(uri.host, patterns)
        ? NavigationActionPolicy.ALLOW
        : NavigationActionPolicy.CANCEL;
  }

  /// document-start 注入：頁面腳本運行之前就將 alert/confirm/prompt
  /// 覆寫成無操作。Windows 插件（flutter_inappwebview_windows）原生層
  /// 未接 WebView2 的 ScriptDialogOpening 事件，onJsAlert 等回調喺
  /// Windows 永遠唔觸發，WebView2 會照出原生彈窗——所以 Windows 要靠
  /// 呢段注入先擋得住站方反偵測腳本的彈窗。Android/iOS 有原生回調
  /// 兜底，注入只係多一重保險，行為一致（confirm 當確定、prompt
  /// 回 null）。
  static List<UserScript> get dialogBlockerScripts => [
    UserScript(
      source:
          'window.alert=function(){};'
          'window.confirm=function(){return true;};'
          'window.prompt=function(){return null;};',
      injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
    ),
  ];

  /// document-end 注入：保護「onfocus 清空」型輸入框。唔少舊站登入
  /// 表單（例如驗證碼欄）寫死 onfocus="this.value=''"，輸入框每次
  /// 重新獲得焦點就清空；嵌入式 WebView（尤其 Windows WebView2）
  /// 喺視窗啟用／重建時會令已聚焦輸入框再觸發 focus，用戶打完
  /// 驗證碼就俾清走。改法：拆走 inline handler，換成只喺值等於
  /// 預設值（placeholder-as-value 寫法）時先清嘅守衛，用戶已輸入
  /// 嘅內容唔受焦點反彈影響。泛用於所有瀏覽器登入頁，唔針對
  /// 單一站源；MutationObserver 兜住之後先插入／改 attribute 嘅
  /// 輸入框。
  static List<UserScript> get inputFocusGuardScripts => [
    UserScript(
      source:
          '(function(){'
          'try{'
          'var re=/value\\s*=\\s*(\'\'|"")/;'
          'var guard=function(el){'
          'if(!el||el.__hg||!el.getAttribute)return;'
          'var h=el.getAttribute(\'onfocus\');'
          'if(!h||!re.test(h))return;'
          'el.__hg=1;'
          'var def=el.defaultValue||\'\';'
          'el.removeAttribute(\'onfocus\');'
          'try{el.onfocus=null;}catch(e){}'
          'el.addEventListener(\'focus\',function(){'
          'if(el.value===def){el.value=\'\';try{el.style.fontStyle=\'normal\';}catch(e){}}'
          '});'
          '};'
          'var scan=function(root){'
          'try{'
          'var list=(root||document).querySelectorAll(\'input[onfocus]\');'
          'for(var i=0;i<list.length;i++)guard(list[i]);'
          '}catch(e){}'
          '};'
          'scan(document);'
          'new MutationObserver(function(muts){'
          'for(var i=0;i<muts.length;i++){'
          'var m=muts[i];'
          'if(m.type===\'attributes\'){guard(m.target);continue;}'
          'if(m.addedNodes)for(var j=0;j<m.addedNodes.length;j++){'
          'var n=m.addedNodes[j];'
          'if(n.nodeType!==1)continue;'
          'if(n.tagName===\'INPUT\')guard(n);'
          'if(n.querySelectorAll)scan(n);'
          '}'
          '}'
          '}).observe(document.documentElement,{childList:true,subtree:true,attributes:true,attributeFilter:[\'onfocus\']});'
          '}catch(e){}'
          '})();',
      injectionTime: UserScriptInjectionTime.AT_DOCUMENT_END,
    ),
  ];

  /// document-start 注入：隱藏攞頁 WebView 一律靜音。站方頁面（例如
  /// Pornhub）嘅廣告會自動播出聲，隱藏 WebView 唔應該出聲。做法：
  /// 覆寫 play() 直接拒絕、所有 media 元素強制 muted+pause，再加
  /// MutationObserver 兜住之後先插入嘅元素。配合 settings 嘅
  /// mediaPlaybackRequiresUserGesture 雙重保險，泛用於所有模組。
  static List<UserScript> get hiddenMuteScripts => [
    UserScript(
      source:
          '(function(){'
          'try{'
          'var proto=window.HTMLMediaElement&&HTMLMediaElement.prototype;'
          'if(proto&&proto.play){proto.play=function(){return Promise.reject(new Error("muted"))};}'
          'var kill=function(){document.querySelectorAll("video,audio").forEach(function(m){try{m.muted=true;m.volume=0;m.pause()}catch(e){}})};'
          'kill();'
          'new MutationObserver(kill).observe(document.documentElement,{childList:true,subtree:true});'
          'setInterval(kill,1000);'
          '}catch(e){}'
          '})();',
      injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
    ),
  ];

  /// JS alert：即時自動關閉，唔出原生彈窗擋 UI。
  static Future<JsAlertResponse> dismissAlert(
    InAppWebViewController controller,
    JsAlertRequest request,
  ) async => JsAlertResponse(handledByClient: true);

  /// JS confirm：自動當「確定」關閉（同用戶撳 Ok 一致）。
  static Future<JsConfirmResponse> dismissConfirm(
    InAppWebViewController controller,
    JsConfirmRequest request,
  ) async => JsConfirmResponse(
    handledByClient: true,
    action: JsConfirmResponseAction.CONFIRM,
  );

  /// JS prompt：自動取消（JS 攞到 null）。
  static Future<JsPromptResponse> dismissPrompt(
    InAppWebViewController controller,
    JsPromptRequest request,
  ) async => JsPromptResponse(
    handledByClient: true,
    action: JsPromptResponseAction.CANCEL,
    value: '',
  );
}

/// 無頭背景驗證一次的結果（[WebViewBridge.verifyHeadless] 用）。
///
/// 與 [VerifyOutcome] 的分界：[needsInteraction] 係唯一要彈返出嚟
/// 畀用戶人手撳嘅情況——頁面明確有挑戰跡象，但限時內攞唔到
/// clearance；[timedOut] 係分唔出勝負（載入失敗／探測唔到），
/// 唔標記、唔彈，下次閒置再試。
enum HeadlessVerifyOutcome {
  /// 攞到 clearance，Cookie / UA 已登記橋接。
  success,

  /// 頁面成功載入、沒有任何挑戰跡象：該站無需驗證。
  noChallenge,

  /// 有挑戰跡象、限時內無 clearance：要人手撳互動驗證框。
  needsInteraction,

  /// 限時內未分到勝負，唔標記、唔彈。
  timedOut,

  /// 平台不支持／冇驗證地址，根本冇跑到。
  unavailable,
}

/// 驗證頁一次開啟的結果（[WebViewBridge.verifySourceDetailed] 用）。
enum VerifyOutcome {
  /// 通過驗證，Cookie / UA 已交回橋接。
  success,

  /// 頁面成功載入、沒有任何挑戰跡象：該站無需驗證，唔使等
  /// clearance，亦唔計失敗；排隊方應記低已驗證，24 小時內
  /// 唔好再排佢。冇登記橋接（冇 clearance Cookie 可登記）。
  noChallenge,

  /// 用戶撳「跳過」（只喺排隊模式出現），冇保存。
  skipped,

  /// 逾時自動收起，冇保存。
  timedOut,

  /// 用戶撳取消／系統返回，冇保存（排隊方應停隊）。
  cancelled,

  /// 平台不支持／冇驗證地址／冇導航器，根本冇開到頁。
  unavailable,
}

class ChallengeResult {
  const ChallengeResult(
    this.cookies,
    this.userAgent, {
    this.outcome = VerifyOutcome.success,
  });

  final String cookies;
  final String userAgent;
  final VerifyOutcome outcome;
}

/// 整屏验证页：用户在这里过完人机挑战，页面轮询 Cookie，
/// 拿到已知验证 Cookie（cf_clearance / cdndefend_js_cookie）就自动
/// 收起并把 Cookie / UA 交回桥接；页面载入完成后多次轮询都没有
/// clearance、也探测不到挑战迹象，就当该站无需验证自动收起
/// （不计失败）；页面同时受 VerifyPageGuard 保护，
/// 站方反侦测脚本的弹窗与外跳不会把验证劫走。
/// 与 modules 的浏览器验证页同一套做法，只是地址由站源决定、结果交给核心桥接。
class ChallengePage extends StatefulWidget {
  const ChallengePage({
    super.key,
    required this.url,
    required this.source,
    this.timeout,
    this.progressLabel,
    this.manual = false,
    this.webViewBuilder,
    this.captureCookies,
    this.probeChallenge,
  });

  final String url;
  final String source;

  /// 非 null 時逾時自動收起（回 timedOut），排隊驗證用。
  final Duration? timeout;

  /// 非 null 時標題顯示排隊進度並出「跳過」掣，排隊驗證用；
  /// null 時同單次驗證完全一樣。
  final String? progressLabel;

  /// 用戶手動撳入：唔自動 noChallenge 收起，等用戶操作完
  /// 自己撳「完成验证」登記（clearance 出現照自動保存）。
  final bool manual;

  /// 測試 seam：俾 widget test 注入假 WebView／Cookie 擷取／
  /// 挑戰探測，唔使真平台 WebView。生產一律 null 行真路徑。
  final Widget Function(BuildContext context, VoidCallback onLoadStop)?
  webViewBuilder;
  final Future<String> Function()? captureCookies;
  final Future<String> Function()? probeChallenge;

  @override
  State<ChallengePage> createState() => _ChallengePageState();
}

class _ChallengePageState extends State<ChallengePage> {
  InAppWebViewController? _controller;
  Timer? _poll;
  Timer? _timeoutTimer;
  bool _busy = false;
  bool _done = false;
  String _status = '';

  /// 主框架載入完成未（onLoadStop 見過）：無挑戰探測只喺載入
  /// 完成後先開始計，唔好喺頁面未載入嗰陣誤判。
  bool _pageLoaded = false;

  /// 主框架載入進度 0~1：挑戰頁載入中 WebView 係黑/白一塊，
  /// 冇進度提示用戶會以為冇驗證、提早撳完成（2026-12-25 CN影院）。
  double _progress = 0;

  /// 載入完成後連續幾多次 poll 都無 clearance：夠數先探測
  /// 有無挑戰（見 [_checkNoChallenge]）。
  int _calmPolls = 0;

  /// 主框架導航放行清單（模組申報域名 + 驗證基建域名）。
  late final List<String> _allowedHosts = VerifyPageGuard.allowedHostsFor(
    widget.source,
    widget.url,
  );

  @override
  void initState() {
    super.initState();
    _status = widget.manual
        ? zh('请在下方页面完成操作，完成后点「完成验证」保存。')
        : zh('请在下方页面完成人机验证；通过后会自动保存并继续。');
    final timeout = widget.timeout;
    if (timeout != null) {
      _timeoutTimer = Timer(timeout, () => _finish(VerifyOutcome.timedOut));
    }
    _startPolling();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _timeoutTimer?.cancel();
    super.dispose();
  }

  /// 非成功收尾（跳過／逾時）：冇保存任何嘢，直接帶結果收起。
  void _finish(VerifyOutcome outcome) {
    if (_done || !mounted) return;
    _done = true;
    _poll?.cancel();
    _timeoutTimer?.cancel();
    Navigator.of(context).pop(ChallengeResult('', '', outcome: outcome));
  }

  void _setStatus(String text) {
    if (mounted) setState(() => _status = text);
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _capture(auto: true),
    );
  }

  Future<String> _readUserAgent(InAppWebViewController controller) async {
    try {
      final jsUa = await controller.evaluateJavascript(
        source: 'navigator.userAgent',
      );
      var text = jsUa == null ? '' : jsUa.toString().trim();
      if (text.startsWith('"') && text.endsWith('"') && text.length > 2) {
        text = text.substring(1, text.length - 1);
      }
      if (text.isNotEmpty) return text;
    } catch (_) {}
    try {
      final settings = await controller.getSettings();
      if (settings?.userAgent != null && settings!.userAgent!.isNotEmpty) {
        return settings.userAgent!;
      }
    } catch (_) {}
    // WKWebView 平台讀不到 UA 時回空字串（核心只在非空時才採用），
    // 不要把偽裝的 Windows Chrome UA 存給核心用。
    return WebViewBridge.webViewUserAgent ?? '';
  }

  Future<void> _capture({required bool auto}) async {
    final controller = _controller;
    if ((controller == null && widget.captureCookies == null) ||
        _busy ||
        _done) {
      return;
    }
    setState(() => _busy = true);
    try {
      final cookieHeader = widget.captureCookies != null
          ? await widget.captureCookies!()
          : await VerifyPageGuard.captureCookieHeader(controller!, widget.url);
      if (auto && !VerifyPageGuard.hasClearance(cookieHeader)) {
        await _checkNoChallenge(cookieHeader);
        return;
      }
      if (cookieHeader.isEmpty) {
        if (!auto) _setStatus(zh('还没有拿到验证 Cookie，请先过完验证再点完成。'));
        return;
      }
      // 手動完成唔可以淨係有任意 Cookie 就當成功：挑戰頁未過
      // 都會 set 普通 Cookie，舊版照 pop 成功、登記橋接，返去
      // 重載照樣 WAF_CHALLENGE 循環（2026-12-25 CN影院視頻）。
      // 頁面仲探測到挑戰跡象又冇 clearance，就唔收，叫用戶等
      // 頁面載入完/過完驗證框再撳。探測唔到（ok/unknown）照舊
      // 放行，唔影響紅果嗰類普通頁手動保存。
      if (!auto &&
          controller != null &&
          !VerifyPageGuard.hasClearance(cookieHeader)) {
        final verdict = await VerifyPageGuard.probeChallenge(controller);
        if (verdict == 'challenge') {
          _setStatus(zh('验证还没通过：请等下方页面加载完成并过完验证框，再点「完成验证」。'));
          return;
        }
      }
      final ua = controller == null ? '' : await _readUserAgent(controller);
      _poll?.cancel();
      _done = true;
      if (mounted) {
        Navigator.of(context).pop(ChallengeResult(cookieHeader, ua));
      }
    } catch (error) {
      if (!auto) _setStatus(zh('保存失败：$error'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 無挑戰探測（+208）：頁面載入完成後連續 3 次 poll（約 6 秒）
  /// 都無 clearance，就用 JS 睇下頁面有無挑戰跡象。無就當無需
  /// 驗證，直接收起（唔等 60 秒、唔計失敗）；有挑戰、探測唔到，
  /// 一律唔收，照舊等 clearance。保守設計：唔肯定就唔收。
  /// 挑戰跡象：主機係驗證基建域名、頁面有驗證 iframe、標題／
  /// 內文出現挑戰字眼（Cloudflare「Just a moment」等）。
  Future<void> _checkNoChallenge(String cookieHeader) async {
    // 手動頁唔自動收：verifyUrl 可能係普通頁冇挑戰標記，
    // 用戶未操作完（例如紅果簽名未建立）唔可以閂頁。
    if (widget.manual || !_pageLoaded || _done) return;
    _calmPolls++;
    if (_calmPolls < 3) return;
    _calmPolls = 0;
    final controller = _controller;
    if (controller == null && widget.probeChallenge == null) return;
    // 探測邏輯同無頭背景驗證共用（VerifyPageGuard.probeChallenge）：
    // 'ok' 先當無需驗證收起，'challenge'／'unknown' 一律唔收，照舊等。
    final verdict = widget.probeChallenge != null
        ? await widget.probeChallenge!()
        : await VerifyPageGuard.probeChallenge(controller!);
    if (verdict != 'ok') return;
    final ua = controller == null ? '' : await _readUserAgent(controller);
    _poll?.cancel();
    _timeoutTimer?.cancel();
    _done = true;
    if (mounted) {
      Navigator.of(context).pop(
        ChallengeResult(cookieHeader, ua, outcome: VerifyOutcome.noChallenge),
      );
    }
  }

  void _onLoadStop() {
    // 主框架載入完成：由呢刻起先計「無挑戰」靜默期；
    // 每次重新載入（例如挑戰頁跳轉）都重新計。
    _pageLoaded = true;
    _calmPolls = 0;
    _capture(auto: true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.progressLabel != null
              ? zh(widget.progressLabel!)
              : zh('完成人机验证'),
        ),
        leading: IconButton(
          onPressed: () => Navigator.of(context).pop(),
          tooltip: zh('取消'),
          icon: const Icon(Icons.close_rounded),
        ),
        actions: [
          IconButton(
            onPressed: () => _controller?.reload(),
            tooltip: zh('刷新验证页面'),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Text(
                _status,
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ),
            if (_progress > 0 && _progress < 1)
              LinearProgressIndicator(value: _progress),
            Expanded(
              child: widget.webViewBuilder != null
                  ? widget.webViewBuilder!(context, _onLoadStop)
                  : Container(
                      // 挑戰頁載入中平台視圖預設黑底，成塊黑屏嚇親
                      // 用戶；白底 + 透明 WebView 背景，載入中都係白。
                      color: Colors.white,
                      child: InAppWebView(
                      initialUrlRequest: URLRequest(url: WebUri(widget.url)),
                      initialUserScripts: UnmodifiableListView(
                        VerifyPageGuard.dialogBlockerScripts,
                      ),
                      initialSettings: InAppWebViewSettings(
                        userAgent: WebViewBridge.webViewUserAgent,
                        javaScriptEnabled: true,
                        domStorageEnabled: true,
                        thirdPartyCookiesEnabled: true,
                        supportZoom: true,
                        useShouldOverrideUrlLoading: true,
                        transparentBackground: true,
                        // 唔好俾 Android WebView 演算法暗化將挑戰頁
                        // 刷成黑底（文字同驗證框一齊消失）。
                        algorithmicDarkeningAllowed: false,
                      ),
                      onWebViewCreated: (controller) {
                        _controller = controller;
                      },
                      onProgressChanged: (controller, progress) {
                        if (mounted) {
                          setState(() => _progress = progress / 100);
                        }
                      },
                      onLoadStart: (controller, url) {
                        _pageLoaded = false;
                        if (mounted) setState(() => _progress = 0);
                      },
                      onReceivedError: (controller, request, error) {
                        if (request.isForMainFrame == true) {
                          _setStatus(
                            zh('验证页面加载失败（${error.description}），点右上角刷新重试。'),
                          );
                        }
                      },
                      onLoadStop: (controller, url) {
                        if (mounted) setState(() => _progress = 1);
                        _onLoadStop();
                      },
                      // 站方反侦测脚本弹窗/外跳防护（见 VerifyPageGuard）：
                      // 对话框即时自动关，主框架跳去申报名单外域名取消。
                      shouldOverrideUrlLoading: (controller, action) async {
                        final policy = VerifyPageGuard.navigationPolicy(
                          action,
                          _allowedHosts,
                        );
                        if (policy == NavigationActionPolicy.CANCEL) {
                          _setStatus(zh('已阻止页面跳到外部网站，验证页面保持不变；通过后会自动保存。'));
                        }
                        return policy;
                      },
                      onJsAlert: VerifyPageGuard.dismissAlert,
                      onJsConfirm: VerifyPageGuard.dismissConfirm,
                      onJsPrompt: VerifyPageGuard.dismissPrompt,
                      ),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: _busy ? null : () => _capture(auto: false),
                      icon: const Icon(Icons.check_rounded),
                      label: Text(zh('完成验证')),
                    ),
                  ),
                  // 排隊模式（progressLabel 非 null）多一個「跳過」：
                  // 跳過呢個模組繼續下一個；「取消」就係停成隊。
                  if (widget.progressLabel != null) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _finish(VerifyOutcome.skipped),
                        icon: const Icon(Icons.skip_next_rounded),
                        label: Text(zh('跳過')),
                      ),
                    ),
                  ],
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                      label: Text(zh('取消')),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

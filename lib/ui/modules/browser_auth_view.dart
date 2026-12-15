import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../auth_local_storage.dart';
import '../../core_bridge.dart';
import '../../library_login.dart';
import '../../models.dart';
import '../../webview_bridge.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';

/// 模組瀏覽器登入/驗證入口（manifest auth type='browser'）。
/// 用戶在此頁完成站方驗證或登入後，讀取 Cookie 與實際 UA，通過
/// 通用的 sourceAccount(source, 'setCookies', ...) 寫回模組狀態。
/// 登入頁地址、保存模式、登記橋接與否全部由模組申報決定
/// （SourceSite.effectiveAuth，含舊模組 fallback）：
/// saveMode 'auto'＝cf_clearance 出現即自動保存（Cloudflare
/// 驗證型），'manual'＝只手動保存（帳號登入型，cookie 要等
/// 登入後先擷取）；bridge=true 保存後登記 WebView 橋接抓頁。
/// UA 由 WebViewBridge.webViewUserAgent 統一決定：WKWebView 平台
/// （iOS/macOS）用平台預設 UA，Windows/Android 用 Chrome UA。

Future<void> showBrowserAuth(
  BuildContext context,
  String source, {
  VoidCallback? onSaved,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute<void>(
    builder: (_) => BrowserAuthView(source: source, onSaved: onSaved),
  ),
);

class BrowserAuthButton extends StatelessWidget {
  const BrowserAuthButton({
    super.key,
    required this.source,
    this.style,
    this.label,
    this.onSaved,
  });

  final String source;
  final ButtonStyle? style;
  final String? label;
  final VoidCallback? onSaved;

  @override
  Widget build(BuildContext context) {
    final text =
        label ??
        SourceSite.byId(source).effectiveAuth?.entryLabel ??
        '浏览器验证';
    return FocusRing(
      radius: 20,
      child: FilledButton.tonalIcon(
        style: style,
        onPressed: () => showBrowserAuth(context, source, onSaved: onSaved),
        icon: const Icon(Icons.public_rounded),
        label: Text(zh(text)),
      ),
    );
  }
}

class BrowserAuthView extends StatefulWidget {
  const BrowserAuthView({super.key, required this.source, this.onSaved});

  final String source;
  final VoidCallback? onSaved;

  @override
  State<BrowserAuthView> createState() => _BrowserAuthViewState();
}

class _BrowserAuthViewState extends State<BrowserAuthView> {
  InAppWebViewController? _controller;
  Timer? _poll;
  bool _busy = false;
  bool _saved = false;
  late String _status;

  /// console 錯誤浮面節流：廣告腳本會連續噴 console error，每次
  /// setState 都成頁重建，打字期間頻繁重建會干擾 WebView 焦點。
  /// 相同訊息唔重複浮面，唔同訊息最密 1.5 秒先更新一次。
  DateTime? _lastConsoleStatusAt;
  String _lastConsoleText = '';

  /// 自动保存（验证型）模式的主框架导航放行清单（模组申報域名 +
  /// 验证基建域名）；手动登录模式不启用守卫，行为不变。
  late final List<String> _allowedHosts =
      VerifyPageGuard.allowedHostsFor(widget.source, _authUrl);

  AppRepository get _repository => AppScope.of(context).repository;

  SourceSite get _site => SourceSite.byId(widget.source);

  /// 生效的登入申報（冇申報行舊模組 fallback，見
  /// SourceSite.effectiveAuth）。入口只會喺 browser 型先出，
  /// 呢度 null 只係防禦。
  ModuleAuth? get _auth => _site.effectiveAuth;

  /// 自動保存模式（Cloudflare 驗證型）；false 係手動保存模式
  /// （帳號登入型）。
  bool get _autoSave => _auth?.autoSave ?? false;

  /// 登入/驗證頁地址（申報 url／舊 authUrl／baseUrl fallback）。
  String get _authUrl => _auth?.url ?? '';

  String get _title =>
      _autoSave
          ? zh('${_site.displayName} 浏览器验证')
          : zh('${_site.displayName} 登录验证');

  String get _initialStatus => _autoSave
      ? zh(
          '请在下方页面完成 Cloudflare 验证；通过后会自动保存。'
          '若页面已正常打开却没有自动保存，可点「保存验证结果」手动保存。',
        )
      : zh('请在下方页面登录账号；登录后点「保存验证结果」保存登录状态。');

  @override
  void initState() {
    super.initState();
    _status = _initialStatus;
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  void _setStatus(String text) {
    if (mounted) setState(() => _status = zh(text));
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _capture(auto: true));
  }

  Future<void> _capture({required bool auto}) async {
    final controller = _controller;
    if (controller == null || _busy) return;
    // 手動保存模式（帳號登入）停用自動保存：cf_clearance 會喺用戶
    // 登入之前出現，自動保存會存低冇 session 嘅 cookie；必須等
    // 用戶登入後手動保存。
    if (auto && !_autoSave) return;
    // _saved 只擋自動保存；手動模式下手動保存可重複擷取更新
    // cookie。自動模式維持原有 guard，行為不變。
    if (_saved && (auto || _autoSave)) return;
    setState(() => _busy = true);
    try {
      // fix15：唔止攞登入頁 URL 嘅 cookie——登入後頁面已經
      // 跳去首頁／其他路徑，session cookie 可能綁喺當前頁
      // 或者站點根路徑，淨係問登入頁 URL 有機會漏咗最重要
      // 嗰個（HttpOnly session cookie 要靠 WebView cookie
      // jar 攞，document.cookie 攞唔到）。登入頁、當前頁、
      // 站點根三處合併，同名以當前頁優先去重。
      String? currentUrl;
      try {
        final current = await controller.getUrl();
        if (current != null && current.toString().isNotEmpty) {
          currentUrl = current.toString();
        }
      } catch (_) {}
      // fix17：合併次序同優先序對齊（當前頁最高，見
      // cookieCaptureUrls）；getCookies 必須帶
      // webViewController——Windows WebView2 嘅 partition
      // cookie、iOS/macOS session-only cookie 只喺嗰個
      // WebView 嘅 jar 度攞到，唔帶 controller 有機會攞
      // 唔到 HttpOnly session cookie，保存咗都係匿名。
      // document.cookie 放最低優先做後備（攞唔到
      // HttpOnly），jar 逐 URL 覆蓋上去。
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
      for (final url in cookieCaptureUrls(_authUrl, currentUrl)) {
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
      final cookieHeader = mergeCookieHeaders(headers);
      final pairs = cookieHeader.isEmpty
          ? const <String>[]
          : cookieHeader.split('; ');
      final hasCfClearance = cookieHeader.contains('cf_clearance=');
      // 自动保存要求拿到已知验证 Cookie（cf_clearance 或 cdndefend 的
      // cdndefend_js_cookie）；手动保存则照样保存当前 Cookie 与
      // UA —— 有些站直接放行浏览器、不发验证 Cookie，之后靠桥接抓页即可。
      final hasClearance = VerifyPageGuard.hasClearance(cookieHeader);
      if (!hasClearance && auto) return;

      // WKWebView 平台讀不到 UA 時用空字串（核心只在非空時採用），
      // 不要把偽裝 UA 存給核心；正常情況下下面會讀到 navigator.userAgent。
      var ua = WebViewBridge.webViewUserAgent ?? '';
      try {
        final jsUa = await controller.evaluateJavascript(
          source: 'navigator.userAgent',
        );
        var text = jsUa == null ? '' : jsUa.toString().trim();
        if (text.startsWith('"') && text.endsWith('"') && text.length > 2) {
          text = text.substring(1, text.length - 1);
        }
        if (text.isNotEmpty) ua = text;
      } catch (_) {
        try {
          final settings = await controller.getSettings();
          if (settings?.userAgent != null && settings!.userAgent!.isNotEmpty) {
            ua = settings.userAgent!;
          }
        } catch (_) {}
      }

      // 申報咗 auth.localStorage 嘅模組（站方用 Bearer JWT 認證、
      // token 存 localStorage）：保存時一併讀申報 key 嘅值，跟
      // Cookie 同一 payload 交回模組，模組自己存入狀態、之後
      // 帶 Authorization header 用。讀唔到／冇嗰個 key 安靜跳過，
      // 唔阻保存；申報咗就照送 localStorage 欄位（可以係空
      // map），模組藉此清走舊 token。未申報嘅模組 payload 不變。
      final localStorageKeys = _auth?.localStorageKeys ?? const <String>[];
      var localStorage = const <String, String>{};
      if (localStorageKeys.isNotEmpty) {
        try {
          final raw = await controller.evaluateJavascript(
            source: localStorageCaptureScript(localStorageKeys),
          );
          localStorage = decodeLocalStorageCapture(raw, localStorageKeys);
        } catch (_) {}
      }

      final saveResult = await _repository.sourceAccount(
        widget.source,
        'setCookies',
        {
          'cookie': cookieHeader,
          'ua': ua,
          if (localStorageKeys.isNotEmpty) 'localStorage': localStorage,
        },
      );
      // fix18：模組保存後探測登入狀態嘅結果（probe）交返
      // 嚟顯示——authed 先係已確認登入版；unknown 係探測
      // 判唔到（限流／標記形態唔同），保存成功唔等於確認
      // 咗登入，唔好再俾用戶以為保存即登入到。冇申報
      // probe 嘅模組維持原有文案。
      final probeState = saveResult['probe']?.toString() ?? '';
      LibraryLogin.invalidate(widget.source);
      // 記錄本機完成時間，登入與驗證中心顯示「已驗證/已保存」用：
      // 自動保存型係驗證完成，手動保存型係登入狀態已保存。
      final store = AppScope.of(context).store;
      if (_autoSave) {
        store?.markVerified(widget.source);
      } else {
        store?.markLoginSaved(widget.source);
      }
      // 申報 bridge=true 時同時登記 WebView 桥接：之后该域名的主机
      // 请求改走真浏览器抓页，直连被 Cloudflare 挡时也能拿到页面。
      // 登记失败不影响上面的保存。帳號登入來源唔申報 bridge：
      // 它們直連本身可用，登記會讓所有取頁改走串行的無頭 WebView
      // 桥接 fetch，慢很多；真撞 Cloudflare 時自愈驗證流程會再登記。
      var bridged = false;
      try {
        if (WebViewBridge.supported && (_auth?.bridge ?? false)) {
          await WebViewBridge.registerVerified(
            _repository,
            url: _authUrl,
            source: widget.source,
            cookies: cookieHeader,
            userAgent: ua,
          );
          bridged = true;
        }
      } catch (_) {}
      _poll?.cancel();
      if (mounted) {
        setState(() {
          _saved = true;
          _status = zh(
            '已保存 ${pairs.length} 个 Cookie'
            '${hasCfClearance ? '（含 cf_clearance）' : ''}'
            '${localStorage.isNotEmpty ? '、${localStorage.length} 个登录令牌' : ''}'
            '和浏览器 UA'
            '${bridged ? '，并已启用浏览器桥接抓页' : ''}。'
            '${probeState == 'authed' ? '已确认登录状态。' : probeState == 'unknown' ? '但未能确认登录状态，请打开一部作品详情查看诊断信息。' : ''}'
            '可以返回模块正常使用了。',
          );
        });
      }
      widget.onSaved?.call();
    } catch (error) {
      if (!auto) _setStatus('保存失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    setState(() => _busy = true);
    try {
      // 清除登入狀態一併清 token：通知模組清走已存嘅
      // localStorage 值，並喺 WebView 入面刪走申報 key，
      // 免得下次保存又擷取返舊 token。
      final localStorageKeys = _auth?.localStorageKeys ?? const <String>[];
      await _repository.sourceAccount(widget.source, 'clearCookies', {
        if (localStorageKeys.isNotEmpty)
          'localStorageKeys': localStorageKeys,
      });
      if (localStorageKeys.isNotEmpty) {
        try {
          await _controller?.evaluateJavascript(
            source: localStorageClearScript(localStorageKeys),
          );
        } catch (_) {}
      }
      LibraryLogin.invalidate(widget.source);
      AppScope.of(context).store?.clearAuthStatus(widget.source);
      // fix17：清除同擷取一樣帶 controller，唔好清唔走
      // WebView jar 入面嘅 session cookie，下次保存又擷取返。
      for (final url in cookieCaptureUrls(_authUrl, null)) {
        try {
          await CookieManager.instance().deleteCookies(
            url: WebUri(url),
            webViewController: _controller,
          );
        } catch (_) {}
      }
      _poll?.cancel();
      if (mounted) {
        setState(() {
          _saved = false;
          _status = zh('已清除保存的 Cookie 与 UA，可重新验证。');
        });
      }
    } catch (error) {
      _setStatus('清除失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_title),
        actions: [
          IconButton(
            onPressed: _busy ? null : () => _capture(auto: false),
            tooltip: '立即保存',
            icon: const Icon(Icons.save_rounded),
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
                style: TextStyle(
                  color: _saved ? Colors.green : Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
            Expanded(
              child: _authUrl.isEmpty
                  ? Center(child: Text(zh('该站源未申报名登录页地址')))
                  : InAppWebView(
                      initialUrlRequest: URLRequest(url: WebUri(_authUrl)),
                      // 驗證型（自動保存）模式先注入彈窗阻擋（見
                      // VerifyPageGuard.dialogBlockerScripts）；手動登入
                      // 模式唔注入，登入頁原生對話框行為不變。兩種模式
                      // 都注入輸入框焦點守衛（見
                      // VerifyPageGuard.inputFocusGuardScripts）：舊站
                      // 登入表單驗證碼欄 onfocus 清空，嵌入式 WebView
                      // 焦點反彈會清走用戶已輸入嘅驗證碼。
                      initialUserScripts: UnmodifiableListView([
                        if (_autoSave)
                          ...VerifyPageGuard.dialogBlockerScripts,
                        ...VerifyPageGuard.inputFocusGuardScripts,
                      ]),
                      initialSettings: InAppWebViewSettings(
                        userAgent: WebViewBridge.webViewUserAgent,
                        javaScriptEnabled: true,
                        domStorageEnabled: true,
                        thirdPartyCookiesEnabled: true,
                        supportZoom: true,
                        useShouldOverrideUrlLoading: true,
                      ),
                      onWebViewCreated: (controller) {
                        _controller = controller;
                        _startPolling();
                      },
                      onLoadStop: (controller, url) {
                        _capture(auto: true);
                      },
                      // 自动保存（验证型）模式加防劫持守卫（见
                      // VerifyPageGuard）：站方反侦测脚本的弹窗即时
                      // 自动关，主框架跳去申报名单外域名取消。手动
                      // 登录模式一律放行，登录页的原生对话框与跳转
                      // 行为不变。
                      shouldOverrideUrlLoading: (controller, action) async {
                        if (!_autoSave) {
                          return NavigationActionPolicy.ALLOW;
                        }
                        final policy = VerifyPageGuard.navigationPolicy(
                          action,
                          _allowedHosts,
                        );
                        if (policy == NavigationActionPolicy.CANCEL &&
                            !_saved) {
                          _setStatus('已阻止页面跳到外部网站，验证页面保持不变。');
                        }
                        return policy;
                      },
                      onJsAlert: _autoSave ? VerifyPageGuard.dismissAlert : null,
                      onJsConfirm:
                          _autoSave ? VerifyPageGuard.dismissConfirm : null,
                      onJsPrompt:
                          _autoSave ? VerifyPageGuard.dismissPrompt : null,
                      // 錯誤浮面到狀態列，唔好再靜默失敗（例如登入
                      // 提交俾 Cloudflare 擋返挑戰頁，頁面冇任何反應）。
                      // 只報主框架錯誤，避免子資源噪音洗版；保存成功
                      // 後唔覆蓋成功訊息。
                      onReceivedError: (controller, request, error) {
                        if (request.isForMainFrame != true || _saved) return;
                        _setStatus('页面加载失败：${error.description}');
                      },
                      onReceivedHttpError: (controller, request, response) {
                        if (request.isForMainFrame != true || _saved) return;
                        final code = response.statusCode ?? 0;
                        if (code >= 400) {
                          _setStatus('页面请求失败：HTTP $code');
                        }
                      },
                      onConsoleMessage: (controller, message) {
                        if (_saved) return;
                        if (message.messageLevel !=
                            ConsoleMessageLevel.ERROR) {
                          return;
                        }
                        final text = '页面错误：${message.message}';
                        final now = DateTime.now();
                        final last = _lastConsoleStatusAt;
                        if (text == _lastConsoleText) return;
                        if (last != null &&
                            now.difference(last) <
                                const Duration(milliseconds: 1500)) {
                          return;
                        }
                        _lastConsoleText = text;
                        _lastConsoleStatusAt = now;
                        _setStatus(text);
                      },
                      // 站方流程開 popup（window.open）時喺同一頁打開，
                      // 唔好靜默回 null 令撳掣冇反應。
                      onCreateWindow: (controller, action) async {
                        final request = action.request;
                        if (request.url != null) {
                          await controller.loadUrl(urlRequest: request);
                        }
                        return true;
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: FocusRing(
                      radius: 20,
                      child: FilledButton.tonalIcon(
                        onPressed: _busy ? null : () => _capture(auto: false),
                        icon: const Icon(Icons.save_rounded),
                        label: Text(zh('保存验证结果')),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FocusRing(
                      radius: 20,
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : _clear,
                        icon: const Icon(Icons.delete_outline_rounded),
                        label: const Text('清除'),
                      ),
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

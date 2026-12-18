import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../webview_bridge.dart';
import '../../module_errors.dart';
import '../../models.dart';
import '../../zh_script.dart';
import '../../background_verifier.dart';
import '../app_scope.dart';
import '../modules/browser_auth_view.dart';
import '../modules/module_form_login_view.dart';
import '../modules/module_qr_login_view.dart';
import '../settings/captcha_account_view.dart';
import '../settings/settings_page.dart';
import 'focus_ring.dart';
import 'status_view.dart';

/// 出错时的「一键自愈」引导。
///
/// 站源加载失败大多是三类原因：Cloudflare 人机验证没过、需要登录、
/// 或者网络连不上。这里按失败原因给出对应入口，用户不用自己去设置里翻：
///
/// - 人机验证：调起应用内浏览器走完校验，成功后自动重试；
/// - 站源登录：按模組申報的登入方式（滑塊/表格/瀏覽器/掃碼）直接弹
///   對應登入入口；
/// - 网络代理：跳到「设置 › 代理」。
///
/// 没有任何可用的自愈手段时返回空列表，调用方回落到普通的「重试」按钮。
class SelfHealGuide {
  const SelfHealGuide({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final Future<void> Function() onPressed;

  /// 根据失败信息推断可用的自愈入口。
  ///
  /// [onRetry] 在自愈成功后调用，用来重新加载内容。
  /// [verify] 是「应用内浏览器验证」的实现，由调用方注入，避免 UI 层直接
  /// 依赖原生通道；为空表示当前平台不支持。
  static List<SelfHealGuide> forError(
    BuildContext context, {
    required String message,
    required VoidCallback onRetry,
    LocalStore? store,
    String source = '',
    Future<bool> Function(String source)? verify,
  }) {
    final guides = <SelfHealGuide>[];
    final lower = message.toLowerCase();

    // 挑戰判斷共用 WebViewBridge.isChallengeError（WAF_CHALLENGE
    // ASCII 標記／SafeLine／468 等），唔再自己複製一份關鍵字。
    final challenge = WebViewBridge.isChallengeError(message);
    // 背景自動驗證（+210）：呢度偵測到挑戰錯誤，就係「模組 403／
    // 驗證過期」嘅觸發點。只入隊唔即刻開 WebView（forError 喺 build
    // 入面叫，requestVerify 本身只係入隊＋排一個延遲 timer，唔會
    // 即刻做嘢）；實際跑嗰陣再檢查開關、同用戶係咪喺首頁根部。
    // 開關關咗／實例未建立（AppShell 未起）就唔做嘢。
    if (challenge && source.isNotEmpty && store?.backgroundAutoVerify == true) {
      BackgroundVerifier.instance?.requestVerify(source);
    }
    // 模組申報咗 browserFetch 時，就算錯誤訊息冇提 Cloudflare，
    // 都提供瀏覽器驗證入口（錯誤字串判斷保留作 fallback）。
    final browserFetch = SourceSite.byId(source).browserFetch;
    // 持久記低需要橋接嘅 source（冇申報 browserFetch 但撞過挑戰
    // 驗證過）：就算錯誤訊息冇挑戰字眼都俾驗證入口。
    final persistedBridge = store?.bridgeNeededAt(source) != null;
    if ((challenge || browserFetch || persistedBridge) && verify != null) {
      guides.add(
        SelfHealGuide(
          label: zh('完成人机验证'),
          icon: Icons.verified_user_outlined,
          onPressed: () async {
            if (!context.mounted) return;
            final messenger = ScaffoldMessenger.maybeOf(context);
            final ok = await verify(source);
            if (!context.mounted) return;
            messenger?.showSnackBar(
              SnackBar(
                content: Text(ok ? zh('验证通过，正在重新加载') : zh('没有完成验证，可稍后再试')),
              ),
            );
            if (ok) onRetry();
          },
        ),
      );
    }

    // 限流錯誤唔出登入掣：限流頁常帶登入字眼，舊版誤導用戶
    // 去登入（MissAV 誤出「需要登入」其中一環）。
    final login =
        isLoginRequiredError(message) ||
        (!isRateLimitError(message) &&
            (lower.contains('登录') || lower.contains('login')));
    final site = SourceSite.byId(source);
    final auth = site.effectiveAuth;
    if (login && site.account && auth != null) {
      guides.add(
        SelfHealGuide(
          label: zh('登录${site.displayName}账号'),
          icon: Icons.person_outline_rounded,
          onPressed: () async {
            if (!context.mounted) return;
            if (auth.isCaptcha) {
              final account = await showCaptchaLogin(context, source);
              if (account != null) onRetry();
            } else if (auth.isQr) {
              final status = await showModuleQrLogin(context, source);
              if (status != null && status['loggedIn'] == true) onRetry();
            } else if (auth.isForm) {
              final status = await showModuleFormLogin(context, source);
              if (status != null) onRetry();
            } else if (auth.isBrowser) {
              await showBrowserAuth(context, source, onSaved: onRetry);
            }
          },
        ),
      );
    }

    final network =
        lower.contains('超时') ||
        lower.contains('timeout') ||
        lower.contains('网络') ||
        lower.contains('连接') ||
        lower.contains('connection') ||
        lower.contains('socket') ||
        lower.contains('dns') ||
        lower.contains('失败');
    if (network && store != null) {
      guides.add(
        SelfHealGuide(
          label: zh('设置网络代理'),
          icon: Icons.language_rounded,
          onPressed: () async {
            if (!context.mounted) return;
            await openProxySettings(context, store);
            if (context.mounted) onRetry();
          },
        ),
      );
    }

    return guides;
  }
}

/// 在状态视图里展示自愈引导按钮。
class SelfHealActions extends StatelessWidget {
  const SelfHealActions({
    super.key,
    required this.guides,
    this.autofocus = false,
  });

  final List<SelfHealGuide> guides;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    if (guides.isEmpty) return const SizedBox.shrink();
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final (index, guide) in guides.indexed)
          FocusRing(
            radius: 999,
            child: FilledButton.tonalIcon(
              autofocus: autofocus && index == 0,
              onPressed: () => guide.onPressed(),
              icon: Icon(guide.icon, size: 18),
              label: Text(guide.label),
            ),
          ),
      ],
    );
  }
}

/// 带自愈引导的错误视图：保留原来的标题 / 说明 / 重试，再补上引导按钮。
class ErrorStatusView extends StatelessWidget {
  const ErrorStatusView({
    super.key,
    required this.title,
    required this.message,
    this.icon = Icons.cloud_off_rounded,
    this.source = '',
    this.retryLabel = '重试',
    required this.onRetry,
    this.autofocus = false,
    this.store,
    this.verify,
  });

  final String title;
  final String message;
  final IconData icon;
  final String source;
  final String retryLabel;
  final VoidCallback onRetry;
  final bool autofocus;
  final LocalStore? store;
  final Future<bool> Function(String source)? verify;

  @override
  Widget build(BuildContext context) {
    final guides = SelfHealGuide.forError(
      context,
      message: message,
      onRetry: onRetry,
      store: store,
      source: source,
      verify: verify,
    );
    return StatusView(
      title: title,
      message: message,
      icon: icon,
      action: retryLabel,
      onAction: onRetry,
      autofocus: autofocus,
      extra: guides.isEmpty
          ? null
          : SelfHealActions(guides: guides, autofocus: autofocus),
    );
  }
}

/// 便捷入口：用全局的 WebView 验证能力构造 verify 回调。
///
/// 平台不支持时返回 null，自愈引导会自动隐藏「完成人机验证」按钮。
Future<bool> Function(String source)? webViewVerifier(BuildContext context) {
  final scope = AppScope.of(context);
  final repository = scope.repository;
  if (!repository.supportsWebViewVerify) return null;
  return (source) async {
    final ok = await repository.verifySource(source);
    if (ok) scope.store?.markVerified(source);
    return ok;
  };
}

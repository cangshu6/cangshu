import 'package:flutter/material.dart';

import '../../library_login.dart';
import '../../local_store.dart';
import '../../source_modules.dart';
import '../../webview_bridge.dart';
import '../../background_verifier.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../settings/captcha_account_view.dart';
import '../widgets/page_header.dart';
import '../widgets/skeleton.dart';
import 'browser_auth_view.dart';
import 'module_form_login_view.dart';
import 'module_qr_login_view.dart';

/// 登入與驗證中心：集中列出所有申報咗登入/驗證能力嘅已安裝模組，
/// 唔使喺幾十個模組入面逐個搵登入入口。清單完全跟 manifest
/// 申報生成（auth 申報 / authUrl fallback / browserFetch / verifyUrl），
/// 冇逐模組寫死；掣直接行返模組頁同一個登入/驗證流程。
class AuthHubPage extends StatefulWidget {
  const AuthHubPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<AuthHubPage> createState() => _AuthHubPageState();
}

class _AuthHubPageState extends State<AuthHubPage> {
  List<SourceModule>? _modules;
  String? _error;

  /// 一鍵驗證排隊進行中（停用一鍵掣同逐卡驗證掣，唔好兩邊搶）。
  bool _verifyingAll = false;

  /// 一鍵驗證每個模組的逾時（過咗自動跳去下一個，計失敗）。
  static const _verifyTimeout = Duration(seconds: 60);

  /// 驗證時間超過呢個就算過期，要重新驗。
  static const _verifyStaleAfter = Duration(hours: 24);

  @override
  void initState() {
    super.initState();
    // 登入/驗證完成會寫入 store（markVerified/markLoginSaved），
    // 聽住 store 變化即時刷新狀態，返嚟呢頁唔使手動重入。
    widget.store.addListener(_onStoreChanged);
    _refresh();
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    try {
      final modules = await AppScope.of(context).repository.modules();
      if (mounted) {
        setState(() {
          _modules = modules;
          _error = null;
        });
      }
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    }
  }

  /// 綠色模式下成人模組（連未申報 livePublic 的直播模組）
  /// 喺登入與驗證中心成條隱藏，模組名同數量都唔出；
  /// 一鍵驗證隊列跟住同一清單，唔會驗到成人源。
  bool _visible(SourceModule module) =>
      widget.store.showAdultContent ||
      (!module.adult &&
          !(module.live && !module.livePublic) &&
          widget.store.recordSourceVisible(module.id));

  bool _hasLogin(SourceModule module) =>
      module.installed &&
      _visible(module) &&
      module.effectiveAuth != null &&
      module.capabilities.contains('account');

  bool _hasVerify(SourceModule module) =>
      module.installed &&
      _visible(module) &&
      (module.browserFetch || module.verifyUrl.isNotEmpty);

  /// 一鍵驗證：未驗證或者驗證時間超過 [_verifyStaleAfter] 嘅模組
  /// 逐個排隊開返現有驗證頁；成功即記錄時間自動去下一個，
  /// 逾時（[_verifyTimeout]）計失敗繼續，跳過掣跳過單個，
  /// 取消（驗證頁取消掣／系統返回）即停成隊，已完成嘅保留。
  /// 頁面載入到、完全無挑戰（E-Hentai、Gimy 等）唔計失敗：
  /// 記低已驗證，24 小時內唔再排佢。
  Future<void> _verifyAll(List<SourceModule> verifies) async {
    final store = widget.store;
    final now = DateTime.now();
    final queue = verifies.where((module) {
      final at = store.verifiedAt(module.id);
      return at == null || now.difference(at) > _verifyStaleAfter;
    }).toList();
    if (queue.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(zh('全部模組已在 24 小時內驗證過'))));
      }
      return;
    }
    final repository = AppScope.of(context).repository;
    var succeeded = 0;
    var notNeeded = 0;
    var skipped = 0;
    var failed = 0;
    var cancelled = false;
    setState(() => _verifyingAll = true);
    try {
      for (var i = 0; i < queue.length; i++) {
        final module = queue[i];
        VerifyOutcome outcome;
        try {
          outcome = await repository.verifySourceDetailed(
            module.id,
            manual: false,
            timeout: _verifyTimeout,
            progressLabel: zh(
              '正在验证 ${i + 1}/${queue.length} · ${module.displayName}',
            ),
          );
        } catch (_) {
          outcome = VerifyOutcome.unavailable;
        }
        switch (outcome) {
          case VerifyOutcome.success:
            store.markVerified(module.id);
            BackgroundVerifier.instance?.clearNeedsInteraction(module.id);
            succeeded++;
          case VerifyOutcome.noChallenge:
            // 頁面載入到、完全無挑戰：唔使驗證，記低已驗證，
            // 唔計失敗，24 小時內唔再排佢。
            store.markVerified(module.id);
            BackgroundVerifier.instance?.clearNeedsInteraction(module.id);
            notNeeded++;
          case VerifyOutcome.skipped:
            skipped++;
          case VerifyOutcome.timedOut:
          case VerifyOutcome.unavailable:
            failed++;
          case VerifyOutcome.cancelled:
            cancelled = true;
        }
        if (cancelled) break;
      }
    } finally {
      if (mounted) setState(() => _verifyingAll = false);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            zh(
              '一鍵驗證${cancelled ? '已取消' : '完成'}：'
              '成功 $succeeded'
              '${notNeeded > 0 ? ' · 无需验证 $notNeeded' : ''}'
              ' · 跳過 $skipped · 失敗 $failed',
            ),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final modules = _modules;
    final logins = modules?.where(_hasLogin).toList() ?? const [];
    // 同時申報登入同驗證嘅模組（例如 jmcomic：帳號登入 + browserFetch）
    // 兩邊都要出現：登入保存唔等於過咗站方瀏覽器驗證，403 時用戶要
    // 喺驗證區搵到佢。唔好再用 !_hasLogin 排除。
    final verifies = modules?.where(_hasVerify).toList() ?? const [];
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            PageHeader(
              title: zh('登录与验证'),
              onBack: () => Navigator.of(context).maybePop(),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(zh('載入失敗：$_error')),
              )
            else if (modules == null)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: SkeletonList(avatar: true, metaLines: 1),
              )
            else ...[
              _section(context, zh('模块登录'), zh('${logins.length} 个支援登录的模块'), [
                for (final module in logins)
                  _LoginCard(
                    module: module,
                    store: widget.store,
                    onSaved: () => setState(() {}),
                  ),
              ]),
              if (verifies.isNotEmpty)
                _section(
                  context,
                  zh('浏览器验证'),
                  zh('${verifies.length} 个需要验证的模块'),
                  [
                    _BackgroundVerifyStatus(store: widget.store),
                    for (final module in verifies)
                      _VerifyCard(
                        module: module,
                        store: widget.store,
                        enabled: !_verifyingAll,
                      ),
                  ],
                  trailing: WebViewBridge.supported
                      ? FilledButton.tonalIcon(
                          onPressed: _verifyingAll
                              ? null
                              : () => _verifyAll(verifies),
                          icon: const Icon(Icons.fact_check_rounded),
                          label: Text(zh('一鍵驗證')),
                        )
                      : null,
                ),
              if (logins.isEmpty && verifies.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    zh('目前沒有已安裝模組宣告登入或驗證功能。'),
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _section(
    BuildContext context,
    String title,
    String subtitle,
    List<Widget> cards, {
    Widget? trailing,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                zh(title),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                zh(subtitle),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (trailing != null) ...[const Spacer(), trailing],
            ],
          ),
          const SizedBox(height: 12),
          for (final card in cards) ...[card, const SizedBox(height: 12)],
        ],
      ),
    );
  }
}

String _authTypeLabel(SourceModule module) {
  final auth = module.effectiveAuth;
  if (auth == null) return '';
  if (auth.isCaptcha) return zh('验证码登录');
  if (auth.isForm) return zh('账号密码登录');
  if (auth.isQr) return zh('扫码登录');
  return auth.autoSave ? zh('浏览器验证登录') : zh('浏览器登录');
}

/// 相對時間顯示（剛剛 / X 分鐘前 / X 小時前 / X 日前 / 日期）。
String _relativeTime(DateTime time) {
  final diff = DateTime.now().difference(time);
  if (diff.inMinutes < 1) return zh('刚刚');
  if (diff.inMinutes < 60) return zh('${diff.inMinutes} 分钟前');
  if (diff.inHours < 24) return zh('${diff.inHours} 小时前');
  if (diff.inDays < 30) return '${diff.inDays} 日前';
  return '${time.year}-${time.month.toString().padLeft(2, '0')}-${time.day.toString().padLeft(2, '0')}';
}

class _LoginCard extends StatelessWidget {
  const _LoginCard({
    required this.module,
    required this.store,
    required this.onSaved,
  });
  final SourceModule module;
  final LocalStore store;
  final VoidCallback onSaved;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final auth = module.effectiveAuth!;
    final repository = AppScope.of(context).repository;
    final savedAt = store.loginSavedAt(module.id);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: colors.primaryContainer,
              foregroundColor: colors.onPrimaryContainer,
              child: Icon(
                auth.isQr
                    ? Icons.qr_code_scanner_rounded
                    : auth.isCaptcha
                    ? Icons.qr_code_2_rounded
                    : auth.isForm
                    ? Icons.key_rounded
                    : Icons.login_rounded,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FutureBuilder<bool?>(
                future: LibraryLogin.loggedInOrNull(repository, module.id),
                builder: (context, snapshot) {
                  final loggedIn = snapshot.data;
                  // 狀態優先序：模組確認已登入 > 本機保存過登入狀態
                  // （模組查唔到/回未登入時誠實顯示保存時間）> 未登入
                  // > 未知。掣喺已登入/已保存時變「重新登入」。
                  final done = loggedIn == true || savedAt != null;
                  final state = loggedIn == true
                      ? '已登入'
                      : savedAt != null
                      ? zh('已保存登录状态 · ${_relativeTime(savedAt)}')
                      : loggedIn == false
                      ? zh('未登录')
                      : zh('登录状态未知');
                  Widget? button;
                  if (auth.isCaptcha) {
                    button = captchaAccountAvailable(module.id)
                        ? CaptchaAccountButton(
                            source: module.id,
                            label: auth.entryLabel,
                          )
                        : null;
                  } else if (auth.isQr) {
                    button = QrAuthButton(
                      source: module.id,
                      label: done ? '重新登入' : auth.entryLabel,
                      onSaved: () {
                        LibraryLogin.invalidate(module.id);
                        onSaved();
                      },
                    );
                  } else if (auth.isForm) {
                    button = ModuleFormLoginButton(
                      source: module.id,
                      label: done ? '重新登入' : auth.entryLabel,
                      onSaved: () {
                        LibraryLogin.invalidate(module.id);
                        onSaved();
                      },
                    );
                  } else if (auth.isBrowser && WebViewBridge.supported) {
                    button = BrowserAuthButton(
                      source: module.id,
                      label: done ? '重新登入' : auth.entryLabel,
                      onSaved: () {
                        LibraryLogin.invalidate(module.id);
                        onSaved();
                      },
                    );
                  }
                  return Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              zh('${module.displayName} 登入'),
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              zh('${_authTypeLabel(module)} · $state'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: done
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (button != null) button,
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 背景自動驗證狀態行（+210）：等用戶知背景做緊咩，唔好完全無聲無息。
/// 驗證緊邊個／今次靜默通過咗幾個／邊幾個要人手驗，一行講晒；
/// 關咗開關就講明已關閉。實例未建立（AppShell 未起）就唔顯示。
class _BackgroundVerifyStatus extends StatelessWidget {
  const _BackgroundVerifyStatus({required this.store});
  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    final verifier = BackgroundVerifier.instance;
    if (verifier == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: verifier,
      builder: (context, _) {
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        final String text;
        Color? color;
        if (verifier.running) {
          text = zh('背景驗證緊 ${verifier.currentName}…');
          color = colors.primary;
        } else if (verifier.needsInteraction.isNotEmpty) {
          text = zh('${verifier.needsInteraction.length} 個要手動完成驗證（下面已標示）');
          color = colors.error;
        } else if (verifier.silentVerified.isNotEmpty) {
          text = zh('背景已靜默通過 ${verifier.silentVerified.length} 個');
          color = colors.primary;
        } else if (!store.backgroundAutoVerify) {
          text = zh('背景自動驗證已關閉（設定 › 代理可以再開）');
        } else {
          text = zh('背景自動驗證已開啟，開模組嗰陣自動驗');
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(color: color),
          ),
        );
      },
    );
  }
}

class _VerifyCard extends StatelessWidget {
  const _VerifyCard({
    required this.module,
    required this.store,
    this.enabled = true,
  });
  final SourceModule module;
  final LocalStore store;

  /// 一鍵驗證排隊期間停用逐卡驗證掣，避免兩邊同時開驗證頁。
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    // 背景驗證狀態會變（邊個要人手驗）：聽住 verifier 實例即時刷新
    // 卡片標示；實例未建立就聽 store（本身已經會因 markVerified 刷新）。
    final verifier = BackgroundVerifier.instance;
    return ListenableBuilder(
      listenable: verifier ?? store,
      builder: (context, _) => _card(context, verifier),
    );
  }

  Widget _card(BuildContext context, BackgroundVerifier? verifier) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final verifiedAt = store.verifiedAt(module.id);
    // 背景驗證明確話呢個要人手撳（有挑戰跡象、無頭攞唔到 clearance）：
    // 標示出嚟，等用戶知淨係呢幾個要撳，唔係成隊都要人手驗。
    final needsInteraction =
        verifier?.needsInteraction.contains(module.id) ?? false;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: needsInteraction
                  ? colors.errorContainer
                  : colors.primaryContainer,
              foregroundColor: needsInteraction
                  ? colors.onErrorContainer
                  : colors.onPrimaryContainer,
              child: const Icon(Icons.public_rounded),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    zh('${module.displayName} 驗證'),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    zh(
                      needsInteraction
                          ? '需要手動完成人機驗證（背景驗證過唔到）'
                          : verifiedAt != null
                          ? '已驗證 · ${_relativeTime(verifiedAt)}'
                          : '瀏覽器驗證（載入頁面前通過站方檢查）',
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: needsInteraction
                          ? colors.error
                          : verifiedAt != null
                          ? colors.primary
                          : colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: !enabled
                  ? null
                  : () async {
                      final repository = AppScope.of(context).repository;
                      try {
                        final ok = await repository.verifySource(module.id);
                        if (ok) {
                          store.markVerified(module.id);
                          BackgroundVerifier.instance?.clearNeedsInteraction(
                            module.id,
                          );
                        }
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(zh(ok ? '瀏覽器驗證完成' : '驗證未完成')),
                            ),
                          );
                        }
                      } catch (failure) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(zh('$failure'))),
                          );
                        }
                      }
                    },
              icon: const Icon(Icons.public_rounded),
              label: Text(
                zh(
                  needsInteraction
                      ? '去驗證'
                      : verifiedAt != null
                      ? '重新驗證'
                      : '去驗證',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../sync_engine.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../redeem_dialog.dart';
import '../trial_prompts.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';

/// 帳號同步頁（+160 簡化版）：未登入只顯示登入/註冊表單（連
/// 「忘記密碼」重設表單）；已登入顯示帳號卡（用戶名＋贊助狀態＋
/// 試用期剩餘日數）、同步卡同登出。配對碼、設定碼、設定登入密碼
/// 同伺服器地址編輯已全部移除。試用期內顯示「試用期剩餘 X 天」，
/// 到期後唔顯示；試用提示（註冊成功 / 到期 / 剩 1 日）見
/// trial_prompts.dart。
class SyncAccountView extends StatelessWidget {
  const SyncAccountView({super.key, required this.store});
  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    final engine = AppScope.of(context).syncEngine;
    if (engine == null) {
      return SettingsTile(title: '账号同步', subtitle: '同步引擎未就绪，请重启应用');
    }
    return ListenableBuilder(
      listenable: Listenable.merge([store, engine]),
      builder: (context, _) => engine.paired
          ? _LoggedIn(engine: engine, store: store)
          : _LoginForm(engine: engine),
    );
  }
}

String _formatTime(int ms) {
  if (ms <= 0) return '从未';
  final time = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} '
      '${two(time.hour)}:${two(time.minute)}';
}

/// 未登入：用戶名＋密碼＋登入/創建帳號，錯誤 inline 顯示。
/// 「忘記密碼」切換去重設表單（用戶名＋重設碼＋新密碼）。
class _LoginForm extends StatefulWidget {
  const _LoginForm({required this.engine});
  final SyncEngine engine;

  @override
  State<_LoginForm> createState() => _LoginFormState();
}

class _LoginFormState extends State<_LoginForm> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _resetCodeController = TextEditingController();
  final _newPasswordController = TextEditingController();
  String? _busyAction; // 'login' / 'register' / 'reset'
  String? _error;
  bool _resetMode = false;

  bool get _busy => _busyAction != null;

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    _resetCodeController.dispose();
    _newPasswordController.dispose();
    super.dispose();
  }

  Future<void> _submit({required bool register}) async {
    if (_busy) return;
    setState(() {
      _busyAction = register ? 'register' : 'login';
      _error = null;
    });
    try {
      if (register) {
        await widget.engine.register(
          _usernameController.text,
          _passwordController.text,
        );
      } else {
        await widget.engine.login(
          _usernameController.text,
          _passwordController.text,
        );
      }
      // 成功後 store 通知會令上層切換去已登入畫面，呢度唔使再做野。
    } catch (failure) {
      if (mounted) {
        setState(() {
          _busyAction = null;
          _error = failure is StateError ? failure.message : '$failure';
        });
      }
    }
  }

  Future<void> _submitReset() async {
    if (_busy) return;
    setState(() {
      _busyAction = 'reset';
      _error = null;
    });
    try {
      await widget.engine.resetPassword(
        _usernameController.text,
        _resetCodeController.text,
        _newPasswordController.text,
      );
      // 成功後同登入一樣，上層自動切換去已登入畫面。
    } catch (failure) {
      if (mounted) {
        setState(() {
          _busyAction = null;
          _error = failure is StateError ? failure.message : '$failure';
        });
      }
    }
  }

  Widget _actionButton({required bool register, required String label}) {
    final busy = _busyAction == (register ? 'register' : 'login');
    final child = busy
        ? const SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Text(zh(label));
    final onPressed = _busy ? null : () => _submit(register: register);
    return FocusRing(
      radius: 20,
      child: register
          ? OutlinedButton(onPressed: onPressed, child: child)
          : FilledButton(onPressed: onPressed, child: child),
    );
  }

  Widget _errorText(BuildContext context) => Text(
    zh(_error!),
    style: TextStyle(color: Theme.of(context).colorScheme.error),
  );

  @override
  Widget build(BuildContext context) =>
      _resetMode ? _buildResetForm(context) : _buildLoginForm(context);

  Widget _buildLoginForm(BuildContext context) => GroupCard(
    children: [
      Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            FormTextField(
              controller: _usernameController,
              autofocus: true,
              enabled: !_busy,
              maxLength: 32,
              decoration: InputDecoration(
                labelText: zh('用戶名'),
                border: const OutlineInputBorder(),
              ),
            ),
            FormTextField(
              controller: _passwordController,
              enabled: !_busy,
              obscure: true,
              maxLength: 128,
              onSubmitted: (_) => _submit(register: false),
              decoration: InputDecoration(
                labelText: zh('密碼'),
                helperText: zh('至少 8 位，包含大小寫字母及數字'),
                border: const OutlineInputBorder(),
              ),
            ),
            if (_error != null) _errorText(context),
            _actionButton(register: false, label: '登入'),
            _actionButton(register: true, label: zh('创建账号')),
            FocusRing(
              radius: 20,
              child: TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _resetMode = true;
                        _error = null;
                      }),
                child: Text(zh('忘記密碼')),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _buildResetForm(BuildContext context) => GroupCard(
    children: [
      Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            FormTextField(
              controller: _usernameController,
              autofocus: true,
              enabled: !_busy,
              maxLength: 32,
              decoration: InputDecoration(
                labelText: zh('用戶名'),
                border: const OutlineInputBorder(),
              ),
            ),
            FormTextField(
              controller: _resetCodeController,
              enabled: !_busy,
              maxLength: 8,
              decoration: InputDecoration(
                labelText: zh('重設碼'),
                helperText: zh('已贊助用戶可在 Telegram bot 使用 /reset 自助取得重設碼'),
                border: const OutlineInputBorder(),
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _busy ? null : () => openSponsorBot(context),
                icon: const Icon(Icons.telegram, size: 18),
                label: Text(zh('Telegram 贊助/找回密碼')),
              ),
            ),
            FormTextField(
              controller: _newPasswordController,
              enabled: !_busy,
              obscure: true,
              maxLength: 128,
              onSubmitted: (_) => _submitReset(),
              decoration: InputDecoration(
                labelText: zh('新密碼'),
                helperText: zh('至少 8 位，包含大小寫字母及數字'),
                border: const OutlineInputBorder(),
              ),
            ),
            if (_error != null) _errorText(context),
            FocusRing(
              radius: 20,
              child: FilledButton(
                onPressed: _busy ? null : _submitReset,
                child: _busyAction == 'reset'
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(zh('重設密碼')),
              ),
            ),
            FocusRing(
              radius: 20,
              child: TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _resetMode = false;
                        _error = null;
                      }),
                child: Text(zh('返回登入')),
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

/// 已登入：帳號卡＋同步卡＋登出。首次顯示時彈試用提示：
/// 啱啱註冊成功、伺服器派咗試用就話俾用戶聽有幾多日試用；
/// 試用到期 / 剩 1 日就彈對應提示（各只彈一次，見 trial_prompts.dart）。
class _LoggedIn extends StatefulWidget {
  const _LoggedIn({required this.engine, required this.store});
  final SyncEngine engine;
  final LocalStore store;

  @override
  State<_LoggedIn> createState() => _LoggedInState();
}

class _LoggedInState extends State<_LoggedIn> {
  @override
  void initState() {
    super.initState();
    // 用 post-frame，唔阻畫面本身顯示；build 入面唔做 side effect。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.engine.consumeJustRegistered()) {
        unawaited(
          showTrialWelcomeDialog(
            context,
            widget.store,
            refreshEntitlements: widget.engine.refreshEntitlements,
          ),
        );
      }
      unawaited(maybeShowTrialPrompts(context, widget.store));
    });
  }

  @override
  Widget build(BuildContext context) {
    final engine = widget.engine;
    final store = widget.store;
    final state = engine.state;
    final trial = state.trialStatus;
    final counts = store.syncCounts();
    final username = state.username.isEmpty ? zh('同步账号') : state.username;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        GroupCard(
          children: [
            SettingsTile(
              icon: Icons.person_rounded,
              title: username,
              subtitle: state.showsSponsored ? zh('赞助状态：已赞助') : zh('赞助状态：未赞助'),
            ),
            // 試用期內顯示剩餘日數（經 SettingsTile 內部 zh() 跟繁簡）；
            // 到期後 / 冇試用資料唔顯示。
            if (trial.active)
              SettingsTile(
                icon: Icons.access_time_rounded,
                title: '试用期',
                subtitle: '试用期剩余 ${trial.daysLeft} 天',
              ),
            if (state.showRedeemEntry)
              SettingsTile(
                title: zh('输入赞助码'),
                subtitle: zh('兑换后此账号在所有装置上都可解锁限制级站源'),
                trailing: const Icon(Icons.card_giftcard_rounded),
                onTap: () => _redeem(context),
              ),
            // TG bot 連結永遠顯示：未贊助用戶用嚟贊助攞碼，已贊助
            // 用戶要用 bot 嘅 /reset 自助重設密碼，唔可以贊助後收埋。
            SettingsTile(
              icon: Icons.telegram,
              title: zh('Telegram 赞助/找回密码'),
              subtitle: state.showsSponsored
                  ? zh('忘记密码可在 bot 使用 /reset 自助重设')
                  : zh('在 Telegram 赞助后即时取得赞助码'),
              onTap: () => openSponsorBot(context),
            ),
          ],
        ),
        // 同步卡只顯示資訊：同步內容計數同上次同步時間。同步一律
        // 自動（登入/啟動/回到前台/本地修改），冇手動掣、冇開關。
        GroupCard(
          children: [
            SettingsTile(
              title: '同步内容',
              subtitle:
                  '追剧 ${counts['tracking']} · 收藏 ${counts['favorites']} · '
                  '历史 ${counts['history']} · 设置 ${counts['settings']} · '
                  '模块 ${counts['modules']}',
            ),
            SettingsTile(
              title: '上次同步',
              subtitle: engine.busy ? '正在同步…' : _formatTime(state.lastSyncAt),
              trailing: engine.busy
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
            ),
            if (engine.authFailed)
              SettingsTile(
                title: '登入已失效',
                subtitle: zh('服务器不接受目前登录，请登出后重新登录'),
                trailing: Icon(
                  Icons.error_outline_rounded,
                  color: Theme.of(context).colorScheme.error,
                ),
              )
            else if (state.lastError.isNotEmpty)
              SettingsTile(
                title: '上次同步失败',
                subtitle: state.lastError,
                trailing: Icon(
                  Icons.warning_amber_rounded,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
          ],
        ),
        GroupCard(
          children: [
            SettingsTile(
              title: '登出',
              subtitle: zh('只清除登录状态，本机资料保留'),
              trailing: const Icon(Icons.logout_rounded),
              onTap: () => _logout(context),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _redeem(BuildContext context) async {
    final unlocked = await showRedeemDialog(context, widget.store);
    if (!unlocked) return;
    await widget.engine.refreshEntitlements();
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(zh('已解鎖限制級站源'))));
    }
  }

  Future<void> _logout(BuildContext context) async {
    final accepted = await showDialog<bool>(
      context: context,
      // 必須用 dialog 自己嘅 context pop：頁面喺分頁嘅巢狀 Navigator
      // 入面，用頁面 context pop 只會 pop 巢狀 Navigator 嘅路由，
      // dialog（喺 root Navigator）唔會關。
      builder: (dialog) => AlertDialog(
        title: Text(zh('登出？')),
        content: Text(zh('登出後本機資料保留，但不再與其他裝置同步。')),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(zh('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(zh('登出')),
            ),
          ),
        ],
      ),
    );
    if (accepted == true) await widget.engine.logout();
  }
}

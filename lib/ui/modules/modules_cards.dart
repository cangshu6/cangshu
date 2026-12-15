part of 'modules_page.dart';

class _ModuleCard extends StatelessWidget {
  const _ModuleCard({
    required this.name,
    required this.adult,
    required this.version,
    required this.id,
    required this.body,
    this.locked = false,
    this.bundled = false,
    this.trailing,
    this.leading = const [],
    this.actions = const [],
    this.onTap,
  });
  final String name;
  final bool adult;
  final bool locked;
  final bool bundled;
  final String version;
  final String id;
  final List<Widget> body;
  final Widget? trailing;
  final List<Widget> leading;
  final List<Widget> actions;
  final VoidCallback? onTap;

  void _reveal(BuildContext context) {
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      box.showOnScreen(rect: (Offset.zero & box.size).inflate(16));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final television = AppScope.of(context).television;
    final meta = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.35,
    );
    final footer = leading.isNotEmpty || actions.isNotEmpty;
    final bottom = footer ? 10.0 : 14.0;
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DefaultTextStyle.merge(
          style: theme.textTheme.titleMedium?.copyWith(fontSize: 18),
          child: _ModuleTitle(
            zh(name),
            adult: adult,
            locked: locked,
            bundled: bundled,
          ),
        ),
        const SizedBox(height: 2),
        Text(zh('版本：${version.isEmpty ? '未标注' : version}'), style: meta),
        Text(zh('标识：$id'), style: meta),
        if (body.isNotEmpty) ...[const SizedBox(height: 6), ...body],
      ],
    );
    final header = television
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _televisionDetails(details, bottom)),
              if (trailing case final trailing?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 14, 12, 0),
                  child: trailing,
                ),
            ],
          )
        : Padding(
            padding: EdgeInsets.fromLTRB(18, 14, 12, bottom),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: details),
                ?trailing,
              ],
            ),
          );
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (focused && television) _reveal(context);
      },
      child: GroupCard(
        children: [
          InkWell(
            onTap: television ? null : onTap,
            child: Column(
              children: [
                header,
                if (footer) ...[
                  Divider(
                    height: 1,
                    indent: 18,
                    endIndent: 18,
                    color: theme.colorScheme.outlineVariant.withValues(
                      alpha: 0.6,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                    child: Row(
                      spacing: 8,
                      children: [...leading, const Spacer(), ...actions],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _televisionDetails(Widget details, double bottom) {
    final padded = Padding(
      padding: EdgeInsets.fromLTRB(18, 14, 12, bottom),
      child: details,
    );
    final tap = onTap;
    if (tap == null) return padded;
    return TileFocus(
      builder: (focusNode) =>
          InkWell(focusNode: focusNode, onTap: tap, child: padded),
    );
  }
}

ButtonStyle _cardButton(ColorScheme colors, {bool primary = false}) =>
    FilledButton.styleFrom(
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      backgroundColor: primary ? colors.primaryContainer : null,
      foregroundColor: primary ? colors.onPrimaryContainer : null,
    );

/// 按模組 manifest auth 申報決定登入入口：browser/form/captcha/qr
/// 各出對應掣；冇申報行舊模組 fallback（見 effectiveAuth）。
/// 冇 account 能力或冇登入方式時回 null（唔出入口）。
Widget? _loginEntry(
  SourceModule module, {
  ButtonStyle? style,
  VoidCallback? onSaved,
}) {
  final auth = module.effectiveAuth;
  if (auth == null || !module.capabilities.contains('account')) return null;
  if (auth.isCaptcha) {
    return captchaAccountAvailable(module.id)
        ? CaptchaAccountButton(
            source: module.id,
            style: style,
            label: auth.entryLabel,
          )
        : null;
  }
  if (auth.isQr) {
    return QrAuthButton(
      source: module.id,
      style: style,
      label: auth.entryLabel,
      onSaved: onSaved,
    );
  }
  if (auth.isForm) {
    return ModuleFormLoginButton(
      source: module.id,
      style: style,
      label: auth.entryLabel,
      onSaved: onSaved,
    );
  }
  if (auth.isBrowser && WebViewBridge.supported) {
    return BrowserAuthButton(
      source: module.id,
      style: style,
      label: auth.entryLabel,
      onSaved: onSaved,
    );
  }
  return null;
}

/// 模組申報 browserFetch 時的「瀏覽器驗證」入口：主動行一次
/// verifySource 自愈流程，唔使等攞頁錯誤先觸發。
class _BrowserVerifyButton extends StatelessWidget {
  const _BrowserVerifyButton({required this.source});

  final String source;

  @override
  Widget build(BuildContext context) {
    return FocusRing(
      radius: 20,
      child: FilledButton.tonalIcon(
        onPressed: () async {
          final repository = AppScope.of(context).repository;
          try {
            final ok = await repository.verifySource(source);
            if (ok) AppScope.of(context).store?.markVerified(source);
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(zh(ok ? '浏览器验证完成' : '验证未完成'))),
              );
            }
          } catch (failure) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(zh('$failure'))));
            }
          }
        },
        icon: const Icon(Icons.public_rounded),
        label: Text(zh('浏览器验证')),
      ),
    );
  }
}

class _InstalledCard extends StatelessWidget {
  const _InstalledCard({
    required this.module,
    this.health,
    required this.update,
    required this.enabled,
    required this.onToggle,
    required this.store,
    required this.onDetails,
    required this.onUpdate,
    required this.onUninstall,
    this.onLibrarySync,
    this.batchMode = false,
    this.selected = false,
    this.onSelectToggle,
  });
  final SourceModule module;
  final (bool, int)? health;
  final LocalStore store;
  final ModuleIndexEntry? update;
  final bool enabled;
  final ValueChanged<bool>? onToggle;
  final VoidCallback onDetails;
  final VoidCallback? onUpdate;
  final VoidCallback? onUninstall;
  final VoidCallback? onLibrarySync;

  /// 批量模式：開關掣換做 checkbox，撳行切換選取，唔出單個操作掣。
  final bool batchMode;
  final bool selected;
  final VoidCallback? onSelectToggle;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    final card = _ModuleCard(
      name: module.displayName,
      adult: module.adult,
      bundled: module.bundled,
      version: module.version,
      id: module.id,
      body: [
        if (health != null || store.sourceLatency.containsKey(module.id))
          Align(
            alignment: Alignment.centerLeft,
            child: Builder(
              builder: (context) {
                final ok = health?.$1 ?? true;
                final ms = health?.$2 ?? store.sourceLatency[module.id]!;
                final color = !ok
                    ? colors.error
                    : ms < 600
                    ? colors.primary
                    : Colors.amber.shade700;
                return DecoratedBox(
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: color.withValues(alpha: 0.42),
                      width: 0.8,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 2,
                    ),
                    child: Text(
                      zh(ok ? '健康 · ${ms}ms' : '无响应 · ${ms}ms'),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: color,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        if (module.error.isNotEmpty)
          Text(
            zh(
              displayModuleError(
                module.error,
                loggedIn: store.syncState.paired,
                adultUnlocked: store.syncState.adultUnlocked,
              ),
            ),
            style: TextStyle(color: colors.error),
          ),
        // fix26 第 12 樣：未贊助時所有非免費模組出贊助標示，
        // 唔淨限制級（非限制級非免費模組冇加密錯誤，之前
        // 冇標示）。錯誤文案已經係呢句就唔重複出。
        if (moduleNeedsSponsorLabel(
              adultUnlocked: store.syncState.adultUnlocked,
              isFreeModule: StoreGate.isFreeModuleId(
                module.id,
                store.syncState.freeModuleIds,
              ),
            ) &&
            displayModuleError(
                  module.error,
                  loggedIn: store.syncState.paired,
                  adultUnlocked: store.syncState.adultUnlocked,
                ) !=
                zh('需要赞助才可以使用'))
          Text(zh('需要赞助才可以使用'), style: TextStyle(color: colors.error)),
        if (module.error.isEmpty) ...[
          if (module.description.isNotEmpty) Text(zh(module.description)),
          if (update case final update?)
            Text(
              zh('可更新到 ${update.version}'),
              style: TextStyle(color: colors.primary),
            ),
        ],
      ],
      trailing: batchMode
          ? Checkbox(value: selected, onChanged: (_) => onSelectToggle?.call())
          : television
          ? null
          : FocusRing(
              radius: 20,
              child: Switch(value: enabled, onChanged: onToggle),
            ),
      onTap: batchMode ? onSelectToggle : onDetails,
      // 登入/瀏覽器驗證已搬去「登入與驗證」hub，卡片唔再出呢兩個掣
      // （慳位，卸載掣唔再俾擠走）；詳情頁同 hub 照用 _loginEntry。
      leading: [
        if (!batchMode && !television && module.settings.isNotEmpty)
          ModuleSettingsButton(
            source: module.id,
            store: store,
            style: _cardButton(colors),
          ),
      ],
      actions: batchMode || television
          ? const []
          : [
              FocusRing(
                radius: 20,
                child: IconButton.filledTonal(
                  visualDensity: VisualDensity.compact,
                  tooltip: zh(
                    store.pinnedSources.contains(module.id)
                        ? '取消置顶'
                        : '置顶到源栏最前',
                  ),
                  onPressed: () async {
                    final pinned = [...store.pinnedSources];
                    if (pinned.contains(module.id)) {
                      pinned.remove(module.id);
                    } else {
                      pinned.insert(0, module.id);
                    }
                    await saveSetting(
                      context,
                      () => store.setPinnedSources(pinned),
                    );
                  },
                  icon: Icon(
                    store.pinnedSources.contains(module.id)
                        ? Icons.push_pin_rounded
                        : Icons.push_pin_outlined,
                  ),
                ),
              ),
              FocusRing(
                radius: 20,
                child: IconButton.filledTonal(
                  visualDensity: VisualDensity.compact,
                  tooltip: zh(
                    store.collapsedSources.contains(module.id)
                        ? '取消收起'
                        : '收起（探索不显示，搜索仍可选）',
                  ),
                  onPressed: () async {
                    final collapsed = [...store.collapsedSources];
                    if (collapsed.contains(module.id)) {
                      collapsed.remove(module.id);
                    } else {
                      collapsed.add(module.id);
                    }
                    await saveSetting(
                      context,
                      () => store.setCollapsedSources(collapsed),
                    );
                  },
                  icon: Icon(
                    store.collapsedSources.contains(module.id)
                        ? Icons.visibility_off_rounded
                        : Icons.visibility_outlined,
                  ),
                ),
              ),
              if (update != null) ...[
                FocusRing(
                  radius: 20,
                  child: FilledButton.tonalIcon(
                    style: _cardButton(colors, primary: true),
                    onPressed: onUpdate,
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: Text(zh('更新')),
                  ),
                ),
                // 內置模組唔出卸載掣，只可以停用（開關掣）。
                if (!module.bundled)
                  FocusRing(
                    radius: 20,
                    child: IconButton.filledTonal(
                      visualDensity: VisualDensity.compact,
                      tooltip: zh('卸载'),
                      onPressed: onUninstall,
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  ),
              ] else if (!module.bundled)
                FocusRing(
                  radius: 20,
                  child: FilledButton.tonalIcon(
                    style: _cardButton(colors),
                    onPressed: onUninstall,
                    icon: const Icon(Icons.delete_outline_rounded),
                    label: Text(zh('卸载')),
                  ),
                ),
            ],
    );
    return television && !enabled ? Opacity(opacity: 0.4, child: card) : card;
  }
}

class _IndexCard extends StatelessWidget {
  const _IndexCard({
    required this.entry,
    required this.records,
    required this.onInstall,
    this.installedVersion,
    this.installButtonKey,
  });
  final ModuleIndexEntry entry;
  final String? records;
  final VoidCallback? onInstall;

  /// 新手引導（+217）錨定第一個安裝掣用。
  final GlobalKey? installButtonKey;

  /// 內置 tab 專用：呢個內置模組已安裝時嘅實際版本（可能經商店
  /// 更新過，高過內置版本）；null 表示未安裝。
  final String? installedVersion;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final locked = entry.locked;
    final installed = installedVersion;
    return _ModuleCard(
      name: zhContent(entry.name),
      adult: entry.adult,
      bundled: entry.bundled,
      locked: locked,
      version: installed ?? entry.version,
      id: entry.id,
      body: [
        if (entry.description.isNotEmpty) Text(zh(entry.description)),
        if (installed != null)
          Text(
            zh('已安装（内置模块，可在已安装页停用）'),
            style: TextStyle(color: colors.primary),
          ),
        if (locked)
          Text(zh('需要贊助碼解鎖後才可下載'), style: TextStyle(color: colors.error)),
        if (records != null)
          Text(zh('待恢复：$records'), style: TextStyle(color: colors.primary)),
      ],
      onTap: locked && installed == null ? onInstall : null,
      trailing: installed != null
          ? FocusRing(
              radius: 20,
              child: FilledButton.tonalIcon(
                style: _cardButton(colors),
                onPressed: null,
                icon: const Icon(Icons.check_rounded),
                label: Text(zh('已安装')),
              ),
            )
          : FocusRing(
              radius: 20,
              child: FilledButton.tonalIcon(
                key: installButtonKey,
                style: _cardButton(colors, primary: true),
                onPressed: onInstall,
                icon: Icon(
                  locked ? Icons.lock_rounded : Icons.download_rounded,
                ),
                label: Text(zh(locked ? '解鎖' : '安装')),
              ),
            ),
    );
  }
}

class _ModuleTitle extends StatelessWidget {
  const _ModuleTitle(
    this.text, {
    required this.adult,
    this.locked = false,
    this.bundled = false,
  });
  final String text;
  final bool adult;
  final bool locked;
  final bool bundled;

  @override
  Widget build(BuildContext context) {
    if (!adult && !locked && !bundled) return Text(text);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      spacing: 8,
      children: [
        Flexible(child: Text(text)),
        if (bundled)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: colors.secondaryContainer,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              zh('内置'),
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSecondaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        if (adult)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: colors.errorContainer,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              zh('限制级'),
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onErrorContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        if (locked)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: colors.secondaryContainer,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 2,
              children: [
                Icon(
                  Icons.lock_rounded,
                  size: 12,
                  color: colors.onSecondaryContainer,
                ),
                Text(
                  zh('未解鎖'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSecondaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

List<(String, String, int)> _moduleFacts(
  SourceModule module, {
  required bool install,
}) {
  final version = module.version.isEmpty ? '未标注' : module.version;
  return [
    (
      zh('版本'),
      install && module.installed
          ? zh(
              '${module.previous.isEmpty ? '未标注' : module.previous} → $version',
            )
          : zh(version),
      1,
    ),
    (zh('标识'), module.id, 1),
    (zh('内容分级'), zh(module.adult ? '限制级' : '非限制级'), 1),
    (zh('可访问的域名'), module.hosts.isEmpty ? zh('无') : module.hosts.join('\n'), 1),
    (
      zh('提供的功能'),
      zh(
        [
          '目录、详情和播放',
          for (final name in module.capabilities)
            moduleCapabilityNames[name] ?? name,
        ].join('、'),
      ),
      2,
    ),
  ];
}

class _ModuleFact extends StatelessWidget {
  const _ModuleFact(this.title, this.body);
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(title, style: Theme.of(context).textTheme.labelLarge),
        Text(body),
      ],
    ),
  );
}

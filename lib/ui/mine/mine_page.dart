import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../download_converter.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../downloads/downloads_page.dart';
import '../modules/auth_hub_page.dart';
import '../modules/modules_page.dart';
import '../shell/app_shell.dart';
import '../settings/settings_page.dart';
import '../widgets/focus_ring.dart';
import '../widgets/glass.dart';
import '../widgets/adaptive_page_scaffold.dart';

class MinePage extends StatelessWidget {
  const MinePage({
    super.key,
    required this.store,
    required this.downloads,
    required this.converter,
    required this.merges,
    required this.entryFocus,
    required this.onExitUp,
    this.onBackToLobby,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;
  final FocusNode entryFocus;
  final VoidCallback onExitUp;

  /// 四合一大厅模式：非空时在条目最前显示「返回大厅」。
  final VoidCallback? onBackToLobby;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) => switch (AppScope.formFactorOf(context)) {
      FormFactor.phone => _phone(context),
      FormFactor.pad || FormFactor.window => _wide(context),
      FormFactor.television => Scaffold(
        body: SafeArea(bottom: false, child: _television(context)),
      ),
    },
  );

  void _openDownloads(BuildContext context) => openPage<void>(
    context,
    (_) => DownloadsPage(
      store: store,
      downloads: downloads,
      converter: converter,
      merges: merges,
    ),
  );

  void _openModules(BuildContext context) =>
      openPage<void>(context, (_) => ModulesPage(store: store));

  void _openSettings(BuildContext context) =>
      openPage<void>(context, (_) => SettingsPage(store: store));

  Widget _entries(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      if (onBackToLobby != null)
        _Entry(
          icon: Icons.grid_view_rounded,
          title: '返回大厅',
          onTap: onBackToLobby!,
        ),
      if (store.canDownload)
        _Entry(
          icon: Icons.download_rounded,
          title: '下载',
          onTap: () => _openDownloads(context),
        ),
      _Entry(
        icon: Icons.extension_outlined,
        title: '模块',
        onTap: () => _openModules(context),
      ),
      _Entry(
        icon: Icons.key_outlined,
        title: zh('登录与验证'),
        onTap: () =>
            openPage<void>(context, (_) => AuthHubPage(store: store)),
      ),
      _Entry(
        icon: Icons.settings_outlined,
        title: '设置',
        onTap: () => _openSettings(context),
      ),
    ],
  );

  Widget _phone(BuildContext context) => AdaptivePageScaffold(
    title: '我的',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 14,
      children: [_entries(context)],
    ),
  );

  Widget _wide(BuildContext context) {
    final items = <Widget>[
      if (onBackToLobby != null)
        _Entry(
          icon: Icons.grid_view_rounded,
          title: '返回大厅',
          onTap: onBackToLobby!,
        ),
      if (store.canDownload)
        _Entry(
          icon: Icons.download_rounded,
          title: '下载',
          onTap: () => _openDownloads(context),
        ),
      _Entry(
        icon: Icons.extension_outlined,
        title: '模块',
        onTap: () => _openModules(context),
      ),
      _Entry(
        icon: Icons.key_outlined,
        title: zh('登录与验证'),
        onTap: () =>
            openPage<void>(context, (_) => AuthHubPage(store: store)),
      ),
      _Entry(
        icon: Icons.settings_outlined,
        title: '设置',
        onTap: () => _openSettings(context),
      ),
    ];
    return AdaptivePageScaffold(
      title: '我的',
      maxWideWidth: 680,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: items.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              mainAxisExtent: 58,
            ),
            itemBuilder: (_, index) => items[index],
          ),
        ],
      ),
    );
  }

  Widget _television(BuildContext context) {
    const padding = EdgeInsets.fromLTRB(
      televisionInset,
      14,
      televisionInset,
      27,
    );
    final page = SingleChildScrollView(
      padding: padding,
      child: Row(
        spacing: 20,
        children: [
          if (onBackToLobby != null)
            Expanded(
              child: _TelevisionEntry(
                icon: Icons.grid_view_rounded,
                title: '返回大厅',
                subtitle: '回到影视 / 漫画 / 音乐 / 小说大厅',
                onTap: onBackToLobby!,
              ),
            ),
          Expanded(
            child: _TelevisionEntry(
              icon: Icons.extension_outlined,
              primary: true,
              focusNode: entryFocus,
              title: '模块',
              subtitle: '安装与管理站源模块',
              onTap: () => _openModules(context),
            ),
          ),
          Expanded(
            child: _TelevisionEntry(
              icon: Icons.settings_outlined,
              title: '设置',
              subtitle: '外观、播放、站源与网络',
              onTap: () => _openSettings(context),
            ),
          ),
        ],
      ),
    );
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        if (event is KeyUpEvent ||
            event.logicalKey != LogicalKeyboardKey.arrowUp) {
          return KeyEventResult.ignored;
        }
        final moved = FocusManager.instance.primaryFocus?.focusInDirection(
          TraversalDirection.up,
        );
        if (moved != true) onExitUp();
        return KeyEventResult.handled;
      },
      child: page,
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({required this.icon, required this.title, required this.onTap});
  final IconData icon;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final card = InkWell(
      onTap: onTap,
      child: SizedBox(
        height: 54,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            spacing: 12,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: glassCellDecoration(
                  context,
                  selected: true,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Icon(icon, size: 18, color: colors.onPrimaryContainer),
              ),
              Expanded(
                child: Text(
                  zh(title),
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
    return FocusRing(
      radius: 16,
      child: GlassCard(borderRadius: BorderRadius.circular(16), child: card),
    );
  }
}

class _TelevisionEntry extends StatelessWidget {
  const _TelevisionEntry({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.primary = false,
    this.focusNode,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool primary;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: 20,
      scale: 1,
      child: GlassCard(
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          focusNode: focusNode,
          focusColor: Colors.transparent,
          onTap: onTap,
          child: SizedBox(
            height: 84,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                spacing: 16,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: primary
                          ? colors.primaryContainer
                          : colors.secondaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      icon,
                      size: primary ? 26 : 24,
                      color: primary
                          ? colors.onPrimaryContainer
                          : colors.onSecondaryContainer,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 2,
                      children: [
                        Text(
                          zh(title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          zh(subtitle),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}


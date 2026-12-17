import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../download_converter.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../javbus.dart';
import '../../local_store.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../downloads/downloads_page.dart';
import '../javbus/javbus_pages.dart' show javbusGateOpen;
import '../modules/auth_hub_page.dart';
import '../modules/module_health_page.dart';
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
    required this.onOpenTab,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;
  final FocusNode entryFocus;
  final VoidCallback onExitUp;

  /// 開收納 tab：交 shell 切換分頁（保留底部 bar／側欄），
  /// 唔好 push 全屏頁蓋走導航，否則 tab 根頁冇返回掣會卡死。
  final ValueChanged<AppTab> onOpenTab;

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

  Widget _userCard(BuildContext context) =>
      _SyncCard(store: store, onTap: () => openSyncAccount(context, store));

  void _openModules(BuildContext context) =>
      openPage<void>(context, (_) => ModulesPage(store: store));

  void _openModuleHealth(BuildContext context) =>
      openPage<void>(context, (_) => ModuleHealthPage(store: store));

  void _openSettings(BuildContext context) =>
      openPage<void>(context, (_) => SettingsPage(store: store));

  /// 被收納嘅底部 tab 入口行：賬號同步下面、下載上面；
  /// 本身唔可用（未登入影視庫／未贊助日本AV／綠色模式）唔出。
  List<Widget> _stowedEntries(BuildContext context) {
    final entries = <Widget>[];
    void add(
      StowableTab tab, {
      required bool available,
      required IconData icon,
      required String title,
      required VoidCallback onTap,
      int badge = 0,
    }) {
      if (tabStowedEntry(
        available: available,
        showInBar: store.tabBarShown(tab),
      )) {
        entries.add(
          _Entry(icon: icon, title: title, onTap: onTap, badge: badge),
        );
      }
    }

    add(
      StowableTab.maccms,
      available: store.syncState.paired,
      icon: Icons.video_library_outlined,
      title: '影视库',
      onTap: () => onOpenTab(AppTab.maccms),
    );
    add(
      StowableTab.live,
      available: true,
      icon: Icons.live_tv_outlined,
      title: '直播',
      onTap: () => onOpenTab(AppTab.live),
    );
    add(
      StowableTab.follow,
      available: true,
      icon: Icons.bookmark_border_rounded,
      title: '追剧',
      badge:
          store.follows
              .where((drama) => store.following(drama.id)?.hasUpdates ?? false)
              .length +
          (javbusGateOpen(store) ? actressNewCount(store.actressFollows) : 0),
      onTap: () => onOpenTab(AppTab.follow),
    );
    add(
      StowableTab.tmdb,
      available: store.syncState.sponsored,
      icon: Icons.movie_outlined,
      title: 'TMDB',
      onTap: () => onOpenTab(AppTab.tmdb),
    );
    add(
      StowableTab.javbus,
      available: javbusGateOpen(store),
      icon: Icons.local_movies_outlined,
      title: '日本AV',
      onTap: () => onOpenTab(AppTab.javbus),
    );
    return entries;
  }

  Widget _entries(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      ..._stowedEntries(context),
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
        icon: Icons.health_and_safety_outlined,
        title: '模块健康检查',
        onTap: () => _openModuleHealth(context),
      ),
      _Entry(
        icon: Icons.key_outlined,
        title: zh('登录与验证'),
        onTap: () => openPage<void>(context, (_) => AuthHubPage(store: store)),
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
      children: [_userCard(context), _entries(context)],
    ),
  );

  Widget _wide(BuildContext context) {
    final items = <Widget>[
      ..._stowedEntries(context),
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
        icon: Icons.health_and_safety_outlined,
        title: '模块健康检查',
        onTap: () => _openModuleHealth(context),
      ),
      _Entry(
        icon: Icons.key_outlined,
        title: zh('登录与验证'),
        onTap: () => openPage<void>(context, (_) => AuthHubPage(store: store)),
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
          _userCard(context),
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
    final stowed = _stowedEntries(context);
    final page = SingleChildScrollView(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          Row(
            spacing: 20,
            children: [
              Expanded(
                child: _TelevisionEntry(
                  icon: Icons.sync_rounded,
                  primary: true,
                  focusNode: entryFocus,
                  title: '账号同步',
                  subtitle: '多设备同步追剧与进度',
                  onTap: () => openSyncAccount(context, store),
                ),
              ),
              if (store.canDownload)
                Expanded(
                  child: _TelevisionEntry(
                    icon: Icons.download_rounded,
                    title: '下载',
                    subtitle: '查看与管理下载',
                    onTap: () => _openDownloads(context),
                  ),
                ),
              Expanded(
                child: _TelevisionEntry(
                  icon: Icons.extension_outlined,
                  title: '模块',
                  subtitle: '安装与管理站源模块',
                  onTap: () => _openModules(context),
                ),
              ),
              Expanded(
                child: _TelevisionEntry(
                  icon: Icons.health_and_safety_outlined,
                  title: '模块健康检查',
                  subtitle: '检测已安装模块是否正常',
                  onTap: () => _openModuleHealth(context),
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
          if (stowed.isNotEmpty)
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final entry in stowed) SizedBox(width: 320, child: entry),
              ],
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

class _SyncCard extends StatelessWidget {
  const _SyncCard({required this.store, required this.onTap});
  final LocalStore store;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final engine = AppScope.of(context).syncEngine;
    final paired = engine?.paired ?? false;
    final card = InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          spacing: 14,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.sync_rounded,
                size: 26,
                color: colors.onPrimaryContainer,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Text(
                    zh('账号同步'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    zh(paired ? '已登入 · 轻点查看同步状态' : '未登入 · 轻点登入或建立帳號'),
                    style: TextStyle(
                      fontSize: 13,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: colors.onSurfaceVariant),
          ],
        ),
      ),
    );
    return FocusRing(
      radius: 16,
      child: GlassCard(borderRadius: BorderRadius.circular(16), child: card),
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({
    required this.icon,
    required this.title,
    required this.onTap,
    this.badge = 0,
  });
  final IconData icon;
  final String title;
  final VoidCallback onTap;
  final int badge;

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
              if (badge > 0) Badge(label: Text(badge > 99 ? '99+' : '$badge')),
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

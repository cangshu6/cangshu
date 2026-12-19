import 'dart:async';

import 'package:flutter/material.dart';

import '../../follow_updater.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../explore/explore_page.dart';
import '../modules/auth_hub_page.dart';
import '../modules/modules_page.dart';
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../widgets/adaptive_page_scaffold.dart';
import '../widgets/drama_tile.dart';
import '../widgets/status_view.dart';

/// 仓鼠漫画子软件：大厅点「仓鼠漫画」进入，底部页签
/// 发现 / 书架 / 历史 / 我的，与影视子软件完全分开。
///
/// 源分离：发现页只列申報 comic 的已安装模块（ExplorePage 的
/// sourceScope 机制，scopeKey='comic' 独立保存选源）；影视发现页
/// 则排除 comic 源。模块导入入口分开（ModulesPage comicOnly），
/// 底层模块存储共用核心一份，按类型过滤显示，不串台。
/// 书架/历史复用收藏与观看记录池，按漫画过滤显示；更新提醒
/// 复用 FollowState（knownEpisodes/readEpisodes）与 FollowUpdater
/// 检查，打开漫画或切到书架时触发一轮。
class ComicAppPage extends StatefulWidget {
  const ComicAppPage({super.key, required this.store});

  final LocalStore store;

  @override
  State<ComicAppPage> createState() => _ComicAppPageState();
}

class _ComicAppPageState extends State<ComicAppPage> {
  var _tab = 0;
  var _updateCheckStarted = false;

  List<String> get _comicSourceIds => [
    for (final site in widget.store.sources)
      if (site.scope == 'comic' || (site.scope.isEmpty && site.comic)) site.id,
  ];

  int get _shelfUpdates => widget.store.favorites
      .where(isComicDrama)
      .where((drama) => widget.store.following(drama.id)?.hasUpdates ?? false)
      .length;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_updateCheckStarted) return;
    _updateCheckStarted = true;
    // 打开仓鼠漫画时检查一轮书架更新（FollowUpdater 内部按
    // recheck 间隔与上限控制，不会每次都全量请求）。
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkUpdates());
  }

  void _checkUpdates() {
    if (!mounted) return;
    final updater = FollowUpdater(
      AppScope.of(context).repository,
      widget.store,
      recheck: const Duration(hours: 1),
      limit: 20,
    );
    unawaited(updater.run().catchError((Object _) {}));
  }

  void _select(int index) {
    if (index == _tab) return;
    setState(() => _tab = index);
    if (index == 1) _checkUpdates();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.store,
        AppScope.of(context).repository.sourcesRevision,
      ]),
      builder: (context, _) {
        final updates = _shelfUpdates;
        return PopScope(
          canPop: _tab == 0,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _select(0);
          },
          child: Scaffold(
            body: IndexedStack(
              index: _tab,
              children: [
                _discover(context),
                _ComicShelfPage(store: widget.store),
                _ComicHistoryPage(store: widget.store),
                _ComicMinePage(store: widget.store),
              ],
            ),
            bottomNavigationBar: NavigationBar(
              selectedIndex: _tab,
              onDestinationSelected: _select,
              destinations: [
                NavigationDestination(
                  icon: const Icon(Icons.explore_outlined),
                  selectedIcon: const Icon(Icons.explore),
                  label: zh('发现'),
                ),
                NavigationDestination(
                  icon: Badge(
                    isLabelVisible: updates > 0,
                    label: Text('$updates'),
                    child: const Icon(Icons.bookmarks_outlined),
                  ),
                  selectedIcon: Badge(
                    isLabelVisible: updates > 0,
                    label: Text('$updates'),
                    child: const Icon(Icons.bookmarks_rounded),
                  ),
                  label: zh('书架'),
                ),
                NavigationDestination(
                  icon: const Icon(Icons.history_outlined),
                  selectedIcon: const Icon(Icons.history_rounded),
                  label: zh('历史'),
                ),
                NavigationDestination(
                  icon: const Icon(Icons.person_outline_rounded),
                  selectedIcon: const Icon(Icons.person_rounded),
                  label: zh('我的'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _discover(BuildContext context) {
    final ids = _comicSourceIds;
    if (ids.isEmpty) {
      return Scaffold(
        body: SafeArea(
          bottom: false,
          child: StatusView(
            title: '还没有漫画源',
            message: '在「我的 › 模块」里导入漫画模块后，这里就能看漫画了。',
            icon: Icons.auto_stories_rounded,
            action: '导入漫画源',
            onAction: () => openPage<void>(
              context,
              (_) => ModulesPage(store: widget.store, comicOnly: true),
            ),
          ),
        ),
      );
    }
    return ExplorePage(
      store: widget.store,
      sourceScope: ids,
      scopeKey: 'comic',
    );
  }
}

/// 书架：收藏的漫画，有新话时封面角标「N 话更新」。
class _ComicShelfPage extends StatelessWidget {
  const _ComicShelfPage({required this.store});

  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final items = store.favorites.where(isComicDrama).toList();
        return AdaptivePageScaffold(
          title: '书架',
          child: items.isEmpty
              ? StatusView(
                  title: '书架是空的',
                  message: '在发现里打开漫画，点收藏就会出现在这里，有更新会提醒。',
                  icon: Icons.bookmarks_outlined,
                )
              : _ComicGrid(
                  children: [
                    for (final drama in items)
                      _poster(
                        context,
                        store,
                        drama,
                        caption: drama.episodes > 0
                            ? zh('共 ${drama.episodes} 话')
                            : zhContent(
                                SourceSite.byId(drama.source).displayName,
                              ),
                        badge: () {
                          final state = store.following(drama.id);
                          return state != null && state.hasUpdates
                              ? zh('${state.newEpisodes} 话更新')
                              : null;
                        }(),
                        onMore: () => _confirmRemove(context, drama),
                      ),
                  ],
                ),
        );
      },
    );
  }

  Future<void> _confirmRemove(BuildContext context, Drama drama) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zh('移出书架？')),
        content: Text(zhContent(drama.title)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(zh('移出')),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await saveSetting(context, () => store.removeFavorites({drama.id}));
    }
  }
}

/// 历史：读过的漫画，点进去详情页续读（阅读器按记录恢复话数/页码）。
class _ComicHistoryPage extends StatelessWidget {
  const _ComicHistoryPage({required this.store});

  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final items = store.history
            .where((entry) => isComicDrama(entry.drama))
            .toList();
        return AdaptivePageScaffold(
          title: '历史',
          child: items.isEmpty
              ? StatusView(
                  title: '还没有阅读记录',
                  message: '读过的漫画会出现在这里，点进去接着读。',
                  icon: Icons.history_outlined,
                )
              : _ComicGrid(
                  children: [
                    for (final entry in items)
                      _poster(
                        context,
                        store,
                        entry.drama,
                        caption: entry.episode > 0
                            ? zh('读到第 ${entry.episode} 话')
                            : zhContent(
                                SourceSite.byId(
                                  entry.drama.source,
                                ).displayName,
                              ),
                        onMore: () => _confirmRemove(context, entry.drama),
                      ),
                  ],
                ),
        );
      },
    );
  }

  Future<void> _confirmRemove(BuildContext context, Drama drama) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zh('删除这条记录？')),
        content: Text(zhContent(drama.title)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(zh('删除')),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await saveSetting(context, () => store.removeHistory({drama.id}));
    }
  }
}

Widget _poster(
  BuildContext context,
  LocalStore store,
  Drama drama, {
  required String caption,
  String? badge,
  VoidCallback? onMore,
}) {
  return ProgressPoster(
    drama: drama,
    progress: null,
    caption: caption,
    badge: badge,
    onMore: onMore,
    onTap: () {
      if (store.following(drama.id)?.hasUpdates ?? false) {
        unawaited(saveSetting(context, () => store.markUpdatesRead(drama.id)));
      }
      openPage<void>(context, (_) => DetailPage(store: store, drama: drama));
    },
  );
}

class _ComicGrid extends StatelessWidget {
  const _ComicGrid({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final columns = width >= 900 ? 6 : (width >= 600 ? 4 : 3);
        const spacing = 12.0;
        final itemWidth = (width - spacing * (columns - 1)) / columns;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: children.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: spacing,
            mainAxisSpacing: spacing,
            mainAxisExtent: ProgressPoster.extentFor(context, itemWidth),
          ),
          itemBuilder: (context, index) => children[index],
        );
      },
    );
  }
}

/// 我的（漫画版）：模块（只列漫画源）/ 登录与验证 / 设置。
class _ComicMinePage extends StatelessWidget {
  const _ComicMinePage({required this.store});

  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    Widget entry(IconData icon, String title, VoidCallback onTap) => Card(
      child: ListTile(
        leading: Icon(icon),
        title: Text(zh(title)),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: onTap,
      ),
    );
    return AdaptivePageScaffold(
      title: '我的',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          entry(
            Icons.extension_outlined,
            '模块',
            () => openPage<void>(
              context,
              (_) => ModulesPage(store: store, comicOnly: true),
            ),
          ),
          entry(
            Icons.key_outlined,
            '登录与验证',
            () => openPage<void>(context, (_) => AuthHubPage(store: store)),
          ),
          entry(
            Icons.settings_outlined,
            '设置',
            () => openPage<void>(context, (_) => SettingsPage(store: store, comic: true)),
          ),
        ],
      ),
    );
  }
}

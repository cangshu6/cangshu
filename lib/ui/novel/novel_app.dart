import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../novel/legado_engine.dart';
import '../../novel/novel_models.dart';
import '../../novel/novel_store.dart';
import '../../zh_script.dart';
import '../widgets/glass.dart';
import 'novel_pages.dart';

/// 加载用户导入的字体（novel/fonts/ 下 ttf/otf，FontLoader 注册
/// family 名 = 导入时登记的名字），照音乐 loadMusicFonts。
/// importedFonts 每项为 {'name': family 名, 'file': 文件名或路径}。
final _loadedNovelFonts = <String>{};
final _loadingNovelFonts = <String>{};

Future<void> loadNovelFonts(NovelStore store) async {
  for (final font in store.importedFonts) {
    final name = font['name'] ?? '';
    final file = font['file'] ?? '';
    if (name.isEmpty ||
        file.isEmpty ||
        _loadedNovelFonts.contains(name) ||
        !_loadingNovelFonts.add(name)) {
      continue;
    }
    try {
      final path = file.contains('/')
          ? file
          : '${store.rootDir.path}/fonts/$file';
      final fontFile = File(path);
      // 损坏/误导入的超大文件整读进内存会 OOM 闪退；正常字体远小于此。
      if (await fontFile.length() > 32 * 1024 * 1024) continue;
      final bytes = await fontFile.readAsBytes();
      final loader = FontLoader(name)
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      _loadedNovelFonts.add(name);
    } catch (_) {
    } finally {
      _loadingNovelFonts.remove(name);
    }
  }
}

/// 仓鼠小说子软件：大厅点「仓鼠小说」进入，底部悬浮胶囊页签
/// 书架 / 发现 / 搜索 / 书源 / 设置，与影视/漫画/音乐完全分开，
/// 书源与书籍存 novel/ 目录（NovelStore），不内置任何书源。
class NovelAppPage extends StatefulWidget {
  const NovelAppPage({super.key});

  @override
  State<NovelAppPage> createState() => _NovelAppPageState();
}

class _NovelAppPageState extends State<NovelAppPage> {
  NovelStore? _store;
  var _tab = 0;
  var _loadFailed = false;
  var _loading = false;
  var _checkingUpdates = false;

  /// 已访问页签：未访问的页不建（设置页 initState 会扫缓存目录、
  /// 发现/书源页 build 都不轻，五页在 IndexedStack 里首帧全建
  /// 是进小说和切页卡顿的主因）。建过的页缓存 widget 实例，
  /// IndexedStack 里 identical 实例会被 Flutter 短路跳过重建，
  /// 切页只重建底栏，不再五页全量 rebuild。
  final _visited = <int>{0};
  final _pageCache = <int, Widget>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // 重试连点会并发两轮加载+查更新，竞态写状态；只跑一轮。
    if (_loading) return;
    _loading = true;
    try {
      final store = await NovelStore.instance();
      if (!mounted) return;
      setState(() {
        _store = store;
        _loadFailed = false;
      });
      // 字体整文件读+注册不挡首帧：先出书架，后台加载完自动生效。
      unawaited(loadNovelFonts(store));
      // 延后到首帧稳定后再静默查更新，避免与进页/切页抢帧。
      unawaited(
        Future<void>.delayed(const Duration(seconds: 2), () {
          if (mounted) return _checkShelfUpdates(store);
        }),
      );
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    } finally {
      _loading = false;
    }
  }

  /// 打开小说时静默检查一轮书架更新：在线书拉目录与
  /// knownChapterCount 比对，变多则标 hasUpdate（红点/角标），
  /// 最多查 20 本，失败静默不打扰。
  Future<void> _checkShelfUpdates(NovelStore store) async {
    if (_checkingUpdates) return;
    _checkingUpdates = true;
    try {
      await _checkShelfUpdatesInner(store);
    } finally {
      _checkingUpdates = false;
    }
  }

  Future<void> _checkShelfUpdatesInner(NovelStore store) async {
    final engine = LegadoEngine(store);
    final books = store.shelf
        .where((book) => book.localType.isEmpty && book.sourceId.isNotEmpty)
        .take(20)
        .toList();
    // 逐本拉目录但攒齐再一次性写回：updateBook 每本都
    // notifyListeners 会让五页+底栏连环重建，切页正好撞上就拖影。
    final changed = <NovelBook>[];
    for (final book in books) {
      try {
        final toc = await engine.toc(book);
        if (toc.isEmpty) continue;
        // 拉目录期间用户可能已读书/删书：以书架当前记录为准合并，
        // 不能拿旧快照 copyWith 整本写回（会回滚阅读进度）。
        NovelBook? current;
        for (final item in store.shelf) {
          if (item.id == book.id) current = item;
        }
        if (current == null) continue;
        final known = current.knownChapterCount;
        if (known > 0 && toc.length > known) {
          changed.add(
            current.copyWith(
              hasUpdate: true,
              knownChapterCount: toc.length,
              lastChapter: toc.last.title,
            ),
          );
        } else if (known == 0) {
          // 首次记录章节数，不算更新，避免一进书架全是红点。
          changed.add(
            current.copyWith(
              knownChapterCount: toc.length,
              lastChapter: toc.last.title,
            ),
          );
        }
      } catch (_) {}
    }
    if (changed.isNotEmpty) store.updateBooks(changed);
  }

  void _select(int index) {
    if (!mounted || index < 0 || index > 4 || index == _tab) return;
    setState(() {
      _tab = index;
      _visited.add(index);
    });
  }

  /// 页 widget 只建一次并缓存实例（见 _visited 说明）。
  Widget _page(NovelStore store, int index) {
    if (!_visited.contains(index)) return const SizedBox.shrink();
    return _pageCache.putIfAbsent(
      index,
      () => switch (index) {
        0 => NovelShelfPage(
          store: store,
          onBackToLobby: _backToLobby,
          onGoSearch: () => _select(2),
          onGoDiscover: () => _select(1),
        ),
        1 => NovelDiscoverPage(
          store: store,
          onBackToLobby: _backToLobby,
          onGoSources: () => _select(3),
        ),
        2 => NovelSearchPage(
          store: store,
          onBackToLobby: _backToLobby,
          onGoSources: () => _select(3),
        ),
        3 => NovelSourcesPage(store: store, onBackToLobby: _backToLobby),
        _ => NovelSettingsPage(
          store: store,
          onBackToLobby: _backToLobby,
          onReloadFonts: () => loadNovelFonts(store),
        ),
      },
    );
  }

  void _backToLobby() {
    if (!mounted) return;
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final store = _store;
    if (store == null) {
      return Scaffold(
        body: Center(
          child: _loadFailed
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(zh('小说打开失败')),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: _load,
                      child: Text(zh('重试')),
                    ),
                  ],
                )
              : const CircularProgressIndicator(),
        ),
      );
    }
    // 不再用 ListenableBuilder 包整屏：store 一 notify 五页+底栏
    // 全重建是切页拖影主因。各页自带 ListenableBuilder，底栏
    // 只为书架角标单独监听（见 _bottomBar）。
    return PopScope(
      // 不在书架页时系统返回先回书架，在书架才返回大厅。
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _select(0);
      },
      child: Scaffold(
        // 底部页签照漫画：悬浮玻璃胶囊栏，内容延伸到栏下透出。
        extendBody: true,
        body: IndexedStack(
          index: _tab,
          children: [for (var i = 0; i < 5; i++) _page(store, i)],
        ),
        bottomNavigationBar: _bottomBar(context, store),
      ),
    );
  }

  Widget _bottomBar(BuildContext context, NovelStore store) {
    return RepaintBoundary(
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: GlassSurface(
                borderRadius: BorderRadius.circular(999),
                // sigma 24 的 BackdropFilter 在低端机每帧全栏重模糊，
                // 切页时栏下内容变化更明显；14 视觉接近、开销大降。
                blurSigma: 14,
                child: Material(
                  type: MaterialType.transparency,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 5,
                    ),
                    // 只有角标需要跟 store 变，监听范围缩到这一行。
                    child: ListenableBuilder(
                      listenable: store,
                      builder: (context, _) {
                        final updates = store.shelf
                            .where((book) => book.hasUpdate)
                            .length;
                        return Row(
                          children: [
                            _tabItem(
                              context,
                              0,
                              Icons.bookmarks_outlined,
                              Icons.bookmarks_rounded,
                              '书架',
                              badge: updates,
                            ),
                            _tabItem(
                              context,
                              1,
                              Icons.explore_outlined,
                              Icons.explore,
                              '发现',
                            ),
                            _tabItem(
                              context,
                              2,
                              Icons.search_outlined,
                              Icons.search_rounded,
                              '搜索',
                            ),
                            _tabItem(
                              context,
                              3,
                              Icons.source_outlined,
                              Icons.source_rounded,
                              '书源',
                            ),
                            _tabItem(
                              context,
                              4,
                              Icons.settings_outlined,
                              Icons.settings_rounded,
                              '设置',
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 底部页签单项（照漫画）：选中白胶囊图标+文字，未选只图标。
  Widget _tabItem(
    BuildContext context,
    int index,
    IconData icon,
    IconData selectedIcon,
    String label, {
    int badge = 0,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final selected = _tab == index;
    final foreground = selected
        ? scheme.onPrimaryContainer
        : scheme.onSurfaceVariant;
    Widget tabIcon = Icon(selected ? selectedIcon : icon, size: 22);
    if (badge > 0) {
      tabIcon = Badge(label: Text('$badge'), child: tabIcon);
    }
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: zh(label),
        child: InkWell(
          onTap: () => _select(index),
          borderRadius: BorderRadius.circular(999),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOut,
            height: 54,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected
                  ? (dark
                        ? Colors.white.withValues(alpha: 0.18)
                        : Colors.white)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
              border: selected
                  ? Border.all(
                      color: scheme.primary.withValues(alpha: 0.25),
                      width: 0.9,
                    )
                  : null,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconTheme(
                  data: IconThemeData(color: foreground),
                  child: tabIcon,
                ),
                if (selected)
                  Text(
                    zh(label),
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.2,
                      fontWeight: FontWeight.w700,
                      color: foreground,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

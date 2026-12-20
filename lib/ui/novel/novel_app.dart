import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../novel/legado_engine.dart';
import '../../novel/novel_store.dart';
import '../../zh_script.dart';
import '../widgets/glass.dart';
import 'novel_pages.dart';

/// 加载用户导入的字体（novel/fonts/ 下 ttf/otf，FontLoader 注册
/// family 名 = 导入时登记的名字），照音乐 loadMusicFonts。
/// importedFonts 每项为 {'name': family 名, 'file': 文件名或路径}。
final _loadedNovelFonts = <String>{};

Future<void> loadNovelFonts(NovelStore store) async {
  for (final font in store.importedFonts) {
    final name = font['name'] ?? '';
    final file = font['file'] ?? '';
    if (name.isEmpty || file.isEmpty || _loadedNovelFonts.contains(name)) {
      continue;
    }
    try {
      final path = file.contains('/')
          ? file
          : '${store.rootDir.path}/fonts/$file';
      final bytes = await File(path).readAsBytes();
      final loader = FontLoader(name)
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      _loadedNovelFonts.add(name);
    } catch (_) {}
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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final store = await NovelStore.instance();
      await loadNovelFonts(store);
      if (!mounted) return;
      setState(() {
        _store = store;
        _loadFailed = false;
      });
      unawaited(_checkShelfUpdates(store));
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    }
  }

  /// 打开小说时静默检查一轮书架更新：在线书拉目录与
  /// knownChapterCount 比对，变多则标 hasUpdate（红点/角标），
  /// 最多查 20 本，失败静默不打扰。
  Future<void> _checkShelfUpdates(NovelStore store) async {
    final engine = LegadoEngine(store);
    final books = store.shelf
        .where((book) => book.localType.isEmpty && book.sourceId.isNotEmpty)
        .take(20)
        .toList();
    for (final book in books) {
      try {
        final toc = await engine.toc(book);
        if (toc.isEmpty) continue;
        final known = book.knownChapterCount;
        if (known > 0 && toc.length > known) {
          store.updateBook(
            book.copyWith(
              hasUpdate: true,
              knownChapterCount: toc.length,
              lastChapter: toc.last.title,
            ),
          );
        } else if (known == 0) {
          // 首次记录章节数，不算更新，避免一进书架全是红点。
          store.updateBook(
            book.copyWith(
              knownChapterCount: toc.length,
              lastChapter: toc.last.title,
            ),
          );
        }
      } catch (_) {}
    }
  }

  void _select(int index) {
    if (index == _tab) return;
    setState(() => _tab = index);
  }

  void _backToLobby() {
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
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final updates = store.shelf.where((book) => book.hasUpdate).length;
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
              children: [
                NovelShelfPage(
                  store: store,
                  onBackToLobby: _backToLobby,
                  onGoSearch: () => _select(2),
                  onGoDiscover: () => _select(1),
                ),
                NovelDiscoverPage(
                  store: store,
                  onBackToLobby: _backToLobby,
                  onGoSources: () => _select(3),
                ),
                NovelSearchPage(
                  store: store,
                  onBackToLobby: _backToLobby,
                  onGoSources: () => _select(3),
                ),
                NovelSourcesPage(store: store, onBackToLobby: _backToLobby),
                NovelSettingsPage(
                  store: store,
                  onBackToLobby: _backToLobby,
                  onReloadFonts: () => loadNovelFonts(store),
                ),
              ],
            ),
            bottomNavigationBar: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: GlassSurface(
                      borderRadius: BorderRadius.circular(999),
                      blurSigma: 24,
                      child: Material(
                        type: MaterialType.transparency,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 5,
                          ),
                          child: Row(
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
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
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
            duration: const Duration(milliseconds: 180),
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

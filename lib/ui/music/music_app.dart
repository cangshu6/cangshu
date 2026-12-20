
import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../music/catalog_api.dart';
import '../../music/music_models.dart';
import '../../music/music_player.dart';
import '../../music/music_store.dart';
import '../../zh_script.dart';
import 'music_pages.dart';

/// 音乐封面图请求头：网易 p1/p2.music.126.net 在 hao 网络无 VPN
/// 时加载失败（开 VPN 正常），带 Referer/UA 尽量兼容；首页广场
/// 已改酷狗数据源（kgimg/kugou 国内域名）绕开。
Map<String, String> musicImageHeaders(String url) => {
  'User-Agent':
      'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
  if (url.contains('music.126.net')) 'Referer': 'https://music.163.com/',
  if (url.contains('y.qq.com') || url.contains('gtimg.cn'))
    'Referer': 'https://y.qq.com/',
};

/// 封面图候选链：网易 p*.music.126.net 在 hao 网络无 VPN 时
/// 加载不出（云端实测 p1/p2/p3/p4 本身都 200，是本地网络问题）。
/// 依次试原图 → p1/p2 互换域名 → wsrv.nl 图片代理，全部失败
/// 才走 errorBuilder 占位。hao 说实在不行歌单保留占位即可。
List<String> musicImageCandidates(String url) {
  if (!url.contains('music.126.net')) return [url];
  final swapped = url.contains('p1.music.126.net')
      ? url.replaceFirst('p1.music.126.net', 'p2.music.126.net')
      : url.replaceFirst(
          RegExp(r'p\d\.music\.126\.net'),
          'p1.music.126.net',
        );
  final noScheme = url.replaceFirst(RegExp(r'^https?://'), '');
  return [
    url,
    if (swapped != url) swapped,
    'https://wsrv.nl/?url=${Uri.encodeComponent(noScheme)}',
  ];
}

Widget musicNetworkImage(
  String url, {
  double? width,
  double? height,
  BoxFit? fit,
  ImageErrorWidgetBuilder? errorBuilder,
}) => _MusicNetworkImage(
  url,
  width: width,
  height: height,
  fit: fit,
  errorBuilder: errorBuilder,
);

class _MusicNetworkImage extends StatefulWidget {
  const _MusicNetworkImage(
    this.url, {
    this.width,
    this.height,
    this.fit,
    this.errorBuilder,
  });
  final String url;
  final double? width;
  final double? height;
  final BoxFit? fit;
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  State<_MusicNetworkImage> createState() => _MusicNetworkImageState();
}

class _MusicNetworkImageState extends State<_MusicNetworkImage> {
  var _attempt = 0;

  @override
  void didUpdateWidget(_MusicNetworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) _attempt = 0;
  }

  @override
  Widget build(BuildContext context) {
    // 本地封面（MediaStore 缩略图缓存文件）走 Image.file。
    if (widget.url.startsWith('/') || widget.url.startsWith('file://')) {
      final file = File(widget.url.replaceFirst('file://', ''));
      return Image.file(
        file,
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        errorBuilder: widget.errorBuilder,
      );
    }
    final candidates = musicImageCandidates(widget.url);
    final index = _attempt.clamp(0, candidates.length - 1);
    return Image.network(
      candidates[index],
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      headers: musicImageHeaders(candidates[index]),
      errorBuilder: (context, error, stackTrace) {
        if (_attempt < candidates.length - 1) {
          // 下一帧换候选域名/代理重试。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() => _attempt++);
          });
          return SizedBox(width: widget.width, height: widget.height);
        }
        return widget.errorBuilder?.call(context, error, stackTrace) ??
            SizedBox(width: widget.width, height: widget.height);
      },
    );
  }
}

/// 平台色标（搜索页胶囊/结果行，照慕夏配色）。
Color musicPlatformColor(String platform) => switch (platform) {
  'kg' => const Color(0xFF4A90D9),
  'wy' => const Color(0xFFE05252),
  'tx' => const Color(0xFF31C27C),
  'kw' => const Color(0xFFE8A13A),
  'mg' => const Color(0xFFE86AA8),
  'qs' => const Color(0xFF7E57C2),
  _ => const Color(0xFF888888),
};

/// 平台小色标（小狗蓝/小易红/小Q绿/小酷黄）。
Widget musicPlatformBadge(String platform) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
  decoration: BoxDecoration(
    color: musicPlatformColor(platform),
    borderRadius: BorderRadius.circular(11),
  ),
  child: Text(
    zh(platformShortName(platform)),
    style: const TextStyle(
      color: Colors.white,
      fontSize: 11,
      fontWeight: FontWeight.w600,
    ),
  ),
);

/// 加载用户导入的字体（music/fonts/ 下 ttf/otf，FontLoader 注册
/// family 名 = 文件名），重启后保留、点选立即生效。
final _loadedMusicFonts = <String>{};
Future<void> loadMusicFonts(MusicStore store) async {
  for (final font in store.importedFonts) {
    final name = font['name'] ?? '';
    final file = font['file'] ?? '';
    if (name.isEmpty || file.isEmpty || _loadedMusicFonts.contains(name)) {
      continue;
    }
    try {
      final bytes = await File('${store.fontsDir.path}/$file').readAsBytes();
      final loader = FontLoader(name)
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      _loadedMusicFonts.add(name);
    } catch (_) {}
  }
}

/// 底部播放器毛玻璃（hao 指定半透明）：背景色带透明度 +
/// BackdropFilter 模糊，页面内容从栏下透出来；透明度压得
/// 足够高，歌名/图标仍清晰。配合 Scaffold extendBody，
/// body 延伸到栏下才有内容可透。
Widget _frostedBar(
  BuildContext context, {
  required double radius,
  required Widget child,
}) {
  final scheme = Theme.of(context).colorScheme;
  final dark = Theme.of(context).brightness == Brightness.dark;
  return ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
      child: Container(
        decoration: BoxDecoration(
          // 广场一体栏与歌单页浮动条同一透明度，内容透出来；
          // 之前 0.72 太实，看着像实色。
          color: scheme.surfaceContainerHigh.withValues(
            alpha: dark ? 0.50 : 0.55,
          ),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: scheme.onSurface.withValues(alpha: 0.08),
          ),
        ),
        child: child,
      ),
    ),
  );
}

/// 仓鼠音乐子软件：照慕夏音乐结构——首页 / 歌单 / 本地 / 我的，
/// 底部迷你播放条。catalog 四平台直连，播放走用户导入的 LX 音源，
/// 源与影视/漫画物理分开存（music/ 目录）。
class MusicAppPage extends StatefulWidget {
  const MusicAppPage({super.key});

  @override
  State<MusicAppPage> createState() => _MusicAppPageState();
}

class _MusicAppPageState extends State<MusicAppPage> {
  MusicStore? _store;
  var _tab = 0;

  @override
  void initState() {
    super.initState();
    MusicStore.instance().then((store) async {
      await loadMusicFonts(store);
      await MusicPlayerController.instance.ensureInit(store);
      if (mounted) setState(() => _store = store);
    });
  }

  @override
  Widget build(BuildContext context) {
    final store = _store;
    if (store == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final dark = store.themeMode == 'dark' ||
            (store.themeMode == 'system' &&
                MediaQuery.platformBrightnessOf(context) == Brightness.dark);
        // 自定义颜色照慕夏：只在深色模式生效，0 = 默认。
        final accent = dark && store.themeAccentColor != 0
            ? Color(store.themeAccentColor)
            : const Color(0xFF2ECC9A);
        var scheme = ColorScheme.fromSeed(
          seedColor: accent,
          brightness: dark ? Brightness.dark : Brightness.light,
        );
        if (dark && store.themeBgColor != 0) {
          scheme = scheme.copyWith(surface: Color(store.themeBgColor));
        }
        if (dark && store.themeTextColor != 0) {
          scheme = scheme.copyWith(onSurface: Color(store.themeTextColor));
        }
        final theme = ThemeData(
          brightness: dark ? Brightness.dark : Brightness.light,
          colorScheme: scheme,
          fontFamily: store.fontName.isEmpty ? null : store.fontName,
          useMaterial3: true,
          scaffoldBackgroundColor: scheme.surface,
          appBarTheme: AppBarTheme(
            backgroundColor: scheme.surface,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            titleTextStyle: TextStyle(
              color: scheme.onSurface,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          cardTheme: CardThemeData(
            elevation: 0,
            color: scheme.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            margin: EdgeInsets.zero,
          ),
          listTileTheme: const ListTileThemeData(
            contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(16)),
            ),
          ),
          chipTheme: ChipThemeData(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
          ),
        );
        return Theme(
          data: theme,
          // 返回逻辑（hao 指定）：歌单/本地/我的页签按返回键/手势
          // 先回广场首页，只有在广场首页返回（或点左上小仓鼠）
          // 才回大厅。推上去的子页面（详情/搜索/播放页等）是
          // 独立路由，返回先 pop 子页面，不受这里影响。
          child: PopScope(
            canPop: _tab == 0,
            onPopInvokedWithResult: (didPop, result) {
              if (!didPop && _tab != 0) setState(() => _tab = 0);
            },
            child: Scaffold(
            // body 延伸到一体式底栏下，毛玻璃栏才能透出内容。
            extendBody: true,
            // bottom:false 关键：SafeArea 默认吃掉底栏高度，
            // 内容到不了栏下，半透明也透不出东西（歌单子页
            // 浮动条能透就是因为内容滚到条下）。各页签列表
            // 已有 160 底部留白，末尾内容不会被栏遮住。
            body: SafeArea(
              bottom: false,
              child: IndexedStack(
                index: _tab,
                children: [
                  MusicHomePage(
                    store: store,
                    onOpenTab: (tab) => setState(() => _tab = tab),
                  ),
                  MusicPlaylistsPage(store: store),
                  MusicLocalPage(store: store, active: _tab == 2),
                  MusicMinePage(store: store),
                ],
              ),
            ),
            // 一体式底栏（照慕夏）：迷你播放条与页签合并在一个大圆角
            // 浮动容器里，播放条在上带进度线，页签在下胶囊高亮。
            bottomNavigationBar: SafeArea(
              top: false,
              child: Container(
                margin: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(28),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.25),
                      blurRadius: 16,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                // 半透明毛玻璃：背景由 _frostedBar 提供。
                child: _frostedBar(
                  context,
                  radius: 28,
                  child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    MiniPlayerBar(store: store, embedded: true),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 2, 8, 10),
                      child: Row(
                        children: [
                          for (final (index, tab) in const [
                            (Icons.home_rounded, '首页'),
                            (Icons.queue_music_rounded, '歌单'),
                            (Icons.library_music_rounded, '本地'),
                            (Icons.person_rounded, '我的'),
                          ].indexed)
                            Expanded(
                              child: _tabButton(
                                context,
                                tab.$1,
                                tab.$2,
                                index,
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
          ),
        );
      },
    );
  }

  Widget _tabButton(
    BuildContext context,
    IconData icon,
    String label,
    int index,
  ) {
    final selected = _tab == index;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final color = selected
        ? scheme.onPrimaryContainer
        : scheme.onSurface.withValues(alpha: 0.75);
    // 页签照影视页：选中白胶囊图标+文字（上下排），未选只图标。
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: () => setState(() => _tab = index),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        height: 52,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? (dark ? Colors.white.withValues(alpha: 0.18) : Colors.white)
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
            Icon(icon, size: 22, color: color),
            if (selected)
              Text(
                zh(label),
                maxLines: 1,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.2,
                  color: color,
                  fontWeight: FontWeight.w700,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 迷你播放条：切回大厅不断播（播放器单例），点开全屏播放页。
///
/// 子页面是浮动圆角条（照慕夏）：离屏幕底/边有边距、大圆角、
/// 阴影，带封面/收藏/播放/队列/进度线，不再贴死底部。
/// 主页一体式底栏内嵌时 [embedded]，不带自己的背景与边距。
class MiniPlayerBar extends StatelessWidget {
  const MiniPlayerBar({super.key, required this.store, this.embedded = false});

  final MusicStore store;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final player = MusicPlayerController.instance;
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([player, store]),
      builder: (context, _) {
        final song = player.current;
        // 背景交给毛玻璃层（内嵌时主页一体栏、浮动时下方
        // _frostedBar），这里保持透明才能透出页面内容。
        final bar = Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(24),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: song == null
                ? null
                : () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => MusicPlayerPage(store: store),
                    ),
                  ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: song == null || song.coverUrl.isEmpty
                            ? Container(
                                width: 48,
                                height: 48,
                                color: scheme.primaryContainer,
                                child: const Icon(Icons.music_note_rounded),
                              )
                            : musicNetworkImage(
                                song.coverUrl,
                                width: 48,
                                height: 48,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => Container(
                                  width: 48,
                                  height: 48,
                                  color: scheme.primaryContainer,
                                  child: const Icon(Icons.music_note_rounded),
                                ),
                              ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              song?.name ?? zh('仓鼠音乐'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              player.resolving
                                  ? zh('正在解析播放链接…')
                                  : (player.error ??
                                        song?.singer ??
                                        zh('未播放')),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: player.error != null
                                    ? scheme.error
                                    : scheme.onSurface.withValues(alpha: 0.6),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (song != null)
                        IconButton(
                          icon: Icon(
                            store.isFavorite(song.id)
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            color: store.isFavorite(song.id)
                                ? scheme.primary
                                : null,
                          ),
                          onPressed: () => store.toggleFavorite(song),
                        ),
                      if (player.resolving)
                        const Padding(
                          padding: EdgeInsets.all(12),
                          child: SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      else
                        IconButton(
                          iconSize: 30,
                          icon: Icon(
                            player.playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                          onPressed: song == null ? null : player.toggle,
                        ),
                      IconButton(
                        icon: const Icon(Icons.queue_music_rounded),
                        onPressed: song == null
                            ? null
                            : () => showMusicQueue(context, store),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  StreamBuilder<Duration>(
                    stream: player.positionStream,
                    builder: (context, snapshot) {
                      final total = player.duration?.inMilliseconds ?? 0;
                      final position =
                          snapshot.data?.inMilliseconds ??
                          player.position.inMilliseconds;
                      return LinearProgressIndicator(
                        value: total > 0
                            ? (position / total).clamp(0.0, 1.0)
                            : 0,
                        minHeight: 2.5,
                        borderRadius: BorderRadius.circular(2),
                        backgroundColor: scheme.onSurface.withValues(
                          alpha: 0.15,
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        );
        if (embedded) return bar;
        return SafeArea(
          top: false,
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.28),
                  blurRadius: 20,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: _frostedBar(context, radius: 24, child: bar),
          ),
        );
      },
    );
  }
}

class MusicHomePage extends StatefulWidget {
  const MusicHomePage({
    super.key,
    required this.store,
    required this.onOpenTab,
  });

  final MusicStore store;
  final ValueChanged<int> onOpenTab;

  @override
  State<MusicHomePage> createState() => _MusicHomePageState();
}

class _MusicHomePageState extends State<MusicHomePage> {
  List<MusicPlaylist> _hot = [];
  List<MusicRank> _ranks = [];
  List<MusicArtist> _artists = [];
  String? _error;
  var _loading = true;
  var _rankPage = 0;
  final _rankController = PageController(viewportFraction: 0.92);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _rankController.dispose();
    super.dispose();
  }

  /// 首页广场用酷狗数据源：网易封面域名在 hao 网络无 VPN 时
  /// 加载不出（绿占位），hao 授权换酷狗（封面 kgimg 国内域名）。
  /// 热门歌单 + 酷狗排行榜 + 酷狗歌手，不再有平台切换。
  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        CatalogApi.instance.hotPlaylists('kg'),
        CatalogApi.instance.ranks('kg'),
        CatalogApi.instance
            .artists('kg')
            .catchError((_) => <MusicArtist>[]),
      ]);
      final hot = results[0] as List<MusicPlaylist>;
      var ranks = (results[1] as List<MusicRank>).take(6).toList();
      final artists = results[2] as List<MusicArtist>;
      // 榜单卡要前 3 名：逐榜拉歌曲（失败的榜卡只显示榜名）。
      ranks = await Future.wait([
        for (final rank in ranks)
          CatalogApi.instance
              .rankSongs('kg', rank.id)
              .then((songs) => rank.copyWith(topSongs: songs.take(3).toList()))
              .catchError((_) => rank),
      ]);
      if (!mounted) return;
      setState(() {
        _hot = hot;
        _ranks = ranks;
        _artists = artists;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        // 底部留白让过一体式毛玻璃底栏，末尾内容不被遮住。
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 160),
        children: [
          Row(
            children: [
              // 左上小仓鼠：点返回大厅主窗口（hao 指定）。
              IconButton(
                icon: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.asset(
                    'assets/cangshu-icon-1024.png',
                    width: 36,
                    height: 36,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        const Icon(Icons.grid_view_rounded),
                  ),
                ),
                tooltip: zh('返回大厅'),
                onPressed: () => Navigator.of(context).pop(),
              ),
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(28),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => MusicSearchPage(store: store),
                    ),
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(
                        context,
                      ).colorScheme.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(28),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.search_rounded, size: 20),
                        const SizedBox(width: 8),
                        Text(zh('搜索歌名 / 歌手')),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(48),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Text(_error!, textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: _load, child: Text(zh('重试'))),
                ],
              ),
            )
          else ...[
            if (_hot.isNotEmpty) _carousel(context),
            const SizedBox(height: 16),
            _quickEntries(context),
            const SizedBox(height: 24),
            _sectionHeader(
              context,
              '热门歌单',
              onMore: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => MusicPlaylistSquarePage(store: store),
                ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 190,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _hot.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (context, index) =>
                    _playlistCard(context, _hot[index]),
              ),
            ),
            const SizedBox(height: 24),
            _sectionHeader(
              context,
              '排行榜',
              onMore: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => MusicRanksPage(store: store),
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (_ranks.isNotEmpty) _rankCarousel(context),
            if (_artists.isNotEmpty) ...[
              const SizedBox(height: 24),
              _sectionHeader(
                context,
                '歌手',
                onMore: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => MusicArtistsPage(store: store),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 126,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _artists.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 18),
                  itemBuilder: (context, index) => SizedBox(
                    width: 88,
                    child: ArtistAvatarCell(
                      store: store,
                      artist: _artists[index],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  /// 排行榜卡片轮播（照慕夏）：大卡封面+榜名+前 3 名，横滑+指示点。
  Widget _rankCarousel(BuildContext context) {
    return Column(
      children: [
        SizedBox(
          height: 178,
          child: PageView.builder(
            controller: _rankController,
            itemCount: _ranks.length,
            onPageChanged: (page) => setState(() => _rankPage = page),
            itemBuilder: (context, index) {
              final rank = _ranks[index];
              return Padding(
                padding: const EdgeInsets.only(right: 12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => MusicRankPage(
                        store: widget.store,
                        platform: 'kg',
                        rank: rank,
                      ),
                    ),
                  ),
                  child: Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Theme.of(
                        context,
                      ).colorScheme.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: rank.coverUrl.isEmpty
                              ? Container(
                                  width: 132,
                                  height: 132,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.primaryContainer,
                                  child: const Icon(
                                    Icons.emoji_events_rounded,
                                    size: 44,
                                  ),
                                )
                              : musicNetworkImage(
                                  rank.coverUrl,
                                  width: 132,
                                  height: 132,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) => Container(
                                    width: 120,
                                    height: 120,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primaryContainer,
                                    child: const Icon(
                                      Icons.emoji_events_rounded,
                                      size: 44,
                                    ),
                                  ),
                                ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                rank.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(height: 8),
                              for (
                                var i = 0;
                                i < rank.topSongs.length && i < 3;
                                i++
                              )
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 6),
                                  child: Text(
                                    '${i + 1}  ${rank.topSongs[i].name} - ${rank.topSongs[i].singer}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurface
                                          .withValues(alpha: 0.75),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < _ranks.length; i++)
              Container(
                width: i == _rankPage ? 18 : 7,
                height: 7,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: i == _rankPage
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _carousel(BuildContext context) {
    final items = _hot.take(5).toList();
    return SizedBox(
      height: 180,
      child: PageView.builder(
        itemCount: items.length,
        itemBuilder: (context, index) {
          final playlist = items[index];
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => openPlaylist(context, widget.store, playlist),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (playlist.coverUrl.isNotEmpty)
                      musicNetworkImage(
                        playlist.coverUrl,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Container(
                          color: Theme.of(
                            context,
                          ).colorScheme.primaryContainer,
                        ),
                      ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.transparent,
                            Colors.black.withValues(alpha: 0.72),
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      left: 16,
                      right: 72,
                      bottom: 16,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            playlist.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (playlist.playCount > 0)
                            Text(
                              zh('${playlist.playCountText} 播放'),
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.8),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const Positioned(
                      right: 16,
                      bottom: 16,
                      child: CircleAvatar(
                        radius: 24,
                        child: Icon(Icons.play_arrow_rounded),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _quickEntries(BuildContext context) {
    final store = widget.store;
    final entries = <(IconData, String, int, VoidCallback)>[
      (
        Icons.download_rounded,
        '下载记录',
        store.downloads.length,
        () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => MusicSongListPage(
              store: store,
              title: '下载记录',
              songs: store.downloads,
            ),
          ),
        ),
      ),
      (
        Icons.favorite_rounded,
        '我喜欢',
        store.favorites.length,
        () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => MusicSongListPage(
              store: store,
              title: '我喜欢',
              songs: store.favorites,
            ),
          ),
        ),
      ),
      (
        Icons.history_rounded,
        '最近播放',
        store.recent.length,
        () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => MusicSongListPage(
              store: store,
              title: '最近播放',
              songs: store.recent,
              onClear: store.clearRecent,
            ),
          ),
        ),
      ),
      (
        Icons.folder_rounded,
        '本地',
        0,
        () => widget.onOpenTab(2),
      ),
    ];
    return Row(
      children: [
        for (final entry in entries)
          Expanded(
            child: Card(
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: entry.$4,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Column(
                    children: [
                      Icon(entry.$1),
                      const SizedBox(height: 6),
                      Text(zh(entry.$2)),
                      Text(
                        zh('${entry.$3} 首'),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _sectionTitle(BuildContext context, String title) => Text(
    zh(title),
    style: Theme.of(
      context,
    ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
  );

  Widget _sectionHeader(
    BuildContext context,
    String title, {
    required VoidCallback onMore,
  }) => Row(
    children: [
      Expanded(child: _sectionTitle(context, title)),
      TextButton(
        onPressed: onMore,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(zh('更多')),
            const Icon(Icons.chevron_right_rounded, size: 18),
          ],
        ),
      ),
    ],
  );

  Widget _playlistCard(BuildContext context, MusicPlaylist playlist) {
    return SizedBox(
      width: 140,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => openPlaylist(context, widget.store, playlist),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: playlist.coverUrl.isEmpty
                  ? Container(
                      width: 140,
                      height: 140,
                      color: Theme.of(context).colorScheme.primaryContainer,
                      child: const Icon(Icons.queue_music_rounded, size: 48),
                    )
                  : musicNetworkImage(
                      playlist.coverUrl,
                      width: 140,
                      height: 140,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        width: 140,
                        height: 140,
                        color: Theme.of(context).colorScheme.primaryContainer,
                        child: const Icon(
                          Icons.queue_music_rounded,
                          size: 48,
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 6),
            Text(
              playlist.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

void openPlaylist(
  BuildContext context,
  MusicStore store,
  MusicPlaylist playlist,
) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => MusicPlaylistDetailPage(store: store, playlist: playlist),
    ),
  );
}

/// 歌曲行：点播、收藏、加入歌单、下载。
class MusicSongTile extends StatelessWidget {
  const MusicSongTile({
    super.key,
    required this.store,
    required this.song,
    required this.onTap,
    this.index,
    this.platformBadge = false,
  });

  final MusicStore store;
  final MusicSong song;
  final VoidCallback onTap;
  final int? index;

  /// 搜索结果行：副标题歌手·时长 + 平台色标（照慕夏）。
  final bool platformBadge;

  @override
  Widget build(BuildContext context) {
    final player = MusicPlayerController.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([player, store]),
      builder: (context, _) {
        final isCurrent = player.current?.id == song.id;
        final scheme = Theme.of(context).colorScheme;
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
          selected: isCurrent,
          selectedTileColor: scheme.primaryContainer.withValues(alpha: 0.35),
          leading: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (index != null)
                SizedBox(
                  width: 28,
                  child: Text(
                    '${index! + 1}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      color: isCurrent
                          ? scheme.primary
                          : scheme.onSurface.withValues(alpha: 0.55),
                      fontWeight: isCurrent
                          ? FontWeight.w700
                          : FontWeight.w500,
                    ),
                  ),
                ),
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: song.coverUrl.isEmpty
                    ? Container(
                        width: 48,
                        height: 48,
                        color: scheme.primaryContainer,
                        child: Icon(
                          isCurrent && player.playing
                              ? Icons.equalizer_rounded
                              : Icons.music_note_rounded,
                        ),
                      )
                    : Stack(
                        children: [
                          musicNetworkImage(
                            song.coverUrl,
                            width: 48,
                            height: 48,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => Container(
                              width: 48,
                              height: 48,
                              color: scheme.primaryContainer,
                              child: const Icon(Icons.music_note_rounded),
                            ),
                          ),
                          if (isCurrent && player.playing)
                            Positioned.fill(
                              child: Container(
                                color: Colors.black.withValues(alpha: 0.45),
                                child: const Icon(
                                  Icons.equalizer_rounded,
                                  color: Colors.white,
                                  size: 26,
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
            ],
          ),
          title: Text(
            song.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isCurrent ? scheme.primary : null,
              fontWeight: isCurrent ? FontWeight.w700 : null,
            ),
          ),
          subtitle: platformBadge
              ? Row(
                  children: [
                    Flexible(
                      child: Text(
                        '${song.singer}'
                        '${song.durationText.isEmpty ? '' : ' · ${song.durationText}'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: musicPlatformColor(song.source),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        zh(platformShortName(song.source)),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                )
              : Text(
                  '${song.singer}${song.albumName.isEmpty ? '' : ' · ${song.albumName}'}'
                  '${song.durationText.isEmpty ? '' : ' · ${song.durationText}'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
          trailing: PopupMenuButton<String>(
            onSelected: (action) async {
              switch (action) {
                case 'favorite':
                  store.toggleFavorite(song);
                case 'playlist':
                  await _addToPlaylist(context);
                case 'download':
                  await _download(context);
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'favorite',
                child: Text(
                  zh(store.isFavorite(song.id) ? '取消我喜欢' : '我喜欢'),
                ),
              ),
              PopupMenuItem(value: 'playlist', child: Text(zh('加入歌单'))),
              PopupMenuItem(value: 'download', child: Text(zh('下载'))),
            ],
          ),
          onTap: onTap,
        );
      },
    );
  }

  Future<void> _addToPlaylist(BuildContext context) async {
    if (store.playlists.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(zh('先到歌单页新建歌单'))));
      return;
    }
    final playlist = await showDialog<MusicPlaylist>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(zh('加入歌单')),
        children: [
          for (final item in store.playlists)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(item),
              child: Text(item.name),
            ),
        ],
      ),
    );
    if (playlist != null) store.addToPlaylist(playlist.id, song);
  }

  Future<void> _download(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(SnackBar(content: Text(zh('正在下载…'))));
    try {
      final file = await MusicPlayerController.instance.download(song);
      messenger.showSnackBar(
        SnackBar(content: Text(zh('已下载到 ${file.path}'))),
      );
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('$error')));
    }
  }
}

void showMusicQueue(BuildContext context, MusicStore store) {
  final player = MusicPlayerController.instance;
  showModalBottomSheet<void>(
    context: context,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (context) => ListenableBuilder(
      listenable: player,
      builder: (context, _) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(zh('播放队列（${player.queue.length} 首）')),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (player.queue.isNotEmpty)
                    TextButton(
                      onPressed: () async {
                        await player.clearQueue();
                        if (context.mounted) Navigator.of(context).pop();
                      },
                      child: Text(zh('清空')),
                    ),
                  IconButton(
                icon: Icon(switch (player.mode) {
                  MusicPlayMode.loop => Icons.repeat_rounded,
                  MusicPlayMode.shuffle => Icons.shuffle_rounded,
                  MusicPlayMode.single => Icons.repeat_one_rounded,
                }),
                    onPressed: player.cycleMode,
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: player.queue.length,
                itemBuilder: (context, index) {
                  final song = player.queue[index];
                  return ListTile(
                    selected: index == player.index,
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: song.coverUrl.isEmpty
                          ? Container(
                              width: 44,
                              height: 44,
                              color: Theme.of(
                                context,
                              ).colorScheme.primaryContainer,
                              child: Icon(
                                index == player.index
                                    ? Icons.equalizer_rounded
                                    : Icons.music_note_rounded,
                              ),
                            )
                          : musicNetworkImage(
                              song.coverUrl,
                              width: 44,
                              height: 44,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => Container(
                                width: 44,
                                height: 44,
                                color: Theme.of(
                                  context,
                                ).colorScheme.primaryContainer,
                                child: const Icon(Icons.music_note_rounded),
                              ),
                            ),
                    ),
                    title: Text(song.name, maxLines: 1),
                    subtitle: Text(song.singer, maxLines: 1),
                    trailing: IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => player.removeFromQueue(index),
                    ),
                    onTap: () =>
                        player.playSongs(player.queue, index, store: store),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

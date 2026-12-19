
import 'package:flutter/material.dart';

import '../../music/catalog_api.dart';
import '../../music/music_models.dart';
import '../../music/music_player.dart';
import '../../music/music_store.dart';
import '../../zh_script.dart';
import 'music_pages.dart';

/// 仓鼠音乐子软件：照慕夏音乐结构——首页 / 歌单 / 本地 / 我的，
/// 底部迷你播放条。catalog 五平台直连，播放走用户导入的 LX 音源，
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
        final theme = ThemeData(
          brightness: dark ? Brightness.dark : Brightness.light,
          colorSchemeSeed: const Color(0xFF2ECC9A),
          fontFamily: store.fontName.isEmpty ? null : store.fontName,
          useMaterial3: true,
        );
        return Theme(
          data: theme,
          child: Scaffold(
            body: SafeArea(
              child: IndexedStack(
                index: _tab,
                children: [
                  MusicHomePage(
                    store: store,
                    onOpenTab: (tab) => setState(() => _tab = tab),
                  ),
                  MusicPlaylistsPage(store: store),
                  MusicLocalPage(store: store),
                  MusicMinePage(store: store),
                ],
              ),
            ),
            bottomNavigationBar: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                MiniPlayerBar(store: store),
                NavigationBar(
                  selectedIndex: _tab,
                  onDestinationSelected: (tab) => setState(() => _tab = tab),
                  destinations: [
                    NavigationDestination(
                      icon: const Icon(Icons.home_rounded),
                      label: zh('首页'),
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.queue_music_rounded),
                      label: zh('歌单'),
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.library_music_rounded),
                      label: zh('本地'),
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.person_rounded),
                      label: zh('我的'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 迷你播放条：切回大厅不断播（播放器单例），点开全屏播放页。
class MiniPlayerBar extends StatelessWidget {
  const MiniPlayerBar({super.key, required this.store});

  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    final player = MusicPlayerController.instance;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final song = player.current;
        return Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: InkWell(
            onTap: song == null
                ? null
                : () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => MusicPlayerPage(store: store),
                    ),
                  ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: song == null || song.coverUrl.isEmpty
                        ? Container(
                            width: 44,
                            height: 44,
                            color: Theme.of(
                              context,
                            ).colorScheme.primaryContainer,
                            child: const Icon(Icons.music_note_rounded),
                          )
                        : Image.network(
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
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          player.resolving
                              ? zh('正在解析播放链接…')
                              : (player.error ?? song?.singer ?? zh('未播放')),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: player.error != null
                                ? Theme.of(context).colorScheme.error
                                : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (player.resolving)
                    const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    IconButton(
                      icon: Icon(
                        player.playing
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                      ),
                      onPressed: song == null
                          ? null
                          : () => player.toggle(),
                    ),
                  IconButton(
                    icon: const Icon(Icons.queue_music_rounded),
                    onPressed: song == null
                        ? null
                        : () => showMusicQueue(context, store),
                  ),
                ],
              ),
            ),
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
  String? _error;
  var _loading = true;

  String get _platform => widget.store.homePlatform;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final hot = await CatalogApi.instance.hotPlaylists(_platform);
      final ranks = await CatalogApi.instance.ranks(_platform);
      if (!mounted) return;
      setState(() {
        _hot = hot;
        _ranks = ranks;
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
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Row(
            children: [
              IconButton(
                icon: const Icon(Icons.grid_view_rounded),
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
          const SizedBox(height: 12),
          // 平台切换（首页数据来源）
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final platform in musicPlatforms)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(zh(platform.name)),
                      selected: _platform == platform.id,
                      onSelected: (_) {
                        store.updateSettings(
                          (s) => s.homePlatform = platform.id,
                        );
                        _load();
                      },
                    ),
                  ),
              ],
            ),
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
            _sectionTitle(context, '热门歌单'),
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
            _sectionTitle(context, '排行榜'),
            const SizedBox(height: 8),
            for (final rank in _ranks.take(20))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: rank.coverUrl.isEmpty
                      ? Container(
                          width: 48,
                          height: 48,
                          color: Theme.of(
                            context,
                          ).colorScheme.primaryContainer,
                          child: const Icon(Icons.leaderboard_rounded),
                        )
                      : Image.network(
                          rank.coverUrl,
                          width: 48,
                          height: 48,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const SizedBox(
                            width: 48,
                            height: 48,
                            child: Icon(Icons.leaderboard_rounded),
                          ),
                        ),
                ),
                title: Text(zh(rank.name)),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => MusicRankPage(
                      store: store,
                      platform: _platform,
                      rank: rank,
                    ),
                  ),
                ),
              ),
          ],
        ],
      ),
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
                      Image.network(playlist.coverUrl, fit: BoxFit.cover),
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
                borderRadius: BorderRadius.circular(12),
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
                  : Image.network(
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
  });

  final MusicStore store;
  final MusicSong song;
  final VoidCallback onTap;
  final int? index;

  @override
  Widget build(BuildContext context) {
    final player = MusicPlayerController.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([player, store]),
      builder: (context, _) {
        final isCurrent = player.current?.id == song.id;
        return ListTile(
          leading: index != null
              ? SizedBox(
                  width: 32,
                  child: Text(
                    '${index! + 1}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: isCurrent
                          ? Theme.of(context).colorScheme.primary
                          : null,
                      fontWeight: isCurrent ? FontWeight.w700 : null,
                    ),
                  ),
                )
              : ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: song.coverUrl.isEmpty
                      ? Container(
                          width: 44,
                          height: 44,
                          color: Theme.of(
                            context,
                          ).colorScheme.primaryContainer,
                          child: const Icon(Icons.music_note_rounded),
                        )
                      : Image.network(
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
          title: Text(
            song.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isCurrent ? Theme.of(context).colorScheme.primary : null,
              fontWeight: isCurrent ? FontWeight.w700 : null,
            ),
          ),
          subtitle: Text(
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
    builder: (context) => ListenableBuilder(
      listenable: player,
      builder: (context, _) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(zh('播放队列（${player.queue.length} 首）')),
              trailing: IconButton(
                icon: Icon(switch (player.mode) {
                  MusicPlayMode.loop => Icons.repeat_rounded,
                  MusicPlayMode.shuffle => Icons.shuffle_rounded,
                  MusicPlayMode.single => Icons.repeat_one_rounded,
                }),
                onPressed: player.cycleMode,
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: player.queue.length,
                itemBuilder: (context, index) {
                  final song = player.queue[index];
                  return ListTile(
                    leading: Icon(
                      index == player.index
                          ? Icons.equalizer_rounded
                          : Icons.music_note_rounded,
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

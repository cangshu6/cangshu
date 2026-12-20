import 'dart:convert';
import 'dart:math';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import 'package:path/path.dart' as path;

import '../../music/catalog_api.dart';
import '../../music/lx_host.dart';
import '../../music/music_models.dart';
import '../../music/music_player.dart';
import '../../music/music_store.dart';
import '../../zh_script.dart';
import 'music_app.dart';

import 'music_player_page.dart' show showLyricSettingsSheet;

export 'music_player_page.dart';

Future<void> _play(
  BuildContext context,
  MusicStore store,
  List<MusicSong> songs,
  int index,
) async {
  await MusicPlayerController.instance.playSongs(songs, index, store: store);
  final error = MusicPlayerController.instance.error;
  if (error != null && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
  }
}

/// 详情页渐变头（照慕夏榜单详情）：封面取色渐变背景、大封面带
/// 黑胶边与播放量角标、标题/平台/歌曲数/更新、简介展开、
/// 播放全部大按钮 + 随机 + 收藏圆钮。榜单/歌单/专辑/歌手共用。
class MusicDetailHeader extends StatefulWidget {
  const MusicDetailHeader({
    super.key,
    required this.title,
    required this.coverUrl,
    required this.meta,
    this.intro = '',
    this.playCountText = '',
    required this.onPlayAll,
    required this.onShuffle,
    this.favorite,
    this.onToggleFavorite,
    this.roundCover = false,
    this.platform = '',
    this.creator = '',
    this.creatorAvatar = '',
    this.showActions = true,
    this.tags = const [],
  });

  final String title;
  final String coverUrl;

  /// 平台 · N 首 · 更新频率 等一行小字。
  final String meta;
  final String intro;
  final String playCountText;
  final VoidCallback? onPlayAll;
  final VoidCallback? onShuffle;

  /// null = 不显示收藏钮。
  final bool? favorite;
  final VoidCallback? onToggleFavorite;
  final bool roundCover;

  /// 平台代号，非空时 meta 前显示小色标（小狗/小易…）。
  final String platform;

  /// 创建者（歌单详情），头像+名字一行。
  final String creator;
  final String creatorAvatar;

  /// 歌手页照慕夏不显示播放全部行。
  final bool showActions;

  /// 歌单标签（欧美/流行…），meta 下一行小胶囊。
  final List<String> tags;

  @override
  State<MusicDetailHeader> createState() => _MusicDetailHeaderState();
}

class _MusicDetailHeaderState extends State<MusicDetailHeader> {
  Future<ColorScheme?>? _schemeFuture;

  @override
  void initState() {
    super.initState();
    _loadScheme();
  }

  @override
  void didUpdateWidget(MusicDetailHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coverUrl != widget.coverUrl) _loadScheme();
  }

  void _loadScheme() {
    if (widget.coverUrl.isEmpty) {
      _schemeFuture = Future.value(null);
      return;
    }
    _schemeFuture = ColorScheme.fromImageProvider(
      provider: NetworkImage(
        widget.coverUrl,
        headers: musicImageHeaders(widget.coverUrl),
      ),
      brightness: Brightness.dark,
    ).then<ColorScheme?>((scheme) => scheme).catchError((_) => null);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return FutureBuilder<ColorScheme?>(
      future: _schemeFuture,
      builder: (context, snapshot) {
        final seed = snapshot.data?.primary ?? scheme.primary;
        final top = Color.alphaBlend(
          seed.withValues(alpha: dark ? 0.55 : 0.35),
          scheme.surface,
        );
        return Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [top, scheme.surface],
            ),
          ),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _cover(context),
                  const SizedBox(width: 20),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w800,
                              height: 1.2,
                            ),
                          ),
                          if (widget.creator.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                CircleAvatar(
                                  radius: 13,
                                  backgroundColor: scheme.primaryContainer,
                                  backgroundImage:
                                      widget.creatorAvatar.isEmpty
                                      ? null
                                      : NetworkImage(
                                          widget.creatorAvatar,
                                          headers: musicImageHeaders(
                                            widget.creatorAvatar,
                                          ),
                                        ),
                                  onBackgroundImageError:
                                      widget.creatorAvatar.isEmpty
                                      ? null
                                      : (_, _) {},
                                  child: widget.creatorAvatar.isEmpty
                                      ? const Icon(
                                          Icons.person_rounded,
                                          size: 15,
                                        )
                                      : null,
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    widget.creator,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: scheme.onSurface.withValues(
                                        alpha: 0.75,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              if (widget.platform.isNotEmpty) ...[
                                musicPlatformBadge(widget.platform),
                                const SizedBox(width: 8),
                              ],
                              Flexible(
                                child: Text(
                                  zh(widget.meta),
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: scheme.onSurface.withValues(
                                      alpha: 0.7,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              if (widget.tags.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final tag in widget.tags)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest.withValues(
                            alpha: 0.7,
                          ),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          zh(tag),
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurface.withValues(alpha: 0.75),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              if (widget.intro.trim().isNotEmpty) ...[
                const SizedBox(height: 14),
                InkWell(
                  onTap: () => showDialog<void>(
                    context: context,
                    builder: (context) => AlertDialog(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(28),
                      ),
                      title: Text(widget.title),
                      content: SingleChildScrollView(
                        child: Text(
                          widget.intro.trim(),
                          style: const TextStyle(fontSize: 15, height: 1.6),
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: Text(zh('关闭')),
                        ),
                      ],
                    ),
                  ),
                  child: RichText(
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    text: TextSpan(
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.5,
                        color: scheme.onSurface.withValues(alpha: 0.75),
                      ),
                      children: [
                        TextSpan(text: widget.intro.trim()),
                        TextSpan(
                          text: zh('  展开'),
                          style: TextStyle(color: scheme.primary),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if (widget.showActions) ...[
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(28),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed: widget.onPlayAll,
                      icon: const Icon(Icons.play_arrow_rounded, size: 26),
                      label: Text(zh('播放全部')),
                    ),
                  ),
                  const SizedBox(width: 12),
                  _circleButton(
                    context,
                    Icons.shuffle_rounded,
                    widget.onShuffle,
                  ),
                    if (widget.favorite != null) ...[
                      const SizedBox(width: 12),
                      _circleButton(
                        context,
                        widget.favorite!
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        widget.onToggleFavorite,
                        active: widget.favorite!,
                      ),
                    ],
                  ],
                ),
              ],
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  Widget _circleButton(
    BuildContext context,
    IconData icon,
    VoidCallback? onPressed, {
    bool active = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 52,
      height: 52,
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          padding: EdgeInsets.zero,
          shape: const CircleBorder(),
          side: BorderSide(
            color: scheme.onSurface.withValues(alpha: 0.35),
          ),
          foregroundColor: active ? scheme.primary : scheme.onSurface,
        ),
        onPressed: onPressed,
        child: Icon(icon, size: 24),
      ),
    );
  }

  Widget _cover(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const size = 136.0;
    final radius = widget.roundCover ? size / 2 : 18.0;
    final cover = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: widget.coverUrl.isEmpty
          ? Container(
              width: size,
              height: size,
              color: scheme.primaryContainer,
              child: Icon(
                widget.roundCover
                    ? Icons.person_rounded
                    : Icons.queue_music_rounded,
                size: 56,
              ),
            )
          : musicNetworkImage(
              widget.coverUrl,
              width: size,
              height: size,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                width: size,
                height: size,
                color: scheme.primaryContainer,
                child: const Icon(Icons.queue_music_rounded, size: 56),
              ),
            ),
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (!widget.roundCover)
          Positioned(
            right: -14,
            top: 10,
            child: Container(
              width: size - 20,
              height: size - 20,
              decoration: const BoxDecoration(
                color: Color(0xFF141414),
                shape: BoxShape.circle,
              ),
              child: Center(
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: scheme.surface,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          ),
        Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: cover,
        ),
        if (widget.playCountText.isNotEmpty)
          Positioned(
            right: 8,
            bottom: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                widget.playCountText,
                style: const TextStyle(color: Colors.white, fontSize: 11),
              ),
            ),
          ),
      ],
    );
  }
}

/// 详情页歌曲列表小标题：「歌曲列表  N」。
Widget musicSongListTitle(BuildContext context, int count) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          zh('歌曲列表'),
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
        ),
        const SizedBox(width: 8),
        Text(
          '$count',
          style: TextStyle(
            color: Theme.of(
              context,
            ).colorScheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
      ],
    ),
  );
}

/// 随机播放：切到随机模式并从随机一首开始。
void playShuffled(
  BuildContext context,
  MusicStore store,
  List<MusicSong> songs,
) {
  if (songs.isEmpty) return;
  final player = MusicPlayerController.instance;
  if (player.mode != MusicPlayMode.shuffle) {
    player.mode = MusicPlayMode.shuffle;
  }
  _play(context, store, songs, Random().nextInt(songs.length));
}

/// 通用歌曲列表页（我喜欢/最近/下载）。
class MusicSongListPage extends StatelessWidget {
  const MusicSongListPage({
    super.key,
    required this.store,
    required this.title,
    required this.songs,
    this.onClear,
  });

  final MusicStore store;
  final String title;
  final List<MusicSong> songs;

  /// 非空时右上角显示「清空」（最近播放用）。
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBody: true,
      appBar: AppBar(
        title: Text(zh(title)),
        actions: [
          if (onClear != null && songs.isNotEmpty)
            TextButton(
              onPressed: () async {
                final confirmed = await showDialog<bool>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: Text(zh('清空$title？')),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(false),
                        child: Text(zh('取消')),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.of(context).pop(true),
                        child: Text(zh('清空')),
                      ),
                    ],
                  ),
                );
                if (confirmed == true) {
                  onClear!();
                  if (context.mounted) Navigator.of(context).pop();
                }
              },
              child: Text(zh('清空')),
            ),
        ],
      ),
      body: songs.isEmpty
          ? Center(child: Text(zh('还没有歌曲')))
          : ListView.builder(
              padding: const EdgeInsets.only(bottom: 112),
              itemCount: songs.length,
              itemBuilder: (context, index) => MusicSongTile(
                store: store,
                song: songs[index],
                index: index,
                onTap: () => _play(context, store, songs, index),
              ),
            ),
      bottomNavigationBar: MiniPlayerBar(store: store),
    );
  }
}

/// 搜索页（照慕夏）：顶部返回 + 搜索框（左侧「综合▾」范围下拉，
/// 综合=同时搜所有平台，选单平台只搜该平台）+ 搜索按钮；
/// 页签 单曲/专辑/歌手/歌单/MV/歌词；平台彩色胶囊小狗/小易/
/// 小Q/小酷；搜索历史落盘；结果行封面+名+歌手·时长+色标。
class MusicSearchPage extends StatefulWidget {
  const MusicSearchPage({super.key, required this.store});
  final MusicStore store;

  @override
  State<MusicSearchPage> createState() => _MusicSearchPageState();
}

class _MusicSearchPageState extends State<MusicSearchPage> {
  static const _types = <String>['单曲', '专辑', '歌手', '歌单', 'MV', '歌词'];
  static const _platformOrder = <String>['kg', 'wy', 'tx', 'kw'];

  final _controller = TextEditingController();

  /// 搜索范围：all 综合 / kg wy tx kw 单平台。
  var _scope = 'all';
  var _type = 0;
  var _loading = false;
  String? _error;
  var _searched = false;
  List<MusicSong> _songs = [];
  List<MusicPlaylist> _albums = [];
  List<MusicArtist> _artists = [];
  List<MusicPlaylist> _playlists = [];
  List<MusicMv> _mvs = [];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final keyword = _controller.text.trim();
    if (keyword.isEmpty) return;
    FocusScope.of(context).unfocus();
    widget.store.recordSearch(keyword);
    setState(() {
      _loading = true;
      _error = null;
      _searched = true;
    });
    try {
      final api = CatalogApi.instance;
      // 综合 = 四平台并行（单平台失败不拖垮）；
      // 歌词只有网易/QQ 有接口。
      final platforms = _scope == 'all'
          ? (_type == 5
                ? const ['wy', 'tx']
                : const ['kg', 'wy', 'tx', 'kw'])
          : [_scope];
      Future<List<T>> merge<T>(
        Future<List<T>> Function(String platform) run,
      ) async {
        final lists = await Future.wait([
          for (final platform in platforms)
            run(platform).catchError((_) => <T>[]),
        ]);
        // 交错合并，各平台结果都露头。
        final merged = <T>[];
        for (var i = 0; ; i++) {
          var added = false;
          for (final list in lists) {
            if (i < list.length) {
              merged.add(list[i]);
              added = true;
            }
          }
          if (!added) break;
        }
        if (merged.isEmpty && platforms.length == 1) {
          // 单平台再跑一次把真实错误抛给 UI。
          return run(platforms.first);
        }
        return merged;
      }

      switch (_type) {
        case 1:
          _albums = await merge((p) => api.searchAlbums(p, keyword));
        case 2:
          _artists = await merge((p) => api.searchArtists(p, keyword));
        case 3:
          _playlists = await merge((p) => api.searchPlaylists(p, keyword));
        case 4:
          _mvs = await merge((p) => api.searchMvs(p, keyword));
        case 5:
          _songs = await merge((p) => api.searchLyrics(p, keyword));
        default:
          _songs = await merge((p) => api.search(p, keyword));
      }
      if (mounted) setState(() {});
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _switchScope(String scope) {
    if (_scope == scope) return;
    setState(() => _scope = scope);
    if (_controller.text.trim().isNotEmpty && _searched) _search();
  }

  /// 「综合▾」范围下拉（照慕夏大圆角卡：综合带勾 + 色点平台列表）。
  Future<void> _pickScope() async {
    final scheme = Theme.of(context).colorScheme;
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                zh('搜索范围'),
                style: TextStyle(
                  fontSize: 13,
                  color: scheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
              const SizedBox(height: 12),
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => Navigator.of(context).pop('all'),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: _scope == 'all'
                        ? scheme.primaryContainer.withValues(alpha: 0.55)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.grid_view_rounded,
                          color: scheme.primary,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              zh('综合'),
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: _scope == 'all'
                                    ? scheme.primary
                                    : null,
                              ),
                            ),
                            Text(
                              zh('同时搜索所有已启用音源'),
                              style: TextStyle(
                                fontSize: 13,
                                color: scheme.onSurface.withValues(
                                  alpha: 0.65,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (_scope == 'all')
                        Icon(Icons.check_rounded, color: scheme.primary),
                    ],
                  ),
                ),
              ),
              const Divider(height: 24),
              for (final platform in _platformOrder)
                InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => Navigator.of(context).pop(platform),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 13,
                    ),
                    decoration: BoxDecoration(
                      color: _scope == platform
                          ? scheme.surfaceContainerHigh
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            color: musicPlatformColor(platform),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Text(
                          zh(platformShortName(platform)),
                          style: const TextStyle(fontSize: 16),
                        ),
                        const Spacer(),
                        if (_scope == platform)
                          Icon(Icons.check_rounded, color: scheme.primary),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked != null) _switchScope(picked);
  }

  void _switchType(int type) {
    if (_type == type) return;
    setState(() => _type = type);
    if (_controller.text.trim().isNotEmpty) _search();
  }

  void _switchPlatform(String platform) => _switchScope(platform);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      extendBody: true,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 12, 4),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Container(
                      height: 48,
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: scheme.onSurface.withValues(alpha: 0.15),
                        ),
                      ),
                      child: Row(
                        children: [
                          InkWell(
                            borderRadius: BorderRadius.circular(20),
                            onTap: _pickScope,
                            child: Container(
                              margin: const EdgeInsets.all(4),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    zh(
                                      _scope == 'all'
                                          ? '综合'
                                          : platformShortName(_scope),
                                    ),
                                    style: TextStyle(
                                      color: scheme.onPrimaryContainer,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Icon(
                                    Icons.arrow_drop_down_rounded,
                                    size: 18,
                                    color: scheme.onPrimaryContainer,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Expanded(
                            child: TextField(
                              controller: _controller,
                              autofocus: true,
                              decoration: InputDecoration(
                                hintText: zh('搜索歌名 / 歌手'),
                                border: InputBorder.none,
                                isDense: true,
                              ),
                              textInputAction: TextInputAction.search,
                              onChanged: (_) => setState(() {}),
                              onSubmitted: (_) => _search(),
                            ),
                          ),
                          if (_controller.text.isNotEmpty)
                            IconButton(
                              icon: const Icon(Icons.close_rounded, size: 20),
                              onPressed: () => setState(_controller.clear),
                            ),
                          Padding(
                            padding: const EdgeInsets.all(4),
                            child: FilledButton(
                              style: FilledButton.styleFrom(
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                ),
                              ),
                              onPressed: _search,
                              child: Text(zh('搜索')),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // 页签
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  for (var i = 0; i < _types.length; i++)
                    InkWell(
                      onTap: () => _switchType(i),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              width: 3,
                              color: _type == i
                                  ? scheme.primary
                                  : Colors.transparent,
                            ),
                          ),
                        ),
                        child: Text(
                          zh(_types[i]),
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: _type == i
                                ? FontWeight.w700
                                : FontWeight.normal,
                            color: _type == i
                                ? scheme.primary
                                : scheme.onSurface.withValues(alpha: 0.75),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // 平台彩色胶囊
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  for (final platform in _platformOrder)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(22),
                        onTap: () => _switchPlatform(platform),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: musicPlatformColor(platform),
                            borderRadius: BorderRadius.circular(22),
                            border: Border.all(
                              width: 2,
                              color: _scope == platform
                                  ? scheme.onSurface
                                  : Colors.transparent,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_scope == platform) ...[
                                const Icon(
                                  Icons.check_rounded,
                                  size: 16,
                                  color: Colors.white,
                                ),
                                const SizedBox(width: 4),
                              ],
                              Text(
                                zh(platformShortName(platform)),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(child: _results(context)),
          ],
        ),
      ),
      bottomNavigationBar: MiniPlayerBar(store: widget.store),
    );
  }

  Widget _results(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error!, textAlign: TextAlign.center),
        ),
      );
    }
    if (!_searched) return _history(context);
    final empty = switch (_type) {
      1 => _albums.isEmpty,
      2 => _artists.isEmpty,
      3 => _playlists.isEmpty,
      4 => _mvs.isEmpty,
      _ => _songs.isEmpty,
    };
    if (empty) return Center(child: Text(zh('没有搜到，换个关键词或平台试试')));
    return switch (_type) {
      1 => ListView.builder(
        padding: const EdgeInsets.only(bottom: 112),
        itemCount: _albums.length,
        itemBuilder: (context, index) {
          final album = _albums[index];
          return _resultTile(
            context,
            coverUrl: album.coverUrl,
            title: album.name,
            subtitle: [
              if (album.creator.isNotEmpty) album.creator,
              if (album.songCount > 0) '${album.songCount} 首',
            ].join(' · '),
            platform: album.platform,
            icon: Icons.album_rounded,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    MusicAlbumPage(store: widget.store, album: album),
              ),
            ),
          );
        },
      ),
      2 => ListView.builder(
        padding: const EdgeInsets.only(bottom: 112),
        itemCount: _artists.length,
        itemBuilder: (context, index) {
          final artist = _artists[index];
          return _resultTile(
            context,
            coverUrl: artist.coverUrl,
            title: artist.name,
            subtitle: platformName(artist.platform),
            platform: artist.platform,
            icon: Icons.person_rounded,
            roundCover: true,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    MusicArtistPage(store: widget.store, artist: artist),
              ),
            ),
          );
        },
      ),
      3 => ListView.builder(
        padding: const EdgeInsets.only(bottom: 112),
        itemCount: _playlists.length,
        itemBuilder: (context, index) {
          final playlist = _playlists[index];
          return _resultTile(
            context,
            coverUrl: playlist.coverUrl,
            title: playlist.name,
            subtitle: [
              if (playlist.creator.isNotEmpty) playlist.creator,
              if (playlist.songCount > 0) '${playlist.songCount} 首',
              if (playlist.playCount > 0) '${playlist.playCountText} 播放',
            ].join(' · '),
            platform: playlist.platform,
            icon: Icons.queue_music_rounded,
            onTap: () => openPlaylist(context, widget.store, playlist),
          );
        },
      ),
      4 => ListView.builder(
        padding: const EdgeInsets.only(bottom: 112),
        itemCount: _mvs.length,
        itemBuilder: (context, index) {
          final mv = _mvs[index];
          return _resultTile(
            context,
            coverUrl: mv.coverUrl,
            title: mv.name,
            subtitle: [
              if (mv.singer.isNotEmpty) mv.singer,
              if (mv.durationText.isNotEmpty) mv.durationText,
            ].join(' · '),
            platform: mv.platform,
            icon: Icons.movie_rounded,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => MusicMvPage(store: widget.store, mv: mv),
              ),
            ),
          );
        },
      ),
      _ => ListView.builder(
        padding: const EdgeInsets.only(bottom: 112),
        itemCount: _songs.length,
        itemBuilder: (context, index) => MusicSongTile(
          store: widget.store,
          song: _songs[index],
          platformBadge: true,
          onTap: () => _play(context, widget.store, _songs, index),
        ),
      ),
    };
  }

  /// 搜索历史（照慕夏）：标题+清空，胶囊行点词重搜、× 单删；
  /// 无历史时显示提示文案。
  Widget _history(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final history = widget.store.searchHistory;
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 112),
          children: [
            if (history.isNotEmpty) ...[
              Row(
                children: [
                  Text(
                    zh('搜索历史'),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const Spacer(),
                  InkWell(
                    onTap: widget.store.clearSearchHistory,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.delete_outline_rounded,
                          size: 18,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          zh('清空'),
                          style: TextStyle(color: scheme.primary),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              for (final word in history)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(24),
                    onTap: () {
                      _controller.text = word;
                      _search();
                    },
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(18, 14, 8, 14),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.history_rounded,
                            size: 20,
                            color: scheme.onSurface.withValues(alpha: 0.6),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              word,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 16),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close_rounded, size: 20),
                            onPressed: () =>
                                widget.store.removeSearch(word),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 28),
            ],
            Center(
              child: Container(
                width: 44,
                height: 3,
                decoration: BoxDecoration(
                  color: const Color(0xFFE8A13A),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              zh('输入歌名或歌手，可搜单曲、专辑、歌手、歌单、MV 和歌词'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                height: 1.6,
                color: scheme.onSurface.withValues(alpha: 0.7),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _resultTile(
    BuildContext context, {
    required String coverUrl,
    required String title,
    required String subtitle,
    required String platform,
    required IconData icon,
    required VoidCallback onTap,
    bool roundCover = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(roundCover ? 24 : 10),
        child: coverUrl.isEmpty
            ? Container(
                width: 48,
                height: 48,
                color: scheme.primaryContainer,
                child: Icon(icon),
              )
            : musicNetworkImage(
                coverUrl,
                width: 48,
                height: 48,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Container(
                  width: 48,
                  height: 48,
                  color: scheme.primaryContainer,
                  child: Icon(icon),
                ),
              ),
      ),
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Row(
        children: [
          if (subtitle.isNotEmpty)
            Flexible(
              child: Text(
                zh(subtitle),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: musicPlatformColor(platform),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              zh(platformShortName(platform)),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: onTap,
    );
  }
}

/// 歌单广场页（照慕夏）：顶部平台页签小狗榜/小易榜/小酷榜/小Q榜，
/// 下面各平台自己的分类胶囊，三列网格封面+热度角标+播放钮。
class MusicPlaylistSquarePage extends StatefulWidget {
  const MusicPlaylistSquarePage({super.key, required this.store});
  final MusicStore store;

  @override
  State<MusicPlaylistSquarePage> createState() =>
      _MusicPlaylistSquarePageState();
}

class _MusicPlaylistSquarePageState extends State<MusicPlaylistSquarePage> {
  static const _platforms = <String>['kg', 'wy', 'kw', 'tx'];

  var _platform = 'kg';
  List<MusicPlaylistCategory> _categories = const [
    MusicPlaylistCategory('', '全部'),
  ];
  var _categoryId = '';
  List<MusicPlaylist> _playlists = [];
  var _page = 1;
  var _loading = true;
  var _loadingMore = false;
  var _hasMore = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadCategories();
    _load(reset: true);
  }

  Future<void> _loadCategories() async {
    final platform = _platform;
    try {
      final categories = await CatalogApi.instance.playlistCategories(
        platform,
      );
      if (!mounted || platform != _platform) return;
      setState(() => _categories = categories);
    } catch (_) {
      // 分类拉不到只留「全部」，不挡歌单。
    }
  }

  Future<void> _load({bool reset = false}) async {
    if (reset) {
      _page = 1;
      _hasMore = true;
      setState(() {
        _loading = true;
        _error = null;
      });
    } else {
      if (_loadingMore || !_hasMore) return;
      setState(() => _loadingMore = true);
    }
    final platform = _platform;
    final categoryId = _categoryId;
    try {
      final page = await CatalogApi.instance.hotPlaylists(
        platform,
        page: _page,
        categoryId: categoryId,
      );
      if (!mounted || platform != _platform || categoryId != _categoryId) {
        return;
      }
      setState(() {
        if (reset) {
          _playlists = page;
        } else {
          final seen = _playlists.map((p) => p.id).toSet();
          _playlists = [
            ..._playlists,
            ...page.where((p) => seen.add(p.id)),
          ];
        }
        _hasMore = page.isNotEmpty;
        _page++;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  void _switchPlatform(String platform) {
    if (_platform == platform) return;
    setState(() {
      _platform = platform;
      _categoryId = '';
      _categories = const [MusicPlaylistCategory('', '全部')];
      _playlists = [];
    });
    _loadCategories();
    _load(reset: true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      extendBody: true,
      appBar: AppBar(title: Text(zh('歌单广场'))),
      body: Column(
        children: [
          // 平台页签（胶囊选中态，照慕夏）
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(28),
              ),
              child: Row(
                children: [
                  for (final platform in _platforms)
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(24),
                        onTap: () => _switchPlatform(platform),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          decoration: BoxDecoration(
                            color: _platform == platform
                                ? scheme.primaryContainer
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(24),
                          ),
                          child: Text(
                            zh('${platformShortName(platform)}榜'),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: _platform == platform
                                  ? FontWeight.w700
                                  : FontWeight.normal,
                              color: _platform == platform
                                  ? scheme.onPrimaryContainer
                                  : scheme.onSurface.withValues(alpha: 0.7),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          // 分类胶囊（各平台自己的分类）
          SizedBox(
            height: 46,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _categories.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final category = _categories[index];
                final selected = _categoryId == category.id;
                return InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: () {
                    if (selected) return;
                    setState(() {
                      _categoryId = category.id;
                      _playlists = [];
                    });
                    _load(reset: true);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: selected
                          ? scheme.primaryContainer.withValues(alpha: 0.6)
                          : scheme.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: selected
                            ? scheme.primary
                            : scheme.onSurface.withValues(alpha: 0.15),
                      ),
                    ),
                    child: Text(
                      zh(category.name),
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.normal,
                        color: selected ? scheme.primary : null,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null && _playlists.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Text(_error!, textAlign: TextAlign.center),
                        ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: () => _load(reset: true),
                          child: Text(zh('重试')),
                        ),
                      ],
                    ),
                  )
                : NotificationListener<ScrollNotification>(
                    onNotification: (notification) {
                      if (notification.metrics.pixels >
                          notification.metrics.maxScrollExtent - 600) {
                        _load();
                      }
                      return false;
                    },
                    child: GridView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 112),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            crossAxisSpacing: 12,
                            mainAxisSpacing: 16,
                            childAspectRatio: 0.72,
                          ),
                      itemCount: _playlists.length + (_loadingMore ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index >= _playlists.length) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }
                        return _card(context, _playlists[index]);
                      },
                    ),
                  ),
          ),
        ],
      ),
      bottomNavigationBar: MiniPlayerBar(store: widget.store),
    );
  }

  Widget _card(BuildContext context, MusicPlaylist playlist) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => openPlaylist(context, widget.store, playlist),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: playlist.coverUrl.isEmpty
                      ? Container(
                          color: scheme.primaryContainer,
                          child: const Icon(
                            Icons.queue_music_rounded,
                            size: 44,
                          ),
                        )
                      : musicNetworkImage(
                          playlist.coverUrl,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Container(
                            color: scheme.primaryContainer,
                            child: const Icon(
                              Icons.queue_music_rounded,
                              size: 44,
                            ),
                          ),
                        ),
                ),
                if (playlist.playCount > 0)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.local_fire_department_rounded,
                            color: Colors.white,
                            size: 12,
                          ),
                          const SizedBox(width: 2),
                          Text(
                            playlist.playCountText,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                Positioned(
                  right: 6,
                  bottom: 6,
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.45),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 19,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            playlist.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13),
          ),
        ],
      ),
    );
  }
}

/// 歌单详情（平台歌单拉歌曲，本地歌单直接用存的）。
class MusicPlaylistDetailPage extends StatefulWidget {
  const MusicPlaylistDetailPage({
    super.key,
    required this.store,
    required this.playlist,
  });

  final MusicStore store;
  final MusicPlaylist playlist;

  @override
  State<MusicPlaylistDetailPage> createState() =>
      _MusicPlaylistDetailPageState();
}

class _MusicPlaylistDetailPageState extends State<MusicPlaylistDetailPage> {
  List<MusicSong> _songs = [];
  late MusicPlaylist _playlist = widget.playlist;
  var _loading = true;
  String? _error;

  /// 歌单内搜索（只过滤本歌单，和广场搜索不同）。
  var _searching = false;
  final _searchController = TextEditingController();
  var _keyword = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (widget.playlist.local) {
      setState(() {
        _songs = widget.playlist.songs;
        _loading = false;
      });
      return;
    }
    // 创建者/简介等信息单独补，失败不影响歌曲。
    CatalogApi.instance.playlistInfo(widget.playlist).then((info) {
      if (mounted) setState(() => _playlist = info);
    });
    try {
      final songs = await CatalogApi.instance.playlistSongs(
        widget.playlist.platform,
        widget.playlist.id,
      );
      if (!mounted) return;
      setState(() {
        _songs = songs;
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

  List<MusicSong> get _visibleSongs {
    final keyword = _keyword.trim().toLowerCase();
    if (keyword.isEmpty) return _songs;
    return _songs
        .where(
          (song) =>
              song.name.toLowerCase().contains(keyword) ||
              song.singer.toLowerCase().contains(keyword),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final playlist = _playlist;
    final favId = 'fav-playlist-${playlist.platform}-${playlist.id}';
    final visible = _visibleSongs;
    return Scaffold(
      extendBody: true,
      appBar: AppBar(
        title: _searching
            ? TextField(
                controller: _searchController,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: zh('搜索歌单内歌曲'),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24),
                  ),
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                ),
                onChanged: (value) => setState(() => _keyword = value),
              )
            : Text(zh('歌单')),
        actions: [
          IconButton(
            icon: Icon(
              _searching ? Icons.close_rounded : Icons.search_rounded,
            ),
            onPressed: () => setState(() {
              _searching = !_searching;
              if (!_searching) {
                _keyword = '';
                _searchController.clear();
              }
            }),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: _load, child: Text(zh('重试'))),
                  ],
                ),
              ),
            )
          : ListenableBuilder(
              listenable: widget.store,
              builder: (context, _) => ListView(
                padding: const EdgeInsets.only(bottom: 112),
                children: [
                  MusicDetailHeader(
                    title: playlist.name,
                    coverUrl: playlist.coverUrl,
                    platform: playlist.platform,
                    creator: playlist.creator,
                    creatorAvatar: playlist.creatorAvatar,
                    tags: playlist.tags,
                    meta:
                        '${_songs.length} 首'
                        '${playlist.playCount > 0 ? ' · ${playlist.playCountText} 播放' : ''}',
                    intro: playlist.intro,
                    playCountText: playlist.playCount > 0
                        ? playlist.playCountText
                        : '',
                    onPlayAll: _songs.isEmpty
                        ? null
                        : () => _play(context, widget.store, _songs, 0),
                    onShuffle: _songs.isEmpty
                        ? null
                        : () => playShuffled(context, widget.store, _songs),
                    favorite: playlist.local
                        ? null
                        : widget.store.playlists.any((p) => p.id == favId),
                    onToggleFavorite: playlist.local
                        ? null
                        : () {
                            if (widget.store.playlists.any(
                              (p) => p.id == favId,
                            )) {
                              widget.store.removePlaylist(favId);
                            } else {
                              widget.store.savePlaylist(
                                MusicPlaylist(
                                  id: favId,
                                  name: playlist.name,
                                  coverUrl: playlist.coverUrl,
                                  playCount: playlist.playCount,
                                  songCount: _songs.length,
                                  intro: playlist.intro,
                                  songs: _songs,
                                  local: true,
                                  platform: playlist.platform,
                                  creator: playlist.creator,
                                  creatorAvatar: playlist.creatorAvatar,
                                  tags: playlist.tags,
                                ),
                              );
                            }
                          },
                  ),
                  musicSongListTitle(context, visible.length),
                  if (visible.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(32),
                      child: Center(child: Text(zh('歌单里没有这首歌'))),
                    ),
                  for (var i = 0; i < visible.length; i++)
                    MusicSongTile(
                      store: widget.store,
                      song: visible[i],
                      onTap: () => _play(
                        context,
                        widget.store,
                        _songs,
                        _songs.indexOf(visible[i]),
                      ),
                    ),
                ],
              ),
            ),
      bottomNavigationBar: MiniPlayerBar(store: widget.store),
    );
  }
}

class MusicRankPage extends StatefulWidget {
  const MusicRankPage({
    super.key,
    required this.store,
    required this.platform,
    required this.rank,
  });

  final MusicStore store;
  final String platform;
  final MusicRank rank;

  @override
  State<MusicRankPage> createState() => _MusicRankPageState();
}

class _MusicRankPageState extends State<MusicRankPage> {
  List<MusicSong> _songs = [];
  var _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    CatalogApi.instance
        .rankSongs(widget.platform, widget.rank.id)
        .then((songs) {
          if (mounted) {
            setState(() {
              _songs = songs;
              _loading = false;
            });
          }
        })
        .catchError((Object error) {
          if (mounted) {
            setState(() {
              _error = '$error';
              _loading = false;
            });
          }
        });
  }

  @override
  Widget build(BuildContext context) {
    final rank = widget.rank;
    final favId = 'fav-rank-${widget.platform}-${rank.id}';
    return Scaffold(
      extendBody: true,
      appBar: AppBar(title: Text(zh('榜单'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () {
                        setState(() {
                          _loading = true;
                          _error = null;
                        });
                        CatalogApi.instance
                            .rankSongs(widget.platform, rank.id)
                            .then((songs) {
                              if (mounted) {
                                setState(() {
                                  _songs = songs;
                                  _loading = false;
                                });
                              }
                            })
                            .catchError((Object error) {
                              if (mounted) {
                                setState(() {
                                  _error = '$error';
                                  _loading = false;
                                });
                              }
                            });
                      },
                      child: Text(zh('重试')),
                    ),
                  ],
                ),
              ),
            )
          : ListenableBuilder(
              listenable: widget.store,
              builder: (context, _) => ListView(
                padding: const EdgeInsets.only(bottom: 112),
                children: [
                  MusicDetailHeader(
                    title: rank.name,
                    coverUrl: rank.coverUrl,
                    platform: widget.platform,
                    meta:
                        '${_songs.isNotEmpty ? _songs.length : rank.songCount} 首'
                        '${rank.updateFrequency.isEmpty ? '' : ' · ${rank.updateFrequency}'}',
                    intro: rank.intro,
                    playCountText: rank.playCount > 0
                        ? rank.playCountText
                        : '',
                    onPlayAll: _songs.isEmpty
                        ? null
                        : () => _play(context, widget.store, _songs, 0),
                    onShuffle: _songs.isEmpty
                        ? null
                        : () => playShuffled(context, widget.store, _songs),
                    favorite: widget.store.playlists.any(
                      (p) => p.id == favId,
                    ),
                    onToggleFavorite: () {
                      if (widget.store.playlists.any((p) => p.id == favId)) {
                        widget.store.removePlaylist(favId);
                      } else {
                        widget.store.savePlaylist(
                          MusicPlaylist(
                            id: favId,
                            name: rank.name,
                            coverUrl: rank.coverUrl,
                            songs: _songs,
                            local: true,
                            platform: widget.platform,
                          ),
                        );
                      }
                    },
                  ),
                  musicSongListTitle(context, _songs.length),
                  for (var i = 0; i < _songs.length; i++)
                    MusicSongTile(
                      store: widget.store,
                      song: _songs[i],
                      index: i,
                      onTap: () => _play(context, widget.store, _songs, i),
                    ),
                ],
              ),
            ),
      bottomNavigationBar: MiniPlayerBar(store: widget.store),
    );
  }
}

/// 歌单页签：新建 / 导入（网易/QQ/酷狗/酷我链接识别）。
class MusicPlaylistsPage extends StatelessWidget {
  const MusicPlaylistsPage({super.key, required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        extendBody: true,
        appBar: AppBar(
          // 页签页不是子页面：不自动生成返回箭头（否则 pop 回大厅），
          // 返回键由 MusicAppPage 的 PopScope 拦截回广场首页。
          automaticallyImplyLeading: false,
          title: Text(zh('歌单')),
          actions: [
            IconButton(
              icon: const Icon(Icons.link_rounded),
              tooltip: zh('导入歌单'),
              onPressed: () => _import(context),
            ),
            IconButton(
              icon: const Icon(Icons.create_new_folder_rounded),
              tooltip: zh('新建歌单'),
              onPressed: () => _create(context),
            ),
          ],
        ),
        body: store.playlists.isEmpty
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.queue_music_rounded, size: 64),
                    const SizedBox(height: 16),
                    Text(zh('还没有自己的歌单')),
                    const SizedBox(height: 8),
                    Text(
                      zh('新建一个歌单，或粘贴网易/QQ/酷狗/酷我的歌单链接导入'),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FilledButton(
                          onPressed: () => _create(context),
                          child: Text(zh('新建歌单')),
                        ),
                        const SizedBox(width: 12),
                        OutlinedButton(
                          onPressed: () => _import(context),
                          child: Text(zh('导入歌单')),
                        ),
                      ],
                    ),
                  ],
                ),
              )
            : ListView.builder(
                // 页签页底部留白让过主页一体式毛玻璃底栏。
                padding: const EdgeInsets.only(bottom: 160),
                itemCount: store.playlists.length,
                itemBuilder: (context, index) {
                  final playlist = store.playlists[index];
                  return ListTile(
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: playlist.coverUrl.isEmpty
                          ? Container(
                              width: 52,
                              height: 52,
                              color: Theme.of(
                                context,
                              ).colorScheme.primaryContainer,
                              child: const Icon(Icons.queue_music_rounded),
                            )
                          : musicNetworkImage(
                              playlist.coverUrl,
                              width: 52,
                              height: 52,
                              fit: BoxFit.cover,
                            ),
                    ),
                    title: Text(playlist.name),
                    subtitle: Text(zh('${playlist.songs.length} 首')),
                    trailing: PopupMenuButton<String>(
                      onSelected: (action) {
                        if (action == 'delete') {
                          store.removePlaylist(playlist.id);
                        }
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: 'delete',
                          child: Text(zh('删除歌单')),
                        ),
                      ],
                    ),
                    onTap: () => openPlaylist(context, store, playlist),
                  );
                },
              ),
      ),
    );
  }

  Future<void> _create(BuildContext context) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zh('新建歌单')),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: zh('歌单名称')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: Text(zh('创建')),
          ),
        ],
      ),
    );
    if (name != null && name.isNotEmpty) store.createPlaylist(name);
  }

  Future<void> _import(BuildContext context) async {
    final controller = TextEditingController();
    var platform = 'kg';
    final input = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(zh('导入歌单')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                zh('粘贴网易/QQ/酷狗/酷我的歌单分享链接自动识别；只填歌单 ID 时先选平台。'),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  for (final item in musicPlatforms)
                    ChoiceChip(
                      label: Text(zh(item.name)),
                      selected: platform == item.id,
                      onSelected: (_) => setState(() => platform = item.id),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                decoration: InputDecoration(hintText: zh('歌单链接或 ID')),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(zh('取消')),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(context).pop(controller.text.trim()),
              child: Text(zh('导入')),
            ),
          ],
        ),
      ),
    );
    if (input == null || input.isEmpty || !context.mounted) return;
    final parsed = CatalogApi.instance.parsePlaylistImport(
      input,
      fallbackPlatform: platform,
    );
    if (parsed == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            zh(
              CatalogApi.instance.looksLikeKugouCode(input)
                  ? '酷狗码暂不支持，请粘贴歌单分享链接'
                  : '识别不了这个链接',
            ),
          ),
        ),
      );
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(SnackBar(content: Text(zh('正在导入…'))));
    try {
      // 拉全详情（真名/封面/创建者/简介/标签）+ 全部歌曲再存，
      // 不再只拉第一页、拼「平台歌单 id」当名字。
      final playlist = await CatalogApi.instance.importPlaylist(
        parsed.$1,
        parsed.$2,
      );
      store.savePlaylist(playlist);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            zh('已导入「${playlist.name}」${playlist.songs.length} 首'),
          ),
        ),
      );
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('$error')));
    }
  }
}

/// 本地页签：MediaStore 扫全机音频（照慕夏）。
/// 触发时机（hao 纠正）：进页不自动弹权限——先静默查，已授权
/// 直接扫；未授权显示「扫描本地音乐」按钮，点扫描/刷新才弹
/// 系统权限「请求访问您的音乐与音频」，拒绝给去设置入口。
class MusicLocalPage extends StatefulWidget {
  const MusicLocalPage({super.key, required this.store, this.active = false});
  final MusicStore store;

  /// 页签是否当前显示（IndexedStack 会预建所有页，靠它判断进页）。
  final bool active;

  @override
  State<MusicLocalPage> createState() => _MusicLocalPageState();
}

class _MusicLocalPageState extends State<MusicLocalPage>
    with WidgetsBindingObserver {
  static const _channel = MethodChannel('duanju/device');

  List<MusicSong>? _songs;
  var _scanning = false;
  var _denied = false;
  var _checkedOnce = false;
  var _query = '';
  var _sortAsc = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.active) _enter();
  }

  @override
  void didUpdateWidget(MusicLocalPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _enter();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从系统设置改完权限回来：静默重查，已授权自动扫。
    if (state == AppLifecycleState.resumed && _denied && widget.active) {
      _enter();
    }
  }

  /// 进页：只静默查权限，不弹框。已授权直接扫描；
  /// 未授权停在空状态，等用户点扫描才申请。
  Future<void> _enter() async {
    if (_scanning) return;
    var granted = false;
    try {
      granted =
          await _channel.invokeMethod<bool>('checkAudioPermission') ?? false;
    } catch (_) {}
    if (!mounted) return;
    setState(() => _checkedOnce = true);
    if (granted) {
      _denied = false;
      await _scan();
    } else if (_songs == null) {
      setState(() => _denied = false);
    }
  }

  /// 点扫描/刷新：未授权先弹系统权限，允许后扫描；
  /// 拒绝显示去设置入口。
  Future<void> _requestAndScan() async {
    if (_scanning) return;
    var granted = false;
    try {
      granted =
          await _channel.invokeMethod<bool>('requestAudioPermission') ??
          false;
    } catch (_) {}
    if (!mounted) return;
    if (!granted) {
      setState(() {
        _denied = true;
        _checkedOnce = true;
      });
      return;
    }
    setState(() => _denied = false);
    await _scan();
  }

  Future<void> _openSettings() async {
    try {
      await _channel.invokeMethod<bool>('openAppPermissionSettings');
    } catch (_) {}
  }

  Future<void> _scan() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _error = null;
    });
    final songs = <MusicSong>[];
    final seenPaths = <String>{};
    try {
      final rows = await _channel.invokeListMethod<dynamic>(
        'scanLocalAudio',
        {'filterRecordings': widget.store.filterRecordings},
      );
      for (final row in rows ?? const []) {
        if (row is! Map) continue;
        final pathValue = '${row['path'] ?? ''}';
        if (pathValue.isEmpty || !seenPaths.add(pathValue)) continue;
        final title = '${row['title'] ?? ''}'.trim();
        final artist = '${row['artist'] ?? ''}'.trim();
        songs.add(
          MusicSong(
            id: 'local:$pathValue',
            name: title.isEmpty
                ? path.basenameWithoutExtension(pathValue)
                : title,
            singer: (artist.isEmpty || artist == '<unknown>')
                ? zh('未知歌手')
                : artist,
            albumName: '${row['album'] ?? ''}'.trim(),
            albumId: '${row['albumId'] ?? ''}',
            durationSeconds: (((row['durationMs'] as num?) ?? 0) / 1000)
                .round(),
            coverUrl: '${row['coverPath'] ?? ''}',
            localPath: pathValue,
          ),
        );
      }
    } on PlatformException catch (e) {
      if (e.code == 'permission_denied') {
        if (mounted) {
          setState(() {
            _denied = true;
            _scanning = false;
          });
        }
        return;
      }
      _error = e.message ?? e.code;
    } catch (e) {
      _error = '$e';
    }
    // 补扫应用下载目录（自己下载的歌可能还没进 MediaStore）。
    await _scanDownloads(songs, seenPaths);
    songs.sort((a, b) => a.name.compareTo(b.name));
    if (!mounted) return;
    setState(() {
      _songs = songs;
      _scanning = false;
      _checkedOnce = true;
    });
  }

  Future<void> _scanDownloads(
    List<MusicSong> songs,
    Set<String> seenPaths,
  ) async {
    const extensions = {'.mp3', '.flac', '.m4a', '.aac', '.ogg', '.wav'};
    for (final dir in {
      widget.store.effectiveDownloadsDir.path,
      widget.store.downloadsDir.path,
    }) {
      try {
        final directory = Directory(dir);
        if (!await directory.exists()) continue;
        await for (final entity in directory.list(recursive: true)) {
          if (entity is! File) continue;
          if (!extensions.contains(path.extension(entity.path).toLowerCase())) {
            continue;
          }
          if (!seenPaths.add(entity.path)) continue;
          final base = path.basenameWithoutExtension(entity.path);
          if (widget.store.filterRecordings) {
            final lower = entity.path.toLowerCase();
            final size = await entity.length();
            if (lower.contains('/record') ||
                lower.contains('录音') ||
                RegExp(r'audio_\d').hasMatch(base.toLowerCase()) ||
                size < 300 * 1024) {
              continue;
            }
          }
          final parts = base.split(' - ');
          songs.add(
            MusicSong(
              id: 'local:${entity.path}',
              name: parts.length > 1 ? parts.last : base,
              singer: parts.length > 1 ? parts.first : zh('本地音乐'),
              localPath: entity.path,
            ),
          );
        }
      } catch (_) {}
    }
  }

  List<MusicSong> get _visible {
    final all = _songs ?? const <MusicSong>[];
    final q = _query.trim().toLowerCase();
    final list = q.isEmpty
        ? [...all]
        : all
              .where(
                (s) =>
                    s.name.toLowerCase().contains(q) ||
                    s.singer.toLowerCase().contains(q) ||
                    s.albumName.toLowerCase().contains(q),
              )
              .toList();
    list.sort(
      (a, b) =>
          _sortAsc ? a.name.compareTo(b.name) : b.name.compareTo(a.name),
    );
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final songs = _songs;
    final visible = _visible;
    final totalMinutes = (songs ?? const <MusicSong>[]).fold<int>(
      0,
      (sum, s) => sum + s.durationSeconds,
    );
    return Scaffold(
      extendBody: true,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Text(zh('本地音乐')),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _scanning ? null : _requestAndScan,
          ),
        ],
      ),
      body: _scanning
          ? const Center(child: CircularProgressIndicator())
          : _denied
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.library_music_rounded, size: 64),
                    const SizedBox(height: 16),
                    Text(zh('没有音乐与音频访问权限，扫不到本地歌曲')),
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: _requestAndScan,
                      child: Text(zh('重新申请权限')),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: _openSettings,
                      child: Text(zh('去系统设置开启')),
                    ),
                  ],
                ),
              ),
            )
          : songs == null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.library_music_rounded, size: 64),
                  const SizedBox(height: 16),
                  Text(zh('还没有扫描本地音乐')),
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _checkedOnce ? _requestAndScan : null,
                    child: Text(zh('扫描本地音乐')),
                  ),
                ],
              ),
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        zh(
                          '${songs.length} 首 · 约 ${(totalMinutes / 60).ceil()} 分钟',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        onChanged: (v) => setState(() => _query = v),
                        decoration: InputDecoration(
                          hintText: zh('搜索歌名 / 歌手 / 专辑'),
                          prefixIcon: const Icon(Icons.search_rounded),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(28),
                            borderSide: BorderSide.none,
                          ),
                          filled: true,
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          FilledButton.icon(
                            onPressed: visible.isEmpty
                                ? null
                                : () => _play(context, widget.store, visible, 0),
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: Text(zh('播放全部')),
                          ),
                          const SizedBox(width: 10),
                          OutlinedButton.icon(
                            onPressed: visible.isEmpty
                                ? null
                                : () => _play(
                                    context,
                                    widget.store,
                                    visible,
                                    Random().nextInt(visible.length),
                                  ),
                            icon: const Icon(Icons.shuffle_rounded),
                            label: Text(zh('随机')),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () =>
                                setState(() => _sortAsc = !_sortAsc),
                            icon: Icon(
                              _sortAsc
                                  ? Icons.arrow_upward_rounded
                                  : Icons.arrow_downward_rounded,
                              size: 16,
                            ),
                            label: Text(zh('歌名')),
                          ),
                        ],
                      ),
                      if (_error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            _error!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: visible.isEmpty
                      ? Center(
                          child: Text(
                            zh(
                              songs.isEmpty
                                  ? '没扫到本地歌曲'
                                  : '没有匹配的歌曲',
                            ),
                          ),
                        )
                      : ListView.builder(
                          // 页签页底部留白让过主页一体式毛玻璃底栏。
                          padding: const EdgeInsets.only(bottom: 160),
                          itemCount: visible.length,
                          itemBuilder: (context, index) => MusicSongTile(
                            store: widget.store,
                            song: visible[index],
                            onTap: () =>
                                _play(context, widget.store, visible, index),
                          ),
                        ),
                ),
              ],
            ),
    );
  }
}

/// 我的页（照慕夏）：品牌卡、音源管理、设置分组、标语。
/// 播放音质行已按 hao 要求取消（音质在播放页调音空间里选）。
class MusicMinePage extends StatelessWidget {
  const MusicMinePage({super.key, required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        return Scaffold(
          extendBody: true,
          appBar: AppBar(
            automaticallyImplyLeading: false,
            title: Text(zh('我的')),
          ),
          body: ListView(
            // 页签页底部留白让过主页一体式毛玻璃底栏。
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 160),
            children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [scheme.primaryContainer, scheme.surfaceContainerHigh],
                  ),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: Image.asset(
                        'assets/cangshu-icon-1024.png',
                        width: 56,
                        height: 56,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) =>
                            const Icon(Icons.library_music_rounded, size: 48),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          zh('仓鼠音乐'),
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(zh('空壳播放器 · 音源由你导入')),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _mineLabel(context, '音乐'),
              Card(
                child: _mineTile(
                  context,
                  Icons.source_rounded,
                  '音源管理',
                  subtitle:
                      '已导入 ${store.sources.length} 个 · '
                      '已启用 ${store.sources.where((s) => s.enabled).length} 个',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => MusicSourcesPage(store: store),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              _mineLabel(context, '设置'),
              Card(
                child: Column(
                  children: [
                    _mineTile(
                      context,
                      Icons.brightness_6_rounded,
                      '主题',
                      value: switch (store.themeMode) {
                        'light' => '浅色',
                        'system' => '跟随系统',
                        _ => '深色',
                      },
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => MusicThemePage(store: store),
                        ),
                      ),
                    ),
                    _mineTile(
                      context,
                      Icons.text_fields_rounded,
                      '字体',
                      value: store.fontName.isEmpty ? '默认' : store.fontName,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => MusicFontPage(store: store),
                        ),
                      ),
                    ),
                    _mineTile(
                      context,
                      Icons.download_rounded,
                      '下载设置',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              MusicDownloadSettingsPage(store: store),
                        ),
                      ),
                    ),
                    _mineTile(
                      context,
                      Icons.lyrics_rounded,
                      '歌词设置',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => MusicLyricSettingsPage(store: store),
                        ),
                      ),
                    ),
                    _mineTile(
                      context,
                      Icons.tune_rounded,
                      '更多设置',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => MusicMoreSettingsPage(store: store),
                        ),
                      ),
                    ),
                    _mineTile(
                      context,
                      Icons.cleaning_services_rounded,
                      '清理缓存',
                      subtitle: '图片 / 歌词 / 解析 / 磁盘缓存',
                      onTap: () => showMusicCacheDialog(context, store),
                    ),
                    _mineTile(
                      context,
                      Icons.explore_rounded,
                      '使用引导',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const MusicGuidePage(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 28),
              Center(
                child: Container(
                  width: 44,
                  height: 3,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Center(child: Text(zh('仓鼠陪你，歌声相伴'))),
            ],
          ),
        );
      },
    );
  }
}

Widget _mineLabel(BuildContext context, String label) => Padding(
  padding: const EdgeInsets.only(left: 4, bottom: 10),
  child: Text(
    zh(label),
    style: TextStyle(
      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
      fontWeight: FontWeight.w600,
    ),
  ),
);

Widget _mineTile(
  BuildContext context,
  IconData icon,
  String title, {
  String? subtitle,
  String? value,
  VoidCallback? onTap,
}) {
  final scheme = Theme.of(context).colorScheme;
  return ListTile(
    leading: Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Icon(icon, color: scheme.primary, size: 22),
    ),
    title: Text(zh(title)),
    subtitle: subtitle == null ? null : Text(zh(subtitle)),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (value != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(zh(value), style: const TextStyle(fontSize: 12)),
          ),
        const Icon(Icons.chevron_right_rounded),
      ],
    ),
    onTap: onTap,
  );
}

/// 所有文件访问行：状态查系统真实值（Environment
/// .isExternalStorageManager，经 duanju/device 通道），点击直达
/// 本应用的系统「所有文件访问」权限页；从系统设置返回
/// （resumed）时重查，开关状态立刻刷新。
class _AllFilesAccessTile extends StatefulWidget {
  const _AllFilesAccessTile();

  @override
  State<_AllFilesAccessTile> createState() => _AllFilesAccessTileState();
}

class _AllFilesAccessTileState extends State<_AllFilesAccessTile>
    with WidgetsBindingObserver {
  static const _channel = MethodChannel('duanju/device');
  bool? _granted; // null = 还没查到

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    try {
      final granted = await _channel.invokeMethod<bool>(
        'isAllFilesAccessGranted',
      );
      if (mounted) setState(() => _granted = granted ?? false);
    } catch (_) {
      // 通道不可用（非安卓/旧原生层）时按未开启显示，不挡页面。
      if (mounted) setState(() => _granted = false);
    }
  }

  Future<void> _openSettings() async {
    var opened = false;
    try {
      opened =
          await _channel.invokeMethod<bool>('openAllFilesAccessSettings') ??
          false;
    } catch (_) {}
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(zh('打不开系统权限页，请到系统设置里给仓鼠开启「所有文件访问」')),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => _mineTile(
    context,
    Icons.folder_rounded,
    '所有文件访问',
    value: _granted == null ? '…' : (_granted! ? '已开启' : '未开启'),
    onTap: _openSettings,
  );
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}

/// 清理缓存弹窗（照慕夏）：分项大小，只清缓存不动收藏/下载/音源。
Future<void> showMusicCacheDialog(BuildContext context, MusicStore store) async {
  final sizes = await store.cacheSizes();
  // Flutter 图片内存缓存也算图片缓存、也一并清。
  final imageCache = PaintingBinding.instance.imageCache;
  sizes['image'] = (sizes['image'] ?? 0) + imageCache.currentSizeBytes;
  final total = sizes.values.fold(0, (a, b) => a + b);
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Text(zh('清理缓存')),
      content: Text(
        zh(
          '当前缓存共 ${_formatBytes(total)}：\n'
          '· 图片缓存 ${_formatBytes(sizes['image'] ?? 0)}\n'
          '· 歌词缓存 ${_formatBytes(sizes['lyric'] ?? 0)}\n'
          '· 解析缓存 ${_formatBytes(sizes['parse'] ?? 0)}\n'
          '· 磁盘缓存 ${_formatBytes(sizes['disk'] ?? 0)}\n\n'
          '只清理缓存，不会删除收藏、下载的歌曲和导入的音源。'
          '清理后封面和歌词会重新加载。',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(zh('取消')),
        ),
        TextButton(
          onPressed: () async {
            imageCache.clear();
            imageCache.clearLiveImages();
            await store.clearCache();
            if (context.mounted) {
              Navigator.of(context).pop();
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(zh('缓存已清理'))));
            }
          },
          child: Text(zh('清理')),
        ),
      ],
    ),
  );
}

/// 主题页（照慕夏）：外观模式 + 自定义颜色（深色模式生效）。
class MusicThemePage extends StatelessWidget {
  const MusicThemePage({super.key, required this.store});
  final MusicStore store;

  static const _palette = <int>[
    0xFF000000, 0xFF2B2B2B, 0xFF5D4037, 0xFF1A3A5C, 0xFF6A1B9A,
    0xFFC62828, 0xFF2E7D32, 0xFFFFFFFF, 0xFFF5EFE0, 0xFFFCE4EC,
    0xFFE8EAF6, 0xFFF3E5F5, 0xFF101418, 0xFF0B1D2A, 0xFF1B1035,
    0xFF7DE8C3, 0xFF1B5E20, 0xFF00838F, 0xFF2962FF, 0xFFAA00FF,
    0xFFFF4081, 0xFFFF3D00, 0xFFFF9100, 0xFF00BFA5, 0xFF304FFE,
  ];

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        extendBody: true,
        appBar: AppBar(title: Text(zh('主题'))),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 112),
          children: [
            _mineLabel(context, '外观模式'),
            Card(
              child: Column(
                children: [
                  for (final (value, label, subtitle, icon) in [
                    ('light', '浅色', '始终使用浅色外观', Icons.light_mode_rounded),
                    ('dark', '深色', '始终使用深色外观', Icons.dark_mode_rounded),
                    ('system', '跟随系统', '跟随手机系统设置', Icons.brightness_auto_rounded),
                  ])
                    ListTile(
                      leading: Icon(icon),
                      title: Text(zh(label)),
                      subtitle: Text(zh(subtitle)),
                      selected: store.themeMode == value,
                      trailing: store.themeMode == value
                          ? const Icon(Icons.check_rounded)
                          : null,
                      onTap: () =>
                          store.updateSettings((s) => s.themeMode = value),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            _mineLabel(context, '自定义颜色'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _colorGroup(context, '全局文字颜色', store.themeTextColor,
                        (v) => store.updateSettings((s) => s.themeTextColor = v)),
                    const Divider(height: 28),
                    _colorGroup(context, '背景颜色', store.themeBgColor,
                        (v) => store.updateSettings((s) => s.themeBgColor = v)),
                    const Divider(height: 28),
                    _colorGroup(context, '主色调', store.themeAccentColor,
                        (v) => store.updateSettings((s) => s.themeAccentColor = v)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: () => store.updateSettings((s) {
                s.themeTextColor = 0;
                s.themeBgColor = 0;
                s.themeAccentColor = 0;
              }),
              icon: const Icon(Icons.restart_alt_rounded),
              label: Text(zh('恢复默认颜色')),
            ),
            const SizedBox(height: 16),
            Text(
              zh('点选立即生效，自定义颜色只作用于深色模式'),
              textAlign: TextAlign.center,
            ),
          ],
        ),
        bottomNavigationBar: MiniPlayerBar(store: store),
      ),
    );
  }

  Widget _colorGroup(
    BuildContext context,
    String label,
    int current,
    ValueChanged<int> onPick,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(zh(label), style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            _colorDot(
              context,
              label: '默认',
              selected: current == 0,
              onTap: () => onPick(0),
            ),
            for (final value in _palette)
              _colorDot(
                context,
                color: Color(value),
                selected: current == value,
                onTap: () => onPick(value),
              ),
            _colorDot(
              context,
              icon: Icons.colorize_rounded,
              selected: false,
              onTap: () async {
                final picked = await _pickCustomColor(
                  context,
                  current == 0 ? const Color(0xFF7DE8C3) : Color(current),
                );
                if (picked != null) onPick(picked.toARGB32());
              },
            ),
          ],
        ),
      ],
    );
  }

  Widget _colorDot(
    BuildContext context, {
    Color? color,
    String? label,
    IconData? icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(26),
      onTap: onTap,
      child: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: color ?? scheme.surfaceContainerHighest,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 3 : 1,
          ),
        ),
        child: selected && color != null
            ? const Icon(Icons.check_rounded, color: Colors.white)
            : label != null
            ? Center(child: Text(zh(label), style: const TextStyle(fontSize: 12)))
            : icon != null
            ? Icon(icon, size: 22)
            : null,
      ),
    );
  }

  Future<Color?> _pickCustomColor(BuildContext context, Color initial) async {
    var r = (initial.r * 255).round().toDouble();
    var g = (initial.g * 255).round().toDouble();
    var b = (initial.b * 255).round().toDouble();
    return showDialog<Color>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          final color = Color.fromARGB(255, r.round(), g.round(), b.round());
          Widget slider(String label, double value, ValueChanged<double> onChanged) =>
              Row(
                children: [
                  Text(label),
                  Expanded(
                    child: Slider(
                      value: value,
                      min: 0,
                      max: 255,
                      onChanged: (v) => setState(() => onChanged(v)),
                    ),
                  ),
                  SizedBox(width: 36, child: Text('${value.round()}')),
                ],
              );
          return AlertDialog(
            title: Text(zh('自定义颜色')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  height: 56,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                const SizedBox(height: 12),
                slider('R', r, (v) => r = v),
                slider('G', g, (v) => g = v),
                slider('B', b, (v) => b = v),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(zh('取消')),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(color),
                child: Text(zh('确定')),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 字体页（照慕夏）：字体库、预览、导入 ttf/otf 多选、点选生效。
class MusicFontPage extends StatelessWidget {
  const MusicFontPage({super.key, required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final family = store.fontName.isEmpty ? null : store.fontName;
        return Scaffold(
          extendBody: true,
          appBar: AppBar(title: Text(zh('字体'))),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 112),
            children: [
              _mineLabel(context, '字体库'),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.text_fields_rounded),
                      title: Text(zh('系统默认字体')),
                      subtitle: Text(zh('仓鼠音乐 Aa · 仓鼠陪你')),
                      selected: store.fontName.isEmpty,
                      trailing: store.fontName.isEmpty
                          ? const Icon(Icons.check_rounded)
                          : null,
                      onTap: () => store.updateSettings((s) => s.fontName = ''),
                    ),
                    for (final font in store.importedFonts)
                      ListTile(
                        leading: const Icon(Icons.text_fields_rounded),
                        title: Text(font['name'] ?? ''),
                        subtitle: Text(
                          zh('仓鼠音乐 Aa · 仓鼠陪你'),
                          style: TextStyle(fontFamily: font['name']),
                        ),
                        selected: store.fontName == font['name'],
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (store.fontName == font['name'])
                              const Icon(Icons.check_rounded),
                            IconButton(
                              icon: const Icon(Icons.delete_outline_rounded),
                              onPressed: () => store.removeFont(font['name'] ?? ''),
                            ),
                          ],
                        ),
                        onTap: () async {
                          await loadMusicFonts(store);
                          store.updateSettings((s) => s.fontName = font['name'] ?? '');
                        },
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _mineLabel(context, '预览'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        zh('仓鼠音乐 · 仓鼠陪你，歌声相伴'),
                        style: TextStyle(
                          fontFamily: family,
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        zh('为你弹奏肖邦的夜曲，纪念我死去的爱情'),
                        style: TextStyle(fontFamily: family),
                      ),
                      Text('0123456789', style: TextStyle(fontFamily: family)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: () => _importFonts(context),
                icon: const Icon(Icons.upload_rounded),
                label: Text(zh('导入字体添加（可多选）')),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                zh('支持 ttf / otf，可多选一次导入；点选启用立即全应用生效，重启保留'),
                textAlign: TextAlign.center,
              ),
            ],
          ),
          bottomNavigationBar: MiniPlayerBar(store: store),
        );
      },
    );
  }

  Future<void> _importFonts(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['ttf', 'otf'],
    );
    if (files.isEmpty) return;
    var last = '';
    for (final file in files) {
      try {
        if (file.path != null) {
          last = await store.importFontFile(file.path!, file.name);
        } else {
          await store.fontsDir.create(recursive: true);
          final dest = File(path.join(store.fontsDir.path, file.name));
          await dest.writeAsBytes(await file.readAsBytes());
          last = await store.importFontFile(dest.path, file.name);
        }
      } catch (_) {}
    }
    await loadMusicFonts(store);
    if (last.isNotEmpty) store.updateSettings((s) => s.fontName = last);
    messenger.showSnackBar(
      SnackBar(content: Text(zh('已导入 ${files.length} 个字体并启用'))),
    );
  }
}

/// 下载设置（照慕夏）：目录、命名、内嵌/另外文件、翻译、同名覆盖。
class MusicDownloadSettingsPage extends StatelessWidget {
  const MusicDownloadSettingsPage({super.key, required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        extendBody: true,
        appBar: AppBar(title: Text(zh('下载设置'))),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 112),
          children: [
            _mineLabel(context, '下载路径'),
            Card(
              child: _mineTile(
                context,
                Icons.folder_rounded,
                '保存目录',
                subtitle: store.effectiveDownloadsDir.path,
                onTap: () async {
                  final picked = await FilePicker.getDirectoryPath();
                  if (picked != null && picked.isNotEmpty) {
                    store.updateSettings((s) => s.downloadDir = picked);
                  }
                },
              ),
            ),
            const SizedBox(height: 20),
            _mineLabel(context, '歌曲命名方式'),
            Card(
              child: Column(
                children: [
                  for (final (value, label, example) in [
                    ('name-singer', '歌名 - 歌手', '如：稻香 - 周杰伦.mp3'),
                    ('singer-name', '歌手 - 歌名', '如：周杰伦 - 稻香.mp3'),
                    ('name', '仅歌名', '如：稻香.mp3'),
                  ])
                    ListTile(
                      leading: Icon(
                        store.downloadNaming == value
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_unchecked_rounded,
                      ),
                      title: Text(zh(label)),
                      subtitle: Text(zh(example)),
                      selected: store.downloadNaming == value,
                      trailing: store.downloadNaming == value
                          ? const Icon(Icons.check_rounded)
                          : null,
                      onTap: () =>
                          store.updateSettings((s) => s.downloadNaming = value),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            _mineLabel(context, '歌词与封面'),
            Card(
              child: Column(
                children: [
                  SwitchListTile(
                    title: Text(zh('内嵌歌词')),
                    subtitle: Text(zh('下载到文件时写入歌词元数据')),
                    value: store.embedLyric,
                    onChanged: (v) => store.updateSettings((s) => s.embedLyric = v),
                  ),
                  SwitchListTile(
                    title: Text(zh('内嵌封面')),
                    subtitle: Text(zh('下载到文件时嵌入封面图')),
                    value: store.embedCover,
                    onChanged: (v) => store.updateSettings((s) => s.embedCover = v),
                  ),
                  SwitchListTile(
                    title: Text(zh('另外下载歌词文件')),
                    subtitle: Text(zh('在歌曲同目录保存 .lrc 歌词文件')),
                    value: store.downloadLyricFile,
                    onChanged: (v) =>
                        store.updateSettings((s) => s.downloadLyricFile = v),
                  ),
                  SwitchListTile(
                    title: Text(zh('下载的歌词是否带翻译')),
                    subtitle: Text(zh('下载的内嵌或歌词文件是否带翻译（如果有翻译）')),
                    value: store.downloadWithTranslation,
                    onChanged: (v) => store.updateSettings(
                      (s) => s.downloadWithTranslation = v,
                    ),
                  ),
                  SwitchListTile(
                    title: Text(zh('另外下载歌曲封面文件')),
                    subtitle: Text(zh('在歌曲同目录保存封面图片')),
                    value: store.downloadCoverFile,
                    onChanged: (v) =>
                        store.updateSettings((s) => s.downloadCoverFile = v),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            _mineLabel(context, '同名文件'),
            Card(
              child: SwitchListTile(
                title: Text(zh('下载同名是否覆盖')),
                subtitle: Text(zh('关闭后同名文件会自动加序号，避免覆盖原文件')),
                value: store.overwriteSameName,
                onChanged: (v) =>
                    store.updateSettings((s) => s.overwriteSameName = v),
              ),
            ),
            const SizedBox(height: 16),
            Text(zh('改目录只影响新下载，已下载歌曲留在原处'), textAlign: TextAlign.center),
          ],
        ),
        bottomNavigationBar: MiniPlayerBar(store: store),
      ),
    );
  }
}

/// 歌词设置（照慕夏）：对齐、高亮、逐字跳动、桌面歌词、重新搜词。
class MusicLyricSettingsPage extends StatelessWidget {
  const MusicLyricSettingsPage({super.key, required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        extendBody: true,
        appBar: AppBar(title: Text(zh('歌词设置'))),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 112),
          children: [
            Row(
              children: [
                Text(zh('对齐方式'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
                const SizedBox(width: 8),
                Text(zh('歌词页大歌词的对齐方式')),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                for (final (value, label, icon) in [
                  ('left', '左对齐', Icons.format_align_left_rounded),
                  ('center', '中对齐', Icons.format_align_center_rounded),
                  ('right', '右对齐', Icons.format_align_right_rounded),
                ])
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: ChoiceChip(
                        avatar: Icon(icon, size: 18),
                        label: Text(zh(label)),
                        selected: store.lyricAlign == value,
                        onSelected: (_) =>
                            store.updateSettings((s) => s.lyricAlign = value),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                Text(zh('高亮方式'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
                const SizedBox(width: 8),
                Text(zh('当前行歌词的高亮方式')),
              ],
            ),
            const SizedBox(height: 12),
            Card(
              child: Column(
                children: [
                  for (final (value, label, subtitle) in [
                    ('line', '整行高亮', '当前行整行变色高亮'),
                    ('word', '逐字高亮', '当前行随演唱逐字变色'),
                  ])
                    ListTile(
                      leading: Icon(
                        store.lyricHighlight == value
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_unchecked_rounded,
                      ),
                      title: Text(zh(label)),
                      subtitle: Text(zh(subtitle)),
                      selected: store.lyricHighlight == value,
                      trailing: store.lyricHighlight == value
                          ? const Icon(Icons.check_rounded)
                          : null,
                      onTap: () => store.updateSettings(
                        (s) => s.lyricHighlight = value,
                      ),
                    ),
                  SwitchListTile(
                    secondary: const Icon(Icons.waves_rounded),
                    title: Text(zh('逐字跳动高亮')),
                    subtitle: Text(zh('先选择逐字高亮后才能开启')),
                    value: store.lyricBounce && store.lyricHighlight == 'word',
                    onChanged: store.lyricHighlight == 'word'
                        ? (v) => store.updateSettings((s) => s.lyricBounce = v)
                        : null,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                Text(zh('桌面歌词'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
                const SizedBox(width: 8),
                Text(zh('在其他应用上方悬浮显示歌词')),
              ],
            ),
            const SizedBox(height: 12),
            Card(
              child: SwitchListTile(
                secondary: const Icon(Icons.picture_in_picture_alt_rounded),
                title: Text(zh('桌面歌词')),
                subtitle: Text(zh('还在开发中，敬请期待')),
                value: false,
                onChanged: null,
              ),
            ),
            const SizedBox(height: 16),
            Card(
              child: SwitchListTile(
                secondary: const Icon(Icons.translate_rounded),
                title: Text(zh('显示翻译')),
                subtitle: Text(zh('外语歌原文下方显示中文译文（歌词源有翻译时）')),
                value: store.lyricTranslation,
                onChanged: (v) =>
                    store.updateSettings((s) => s.lyricTranslation = v),
              ),
            ),
            const SizedBox(height: 16),
            Card(
              child: _mineTile(
                context,
                Icons.search_rounded,
                '重新搜词',
                subtitle: '重新搜索并选择歌词',
                onTap: () => showLyricSettingsSheet(context, store),
              ),
            ),
          ],
        ),
        bottomNavigationBar: MiniPlayerBar(store: store),
      ),
    );
  }
}

/// 更多设置（照慕夏）：播放/界面/桌面歌词/缓存/本地音乐。
class MusicMoreSettingsPage extends StatelessWidget {
  const MusicMoreSettingsPage({super.key, required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    final player = MusicPlayerController.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([store, player]),
      builder: (context, _) => Scaffold(
        extendBody: true,
        appBar: AppBar(title: Text(zh('更多设置'))),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 112),
          children: [
            _mineLabel(context, '播放'),
            Card(
              child: Column(
                children: [
                  _mineTile(
                    context,
                    Icons.volume_up_rounded,
                    '音频打断',
                    value: switch (store.audioInterrupt) {
                      'duck' => '降低音量',
                      'ignore' => '忽略',
                      _ => '打断暂停',
                    },
                    onTap: () => _pick(
                      context,
                      '音频打断',
                      [
                        ('pause', '打断暂停'),
                        ('duck', '降低音量'),
                        ('ignore', '忽略'),
                      ],
                      store.audioInterrupt,
                      (v) => store.updateSettings((s) => s.audioInterrupt = v),
                    ),
                  ),
                  SwitchListTile(
                    title: Text(zh('播放淡入淡出')),
                    subtitle: Text(zh('播放、暂停和切歌时音量平滑过渡')),
                    value: store.fadeEnabled,
                    onChanged: (v) =>
                        store.updateSettings((s) => s.fadeEnabled = v),
                  ),
                  _mineTile(
                    context,
                    Icons.graphic_eq_rounded,
                    '淡入淡出时长',
                    value: '${store.fadeSeconds} 秒',
                    onTap: () => _pick(
                      context,
                      '淡入淡出时长',
                      [
                        ('0.3', '0.3 秒'),
                        ('0.5', '0.5 秒'),
                        ('1.0', '1.0 秒'),
                        ('2.0', '2.0 秒'),
                      ],
                      '${store.fadeSeconds}',
                      (v) => store.updateSettings(
                        (s) => s.fadeSeconds = double.parse(v),
                      ),
                    ),
                  ),
                  _mineTile(
                    context,
                    Icons.timer_rounded,
                    '定时关闭',
                    value: player.sleepRemaining == null
                        ? '关'
                        : '${player.sleepRemaining!.inMinutes} 分钟',
                    onTap: () => _pickSleep(context, player),
                  ),
                  SwitchListTile(
                    title: Text(zh('定时到后播完当前首')),
                    subtitle: Text(zh('开：设定时间到后不打断，当前歌曲播完再停止；关：到时淡出停止')),
                    value: store.sleepFinishCurrent,
                    onChanged: (v) =>
                        store.updateSettings((s) => s.sleepFinishCurrent = v),
                  ),
                  SwitchListTile(
                    title: Text(zh('定时结束后关闭应用')),
                    subtitle: Text(zh('定时到或播完这首后，停止播放并退出应用')),
                    value: store.sleepExitApp,
                    onChanged: (v) =>
                        store.updateSettings((s) => s.sleepExitApp = v),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            _mineLabel(context, '界面'),
            Card(
              child: Column(
                children: [
                  _mineTile(
                    context,
                    Icons.swap_horiz_rounded,
                    '页面切换效果',
                    value: switch (store.pageTransition) {
                      'fade' => '淡入淡出',
                      'none' => '无动画',
                      _ => '系统默认',
                    },
                    onTap: () => _pick(
                      context,
                      '页面切换效果',
                      [
                        ('system', '系统默认'),
                        ('fade', '淡入淡出'),
                        ('none', '无动画'),
                      ],
                      store.pageTransition,
                      (v) => store.updateSettings((s) => s.pageTransition = v),
                    ),
                  ),
                  SwitchListTile(
                    title: Text(zh('预测性返回')),
                    subtitle: Text(zh('滑动返回时预览上一页，松手才真正返回；需安卓 13 以上')),
                    value: store.predictiveBack,
                    onChanged: (v) =>
                        store.updateSettings((s) => s.predictiveBack = v),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            _mineLabel(context, '桌面歌词'),
            Card(
              child: _mineTile(
                context,
                Icons.picture_in_picture_alt_rounded,
                '桌面歌词',
                subtitle: '还在开发中，敬请期待',
                onTap: () {},
              ),
            ),
            const SizedBox(height: 20),
            _mineLabel(context, '缓存'),
            Card(
              child: SwitchListTile(
                title: Text(zh('下一首预加载')),
                subtitle: Text(zh('播放时提前解析下一首链接并预取歌词、封面，切歌更快；随机播放时下一首不确定，不预加载')),
                value: store.preloadNext,
                onChanged: (v) =>
                    store.updateSettings((s) => s.preloadNext = v),
              ),
            ),
            const SizedBox(height: 20),
            _mineLabel(context, '本地音乐'),
            Card(
              child: Column(
                children: [
                  SwitchListTile(
                    title: Text(zh('过滤录音文件')),
                    subtitle: Text(zh('扫描本地音乐时排除录音机录音、Audio_日期命名和短音频；关掉则全部扫进来，改完需重新扫描生效')),
                    value: store.filterRecordings,
                    onChanged: (v) =>
                        store.updateSettings((s) => s.filterRecordings = v),
                  ),
                  const _AllFilesAccessTile(),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Text(
              zh('预加载只提前解析链接，不会下载整首歌，也不会提前播放'),
              textAlign: TextAlign.center,
            ),
          ],
        ),
        bottomNavigationBar: MiniPlayerBar(store: store),
      ),
    );
  }

  Future<void> _pick(
    BuildContext context,
    String title,
    List<(String, String)> options,
    String current,
    ValueChanged<String> onPick,
  ) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(zh(title)),
        children: [
          for (final (value, label) in options)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(value),
              child: Row(
                children: [
                  Expanded(child: Text(zh(label))),
                  if (value == current) const Icon(Icons.check_rounded),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked != null) onPick(picked);
  }

  Future<void> _pickSleep(
    BuildContext context,
    MusicPlayerController player,
  ) async {
    final picked = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(zh('定时关闭')),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(0),
            child: Text(zh('关')),
          ),
          for (final minutes in [10, 20, 30, 45, 60, 90])
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(minutes),
              child: Text(zh('$minutes 分钟')),
            ),
        ],
      ),
    );
    if (picked != null) {
      player.setSleepTimer(picked == 0 ? null : Duration(minutes: picked));
    }
  }
}

/// 使用引导。
class MusicGuidePage extends StatelessWidget {
  const MusicGuidePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBody: true,
      appBar: AppBar(title: Text(zh('使用引导'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 112),
        children: [
          for (final (title, body) in [
            ('1. 导入音源', '仓鼠音乐是空壳播放器，不内置音源。在「我的 → 音源管理」用链接、文件或粘贴代码导入 LX Music 自定义音源脚本（.js），启用后才能解析播放链接。'),
            ('2. 搜歌播放', '首页搜索或逛歌单广场、排行榜、歌手，点歌即播。搜索范围可切综合或单平台。'),
            ('3. 歌单', '歌单页可新建歌单，也可粘贴网易/QQ/酷狗/酷我歌单链接导入。'),
            ('4. 本地音乐', '本地页扫描手机里的音乐文件直接播放，下载的歌曲也在那里。'),
            ('5. 调音', '播放页点「…」打开更多面板：音量、变速、变调、音质、音效均衡、歌词设置、横屏都在里面。'),
          ])
            Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: ListTile(title: Text(zh(title)), subtitle: Text(zh(body))),
            ),
        ],
      ),
    );
  }
}

/// 音源管理（照慕夏）：三卡导入、已导入/已启用、拖拽排序、
/// 平台色标、开关、更多菜单。
class MusicSourcesPage extends StatelessWidget {
  const MusicSourcesPage({super.key, required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        extendBody: true,
        appBar: AppBar(title: Text(zh('音源管理'))),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 112),
          children: [
            Row(
              children: [
                Expanded(
                  child: _importCard(
                    context,
                    Icons.link_rounded,
                    '链接导入',
                    () => _importLink(context),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _importCard(
                    context,
                    Icons.folder_rounded,
                    '文件导入',
                    () => _importFiles(context),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _importCard(
                    context,
                    Icons.content_paste_rounded,
                    '粘贴代码',
                    () => _importPaste(context),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Text(zh('已导入 (${store.sources.length})')),
                const Spacer(),
                Text(
                  zh('已启用 ${store.sources.where((s) => s.enabled).length} 个'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (store.sources.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      Text(zh('还没有音源')),
                      const SizedBox(height: 8),
                      Text(
                        zh('本 App 是空壳，不内置音源。导入 LX Music 自定义音源脚本（.js）后即可解析播放。'),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              )
            else
              ReorderableListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                itemCount: store.sources.length,
                onReorderItem: store.reorderSources,
                itemBuilder: (context, index) {
                  final source = store.sources[index];
                  return Card(
                    key: ValueKey(source.id),
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(8, 14, 8, 14),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ReorderableDragStartListener(
                            index: index,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () =>
                                  _showSourceDetail(context, source),
                              child: const Padding(
                                padding: EdgeInsets.fromLTRB(2, 6, 2, 10),
                                child: Icon(Icons.drag_indicator_rounded),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () =>
                                  _showSourceDetail(context, source),
                              child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  source.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  zh(
                                    '${source.origin.isEmpty ? '文件导入' : source.origin} · ${source.enabled ? '已启用' : '未启用'}'
                                    '${source.version.isEmpty ? '' : ' · v${source.version}'}',
                                  ),
                                ),
                                if (source.platforms.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      for (final platform in source.platforms)
                                        musicPlatformBadge(platform),
                                    ],
                                  ),
                                ],
                              ],
                              ),
                            ),
                          ),
                          Switch(
                            value: source.enabled,
                            onChanged: (value) {
                              store.updateSource(
                                source.copyWith(enabled: value),
                              );
                              LxHost.instance.invalidate(source.id);
                              if (value) LxHost.instance.prewarm(store);
                            },
                          ),
                          PopupMenuButton<String>(
                            icon: const Icon(Icons.more_vert_rounded),
                            onSelected: (value) async {
                              if (value == 'delete') {
                                LxHost.instance.invalidate(source.id);
                                await store.removeSource(source);
                              }
                            },
                            itemBuilder: (context) => [
                              PopupMenuItem(
                                value: 'delete',
                                child: Text(zh('删除音源')),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            const SizedBox(height: 8),
            Text(
              zh('文件导入可多选；播放链接由已启用的音源实时解析'),
              textAlign: TextAlign.center,
            ),
          ],
        ),
        bottomNavigationBar: MiniPlayerBar(store: store),
      ),
    );
  }

  /// 音源详情弹窗（照慕夏）：点 6 点拖拽柄或卡片打开。
  /// 来源/导入/更新/脚本大小/支持平台（音质）。
  Future<void> _showSourceDetail(
    BuildContext context,
    MusicSourceScript source,
  ) async {
    final file = File(path.join(store.sourcesDir.path, source.fileName));
    var sizeText = zh('未知');
    var modified = 0;
    try {
      final stat = await file.stat();
      modified = stat.modified.millisecondsSinceEpoch;
      final kb = stat.size / 1024;
      sizeText = kb >= 1024
          ? '${(kb / 1024).toStringAsFixed(1)} MB'
          : '${kb.toStringAsFixed(1)} KB';
    } catch (_) {}
    if (!context.mounted) return;
    String stamp(int millis) {
      if (millis <= 0) return zh('未知');
      final t = DateTime.fromMillisecondsSinceEpoch(millis);
      String two(int v) => v.toString().padLeft(2, '0');
      return '${t.year}-${two(t.month)}-${two(t.day)} '
          '${two(t.hour)}:${two(t.minute)}';
    }

    final imported = source.importedAt > 0 ? source.importedAt : modified;
    final updated = source.updatedAt > 0 ? source.updatedAt : modified;
    final qualities = source.qualities.isEmpty
        ? ''
        : ' (${source.qualities.join(' / ')})';
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(source.name),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                zh(
                  '来源：${source.origin.isEmpty ? '文件导入' : source.origin}',
                ),
              ),
              const SizedBox(height: 6),
              Text(zh('导入：${stamp(imported)}')),
              const SizedBox(height: 6),
              Text(zh('更新：${stamp(updated)}')),
              const SizedBox(height: 6),
              Text(zh('脚本大小：$sizeText')),
              if (source.version.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(zh('版本：${source.version}')),
              ],
              if (source.author.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(zh('作者：${source.author}')),
              ],
              const SizedBox(height: 12),
              Text(zh('支持平台：')),
              const SizedBox(height: 6),
              if (source.platforms.isEmpty)
                Text(zh('· 未知（启用后解析）'))
              else
                for (final platform in source.platforms)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      zh('· ${platformShortName(platform)}$qualities'),
                    ),
                  ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(zh('关闭')),
          ),
        ],
      ),
    );
  }

  Widget _importCard(
    BuildContext context,
    IconData icon,
    String label,
    VoidCallback onTap,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Column(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(icon, color: scheme.primary, size: 26),
              ),
              const SizedBox(height: 10),
              Text(zh(label)),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _addScript(
    BuildContext context,
    String script, {
    String origin = '文件导入',
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final source = await store.importSource(script, origin: origin);
      final (platforms, qualities) = await LxHost.instance.probe(
        store,
        source,
      );
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            zh(
              '已导入 ${source.name}'
              '${platforms.isEmpty ? '' : '（${platforms.map(platformName).join('/')}）'}',
            ),
          ),
        ),
      );
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(zh('导入失败：$error'))));
    }
  }

  Future<void> _importFiles(BuildContext context) async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['js'],
    );
    for (final file in files) {
      String? script;
      if (file.path != null) {
        script = await File(file.path!).readAsString();
      } else {
        script = utf8.decode(await file.readAsBytes());
      }
      if (script != null && context.mounted) {
        await _addScript(context, script);
      }
    }
  }

  Future<void> _importLink(BuildContext context) async {
    final controller = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zh('链接导入音源')),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: zh('音源 .js 链接')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: Text(zh('导入')),
          ),
        ],
      ),
    );
    if (url == null || url.isEmpty || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final client = HttpClient();
      final request = await client.getUrl(Uri.parse(url));
      final response = await request.close();
      final script = await response.transform(utf8.decoder).join();
      client.close(force: true);
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }
      if (context.mounted) {
        await _addScript(context, script, origin: '链接导入');
      }
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(zh('导入失败：$error'))));
    }
  }

  Future<void> _importPaste(BuildContext context) async {
    final controller = TextEditingController();
    final script = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zh('粘贴音源代码')),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 10,
          decoration: InputDecoration(hintText: zh('粘贴 LX 音源 .js 代码')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: Text(zh('导入')),
          ),
        ],
      ),
    );
    if (script == null || script.trim().isEmpty || !context.mounted) return;
    await _addScript(context, script, origin: '粘贴代码');
  }
}

/// 全屏播放页：封面、歌词滚动、进度、控制、音质、队列、收藏、下载。
/// 热门榜单页：网易榜 / 酷狗榜 / 酷我榜 / QQ榜 四页签，三列网格卡。
class MusicRanksPage extends StatefulWidget {
  const MusicRanksPage({super.key, required this.store});
  final MusicStore store;

  @override
  State<MusicRanksPage> createState() => _MusicRanksPageState();
}

class _MusicRanksPageState extends State<MusicRanksPage> {
  static const _tabs = <(String, String)>[
    ('kg', '酷狗榜'),
    ('wy', '网易榜'),
    ('kw', '酷我榜'),
    ('tx', 'QQ榜'),
  ];
  var _tab = 0;
  final _cache = <String, List<MusicRank>>{};
  var _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final platform = _tabs[_tab].$1;
    if (_cache.containsKey(platform)) {
      setState(() {
        _loading = false;
        _error = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ranks = await CatalogApi.instance.ranks(platform);
      if (!mounted) return;
      setState(() {
        _cache[platform] = ranks;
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
    final platform = _tabs[_tab].$1;
    final ranks = _cache[platform] ?? const <MusicRank>[];
    return Scaffold(
      extendBody: true,
      appBar: AppBar(title: Text(zh('热门榜单'))),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(28),
              ),
              child: Row(
                children: [
                  for (var i = 0; i < _tabs.length; i++)
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(24),
                        onTap: () {
                          setState(() => _tab = i);
                          _load();
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          decoration: BoxDecoration(
                            color: _tab == i
                                ? Theme.of(context).colorScheme.primaryContainer
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(24),
                          ),
                          child: Text(
                            zh(_tabs[i].$2),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontWeight: _tab == i
                                  ? FontWeight.w700
                                  : FontWeight.normal,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!, textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          FilledButton(
                            onPressed: _load,
                            child: Text(zh('重试')),
                          ),
                        ],
                      ),
                    ),
                  )
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 112),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 16,
                          childAspectRatio: 0.68,
                        ),
                    itemCount: ranks.length,
                    itemBuilder: (context, index) =>
                        _rankGridCard(context, ranks[index]),
                  ),
          ),
        ],
      ),
      bottomNavigationBar: MiniPlayerBar(store: widget.store),
    );
  }

  Widget _rankGridCard(BuildContext context, MusicRank rank) {
    final subtitle = [
      platformName(rank.platform),
      if (rank.songCount > 0) '${rank.songCount} 首',
      if (rank.playCount > 0) '${rank.playCountText} 播放',
    ].join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => MusicRankPage(
            store: widget.store,
            platform: rank.platform,
            rank: rank,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: rank.coverUrl.isEmpty
                      ? _rankCoverFallback(context, rank)
                      : musicNetworkImage(
                          rank.coverUrl,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) =>
                              _rankCoverFallback(context, rank),
                        ),
                ),
                if (rank.updateFrequency.isNotEmpty)
                  Positioned(
                    top: 6,
                    left: 6,
                    right: 6,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.emoji_events_rounded,
                              color: Colors.white,
                              size: 12,
                            ),
                            const SizedBox(width: 3),
                            Flexible(
                              child: Text(
                                zh(rank.updateFrequency),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                const Positioned(
                  right: 6,
                  bottom: 6,
                  child: CircleAvatar(
                    radius: 16,
                    backgroundColor: Colors.black54,
                    child: Icon(
                      Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(rank.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(
            zh(subtitle),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(
                context,
              ).colorScheme.onSurface.withValues(alpha: 0.6),
            ),
          ),
        ],
      ),
    );
  }
  /// 无封面榜单卡：色块渐变 + 榜名（照慕夏），颜色按榜名稳定取。
  Widget _rankCoverFallback(BuildContext context, MusicRank rank) {
    final hue = (rank.name.hashCode.abs() % 360).toDouble();
    final base = HSLColor.fromAHSL(1, hue, 0.55, 0.45).toColor();
    final deep = HSLColor.fromAHSL(1, (hue + 40) % 360, 0.6, 0.3).toColor();
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [base, deep],
        ),
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(10),
      child: Text(
        rank.name,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 17,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

/// 全部歌手页：网易 / 酷狗切换，圆形头像网格，下拉加载更多。
class MusicArtistsPage extends StatefulWidget {
  const MusicArtistsPage({super.key, required this.store});
  final MusicStore store;

  @override
  State<MusicArtistsPage> createState() => _MusicArtistsPageState();
}

class _MusicArtistsPageState extends State<MusicArtistsPage> {
  var _platform = 'kg';
  var _page = 1;
  List<MusicArtist> _artists = [];
  var _loading = true;
  var _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (reset) {
      _page = 1;
      setState(() {
        _loading = true;
        _error = null;
      });
    } else {
      setState(() => _loadingMore = true);
    }
    try {
      final artists = await CatalogApi.instance.artists(
        _platform,
        page: _page,
      );
      if (!mounted) return;
      setState(() {
        if (reset) {
          _artists = artists;
        } else {
          final seen = _artists.map((a) => a.id).toSet();
          _artists = [
            ..._artists,
            ...artists.where((a) => seen.add(a.id)),
          ];
        }
        _page++;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBody: true,
      appBar: AppBar(
        title: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(zh('歌手')),
            if (_artists.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text(
                zh('${_artists.length} 位'),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.normal,
                  color: Theme.of(
                    context,
                  ).colorScheme.onSurface.withValues(alpha: 0.55),
                ),
              ),
            ],
          ],
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null && _artists.isEmpty
                ? Center(child: Text(_error!))
                : NotificationListener<ScrollNotification>(
                    onNotification: (notification) {
                      if (!_loadingMore &&
                          notification.metrics.pixels >
                              notification.metrics.maxScrollExtent - 400) {
                        _load();
                      }
                      return false;
                    },
                    child: GridView.builder(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 112),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 4,
                            crossAxisSpacing: 20,
                            mainAxisSpacing: 24,
                            childAspectRatio: 0.74,
                          ),
                      itemCount: _artists.length,
                      itemBuilder: (context, index) =>
                          ArtistAvatarCell(store: widget.store, artist: _artists[index]),
                    ),
                  ),
          ),
        ],
      ),
      bottomNavigationBar: MiniPlayerBar(store: widget.store),
    );
  }
}

/// 歌手圆形头像格（首页歌手区与全部歌手页共用）。
class ArtistAvatarCell extends StatelessWidget {
  const ArtistAvatarCell({super.key, required this.store, required this.artist});

  final MusicStore store;
  final MusicArtist artist;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => MusicArtistPage(store: store, artist: artist),
        ),
      ),
      child: Column(
        children: [
          Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.25),
                  blurRadius: 12,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
            child: ClipOval(
              child: artist.coverUrl.isEmpty
                  ? Container(
                      width: 80,
                      height: 80,
                      color: scheme.primaryContainer,
                      child: const Icon(Icons.person_rounded, size: 36),
                    )
                  : musicNetworkImage(
                      artist.coverUrl,
                      width: 80,
                      height: 80,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        width: 80,
                        height: 80,
                        color: scheme.primaryContainer,
                        child: const Icon(Icons.person_rounded, size: 36),
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            artist.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );
  }
}

/// 歌手页：热门歌曲 + 专辑。
class MusicArtistPage extends StatefulWidget {
  const MusicArtistPage({super.key, required this.store, required this.artist});

  final MusicStore store;
  final MusicArtist artist;

  @override
  State<MusicArtistPage> createState() => _MusicArtistPageState();
}

class _MusicArtistPageState extends State<MusicArtistPage> {
  List<MusicSong> _songs = [];
  List<MusicPlaylist> _albums = [];
  late MusicArtist _artist = widget.artist;
  var _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // 简介/歌曲数/专辑数单独补，失败不影响歌曲。
    CatalogApi.instance.artistDetail(widget.artist).then((detail) {
      if (mounted) setState(() => _artist = detail);
    });
    try {
      final songs = await CatalogApi.instance.artistSongs(widget.artist);
      if (!mounted) return;
      setState(() {
        _songs = songs;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
    // 专辑单独拉，失败不影响热门歌曲。
    try {
      final albums = await CatalogApi.instance.artistAlbums(widget.artist);
      if (mounted) setState(() => _albums = albums);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final artist = _artist;
    return Scaffold(
      extendBody: true,
      appBar: AppBar(title: Text(zh('歌手'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text(_error!))
          : ListView(
              padding: const EdgeInsets.only(bottom: 112),
              children: [
                MusicDetailHeader(
                  title: artist.name,
                  coverUrl: artist.coverUrl,
                  roundCover: true,
                  platform: artist.platform,
                  showActions: false,
                  intro: artist.intro,
                  meta: [
                    if (artist.songCount > 0)
                      '${artist.songCount} 首歌'
                    else
                      '热门 ${_songs.length} 首',
                    if (artist.albumCount > 0)
                      '${artist.albumCount} 张专辑'
                    else if (_albums.isNotEmpty)
                      '${_albums.length} 张专辑',
                  ].join(' · '),
                  onPlayAll: null,
                  onShuffle: null,
                ),
                if (_albums.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
                    child: Text(
                      zh('专辑'),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 196,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      itemCount: _albums.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 14),
                      itemBuilder: (context, index) {
                        final album = _albums[index];
                        return SizedBox(
                          width: 132,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(18),
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => MusicAlbumPage(
                                  store: widget.store,
                                  album: album,
                                ),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(18),
                                  child: album.coverUrl.isEmpty
                                      ? Container(
                                          width: 132,
                                          height: 132,
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.primaryContainer,
                                          child: const Icon(
                                            Icons.album_rounded,
                                            size: 44,
                                          ),
                                        )
                                      : musicNetworkImage(
                                          album.coverUrl,
                                          width: 132,
                                          height: 132,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, _, _) => Container(
                                            width: 132,
                                            height: 132,
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.primaryContainer,
                                            child: const Icon(
                                              Icons.album_rounded,
                                              size: 44,
                                            ),
                                          ),
                                        ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  album.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (RegExp(
                                  r'^\d{4}',
                                ).hasMatch(album.intro))
                                  Text(
                                    album.intro.substring(0, 4),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurface
                                          .withValues(alpha: 0.55),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 6),
                  child: Text(
                    zh('全部歌曲'),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                for (var i = 0; i < _songs.length; i++)
                  MusicSongTile(
                    store: widget.store,
                    song: _songs[i],
                    platformBadge: true,
                    onTap: () => _play(context, widget.store, _songs, i),
                  ),
              ],
            ),
      bottomNavigationBar: MiniPlayerBar(store: widget.store),
    );
  }
}

/// 专辑页：专辑歌曲列表。
class MusicAlbumPage extends StatefulWidget {
  const MusicAlbumPage({super.key, required this.store, required this.album});

  final MusicStore store;
  final MusicPlaylist album;

  @override
  State<MusicAlbumPage> createState() => _MusicAlbumPageState();
}

class _MusicAlbumPageState extends State<MusicAlbumPage> {
  List<MusicSong> _songs = [];
  var _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    CatalogApi.instance
        .albumSongs(widget.album.platform, widget.album.id)
        .then((songs) {
          if (mounted) {
            setState(() {
              _songs = songs;
              _loading = false;
            });
          }
        })
        .catchError((Object error) {
          if (mounted) {
            setState(() {
              _error = '$error';
              _loading = false;
            });
          }
        });
  }

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    return Scaffold(
      extendBody: true,
      appBar: AppBar(title: Text(zh('专辑'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text(_error!))
          : ListView(
              padding: const EdgeInsets.only(bottom: 112),
              children: [
                MusicDetailHeader(
                  title: album.name,
                  coverUrl: album.coverUrl,
                  platform: album.platform,
                  creator: album.creator,
                  meta: '${_songs.length} 首',
                  intro: RegExp(r'^\d{4}').hasMatch(album.intro)
                      ? ''
                      : album.intro,
                  onPlayAll: _songs.isEmpty
                      ? null
                      : () => _play(context, widget.store, _songs, 0),
                  onShuffle: _songs.isEmpty
                      ? null
                      : () => playShuffled(context, widget.store, _songs),
                ),
                musicSongListTitle(context, _songs.length),
                for (var i = 0; i < _songs.length; i++)
                  MusicSongTile(
                    store: widget.store,
                    song: _songs[i],
                    index: i,
                    onTap: () => _play(context, widget.store, _songs, i),
                  ),
              ],
            ),
      bottomNavigationBar: MiniPlayerBar(store: widget.store),
    );
  }
}

/// MV 播放页（照慕夏）：16:9 视频 + 进度 + 全屏，
/// 下面歌名/歌手/平台色标。酷狗/网易取链，酷我/QQ 明确提示。
class MusicMvPage extends StatefulWidget {
  const MusicMvPage({super.key, required this.store, required this.mv});

  final MusicStore store;
  final MusicMv mv;

  @override
  State<MusicMvPage> createState() => _MusicMvPageState();
}

class _MusicMvPageState extends State<MusicMvPage> {
  VideoPlayerController? _controller;
  String? _error;
  var _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // 看 MV 时暂停音乐，避免双声。
    final player = MusicPlayerController.instance;
    if (player.playing) player.toggle();
    try {
      final url = await CatalogApi.instance.mvUrl(widget.mv);
      final controller = VideoPlayerController.networkUrl(Uri.parse(url));
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _controller = controller;
        _loading = false;
      });
      await controller.play();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error'.replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  String _time(Duration duration) {
    final m = duration.inMinutes;
    final s = (duration.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Widget _videoArea({bool fullscreen = false}) {
    final controller = _controller;
    if (_loading) {
      return const AspectRatio(
        aspectRatio: 16 / 9,
        child: ColoredBox(
          color: Colors.black,
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    if (_error != null || controller == null) {
      return AspectRatio(
        aspectRatio: 16 / 9,
        child: ColoredBox(
          color: Colors.black,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                _error ?? zh('MV 加载失败'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
        ),
      );
    }
    return AspectRatio(
      aspectRatio: controller.value.aspectRatio == 0
          ? 16 / 9
          : controller.value.aspectRatio,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: Colors.black, child: VideoPlayer(controller)),
          GestureDetector(
            onTap: () => setState(() {
              controller.value.isPlaying
                  ? controller.pause()
                  : controller.play();
            }),
            child: const ColoredBox(color: Colors.transparent),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: controller,
              builder: (context, value, _) => Container(
                color: Colors.black.withValues(alpha: 0.45),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    IconButton(
                      icon: Icon(
                        value.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        color: Colors.white,
                      ),
                      onPressed: () => setState(() {
                        value.isPlaying
                            ? controller.pause()
                            : controller.play();
                      }),
                    ),
                    Text(
                      _time(value.position),
                      style: const TextStyle(color: Colors.white),
                    ),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 3,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 8,
                          ),
                        ),
                        child: Slider(
                          value: value.duration.inMilliseconds == 0
                              ? 0
                              : (value.position.inMilliseconds /
                                        value.duration.inMilliseconds)
                                    .clamp(0.0, 1.0),
                          onChanged: (ratio) => controller.seekTo(
                            value.duration * ratio,
                          ),
                        ),
                      ),
                    ),
                    Text(
                      _time(value.duration),
                      style: const TextStyle(color: Colors.white),
                    ),
                    IconButton(
                      icon: Icon(
                        fullscreen
                            ? Icons.fullscreen_exit_rounded
                            : Icons.fullscreen_rounded,
                        color: Colors.white,
                      ),
                      onPressed: fullscreen
                          ? () => Navigator.of(context).pop()
                          : _openFullscreen,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openFullscreen() async {
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          extendBody: true,
          backgroundColor: Colors.black,
          body: Center(child: _videoArea(fullscreen: true)),
        ),
      ),
    );
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
    ]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final mv = widget.mv;
    return Scaffold(
      extendBody: true,
      appBar: AppBar(title: const Text('MV')),
      body: ListView(
        children: [
          _videoArea(),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  mv.name,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    if (mv.singer.isNotEmpty) ...[
                      Text(mv.singer, style: const TextStyle(fontSize: 15)),
                      const SizedBox(width: 10),
                    ],
                    musicPlatformBadge(mv.platform),
                  ],
                ),
                const SizedBox(height: 20),
                Text(
                  zh('正在仓鼠内播放'),
                  style: TextStyle(
                    color: Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: 0.7),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  zh('点画面可播放或暂停，右下角可全屏'),
                  style: TextStyle(
                    color: Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: 0.7),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

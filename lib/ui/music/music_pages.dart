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
              padding: const EdgeInsets.only(bottom: 24),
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
/// 小Q/小酷/咪咕；搜索历史落盘；结果行封面+名+歌手·时长+色标。
class MusicSearchPage extends StatefulWidget {
  const MusicSearchPage({super.key, required this.store});
  final MusicStore store;

  @override
  State<MusicSearchPage> createState() => _MusicSearchPageState();
}

class _MusicSearchPageState extends State<MusicSearchPage> {
  static const _types = <String>['单曲', '专辑', '歌手', '歌单', 'MV', '歌词'];
  static const _platformOrder = <String>['kg', 'wy', 'tx', 'kw', 'mg'];

  final _controller = TextEditingController();

  /// 搜索范围：all 综合 / kg wy tx kw mg 单平台。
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
      // 综合 = 五平台并行（咪咕签名限制自动跳过，单平台失败不拖垮）；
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
        padding: const EdgeInsets.only(bottom: 24),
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
        padding: const EdgeInsets.only(bottom: 24),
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
        padding: const EdgeInsets.only(bottom: 24),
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
        padding: const EdgeInsets.only(bottom: 24),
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
        padding: const EdgeInsets.only(bottom: 24),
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
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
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
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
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
                padding: const EdgeInsets.only(bottom: 24),
                children: [
                  MusicDetailHeader(
                    title: playlist.name,
                    coverUrl: playlist.coverUrl,
                    platform: playlist.local ? '' : playlist.platform,
                    creator: playlist.creator,
                    creatorAvatar: playlist.creatorAvatar,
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
                                  songs: _songs,
                                  local: true,
                                  platform: playlist.platform,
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
                padding: const EdgeInsets.only(bottom: 24),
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
        appBar: AppBar(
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
                  for (final item in musicPlatforms.where(
                    (p) => p.id != 'mg',
                  ))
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
      final songs = await CatalogApi.instance.playlistSongs(
        parsed.$1,
        parsed.$2,
      );
      if (songs.isEmpty) throw Exception('歌单里没有歌曲或接口无数据');
      store.savePlaylist(
        MusicPlaylist(
          id: 'local-${DateTime.now().millisecondsSinceEpoch}',
          name: zh('${platformName(parsed.$1)}歌单 ${parsed.$2}'),
          coverUrl: songs.first.coverUrl,
          songs: songs,
          local: true,
          platform: parsed.$1,
        ),
      );
      messenger.showSnackBar(
        SnackBar(content: Text(zh('已导入 ${songs.length} 首'))),
      );
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('$error')));
    }
  }
}

/// 本地页签：扫描常见目录的音频文件。
class MusicLocalPage extends StatefulWidget {
  const MusicLocalPage({super.key, required this.store});
  final MusicStore store;

  @override
  State<MusicLocalPage> createState() => _MusicLocalPageState();
}

class _MusicLocalPageState extends State<MusicLocalPage> {
  List<MusicSong>? _songs;
  var _scanning = false;

  Future<void> _scan() async {
    setState(() => _scanning = true);
    final songs = <MusicSong>[];
    final dirs = <Directory>[
      widget.store.downloadsDir,
      Directory('/storage/emulated/0/Music'),
      Directory('/storage/emulated/0/Download'),
      Directory('/storage/emulated/0/Download/Music'),
    ];
    const extensions = {'.mp3', '.flac', '.m4a', '.aac', '.ogg', '.wav'};
    for (final dir in dirs) {
      try {
        if (!await dir.exists()) continue;
        await for (final entity in dir.list(recursive: true)) {
          if (entity is! File) continue;
          if (!extensions.contains(path.extension(entity.path).toLowerCase())) {
            continue;
          }
          final base = path.basenameWithoutExtension(entity.path);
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
    if (!mounted) return;
    setState(() {
      _songs = songs;
      _scanning = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final songs = _songs;
    return Scaffold(
      appBar: AppBar(
        title: Text(zh('本地音乐')),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _scanning ? null : _scan,
          ),
        ],
      ),
      body: _scanning
          ? const Center(child: CircularProgressIndicator())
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
                    onPressed: _scan,
                    child: Text(zh('扫描本地音乐')),
                  ),
                ],
              ),
            )
          : songs.isEmpty
          ? Center(child: Text(zh('没扫到本地歌曲（Music/Download 目录）')))
          : ListView.builder(
              padding: const EdgeInsets.only(bottom: 24),
              itemCount: songs.length,
              itemBuilder: (context, index) => MusicSongTile(
                store: widget.store,
                song: songs[index],
                onTap: () => _play(context, widget.store, songs, index),
              ),
            ),
    );
  }
}

/// 我的页签：音源管理 / 主题 / 字体 / 下载 / 歌词 / 音质。
class MusicMinePage extends StatelessWidget {
  const MusicMinePage({super.key, required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: Text(zh('我的'))),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            Card(
              child: ListTile(
                leading: const Icon(Icons.library_music_rounded),
                title: Text(zh('仓鼠音乐')),
                subtitle: Text(zh('空壳播放器 · 音源由你导入')),
              ),
            ),
            const SizedBox(height: 16),
            Text(zh('音乐'), style: Theme.of(context).textTheme.titleMedium),
            Card(
              child: ListTile(
                leading: const Icon(Icons.source_rounded),
                title: Text(zh('音源管理')),
                subtitle: Text(
                  zh(
                    '已导入 ${store.sources.length} 个 · '
                    '已启用 ${store.sources.where((s) => s.enabled).length} 个',
                  ),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => MusicSourcesPage(store: store),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(zh('设置'), style: Theme.of(context).textTheme.titleMedium),
            Card(
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.brightness_6_rounded),
                    title: Text(zh('主题')),
                    subtitle: Text(
                      zh(switch (store.themeMode) {
                        'light' => '浅色',
                        'system' => '跟随系统',
                        _ => '深色',
                      }),
                    ),
                    onTap: () => _pickTheme(context),
                  ),
                  ListTile(
                    leading: const Icon(Icons.text_fields_rounded),
                    title: Text(zh('字体')),
                    subtitle: Text(
                      store.fontName.isEmpty ? zh('默认') : store.fontName,
                    ),
                    onTap: () => _pickFont(context),
                  ),
                  ListTile(
                    leading: const Icon(Icons.high_quality_rounded),
                    title: Text(zh('播放音质')),
                    subtitle: Text(qualityLabel(store.quality)),
                    onTap: () => _pickQuality(context),
                  ),
                  ListTile(
                    leading: const Icon(Icons.download_rounded),
                    title: Text(zh('下载设置')),
                    subtitle: Text(zh('命名方式、歌词文件')),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => MusicDownloadSettingsPage(store: store),
                      ),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.lyrics_rounded),
                    title: Text(zh('歌词设置')),
                    subtitle: Text(zh('对齐、翻译')),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => MusicLyricSettingsPage(store: store),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickTheme(BuildContext context) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(zh('主题')),
        children: [
          for (final (value, label) in [
            ('light', '浅色'),
            ('dark', '深色'),
            ('system', '跟随系统'),
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(value),
              child: Text(zh(label)),
            ),
        ],
      ),
    );
    if (picked != null) store.updateSettings((s) => s.themeMode = picked);
  }

  Future<void> _pickFont(BuildContext context) async {
    // 字体导入：选 ttf/otf 后以文件名记为字体名（系统字体回退）。
    // 真正加载需 FontLoader，文件名即 family 名时生效。
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(zh('字体')),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(''),
            child: Text(zh('系统默认字体')),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop('__import__'),
            child: Text(zh('导入字体添加（可多选）')),
          ),
        ],
      ),
    );
    if (picked == null) return;
    if (picked != '__import__') {
      store.updateSettings((s) => s.fontName = picked);
      return;
    }
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['ttf', 'otf'],
    );
    if (files.isEmpty) return;
    final name = path.basenameWithoutExtension(files.first.name);
    store.updateSettings((s) => s.fontName = name);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(zh('已记录字体 $name，重启后生效'))),
      );
    }
  }

  Future<void> _pickQuality(BuildContext context) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(zh('播放音质')),
        children: [
          for (final quality in musicQualities)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(quality),
              child: Text(qualityLabel(quality)),
            ),
        ],
      ),
    );
    if (picked != null) store.updateSettings((s) => s.quality = picked);
  }
}

class MusicDownloadSettingsPage extends StatelessWidget {
  const MusicDownloadSettingsPage({super.key, required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: Text(zh('下载设置'))),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            ListTile(
              leading: const Icon(Icons.folder_rounded),
              title: Text(zh('保存目录')),
              subtitle: Text(store.downloadsDir.path),
            ),
            const Divider(),
            Text(zh('歌曲命名方式')),
            for (final (value, label) in [
              ('name-singer', '歌名 - 歌手'),
              ('singer-name', '歌手 - 歌名'),
              ('name', '仅歌名'),
            ])
              ListTile(
                title: Text(zh(label)),
                trailing: store.downloadNaming == value
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () =>
                    store.updateSettings((s) => s.downloadNaming = value),
              ),
            SwitchListTile(
              title: Text(zh('另外下载歌词文件')),
              subtitle: Text(zh('在歌曲同目录保存 .lrc 歌词文件')),
              value: store.downloadLyricFile,
              onChanged: (value) =>
                  store.updateSettings((s) => s.downloadLyricFile = value),
            ),
          ],
        ),
        bottomNavigationBar: MiniPlayerBar(store: store),
      ),
    );
  }
}

class MusicLyricSettingsPage extends StatelessWidget {
  const MusicLyricSettingsPage({super.key, required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: Text(zh('歌词设置'))),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            Text(zh('对齐方式')),
            for (final (value, label) in [('left', '左对齐'), ('center', '居中对齐')])
              ListTile(
                title: Text(zh(label)),
                trailing: store.lyricAlign == value
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () =>
                    store.updateSettings((s) => s.lyricAlign = value),
              ),
            SwitchListTile(
              title: Text(zh('显示翻译')),
              subtitle: Text(zh('外语歌原文下方显示中文译文（歌词源有翻译时）')),
              value: store.lyricTranslation,
              onChanged: (value) =>
                  store.updateSettings((s) => s.lyricTranslation = value),
            ),
          ],
        ),
        bottomNavigationBar: MiniPlayerBar(store: store),
      ),
    );
  }
}

/// 音源管理：链接导入 / 文件多选导入 / 粘贴代码导入。
class MusicSourcesPage extends StatelessWidget {
  const MusicSourcesPage({super.key, required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: Text(zh('音源管理'))),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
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
            const SizedBox(height: 16),
            Text(
              zh(
                '已导入 (${store.sources.length}) · '
                '已启用 ${store.sources.where((s) => s.enabled).length} 个',
              ),
            ),
            const SizedBox(height: 8),
            if (store.sources.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      Text(zh('还没有音源')),
                      const SizedBox(height: 8),
                      Text(
                        zh(
                          '本 App 是空壳，不内置音源。导入 LX Music 自定义音源脚本（.js）后即可解析播放。',
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              )
            else
              for (final source in store.sources)
                Card(
                  child: ListTile(
                    title: Text(source.name),
                    subtitle: Text(
                      [
                        if (source.version.isNotEmpty) 'v${source.version}',
                        if (source.platforms.isNotEmpty)
                          source.platforms
                              .map(platformName)
                              .join(' / '),
                        if (source.qualities.isNotEmpty)
                          source.qualities.join(' '),
                      ].join(' · '),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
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
                        IconButton(
                          icon: const Icon(Icons.delete_rounded),
                          onPressed: () async {
                            LxHost.instance.invalidate(source.id);
                            await store.removeSource(source);
                          },
                        ),
                      ],
                    ),
                  ),
                ),
            const SizedBox(height: 16),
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

  Widget _importCard(
    BuildContext context,
    IconData icon,
    String label,
    VoidCallback onTap,
  ) {
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Column(
            children: [Icon(icon), const SizedBox(height: 8), Text(zh(label))],
          ),
        ),
      ),
    );
  }

  Future<void> _addScript(BuildContext context, String script) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final source = await store.importSource(script);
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
      if (context.mounted) await _addScript(context, script);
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
    await _addScript(context, script);
  }
}

/// 全屏播放页：封面、歌词滚动、进度、控制、音质、队列、收藏、下载。
class MusicPlayerPage extends StatelessWidget {
  const MusicPlayerPage({super.key, required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    final player = MusicPlayerController.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([player, store]),
      builder: (context, _) {
        final song = player.current;
        return Scaffold(
          appBar: AppBar(
            title: Text(song?.name ?? zh('仓鼠音乐')),
            actions: [
              if (song != null)
                IconButton(
                  icon: Icon(
                    store.isFavorite(song.id)
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                  ),
                  onPressed: () => store.toggleFavorite(song),
                ),
              if (song != null)
                IconButton(
                  icon: const Icon(Icons.download_rounded),
                  onPressed: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    try {
                      final file = await player.download(song);
                      messenger.showSnackBar(
                        SnackBar(content: Text(zh('已下载到 ${file.path}'))),
                      );
                    } catch (error) {
                      messenger.showSnackBar(
                        SnackBar(content: Text('$error')),
                      );
                    }
                  },
                ),
            ],
          ),
          body: song == null
              ? Center(child: Text(zh('未播放')))
              : Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color.alphaBlend(
                          Theme.of(context).colorScheme.primary.withValues(
                            alpha:
                                Theme.of(context).brightness ==
                                    Brightness.dark
                                ? 0.28
                                : 0.16,
                          ),
                          Theme.of(context).colorScheme.surface,
                        ),
                        Theme.of(context).colorScheme.surface,
                      ],
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                  child: Column(
                    children: [
                      Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(24),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.35),
                              blurRadius: 28,
                              offset: const Offset(0, 12),
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(24),
                          child: song.coverUrl.isEmpty
                            ? Container(
                                width: 240,
                                height: 240,
                                color: Theme.of(
                                  context,
                                ).colorScheme.primaryContainer,
                                child: const Icon(
                                  Icons.music_note_rounded,
                                  size: 96,
                                ),
                              )
                              : musicNetworkImage(
                                  song.coverUrl,
                                  width: 240,
                                  height: 240,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) => Container(
                                    width: 240,
                                    height: 240,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primaryContainer,
                                    child: const Icon(
                                      Icons.music_note_rounded,
                                      size: 96,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        song.name,
                        style: Theme.of(context).textTheme.headlineSmall,
                        textAlign: TextAlign.center,
                      ),
                      Text(song.singer, textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      Expanded(child: _LyricView(store: store)),
                      StreamBuilder<Duration>(
                        stream: player.positionStream,
                        builder: (context, snapshot) {
                          final position = snapshot.data ?? Duration.zero;
                          final total =
                              player.duration ??
                              Duration(seconds: song.durationSeconds);
                          final max = total.inMilliseconds.toDouble();
                          return Column(
                            children: [
                              Slider(
                                value: max <= 0
                                    ? 0
                                    : position.inMilliseconds
                                          .clamp(0, max.toInt())
                                          .toDouble(),
                                max: max <= 0 ? 1 : max,
                                onChanged: (value) => player.seek(
                                  Duration(milliseconds: value.toInt()),
                                ),
                              ),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(_format(position)),
                                  Text(_format(total)),
                                ],
                              ),
                            ],
                          );
                        },
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            icon: Icon(switch (player.mode) {
                              MusicPlayMode.loop => Icons.repeat_rounded,
                              MusicPlayMode.shuffle => Icons.shuffle_rounded,
                              MusicPlayMode.single =>
                                Icons.repeat_one_rounded,
                            }),
                            onPressed: player.cycleMode,
                          ),
                          IconButton(
                            iconSize: 40,
                            icon: const Icon(Icons.skip_previous_rounded),
                            onPressed: player.previous,
                          ),
                          IconButton(
                            iconSize: 64,
                            icon: player.resolving
                                ? const CircularProgressIndicator()
                                : Icon(
                                    player.playing
                                        ? Icons.pause_circle_filled_rounded
                                        : Icons.play_circle_filled_rounded,
                                  ),
                            onPressed: player.toggle,
                          ),
                          IconButton(
                            iconSize: 40,
                            icon: const Icon(Icons.skip_next_rounded),
                            onPressed: player.next,
                          ),
                          IconButton(
                            icon: const Icon(Icons.queue_music_rounded),
                            onPressed: () => showMusicQueue(context, store),
                          ),
                        ],
                      ),
                      TextButton(
                        onPressed: () => _pickQuality(context),
                        child: Text(
                          zh('音质：${qualityLabel(store.quality)}'),
                        ),
                      ),
                      if (player.error != null)
                        Text(
                          player.error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                          textAlign: TextAlign.center,
                        ),
                    ],
                    ),
                  ),
                ),
        );
      },
    );
  }

  String _format(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  Future<void> _pickQuality(BuildContext context) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(zh('播放音质')),
        children: [
          for (final quality in musicQualities)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(quality),
              child: Text(qualityLabel(quality)),
            ),
        ],
      ),
    );
    if (picked != null) store.updateSettings((s) => s.quality = picked);
  }
}

class _LyricView extends StatelessWidget {
  const _LyricView({required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    final player = MusicPlayerController.instance;
    if (player.lyrics.isEmpty) {
      return Center(child: Text(zh('暂无歌词')));
    }
    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snapshot) {
        final position = snapshot.data ?? Duration.zero;
        var currentIndex = 0;
        for (var i = 0; i < player.lyrics.length; i++) {
          if (player.lyrics[i].time <= position) currentIndex = i;
        }
        final start = (currentIndex - 2).clamp(0, player.lyrics.length);
        final end = (currentIndex + 4).clamp(0, player.lyrics.length);
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: store.lyricAlign == 'center'
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.start,
          children: [
            for (var i = start; i < end; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  player.lyrics[i].text,
                  textAlign: store.lyricAlign == 'center'
                      ? TextAlign.center
                      : TextAlign.left,
                  style: TextStyle(
                    fontSize: i == currentIndex ? 20 : 15,
                    fontWeight: i == currentIndex
                        ? FontWeight.w700
                        : FontWeight.normal,
                    color: i == currentIndex
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(
                            context,
                          ).colorScheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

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
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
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
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Row(
              children: [
                for (final platform in const [('kg', '酷狗'), ('wy', '网易')])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(zh(platform.$2)),
                      selected: _platform == platform.$1,
                      onSelected: (_) {
                        setState(() => _platform = platform.$1);
                        _load(reset: true);
                      },
                    ),
                  ),
              ],
            ),
          ),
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
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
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
            child: CircleAvatar(
              radius: 40,
              backgroundColor: scheme.primaryContainer,
              backgroundImage: artist.coverUrl.isEmpty
                  ? null
                  : NetworkImage(
                    artist.coverUrl,
                    headers: musicImageHeaders(artist.coverUrl),
                  ),
              onBackgroundImageError: artist.coverUrl.isEmpty
                  ? null
                  : (_, _) {},
              child: artist.coverUrl.isEmpty
                  ? const Icon(Icons.person_rounded, size: 36)
                  : null,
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
      appBar: AppBar(title: Text(zh('歌手'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text(_error!))
          : ListView(
              padding: const EdgeInsets.only(bottom: 24),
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
      appBar: AppBar(title: Text(zh('专辑'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text(_error!))
          : ListView(
              padding: const EdgeInsets.only(bottom: 24),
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

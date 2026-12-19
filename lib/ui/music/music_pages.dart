import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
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

/// 通用歌曲列表页（我喜欢/最近/下载）。
class MusicSongListPage extends StatelessWidget {
  const MusicSongListPage({
    super.key,
    required this.store,
    required this.title,
    required this.songs,
  });

  final MusicStore store;
  final String title;
  final List<MusicSong> songs;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(zh(title))),
      body: songs.isEmpty
          ? Center(child: Text(zh('还没有歌曲')))
          : ListView.builder(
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

/// 搜索页：五平台切换 + 聚合。
class MusicSearchPage extends StatefulWidget {
  const MusicSearchPage({super.key, required this.store});
  final MusicStore store;

  @override
  State<MusicSearchPage> createState() => _MusicSearchPageState();
}

class _MusicSearchPageState extends State<MusicSearchPage> {
  final _controller = TextEditingController();
  var _platform = 'all';
  List<MusicSong> _results = [];
  var _loading = false;
  String? _error;

  Future<void> _search() async {
    final keyword = _controller.text.trim();
    if (keyword.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (_platform == 'all') {
        final lists = await Future.wait([
          for (final platform in musicPlatforms)
            CatalogApi.instance
                .search(platform.id, keyword)
                .catchError((_) => <MusicSong>[]),
        ]);
        // 聚合：按平台轮流交错。
        final merged = <MusicSong>[];
        final maxLength = lists.fold(0, (max, list) => list.length > max ? list.length : max);
        for (var i = 0; i < maxLength; i++) {
          for (final list in lists) {
            if (i < list.length) merged.add(list[i]);
          }
        }
        if (!mounted) return;
        setState(() => _results = merged);
      } else {
        final results = await CatalogApi.instance.search(_platform, keyword);
        if (!mounted) return;
        setState(() => _results = results);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(
            hintText: zh('搜索歌名 / 歌手'),
            border: InputBorder.none,
          ),
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _search(),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.search_rounded),
            onPressed: _search,
          ),
        ],
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(zh('聚合')),
                    selected: _platform == 'all',
                    onSelected: (_) {
                      setState(() => _platform = 'all');
                      _search();
                    },
                  ),
                ),
                for (final platform in musicPlatforms)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(zh(platform.name)),
                      selected: _platform == platform.id,
                      onSelected: (_) {
                        setState(() => _platform = platform.id);
                        _search();
                      },
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_error!, textAlign: TextAlign.center),
                    ),
                  )
                : ListView.builder(
                    itemCount: _results.length,
                    itemBuilder: (context, index) => MusicSongTile(
                      store: widget.store,
                      song: _results[index],
                      onTap: () =>
                          _play(context, widget.store, _results, index),
                    ),
                  ),
          ),
        ],
      ),
      bottomNavigationBar: MiniPlayerBar(store: widget.store),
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
  var _loading = true;
  String? _error;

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

  @override
  Widget build(BuildContext context) {
    final playlist = widget.playlist;
    return Scaffold(
      appBar: AppBar(title: Text(playlist.name)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text(_error!))
          : ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: playlist.coverUrl.isEmpty
                            ? Container(
                                width: 96,
                                height: 96,
                                color: Theme.of(
                                  context,
                                ).colorScheme.primaryContainer,
                                child: const Icon(
                                  Icons.queue_music_rounded,
                                  size: 40,
                                ),
                              )
                            : Image.network(
                                playlist.coverUrl,
                                width: 96,
                                height: 96,
                                fit: BoxFit.cover,
                              ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              playlist.name,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            Text(
                              zh(
                                '${platformName(playlist.platform)} · ${_songs.length} 首'
                                '${playlist.playCount > 0 ? ' · ${playlist.playCountText} 播放' : ''}',
                              ),
                            ),
                            const SizedBox(height: 8),
                            FilledButton.icon(
                              onPressed: _songs.isEmpty
                                  ? null
                                  : () =>
                                        _play(context, widget.store, _songs, 0),
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: Text(zh('播放全部')),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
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
    return Scaffold(
      appBar: AppBar(title: Text(zh(widget.rank.name))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text(_error!))
          : ListView.builder(
              itemCount: _songs.length,
              itemBuilder: (context, index) => MusicSongTile(
                store: widget.store,
                song: _songs[index],
                index: index,
                onTap: () => _play(context, widget.store, _songs, index),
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
                      borderRadius: BorderRadius.circular(8),
                      child: playlist.coverUrl.isEmpty
                          ? Container(
                              width: 48,
                              height: 48,
                              color: Theme.of(
                                context,
                              ).colorScheme.primaryContainer,
                              child: const Icon(Icons.queue_music_rounded),
                            )
                          : Image.network(
                              playlist.coverUrl,
                              width: 48,
                              height: 48,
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
          padding: const EdgeInsets.all(16),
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
          padding: const EdgeInsets.all(16),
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
          padding: const EdgeInsets.all(16),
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
          padding: const EdgeInsets.all(16),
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
        borderRadius: BorderRadius.circular(12),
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
      } else if (file.bytes != null) {
        script = utf8.decode(file.bytes!);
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
              : Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      ClipRRect(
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
                            : Image.network(
                                song.coverUrl,
                                width: 240,
                                height: 240,
                                fit: BoxFit.cover,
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

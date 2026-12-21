import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../radio/radio_catalog.dart';
import '../../radio/radio_models.dart';
import '../../radio/radio_player.dart';
import '../../radio/radio_store.dart';
import '../../zh_script.dart';

/// 仓鼠电台子软件：大厅第六卡进入，底部页签 发现/搜索/收藏/最近/我的。
/// 目录借鉴 WanderDial 在线目录（Radio Browser 数据），存 radio/ 物理
/// 分开；播放 just_audio，与仓鼠音乐互斥。仓鼠图标只作标识不可点；
/// 发现页系统返回回大厅，其他页签先回发现。我的页无关于。
class RadioAppPage extends StatefulWidget {
  const RadioAppPage({super.key});

  @override
  State<RadioAppPage> createState() => _RadioAppPageState();
}

class _RadioAppPageState extends State<RadioAppPage> {
  final _catalog = RadioCatalog();
  RadioStore? _store;
  var _tab = 0;
  var _catalogReady = false;
  String? _catalogStage;
  String? _catalogError;
  final _visited = <int>{0};
  final _pageCache = <int, Widget>{};

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final store = await RadioStore.load();
    RadioPlayerController.instance.attachStore(store);
    if (!mounted) return;
    setState(() => _store = store);
    if (await _catalog.openLocal()) {
      if (mounted) setState(() => _catalogReady = true);
      // 后台静默检查目录更新（失败不打扰，继续用本机目录）。
      unawaited(_catalog.downloadOrUpdate().catchError((_) => false));
      return;
    }
    await _downloadCatalog();
  }

  Future<void> _downloadCatalog() async {
    setState(() {
      _catalogError = null;
      _catalogStage = '正在下载电台目录…';
    });
    try {
      await _catalog.downloadOrUpdate(
        onProgress: (stage) {
          if (mounted) setState(() => _catalogStage = stage);
        },
      );
      if (mounted) {
        setState(() {
          _catalogReady = true;
          _catalogStage = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _catalogStage = null;
          _catalogError = '$e';
        });
      }
    }
  }

  Widget _page(int tab, RadioStore store) {
    return _pageCache.putIfAbsent(
      tab,
      () => switch (tab) {
        0 => _DiscoverPage(catalog: _catalog, store: store),
        1 => _SearchPage(catalog: _catalog, store: store),
        2 => _StationListPage(
            store: store,
            emptyText: '还没有收藏的电台',
            stations: () => store.favorites,
          ),
        3 => _StationListPage(
            store: store,
            emptyText: '还没有收听记录',
            stations: () => store.recent,
            onClear: store.clearRecent,
          ),
        _ => _MinePage(
            catalog: _catalog,
            store: store,
            onCatalogUpdated: () => setState(() {}),
          ),
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = _store;
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _tab != 0) setState(() => _tab = 0);
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.asset(
                  'assets/cangshu-icon-1024.png',
                  width: 30,
                  height: 30,
                  cacheWidth: 90,
                  errorBuilder: (_, _, _) =>
                      const Icon(Icons.radio_rounded, size: 28),
                ),
              ),
              const SizedBox(width: 10),
              Text(zh('仓鼠电台')),
            ],
          ),
        ),
        body: store == null
            ? const Center(child: CircularProgressIndicator())
            : !_catalogReady
                ? _CatalogGate(
                    stage: _catalogStage,
                    error: _catalogError,
                    onRetry: _downloadCatalog,
                  )
                : Column(
                    children: [
                      Expanded(
                        child: Stack(
                          children: [
                            for (final tab in _visited)
                              Offstage(
                                offstage: tab != _tab,
                                child: TickerMode(
                                  enabled: tab == _tab,
                                  child: _page(tab, store),
                                ),
                              ),
                          ],
                        ),
                      ),
                      _MiniBar(store: store),
                    ],
                  ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: (i) => setState(() {
            _tab = i;
            _visited.add(i);
          }),
          destinations: [
            NavigationDestination(
              icon: const Icon(Icons.explore_outlined),
              selectedIcon: const Icon(Icons.explore_rounded),
              label: zh('发现'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.search_rounded),
              label: zh('搜索'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.favorite_border_rounded),
              selectedIcon: const Icon(Icons.favorite_rounded),
              label: zh('收藏'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.history_rounded),
              label: zh('最近'),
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
  }
}

class _CatalogGate extends StatelessWidget {
  const _CatalogGate({required this.stage, required this.error, required this.onRetry});

  final String? stage;
  final String? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.radio_rounded, size: 64),
            const SizedBox(height: 20),
            if (error == null) ...[
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(zh(stage ?? '正在准备电台目录…'), textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Text(
                zh('首次进入需下载约 6 MB 电台目录，之后离线可用'),
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ] else ...[
              Text(zh('电台目录下载失败'), style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(error!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: onRetry, child: Text(zh('重试'))),
            ],
          ],
        ),
      ),
    );
  }
}

/// 电台行：首字图标 + 台名 + 副标题 + 收藏。
class _StationTile extends StatelessWidget {
  const _StationTile({required this.station, required this.store, this.onDelete});

  final RadioStation station;
  final RadioStore store;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final player = RadioPlayerController.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([player, store]),
      builder: (context, _) {
        final isCurrent = player.current?.key == station.key;
        return ListTile(
          leading: CircleAvatar(
            child: Text(
              station.name.isEmpty
                  ? '台'
                  : String.fromCharCode(station.name.runes.first),
            ),
          ),
          title: Text(
            station.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: isCurrent
                ? TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w700,
                  )
                : null,
          ),
          subtitle: Text(
            isCurrent && player.error != null ? player.error! : station.subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isCurrent && player.loading)
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (isCurrent && player.playing)
                const Icon(Icons.graphic_eq_rounded),
              IconButton(
                icon: Icon(
                  store.isFavorite(station)
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  color: store.isFavorite(station) ? Colors.redAccent : null,
                ),
                onPressed: () => store.toggleFavorite(station),
              ),
              if (onDelete != null)
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: onDelete,
                ),
            ],
          ),
          onTap: () {
            if (isCurrent) {
              unawaited(player.toggle());
            } else {
              unawaited(player.playStation(station));
            }
          },
        );
      },
    );
  }
}

class _MiniBar extends StatelessWidget {
  const _MiniBar({required this.store});

  final RadioStore store;

  @override
  Widget build(BuildContext context) {
    final player = RadioPlayerController.instance;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final station = player.current;
        if (station == null) return const SizedBox.shrink();
        return Material(
          elevation: 6,
          child: ListTile(
            leading: const CircleAvatar(child: Icon(Icons.radio_rounded)),
            title: Text(station.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              player.error ??
                  (player.loading
                      ? '正在连接线路 ${player.sourceIndex + 1}…'
                      : '${station.subtitle} · 线路 ${player.sourceIndex + 1}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (player.sleepRemaining != null)
                  Text(
                    '${player.sleepRemaining!.inMinutes + 1} 分钟',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                IconButton(
                  icon: player.loading
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          player.playing
                              ? Icons.pause_circle_filled_rounded
                              : Icons.play_circle_filled_rounded,
                          size: 36,
                        ),
                  onPressed: () => unawaited(player.toggle()),
                ),
              ],
            ),
            onTap: () => _showPlayerSheet(context, store),
          ),
        );
      },
    );
  }
}

void _showPlayerSheet(BuildContext context, RadioStore store) {
  final player = RadioPlayerController.instance;
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (context) => ListenableBuilder(
      listenable: Listenable.merge([player, store]),
      builder: (context, _) {
        final station = player.current;
        if (station == null) return const SizedBox(height: 80);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.radio_rounded, size: 56),
                const SizedBox(height: 12),
                Text(
                  station.name,
                  style: Theme.of(context).textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                Text(player.error ?? station.subtitle, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      icon: Icon(
                        store.isFavorite(station)
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        color: store.isFavorite(station) ? Colors.redAccent : null,
                      ),
                      onPressed: () => store.toggleFavorite(station),
                    ),
                    IconButton(
                      iconSize: 64,
                      icon: player.loading
                          ? const SizedBox(
                              width: 40,
                              height: 40,
                              child: CircularProgressIndicator(),
                            )
                          : Icon(
                              player.playing
                                  ? Icons.pause_circle_filled_rounded
                                  : Icons.play_circle_filled_rounded,
                            ),
                      onPressed: () => unawaited(player.toggle()),
                    ),
                    IconButton(
                      icon: const Icon(Icons.stop_circle_outlined),
                      onPressed: () {
                        unawaited(player.stop());
                        Navigator.of(context).pop();
                      },
                    ),
                  ],
                ),
                if (station.sources.length > 1) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (var i = 0; i < station.sources.length; i++)
                        ChoiceChip(
                          label: Text(
                            '线路 ${i + 1}'
                            '${station.sources[i].format.isEmpty ? '' : ' ${station.sources[i].format}'}'
                            '${station.sources[i].bitrate > 0 ? ' ${station.sources[i].bitrate}k' : ''}',
                          ),
                          selected: player.sourceIndex == i,
                          onSelected: (_) => unawaited(player.switchSource(i)),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                _SleepTimerRow(player: player),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _SleepTimerRow extends StatelessWidget {
  const _SleepTimerRow({required this.player});

  final RadioPlayerController player;

  @override
  Widget build(BuildContext context) {
    final remain = player.sleepRemaining;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Icon(Icons.bedtime_outlined, size: 20),
        const SizedBox(width: 6),
        Text(remain == null ? zh('睡眠定时') : '剩余 ${remain.inMinutes + 1} 分钟'),
        const SizedBox(width: 8),
        for (final minutes in [15, 30, 60, 120])
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ActionChip(
              label: Text('$minutes'),
              onPressed: () =>
                  player.setSleepTimer(Duration(minutes: minutes)),
            ),
          ),
        if (remain != null)
          ActionChip(
            label: Text(zh('关闭')),
            onPressed: () => player.setSleepTimer(null),
          ),
      ],
    );
  }
}

/// 发现：国家 / 地区 / 类型筛选 + 分页列表（中国默认）。
class _DiscoverPage extends StatefulWidget {
  const _DiscoverPage({required this.catalog, required this.store});

  final RadioCatalog catalog;
  final RadioStore store;

  @override
  State<_DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<_DiscoverPage> {
  List<(String, int)> _countries = const [];
  List<(String, int)> _areas = const [];
  List<(String, int)> _genres = const [];
  String _code = 'CN';
  String _area = '';
  String _genre = '';
  List<RadioStation> _stations = const [];
  var _loading = true;
  var _loadingMore = false;
  var _hasMore = true;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 400) {
        _loadMore();
      }
    });
    _init();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final countries = await widget.catalog.countries();
    final genres = await widget.catalog.genres();
    if (!mounted) return;
    setState(() {
      // 中国置顶，其余按台数。
      _countries = [
        ...countries.where((c) => c.$1 == 'CN'),
        ...countries.where((c) => c.$1 != 'CN'),
      ];
      _genres = genres;
    });
    await _reload();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final areas = _code.isEmpty
        ? const <(String, int)>[]
        : await widget.catalog.areas(_code);
    final stations = await widget.catalog.browse(
      code: _code,
      area: _area,
      genre: _genre,
    );
    if (!mounted) return;
    setState(() {
      _areas = areas;
      _stations = stations;
      _hasMore = stations.length >= 60;
      _loading = false;
    });
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    _loadingMore = true;
    final more = await widget.catalog.browse(
      code: _code,
      area: _area,
      genre: _genre,
      offset: _stations.length,
    );
    if (mounted) {
      setState(() {
        _stations = [..._stations, ...more];
        _hasMore = more.length >= 60;
      });
    }
    _loadingMore = false;
  }

  Widget _chipRow(
    List<(String, String)> items,
    String selected,
    void Function(String) onSelect,
  ) {
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        children: [
          for (final (value, label) in items)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(label),
                selected: selected == value,
                onSelected: (_) => onSelect(value),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _chipRow(
          [
            ('', zh('全部国家')),
            for (final (code, n) in _countries.take(40))
              (code, '${countryNames[code] ?? code} $n'),
          ],
          _code,
          (v) => setState(() {
            _code = v;
            _area = '';
            _reload();
          }),
        ),
        if (_areas.isNotEmpty)
          _chipRow(
            [('', zh('全部地区')), for (final (area, n) in _areas) (area, '$area $n')],
            _area,
            (v) => setState(() {
              _area = v;
              _reload();
            }),
          ),
        _chipRow(
          [('', zh('全部类型')), for (final (genre, n) in _genres) (genre, '$genre $n')],
          _genre,
          (v) => setState(() {
            _genre = v;
            _reload();
          }),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _stations.isEmpty
                  ? Center(child: Text(zh('这个分类下没有电台')))
                  : ListView.builder(
                      controller: _scroll,
                      itemCount: _stations.length + (_hasMore ? 1 : 0),
                      itemBuilder: (context, i) {
                        if (i >= _stations.length) {
                          return const Padding(
                            padding: EdgeInsets.all(16),
                            child: Center(child: CircularProgressIndicator()),
                          );
                        }
                        return _StationTile(
                          station: _stations[i],
                          store: widget.store,
                        );
                      },
                    ),
        ),
      ],
    );
  }
}

class _SearchPage extends StatefulWidget {
  const _SearchPage({required this.catalog, required this.store});

  final RadioCatalog catalog;
  final RadioStore store;

  @override
  State<_SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<_SearchPage> {
  final _controller = TextEditingController();
  List<RadioStation> _results = const [];
  var _searching = false;
  var _searched = false;
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      final query = value.trim();
      if (query.isEmpty) {
        if (mounted) {
          setState(() {
            _results = const [];
            _searched = false;
          });
        }
        return;
      }
      setState(() => _searching = true);
      final results = await widget.catalog.search(query);
      if (!mounted || _controller.text.trim() != query) return;
      setState(() {
        _results = results;
        _searching = false;
        _searched = true;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: SearchBar(
            controller: _controller,
            hintText: zh('搜台名 / 地区 / 类型，如：北京 交通'),
            leading: const Icon(Icons.search_rounded),
            onChanged: _onChanged,
          ),
        ),
        Expanded(
          child: _searching
              ? const Center(child: CircularProgressIndicator())
              : _results.isEmpty
                  ? Center(
                      child: Text(
                        zh(_searched ? '没找到这个台' : '输入关键词搜索全球电台'),
                      ),
                    )
                  : ListView.builder(
                      itemCount: _results.length,
                      itemBuilder: (context, i) => _StationTile(
                        station: _results[i],
                        store: widget.store,
                      ),
                    ),
        ),
      ],
    );
  }
}

class _StationListPage extends StatelessWidget {
  const _StationListPage({
    required this.store,
    required this.emptyText,
    required this.stations,
    this.onClear,
  });

  final RadioStore store;
  final String emptyText;
  final List<RadioStation> Function() stations;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final list = stations();
        if (list.isEmpty) return Center(child: Text(zh(emptyText)));
        return Column(
          children: [
            if (onClear != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: onClear,
                  child: Text(zh('清空记录')),
                ),
              ),
            Expanded(
              child: ListView.builder(
                itemCount: list.length,
                itemBuilder: (context, i) =>
                    _StationTile(station: list[i], store: store),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 我的：自建电台（粘贴地址 / M3U 导入）、目录更新、睡眠定时。
/// 无关于页；目录来源致谢一行小字。
class _MinePage extends StatefulWidget {
  const _MinePage({
    required this.catalog,
    required this.store,
    required this.onCatalogUpdated,
  });

  final RadioCatalog catalog;
  final RadioStore store;
  final VoidCallback onCatalogUpdated;

  @override
  State<_MinePage> createState() => _MinePageState();
}

class _MinePageState extends State<_MinePage> {
  var _updating = false;
  String? _updateStage;

  void _toast(String text) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _addCustomDialog() async {
    final nameController = TextEditingController();
    final urlController = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zh('添加自建电台')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              decoration: InputDecoration(labelText: zh('台名')),
            ),
            TextField(
              controller: urlController,
              decoration: InputDecoration(labelText: zh('直播地址（http/https）')),
              keyboardType: TextInputType.url,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(zh('添加')),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      final added = widget.store.addCustom(
        nameController.text,
        urlController.text,
      );
      _toast(added ? '已添加自建电台' : '台名不能为空，地址需以 http/https 开头');
    }
  }

  Future<void> _importM3uFile() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['m3u', 'm3u8', 'txt'],
      );
      if (files.isEmpty || !mounted) return;
      final file = files.first;
      if (((await file.length()) ?? 0) > 1024 * 1024) {
        _toast('文件太大（上限 1 MB）');
        return;
      }
      final bytes = file.path != null
          ? await File(file.path!).readAsBytes()
          : await file.readAsBytes();
      final count = widget.store.importM3u(
        utf8.decode(bytes, allowMalformed: true),
      );
      if (mounted) _toast('已导入 $count 个自建电台');
    } catch (e) {
      if (mounted) _toast('导入失败：$e');
    }
  }

  Future<void> _importM3uPaste() async {
    final controller = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zh('粘贴 M3U 导入')),
        content: TextField(
          controller: controller,
          maxLines: 8,
          decoration: InputDecoration(hintText: zh('把 M3U 内容粘贴到这里')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(zh('导入')),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      final count = widget.store.importM3u(controller.text);
      _toast('已导入 $count 个自建电台');
    }
  }

  Future<void> _updateCatalog() async {
    setState(() {
      _updating = true;
      _updateStage = '正在检查目录…';
    });
    try {
      await widget.catalog.downloadOrUpdate(
        force: true,
        onProgress: (stage) {
          if (mounted) setState(() => _updateStage = stage);
        },
      );
      if (mounted) {
        _toast('目录已更新：${widget.catalog.stationCount} 个电台');
        widget.onCatalogUpdated();
      }
    } catch (e) {
      if (mounted) _toast('更新失败，继续用本机目录');
    } finally {
      if (mounted) {
        setState(() {
          _updating = false;
          _updateStage = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final player = RadioPlayerController.instance;
    return ListView(
      children: [
        ListTile(
          leading: const Icon(Icons.library_music_outlined),
          title: Text(zh('电台目录')),
          subtitle: Text(
            _updateStage ??
                '共 ${widget.catalog.stationCount} 个电台 · 数据来自 Radio Browser，经 WanderDial 整理',
          ),
          trailing: _updating
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : TextButton(
                  onPressed: _updateCatalog,
                  child: Text(zh('检查更新')),
                ),
        ),
        const Divider(),
        ListenableBuilder(
          listenable: player,
          builder: (context, _) => ListTile(
            leading: const Icon(Icons.bedtime_outlined),
            title: Text(zh('睡眠定时')),
            subtitle: Text(
              player.sleepRemaining == null
                  ? zh('未开启')
                  : '剩余 ${player.sleepRemaining!.inMinutes + 1} 分钟',
            ),
            trailing: PopupMenuButton<int>(
              onSelected: (minutes) => player.setSleepTimer(
                minutes == 0 ? null : Duration(minutes: minutes),
              ),
              itemBuilder: (context) => [
                for (final m in [15, 30, 45, 60, 90, 120])
                  PopupMenuItem(value: m, child: Text('$m 分钟')),
                PopupMenuItem(value: 0, child: Text(zh('关闭'))),
              ],
            ),
          ),
        ),
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            zh('自建电台'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        ListTile(
          leading: const Icon(Icons.add_link_rounded),
          title: Text(zh('粘贴直播地址添加')),
          onTap: _addCustomDialog,
        ),
        ListTile(
          leading: const Icon(Icons.upload_file_outlined),
          title: Text(zh('导入 M3U 文件')),
          onTap: _importM3uFile,
        ),
        ListTile(
          leading: const Icon(Icons.content_paste_rounded),
          title: Text(zh('粘贴 M3U 导入')),
          onTap: _importM3uPaste,
        ),
        ListenableBuilder(
          listenable: store,
          builder: (context, _) => Column(
            children: [
              for (final station in store.custom)
                _StationTile(
                  station: station,
                  store: store,
                  onDelete: () => store.removeCustom(station),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

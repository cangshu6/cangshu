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
import 'radio_appearance_pages.dart';

/// 仓鼠电台子软件：大厅第六卡进入，底部页签 发现/搜索/收藏/最近/我的。
/// UI 照 WanderDial 世界之声截图风格（奶油底、深青、橙色点缀、顶部
/// 大播放卡），品牌为仓鼠电台；目录借鉴其在线目录（Radio Browser
/// 数据），存 radio/ 物理分开；播放 just_audio，与仓鼠音乐互斥。
/// 仓鼠图标只作标识不可点；发现页系统返回回大厅（设定可开回大厅
/// 停播），其他页签先回发现。我的页无关于，含外观与主题/设定/自建。
const _teal = Color(0xFF123B3A);
const _orange = Color(0xFFF26B3A);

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
    if (store.appearance.fontFile.isNotEmpty) {
      unawaited(
        registerRadioFont(
          store,
          store.appearance.fontName,
          store.appearance.fontFile,
        ),
      );
    }
    if (!mounted) return;
    setState(() => _store = store);
    if (await _catalog.openLocal()) {
      if (mounted) setState(() => _catalogReady = true);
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

  void _goTab(int tab) => setState(() {
    _tab = tab;
    _visited.add(tab);
  });

  Widget _page(int tab, RadioStore store) {
    return _pageCache.putIfAbsent(
      tab,
      () => switch (tab) {
        0 => _DiscoverPage(catalog: _catalog, store: store),
        1 => _SearchPage(catalog: _catalog, store: store),
        2 => _StationListPage(
          catalog: _catalog,
          store: store,
          title: '我的收藏',
          emptyText: '轻点电台旁的爱心，就能在这里找到它',
          stations: () => store.favorites,
        ),
        3 => _StationListPage(
          catalog: _catalog,
          store: store,
          title: '最近收听',
          emptyText: '还没有收听记录，去发现页挑个台听听',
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
    if (store == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return RadioAppearanceScope(
      store: store,
      child: PopScope(
        canPop: _tab == 0,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) {
            // 设定「返回大厅停止播放」开着时，回大厅先停播。
            if (_tab == 0 && store.stopOnBackToLobby) {
              unawaited(RadioPlayerController.instance.stop());
            }
          } else if (_tab != 0) {
            _goTab(0);
          }
        },
        child: Scaffold(
          body: SafeArea(
            bottom: false,
            child: !_catalogReady
                ? _CatalogGate(
                    stage: _catalogStage,
                    error: _catalogError,
                    onRetry: _downloadCatalog,
                  )
                : Column(
                    children: [
                      if (_tab != 1)
                        _RadioHeader(
                          catalog: _catalog,
                          store: store,
                          onSearch: () => _goTab(1),
                        ),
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
                    ],
                  ),
          ),
          bottomNavigationBar: _RadioBottomBar(tab: _tab, onSelect: _goTab),
        ),
      ),
    );
  }
}

/// 顶部：仓鼠图标 + 仓鼠电台 + 搜索/睡眠定时/电台管理。
class _RadioHeader extends StatelessWidget {
  const _RadioHeader({
    required this.catalog,
    required this.store,
    required this.onSearch,
  });

  final RadioCatalog catalog;
  final RadioStore store;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final player = RadioPlayerController.instance;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 8, 4),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: Image.asset(
              'assets/cangshu-icon-1024.png',
              width: 34,
              height: 34,
              cacheWidth: 102,
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.radio_rounded, size: 30, color: _teal),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            zh('仓鼠电台'),
            style: const TextStyle(
              fontSize: 23,
              fontWeight: FontWeight.w800,
              letterSpacing: 2,
            ),
          ),
          const Spacer(),
          IconButton(
            icon: const Icon(Icons.search_rounded, size: 27),
            onPressed: onSearch,
          ),
          ListenableBuilder(
            listenable: player,
            builder: (context, _) => IconButton(
              icon: Badge(
                isLabelVisible: player.sleepRemaining != null,
                label: Text('${(player.sleepRemaining?.inMinutes ?? 0) + 1}'),
                child: const Icon(Icons.bedtime_outlined, size: 26),
              ),
              onPressed: () => _showSleepSheet(context),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.add_rounded, size: 29),
            onPressed: () => _showManageSheet(context, catalog, store),
          ),
        ],
      ),
    );
  }
}

class _RadioBottomBar extends StatelessWidget {
  const _RadioBottomBar({required this.tab, required this.onSelect});

  final int tab;
  final void Function(int) onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = <(IconData, IconData, String)>[
      (Icons.public_outlined, Icons.public_rounded, '发现'),
      (Icons.search_rounded, Icons.search_rounded, '搜索'),
      (Icons.favorite_border_rounded, Icons.favorite_rounded, '收藏'),
      (Icons.history_rounded, Icons.history_rounded, '最近'),
      (Icons.person_outline_rounded, Icons.person_rounded, '我的'),
    ];
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.96),
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            for (var i = 0; i < items.length; i++)
              Expanded(
                child: InkWell(
                  onTap: () => onSelect(i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          tab == i ? items[i].$2 : items[i].$1,
                          size: 25,
                          color: tab == i
                              ? _orange
                              : scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          zh(items[i].$3),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: tab == i
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: tab == i
                                ? _orange
                                : scheme.onSurfaceVariant,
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
    );
  }
}

class _CatalogGate extends StatelessWidget {
  const _CatalogGate({
    required this.stage,
    required this.error,
    required this.onRetry,
  });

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
            const Icon(Icons.radio_rounded, size: 64, color: _teal),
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
              Text(
                zh('电台目录下载失败'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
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

// ------------------------------------------------------------ 播放大卡

/// 顶部大播放卡：仓鼠山景背景（可在我的>外观与主题>播放器背景替换）、
/// 状态·线路·格式·码率、台名、国家·类型、上一台/播放/下一台/收藏/
/// 换线路/更多。没在播时显示最近一个台「待播放」，都没有则随机听。
class _PlayerCard extends StatelessWidget {
  const _PlayerCard({required this.catalog, required this.store});

  final RadioCatalog catalog;
  final RadioStore store;

  Future<void> _random(BuildContext context) async {
    final station = await catalog.random();
    if (station != null) {
      await RadioPlayerController.instance.playStation(station);
    }
  }

  Future<void> _sibling(BuildContext context, int delta) async {
    final player = RadioPlayerController.instance;
    if (!await player.playSibling(delta)) await _random(context);
  }

  @override
  Widget build(BuildContext context) {
    final player = RadioPlayerController.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([player, store]),
      builder: (context, _) {
        final station =
            player.current ??
            (store.recent.isEmpty ? null : store.recent.first);
        final isCurrent = player.current != null;
        final source = station == null || station.sources.isEmpty
            ? null
            : station.sources[isCurrent
                  ? player.sourceIndex.clamp(0, station.sources.length - 1)
                  : (store.lastSourceIndex[station.key] ?? 0).clamp(
                      0,
                      station.sources.length - 1,
                    )];
        final status = player.error != null
            ? '连接失败'
            : player.loading
            ? '连接中'
            : player.playing
            ? '播放中'
            : '待播放';
        final meta = station == null
            ? ''
            : [
                status,
                '${(isCurrent ? player.sourceIndex : (store.lastSourceIndex[station.key] ?? 0)) + 1}/${station.sources.length}',
                if (source != null && source.format.isNotEmpty) source.format,
                if (source != null && source.bitrate > 0)
                  '${source.bitrate} kbps',
              ].join('  ·  ');
        final customBg = store.playerBgImage;
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 14),
          height: 208,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(26),
            color: _teal,
            boxShadow: [
              BoxShadow(
                color: _teal.withValues(alpha: 0.28),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (customBg != null)
                Image.file(
                  customBg,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Image.asset(
                    'assets/radio/player-bg.webp',
                    fit: BoxFit.cover,
                  ),
                )
              else
                Image.asset('assets/radio/player-bg.webp', fit: BoxFit.cover),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [Color(0xB3123B3A), Color(0x1A123B3A)],
                    stops: [0, 0.72],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: const BoxDecoration(
                            color: _orange,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            station == null ? zh('全球电台，随时开听') : meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.6,
                            ),
                          ),
                        ),
                        if (player.sleepRemaining != null)
                          Text(
                            '睡眠 ${player.sleepRemaining!.inMinutes + 1} 分钟',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      station?.name ?? zh('仓鼠电台'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 30,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      station == null
                          ? zh('点随机听，或在下面挑个台')
                          : [
                              if (station.custom)
                                '自建电台'
                              else
                                station.countryName,
                              if (station.area.isNotEmpty) station.area,
                              if (station.genre.isNotEmpty) station.genre,
                            ].join('  ·  '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 14.5,
                      ),
                    ),
                    const Spacer(),
                    Row(
                      children: [
                        _CardIcon(
                          icon: Icons.skip_previous_rounded,
                          onTap: () => _sibling(context, -1),
                        ),
                        const SizedBox(width: 8),
                        Material(
                          color: _orange,
                          shape: const CircleBorder(),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () {
                              if (station == null) {
                                unawaited(_random(context));
                              } else if (isCurrent) {
                                unawaited(player.toggle());
                              } else {
                                unawaited(
                                  player.playStation(
                                    station,
                                    queue: store.recent,
                                  ),
                                );
                              }
                            },
                            child: SizedBox(
                              width: 62,
                              height: 62,
                              child: player.loading
                                  ? const Padding(
                                      padding: EdgeInsets.all(18),
                                      child: CircularProgressIndicator(
                                        color: Colors.white,
                                        strokeWidth: 3,
                                      ),
                                    )
                                  : Icon(
                                      player.playing
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                      color: Colors.white,
                                      size: 38,
                                    ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _CardIcon(
                          icon: Icons.skip_next_rounded,
                          onTap: () => _sibling(context, 1),
                        ),
                        const Spacer(),
                        if (station != null) ...[
                          _CardIcon(
                            icon: store.isFavorite(station)
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            color: store.isFavorite(station)
                                ? _orange
                                : Colors.white,
                            onTap: () => store.toggleFavorite(station),
                          ),
                          _CardIcon(
                            icon: Icons.swap_horiz_rounded,
                            onTap: () =>
                                _showSourceSheet(context, store, station),
                          ),
                          _CardIcon(
                            icon: Icons.more_horiz_rounded,
                            onTap: () =>
                                _showStationSheet(context, store, station),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _CardIcon extends StatelessWidget {
  const _CardIcon({
    required this.icon,
    required this.onTap,
    this.color = Colors.white,
  });

  final IconData icon;
  final VoidCallback onTap;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon, color: color, size: 29),
      onPressed: onTap,
      visualDensity: VisualDensity.compact,
    );
  }
}

/// 搜索页迷你播放条（深青胶囊）。
class _MiniBar extends StatelessWidget {
  const _MiniBar({required this.catalog, required this.store});

  final RadioCatalog catalog;
  final RadioStore store;

  @override
  Widget build(BuildContext context) {
    final player = RadioPlayerController.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([player, store]),
      builder: (context, _) {
        final station =
            player.current ??
            (store.recent.isEmpty ? null : store.recent.first);
        if (station == null) return const SizedBox.shrink();
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          padding: const EdgeInsets.fromLTRB(20, 8, 10, 8),
          decoration: BoxDecoration(
            color: _teal,
            borderRadius: BorderRadius.circular(22),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  station.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.swap_horiz_rounded, color: Colors.white),
                onPressed: () => _showSourceSheet(context, store, station),
              ),
              IconButton(
                icon: player.loading
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          color: _orange,
                          strokeWidth: 2.5,
                        ),
                      )
                    : Icon(
                        player.playing
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        color: _orange,
                        size: 32,
                      ),
                onPressed: () {
                  if (player.current == null) {
                    unawaited(
                      player.playStation(station, queue: store.recent),
                    );
                  } else {
                    unawaited(player.toggle());
                  }
                },
              ),
              IconButton(
                icon: const Icon(Icons.skip_next_rounded, color: Colors.white),
                onPressed: () async {
                  if (!await player.playSibling(1)) {
                    final next = await catalog.random();
                    if (next != null) await player.playStation(next);
                  }
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

// ------------------------------------------------------------ 电台行

const _tilePalettes = <(Color, Color, IconData)>[
  (Color(0xFFF26B3A), Color(0xFF123B3A), Icons.album_rounded),
  (Color(0xFF7FB5B0), Color(0xFF123B3A), Icons.location_city_rounded),
  (Color(0xFF33566B), Color(0xFFF2A65A), Icons.graphic_eq_rounded),
  (Color(0xFFF2C14E), Color(0xFF8A4B1F), Icons.radio_rounded),
  (Color(0xFF5B7F5E), Color(0xFFF5E9D3), Icons.music_note_rounded),
  (Color(0xFF7A5C8E), Color(0xFFF2D8E8), Icons.podcasts_rounded),
  (Color(0xFF2E7D8C), Color(0xFFD8F0EE), Icons.cell_tower_rounded),
  (Color(0xFFB85450), Color(0xFFFBE3D3), Icons.waves_rounded),
];

class _StationTile extends StatelessWidget {
  const _StationTile({
    required this.station,
    required this.store,
    this.queue,
    this.onDelete,
  });

  final RadioStation station;
  final RadioStore store;
  final List<RadioStation>? queue;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final player = RadioPlayerController.instance;
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([player, store]),
      builder: (context, _) {
        final isCurrent = player.current?.key == station.key;
        final palette =
            _tilePalettes[station.key.hashCode.abs() % _tilePalettes.length];
        final subtitle = isCurrent && player.error != null
            ? player.error!
            : [
                if (station.custom)
                  '自建电台'
                else if (station.area.isNotEmpty)
                  station.area
                else
                  station.countryName,
                if (station.genre.isNotEmpty) station.genre,
                if (station.sources.length > 1)
                  '${station.sources.length} 条线路'
                else if (station.sources.isNotEmpty &&
                    station.sources.first.format.isNotEmpty)
                  station.sources.first.format,
              ].join('  ·  ');
        return InkWell(
          onTap: () {
            if (isCurrent) {
              unawaited(player.toggle());
            } else {
              unawaited(player.playStation(station, queue: queue));
            }
          },
          onLongPress: () => _showStationSheet(context, store, station),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 9, 8, 9),
            child: Row(
              children: [
                Container(
                  width: 58,
                  height: 58,
                  decoration: BoxDecoration(
                    color: palette.$1,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Icon(palette.$3, color: palette.$2, size: 30),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        station.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 17.5,
                          fontWeight: FontWeight.w700,
                          color: isCurrent ? _orange : scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (isCurrent && player.loading)
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else if (isCurrent && player.playing)
                  const Icon(Icons.graphic_eq_rounded, color: _orange),
                IconButton(
                  icon: Icon(
                    store.isFavorite(station)
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    color: store.isFavorite(station)
                        ? _orange
                        : scheme.onSurfaceVariant,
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
          ),
        );
      },
    );
  }
}

// ------------------------------------------------------------ 筛选行

/// 全球下拉 + 类型胶囊（全部深青选中）。
class _FilterRow extends StatelessWidget {
  const _FilterRow({
    required this.countryLabel,
    required this.genres,
    required this.genre,
    required this.onCountryTap,
    required this.onGenre,
  });

  final String countryLabel;
  final List<(String, int)> genres;
  final String genre;
  final VoidCallback onCountryTap;
  final void Function(String) onGenre;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget capsule(String label, bool selected, VoidCallback onTap) {
      return Padding(
        padding: const EdgeInsets.only(right: 9),
        child: Material(
          color: selected
              ? _teal
              : scheme.surfaceContainerHighest.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(999),
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 19, vertical: 11),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? Colors.white : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: 56,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 9),
            child: Material(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(999),
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: onCountryTap,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(19, 9, 13, 9),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        countryLabel,
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 3),
                      const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
                    ],
                  ),
                ),
              ),
            ),
          ),
          capsule(zh('全部'), genre.isEmpty, () => onGenre('')),
          for (final (name, _) in genres)
            capsule(name, genre == name, () => onGenre(name)),
        ],
      ),
    );
  }
}

String _formatCount(int n) {
  final s = '$n';
  final buffer = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buffer.write(',');
    buffer.write(s[i]);
  }
  return buffer.toString();
}

Widget _sectionHeader(
  BuildContext context, {
  required String title,
  required int count,
  Widget? trailing,
}) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(18, 10, 14, 4),
    child: Row(
      children: [
        Text(
          zh(title),
          style: const TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.5,
          ),
        ),
        const SizedBox(width: 10),
        Text(
          _formatCount(count),
          style: TextStyle(
            fontSize: 14,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const Spacer(),
        ?trailing,
      ],
    ),
  );
}

Widget _randomButton(VoidCallback onTap) {
  return TextButton.icon(
    onPressed: onTap,
    icon: const Icon(Icons.shuffle_rounded, size: 19, color: _orange),
    label: Text(
      zh('随机听'),
      style: const TextStyle(
        color: _orange,
        fontSize: 16,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

/// 国家和地区弹层：全球 / 中国（可展开省份）/ 港澳台 / 其余按台数。
Future<(String, String)?> _showCountrySheet(
  BuildContext context,
  RadioCatalog catalog,
  List<(String, int)> countries,
) {
  final total = countries.fold<int>(0, (sum, c) => sum + c.$2);
  final pinned = ['CN', 'HK', 'MO', 'TW'];
  final ordered = [
    for (final code in pinned) ...countries.where((c) => c.$1 == code),
    ...countries.where((c) => !pinned.contains(c.$1)),
  ];
  var cnExpanded = false;
  List<(String, int)>? cnAreas;
  return showModalBottomSheet<(String, String)>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => StatefulBuilder(
      builder: (context, setSheetState) {
        final scheme = Theme.of(context).colorScheme;
        Widget row(
          String label,
          String sub,
          int count, {
          VoidCallback? onTap,
          Widget? trailing,
          double indent = 22,
        }) {
          return InkWell(
            onTap: onTap,
            child: Padding(
              padding: EdgeInsets.fromLTRB(indent, 13, 20, 13),
              child: Row(
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 17.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (sub.isNotEmpty) ...[
                    const SizedBox(width: 14),
                    Text(
                      sub,
                      style: TextStyle(
                        fontSize: 14,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(width: 14),
                  Text(
                    _formatCount(count),
                    style: TextStyle(
                      fontSize: 14.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  ?trailing,
                ],
              ),
            ),
          );
        }

        return SafeArea(
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.78,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 2, 22, 8),
                  child: Text(
                    zh('国家和地区'),
                    style: const TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.5,
                    ),
                  ),
                ),
                Expanded(
                  child: ListView(
                    children: [
                      row(
                        zh('全球'),
                        '',
                        total,
                        onTap: () => Navigator.of(context).pop(('', '')),
                      ),
                      for (final (code, n) in ordered) ...[
                        row(
                          code == 'HK'
                              ? zh('中国香港')
                              : code == 'MO'
                              ? zh('中国澳门')
                              : code == 'TW'
                              ? zh('中国台湾')
                              : (countryNames[code] ?? code),
                          code,
                          n,
                          trailing: code == 'CN'
                              ? Icon(
                                  cnExpanded
                                      ? Icons.keyboard_arrow_down_rounded
                                      : Icons.chevron_right_rounded,
                                  color: scheme.onSurfaceVariant,
                                )
                              : null,
                          onTap: () async {
                            if (code == 'CN' && !cnExpanded) {
                              cnAreas ??= await catalog.areas('CN');
                              setSheetState(() => cnExpanded = true);
                            } else {
                              Navigator.of(context).pop((code, ''));
                            }
                          },
                        ),
                        if (code == 'CN' && cnExpanded) ...[
                          row(
                            zh('全国'),
                            '',
                            n,
                            indent: 44,
                            onTap: () =>
                                Navigator.of(context).pop(('CN', '')),
                          ),
                          for (final (area, an)
                               in cnAreas ?? const <(String, int)>[])
                            row(
                              area,
                              '',
                              an,
                              indent: 44,
                              onTap: () =>
                                  Navigator.of(context).pop(('CN', area)),
                            ),
                        ],
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

// ------------------------------------------------------------ 弹层

String _sourceLabel(RadioStation station, int index) {
  final source = station.sources[index];
  return [
    index == 0 ? '主线路' : '备用线路 $index',
    if (source.format.isNotEmpty) source.format,
    if (source.bitrate > 0) '${source.bitrate} kbps',
  ].join('  ·  ');
}

String _hostOf(String url) => Uri.tryParse(url)?.host ?? url;

/// 选择播放源（单选，照截图文案）。
void _showSourceSheet(
  BuildContext context,
  RadioStore store,
  RadioStation station,
) {
  final player = RadioPlayerController.instance;
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (context) => ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final isCurrent = player.current?.key == station.key;
        final selected = isCurrent
            ? player.sourceIndex
            : (store.lastSourceIndex[station.key] ?? 0).clamp(
                0,
                station.sources.length - 1,
              );
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 2, 22, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  zh('选择播放源'),
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.5,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  zh('连续 5 秒没有播放进度时，自动切换到下一条线路。'),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (var i = 0; i < station.sources.length; i++)
                        RadioListTile<int>(
                          value: i,
                          // ignore: deprecated_member_use
                          groupValue: selected,
                          activeColor: _orange,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '${i + 1}  ·  ${_sourceLabel(station, i)}',
                            style: const TextStyle(fontSize: 16.5),
                          ),
                          subtitle: Text(_hostOf(station.sources[i].url)),
                          // ignore: deprecated_member_use
                          onChanged: (_) {
                            Navigator.of(context).pop();
                            if (isCurrent) {
                              unawaited(player.switchSource(i));
                            } else {
                              unawaited(
                                player.playStation(station, source: i),
                              );
                            }
                          },
                        ),
                    ],
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(
                      zh('取消'),
                      style: const TextStyle(color: _orange, fontSize: 16),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// 电台详情弹层：线路一览 + 加入收藏 + 睡眠定时 + 停止。
void _showStationSheet(
  BuildContext context,
  RadioStore store,
  RadioStation station,
) {
  final player = RadioPlayerController.instance;
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (context) => ListenableBuilder(
      listenable: Listenable.merge([player, store]),
      builder: (context, _) {
        final isCurrent = player.current?.key == station.key;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 2, 22, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  station.name,
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (var i = 0; i < station.sources.length; i++)
                        InkWell(
                          onTap: () {
                            Navigator.of(context).pop();
                            if (isCurrent) {
                              unawaited(player.switchSource(i));
                            } else {
                              unawaited(
                                player.playStation(station, source: i),
                              );
                            }
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 9),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _sourceLabel(station, i),
                                  style: TextStyle(
                                    fontSize: 16.5,
                                    fontWeight: FontWeight.w600,
                                    color:
                                        isCurrent && player.sourceIndex == i
                                        ? _orange
                                        : null,
                                  ),
                                ),
                                Text(
                                  _hostOf(station.sources[i].url),
                                  style: TextStyle(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const Divider(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    store.isFavorite(station)
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    color: store.isFavorite(station) ? _orange : null,
                  ),
                  title: Text(
                    zh(store.isFavorite(station) ? '取消收藏' : '加入收藏'),
                    style: const TextStyle(fontSize: 16.5),
                  ),
                  onTap: () => store.toggleFavorite(station),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.bedtime_outlined),
                  title: Text(
                    player.sleepRemaining == null
                        ? zh('睡眠定时')
                        : '睡眠定时 · 剩余 ${player.sleepRemaining!.inMinutes + 1} 分钟',
                    style: const TextStyle(fontSize: 16.5),
                  ),
                  onTap: () {
                    Navigator.of(context).pop();
                    _showSleepSheet(context);
                  },
                ),
                if (isCurrent)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.stop_circle_outlined),
                    title: Text(
                      zh('停止播放'),
                      style: const TextStyle(fontSize: 16.5),
                    ),
                    onTap: () {
                      Navigator.of(context).pop();
                      unawaited(player.stop());
                    },
                  ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(
                      zh('返回'),
                      style: const TextStyle(color: _orange, fontSize: 16),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

void _showSleepSheet(BuildContext context) {
  final player = RadioPlayerController.instance;
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (context) => ListenableBuilder(
      listenable: player,
      builder: (context, _) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 2, 22, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                zh('睡眠定时'),
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.5,
                ),
              ),
              if (player.sleepRemaining != null) ...[
                const SizedBox(height: 6),
                Text('剩余 ${player.sleepRemaining!.inMinutes + 1} 分钟后暂停'),
              ],
              const SizedBox(height: 14),
              Wrap(
                spacing: 9,
                runSpacing: 9,
                children: [
                  for (final minutes in [15, 30, 45, 60, 90, 120])
                    ChoiceChip(
                      label: Text('$minutes 分钟'),
                      selected:
                          player.sleepRemaining != null &&
                          player.sleepRemaining!.inMinutes + 1 == minutes,
                      onSelected: (_) {
                        player.setSleepTimer(Duration(minutes: minutes));
                        Navigator.of(context).pop();
                      },
                    ),
                  if (player.sleepRemaining != null)
                    ActionChip(
                      label: Text(zh('关闭定时')),
                      onPressed: () {
                        player.setSleepTimer(null);
                        Navigator.of(context).pop();
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// 电台管理弹层（顶部 +）：输入直播地址 / 导入 M3U / 播放源更新。
/// 无关于、无语言（仓鼠规矩）。
void _showManageSheet(
  BuildContext context,
  RadioCatalog catalog,
  RadioStore store,
) {
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 2, 22, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              zh('电台管理'),
              style: const TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.5,
              ),
            ),
            const SizedBox(height: 8),
            for (final (label, action) in <(String, void Function())>[
              (
                '输入直播地址',
                () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_addCustomDialog(context, store));
                },
              ),
              (
                '从文件导入 M3U / M3U8 列表',
                () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_importM3uFile(context, store));
                },
              ),
              (
                '粘贴 M3U 导入',
                () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_importM3uPaste(context, store));
                },
              ),
              (
                '播放源更新',
                () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_updateCatalog(context, catalog));
                },
              ),
            ])
              InkWell(
                onTap: action,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Text(
                    zh(label),
                    style: const TextStyle(fontSize: 17),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

void _toast(BuildContext context, String text) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}

Future<void> _addCustomDialog(BuildContext context, RadioStore store) async {
  final nameController = TextEditingController();
  final urlController = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(zh('输入直播地址')),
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
  if (ok == true && context.mounted) {
    final added = store.addCustom(nameController.text, urlController.text);
    _toast(context, added ? '已添加自建电台' : '台名不能为空，地址需以 http/https 开头');
  }
}

Future<void> _importM3uFile(BuildContext context, RadioStore store) async {
  try {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['m3u', 'm3u8', 'txt'],
    );
    if (files.isEmpty || !context.mounted) return;
    final file = files.first;
    if (((await file.length()) ?? 0) > 1024 * 1024) {
      if (context.mounted) _toast(context, '文件太大（上限 1 MB）');
      return;
    }
    final bytes = file.path != null
        ? await File(file.path!).readAsBytes()
        : await file.readAsBytes();
    final count = store.importM3u(utf8.decode(bytes, allowMalformed: true));
    if (context.mounted) _toast(context, '已导入 $count 个自建电台');
  } catch (e) {
    if (context.mounted) _toast(context, '导入失败：$e');
  }
}

Future<void> _importM3uPaste(BuildContext context, RadioStore store) async {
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
  if (ok == true && context.mounted) {
    final count = store.importM3u(controller.text);
    _toast(context, '已导入 $count 个自建电台');
  }
}

Future<void> _updateCatalog(BuildContext context, RadioCatalog catalog) async {
  _toast(context, '正在检查播放源…');
  try {
    await catalog.downloadOrUpdate(force: true);
    if (context.mounted) {
      _toast(context, '播放源已更新：${_formatCount(catalog.stationCount)} 个电台');
    }
  } catch (_) {
    if (context.mounted) _toast(context, '更新失败，继续用本机目录');
  }
}

// ------------------------------------------------------------ 发现

class _DiscoverPage extends StatefulWidget {
  const _DiscoverPage({required this.catalog, required this.store});

  final RadioCatalog catalog;
  final RadioStore store;

  @override
  State<_DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<_DiscoverPage> {
  List<(String, int)> _countries = const [];
  List<(String, int)> _genres = const [];
  String _code = '';
  String _area = '';
  String _genre = '';
  List<RadioStation> _stations = const [];
  var _total = 0;
  var _loading = true;
  var _loadingMore = false;
  var _hasMore = true;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 500) {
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
      _countries = countries;
      _genres = genres;
    });
    await _reload();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final total = await widget.catalog.count(
      code: _code,
      area: _area,
      genre: _genre,
    );
    final stations = await widget.catalog.browse(
      code: _code,
      area: _area,
      genre: _genre,
    );
    if (!mounted) return;
    setState(() {
      _total = total;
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

  String get _countryLabel {
    if (_code.isEmpty) return zh('全球');
    if (_area.isNotEmpty) return _area;
    return switch (_code) {
      'HK' => zh('中国香港'),
      'MO' => zh('中国澳门'),
      'TW' => zh('中国台湾'),
      _ => countryNames[_code] ?? _code,
    };
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _PlayerCard(catalog: widget.catalog, store: widget.store),
        _FilterRow(
          countryLabel: _countryLabel,
          genres: _genres,
          genre: _genre,
          onCountryTap: () async {
            final picked = await _showCountrySheet(
              context,
              widget.catalog,
              _countries,
            );
            if (picked != null && mounted) {
              setState(() {
                _code = picked.$1;
                _area = picked.$2;
              });
              await _reload();
            }
          },
          onGenre: (genre) {
            setState(() => _genre = genre);
            _reload();
          },
        ),
        _sectionHeader(
          context,
          title: '发现电台',
          count: _total,
          trailing: _randomButton(() async {
            final station = await widget.catalog.random(
              code: _code,
              genre: _genre,
            );
            if (station != null) {
              await RadioPlayerController.instance.playStation(station);
            }
          }),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _stations.isEmpty
                    ? Center(child: Text(zh('这个分类下没有电台')))
                    : ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.only(bottom: 18),
                        itemCount: _stations.length + (_hasMore ? 1 : 0),
                        itemBuilder: (context, i) {
                          if (i >= _stations.length) {
                            return const Padding(
                              padding: EdgeInsets.all(16),
                              child: Center(
                                child: CircularProgressIndicator(),
                              ),
                            );
                          }
                          return _StationTile(
                            station: _stations[i],
                            store: widget.store,
                            queue: _stations,
                          );
                        },
                      ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------ 搜索

class _SearchPage extends StatefulWidget {
  const _SearchPage({required this.catalog, required this.store});

  final RadioCatalog catalog;
  final RadioStore store;

  @override
  State<_SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<_SearchPage> {
  final _controller = TextEditingController();
  List<(String, int)> _countries = const [];
  List<(String, int)> _genres = const [];
  String _code = '';
  String _area = '';
  String _genre = '';
  List<RadioStation> _results = const [];
  var _total = 0;
  var _searching = true;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final countries = await widget.catalog.countries();
    final genres = await widget.catalog.genres();
    if (!mounted) return;
    setState(() {
      _countries = countries;
      _genres = genres;
    });
    await _run();
  }

  Future<void> _run() async {
    final query = _controller.text.trim();
    setState(() => _searching = true);
    if (query.isEmpty) {
      // 没输入时照截图：筛选下的全部电台就是搜索结果。
      final total = await widget.catalog.count(
        code: _code,
        area: _area,
        genre: _genre,
      );
      final stations = await widget.catalog.browse(
        code: _code,
        area: _area,
        genre: _genre,
      );
      if (!mounted || _controller.text.trim().isNotEmpty) return;
      setState(() {
        _total = total;
        _results = stations;
        _searching = false;
      });
      return;
    }
    var results = await widget.catalog.search(query);
    if (_code.isNotEmpty) {
      results = results.where((s) => s.code == _code).toList();
    }
    if (_area.isNotEmpty) {
      results = results.where((s) => s.area == _area).toList();
    }
    if (_genre.isNotEmpty) {
      results = results.where((s) => s.genre == _genre).toList();
    }
    if (!mounted || _controller.text.trim() != query) return;
    setState(() {
      _total = results.length;
      _results = results;
      _searching = false;
    });
  }

  void _onChanged(String value) {
    setState(() {}); // 刷新清除按钮显隐
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _run);
  }

  String get _countryLabel {
    if (_code.isEmpty) return zh('全球');
    if (_area.isNotEmpty) return _area;
    return switch (_code) {
      'HK' => zh('中国香港'),
      'MO' => zh('中国澳门'),
      'TW' => zh('中国台湾'),
      _ => countryNames[_code] ?? _code,
    };
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 16, 6),
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 21),
                onPressed: () {
                  _controller.clear();
                  _run();
                  FocusScope.of(context).unfocus();
                },
              ),
              Expanded(
                child: TextField(
                  controller: _controller,
                  autofocus: false,
                  onChanged: _onChanged,
                  decoration: InputDecoration(
                    hintText: zh('搜索台名、地区、类型'),
                    filled: true,
                    fillColor: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.65,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(999),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 13,
                    ),
                    suffixIcon: _controller.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () {
                              _controller.clear();
                              setState(() {});
                              _run();
                            },
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
        _MiniBar(catalog: widget.catalog, store: widget.store),
        _FilterRow(
          countryLabel: _countryLabel,
          genres: _genres,
          genre: _genre,
          onCountryTap: () async {
            final picked = await _showCountrySheet(
              context,
              widget.catalog,
              _countries,
            );
            if (picked != null && mounted) {
              setState(() {
                _code = picked.$1;
                _area = picked.$2;
              });
              await _run();
            }
          },
          onGenre: (genre) {
            setState(() => _genre = genre);
            _run();
          },
        ),
        _sectionHeader(
          context,
          title: '搜索结果',
          count: _total,
          trailing: _randomButton(() async {
            final station = await widget.catalog.random(
              code: _code,
              genre: _genre,
            );
            if (station != null) {
              await RadioPlayerController.instance.playStation(station);
            }
          }),
        ),
        Expanded(
          child: _searching
              ? const Center(child: CircularProgressIndicator())
              : _results.isEmpty
                    ? Center(child: Text(zh('没找到这个台')))
                    : ListView.builder(
                        padding: const EdgeInsets.only(bottom: 18),
                        itemCount: _results.length,
                        itemBuilder: (context, i) => _StationTile(
                          station: _results[i],
                          store: widget.store,
                          queue: _results,
                        ),
                      ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------ 收藏/最近

class _StationListPage extends StatelessWidget {
  const _StationListPage({
    required this.catalog,
    required this.store,
    required this.title,
    required this.emptyText,
    required this.stations,
    this.onClear,
  });

  final RadioCatalog catalog;
  final RadioStore store;
  final String title;
  final String emptyText;
  final List<RadioStation> Function() stations;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _PlayerCard(catalog: catalog, store: store),
        Expanded(
          child: ListenableBuilder(
            listenable: store,
            builder: (context, _) {
              final list = stations();
              return Column(
                children: [
                  _sectionHeader(
                    context,
                    title: title,
                    count: list.length,
                    trailing: onClear != null && list.isNotEmpty
                        ? TextButton.icon(
                            onPressed: onClear,
                            icon: const Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: _orange,
                            ),
                            label: Text(
                              zh('清空'),
                              style: const TextStyle(
                                color: _orange,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          )
                        : _randomButton(() async {
                            final station = await catalog.random();
                            if (station != null) {
                              await RadioPlayerController.instance.playStation(
                                station,
                              );
                            }
                          }),
                  ),
                  Expanded(
                    child: list.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(32),
                              child: Text(
                                zh(emptyText),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 16,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.only(bottom: 18),
                            itemCount: list.length,
                            itemBuilder: (context, i) => _StationTile(
                              station: list[i],
                              store: store,
                              queue: list,
                            ),
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------ 我的

/// 我的：外观与主题（含播放器背景）、设定（返回大厅停止播放）、
/// 睡眠定时、播放源更新、自建电台。无关于页；来源致谢一行小字。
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

  Future<void> _updateCatalog() async {
    setState(() {
      _updating = true;
      _updateStage = '正在检查播放源…';
    });
    try {
      await widget.catalog.downloadOrUpdate(
        force: true,
        onProgress: (stage) {
          if (mounted) setState(() => _updateStage = stage);
        },
      );
      if (mounted) {
        _toast(
          context,
          '播放源已更新：${_formatCount(widget.catalog.stationCount)} 个电台',
        );
        widget.onCatalogUpdated();
      }
    } catch (_) {
      if (mounted) _toast(context, '更新失败，继续用本机目录');
    } finally {
      if (mounted) {
        setState(() {
          _updating = false;
          _updateStage = null;
        });
      }
    }
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 18, 18, 6),
    child: Text(
      zh(text),
      style: const TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w800,
        letterSpacing: 1.2,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final player = RadioPlayerController.instance;
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([store, player]),
      builder: (context, _) => ListView(
        padding: const EdgeInsets.only(bottom: 28),
        children: [
          _PlayerCard(catalog: widget.catalog, store: store),
          _label('外观与主题'),
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.palette_outlined),
                  title: Text(zh('外观与主题')),
                  subtitle: Text(zh('主题定制、背景设置、播放器背景、字体与字号')),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => RadioAppearancePage(store: store),
                    ),
                  ),
                ),
              ],
            ),
          ),
          _label('设定'),
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.stop_circle_outlined),
                  title: Text(zh('返回大厅停止播放')),
                  subtitle: Text(
                    zh(
                      store.stopOnBackToLobby
                          ? '发现页返回大厅时自动停播'
                          : '返回大厅后电台继续后台播放',
                    ),
                  ),
                  value: store.stopOnBackToLobby,
                  activeThumbColor: _orange,
                  onChanged: store.setStopOnBackToLobby,
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  leading: const Icon(Icons.bedtime_outlined),
                  title: Text(zh('睡眠定时')),
                  subtitle: Text(
                    player.sleepRemaining == null
                        ? zh('未开启')
                        : '剩余 ${player.sleepRemaining!.inMinutes + 1} 分钟',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _showSleepSheet(context),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  leading: const Icon(Icons.library_music_outlined),
                  title: Text(zh('播放源更新')),
                  subtitle: Text(
                    _updateStage ??
                        '共 ${_formatCount(widget.catalog.stationCount)} 个电台 · 数据来自 Radio Browser，经 WanderDial 整理',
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
              ],
            ),
          ),
          _label('自建电台'),
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.add_link_rounded),
                  title: Text(zh('输入直播地址')),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _addCustomDialog(context, store),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  leading: const Icon(Icons.upload_file_outlined),
                  title: Text(zh('从文件导入 M3U / M3U8 列表')),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _importM3uFile(context, store),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  leading: const Icon(Icons.content_paste_rounded),
                  title: Text(zh('粘贴 M3U 导入')),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _importM3uPaste(context, store),
                ),
              ],
            ),
          ),
          if (store.custom.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final station in store.custom)
              _StationTile(
                station: station,
                store: store,
                queue: store.custom,
                onDelete: () => store.removeCustom(station),
              ),
          ],
        ],
      ),
    );
  }
}

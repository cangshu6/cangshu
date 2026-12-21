import 'dart:async';

import 'package:flutter/material.dart';

import '../../live_stream/live_http.dart';
import '../../live_stream/live_models.dart';
import '../../live_stream/live_store.dart';
import '../../live_stream/sites/bilibili_site.dart';
import '../../live_stream/sites/douyin_site.dart';
import '../../live_stream/sites/douyu_site.dart';
import '../../live_stream/sites/huya_site.dart';
import '../../live_stream/sites/kuaishou_site.dart';
import '../../zh_script.dart';
import '../widgets/glass.dart';
import 'live_appearance_pages.dart';
import 'live_pages.dart';

/// 仓鼠直播子软件：大厅点「仓鼠直播」进入，底部悬浮胶囊页签
/// 推荐 / 分类 / 搜索 / 关注 / 我的，五平台（B站/斗鱼/虎牙/抖音/快手）
/// 页签切换站点；关注/历史/cookie 存 live/ 目录，与其他子软件分开。
/// 仓鼠图标只作标识不可点；推荐页系统返回回大厅，其他页先回推荐。
class LiveAppPage extends StatefulWidget {
  const LiveAppPage({super.key});

  @override
  State<LiveAppPage> createState() => _LiveAppPageState();
}

class _LiveAppPageState extends State<LiveAppPage> {
  LiveStore? _store;
  Map<LivePlatform, LiveSite> _sites = const {};
  var _tab = 0;
  var _loadFailed = false;
  var _loading = false;
  final _platformNotifier = ValueNotifier<LivePlatform>(
    LivePlatform.bilibili,
  );

  /// 懒建保活（照小说）：未访问的页不建；建过的缓存 widget 实例并
  /// 用 Offstage+TickerMode 保活，切页/切平台不丢滚动与已加载列表。
  /// 推荐/分类按平台各一份，搜索/关注/我的跨平台一份。
  final _visited = <String>{'0:bilibili'};
  final _pageCache = <String, Widget>{};

  LivePlatform get _platform => _platformNotifier.value;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    // 站点请求中吸收的 cookie 落盘。
    final store = _store;
    if (store != null) unawaited(store.persistCookies());
    _platformNotifier.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final store = await LiveStore.load();
      // 进入直播先注册已选字体；文件丢失/损坏降级默认字体并清掉设置。
      final appearance = store.appearance;
      if (appearance.fontName.isNotEmpty &&
          !await registerLiveFont(
            store,
            appearance.fontName,
            appearance.fontFile,
          )) {
        await store.updateAppearance((a) {
          a.fontName = '';
          a.fontFile = '';
        });
      }
      if (!mounted) return;
      // 每平台一份 LiveHttp，cookie map 与 store 共享引用：
      // 手动填入立即生效，请求吸收的 Set-Cookie 也能落盘。
      final sites = <LivePlatform, LiveSite>{
        LivePlatform.bilibili: BilibiliSite(
          LiveHttp(cookies: store.cookiesFor(LivePlatform.bilibili)),
        ),
        LivePlatform.douyu: DouyuSite(
          LiveHttp(cookies: store.cookiesFor(LivePlatform.douyu)),
        ),
        LivePlatform.huya: HuyaSite(
          LiveHttp(cookies: store.cookiesFor(LivePlatform.huya)),
        ),
        LivePlatform.douyin: DouyinSite(
          LiveHttp(cookies: store.cookiesFor(LivePlatform.douyin)),
        ),
        LivePlatform.kuaishou: KuaishouSite(
          LiveHttp(cookies: store.cookiesFor(LivePlatform.kuaishou)),
        ),
      };
      setState(() {
        _store = store;
        _sites = sites;
        _loadFailed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    } finally {
      _loading = false;
    }
  }

  String get _currentKey => switch (_tab) {
    0 => '0:${_platform.id}',
    1 => '1:${_platform.id}',
    _ => '$_tab',
  };

  void _selectTab(int index) {
    if (!mounted || index < 0 || index > 4 || index == _tab) return;
    setState(() {
      _tab = index;
      _visited.add(_currentKey);
    });
  }

  void _selectPlatform(LivePlatform platform) {
    if (platform == _platform) return;
    _platformNotifier.value = platform;
    setState(() => _visited.add(_currentKey));
  }

  Widget _pageFor(String key) {
    final store = _store!;
    return _pageCache.putIfAbsent(key, () {
      final parts = key.split(':');
      final tab = int.parse(parts[0]);
      final platform = parts.length > 1
          ? LivePlatformX.fromId(parts[1])!
          : _platform;
      return switch (tab) {
        0 => LiveRecommendPage(store: store, site: _sites[platform]!),
        1 => LiveCategoryPage(store: store, site: _sites[platform]!),
        2 => LiveSearchPage(
          store: store,
          sites: _sites,
          platformNotifier: _platformNotifier,
        ),
        3 => LiveFollowPage(store: store, sites: _sites),
        _ => LiveMinePage(store: store, sites: _sites),
      };
    });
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
                    Text(zh('直播打开失败')),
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
    final currentKey = _currentKey;
    return PopScope(
      // 不在推荐页时系统返回先回推荐，在推荐才返回大厅。
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _selectTab(0);
      },
      // 外观作用域（主题/主色/背景/字体/字号，只作用直播）；
      // Builder 取作用域内 context，页头与底栏才跟随主题。
      child: LiveAppearanceScope(
        store: store,
        child: Builder(
          builder: (context) => Scaffold(
            extendBody: true,
            body: SafeArea(
              bottom: false,
              child: Column(
                children: [
                  _header(context),
                  // 关注/我的跨平台，不显示平台页签。
                  AnimatedSize(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    alignment: Alignment.topCenter,
                    child: _tab <= 2
                        ? Padding(
                            padding: const EdgeInsets.only(top: 6, bottom: 4),
                            child: LivePlatformTabs(
                              platform: _platform,
                              onChanged: _selectPlatform,
                            ),
                          )
                        : const SizedBox(width: double.infinity),
                  ),
                  Expanded(
                    child: Stack(
                      children: [
                        for (final key in _visited)
                          Offstage(
                            offstage: key != currentKey,
                            child: TickerMode(
                              enabled: key == currentKey,
                              child: _pageFor(key),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            bottomNavigationBar: _bottomBar(context, store),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
      child: Row(
        children: [
          // 左上小仓鼠：只作标识，不可点（推荐页系统返回键回大厅）。
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.asset(
              'assets/cangshu-icon-1024.png',
              width: 36,
              height: 36,
              fit: BoxFit.cover,
              cacheWidth: 108,
              cacheHeight: 108,
              errorBuilder: (_, _, _) => const SizedBox(
                width: 36,
                height: 36,
                child: Icon(Icons.live_tv_rounded, size: 22),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              zh('仓鼠直播'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
              ),
            ),
          ),
          Text(
            zh(switch (_tab) {
              0 => '推荐',
              1 => '分类',
              2 => '搜索',
              3 => '关注',
              _ => '我的',
            }),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomBar(BuildContext context, LiveStore store) {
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
                blurSigma: 14,
                child: Material(
                  type: MaterialType.transparency,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 5,
                    ),
                    child: ListenableBuilder(
                      listenable: store,
                      builder: (context, _) {
                        final liveCount = store.favorites
                            .where((room) => room.isLive)
                            .length;
                        return Row(
                          children: [
                            _tabItem(
                              context,
                              0,
                              Icons.live_tv_outlined,
                              Icons.live_tv_rounded,
                              '推荐',
                            ),
                            _tabItem(
                              context,
                              1,
                              Icons.grid_view_outlined,
                              Icons.grid_view_rounded,
                              '分类',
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
                              Icons.favorite_border_rounded,
                              Icons.favorite_rounded,
                              '关注',
                              badge: liveCount,
                            ),
                            _tabItem(
                              context,
                              4,
                              Icons.person_outline_rounded,
                              Icons.person_rounded,
                              '我的',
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

  /// 底部页签单项（照小说）：选中白胶囊图标+文字，未选只图标。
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
          onTap: () => _selectTab(index),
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

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_build.dart';
import '../../zh_script.dart';

/// 仓鼠大厅：打开软件先到这里，双列封面卡片网格，每张卡上半封面、下半标题栏，
/// 点开各自进入独立子软件。五大类：仓鼠影视 / 仓鼠漫画 / 仓鼠音乐 /
/// 仓鼠小说 / 仓鼠直播 / 仓鼠电台。
///
/// 仓鼠影视由调用方经 [onOpenVideo] 推入现有影视子软件（自带底部页签与
/// 独立导航栈）；漫画 / 音乐 / 小说 / 直播第一期先进入各自的占位页。
/// 后续加新功能只往 [_entries] 列表里加一条数据，
/// 网格自动多一张卡，UI 不用改。
class LobbyPage extends StatelessWidget {
  const LobbyPage({
    super.key,
    required this.onOpenVideo,
    required this.onOpenComic,
    required this.onOpenMusic,
    required this.onOpenNovel,
    required this.onOpenLive,
    required this.onOpenRadio,
    required this.onOpenTv,
    required this.onOpenAnime,
    required this.onOpenShortDrama,
  });

  /// 进入影视子软件。
  final VoidCallback onOpenVideo;

  /// 进入漫画子软件。
  final VoidCallback onOpenComic;

  /// 进入音乐子软件。
  final VoidCallback onOpenMusic;

  /// 进入小说子软件。
  final VoidCallback onOpenNovel;

  /// 进入直播子软件。
  final VoidCallback onOpenLive;

  /// 进入电台子软件。
  final VoidCallback onOpenRadio;
  final VoidCallback onOpenTv;
  final VoidCallback onOpenAnime;
  final VoidCallback onOpenShortDrama;

  /// 大厅入口定义（集中一处）：新增功能卡只加一条。
  List<_LobbyEntry> _entries(BuildContext context) => <_LobbyEntry>[
        _LobbyEntry(
          key: const ValueKey('lobby-video'),
          title: '仓鼠影视',
          subtitle: '站源模块 · 发现与播放',
          coverAsset: 'assets/lobby/cover-video.webp',
          icon: Icons.movie_rounded,
          colors: const [Color(0xFF3B82F6), Color(0xFF1D4ED8)],
          autofocus: true,
          onTap: onOpenVideo,
        ),
        _LobbyEntry(
          key: const ValueKey('lobby-comic'),
          title: '仓鼠漫画',
          subtitle: '漫画阅读',
          coverAsset: 'assets/lobby/cover-comic.webp',
          icon: Icons.auto_stories_rounded,
          colors: const [Color(0xFFF59E0B), Color(0xFFD97706)],
          onTap: onOpenComic,
        ),
        _LobbyEntry(
          key: const ValueKey('lobby-music'),
          title: '仓鼠音乐',
          subtitle: '音乐播放',
          coverAsset: 'assets/lobby/cover-music.webp',
          icon: Icons.music_note_rounded,
          colors: const [Color(0xFFEC4899), Color(0xFFBE185D)],
          onTap: onOpenMusic,
        ),
        _LobbyEntry(
          key: const ValueKey('lobby-novel'),
          title: '仓鼠小说',
          subtitle: '小说阅读',
          coverAsset: 'assets/lobby/cover-novel.webp',
          icon: Icons.menu_book_rounded,
          colors: const [Color(0xFF10B981), Color(0xFF047857)],
          onTap: onOpenNovel,
        ),
        _LobbyEntry(
          key: const ValueKey('lobby-live'),
          title: '仓鼠直播',
          subtitle: '直播观看',
          coverAsset: 'assets/lobby/cover-live.webp',
          icon: Icons.live_tv_rounded,
          colors: const [Color(0xFFEF4444), Color(0xFFB91C1C)],
          onTap: onOpenLive,
        ),
        _LobbyEntry(
          key: const ValueKey('lobby-radio'),
          title: '仓鼠电台',
          subtitle: '全球电台收听',
          coverAsset: 'assets/lobby/cover-radio.webp',
          icon: Icons.radio_rounded,
          colors: const [Color(0xFF0EA5E9), Color(0xFF0369A1)],
          onTap: onOpenRadio,
        ),
        _LobbyEntry(
          key: const ValueKey('lobby-tv'),
          title: '仓鼠电视',
          subtitle: '电视频道直播',
          coverAsset: 'assets/lobby/cover-tv.webp',
          icon: Icons.tv_rounded,
          colors: const [Color(0xFF0D9488), Color(0xFF115E59)],
          onTap: onOpenTv,
        ),
        _LobbyEntry(
          key: const ValueKey('lobby-anime'),
          title: '仓鼠动漫',
          subtitle: '动漫站源',
          coverAsset: 'assets/lobby/cover-anime.webp',
          icon: Icons.animation_rounded,
          colors: const [Color(0xFF8B5CF6), Color(0xFF6D28D9)],
          onTap: onOpenAnime,
        ),
        _LobbyEntry(
          key: const ValueKey('lobby-shortdrama'),
          title: '仓鼠短剧',
          subtitle: '短剧站源',
          coverAsset: 'assets/lobby/cover-shortdrama.webp',
          icon: Icons.smartphone_rounded,
          colors: const [Color(0xFFF97316), Color(0xFFC2410C)],
          onTap: onOpenShortDrama,
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final entries = _entries(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF070B14),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF111A2E), Color(0xFF070B14)],
            ),
          ),
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                // 手机 2 列，大屏 3-4 列。
                final columns = width >= 1080 ? 4 : (width >= 720 ? 3 : 2);
                const spacing = 14.0;
                const horizontalPadding = 16.0;
                final contentWidth = math.min(width, 1200.0);
                final cardWidth =
                    (contentWidth - horizontalPadding * 2 -
                            spacing * (columns - 1)) /
                        columns;
                // 封面 16:9 + 下方标题栏。
                final cardHeight = cardWidth * 9 / 16 + 66;
                return SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 36, 16, 28),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1200),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            zh(appName),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 34,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 2,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            zh('选择要进入的应用'),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.62),
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 28),
                          GridView.builder(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            itemCount: entries.length,
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: columns,
                              crossAxisSpacing: spacing,
                              mainAxisSpacing: spacing,
                              mainAxisExtent: cardHeight,
                            ),
                            itemBuilder: (context, index) =>
                                _LobbyCard(entry: entries[index]),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _LobbyEntry {
  const _LobbyEntry({
    required this.key,
    required this.title,
    required this.subtitle,
    required this.coverAsset,
    required this.icon,
    required this.colors,
    required this.onTap,
    this.autofocus = false,
  });

  final Key key;
  final String title;
  final String subtitle;

  /// 封面图 asset 路径（16:9）。
  final String coverAsset;
  final IconData icon;
  final List<Color> colors;
  final VoidCallback onTap;
  final bool autofocus;
}

/// 大厅封面卡片：上半 16:9 仓鼠封面图，下半深色标题栏。
/// 封面加载失败时回退渐变底 + 大图标。
class _LobbyCard extends StatelessWidget {
  const _LobbyCard({required this.entry});

  final _LobbyEntry entry;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: zh(entry.title),
      child: Material(
        key: entry.key,
        color: const Color(0xFF151B2A),
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: entry.autofocus,
          onTap: entry.onTap,
          focusColor: Colors.white.withValues(alpha: 0.14),
          hoverColor: Colors.white.withValues(alpha: 0.08),
          splashColor: entry.colors.first.withValues(alpha: 0.28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: Image.asset(
                  entry.coverAsset,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) =>
                      _fallbackCover(),
                ),
              ),
              Expanded(
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        zh(entry.title),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 2,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        zh(entry.subtitle),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.55),
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 封面图加载失败时的回退：渐变底 + 大图标。
  Widget _fallbackCover() {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: entry.colors,
        ),
      ),
      child: Center(
        child: Icon(
          entry.icon,
          color: Colors.white.withValues(alpha: 0.95),
          size: 64,
        ),
      ),
    );
  }
}

/// 漫画 / 音乐 / 小说 / 直播占位页：各自独立页面，后续逐个换成真子软件。
class ComingSoonPage extends StatelessWidget {
  const ComingSoonPage({super.key, required this.title, required this.icon});

  final String title;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF0A0E17),
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          foregroundColor: Colors.white,
          elevation: 0,
          title: Text(zh(title)),
        ),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF111A2E), Color(0xFF0A0E17)],
            ),
          ),
          child: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      icon,
                      size: 72,
                      color: Colors.white.withValues(alpha: 0.35),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      zh('$title · 敬请期待'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 2,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      zh('这个子软件还在路上，先去仓鼠影视看看吧'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.6),
                        fontSize: 14.5,
                      ),
                    ),
                    const SizedBox(height: 32),
                    FilledButton.icon(
                      key: const ValueKey('coming-soon-back-to-lobby'),
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.grid_view_rounded),
                      label: Text(zh('返回大厅')),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 28,
                          vertical: 14,
                        ),
                        textStyle: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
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
  }
}

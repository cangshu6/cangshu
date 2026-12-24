import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../music/catalog_api.dart';
import '../../music/music_models.dart';
import '../../music/music_player.dart';
import '../../music/music_store.dart';
import '../../zh_script.dart';
import 'music_app.dart';
import 'music_pages.dart';

/// 音效预设：五段增益 50/230/910/3.6k/14k（dB），照慕夏命名。
const musicEqPresets = <String, (String, List<double>)>{
  '原声': ('关闭全部音效', [0, 0, 0, 0, 0]),
  '超重低音': ('澎湃低音带来更多震撼', [8, 5, 1, 0, 0]),
  '清澈人声': ('更具穿透力的人声体验', [-2, 0, 4, 5, 3]),
  '纯净人声': ('突出人声、弱化伴奏', [-6, -3, 6, 4, -2]),
  'HIFI现场': ('亲临音乐现场', [4, 2, 0, 3, 5]),
  '360环绕': ('多角度超大声场体验', [5, 1, -2, 2, 6]),
  '动感电音': ('独具一格电子音乐风格', [7, 3, -1, 3, 6]),
  '摇滚': ('饱含激情音乐节奏', [6, 3, -2, 2, 5]),
  '复古唱片': ('复古怀旧年代感', [3, 4, 2, -3, -6]),
  '自定义': ('五段均衡自己调', [0, 0, 0, 0, 0]),
};

const musicEqFreqs = ['50', '230', '910', '3.6k', '14k'];

/// 播放页（照慕夏）：封面模糊背景、封面/大歌词左右滑、横屏、
/// 评论、更多面板、调音空间、音质/音效、歌词设置。
class MusicPlayerPage extends StatefulWidget {
  const MusicPlayerPage({super.key, required this.store});
  final MusicStore store;

  @override
  State<MusicPlayerPage> createState() => _MusicPlayerPageState();
}

class _MusicPlayerPageState extends State<MusicPlayerPage>
    with SingleTickerProviderStateMixin {
  final _pageController = PageController();
  var _page = 0;
  double? _dragValue;
  var _landscape = false;
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 24),
  )..repeat();

  MusicStore get store => widget.store;
  MusicPlayerController get player => MusicPlayerController.instance;

  @override
  void dispose() {
    _spin.dispose();
    _pageController.dispose();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    super.dispose();
  }

  Future<void> _toggleLandscape() async {
    final isLandscape =
        MediaQuery.of(context).orientation == Orientation.landscape;
    _landscape = !isLandscape;
    await SystemChrome.setPreferredOrientations(
      _landscape
          ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : [DeviceOrientation.portraitUp],
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([player, store]),
      builder: (context, _) {
        final song = player.current;
        final landscape =
            MediaQuery.of(context).orientation == Orientation.landscape;
        return Scaffold(
          backgroundColor: const Color(0xFF101410),
          body: Stack(
            fit: StackFit.expand,
            children: [
              if (song != null && song.coverUrl.isNotEmpty)
                musicNetworkImage(
                  song.coverUrl,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 48, sigmaY: 48),
                child: Container(color: Colors.black.withValues(alpha: 0.55)),
              ),
              SafeArea(
                child: song == null
                    ? Center(
                        child: Text(
                          zh('未播放'),
                          style: const TextStyle(color: Colors.white70),
                        ),
                      )
                    : landscape
                    ? _landscapeBody(context, song)
                    : _portraitBody(context, song),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _topBar(BuildContext context, MusicSong song) {
    return Row(
      children: [
        IconButton(
          icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 32),
          color: Colors.white,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        const Spacer(),
        for (var i = 0; i < 2; i++)
          Container(
            width: _page == i ? 22 : 8,
            height: 8,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            decoration: BoxDecoration(
              color: _page == i ? Colors.white : Colors.white38,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        const Spacer(),
        IconButton(
          icon: const Icon(Icons.crop_landscape_rounded),
          color: Colors.white,
          tooltip: zh('横屏'),
          onPressed: _toggleLandscape,
        ),
        IconButton(
          icon: const Icon(Icons.share_rounded),
          color: Colors.white,
          tooltip: zh('分享'),
          onPressed: () => _share(context, song),
        ),
      ],
    );
  }

  Widget _portraitBody(BuildContext context, MusicSong song) {
    return Column(
      children: [
        _topBar(context, song),
        Expanded(
          child: PageView(
            controller: _pageController,
            onPageChanged: (page) => setState(() => _page = page),
            children: [
              _coverPage(context, song),
              _lyricPage(context, song),
            ],
          ),
        ),
        _actionRow(context, song),
        _progress(context, song),
        _controls(context),
        const SizedBox(height: 16),
      ],
    );
  }

  /// 横屏（照慕夏）：左封面+歌名歌手，右大歌词，底部进度+控件。
  /// 封面按可用高度自适应，不再写死 300 溢出。
  Widget _landscapeBody(BuildContext context, MusicSong song) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 20, 8),
      child: Row(
        children: [
          Expanded(
            flex: 4,
            child: Column(
              children: [
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 30),
                      color: Colors.white,
                      tooltip: zh('竖屏'),
                      onPressed: _toggleLandscape,
                    ),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.share_rounded),
                      color: Colors.white,
                      tooltip: zh('分享'),
                      onPressed: () => _share(context, song),
                    ),
                  ],
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) => Center(
                      child: _cover(
                        context,
                        song,
                        min(
                          constraints.maxWidth - 16,
                          constraints.maxHeight - 8,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                _titleBlock(context, song, center: true),
                const SizedBox(height: 6),
              ],
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            flex: 6,
            child: Column(
              children: [
                Expanded(child: _BigLyricView(store: store)),
                _actionRow(context, song),
                _progress(context, song),
                _controls(context, compact: true),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _cover(BuildContext context, MusicSong song, double size) {
    final style = store.playerStyle;
    final image = song.coverUrl.isEmpty
        ? Container(
            width: size,
            height: size,
            color: Colors.white12,
            child: const Icon(
              Icons.music_note_rounded,
              size: 96,
              color: Colors.white54,
            ),
          )
        : musicNetworkImage(
            song.coverUrl,
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => Container(
              width: size,
              height: size,
              color: Colors.white12,
              child: const Icon(
                Icons.music_note_rounded,
                size: 96,
                color: Colors.white54,
              ),
            ),
          );
    if (style == 'vinyl') {
      return AnimatedBuilder(
        animation: _spin,
        builder: (context, child) => Transform.rotate(
          angle: player.playing ? _spin.value * 2 * pi : 0,
          child: child,
        ),
        child: Container(
          width: size,
          height: size,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: Color(0xFF171717),
          ),
          padding: EdgeInsets.all(size * 0.16),
          child: ClipOval(child: image),
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            blurRadius: 32,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: ClipRRect(borderRadius: BorderRadius.circular(24), child: image),
    );
  }

  Widget _titleBlock(BuildContext context, MusicSong song, {bool center = false}) {
    final align = center ? TextAlign.center : TextAlign.left;
    final cross = center
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start;
    return Column(
      crossAxisAlignment: cross,
      children: [
        Text(
          song.name,
          textAlign: align,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 26,
            fontWeight: FontWeight.w800,
            height: 1.25,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          alignment: center ? WrapAlignment.center : WrapAlignment.start,
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              song.singer,
              style: const TextStyle(color: Colors.white70, fontSize: 15),
            ),
            musicPlatformBadge(song.source),
            _tag(qualityLabel(store.quality).replaceAll('高品质 ', '')),
            _tag(store.eqPreset),
          ],
        ),
      ],
    );
  }

  Widget _tag(String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
    decoration: BoxDecoration(
      border: Border.all(color: Colors.white38),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(
      zh(text),
      style: const TextStyle(color: Colors.white, fontSize: 11),
    ),
  );

  Widget _coverPage(BuildContext context, MusicSong song) {
    final immersive = store.playerStyle == 'immersive';
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Center(
              child: GestureDetector(
                onTap: () => _pageController.animateToPage(
                  1,
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOut,
                ),
                child: immersive
                    ? const SizedBox.expand()
                    : LayoutBuilder(
                        builder: (context, constraints) => _cover(
                          context,
                          song,
                          min(constraints.maxWidth, constraints.maxHeight),
                        ),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          _titleBlock(context, song),
          const SizedBox(height: 14),
          GestureDetector(
            onTap: () => _pageController.animateToPage(
              1,
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOut,
            ),
            child: _LyricPreview(store: store),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _lyricPage(BuildContext context, MusicSong song) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 0),
      child: Column(
        children: [
          _titleBlock(context, song, center: true),
          const SizedBox(height: 16),
          Expanded(child: _BigLyricView(store: store)),
        ],
      ),
    );
  }

  Widget _actionRow(BuildContext context, MusicSong song) {
    Widget button(IconData icon, VoidCallback onPressed, {bool active = false}) =>
        IconButton(
          icon: Icon(icon, size: 27),
          color: active ? const Color(0xFF7DE8C3) : Colors.white,
          onPressed: onPressed,
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          button(Icons.download_rounded, () => _download(context, song)),
          button(
            Icons.lyrics_rounded,
            () => showLyricSettingsSheet(context, store),
          ),
          button(
            store.isFavorite(song.id)
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            () => store.toggleFavorite(song),
            active: store.isFavorite(song.id),
          ),
          button(
            Icons.mode_comment_outlined,
            () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    MusicCommentsPage(store: store, song: song),
              ),
            ),
          ),
          button(
            Icons.more_vert_rounded,
            () => showPlayerMoreSheet(context, store),
          ),
        ],
      ),
    );
  }

  Widget _progress(BuildContext context, MusicSong song) {
    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snapshot) {
        final position = snapshot.data ?? Duration.zero;
        final total =
            player.duration ?? Duration(seconds: song.durationSeconds);
        final maxMs = max(total.inMilliseconds.toDouble(), 1.0);
        final value = (_dragValue ?? position.inMilliseconds.toDouble())
            .clamp(0.0, maxMs);
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
          child: Column(
            children: [
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: const Color(0xFF7DE8C3),
                  inactiveTrackColor: Colors.white24,
                  thumbColor: const Color(0xFF7DE8C3),
                  overlayColor: const Color(0x337DE8C3),
                  trackHeight: 3,
                ),
                child: Slider(
                  value: value,
                  max: maxMs,
                  onChanged: (v) => setState(() => _dragValue = v),
                  onChangeEnd: (v) {
                    player.seek(Duration(milliseconds: v.toInt()));
                    setState(() => _dragValue = null);
                  },
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _format(Duration(milliseconds: value.toInt())),
                    style: const TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                  Text(
                    _format(total),
                    style: const TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                ],
              ),
              if (player.error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    player.error!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFFFF9D9D), fontSize: 12),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _controls(BuildContext context, {bool compact = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            icon: Icon(switch (player.mode) {
              MusicPlayMode.loop => Icons.repeat_rounded,
              MusicPlayMode.shuffle => Icons.shuffle_rounded,
              MusicPlayMode.single => Icons.repeat_one_rounded,
            }),
            color: Colors.white,
            onPressed: player.cycleMode,
          ),
          IconButton(
            iconSize: 42,
            icon: const Icon(Icons.skip_previous_rounded),
            color: Colors.white,
            onPressed: player.previous,
          ),
          SizedBox(
            width: compact ? 72 : 88,
            height: compact ? 72 : 88,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF8CF0CB),
                foregroundColor: const Color(0xFF0B241A),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
                padding: EdgeInsets.zero,
              ),
              onPressed: player.toggle,
              child: player.resolving
                  ? const SizedBox(
                      width: 30,
                      height: 30,
                      child: CircularProgressIndicator(strokeWidth: 3),
                    )
                  : Icon(
                      player.playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 44,
                    ),
            ),
          ),
          IconButton(
            iconSize: 42,
            icon: const Icon(Icons.skip_next_rounded),
            color: Colors.white,
            onPressed: player.next,
          ),
          IconButton(
            icon: const Icon(Icons.queue_music_rounded),
            color: Colors.white,
            onPressed: () => showMusicQueue(context, store),
          ),
        ],
      ),
    );
  }

  String _format(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  void _share(BuildContext context, MusicSong song) =>
      showMusicShareSheet(context, song);

  Future<void> _download(BuildContext context, MusicSong song) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(SnackBar(content: Text(zh('正在下载…'))));
    try {
      final file = await player.download(song);
      messenger.showSnackBar(
        SnackBar(content: Text(zh('已下载到 ${file.path}'))),
      );
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('$error')));
    }
  }
}

int _currentLyricIndex(List<LyricLine> lyrics, Duration position) {
  var index = 0;
  for (var i = 0; i < lyrics.length; i++) {
    if (lyrics[i].time <= position) index = i;
  }
  return index;
}

TextAlign _lyricTextAlign(MusicStore store) => switch (store.lyricAlign) {
  'center' => TextAlign.center,
  'right' => TextAlign.right,
  _ => TextAlign.left,
};

Alignment _lyricAlignment(MusicStore store) => switch (store.lyricAlign) {
  'center' => Alignment.center,
  'right' => Alignment.centerRight,
  _ => Alignment.centerLeft,
};

/// 当前行文本：整行高亮或逐字高亮（按行内进度比例上色）。
Widget _lyricLineText(
  MusicStore store,
  String text, {
  required bool current,
  required double fraction,
  double fontSize = 19,
}) {
  const accent = Color(0xFF7DE8C3);
  if (!current) {
    return Text(
      text,
      textAlign: _lyricTextAlign(store),
      style: TextStyle(
        color: Colors.white.withValues(alpha: 0.45),
        fontSize: fontSize,
        height: 1.5,
      ),
    );
  }
  if (store.lyricHighlight != 'word' || text.isEmpty) {
    return Text(
      text,
      textAlign: _lyricTextAlign(store),
      style: TextStyle(
        color: accent,
        fontSize: fontSize + 2,
        fontWeight: FontWeight.w700,
        height: 1.5,
      ),
    );
  }
  final lit = (text.length * fraction.clamp(0, 1)).round();
  if (store.lyricBounce && lit > 0 && lit <= text.length) {
    // 逐字跳动：当前唱到的字上抬放大。
    return RichText(
      textAlign: _lyricTextAlign(store),
      text: TextSpan(
        style: TextStyle(
          fontSize: fontSize + 2,
          fontWeight: FontWeight.w700,
          height: 1.5,
        ),
        children: [
          TextSpan(
            text: text.substring(0, lit - 1),
            style: const TextStyle(color: accent),
          ),
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Transform.translate(
              offset: const Offset(0, -4),
              child: Text(
                text.substring(lit - 1, lit),
                style: TextStyle(
                  color: accent,
                  fontSize: fontSize + 6,
                  fontWeight: FontWeight.w800,
                  height: 1.5,
                ),
              ),
            ),
          ),
          TextSpan(
            text: text.substring(lit),
            style: TextStyle(color: Colors.white.withValues(alpha: 0.55)),
          ),
        ],
      ),
    );
  }
  return RichText(
    textAlign: _lyricTextAlign(store),
    text: TextSpan(
      style: TextStyle(
        fontSize: fontSize + 2,
        fontWeight: FontWeight.w700,
        height: 1.5,
      ),
      children: [
        TextSpan(
          text: text.substring(0, lit),
          style: const TextStyle(color: accent),
        ),
        TextSpan(
          text: text.substring(lit),
          style: TextStyle(color: Colors.white.withValues(alpha: 0.55)),
        ),
      ],
    ),
  );
}

/// 封面页三行歌词预览。
class _LyricPreview extends StatelessWidget {
  const _LyricPreview({required this.store});
  final MusicStore store;

  @override
  Widget build(BuildContext context) {
    final player = MusicPlayerController.instance;
    if (player.lyrics.isEmpty) {
      return Align(
        alignment: _lyricAlignment(store),
        child: Text(
          zh(player.resolving ? '正在解析播放链接…' : '暂无歌词'),
          style: const TextStyle(color: Colors.white54),
        ),
      );
    }
    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snapshot) {
        final position = snapshot.data ?? Duration.zero;
        final current = _currentLyricIndex(player.lyrics, position);
        final start = (current - 1).clamp(0, player.lyrics.length);
        final end = (current + 2).clamp(0, player.lyrics.length);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = start; i < end; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: _lyricLineText(
                  store,
                  player.lyrics[i].text,
                  current: i == current,
                  fraction: _lineFraction(player.lyrics, i, position),
                  fontSize: 16,
                ),
              ),
          ],
        );
      },
    );
  }
}

double _lineFraction(List<LyricLine> lyrics, int index, Duration position) {
  if (index < 0 || index >= lyrics.length) return 0;
  final start = lyrics[index].time;
  final end = index + 1 < lyrics.length
      ? lyrics[index + 1].time
      : start + const Duration(seconds: 4);
  final span = (end - start).inMilliseconds;
  if (span <= 0) return 1;
  return (position - start).inMilliseconds / span;
}

/// 大歌词：可自己滑动（滑动后暂停自动跟随几秒），点行跳转。
class _BigLyricView extends StatefulWidget {
  const _BigLyricView({required this.store});
  final MusicStore store;

  @override
  State<_BigLyricView> createState() => _BigLyricViewState();
}

class _BigLyricViewState extends State<_BigLyricView> {
  final _controller = ScrollController();
  StreamSubscription<Duration>? _sub;
  Timer? _resumeTimer;
  var _lastIndex = -1;
  List<LyricLine>? _lastLyrics;
  var _lastViewport = 0.0;
  DateTime? _userScrolledAt;

  bool get _followPaused {
    final scrolledAt = _userScrolledAt;
    return scrolledAt != null &&
        DateTime.now().difference(scrolledAt) < const Duration(seconds: 4);
  }

  /// 当前行居中：顶部 padding 120 + 行高 56，偏移按实际视口高算，
  /// 横屏视口矮也不会把当前行推到视口下方。
  double _targetFor(int index) {
    final position = _controller.position;
    return (120 + index * 56.0 + 28 - position.viewportDimension / 2).clamp(
      0.0,
      position.maxScrollExtent,
    );
  }

  void _scrollToCurrent({bool jump = false}) {
    if (!mounted || !_controller.hasClients) return;
    final player = MusicPlayerController.instance;
    if (player.lyrics.isEmpty) return;
    final index = _currentLyricIndex(player.lyrics, player.position);
    _lastIndex = index;
    _lastViewport = _controller.position.viewportDimension;
    final target = _targetFor(index);
    if (jump) {
      _controller.jumpTo(target);
    } else {
      _controller.animateTo(
        target,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  void initState() {
    super.initState();
    // 进入页面（含旋转新建实例）立即定位当前行，不等 positionStream 下一拍。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _lastLyrics = MusicPlayerController.instance.lyrics;
      _scrollToCurrent(jump: true);
    });
    _sub = MusicPlayerController.instance.positionStream.listen((position) {
      final lyrics = MusicPlayerController.instance.lyrics;
      if (lyrics.isEmpty || !_controller.hasClients) return;
      final index = _currentLyricIndex(lyrics, position);
      if (index == _lastIndex) return;
      // 手动滑动暂停跟随期间不更新 _lastIndex，恢复后仍会滚到当前行。
      if (_followPaused) return;
      _lastIndex = index;
      _lastViewport = _controller.position.viewportDimension;
      _controller.animateTo(
        _targetFor(index),
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _resumeTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = MusicPlayerController.instance;
    if (player.lyrics.isEmpty) {
      return Center(
        child: Text(
          zh('暂无歌词'),
          style: const TextStyle(color: Colors.white54),
        ),
      );
    }
    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snapshot) {
        final position = snapshot.data ?? player.position;
        final current = _currentLyricIndex(player.lyrics, position);
        // 切歌/歌词刚加载：重置跟随状态并立即定位当前行。
        if (!identical(_lastLyrics, player.lyrics)) {
          _lastLyrics = player.lyrics;
          _lastIndex = -1;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!_followPaused) _scrollToCurrent(jump: true);
          });
        } else if (_controller.hasClients &&
            (_controller.position.viewportDimension - _lastViewport).abs() >
                1 &&
            _lastViewport > 0 &&
            !_followPaused) {
          // 视口高度变化（旋转/分屏）后按新高度重新居中当前行。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!_followPaused) _scrollToCurrent(jump: true);
          });
        }
        return ShaderMask(
          shaderCallback: (rect) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.transparent,
              Colors.white,
              Colors.white,
              Colors.transparent,
            ],
            stops: [0, 0.12, 0.82, 1],
          ).createShader(rect),
          blendMode: BlendMode.dstIn,
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification is ScrollStartNotification &&
                  notification.dragDetails != null) {
                _userScrolledAt = DateTime.now();
                _resumeTimer?.cancel();
              } else if (notification is ScrollEndNotification &&
                  _userScrolledAt != null) {
                // 手动滑动结束 4 秒后恢复跟随，滚回当前行。
                _resumeTimer?.cancel();
                _resumeTimer = Timer(const Duration(seconds: 4), () {
                  _userScrolledAt = null;
                  _scrollToCurrent();
                });
              }
              return false;
            },
            child: ListView.builder(
              controller: _controller,
              padding: const EdgeInsets.symmetric(vertical: 120),
              itemCount: player.lyrics.length,
              itemBuilder: (context, index) => InkWell(
                onTap: () => player.seek(player.lyrics[index].time),
                child: Container(
                  height: 56,
                  alignment: _lyricAlignment(widget.store),
                  child: _lyricLineText(
                    widget.store,
                    player.lyrics[index].text,
                    current: index == current,
                    fraction: _lineFraction(player.lyrics, index, position),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 评论区（照慕夏）：热门/最新、头像名日期赞。
class MusicCommentsPage extends StatefulWidget {
  const MusicCommentsPage({super.key, required this.store, required this.song});
  final MusicStore store;
  final MusicSong song;

  @override
  State<MusicCommentsPage> createState() => _MusicCommentsPageState();
}

class _MusicCommentsPageState extends State<MusicCommentsPage> {
  var _hot = true;
  var _loading = true;
  String? _error;
  MusicCommentPage? _page;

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
      final page = await CatalogApi.instance.comments(
        widget.song,
        hot: _hot,
      );
      if (!mounted) return;
      setState(() {
        _page = page;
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

  String _countText(int count) {
    if (count >= 10000) return '${(count / 10000).toStringAsFixed(1)}万';
    return '$count';
  }

  @override
  Widget build(BuildContext context) {
    final song = widget.song;
    return Scaffold(
      // body 延伸到毛玻璃迷你播放条下，内容透出来。
      extendBody: true,
      appBar: AppBar(
        title: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(zh('评论')),
            if (_page != null) ...[
              const SizedBox(width: 8),
              Text(
                zh('${_countText(_page!.total)} 条'),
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
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: song.coverUrl.isEmpty
                      ? Container(
                          width: 56,
                          height: 56,
                          color: Theme.of(
                            context,
                          ).colorScheme.primaryContainer,
                          child: const Icon(Icons.music_note_rounded),
                        )
                      : musicNetworkImage(
                          song.coverUrl,
                          width: 56,
                          height: 56,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Container(
                            width: 56,
                            height: 56,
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
                    children: [
                      Text(
                        song.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        song.singer,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Theme.of(
                            context,
                          ).colorScheme.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                  ),
                ),
                for (final (hot, label) in [(true, '热门'), (false, '最新')])
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: ChoiceChip(
                      label: Text(zh(label)),
                      selected: _hot == hot,
                      onSelected: (_) {
                        setState(() => _hot = hot);
                        _load();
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
                ? Center(child: Text(_error!))
                : (_page?.comments.isEmpty ?? true)
                ? Center(child: Text(zh('暂无评论')))
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 112),
                    itemCount: _page!.comments.length,
                    itemBuilder: (context, index) {
                      final comment = _page!.comments[index];
                      final date = comment.timeMillis > 0
                          ? DateTime.fromMillisecondsSinceEpoch(
                              comment.timeMillis,
                            )
                          : null;
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ClipOval(
                              child: comment.avatarUrl.isEmpty
                                  ? Container(
                                      width: 44,
                                      height: 44,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.primaryContainer,
                                      child: const Icon(Icons.person_rounded),
                                    )
                                  : musicNetworkImage(
                                      comment.avatarUrl,
                                      width: 44,
                                      height: 44,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, _, _) => Container(
                                        width: 44,
                                        height: 44,
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.primaryContainer,
                                        child: const Icon(
                                          Icons.person_rounded,
                                        ),
                                      ),
                                    ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          comment.userName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      if (date != null) ...[
                                        const SizedBox(width: 8),
                                        Text(
                                          '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Theme.of(context)
                                                .colorScheme
                                                .onSurface
                                                .withValues(alpha: 0.5),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    comment.content,
                                    style: const TextStyle(height: 1.55),
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      const Icon(
                                        Icons.favorite_border_rounded,
                                        size: 16,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(_countText(comment.likedCount)),
                                      const SizedBox(width: 18),
                                      const Icon(
                                        Icons.mode_comment_outlined,
                                        size: 16,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(_countText(comment.replyCount)),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
      bottomNavigationBar: MiniPlayerBar(store: widget.store),
    );
  }
}

/// 歌词设置面板（照慕夏）：对齐/高亮/重新搜词。
void showLyricSettingsSheet(BuildContext context, MusicStore store) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (context) => ListenableBuilder(
      listenable: store,
      builder: (context, _) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 44,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                zh('歌词设置'),
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                zh('对齐方式'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 10),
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
                          onSelected: (_) => store.updateSettings(
                            (s) => s.lyricAlign = value,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              Text(
                zh('高亮方式'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              for (final (value, label, subtitle) in [
                ('line', '整行高亮', '当前行整行变色高亮'),
                ('word', '逐字高亮', '当前行随演唱逐字变色'),
              ])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    store.lyricHighlight == value
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                  ),
                  title: Text(zh(label)),
                  subtitle: Text(zh(subtitle)),
                  trailing: store.lyricHighlight == value
                      ? const Icon(Icons.check_rounded)
                      : null,
                  onTap: () =>
                      store.updateSettings((s) => s.lyricHighlight = value),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.waves_rounded),
                title: Text(zh('逐字跳动高亮')),
                subtitle: Text(zh('先选择逐字高亮后才能开启')),
                value: store.lyricBounce && store.lyricHighlight == 'word',
                onChanged: store.lyricHighlight == 'word'
                    ? (value) =>
                          store.updateSettings((s) => s.lyricBounce = value)
                    : null,
              ),
              const SizedBox(height: 8),
              Text(
                zh('桌面歌词'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.picture_in_picture_alt_rounded),
                title: Text(zh('桌面歌词')),
                subtitle: Text(zh('还在开发中，敬请期待')),
                value: false,
                onChanged: null,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.search_rounded),
                title: Text(zh('重新搜词')),
                subtitle: Text(zh('重新搜索并选择歌词')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.of(context).pop();
                  _researchLyric(context, store);
                },
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Future<void> _researchLyric(BuildContext context, MusicStore store) async {
  final player = MusicPlayerController.instance;
  final song = player.current;
  if (song == null) return;
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(SnackBar(content: Text(zh('正在搜词…'))));
  try {
    final candidates = await CatalogApi.instance.searchLyrics(
      song.source == 'tx' ? 'tx' : 'wy',
      '${song.name} ${song.singer.split('、').first}',
    );
    if (!context.mounted) return;
    if (candidates.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text(zh('没搜到歌词'))));
      return;
    }
    final picked = await showDialog<MusicSong>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(zh('选择歌词')),
        children: [
          for (final item in candidates.take(10))
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(item),
              child: Text('${item.name} - ${item.singer}'),
            ),
        ],
      ),
    );
    if (picked == null) return;
    final text = await CatalogApi.instance.lyric(picked);
    if (text.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text(zh('这首没有歌词'))));
      return;
    }
    player.setLyricsText(text);
    messenger.showSnackBar(SnackBar(content: Text(zh('歌词已更新'))));
  } catch (error) {
    messenger.showSnackBar(SnackBar(content: Text('$error')));
  }
}

/// 分享文本弹窗（照慕夏）：文案卡 + 复制 + 系统分享。
void showMusicShareSheet(BuildContext context, MusicSong song) {
  final text = zh('我在仓鼠音乐听《${song.name}》- ${song.singer}，一起来听吧！');
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (context) {
      final scheme = Theme.of(context).colorScheme;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Spacer(),
                  Text(
                    zh('分享文本'),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.fromLTRB(18, 16, 8, 16),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(text, style: const TextStyle(fontSize: 16, height: 1.5)),
                    ),
                    IconButton(
                      icon: const Icon(Icons.copy_rounded),
                      tooltip: zh('复制'),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: text));
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(zh('已复制分享文本'))),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  icon: const Icon(Icons.share_rounded),
                  label: Text(zh('分享到…')),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  onPressed: () async {
                    final box = context.findRenderObject() as RenderBox?;
                    await SharePlus.instance.share(
                      ShareParams(
                        text: text,
                        subject: zh('分享歌曲'),
                        sharePositionOrigin: box == null
                            ? null
                            : box.localToGlobal(Offset.zero) & box.size,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 音质 / 音效面板（照慕夏双页签）。initialTab 0 音质 1 音效，
/// 点哪个入口就进哪个页（以前都进音效）。
void showQualityEqSheet(
  BuildContext context,
  MusicStore store, {
  int initialTab = 0,
}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (context) => _QualityEqSheet(store: store, initialTab: initialTab),
  );
}

class _QualityEqSheet extends StatefulWidget {
  const _QualityEqSheet({required this.store, this.initialTab = 0});
  final MusicStore store;
  final int initialTab;

  @override
  State<_QualityEqSheet> createState() => _QualityEqSheetState();
}

class _QualityEqSheetState extends State<_QualityEqSheet> {
  late var _tab = widget.initialTab; // 0 音质 1 音效

  MusicStore get store => widget.store;
  MusicPlayerController get player => MusicPlayerController.instance;

  String _sizeText(MusicSong? song, String quality) {
    if (song == null) return '';
    final bytes =
        song.types[quality] ??
        (quality == 'hires'
            ? (song.types['flac24bit'] ?? song.types['flac'])
            : null) ??
        0;
    if (bytes <= 0) return '';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([store, player]),
      builder: (context, _) {
        final song = player.current;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.82,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 12),
                Container(
                  width: 44,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (final (index, label) in [(0, '音质'), (1, '音效')])
                      TextButton(
                        onPressed: () => setState(() => _tab = index),
                        child: Text(
                          zh(label),
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: _tab == index
                                ? FontWeight.w800
                                : FontWeight.normal,
                            color: _tab == index
                                ? Theme.of(context).colorScheme.primary
                                : Theme.of(context).colorScheme.onSurface
                                      .withValues(alpha: 0.6),
                          ),
                        ),
                      ),
                  ],
                ),
                Flexible(
                  child: _tab == 0
                      ? ListView(
                          shrinkWrap: true,
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                          children: [
                            for (final (quality, label) in [
                              ('128k', '标准 (128k)'),
                              ('320k', '高品 (320k)'),
                              ('flac', '无损 (FLAC)'),
                              ('hires', 'Hi-Res'),
                            ])
                              ListTile(
                                title: Text(zh(label)),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(_sizeText(song, quality)),
                                    if (store.quality == quality) ...[
                                      const SizedBox(width: 8),
                                      const Icon(Icons.check_rounded),
                                    ],
                                  ],
                                ),
                                onTap: () async {
                                  store.updateSettings(
                                    (s) => s.quality = quality,
                                  );
                                  Navigator.of(context).pop();
                                  await player.replayCurrent();
                                },
                              ),
                          ],
                        )
                      : ListView(
                          shrinkWrap: true,
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                          children: [
                            if (!player.eqAvailable) ...[
                              Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.surfaceContainerLow,
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.info_outline_rounded),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        zh('当前设备不支持音效均衡，已自动关闭，不影响播放'),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 16),
                            ],
                            IgnorePointer(
                              ignoring: !player.eqAvailable,
                              child: Opacity(
                                opacity: player.eqAvailable ? 1 : 0.45,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    GridView.count(
                              crossAxisCount: 2,
                              shrinkWrap: true,
                              physics: const NeverScrollableScrollPhysics(),
                              mainAxisSpacing: 12,
                              crossAxisSpacing: 12,
                              childAspectRatio: 2.1,
                              children: [
                                for (final entry in musicEqPresets.entries)
                                  InkWell(
                                    borderRadius: BorderRadius.circular(18),
                                    onTap: () {
                                      final gains = entry.key == '自定义'
                                          ? store.eqGains
                                          : entry.value.$2;
                                      store.updateSettings((s) {
                                        s.eqPreset = entry.key;
                                        s.eqGains = [...gains];
                                      });
                                      player.applyEqualizer(
                                        gains,
                                        enabled: entry.key != '原声',
                                      );
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.all(14),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(18),
                                        border: Border.all(
                                          color: store.eqPreset == entry.key
                                              ? Theme.of(
                                                  context,
                                                ).colorScheme.primary
                                              : Theme.of(context)
                                                    .colorScheme
                                                    .outlineVariant,
                                          width: store.eqPreset == entry.key
                                              ? 2
                                              : 1,
                                        ),
                                        color: store.eqPreset == entry.key
                                            ? Theme.of(context)
                                                  .colorScheme
                                                  .primaryContainer
                                                  .withValues(alpha: 0.5)
                                            : Theme.of(
                                                context,
                                              ).colorScheme.surfaceContainerLow,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  zh(entry.key),
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ),
                                              if (store.eqPreset == entry.key)
                                                const Icon(
                                                  Icons.check_circle_rounded,
                                                  size: 18,
                                                ),
                                            ],
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            zh(entry.value.$1),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurface
                                                  .withValues(alpha: 0.6),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 20),
                            Text(
                              zh('自定义均衡'),
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            for (var i = 0; i < 5; i++)
                              Row(
                                children: [
                                  SizedBox(
                                    width: 44,
                                    child: Text(musicEqFreqs[i]),
                                  ),
                                  Expanded(
                                    child: Slider(
                                      value: store.eqGains[i].clamp(-12, 12),
                                      min: -12,
                                      max: 12,
                                      divisions: 24,
                                      onChanged: (value) {
                                        final gains = [...store.eqGains];
                                        gains[i] = value;
                                        store.updateSettings((s) {
                                          s.eqPreset = '自定义';
                                          s.eqGains = gains;
                                        });
                                        player.applyEqualizer(gains);
                                      },
                                    ),
                                  ),
                                  SizedBox(
                                    width: 56,
                                    child: Text(
                                      '${store.eqGains[i] >= 0 ? '+' : ''}${store.eqGains[i].round()} dB',
                                      textAlign: TextAlign.right,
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
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 更多面板（照慕夏）：加入歌单/定时/下载/分享/下一首/收藏/
/// 样式 + 调音空间 + 界面设置 + 更多。
void showPlayerMoreSheet(BuildContext context, MusicStore store) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (context) => _PlayerMoreSheet(store: store),
  );
}

class _PlayerMoreSheet extends StatefulWidget {
  const _PlayerMoreSheet({required this.store});
  final MusicStore store;

  @override
  State<_PlayerMoreSheet> createState() => _PlayerMoreSheetState();
}

class _PlayerMoreSheetState extends State<_PlayerMoreSheet> {
  final _scrollController = ScrollController();
  // 调音空间 / 界面设置 / 更多 三个锚点，点页签滚到对应位置。
  final _sectionKeys = [GlobalKey(), GlobalKey(), GlobalKey()];
  var _tab = 0;

  MusicStore get store => widget.store;
  MusicPlayerController get player => MusicPlayerController.instance;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _jumpToSection(int index) {
    setState(() => _tab = index);
    final target = _sectionKeys[index].currentContext;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOut,
      alignment: 0,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([store, player]),
      builder: (context, _) {
        final song = player.current;
        if (song == null) return const SizedBox(height: 80);
        final scheme = Theme.of(context).colorScheme;
        Widget action(
          IconData icon,
          String label,
          VoidCallback onTap, {
          String subtitle = '',
          bool active = false,
        }) => InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 58,
                height: 58,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: active
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHighest,
                ),
                child: Icon(icon, color: scheme.primary),
              ),
              const SizedBox(height: 8),
              Text(zh(label), style: const TextStyle(fontSize: 13)),
              if (subtitle.isNotEmpty)
                Text(
                  zh(subtitle),
                  style: TextStyle(
                    fontSize: 11,
                    color: scheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
            ],
          ),
        );
        Widget section(String title, int index) => Padding(
          key: _sectionKeys[index],
          padding: const EdgeInsets.fromLTRB(4, 22, 4, 12),
          child: Text(
            zh(title),
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
          ),
        );
        Widget tabBar() => Padding(
          padding: const EdgeInsets.only(top: 18),
          child: Row(
            children: [
              for (final (index, label) in [
                (0, '调音空间'),
                (1, '界面设置'),
                (2, '更多'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 22),
                  child: InkWell(
                    onTap: () => _jumpToSection(index),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          zh(label),
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: _tab == index
                                ? FontWeight.w800
                                : FontWeight.normal,
                            color: _tab == index
                                ? scheme.onSurface
                                : scheme.onSurface.withValues(alpha: 0.55),
                          ),
                        ),
                        const SizedBox(height: 5),
                        Container(
                          width: 26,
                          height: 3,
                          decoration: BoxDecoration(
                            color: _tab == index
                                ? scheme.primary
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.88,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  child: Column(
                    children: [
                      Center(
                        child: Container(
                          width: 44,
                          height: 5,
                          decoration: BoxDecoration(
                            color: scheme.onSurface.withValues(alpha: 0.25),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: song.coverUrl.isEmpty
                          ? Container(
                              width: 64,
                              height: 64,
                              color: scheme.primaryContainer,
                              child: const Icon(Icons.music_note_rounded),
                            )
                          : musicNetworkImage(
                              song.coverUrl,
                              width: 64,
                              height: 64,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => Container(
                                width: 64,
                                height: 64,
                                color: scheme.primaryContainer,
                                child: const Icon(Icons.music_note_rounded),
                              ),
                            ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            song.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(song.singer),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              musicPlatformBadge(song.source),
                              const SizedBox(width: 8),
                              Text(song.durationText),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                GridView.count(
                  crossAxisCount: 4,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 16,
                  childAspectRatio: 0.78,
                  children: [
                    action(
                      Icons.playlist_add_rounded,
                      '加入歌单',
                      () => _addToPlaylist(context, song),
                    ),
                    action(
                      Icons.timer_outlined,
                      '定时关闭',
                      () => _pickSleep(context),
                      subtitle: player.sleepRemaining == null
                          ? '关'
                          : '${player.sleepRemaining!.inMinutes + 1} 分钟',
                    ),
                    action(Icons.download_rounded, '下载', () async {
                      final messenger = ScaffoldMessenger.of(context);
                      try {
                        final file = await player.download(song);
                        messenger.showSnackBar(
                          SnackBar(
                            content: Text(zh('已下载到 ${file.path}')),
                          ),
                        );
                      } catch (error) {
                        messenger.showSnackBar(
                          SnackBar(content: Text('$error')),
                        );
                      }
                    }),
                    action(
                      Icons.share_rounded,
                      '分享',
                      () => showMusicShareSheet(context, song),
                    ),
                    // 下一首播放 = 立即切到播放列表下一首（不是排队
                    // 等本首播完）；随机模式按随机下一首，单曲循环
                    // 也照样切下一首。面板头部随 player.current 刷新。
                    action(Icons.skip_next_rounded, '下一首播放', () {
                      unawaited(player.next());
                    }),
                    action(
                      store.isFavorite(song.id)
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      '收藏',
                      () => store.toggleFavorite(song),
                      active: store.isFavorite(song.id),
                    ),
                  ],
                ),
                tabBar(),
                    ],
                  ),
                ),
                Flexible(
                  child: ListView(
                    controller: _scrollController,
                    shrinkWrap: true,
                    // 三个分区全建出来，页签锚点才找得到位置。
                    cacheExtent: 3000,
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
                    children: [
                      section('调音空间', 0),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () => player.resetSpeedPitch(),
                    icon: const Icon(Icons.restart_alt_rounded, size: 18),
                    label: Text(zh('恢复')),
                  ),
                ),
                _sliderRow(
                  context,
                  '音量',
                  player.volume * 100,
                  0,
                  100,
                  '${(player.volume * 100).round()}',
                  (v) => player.setVolume(v / 100),
                ),
                _sliderRow(
                  context,
                  '变速',
                  store.playSpeed,
                  0.5,
                  2.0,
                  store.playSpeed == 1.0
                      ? '原曲'
                      : '${store.playSpeed.toStringAsFixed(2)}x',
                  player.setSpeed,
                ),
                _sliderRow(
                  context,
                  '变调',
                  store.playPitch,
                  0.5,
                  1.5,
                  store.playPitch == 1.0
                      ? '原调'
                      : '${store.playPitch.toStringAsFixed(2)}',
                  player.setPitch,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _entryCard(
                        context,
                        Icons.graphic_eq_rounded,
                        '音质',
                        qualityLabel(store.quality),
                        () =>
                            showQualityEqSheet(context, store, initialTab: 0),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _entryCard(
                        context,
                        Icons.tune_rounded,
                        '音效',
                        player.eqAvailable ? store.eqPreset : '不可用',
                        () =>
                            showQualityEqSheet(context, store, initialTab: 1),
                      ),
                    ),
                  ],
                ),
                section('界面设置', 1),
                Text(
                  zh('播放器样式'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    for (final (value, label) in [
                      ('classic', '经典封面'),
                      ('vinyl', '炫胶唱片'),
                      ('immersive', '沉浸封面'),
                    ])
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: ChoiceChip(
                            label: Text(zh(label)),
                            selected: store.playerStyle == value,
                            onSelected: (_) => store.updateSettings(
                              (s) => s.playerStyle = value,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _entryCard(
                        context,
                        Icons.crop_landscape_rounded,
                        '横屏',
                        '',
                        () async {
                          Navigator.of(context).pop();
                          await SystemChrome.setPreferredOrientations([
                            DeviceOrientation.landscapeLeft,
                            DeviceOrientation.landscapeRight,
                          ]);
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _entryCard(
                        context,
                        Icons.lyrics_rounded,
                        '歌词设置',
                        '自定义歌词',
                        () => showLyricSettingsSheet(context, store),
                      ),
                    ),
                  ],
                ),
                section('更多', 2),
                Row(
                  children: [
                    Expanded(
                      child: _entryCard(
                        context,
                        Icons.smart_display_rounded,
                        '观看MV',
                        '',
                        () => _openMv(context, song),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _entryCard(
                        context,
                        Icons.person_outline_rounded,
                        '查看歌手',
                        song.singer,
                        () => _openArtist(context, song),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _entryCard(
                        context,
                        Icons.copy_rounded,
                        '复制歌名',
                        song.name,
                        () async {
                          await Clipboard.setData(
                            ClipboardData(text: song.name),
                          );
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(zh('已复制歌名'))),
                            );
                          }
                        },
                      ),
                    ),
                    const Spacer(),
                  ],
                ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _sliderRow(
    BuildContext context,
    String label,
    double value,
    double min,
    double max,
    String valueText,
    ValueChanged<double> onChanged,
  ) {
    return Row(
      children: [
        SizedBox(width: 52, child: Text(zh(label))),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 56,
          child: Text(zh(valueText), textAlign: TextAlign.right),
        ),
      ],
    );
  }

  Widget _entryCard(
    BuildContext context,
    IconData icon,
    String title,
    String subtitle,
    VoidCallback onTap,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.primaryContainer,
              ),
              child: Icon(icon, color: scheme.primary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    zh(title),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  if (subtitle.isNotEmpty)
                    Text(
                      zh(subtitle),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurface.withValues(alpha: 0.6),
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

  Future<void> _addToPlaylist(BuildContext context, MusicSong song) async {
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
    if (playlist != null) {
      store.addToPlaylist(playlist.id, song);
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(zh('已加入 ${playlist.name}'))));
      }
    }
  }

  Future<void> _pickSleep(BuildContext context) async {
    final picked = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(zh('定时关闭')),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(0),
            child: Text(zh('关闭')),
          ),
          for (final minutes in [10, 20, 30, 45, 60, 90])
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(minutes),
              child: Text(zh('$minutes 分钟后')),
            ),
        ],
      ),
    );
    if (picked == null) return;
    player.setSleepTimer(
      picked == 0 ? null : Duration(minutes: picked),
    );
  }

  Future<void> _openMv(BuildContext context, MusicSong song) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      final platform = (song.source == 'kg' || song.source == 'wy')
          ? song.source
          : 'kg';
      final mvs = await CatalogApi.instance.searchMvs(
        platform,
        '${song.name} ${song.singer.split('、').first}',
      );
      if (mvs.isEmpty) {
        messenger.showSnackBar(SnackBar(content: Text(zh('暂无MV'))));
        return;
      }
      navigator.pop();
      await navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => MusicMvPage(store: store, mv: mvs.first),
        ),
      );
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _openArtist(BuildContext context, MusicSong song) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      final artists = await CatalogApi.instance.searchArtists(
        'kg',
        song.singer.split('、').first,
      );
      if (artists.isEmpty) {
        messenger.showSnackBar(SnackBar(content: Text(zh('没找到歌手'))));
        return;
      }
      navigator.pop();
      await navigator.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              MusicArtistPage(store: store, artist: artists.first),
        ),
      );
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('$error')));
    }
  }
}

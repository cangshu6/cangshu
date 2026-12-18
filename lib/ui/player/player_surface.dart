import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../playback_preferences.dart';
import '../../playback_kernel.dart';
import '../../playback_session.dart';
import '../../zh_script.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../modules/browser_auth_view.dart';
import '../modules/module_form_login_view.dart';
import '../modules/module_qr_login_view.dart';
import '../settings/captcha_account_view.dart';
import '../settings/settings_page.dart';
import '../theme/motion.dart';
import '../widgets/contained_slider.dart';
import '../widgets/self_heal.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/motion/motion_widgets.dart';
import 'cast_page.dart';
import 'danmaku_overlay.dart';
import 'fade_presence.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_lock.dart';
import 'player_overlays.dart';
import 'player_status.dart';
import 'player_tap.dart';
import 'player_video.dart';
import 'swipe_controls.dart';

String formatClock(Duration value) {
  final seconds = value.inSeconds;
  String two(int number) => number.toString().padLeft(2, '0');
  final clock = '${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}';
  return seconds >= 3600 ? '${seconds ~/ 3600}:$clock' : clock;
}

enum _Popup { quality, route, speed, fit, sleep, volume }

class PlayerSurface extends StatefulWidget {
  const PlayerSurface({
    super.key,
    required this.handle,
    required this.hint,
    this.touch = false,
    required this.fullscreen,
    required this.wide,
    required this.onFullscreen,
    required this.onWide,
    required this.onVolume,
    this.onMiniWindow,
    required this.onSurface,
    required this.onSay,
  });
  final PlaybackHandle handle;
  final ValueListenable<String> hint;
  final bool touch;
  final bool fullscreen;
  final bool wide;
  final VoidCallback onFullscreen;
  final VoidCallback onWide;
  final ValueChanged<double> onVolume;
  final VoidCallback? onMiniWindow;
  final VoidCallback onSurface;
  final ValueChanged<String> onSay;

  @override
  State<PlayerSurface> createState() => _PlayerSurfaceState();
}

class _PlayerSurfaceState extends State<PlayerSurface> {
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final _links = {for (final popup in _Popup.values) popup: LayerLink()};
  Timer? _hideTimer;
  Timer? _pointerTimer;
  Timer? _closeTimer;
  Timer? _tapTimer;
  Timer? _streakTimer;
  int _streak = 0;
  int _streakTaps = 0;
  bool _holding = false;
  bool _visible = true;
  bool _overBar = false;
  bool _pointer = false;
  _Popup? _popup;
  double? _seekValue;
  double? _seekTarget;
  Timer? _seekTimer;
  Object? _bound;

  PlaybackSession get _session => widget.handle.session;

  void _endSeek() {
    _seekTimer?.cancel();
    _seekTarget = null;
    _seekValue = null;
  }

  @override
  void initState() {
    super.initState();
    _session.addListener(_bind);
    _bind();
  }

  void _bind() {
    final player = _session.kernelBinding;
    if (identical(player, _bound)) return;
    _bound = player;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final stream = _session.kernelStreams;
    _subscriptions.add(
      stream.position.listen((position) {
        final target = _seekTarget;
        if (target != null && (position.inMilliseconds - target).abs() < 1000) {
          _endSeek();
        }
        if (_controlsVisible) _refresh();
      }),
    );
    _subscriptions.add(
      stream.buffer.listen((_) {
        if (_controlsVisible) _refresh();
      }),
    );
    for (final changes in [stream.duration, stream.buffering, stream.volume]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
    _subscriptions.add(
      stream.playing.listen((playing) {
        if (playing) _scheduleHide();
        _refresh();
      }),
    );
  }

  @override
  void dispose() {
    _session.removeListener(_bind);
    _hideTimer?.cancel();
    _pointerTimer?.cancel();
    _closeTimer?.cancel();
    _seekTimer?.cancel();
    _tapTimer?.cancel();
    _streakTimer?.cancel();
    if (_holding) _session.endBoost();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  bool get _controlsVisible =>
      !_session.locked &&
      (_visible || _session.paused || _session.stalled || !_session.ready);

  bool get _lockable => widget.touch && widget.fullscreen && !desktopPlatform;

  void _lock() {
    _pressEnd();
    _tapTimer?.cancel();
    _hideTimer?.cancel();
    if (_streak != 0) setState(_commitStreak);
    _close();
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(true);
    widget.onSay(zh('已锁定，点屏幕显示锁图标'));
  }

  void _unlock() {
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(false);
    _show();
    widget.onSay(zh('已解锁'));
  }

  void _scheduleHide({Duration? delay}) {
    _hideTimer?.cancel();
    _hideTimer = Timer(
      delay ?? Duration(milliseconds: widget.touch ? 3000 : 500),
      () {
        final state = _session.kernelState;
        if (!mounted ||
            _overBar ||
            _popup != null ||
            _seekValue != null ||
            !state.playing ||
            state.buffering ||
            _session.boosting) {
          return;
        }
        setState(() => _visible = false);
      },
    );
  }

  void _movePointer() {
    if (!_pointer) setState(() => _pointer = true);
    _pointerTimer?.cancel();
    _pointerTimer = Timer(const Duration(seconds: 1), () {
      if (mounted) setState(() => _pointer = false);
    });
  }

  void _show({Duration? hideAfter}) {
    if (!mounted) return;
    if (!_visible) setState(() => _visible = true);
    _scheduleHide(delay: hideAfter);
  }

  void _open(_Popup popup) {
    _closeTimer?.cancel();
    if (_popup != popup) setState(() => _popup = popup);
    _show();
  }

  void _closeLater() {
    _closeTimer?.cancel();
    _closeTimer = Timer(const Duration(milliseconds: 200), _close);
  }

  void _close() {
    _closeTimer?.cancel();
    if (!mounted || _popup == null) return;
    setState(() => _popup = null);
    _scheduleHide();
  }

  /// 單擊畫面（非按鈕位置）：控制列隱藏時只顯示控制列，不暫停，
  /// 方便接著拖動進度條；控制列顯示時才切換暫停／播放，控制列
  /// 保持顯示並重置自動隱藏計時。已暫停時 _controlsVisible 為真、
  /// 控制列保持顯示，單擊即恢復播放。雙擊中間切換播放（觸控）、
  /// 雙擊兩側快進／快退、桌面雙擊全屏的既有手勢不變。
  /// 桌面以滑鼠點按喚出控制列時給 3 秒（與觸控相同），
  /// 讓第二次點按來得及暫停，而不是又只顯示控制列。
  void _singleTap() {
    if (_session.locked || _popup != null) return;
    final action = playerTapAction(controlsVisible: _controlsVisible);
    if (action == PlayerTapAction.showControls) {
      _show(hideAfter: const Duration(seconds: 3));
      return;
    }
    _show();
    _session.togglePlayback();
  }

  void _tapUp(TapUpDetails details, double width) {
    widget.onSurface();
    final x = details.localPosition.dx;
    final side = !_session.store.playbackPreferences.doubleTapSeek
        ? 0
        : x < width / 4
        ? -1
        : x > width * 3 / 4
        ? 1
        : 0;
    if (_streak != 0) {
      if (side == _streak.sign) return _streakTap(side);
      setState(_commitStreak);
    }
    if (_tapTimer?.isActive ?? false) {
      _tapTimer!.cancel();
      if (side == 0) {
        _show();
        _session.togglePlayback();
      } else {
        _startStreak(side);
      }
      return;
    }
    _tapTimer = Timer(const Duration(milliseconds: 300), _singleTap);
  }

  DateTime _wheelEpisodeAt = DateTime(2000);

  void _wheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
    // Ctrl+滾輪切集（桌面），普通滾輪調音量
    if (HardwareKeyboard.instance.isControlPressed && !_session.locked) {
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {
        final now = DateTime.now();
        if (now.difference(_wheelEpisodeAt) <
            const Duration(milliseconds: 600)) {
          return;
        }
        _wheelEpisodeAt = now;
        final target = _session.index + (event.scrollDelta.dy > 0 ? 1 : -1);
        if (target < 0 || target >= _session.detail.episodes.length) return;
        unawaited(_session.play(target));
      });
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (_) => widget.onVolume(event.scrollDelta.dy < 0 ? 5 : -5),
    );
  }

  void _startStreak(int side) {
    final duration = _session.kernelState.duration;
    if (!_session.ready || duration <= Duration.zero) return;
    _streak = side;
    _streakTaps = 0;
    unawaited(HapticFeedback.selectionClick());
    _armStreak();
  }

  void _streakTap(int side) {
    _streakTaps++;
    if (_streakTaps.isEven) {
      _streak += side;
      unawaited(HapticFeedback.selectionClick());
    }
    _armStreak();
  }

  void _armStreak() {
    _streakTimer?.cancel();
    _streakTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(_commitStreak);
    });
    setState(() {});
  }

  void _commitStreak() {
    _streakTimer?.cancel();
    final steps = _streak;
    _streak = 0;
    final state = _session.kernelState;
    if (steps == 0 || !_session.ready || state.duration <= Duration.zero) {
      return;
    }
    final target = (state.position.inMilliseconds + steps * 10000).clamp(
      0,
      state.duration.inMilliseconds,
    );
    unawaited(_session.seekTo(Duration(milliseconds: target)));
  }

  void _pressStart() {
    if (!_session.ready) return;
    _session.holdBoost();
    unawaited(HapticFeedback.selectionClick());
    _holding = true;
  }

  void _pressEnd() {
    if (!_holding) return;
    _holding = false;
    _session.endBoost();
  }

  Future<void> _change(
    Future<void> Function() change, {
    String failure = '播放偏好未能保存，请重试',
  }) async {
    _close();
    widget.onSurface();
    try {
      await change();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(zh(failure))));
    }
  }

  void _seekBy(Duration offset) {
    final state = _session.kernelState;
    if (!_session.ready || state.duration <= Duration.zero) return;
    final target = (state.position.inMilliseconds + offset.inMilliseconds)
        .clamp(0, state.duration.inMilliseconds);
    unawaited(_session.seekTo(Duration(milliseconds: target)));
  }

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(zh('播放偏好未能保存，请重试'))));
  }

  Future<void> _openSettings() async {
    _close();
    await showPlayerSheet(
      context,
      (_) => PlaybackSettings(
        session: _session,
        onFailure: _saveFailed,
        onMiniWindow: widget.onMiniWindow,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) {
      final state = _session.kernelState;
      final locked = _session.locked;
      final visible = _controlsVisible;
      final popup = visible ? _popup : null;
      return MouseRegion(
        onHover: (_) => _movePointer(),
        cursor: visible || _pointer
            ? MouseCursor.defer
            : SystemMouseCursors.none,
        child: Stack(
          fit: StackFit.expand,
          children: [
            PlayerVideo(
              key: ValueKey(_session.kernelBinding),
              handle: widget.handle,
              player: _session.player,
              fit: _session.videoFit,
            ),
            DanmakuOverlay(
              controller: _session.danmaku,
              video: _session.videoSize,
              fit: _session.videoFit,
              style: _session.danmakuStyle,
            ),
            if (widget.touch)
              SwipeControls(
                session: _session,
                enabled: widget.fullscreen && !locked,
                levels: _session.store.playbackPreferences.swipeLevels,
                episodes: _session.store.playbackPreferences.swipeEpisodes,
                child: LayoutBuilder(
                  builder: (context, constraints) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: locked
                        ? null
                        : (details) => _tapUp(details, constraints.maxWidth),
                    onLongPressStart: locked ? null : (_) => _pressStart(),
                    onLongPressEnd: locked ? null : (_) => _pressEnd(),
                    onLongPressCancel: locked ? null : _pressEnd,
                  ),
                ),
              )
            else
              Listener(
                onPointerSignal: _wheel,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    widget.onSurface();
                    _singleTap();
                  },
                  onDoubleTap: widget.onFullscreen,
                  onSecondaryTap: widget.fullscreen ? null : widget.onWide,
                ),
              ),
            FadePresence(
              duration: Motion.medium,
              child: _session.ready && _session.stalled
                  ? const IgnorePointer(
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : null,
            ),
            _pausedMark(_session.ready && _session.paused),
            FadePresence(
              scaleFrom: .9,
              child: _streak != 0 ? _streakBadge() : null,
            ),
            IgnorePointer(
              ignoring: !visible,
              child: ExcludeFocus(
                excluding: !visible,
                child: AnimatedOpacity(
                  opacity: visible ? 1 : 0,
                  duration: state.playing
                      ? const Duration(milliseconds: 180)
                      : Duration.zero,
                  child: Listener(
                    onPointerDown: widget.touch ? (_) => _scheduleHide() : null,
                    child: _controls(context),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 80,
              child: MouseRegion(
                hitTestBehavior: HitTestBehavior.translucent,
                onEnter: (_) => _overBar = true,
                onHover: (_) => _show(),
                onExit: (_) {
                  _overBar = false;
                  _scheduleHide();
                },
              ),
            ),
            if (popup != null && widget.touch)
              GestureDetector(behavior: HitTestBehavior.opaque, onTap: _close),
            if (popup != null)
              Positioned(
                left: 0,
                top: 0,
                child: CompositedTransformFollower(
                  link: _links[popup]!,
                  showWhenUnlinked: false,
                  targetAnchor: Alignment.topCenter,
                  followerAnchor: Alignment.bottomCenter,
                  offset: const Offset(0, -6),
                  child: MouseRegion(
                    onEnter: (_) => _closeTimer?.cancel(),
                    onExit: (_) => _closeLater(),
                    child: _PopupEnter(
                      key: ValueKey(popup),
                      child: _popupBody(context, popup),
                    ),
                  ),
                ),
              ),
            _hint(),
            if (_session.saveWarning case final warning?) _saveWarning(warning),
            if (_session.routeNotice case final notice?)
              PlayerRouteNoticeBadge(text: notice, bottom: 96),
            FadePresence(
              duration: Motion.medium,
              child: _session.loading
                  ? PlaybackLoading(session: _session)
                  : null,
            ),
            FadePresence(
              duration: Motion.medium,
              child: switch (_session.error) {
                final error? => PlaybackFailure(
                  session: _session,
                  error: error,
                ),
                null => null,
              },
            ),
            PlayerLockOverlay(
              locked: locked,
              alignments: [Alignment.centerLeft, Alignment.centerRight],
              padding: const EdgeInsets.only(left: 20, right: 20),
              onUnlock: _unlock,
              onBlocked: () => widget.onSay(zh('已锁定，点击锁图标解锁')),
            ),
          ],
        ),
      );
    },
  );

  Widget _pausedMark(bool shown) => Positioned(
    right: 20,
    bottom: 92,
    child: IgnorePointer(
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: Motion.of(context, Motion.short),
        curve: shown ? Motion.enter : Motion.exit,
        child: AnimatedScale(
          scale: shown ? 1 : .8,
          duration: Motion.of(context, Motion.short),
          curve: shown ? Motion.enter : Motion.exit,
          child: Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: .4),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.play_arrow_rounded,
              size: 42,
              color: Colors.white.withValues(alpha: .9),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _streakBadge() {
    final forward = _streak > 0;
    return IgnorePointer(
      child: Align(
        alignment: Alignment(forward ? .75 : -.75, 0),
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: .5),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              Icon(
                forward
                    ? Icons.fast_forward_rounded
                    : Icons.fast_rewind_rounded,
                size: 20,
                color: Colors.white,
              ),
              Text(
                zh('${forward ? '快进' : '快退'} ${_streak.abs() * 10} 秒'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _controls(BuildContext context) {
    final state = _session.kernelState;
    final duration = state.duration;
    final max = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final position = (_seekValue ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final colors = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        const IgnorePointer(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: double.infinity,
              height: 200,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x00000000), Color(0xC7000000)],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_lockable)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 20),
              child: PlayerLockButton(locked: false, onPressed: _lock),
            ),
          ),
        Positioned(
          left: 6,
          right: 6,
          bottom: 52,
          height: 28,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              activeTrackColor: colors.primary,
              thumbColor: colors.primary,
              inactiveTrackColor: Colors.white.withValues(alpha: .25),
              secondaryActiveTrackColor: Colors.white.withValues(alpha: .4),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: ContainedSlider(
              slider: Slider(
                value: position,
                max: max,
                secondaryTrackValue: state.buffer.inMilliseconds
                    .toDouble()
                    .clamp(0.0, max),
                semanticFormatterCallback: (value) =>
                    formatClock(Duration(milliseconds: value.round())),
                onChangeStart: _session.ready && duration > Duration.zero
                    ? (_) {
                        _hideTimer?.cancel();
                        _seekTimer?.cancel();
                        _seekTarget = null;
                      }
                    : null,
                onChanged: _session.ready && duration > Duration.zero
                    ? (value) => setState(() => _seekValue = value)
                    : null,
                onChangeEnd: (value) {
                  if (_session.ready && duration > Duration.zero) {
                    _seekTarget = value;
                    _seekTimer?.cancel();
                    _seekTimer = Timer(const Duration(seconds: 2), () {
                      if (mounted) setState(_endSeek);
                    });
                    unawaited(
                      _session.seekTo(Duration(milliseconds: value.round())),
                    );
                  } else {
                    setState(_endSeek);
                  }
                  _scheduleHide();
                },
              ),
            ),
          ),
        ),
        Positioned(
          left: 12,
          right: 12,
          bottom: 10,
          height: 48,
          child: LayoutBuilder(
            builder: (context, constraints) =>
                _toolbar(context, position, constraints.maxWidth),
          ),
        ),
        if (widget.fullscreen &&
            (_session.preferences.showClock ||
                _session.preferences.showNetworkSpeed))
          Positioned(
            top: 12,
            right: 20,
            child: IgnorePointer(
              child: Row(
                spacing: 12,
                children: [
                  if (_session.preferences.showNetworkSpeed)
                    NetworkSpeedText(session: _session, style: _statusStyle),
                  if (_session.preferences.showClock)
                    const ClockText(style: _statusStyle),
                ],
              ),
            ),
          ),
      ],
    );
  }

  static const _statusStyle = TextStyle(
    color: Colors.white,
    fontSize: 13,
    fontWeight: FontWeight.w600,
    fontFeatures: [FontFeature.tabularFigures()],
    shadows: [Shadow(color: Color(0x99000000), blurRadius: 3)],
  );

  static const _iconSlot = 48.0;

  static TextStyle _textButtonStyle(bool bold) => TextStyle(
    fontSize: 14,
    fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
  );

  double _textWidth(String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width.ceilToDouble();
  }

  double _textSlot(String text, {bool bold = false}) {
    final width = _textWidth(text, _textButtonStyle(bold)) + 28;
    return width < 64 ? 64 : width;
  }

  Widget _toolbar(BuildContext context, double position, double width) {
    final colors = Theme.of(context).colorScheme;
    final state = _session.kernelState;
    final playing = state.playing;
    final ready = _session.ready;
    final sleeping = _session.sleepAt != null || _session.sleepAtEpisodeEnd;
    final clock =
        '${formatClock(Duration(milliseconds: position.round()))} / ${formatClock(state.duration)}';
    final clockStyle = TextStyle(
      fontSize: 13,
      color: Colors.white.withValues(alpha: .86),
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final speed = '${_session.speed}x';
    var room = width - _iconSlot * 4 - 8 - _textWidth(clock, clockStyle);
    bool fits(double slot) {
      if (room < slot) {
        room = 0;
        return false;
      }
      room -= slot;
      return true;
    }

    final showSeek = fits(_iconSlot * 2);
    final showSettings = fits(_iconSlot);
    final showRoute =
        _session.hasRoutes && fits(_textSlot('线路 ${_session.routeIndex + 1}'));
    final showSpeed = fits(_textSlot(speed, bold: true));
    final showQuality = fits(_textSlot(_session.qualityLabel));
    final showWide = !widget.touch && !widget.fullscreen && fits(_iconSlot);
    final showDanmaku = _session.danmakuSupported && fits(_iconSlot + 4);
    final showVolume = !widget.touch && fits(_iconSlot);
    final showFit = !_session.audio && fits(_iconSlot);
    final showMiniWindow = widget.onMiniWindow != null && fits(_iconSlot);
    final showSleep = fits(_iconSlot);
    final showCast = castSupported && fits(_iconSlot);
    return Row(
      children: [
        _icon(
          Icons.skip_previous_rounded,
          '上一集',
          _session.hasPrevious ? () => unawaited(_session.previous()) : null,
        ),
        if (showSeek) _seekButton(forward: false),
        _icon(
          playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          playing ? zh('暂停') : '播放',
          ready ? _session.togglePlayback : null,
          size: 48,
          iconSize: 30,
        ),
        if (showSeek) _seekButton(forward: true),
        _icon(
          Icons.skip_next_rounded,
          '下一集',
          _session.hasNext ? () => unawaited(_session.next()) : null,
        ),
        const SizedBox(width: 8),
        Text(clock, maxLines: 1, style: clockStyle),
        if (showDanmaku) ...[
          const SizedBox(width: 4),
          _icon(
            _session.danmakuEnabled
                ? Icons.subtitles_rounded
                : Icons.subtitles_off_rounded,
            _session.danmakuEnabled ? zh('关闭弹幕') : zh('打开弹幕'),
            () => _change(_session.toggleDanmaku),
            color: _session.danmakuEnabled ? colors.primary : null,
          ),
        ],
        const Spacer(),
        if (showQuality)
          _popupTarget(
            _Popup.quality,
            _text(
              _session.qualityLabel,
              '清晰度',
              ready && !_session.local ? () => _open(_Popup.quality) : null,
            ),
          ),
        if (showRoute)
          _popupTarget(
            _Popup.route,
            _text(
              zh('线路 ${_session.routeIndex + 1}'),
              zh('播放线路'),
              ready ? () => _open(_Popup.route) : null,
            ),
          ),
        if (showSpeed)
          _popupTarget(
            _Popup.speed,
            _text(
              speed,
              '倍速',
              ready ? () => _open(_Popup.speed) : null,
              bold: true,
            ),
          ),
        if (showFit)
          _popupTarget(
            _Popup.fit,
            _icon(
              Icons.aspect_ratio_rounded,
              zh('画面比例 · ${_session.videoFit.label}'),
              () => _open(_Popup.fit),
              color: _session.videoFit == VideoFit.auto ? null : colors.primary,
            ),
          ),
        if (showSleep)
          _popupTarget(
            _Popup.sleep,
            _icon(
              sleeping ? Icons.bedtime_rounded : Icons.bedtime_outlined,
              sleepTimerLabel(_session),
              () => _open(_Popup.sleep),
              color: sleeping ? colors.primary : null,
            ),
          ),
        if (showVolume)
          _popupTarget(
            _Popup.volume,
            _icon(
              state.volume == 0
                  ? Icons.volume_off_rounded
                  : Icons.volume_up_rounded,
              state.volume == 0 ? zh('取消静音') : zh('静音'),
              () => _session.toggleMute(),
            ),
          ),
        if (_session.airPlayAvailable)
          _icon(
            Icons.airplay_rounded,
            'AirPlay',
            () => unawaited(_session.showAirPlayPicker()),
          ),
        if (showMiniWindow)
          _icon(
            Icons.picture_in_picture_alt_rounded,
            zh('画中画'),
            widget.onMiniWindow,
          ),
        if (showCast)
          _icon(Icons.cast_rounded, '投屏', () {
            _close();
            unawaited(startCast(context, _session));
          }),
        if (showWide)
          _icon(
            Icons.width_wide_rounded,
            widget.wide ? zh('退出宽屏') : zh('宽屏'),
            widget.onWide,
            color: widget.wide ? colors.primary : null,
          ),
        if (showSettings)
          _icon(
            Icons.settings_rounded,
            zh('播放设置'),
            () => unawaited(_openSettings()),
          ),
        _icon(
          widget.fullscreen
              ? Icons.fullscreen_exit_rounded
              : Icons.fullscreen_rounded,
          widget.fullscreen ? '退出全屏' : '全屏',
          widget.onFullscreen,
        ),
      ],
    );
  }

  Widget _seekButton({required bool forward}) {
    final seconds = _session.store.playbackPreferences.seekSeconds;
    const iconSize = 28.0;
    final arrow = Icon(Icons.replay_rounded, size: iconSize);
    return Semantics(
      label: forward ? zh('快进 $seconds 秒') : '快退 $seconds 秒',
      button: true,
      excludeSemantics: true,
      child: _HoverScale(
        enabled: _session.ready,
        child: IconButton(
          onPressed: _session.ready
              ? () => _seekBy(Duration(seconds: forward ? seconds : -seconds))
              : null,
          color: Colors.white,
          disabledColor: Colors.white.withValues(alpha: .36),
          style: IconButton.styleFrom(
            fixedSize: const Size.square(44),
            padding: EdgeInsets.zero,
            overlayColor: Colors.transparent,
          ),
          icon: SizedBox(
            width: iconSize,
            height: iconSize,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (forward)
                  Transform.flip(flipX: true, child: arrow)
                else
                  arrow,
                Text(
                  '$seconds',
                  style: const TextStyle(
                    fontSize: iconSize * .34,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    height: 1,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _popupTarget(_Popup popup, Widget child) {
    final enabled = popup != _Popup.quality || !_session.local;
    return CompositedTransformTarget(
      link: _links[popup]!,
      child: MouseRegion(
        onEnter: enabled && _session.ready ? (_) => _open(popup) : null,
        onExit: (_) => _closeLater(),
        child: child,
      ),
    );
  }

  Widget _icon(
    IconData icon,
    String label,
    VoidCallback? onPressed, {
    double size = 44,
    double iconSize = 24,
    Color? color,
  }) => Semantics(
    label: label,
    button: true,
    excludeSemantics: true,
    child: _HoverScale(
      enabled: onPressed != null,
      child: IconButton(
        onPressed: onPressed,
        icon: ToggleIconSwitcher(child: Icon(icon, key: ValueKey(icon))),
        iconSize: iconSize,
        color: color ?? Colors.white,
        disabledColor: Colors.white.withValues(alpha: .36),
        style: IconButton.styleFrom(
          fixedSize: Size.square(size),
          overlayColor: Colors.transparent,
        ),
      ),
    ),
  );

  Widget _text(
    String text,
    String label,
    VoidCallback? onPressed, {
    bool bold = false,
  }) => Semantics(
    label: label,
    button: true,
    child: _HoverScale(
      enabled: onPressed != null,
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          fixedSize: const Size.fromHeight(40),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          foregroundColor: Colors.white,
          disabledForegroundColor: Colors.white.withValues(alpha: .6),
          overlayColor: Colors.transparent,
          textStyle: _textButtonStyle(bold),
        ),
        child: Text(text),
      ),
    ),
  );

  Widget _popupBody(BuildContext context, _Popup popup) {
    final body = switch (popup) {
      _Popup.volume => _volume(context),
      _Popup.speed => _options<double>(
        values: playbackSpeeds.reversed.toList(),
        selected: _session.speed,
        label: (value) => '${value}x',
        onSelected: (value) => _change(() => _session.setSpeed(value)),
      ),
      _Popup.quality => _options<int>(
        values: [..._session.qualities, 0],
        selected: _session.quality,
        label: (value) => value == 0 ? zh('自动') : _session.qualityText(value),
        onSelected: (value) => _change(() => _session.setQuality(value)),
      ),
      _Popup.route => _routeOptions(),
      _Popup.fit => _options<VideoFit>(
        values: VideoFit.values,
        selected: _session.videoFit,
        label: (value) => value.label,
        onSelected: (value) => _change(() => _session.setVideoFit(value)),
      ),
      _Popup.sleep => _options<SleepChoice>(
        values: sleepChoices,
        selected: sleepChoices.firstWhere(
          (choice) => choice.selected(_session),
        ),
        label: (value) => value.label,
        onSelected: (value) => _change(() async => value.apply(_session)),
      ),
    };
    return Material(
      color: const Color(0xE0141414),
      borderRadius: BorderRadius.circular(12),
      child: Padding(padding: const EdgeInsets.all(6), child: body),
    );
  }

  /// 线路列表：线路数量不定，超长时在面板内滚动而不是把弹层顶出屏幕。
  Widget _routeOptions() {
    final colors = Theme.of(context).colorScheme;
    final count = _session.routeCount.clamp(1, 64);
    final height = (count * 36.0 + 12).clamp(48.0, 300.0);
    return SizedBox(
      width: 132,
      height: height,
      child: ListView.builder(
        padding: EdgeInsets.zero,
        itemCount: count,
        itemBuilder: (context, index) {
          final current = index == _session.routeIndex;
          return InkWell(
            borderRadius: BorderRadius.circular(8),
            hoverColor: Colors.white.withValues(alpha: .14),
            onTap: () => _change(
              () => _session.selectRoute(index),
              failure: '线路切换失败，换一条试试',
            ),
            child: Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.center,
              child: Text(
                zh('线路 ${index + 1}'),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: current ? FontWeight.w700 : FontWeight.w500,
                  color: current ? colors.primary : Colors.white,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _options<T>({
    required List<T> values,
    required T selected,
    required String Function(T) label,
    required void Function(T) onSelected,
  }) {
    final colors = Theme.of(context).colorScheme;
    return IntrinsicWidth(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final value in values)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              hoverColor: Colors.white.withValues(alpha: .14),
              onTap: () => onSelected(value),
              child: Container(
                height: 36,
                constraints: const BoxConstraints(minWidth: 72),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                child: Text(
                  zh(label(value)),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: value == selected
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: value == selected ? colors.primary : Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _volume(BuildContext context) {
    final volume = _session.kernelState.volume.clamp(0.0, 100.0);
    return SizedBox(
      width: 44,
      height: 156,
      child: Column(
        children: [
          Text(
            '${volume.round()}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          Expanded(
            child: RotatedBox(
              quarterTurns: -1,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 4,
                  activeTrackColor: Colors.white,
                  thumbColor: Colors.white,
                  inactiveTrackColor: Colors.white.withValues(alpha: .25),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 7,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 12,
                  ),
                ),
                child: ContainedSlider(
                  slider: Slider(
                    value: volume,
                    max: 100,
                    semanticFormatterCallback: (value) =>
                        '音量 ${value.round()}%',
                    onChanged: _session.setVolume,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hint() => ValueListenableBuilder(
    valueListenable: widget.hint,
    builder: (context, hint, _) {
      final boosting = _session.boosting;
      final text = boosting ? '倍速播放中' : hint;
      return FadePresence(
        child: text.isEmpty
            ? null
            : IgnorePointer(
                child: Align(
                  alignment: const Alignment(0, -.5),
                  child: AnimatedContainer(
                    duration: Motion.of(context, Motion.medium),
                    curve: Motion.standard,
                    padding: boosting
                        ? const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          )
                        : const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(
                        alpha: boosting ? .6 : .72,
                      ),
                      borderRadius: BorderRadius.circular(boosting ? 10 : 12),
                    ),
                    child: Text(
                      text,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: boosting ? 13 : 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
      );
    },
  );

  Widget _saveWarning(String warning) => Positioned(
    top: 12,
    left: 12,
    right: 12,
    child: Align(
      alignment: Alignment.topCenter,
      child: Material(
        color: const Color(0xE6322424),
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  warning,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
              TextButton(
                onPressed: _session.saveProgress,
                child: Text(zh('重试保存')),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class PlaybackProgressBuilder extends StatefulWidget {
  const PlaybackProgressBuilder({
    super.key,
    required this.streams,
    required this.builder,
    this.active = true,
  });
  final KernelStreams streams;
  final WidgetBuilder builder;
  final bool active;

  @override
  State<PlaybackProgressBuilder> createState() =>
      _PlaybackProgressBuilderState();
}

class _PlaybackProgressBuilderState extends State<PlaybackProgressBuilder> {
  final List<StreamSubscription<Duration>> _subscriptions = [];

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(PlaybackProgressBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.streams, widget.streams) ||
        oldWidget.active != widget.active) {
      _listen();
    }
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  void _listen() {
    _cancel();
    if (!widget.active) return;
    final stream = widget.streams;
    for (final changes in [stream.position, stream.buffer]) {
      _subscriptions.add(
        changes.listen((_) {
          if (mounted) setState(() {});
        }),
      );
    }
  }

  void _cancel() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

class PlaybackLoading extends StatelessWidget {
  const PlaybackLoading({super.key, required this.session});
  final PlaybackSession session;

  @override
  Widget build(BuildContext context) {
    // 首帧渲染前一直显示模糊封面 + 实时状态：纯黑屏会让用户以为卡死了，
    // 尤其在切线路 / 换清晰度时这段等待更明显。
    final message = session.loadingMessage.isEmpty
        ? '正在缓冲视频…'
        : session.loadingMessage;
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: Colors.black.withValues(alpha: .88)),
        CoverBackdrop(
          drama: session.detail.drama,
          sigma: 28,
          opacity: .55,
          overlay: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.black.withValues(alpha: .45),
              Colors.black.withValues(alpha: .75),
            ],
          ),
        ),
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(
                zh(message),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class PlaybackFailure extends StatelessWidget {
  const PlaybackFailure({
    super.key,
    required this.session,
    required this.error,
    this.retryFocus,
  });
  final PlaybackSession session;
  final String error;
  final FocusNode? retryFocus;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: Colors.black.withValues(alpha: .9),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.play_disabled_rounded,
                size: 48,
                color: colors.primary,
              ),
              const SizedBox(height: 16),
              Text(
                zh('暂时无法播放'),
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Text(
                  zh(error),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .78),
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (session.loginRequired &&
                      SourceSite.byId(
                            session.detail.drama.source,
                          ).effectiveAuth !=
                          null)
                    FilledButton(
                      focusNode: retryFocus,
                      onPressed: () async {
                        final source = session.detail.drama.source;
                        final auth = SourceSite.byId(source).effectiveAuth;
                        if (auth == null) return;
                        var loggedIn = false;
                        if (auth.isCaptcha) {
                          loggedIn =
                              await showCaptchaLogin(context, source) != null;
                        } else if (auth.isQr) {
                          final status = await showModuleQrLogin(
                            context,
                            source,
                          );
                          loggedIn =
                              status != null && status['loggedIn'] == true;
                        } else if (auth.isForm) {
                          loggedIn =
                              await showModuleFormLogin(context, source) !=
                              null;
                        } else if (auth.isBrowser) {
                          await showBrowserAuth(
                            context,
                            source,
                            onSaved: () => loggedIn = true,
                          );
                        }
                        if (loggedIn) await session.retry();
                      },
                      child: Text(zh('去登录')),
                    )
                  else
                    FilledButton(
                      focusNode: retryFocus,
                      onPressed: session.retry,
                      child: Text(
                        session.localFailure ? zh('重试本地播放') : zh('重试'),
                      ),
                    ),
                  if (!session.loginRequired && session.currentPosition > 0)
                    TextButton(
                      onPressed: session.retryFromStart,
                      child: Text(zh('从头播放')),
                    ),
                  if (session.localFailure)
                    TextButton(
                      onPressed: session.switchOnline,
                      child: Text(zh('改为在线播放')),
                    ),
                  // 所有线路都失败时最常见的两个原因是「该走代理的走了直连」或
                  // 反过来，直接给个入口，省得用户翻设置。
                  if (!session.localFailure)
                    OutlinedButton.icon(
                      onPressed: () =>
                          openProxySettings(context, session.store),
                      icon: const Icon(Icons.language_rounded, size: 18),
                      label: Text(zh('网络代理')),
                    ),
                ],
              ),
              // 解析階段拋出 CF_CHALLENGE（或 browserFetch 站源）時，
              // 同詳情頁一樣俾「完成人机验证」自愈入口，驗證通過後
              // 自動重試；唔再得返通用播放器報錯冇出路。
              ...() {
                final guides = SelfHealGuide.forError(
                  context,
                  message: error,
                  onRetry: session.retry,
                  store: session.store,
                  source: session.detail.drama.source,
                  verify: webViewVerifier(context),
                );
                return guides.isEmpty
                    ? const <Widget>[]
                    : <Widget>[
                        const SizedBox(height: 12),
                        SelfHealActions(guides: guides),
                      ];
              }(),
            ],
          ),
        ),
      ),
    );
  }
}

class _HoverScale extends StatefulWidget {
  const _HoverScale({required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  @override
  State<_HoverScale> createState() => _HoverScaleState();
}

class _HoverScaleState extends State<_HoverScale> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: AnimatedScale(
      scale: _hovered && widget.enabled ? 1.15 : 1,
      duration: const Duration(milliseconds: 120),
      child: widget.child,
    ),
  );
}

class _PopupEnter extends StatelessWidget {
  const _PopupEnter({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = Motion.of(context, Motion.short);
    if (duration == Duration.zero) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      curve: Motion.enter,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.scale(
          scale: .9 + .1 * t,
          alignment: Alignment.bottomCenter,
          child: child,
        ),
      ),
      child: child,
    );
  }
}

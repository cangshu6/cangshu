import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/gestures.dart'
    show GestureBinding, PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../app_device.dart';
import '../ui/app_scope.dart';
import '../ui/player/player_gestures.dart' show GestureHud;
import '../ui/player/window_fullscreen.dart';
import '../ui/widgets/contained_slider.dart';
import '../ui/widgets/focus_ring.dart';
import '../zh_script.dart';
import 'live_gestures.dart';
import 'live_models.dart';
import 'live_playback.dart';
import 'live_repository.dart';
import 'live_sources.dart';
import 'live_store.dart';

/// 直播全屏播放页。
///
/// 与点播播放器分开实现：直播没有进度、集数与清晰度概念，控制项只有换台、
/// 换线路、暂停、收藏与全屏，避免把点播那一套状态机套到直播流上。
class LivePlayerPage extends StatefulWidget {
  const LivePlayerPage({
    super.key,
    required this.repository,
    required this.store,
    required this.source,
    required this.channels,
    this.index = 0,
  });
  final LiveRepository repository;
  final LiveStore store;
  final LiveSource source;
  final List<LiveChannel> channels;
  final int index;

  @override
  State<LivePlayerPage> createState() => _LivePlayerPageState();
}

class _LivePlayerPageState extends State<LivePlayerPage>
    with WidgetsBindingObserver {
  late final LivePlaybackController _playback;
  late final LiveGestureController _gestures;
  Timer? _hide;
  var _visible = true;
  bool _fullscreen = false;

  /// 音量滑杆弹出层：与点播 PlayerSurface 的 _Popup.volume 同一做法
  /// （LayerLink 锚定按钮、悬停打开、离开后延时关闭）。
  final _volumeLink = LayerLink();
  Timer? _volumeClose;
  bool _volumeOpen = false;

  /// 当前已下发给原生层的全屏方向，用于画面比例变化时判断要不要重新锁定。
  PlayerOrientation? _appliedOrientation;

  /// 手机传感器旋转（与点播横屏页一致）：进页放开方向限制，横置即进入
  /// 全屏沉浸、转回竖屏退出。[_sensorDriven] 标记当前全屏是传感器触发的，
  /// 区别于全屏按钮的锁定方向，避免换台比例变化时反过来锁死方向。
  bool _sensorSetupDone = false;
  bool _sensorDriven = false;
  bool? _lastLandscape;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _playback = LivePlaybackController(repository: widget.repository)
      ..addListener(_changed);
    _gestures = LiveGestureController(playback: _playback);
    unawaited(
      _playback.load(widget.source, widget.channels, index: widget.index),
    );
    _scheduleHide();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_desktop) return;
    // 只在手机上跟传感器：平板本来就是 auto 方向，平板/电视的横竖由
    // 全屏按钮与电视模式各自处理，不能让传感器同步抢走全屏状态。
    if (AppScope.formFactorOf(context) != FormFactor.phone) return;
    if (!_sensorSetupDone) {
      _sensorSetupDone = true;
      _lastLandscape =
          MediaQuery.orientationOf(context) == Orientation.landscape;
      // 进页先放开方向限制（手机模式默认锁竖屏），否则横置手机没反应。
      unawaited(AppDevice.setPlayerOrientation(PlayerOrientation.auto));
      return;
    }
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    if (landscape == _lastLandscape) return;
    _lastLandscape = landscape;
    if (landscape) {
      if (_fullscreen) return; // 已是按钮全屏，不重复处理
      _sensorDriven = true;
      // 记下当前目标方向，阻止 _changed 在比例变化时把方向锁死；
      // 传感器全屏期间方向始终由传感器说了算。
      _appliedOrientation = _targetOrientation;
      _fullscreen = true;
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.immersiveSticky,
        ).catchError((Object _) {}),
      );
    } else {
      if (!_fullscreen || !_sensorDriven) return;
      _sensorDriven = false;
      _appliedOrientation = null;
      _fullscreen = false;
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.edgeToEdge,
        ).catchError((Object _) {}),
      );
    }
  }

  @override
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // inactive 係控制中心／來電過渡，唔停；真係入背景先停，
    // 返前台由 controller 按之前意圖恢復。
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _playback.setForeground(false);
    } else if (state == AppLifecycleState.resumed) {
      _playback.setForeground(true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hide?.cancel();
    _volumeClose?.cancel();
    _playback.removeListener(_changed);
    _gestures.dispose();
    _playback.dispose();
    _restorePresentation();
    super.dispose();
  }

  /// 按视频真实宽高比决定全屏方向：宽于高的画面锁横屏，竖屏/方形画面锁竖屏。
  /// 用 locked 变体而不是可随传感器解除的 landscape/portrait，保证 Flutter 的
  /// 全屏状态与原生方向始终一致。
  PlayerOrientation get _targetOrientation => _playback.aspectRatio > 1
      ? PlayerOrientation.lockedLandscape
      : PlayerOrientation.lockedPortrait;

  String get _orientationText {
    final ratio = _playback.aspectRatio;
    final label = ratio > 1 ? '横屏' : '竖屏';
    return zh('$label画面 · ${ratio.toStringAsFixed(2)} : 1');
  }

  String get _fullscreenTooltip {
    if (_fullscreen) return zh('退出全屏');
    return _playback.aspectRatio > 1 ? zh('横屏全屏') : zh('竖屏全屏');
  }

  void _changed() {
    if (!mounted) return;
    // 换台后画面比例可能从横屏切成竖屏（或反过来）：全屏状态跟着重新锁定，
    // 不必先退出全屏再点一次。传感器全屏除外：方向由传感器决定，
    // 锁死会让用户转不回竖屏。
    if (_fullscreen && !_sensorDriven) {
      final target = _targetOrientation;
      if (target != _appliedOrientation) {
        _appliedOrientation = target;
        unawaited(AppDevice.setPlayerOrientation(target));
      }
    }
    setState(() {});
  }

  /// 切换全屏时同步系统方向栏与状态栏。桌面走与点播共用的窗口全屏
  /// （[setWindowFullScreen]：Windows 经原生通道、其余桌面经
  /// window_manager，并同步 [windowFullScreen] 通知让自订标题列收起），
  /// 不碰屏幕方向。
  void _applyPresentation(bool full) {
    // 按钮切换全屏后方向改由锁定/释放接管，不再算传感器全屏。
    _sensorDriven = false;
    _appliedOrientation = full ? _targetOrientation : null;
    if (_desktop) {
      unawaited(setWindowFullScreen(full));
      return;
    }
    if (full) {
      unawaited(AppDevice.setPlayerOrientation(_targetOrientation));
    } else {
      unawaited(AppDevice.releaseOrientation());
    }
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        full ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ).catchError((Object _) {}),
    );
  }

  /// 离开页面时还原方向栏与系统栏，避免把横屏/沉浸式状态带回列表页。
  /// 手机上进页放开过传感器方向（[_sensorSetupDone]），没进全屏也要还原，
  /// 否则列表页会跟着传感器乱转。
  void _restorePresentation() {
    if (!_fullscreen && !_sensorSetupDone) return;
    if (_desktop) {
      unawaited(setWindowFullScreen(false));
      return;
    }
    unawaited(AppDevice.releaseOrientation());
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.edgeToEdge,
      ).catchError((Object _) {}),
    );
  }

  void _toggleFullscreen() {
    final full = !_fullscreen;
    setState(() => _fullscreen = full);
    _applyPresentation(full);
    _reveal();
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () {
      if (mounted && _visible) {
        setState(() {
          _visible = false;
          _volumeOpen = false;
        });
      }
    });
  }

  void _reveal() {
    setState(() => _visible = true);
    _scheduleHide();
  }

  void _toggleControls() {
    if (_visible) {
      _hide?.cancel();
      setState(() {
        _visible = false;
        _volumeOpen = false;
      });
    } else {
      _reveal();
    }
  }

  /// 桌面端（Windows / macOS / Linux）与点播一致：点按音量按钮切换静音、
  /// 悬停弹出竖向滑杆，另有滚轮与键盘 ↑/↓/M。触摸端没有悬停，点按按钮
  /// 开关滑杆（长按竖滑手势仍然可用）。
  bool get _desktop =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux;

  void _applyVolume(double volume) {
    _playback.setVolume(volume);
    _gestures.flashVolume(volume);
    _reveal();
  }

  void _toggleMute() {
    _gestures.flashVolume(_playback.toggleMute());
    _reveal();
  }

  void _openVolume() {
    _volumeClose?.cancel();
    if (mounted && !_volumeOpen) setState(() => _volumeOpen = true);
    _reveal();
  }

  void _closeVolume() {
    _volumeClose?.cancel();
    if (mounted && _volumeOpen) setState(() => _volumeOpen = false);
  }

  void _closeVolumeLater() {
    _volumeClose?.cancel();
    _volumeClose = Timer(const Duration(milliseconds: 200), _closeVolume);
  }

  /// 桌面滚轮调音量（与点播 PlayerSurface._wheel 一致）：上滚 +5、下滚 -5。
  void _wheel(PointerSignalEvent event) {
    if (!_desktop || event is! PointerScrollEvent) return;
    if (event.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (_) => _applyVolume(
        _playback.changeVolume(event.scrollDelta.dy < 0 ? 5 : -5),
      ),
    );
  }

  /// 桌面键盘（与点播 PlayerPage 同一键位）：↑/↓ ±5、M 静音、
  /// F11 切换全屏、Esc 退出全屏。
  /// 只在桌面端接管，触摸端（含电视遥控方向键）不受影响。
  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (!_desktop) return KeyEventResult.ignored;
    final repeat = event is KeyDownEvent || event is KeyRepeatEvent;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.f11:
        if (event is KeyDownEvent) _toggleFullscreen();
      case LogicalKeyboardKey.escape:
        if (!_fullscreen) return KeyEventResult.ignored;
        if (event is KeyDownEvent) _toggleFullscreen();
      case LogicalKeyboardKey.arrowUp:
        if (repeat) _applyVolume(_playback.changeVolume(5));
      case LogicalKeyboardKey.arrowDown:
        if (repeat) _applyVolume(_playback.changeVolume(-5));
      case LogicalKeyboardKey.keyM:
        if (event is KeyDownEvent) _toggleMute();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  LiveChannel? get _channel => _playback.channel;

  @override
  Widget build(BuildContext context) {
    final channel = _channel;
    // 全屏时先按返回键退出全屏，第二次返回才离开播放页。
    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _toggleFullscreen();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          autofocus: true,
          onKeyEvent: _key,
          child: Listener(
            onPointerSignal: _wheel,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _video(),
                Positioned.fill(child: _gestureLayer()),
                if (_playback.loading)
                  const Center(
                    child: SizedBox(
                      width: 40,
                      height: 40,
                      child: CircularProgressIndicator(color: Colors.white),
                    ),
                  ),
                if (_playback.error case final error? when !_playback.loading)
                  Center(child: _errorPanel(error)),
                // HUD 本身不接收点击，整层再包一层 IgnorePointer 保证事件穿透到手势层。
                IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _gestures,
                    builder: (context, _) => GestureHud(state: _gestures.hud),
                  ),
                ),
                AnimatedOpacity(
                  opacity: _visible ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: IgnorePointer(
                    ignoring: !_visible,
                    child: _controls(channel),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 手势层：原始指针事件交给 [LiveGestureController]，单击与长按交给
  /// GestureDetector。长按成立后才允许竖向滑动改亮度/音量。
  Widget _gestureLayer() => LayoutBuilder(
    builder: (context, constraints) => Listener(
      onPointerDown: (event) => _gestures.pointerDown(
        event,
        width: constraints.maxWidth,
        height: constraints.maxHeight,
      ),
      onPointerMove: _gestures.pointerMove,
      onPointerUp: _gestures.pointerUp,
      onPointerCancel: _gestures.pointerCancel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (_gestures.suppressTap) return;
          _toggleControls();
        },
        onLongPressStart: (details) => _gestures.hold(details.localPosition),
      ),
    ),
  );

  Widget _video() {
    final controller = _playback.controller;
    if (controller == null) return const SizedBox.shrink();
    final video = Video(
      controller: controller,
      controls: NoVideoControls,
      pauseUponEnteringBackgroundMode: false,
    );
    // 全屏时让画面铺满屏幕（Video 内部按原始比例居中，不会拉伸）；未全屏时
    // 按视频比例居中，与频道列表的预览观感一致。
    if (_fullscreen) return SizedBox.expand(child: video);
    return Center(
      child: AspectRatio(aspectRatio: _playback.aspectRatio, child: video),
    );
  }

  Widget _errorPanel(String error) {
    return Container(
      width: 420,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .72),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.wifi_off_rounded, color: Colors.white70, size: 36),
          const SizedBox(height: 10),
          Text(
            zh('直播中断'),
            style: TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            error,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(height: 16),
          FilledButton.tonal(
            onPressed: () => unawaited(_playback.retry()),
            child: Text(zh('重试')),
          ),
        ],
      ),
    );
  }

  Widget _controls(LiveChannel? channel) {
    final favourite = channel != null && widget.store.isFavourite(channel.key);
    final multi = _playback.routeCount > 1;
    // 底部那一排（上一台 / 暂停 / 下一台）原来固定贴着 bottom:16，在手机横屏里正好
    // 压在 iOS Home 指示条、Android 手势条（甚至三键导航栏）上，既难点也容易误触。
    // 这里把视图安全区加进去：横向还要避开刘海/挖孔所在的左右安全区。
    final insets = MediaQuery.viewPaddingOf(context);
    final bottom = 16 + insets.bottom;
    final left = 16 + insets.left;
    final right = 16 + insets.right;
    return Stack(
      fit: StackFit.expand,
      children: [
        const _Shade(top: true),
        const _Shade(top: false),
        Positioned(
          left: left,
          right: right,
          top: 12 + insets.top,
          child: Row(
            spacing: 8,
            children: [
              _round(
                Icons.arrow_back_rounded,
                zh('返回'),
                () => Navigator.of(context).maybePop(),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zh(channel?.label ?? '直播'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        shadows: [
                          Shadow(color: Color(0x66000000), blurRadius: 3),
                        ],
                      ),
                    ),
                    const SizedBox(height: 2),
                    // 实时标出画面比例与将进入的全屏方向，方便判断横竖屏。
                    Text(
                      _orientationText,
                      maxLines: 1,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                        shadows: [
                          Shadow(color: Color(0x66000000), blurRadius: 3),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              _round(
                favourite ? Icons.star_rounded : Icons.star_border_rounded,
                favourite ? zh('取消收藏') : zh('收藏'),
                channel == null
                    ? null
                    : () => unawaited(widget.store.toggleFavourite(channel)),
              ),
              // 全屏按钮的目标方向由当前视频比例决定，比例变化时 tooltip 同步更新。
              _round(
                _fullscreen
                    ? Icons.fullscreen_exit_rounded
                    : Icons.fullscreen_rounded,
                _fullscreenTooltip,
                _toggleFullscreen,
              ),
            ],
          ),
        ),
        Positioned(
          left: left,
          right: right,
          bottom: bottom,
          child: Row(
            spacing: 10,
            children: [
              _round(
                Icons.skip_previous_rounded,
                zh('上一台'),
                _playback.channels.length < 2
                    ? null
                    : () {
                        _playback.switchBy(-1);
                        _reveal();
                      },
              ),
              _round(
                _playback.paused
                    ? Icons.play_arrow_rounded
                    : Icons.pause_rounded,
                _playback.paused ? zh('播放') : zh('暂停'),
                () {
                  _playback.togglePause();
                  _reveal();
                },
                strong: true,
              ),
              _round(
                Icons.skip_next_rounded,
                zh('下一台'),
                _playback.channels.length < 2
                    ? null
                    : () {
                        _playback.switchBy(1);
                        _reveal();
                      },
              ),
              const Spacer(),
              _volumeButton(),
              if (_playback.count > 0)
                Text(
                  '${_playback.index + 1} / ${_playback.count}',
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
              if (multi)
                _pill(
                  zh('线路 ${_playback.route + 1}/${_playback.routeCount}'),
                  zh('切换线路'),
                  () {
                    final next = (_playback.route + 1) % _playback.routeCount;
                    unawaited(_playback.playRoute(next));
                    _reveal();
                  },
                ),
            ],
          ),
        ),
        if (_volumeOpen)
          Positioned(
            left: 0,
            top: 0,
            child: CompositedTransformFollower(
              link: _volumeLink,
              showWhenUnlinked: false,
              targetAnchor: Alignment.topCenter,
              followerAnchor: Alignment.bottomCenter,
              offset: const Offset(0, -6),
              child: MouseRegion(
                onEnter: (_) => _openVolume(),
                onExit: (_) => _closeVolumeLater(),
                child: Material(
                  color: const Color(0xE0141414),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: _volumeSlider(),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 音量按钮：图标随音量/静音状态切换（与点播控制条一致）。
  /// 桌面端点按切换静音、悬停弹出滑杆；触摸端点按开关滑杆。
  Widget _volumeButton() {
    final muted = _playback.volume == 0;
    return CompositedTransformTarget(
      link: _volumeLink,
      child: MouseRegion(
        onEnter: _desktop && _playback.ready ? (_) => _openVolume() : null,
        onExit: _desktop ? (_) => _closeVolumeLater() : null,
        child: _round(
          muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
          muted ? zh('取消静音') : zh('静音'),
          !_playback.ready
              ? null
              : _desktop
              ? _toggleMute
              : () => _volumeOpen ? _closeVolume() : _openVolume(),
        ),
      ),
    );
  }

  /// 竖向音量滑杆：与点播 PlayerSurface._volume 同一构造
  /// （44×156、RotatedBox 竖排、白色滑杆 + 数字标签）。
  Widget _volumeSlider() {
    final volume = _playback.volume.clamp(0.0, 100.0);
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
                        zh('音量 ${value.round()}%'),
                    onChanged: _applyVolume,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _round(
    IconData icon,
    String tooltip,
    VoidCallback? onPressed, {
    bool strong = false,
  }) => FocusRing(
    radius: 999,
    child: IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        backgroundColor: strong
            ? Colors.white.withValues(alpha: .22)
            : Colors.black.withValues(alpha: .42),
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white38,
        minimumSize: Size.square(strong ? 52 : 44),
      ),
      icon: Icon(icon),
    ),
  );

  Widget _pill(String text, String tooltip, VoidCallback onPressed) =>
      FocusRing(
        radius: 999,
        child: TextButton(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            backgroundColor: Colors.black.withValues(alpha: .42),
            foregroundColor: Colors.white,
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: 16),
          ),
          child: Text(text),
        ),
      );
}

class _Shade extends StatelessWidget {
  const _Shade({required this.top});
  final bool top;

  @override
  Widget build(BuildContext context) => Positioned(
    left: 0,
    right: 0,
    top: top ? 0 : null,
    bottom: top ? null : 0,
    height: 120,
    child: IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: top ? Alignment.topCenter : Alignment.bottomCenter,
            end: top ? Alignment.bottomCenter : Alignment.topCenter,
            colors: const [Color(0x99000000), Color(0x00000000)],
          ),
        ),
      ),
    ),
  );
}

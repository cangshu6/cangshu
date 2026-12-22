import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:video_player/video_player.dart';

import '../../live_stream/live_dlna.dart';
import '../../picture_in_picture.dart';
import '../../tv/tv_epg.dart';
import '../../tv/tv_models.dart';
import '../../tv/tv_store.dart';
import '../../zh_script.dart';

/// 仓鼠电视子软件：大厅进入，底部页签只有 2 个——
/// 首页照参考截图：上方 16:9 播放器，下方当前频道卡
/// （台名 + 当前节目 + 节目预告日历图标），左频道分类、右频道列表
/// （编号 + 台名，选中高亮），点频道切换，可搜索频道；
/// 点底部「直播源切换」弹出底部弹层（标题「选择直播源」+ 搜索 +
/// 双列源卡片，选中灰底对勾，齿轮进源管理刷新/删除）；
/// 「直播源导入」：M3U/TXT 地址与文件导入、多源保存/切换/删除。
/// 零内置源，数据存 tv/ 物理分开；播放 media_kit（HLS/FLV）。
/// 仓鼠图标只作标识不可点；首页系统返回回大厅，导入页先回首页。
/// 播放器照参考截图：最左中间锁屏、右上比例图标（单独出比例菜单）+
/// … 菜单（投屏/播放信息/字幕/音轨/画中画/播放设置/静音/
/// 软件解码优先/片名标识）、右下横屏全屏；播放设置里还有内核
/// （mpv / Media3 ExoPlayer 真切换）、屏显（标题/网速/时间/
/// 迷你进度条多选）、片名标识（常显/关闭/左上/右上/左下/右下）三组，
/// 设置存 tv/store.json 记住。
class TvAppPage extends StatefulWidget {
  const TvAppPage({super.key});

  @override
  State<TvAppPage> createState() => _TvAppPageState();
}

class _TvAppPageState extends State<TvAppPage> {
  static const _channelItemExtent = 64.0;
  static const _groupItemExtent = 62.0;

  TvStore? _store;
  var _tab = 0;

  late final Player _player;
  late final VideoController _videoController;
  final _subscriptions = <StreamSubscription<dynamic>>[];

  TvChannel? _current;
  String? _group;
  var _playing = false;
  var _userPaused = false;
  var _buffering = false;
  var _hasFrames = false;
  String? _error;
  var _autoRetries = 0;
  Timer? _errorTimer;

  // 抗断流看门狗（借鉴 Focus Live 阈值）：停摆 8 秒/卡缓冲 12 秒/
  // 连接 12 秒无画面自动重连同频道，上限 5 次后摆错误卡。
  // 锁屏状态下照常恢复（锁的只是控制图标，不是播放）。
  Timer? _watchdog;
  DateTime _attemptStarted = DateTime.now();
  DateTime _lastProgress = DateTime.now();
  Duration _lastPosition = Duration.zero;
  DateTime? _lastRetryAt;
  var _playbackStopped = false;
  var _troublePending = false;
  Timer? _minuteTimer;
  IconData? _tapIcon;
  Timer? _tapIconTimer;

  // 播放器设置（从 TvStore 读、改完落盘记住）。
  var _aspect = 'adapt';
  var _muted = false;
  var _softwareDecode = false;
  var _kernel = 'mpv'; // mpv = media_kit；exo = Media3 ExoPlayer
  var _osdTitle = false;
  var _osdSpeed = true;
  var _osdTime = true;
  var _osdProgress = false;
  var _nameTagMode = 'always';

  bool get _isExo => _kernel == 'exo';

  // ExoPlayer 内核（video_player，Android 底层 Media3）：
  // 切到 exo 时才建，换台重建，离开/切回 mpv 释放。
  VideoPlayerController? _exo;
  var _exoGeneration = 0;

  // 屏显网速/时间每秒刷新。
  Timer? _osdTimer;
  var _speedText = '0 KB/s';
  var _fullscreen = false;
  // 锁屏：锁定后隐藏全部控制图标只留锁按钮，点画面不唤出控制，防误触。
  // 一次性状态，不落盘，进电视默认未锁。
  var _locked = false;
  DlnaDevice? _castDevice;
  final _pip = PictureInPicture.instance;

  var _searching = false;
  var _query = '';
  final _searchController = TextEditingController();
  final _channelScroll = ScrollController();
  final _groupScroll = ScrollController();

  // 频道分组/编号缓存，频道列表换了才重算（列表可能上万台）。
  List<TvChannel>? _cachedChannels;
  List<String> _groups = [];
  Map<String, List<TvChannel>> _byGroup = {};
  Map<String, int> _numberOf = {};

  @override
  void initState() {
    super.initState();
    _player = Player(
      configuration: const PlayerConfiguration(
        bufferSize: 64 * 1024 * 1024,
        logLevel: MPVLogLevel.error,
      ),
    );
    _videoController = VideoController(_player);
    _subscriptions.addAll([
      _player.stream.playing.listen((value) {
        if (!mounted || _isExo) return;
        if (value) _lastProgress = DateTime.now();
        setState(() {
          _playing = value;
          if (value) {
            _buffering = false;
            _error = null;
          }
        });
      }),
      _player.stream.buffering.listen((value) {
        if (!mounted || _isExo) return;
        if (!value && _playing) _lastProgress = DateTime.now();
        setState(() => _buffering = value);
      }),
      _player.stream.position.listen((position) {
        if (_isExo) return;
        if (position != _lastPosition) {
          _lastPosition = position;
          _lastProgress = DateTime.now();
        }
      }),
      _player.stream.videoParams.listen((params) {
        final w = params.dw ?? params.w ?? 0;
        final h = params.dh ?? params.h ?? 0;
        if (w > 0 && h > 0 && !_hasFrames) {
          _hasFrames = true;
          if (mounted && _error != null) setState(() => _error = null);
        }
      }),
      _player.stream.tracks.listen((_) {
        if (mounted) setState(() {});
      }),
      _player.stream.error.listen((_) {
        if (!_isExo) _onPlayerTrouble();
      }),
      _player.stream.completed.listen((completed) {
        if (completed && !_isExo) _onPlayerTrouble();
      }),
    ]);
    _pip.addListener(_onPipChanged);
    _pip.onAction = _onPipAction;
    // 当前节目随时间推进，每分钟刷新一次频道卡。
    _minuteTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && _current != null) setState(() {});
    });
    _watchdog = Timer.periodic(const Duration(seconds: 2), (_) => _tick());
    unawaited(_init());
  }

  Future<void> _init() async {
    final store = await TvStore.load();
    if (!mounted) {
      store.dispose();
      return;
    }
    store.addListener(_onStoreChanged);
    setState(() {
      _store = store;
      _aspect = store.playerAspect;
      _muted = store.playerMuted;
      _softwareDecode = store.playerSoftwareDecode;
      _kernel = store.playerKernel;
      _osdTitle = store.playerOsdTitle;
      _osdSpeed = store.playerOsdSpeed;
      _osdTime = store.playerOsdTime;
      _osdProgress = store.playerOsdProgress;
      _nameTagMode = store.playerNameTagMode;
    });
    _restartOsdTimer();
    unawaited(_player.setVolume(_muted ? 0 : 100));
    // 进电视接着上次的台播（没有就播第一个台），并后台拉节目单。
    final channel = store.lastChannel ?? store.channels.firstOrNull;
    if (channel != null) _play(channel);
    unawaited(store.ensureEpg());
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _errorTimer?.cancel();
    _watchdog?.cancel();
    _minuteTimer?.cancel();
    _osdTimer?.cancel();
    _tapIconTimer?.cancel();
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _searchController.dispose();
    _channelScroll.dispose();
    _groupScroll.dispose();
    _pip.removeListener(_onPipChanged);
    if (_pip.onAction == _onPipAction) _pip.onAction = null;
    _pip.clear();
    if (_fullscreen) {
      unawaited(
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
        ]),
      );
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    _store?.removeListener(_onStoreChanged);
    _store?.dispose();
    _exoGeneration++;
    final exo = _exo;
    _exo = null;
    if (exo != null) unawaited(exo.dispose());
    unawaited(_player.dispose());
    super.dispose();
  }

  // ---------------------------------------------------------- 播放

  void _play(TvChannel channel) {
    _autoRetries = 0;
    _userPaused = false;
    setState(() {
      _current = channel;
      _group = channel.group;
      _error = null;
    });
    _store?.rememberChannel(channel);
    final castDevice = _castDevice;
    if (castDevice != null) {
      unawaited(
        LiveDlna.cast(castDevice, url: channel.url, title: channel.name)
            .catchError((Object _) {}),
      );
    }
    unawaited(_open(channel));
    _scrollToCurrent();
  }

  Future<void> _open(TvChannel channel) async {
    _hasFrames = false;
    _playbackStopped = false;
    _troublePending = false;
    _attemptStarted = DateTime.now();
    _lastProgress = DateTime.now();
    _lastPosition = Duration.zero;
    if (mounted) {
      setState(() {
        _buffering = true;
        _error = null;
      });
    }
    if (_isExo) {
      await _openExo(channel);
      return;
    }
    await _applyDecoder();
    await _applyUserAgent(channel.headers);
    if (!mounted || _current?.key != channel.key) return;
    try {
      await _player.open(
        Media(
          channel.url,
          httpHeaders: channel.headers.isEmpty ? null : channel.headers,
        ),
      );
    } catch (_) {
      _onPlayerTrouble();
    }
  }

  /// Media3/ExoPlayer 内核开流：video_player（项目已有依赖，
  /// Android 实现即 Media3 ExoPlayer），带频道自定义请求头。
  /// ExoPlayer 不支持 FLV，遇到直接明说切回 mpv，不假装能播。
  Future<void> _openExo(TvChannel channel) async {
    final generation = ++_exoGeneration;
    final old = _exo;
    _exo = null;
    if (old != null) unawaited(old.dispose());
    final lower = channel.url.toLowerCase();
    if (lower.contains('.flv')) {
      if (mounted && _current?.key == channel.key) {
        setState(() {
          _buffering = false;
          _error = 'Media3 内核不支持 FLV 流，在播放设置里切回 mpv 内核';
        });
      }
      return;
    }
    final controller = VideoPlayerController.networkUrl(
      Uri.parse(channel.url),
      httpHeaders: channel.headers,
      formatHint: lower.contains('.m3u8')
          ? VideoFormat.hls
          : lower.contains('.mpd')
          ? VideoFormat.dash
          : null,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: false),
    );
    _exo = controller;
    controller.addListener(() => _onExoChanged(controller, generation));
    try {
      await controller.initialize();
      if (!mounted ||
          generation != _exoGeneration ||
          _current?.key != channel.key) {
        return;
      }
      await controller.setVolume(_muted ? 0 : 1);
      if (!_userPaused) await controller.play();
      if (mounted) setState(() {});
    } catch (_) {
      if (generation == _exoGeneration) _onPlayerTrouble();
    }
  }

  void _onExoChanged(VideoPlayerController controller, int generation) {
    if (!mounted || generation != _exoGeneration || !_isExo) return;
    final value = controller.value;
    final playing = value.isPlaying;
    if (value.isInitialized && value.size.width > 0) _hasFrames = true;
    if (value.position != _lastPosition) {
      _lastPosition = value.position;
      _lastProgress = DateTime.now();
    }
    if (playing != _playing ||
        value.isBuffering != _buffering ||
        _error != null && playing) {
      setState(() {
        _playing = playing;
        _buffering = value.isBuffering && !playing;
        if (playing) _error = null;
      });
    }
    if (value.hasError) _onPlayerTrouble();
  }

  /// 停播（无源/删源）：两个内核都停。
  void _stopPlayback() {
    _playbackStopped = true;
    _errorTimer?.cancel();
    _exoGeneration++;
    final exo = _exo;
    _exo = null;
    if (exo != null) unawaited(exo.dispose());
    unawaited(_player.stop());
    if (mounted) {
      setState(() {
        _playing = false;
        _buffering = false;
      });
    }
  }

  /// 切内核：停掉另一个内核，当前台用新内核重开，记住选择。
  void _setKernel(String kernel) {
    if (kernel == _kernel) return;
    setState(() => _kernel = kernel);
    _savePrefs();
    _errorTimer?.cancel();
    if (_isExo) {
      unawaited(_player.stop());
    } else {
      _exoGeneration++;
      final exo = _exo;
      _exo = null;
      if (exo != null) unawaited(exo.dispose());
    }
    _toast(kernel == 'exo' ? '已切 Media3 / ExoPlayer 内核' : '已切 mpv 内核');
    final channel = _current;
    if (channel != null) {
      _autoRetries = 0;
      unawaited(_open(channel));
    }
  }

  /// 屏显刷新：网速（mpv cache-speed 真实值；ExoPlayer 无速度
  /// 接口，播放中显示「网速 --」不编造）+ 时钟，每秒一次。
  void _restartOsdTimer() {
    _osdTimer?.cancel();
    if (!_osdSpeed && !_osdTime && !_osdProgress) return;
    _osdTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(_refreshOsd());
    });
    unawaited(_refreshOsd());
  }

  Future<void> _refreshOsd() async {
    var bytesPerSecond = 0.0;
    if (!_isExo) {
      final platform = _player.platform;
      if (platform is NativePlayer) {
        try {
          bytesPerSecond =
              double.tryParse(await platform.getProperty('cache-speed')) ?? 0;
        } catch (_) {}
      }
    }
    if (!mounted) return;
    final text = _isExo
        ? (_playing ? '网速 --' : '0 KB/s')
        : bytesPerSecond >= 1024 * 1024
        ? '${(bytesPerSecond / 1024 / 1024).toStringAsFixed(2)} MB/s'
        : '${(bytesPerSecond / 1024).round()} KB/s';
    setState(() => _speedText = text);
  }

  String get _clockText {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}';
  }

  /// mpv 会用自己的 user-agent 覆盖 http-header-fields 里的 UA，
  /// 部分 CDN 校验 UA，显式同步一次（照仓鼠直播的经验）。
  Future<void> _applyUserAgent(Map<String, String> headers) async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    var agent =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == 'user-agent' &&
          entry.value.trim().isNotEmpty) {
        agent = entry.value.trim();
        break;
      }
    }
    try {
      await platform.setProperty(
        'user-agent',
        agent,
        waitForInitialization: true,
      );
    } catch (_) {}
  }

  /// 播放器报错/断流：进度刚推进过的是伪错误，忽略；
  /// 否则 1 秒确认无恢复就自动重连同频道（借鉴 Focus Live
  /// EOS 快速换流，电视无备用线路只能重连），上限 5 次后
  /// 摆错误卡让用户重试或换台。稳定播放 90 秒后重试计数清零，
  /// 长时间观看偶发断流不耗尽上限；反复秒断则会到限报错。
  void _onPlayerTrouble() {
    final channel = _current;
    if (!mounted || channel == null || _userPaused || _playbackStopped) {
      return;
    }
    if (_troublePending) return;
    if (_playing &&
        DateTime.now().difference(_lastProgress) <
            const Duration(seconds: 3)) {
      return;
    }
    _troublePending = true;
    _errorTimer?.cancel();
    _errorTimer = Timer(const Duration(seconds: 1), () {
      _troublePending = false;
      if (!mounted || _current?.key != channel.key || _userPaused) return;
      if (DateTime.now().difference(_lastProgress) <
          const Duration(seconds: 2)) {
        return; // 已恢复，作罢。
      }
      _reconnectOrError(channel);
    });
  }

  void _reconnectOrError(TvChannel channel) {
    if (_autoRetries < 5) {
      _autoRetries++;
      _lastRetryAt = DateTime.now();
      unawaited(_open(channel));
    } else {
      setState(() {
        _buffering = false;
        _error = '这个频道播不出来，点重试或换个频道';
      });
    }
  }

  /// 看门狗（每 2 秒）：连接 12 秒无画面、播放停摆 8 秒、
  /// 卡缓冲 12 秒自动重连。用户暂停/停播/已报错时不介入；
  /// 锁屏不影响恢复。位置只要还在推进就永不触发。
  void _tick() {
    if (!mounted ||
        _current == null ||
        _userPaused ||
        _playbackStopped ||
        _error != null) {
      return;
    }
    final now = DateTime.now();
    final noProgress = now.difference(_lastProgress);
    // 稳定播放一阵后重试计数清零。
    final lastRetry = _lastRetryAt;
    if (_autoRetries > 0 &&
        lastRetry != null &&
        now.difference(lastRetry) > const Duration(seconds: 90) &&
        noProgress < const Duration(seconds: 3)) {
      _autoRetries = 0;
    }
    if (!_hasFrames) {
      if (now.difference(_attemptStarted) > const Duration(seconds: 12) &&
          noProgress > const Duration(seconds: 8)) {
        _onPlayerTrouble();
      }
      return;
    }
    if (_playing && !_buffering) {
      if (noProgress > const Duration(seconds: 8)) _onPlayerTrouble();
    } else if (noProgress > const Duration(seconds: 12)) {
      _onPlayerTrouble();
    }
  }


  // ---------------------------------------------------- 播放器功能

  static const _aspectOptions = <(String, String)>[
    ('adapt', '适应屏幕'),
    ('crop', '裁剪全屏'),
    ('stretch', '拉伸全屏'),
    ('4:3', '4:3'),
    ('5:4', '5:4'),
    ('16:9', '16:9'),
    ('21:9', '21:9'),
    ('2.39:1', '2.39:1'),
  ];

  String get _aspectLabel => _aspectOptions
      .firstWhere((o) => o.$1 == _aspect, orElse: () => _aspectOptions.first)
      .$2;

  /// 比例模式 → Video 的 fit + aspectRatio：
  /// 适应=完整显示留黑边，裁剪=铺满裁掉溢出，拉伸=变形铺满，
  /// 固定比例=把画面显示比例强制成该比例（完整显示）。
  (BoxFit, double?) get _videoFit => switch (_aspect) {
    'crop' => (BoxFit.cover, null),
    'stretch' => (BoxFit.fill, null),
    '4:3' => (BoxFit.contain, 4 / 3),
    '5:4' => (BoxFit.contain, 5 / 4),
    '16:9' => (BoxFit.contain, 16 / 9),
    '21:9' => (BoxFit.contain, 21 / 9),
    '2.39:1' => (BoxFit.contain, 2.39),
    _ => (BoxFit.contain, null),
  };

  double get _videoRatio {
    if (_isExo) {
      final size = _exo?.value.size ?? Size.zero;
      return (size.width > 0 && size.height > 0)
          ? size.width / size.height
          : 16 / 9;
    }
    final params = _player.state.videoParams;
    final w = params.dw ?? params.w ?? 0;
    final h = params.dh ?? params.h ?? 0;
    return (w > 0 && h > 0) ? w / h : 16 / 9;
  }

  void _savePrefs() {
    final store = _store;
    if (store == null) return;
    store
      ..playerAspect = _aspect
      ..playerMuted = _muted
      ..playerSoftwareDecode = _softwareDecode
      ..playerKernel = _kernel
      ..playerOsdTitle = _osdTitle
      ..playerOsdSpeed = _osdSpeed
      ..playerOsdTime = _osdTime
      ..playerOsdProgress = _osdProgress
      ..playerNameTagMode = _nameTagMode
      ..savePlayerPrefs();
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(zh(text)), duration: const Duration(seconds: 2)),
      );
  }

  /// 软件解码优先：mpv hwdec=no；关掉恢复 auto-safe 硬解优先。
  /// 开流前设置，切换时重开当前流立即生效。
  Future<void> _applyDecoder() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      await platform.setProperty(
        'hwdec',
        _softwareDecode ? 'no' : 'auto-safe',
        waitForInitialization: true,
      );
      await platform.setProperty('hwdec-codecs', 'all');
    } catch (_) {}
  }

  void _setAspect(String value) {
    setState(() => _aspect = value);
    _savePrefs();
  }

  void _setMuted(bool value) {
    setState(() => _muted = value);
    _savePrefs();
    unawaited(_player.setVolume(value ? 0 : 100));
    final exo = _exo;
    if (exo != null) unawaited(exo.setVolume(value ? 0 : 1));
  }

  void _setSoftwareDecode(bool value) {
    setState(() => _softwareDecode = value);
    _savePrefs();
    if (_isExo) {
      _toast('软件解码优先只对 mpv 内核生效，已记住');
      return;
    }
    final channel = _current;
    if (channel != null) {
      _toast(value ? '已切软件解码，正在重新起播' : '已切硬件解码，正在重新起播');
      unawaited(_open(channel));
    }
  }

  void _setNameTagMode(String mode) {
    setState(() => _nameTagMode = mode);
    _savePrefs();
  }

  static const _nameTagOptions = <(String, String)>[
    ('always', '常显'),
    ('off', '关闭'),
    ('topLeft', '左上'),
    ('topRight', '右上'),
    ('bottomLeft', '左下'),
    ('bottomRight', '右下'),
  ];

  String get _nameTagLabel => _nameTagOptions
      .firstWhere((o) => o.$1 == _nameTagMode, orElse: () => _nameTagOptions.first)
      .$2;

  String get _kernelLabel => _isExo ? 'Media3 / ExoPlayer' : 'mpv';

  String get _osdLabel {
    final parts = [
      if (_osdTitle) '标题',
      if (_osdSpeed) '网速',
      if (_osdTime) '时间',
      if (_osdProgress) '迷你进度条',
    ];
    return parts.isEmpty ? '全关' : parts.join(' · ');
  }

  Future<void> _setFullscreen(bool value) async {
    setState(() => _fullscreen = value);
    if (value) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.immersiveSticky,
      );
    } else {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  void _onPipChanged() {
    if (mounted) setState(() {});
  }

  void _onPipAction(String action) {
    switch (action) {
      case 'play':
        if (!_playing) _togglePlay();
      case 'pause':
        if (_playing) _togglePlay();
      case 'toggle':
        _togglePlay();
    }
  }

  /// 画中画：走全 app 已有的原生 PiP 通道（MainActivity 已支持，
  /// AndroidManifest 已声明 supportsPictureInPicture），
  /// 进小窗后 build 只渲染画面（见 build 顶部）。
  Future<void> _enterPip() async {
    if (_current == null) {
      _toast('先选一个频道再开画中画');
      return;
    }
    if (!_pip.available) {
      _toast('这台设备不支持画中画');
      return;
    }
    _pip.update(
      aspectRatio: _videoRatio,
      playing: _playing,
      hasPrevious: false,
      hasNext: false,
      autoEnter: false,
      iosPlayer: _player,
    );
    await _pip.enter(_videoRatio);
    if (mounted && !_pip.shown) _toast('画中画没开起来，再试一次');
  }

  /// 深色半透明圆角浮层（照截图菜单样式），白字列表。
  Future<void> _showPlayerMenu(Widget Function(StateSetter) builder) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.25),
      builder: (context) => StatefulBuilder(
        builder: (context, setMenuState) => Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.symmetric(horizontal: 36),
          child: Container(
            constraints: BoxConstraints(
              maxWidth: 340,
              maxHeight: MediaQuery.sizeOf(context).height * 0.82,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFF14202E).withValues(alpha: 0.88),
              borderRadius: BorderRadius.circular(20),
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: builder(setMenuState),
            ),
          ),
        ),
      ),
    );
  }

  Widget _menuItem(
    String label, {
    String? subtitle,
    bool selected = false,
    VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    zh(label),
                    style: const TextStyle(color: Colors.white, fontSize: 16),
                  ),
                  if (subtitle != null)
                    Text(
                      zh(subtitle),
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.6),
                        fontSize: 12.5,
                      ),
                    ),
                ],
              ),
            ),
            if (selected)
              const Icon(Icons.check_rounded, color: Colors.white, size: 22),
          ],
        ),
      ),
    );
  }

  Widget _menuSwitch(
    String label,
    bool value,
    ValueChanged<bool> onChanged,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              zh(label),
              style: const TextStyle(color: Colors.white, fontSize: 16),
            ),
          ),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  /// 复选框菜单行（照截图：左文字、右方框，选中打勾）。
  Widget _menuCheck(String label, bool checked, ValueChanged<bool> onChanged) {
    return InkWell(
      onTap: () => onChanged(!checked),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
        child: Row(
          children: [
            Expanded(
              child: Text(
                zh(label),
                style: const TextStyle(color: Colors.white, fontSize: 16),
              ),
            ),
            Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.85),
                  width: 1.6,
                ),
                borderRadius: BorderRadius.circular(3),
              ),
              child: checked
                  ? const Icon(Icons.check_rounded, color: Colors.white, size: 17)
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  /// 带展开箭头的菜单行（截图右侧小菜单：内核/屏显/片名标识 <）。
  Widget _menuExpand(String label, String value, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
        child: Row(
          children: [
            Expanded(
              child: Text(
                zh(label),
                style: const TextStyle(color: Colors.white, fontSize: 16),
              ),
            ),
            Text(
              zh(value),
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.6),
                fontSize: 13.5,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_left_rounded,
              color: Colors.white.withValues(alpha: 0.85),
              size: 22,
            ),
          ],
        ),
      ),
    );
  }

  /// 内核二级菜单：mpv / Media3·ExoPlayer 二选一真切换。
  void _showKernelMenu() {
    unawaited(
      _showPlayerMenu(
        (setMenuState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _menuCheck('mpv', !_isExo, (_) {
              Navigator.of(context).pop();
              _setKernel('mpv');
            }),
            _menuCheck('Media3 / ExoPlayer', _isExo, (_) {
              Navigator.of(context).pop();
              _setKernel('exo');
            }),
          ],
        ),
      ),
    );
  }

  /// 屏显二级菜单：标题/网速/时间/迷你进度条多选。
  void _showOsdMenu() {
    unawaited(
      _showPlayerMenu(
        (setMenuState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _menuCheck('标题', _osdTitle, (value) {
              setState(() => _osdTitle = value);
              _savePrefs();
              setMenuState(() {});
            }),
            _menuCheck('网速', _osdSpeed, (value) {
              setState(() => _osdSpeed = value);
              _savePrefs();
              _restartOsdTimer();
              setMenuState(() {});
            }),
            _menuCheck('时间', _osdTime, (value) {
              setState(() => _osdTime = value);
              _savePrefs();
              _restartOsdTimer();
              setMenuState(() {});
            }),
            _menuCheck('迷你进度条', _osdProgress, (value) {
              setState(() => _osdProgress = value);
              _savePrefs();
              _restartOsdTimer();
              setMenuState(() {});
            }),
          ],
        ),
      ),
    );
  }

  /// 片名标识二级菜单：常显/关闭/左上/右上/左下/右下单选。
  void _showNameTagMenu() {
    unawaited(
      _showPlayerMenu(
        (setMenuState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final option in _nameTagOptions)
              _menuCheck(option.$2, option.$1 == _nameTagMode, (_) {
                _setNameTagMode(option.$1);
                setMenuState(() {});
              }),
          ],
        ),
      ),
    );
  }

  /// 右上 … 菜单（第一张截图）。
  void _showMoreMenu() {
    unawaited(
      _showPlayerMenu(
        (setMenuState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _menuItem(
              '投屏到电视',
              subtitle: _castDevice == null
                  ? null
                  : '正在投屏到 ${_castDevice!.name}',
              onTap: () {
                Navigator.of(context).pop();
                _showCastMenu();
              },
            ),
            _menuItem(
              '播放信息',
              onTap: () {
                Navigator.of(context).pop();
                unawaited(_showPlayInfo());
              },
            ),
            _menuItem(
              '字幕',
              subtitle: _isExo ? 'Media3 内核不可切换' : (_realSubtitleTracks.isEmpty ? '无字幕轨道' : null),
              onTap: () {
                Navigator.of(context).pop();
                _showSubtitleMenu();
              },
            ),
            _menuItem(
              '音轨',
              subtitle: _isExo ? 'Media3 内核不可切换' : (_realAudioTracks.length <= 1 ? '单音轨' : null),
              onTap: () {
                Navigator.of(context).pop();
                _showAudioMenu();
              },
            ),
            _menuItem(
              '画中画',
              onTap: () {
                Navigator.of(context).pop();
                unawaited(_enterPip());
              },
            ),
            _menuItem(
              '播放设置',
              onTap: () {
                Navigator.of(context).pop();
                _showSettingsMenu();
              },
            ),
            _menuSwitch('静音', _muted, (value) {
              _setMuted(value);
              setMenuState(() {});
            }),
            _menuSwitch('软件解码优先', _softwareDecode, (value) {
              Navigator.of(context).pop();
              _setSoftwareDecode(value);
            }),
            _menuExpand('片名标识', _nameTagLabel, () {
              Navigator.of(context).pop();
              _showNameTagMenu();
            }),
          ],
        ),
      ),
    );
  }

  /// 左边比例图标菜单（第二张截图，与 … 菜单分开两个入口）。
  void _showAspectMenu() {
    unawaited(
      _showPlayerMenu(
        (setMenuState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final option in _aspectOptions)
              _menuItem(
                option.$2,
                selected: option.$1 == _aspect,
                onTap: () {
                  _setAspect(option.$1);
                  Navigator.of(context).pop();
                },
              ),
          ],
        ),
      ),
    );
  }

  /// 播放设置：上述设置的集合弹层。
  void _showSettingsMenu() {
    unawaited(
      _showPlayerMenu(
        (setMenuState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _menuExpand('内核', _kernelLabel, () {
              Navigator.of(context).pop();
              _showKernelMenu();
            }),
            _menuExpand('屏显', _osdLabel, () {
              Navigator.of(context).pop();
              _showOsdMenu();
            }),
            _menuExpand('片名标识', _nameTagLabel, () {
              Navigator.of(context).pop();
              _showNameTagMenu();
            }),
            _menuItem(
              '画面比例',
              subtitle: _aspectLabel,
              onTap: () {
                Navigator.of(context).pop();
                _showAspectMenu();
              },
            ),
            _menuSwitch('静音', _muted, (value) {
              _setMuted(value);
              setMenuState(() {});
            }),
            _menuSwitch('软件解码优先', _softwareDecode, (value) {
              Navigator.of(context).pop();
              _setSoftwareDecode(value);
            }),
            _menuItem(
              '投屏到电视',
              subtitle: _castDevice?.name,
              onTap: () {
                Navigator.of(context).pop();
                _showCastMenu();
              },
            ),
            _menuItem(
              '画中画',
              onTap: () {
                Navigator.of(context).pop();
                unawaited(_enterPip());
              },
            ),
          ],
        ),
      ),
    );
  }

  // media_kit 轨道列表最前带 auto/no 两个伪轨道，剔除后才是真轨道。
  List<AudioTrack> get _realAudioTracks {
    final seen = <String>{};
    return [
      for (final track in _player.state.tracks.audio)
        if (track.id != 'auto' && track.id != 'no' && seen.add(track.id))
          track,
    ];
  }

  List<SubtitleTrack> get _realSubtitleTracks {
    final seen = <String>{};
    return [
      for (final track in _player.state.tracks.subtitle)
        if (track.id != 'auto' && track.id != 'no' && seen.add(track.id))
          track,
    ];
  }

  String _trackLabel(String? title, String? language, String fallback) {
    if (title != null && title.trim().isNotEmpty) return title.trim();
    if (language != null && language.trim().isNotEmpty) {
      return language.trim();
    }
    return fallback;
  }

  void _showSubtitleMenu() {
    if (_isExo) {
      _toast('Media3 内核不支持切换字幕，切 mpv 内核可用');
      return;
    }
    final tracks = _realSubtitleTracks;
    final currentId = _player.state.track.subtitle.id;
    unawaited(
      _showPlayerMenu(
        (setMenuState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (tracks.isEmpty)
              _menuItem('无字幕轨道', subtitle: '这个频道没有带字幕'),
            if (tracks.isNotEmpty) ...[
              _menuItem(
                '关闭字幕',
                selected: currentId == 'no',
                onTap: () {
                  unawaited(_player.setSubtitleTrack(SubtitleTrack.no()));
                  Navigator.of(context).pop();
                },
              ),
              for (var i = 0; i < tracks.length; i++)
                _menuItem(
                  _trackLabel(
                    tracks[i].title,
                    tracks[i].language,
                    '字幕 ${i + 1}',
                  ),
                  selected: tracks[i].id == currentId,
                  onTap: () {
                    unawaited(_player.setSubtitleTrack(tracks[i]));
                    Navigator.of(context).pop();
                  },
                ),
            ],
          ],
        ),
      ),
    );
  }

  void _showAudioMenu() {
    if (_isExo) {
      _toast('Media3 内核不支持切换音轨，切 mpv 内核可用');
      return;
    }
    final tracks = _realAudioTracks;
    var currentId = _player.state.track.audio.id;
    if (currentId == 'auto' && tracks.isNotEmpty) {
      currentId = tracks
          .firstWhere((t) => t.isDefault == true, orElse: () => tracks.first)
          .id;
    }
    unawaited(
      _showPlayerMenu(
        (setMenuState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (tracks.isEmpty)
              _menuItem('单音轨', subtitle: '这个频道只有一个音轨'),
            for (var i = 0; i < tracks.length; i++)
              _menuItem(
                _trackLabel(tracks[i].title, tracks[i].language, '音轨 ${i + 1}'),
                subtitle: tracks.length == 1 ? '单音轨' : null,
                selected: tracks[i].id == currentId,
                onTap: () {
                  unawaited(_player.setAudioTrack(tracks[i]));
                  Navigator.of(context).pop();
                },
              ),
          ],
        ),
      ),
    );
  }

  /// 播放信息：真实读播放器状态与 mpv 属性，读不到的写未知。
  Future<void> _showPlayInfo() async {
    final channel = _current;
    final params = _player.state.videoParams;
    var w = params.dw ?? params.w ?? 0;
    var h = params.dh ?? params.h ?? 0;
    if (_isExo) {
      final size = _exo?.value.size ?? Size.zero;
      w = size.width.round();
      h = size.height.round();
    }
    final props = <String, String>{};
    final platform = _player.platform;
    if (platform is NativePlayer) {
      for (final name in [
        'hwdec-current',
        'video-codec',
        'audio-codec',
        'container-fps',
        'video-bitrate',
        'audio-bitrate',
        'cache-speed',
      ]) {
        try {
          props[name] = await platform.getProperty(name);
        } catch (_) {}
      }
    }
    if (!mounted) return;
    String bitrate(String? raw) {
      final value = double.tryParse(raw ?? '') ?? 0;
      if (value <= 0) return '未知';
      return value >= 1000000
          ? '${(value / 1000000).toStringAsFixed(2)} Mbps'
          : '${(value / 1000).round()} kbps';
    }

    final speed = double.tryParse(props['cache-speed'] ?? '') ?? 0;
    final host = channel == null
        ? '未知'
        : (Uri.tryParse(channel.url)?.host ?? '未知');
    final rows = <(String, String)>[
      ('频道', channel?.name ?? '未选择频道'),
      ('分类', channel?.group ?? '未知'),
      ('直播源', _store?.activeSource?.name ?? '未知'),
      ('流地址域名', host.isEmpty ? '未知' : host),
      ('分辨率', (w > 0 && h > 0) ? '$w × $h' : '未知'),
      (
        '帧率',
        (double.tryParse(props['container-fps'] ?? '') ?? 0) > 0
            ? '${double.parse(props['container-fps']!).toStringAsFixed(0)} fps'
            : '未知',
      ),
      ('视频编码', props['video-codec']?.isNotEmpty == true
          ? props['video-codec']!
          : '未知'),
      ('音频编码', props['audio-codec']?.isNotEmpty == true
          ? props['audio-codec']!
          : '未知'),
      ('视频码率', bitrate(props['video-bitrate'])),
      ('音频码率', bitrate(props['audio-bitrate'])),
      (
        '下载速度',
        speed > 0 ? '${(speed / 1024).round()} KB/s' : '未知',
      ),
      (
        '解码方式',
        _isExo
            ? '硬件解码（Media3）'
            : _softwareDecode
            ? '软件解码'
            : '硬件解码${(props['hwdec-current'] ?? '').isNotEmpty && props['hwdec-current'] != 'no' ? '（${props['hwdec-current']}）' : ''}',
      ),
      ('播放内核', _kernelLabel),
      ('画面比例', _aspectLabel),
      ('状态', _error != null ? '播放失败' : (_playing ? '播放中' : '已暂停')),
      ('声音', _muted ? '静音' : '正常'),
      if (_castDevice != null) ('投屏', _castDevice!.name),
    ];
    unawaited(
      _showPlayerMenu(
        (setMenuState) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                zh('播放信息'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              for (final row in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 86,
                        child: Text(
                          zh(row.$1),
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.6),
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          zh(row.$2),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 投屏到电视：复用仓鼠直播的 DLNA（SSDP 搜设备 + SOAP 推送）。
  /// 流带自定义请求头时电视直连可能被 CDN 拒，弹层里明说。
  void _showCastMenu() {
    final channel = _current;
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (context) => _TvCastSheet(
          castUrl: channel?.url,
          title: channel?.name ?? '仓鼠电视',
          hasHeaders: channel?.headers.isNotEmpty ?? false,
          currentDevice: _castDevice,
          onCasted: (device) => setState(() => _castDevice = device),
          onStopped: () => setState(() => _castDevice = null),
        ),
      ),
    );
  }

  void _togglePlay() {
    if (_current == null) return;
    _userPaused = _playing;
    if (_isExo) {
      final exo = _exo;
      if (exo == null) {
        _play(_current!);
      } else if (exo.value.isPlaying) {
        unawaited(exo.pause());
      } else {
        unawaited(exo.play());
      }
    } else {
      unawaited(_player.playOrPause());
    }
    setState(() => _tapIcon = _playing ? Icons.pause_rounded : Icons.play_arrow_rounded);
    _tapIconTimer?.cancel();
    _tapIconTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _tapIcon = null);
    });
  }

  /// 源切换/导入/刷新后：回首页，播该源上次的台（没有就第一个）。
  void _onSourceReady() {
    final store = _store;
    if (store == null) return;
    setState(() {
      _tab = 0;
      _searching = false;
      _query = '';
      _searchController.clear();
    });
    final channel = store.lastChannel ?? store.channels.firstOrNull;
    if (channel != null) {
      _play(channel);
    } else {
      setState(() {
        _current = null;
        _group = null;
      });
      _stopPlayback();
    }
  }

  /// 删源后同步：当前台不在列表里了就切到现源的台，没有源就停播。
  void _onSourcesChanged() {
    final store = _store;
    if (store == null) return;
    final current = _current;
    if (current != null &&
        store.channels.any((c) => c.key == current.key)) {
      return;
    }
    final channel = store.lastChannel ?? store.channels.firstOrNull;
    if (channel != null) {
      _play(channel);
    } else {
      setState(() {
        _current = null;
        _group = null;
        _error = null;
      });
      _stopPlayback();
    }
  }

  void _scrollToCurrent() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _searching) return;
      final channel = _current;
      if (channel == null) return;
      _ensureCache();
      final groupIndex = _groups.indexOf(channel.group);
      if (groupIndex >= 0 && _groupScroll.hasClients) {
        _groupScroll.jumpTo(
          (groupIndex * _groupItemExtent).clamp(
            0,
            _groupScroll.position.maxScrollExtent,
          ),
        );
      }
      final list = _byGroup[channel.group] ?? const [];
      final index = list.indexWhere((c) => c.key == channel.key);
      if (index >= 0 && _channelScroll.hasClients) {
        // 当前台尽量停在列表上部三分之一处。
        final target = index * _channelItemExtent - _channelItemExtent * 2;
        _channelScroll.jumpTo(
          target.clamp(0, _channelScroll.position.maxScrollExtent),
        );
      }
    });
  }

  void _ensureCache() {
    final channels = _store?.channels ?? const <TvChannel>[];
    if (identical(_cachedChannels, channels)) return;
    _cachedChannels = channels;
    _groups = [];
    _byGroup = {};
    _numberOf = {};
    for (final channel in channels) {
      final list = _byGroup.putIfAbsent(channel.group, () {
        _groups.add(channel.group);
        return [];
      });
      list.add(channel);
      _numberOf[channel.key] = list.length;
    }
  }

  // ---------------------------------------------------------- 界面

  @override
  Widget build(BuildContext context) {
    final store = _store;
    if (store == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    _ensureCache();
    // 画中画小窗里只显示画面，不带频道列表。
    if (_pip.shown) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: _playerArea(fullscreen: true, pip: true),
      );
    }
    if (_fullscreen) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) unawaited(_setFullscreen(false));
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: _playerArea(fullscreen: true),
        ),
      );
    }
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _tab != 0) setState(() => _tab = 0);
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              _header(store),
              if (_tab == 0 && _searching) _searchBar(),
              Expanded(
                child: Stack(
                  children: [
                    Offstage(
                      offstage: _tab != 0,
                      child: TickerMode(
                        enabled: _tab == 0,
                        child: _homePage(store),
                      ),
                    ),
                    Offstage(
                      offstage: _tab != 1,
                      child: TickerMode(
                        enabled: _tab == 1,
                        child: _TvImportPage(
                          store: store,
                          onSourceReady: _onSourceReady,
                          onSourcesChanged: _onSourcesChanged,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: _bottomBar(context),
      ),
    );
  }

  Widget _header(TvStore store) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 8, 6),
      child: Row(
        children: [
          // 仓鼠图标只作标识，不可点（返回走系统返回键）。
          ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: Image.asset(
              'assets/cangshu-icon-1024.png',
              width: 34,
              height: 34,
              cacheWidth: 102,
              errorBuilder: (_, _, _) => const Icon(
                Icons.live_tv_rounded,
                size: 30,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            zh('仓鼠电视'),
            style: const TextStyle(
              fontSize: 23,
              fontWeight: FontWeight.w800,
              letterSpacing: 2,
            ),
          ),
          const Spacer(),
          if (_tab == 0 && store.channels.isNotEmpty)
            IconButton(
              icon: Icon(
                _searching ? Icons.search_off_rounded : Icons.search_rounded,
                size: 27,
              ),
              onPressed: () => setState(() {
                _searching = !_searching;
                if (!_searching) {
                  _query = '';
                  _searchController.clear();
                }
              }),
            ),
        ],
      ),
    );
  }

  Widget _searchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
      child: TextField(
        controller: _searchController,
        autofocus: true,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: zh('搜索频道'),
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear_rounded),
                  onPressed: () => setState(() {
                    _query = '';
                    _searchController.clear();
                  }),
                ),
          filled: true,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
        ),
        onChanged: (value) => setState(() => _query = value.trim()),
      ),
    );
  }

  Widget _homePage(TvStore store) {
    if (store.sources.isEmpty) {
      return _emptyGuide(
        title: '还没导入直播源',
        subtitle: '仓鼠电视不带内置源，导入你自己的 M3U/TXT 直播源就能看',
        buttonLabel: '去导入直播源',
      );
    }
    if (store.channels.isEmpty) {
      return _emptyGuide(
        title: '当前直播源没有频道',
        subtitle: '去导入页刷新这个源，或切换到其他直播源',
        buttonLabel: '去直播源导入',
      );
    }
    return Column(
      children: [
        _playerArea(),
        _currentCard(store),
        Expanded(child: _searching && _query.isNotEmpty
            ? _searchResults()
            : _groupAndChannels()),
      ],
    );
  }

  Widget _emptyGuide({
    required String title,
    required String subtitle,
    required String buttonLabel,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: ColoredBox(
            color: Colors.black,
            child: Center(
              child: Icon(
                Icons.live_tv_outlined,
                size: 56,
                color: Colors.white.withValues(alpha: 0.35),
              ),
            ),
          ),
        ),
        Expanded(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    zh(title),
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    zh(subtitle),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: () => setState(() => _tab = 1),
                    icon: const Icon(Icons.download_rounded),
                    label: Text(zh(buttonLabel)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _playerIcon(
    IconData icon,
    String tooltip,
    VoidCallback onPressed,
  ) {
    return IconButton(
      tooltip: zh(tooltip),
      icon: Icon(icon, color: Colors.white, size: 26),
      style: IconButton.styleFrom(
        backgroundColor: Colors.black.withValues(alpha: 0.35),
      ),
      onPressed: onPressed,
    );
  }

  /// ExoPlayer 画面：按同一套比例模式 fit（适应/裁剪/拉伸/固定比例）。
  Widget _exoVideo(BoxFit fit, double? ratio) {
    final exo = _exo;
    if (exo == null || !exo.value.isInitialized) {
      return const ColoredBox(color: Colors.black);
    }
    final size = exo.value.size;
    final videoRatio = ratio ??
        ((size.width > 0 && size.height > 0)
            ? size.width / size.height
            : 16 / 9);
    return FittedBox(
      fit: fit,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(
        width: 1600,
        height: 1600 / videoRatio,
        child: VideoPlayer(exo),
      ),
    );
  }

  Widget _nameTagChip() {
    return Container(
      constraints: const BoxConstraints(maxWidth: 240),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        _current!.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _nameTag() {
    return switch (_nameTagMode) {
      'topLeft' => Positioned(top: 54, left: 10, child: _nameTagChip()),
      'topRight' => Positioned(top: 54, right: 10, child: _nameTagChip()),
      'bottomLeft' =>
        Positioned(bottom: 54, left: 10, child: _nameTagChip()),
      // 右下避开右下角全屏图标（bottom 54 与左下同高）。
      'bottomRight' =>
        Positioned(bottom: 54, right: 10, child: _nameTagChip()),
      _ => Positioned(
        top: 10,
        left: 0,
        right: 0,
        child: Center(child: _nameTagChip()),
      ),
    };
  }

  List<Widget> _osdWidgets() {
    final widgets = <Widget>[];
    if (_osdTitle && _current != null) {
      widgets.add(
        Positioned(
          top: 54,
          left: 0,
          right: 0,
          child: Center(
            child: Text(
              _current!.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.92),
                fontSize: 15,
                fontWeight: FontWeight.w700,
                shadows: const [
                  Shadow(color: Colors.black87, blurRadius: 6),
                ],
              ),
            ),
          ),
        ),
      );
    }
    if (_osdSpeed || _osdTime) {
      widgets.add(
        Positioned(
          top: 54,
          right: 10,
          child: Text(
            [
              if (_osdSpeed) _speedText,
              if (_osdTime) _clockText,
            ].join('  '),
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.92),
              fontSize: 13,
              fontWeight: FontWeight.w600,
              shadows: const [Shadow(color: Colors.black87, blurRadius: 6)],
            ),
          ),
        ),
      );
    }
    if (_osdProgress) {
      double? value;
      if (_isExo) {
        final exo = _exo;
        if (exo != null && exo.value.duration > Duration.zero) {
          value =
              exo.value.position.inMilliseconds /
              exo.value.duration.inMilliseconds;
        }
      } else {
        final duration = _player.state.duration;
        if (duration > Duration.zero) {
          value =
              _player.state.position.inMilliseconds /
              duration.inMilliseconds;
        }
      }
      widgets.add(
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: LinearProgressIndicator(
            value: value?.clamp(0.0, 1.0),
            minHeight: 2.5,
            backgroundColor: Colors.white.withValues(alpha: 0.25),
            valueColor: const AlwaysStoppedAnimation(Colors.white),
          ),
        ),
      );
    }
    return widgets;
  }

  Widget _playerArea({bool fullscreen = false, bool pip = false}) {
    final (fit, ratio) = _videoFit;
    final area = ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_isExo)
            _exoVideo(fit, ratio)
          else
            Video(
              controller: _videoController,
              controls: NoVideoControls,
              fill: Colors.black,
              fit: fit,
              aspectRatio: ratio,
              pauseUponEnteringBackgroundMode: false,
            ),
          if (!pip)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              // 锁屏时点画面不暂停也不唤出控制。
              onTap: _locked ? null : _togglePlay,
            ),
          if (_buffering && _error == null)
            const Center(
              child: CircularProgressIndicator(color: Colors.white),
            ),
          if (_tapIcon != null && !pip && !_locked)
            Center(
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  shape: BoxShape.circle,
                ),
                child: Icon(_tapIcon, size: 40, color: Colors.white),
              ),
            ),
          if (_error != null && !pip)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.signal_wifi_off_rounded,
                      size: 40,
                      color: Colors.white70,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      zh(_error!),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70),
                    ),
                    if (!_locked) ...[
                      const SizedBox(height: 14),
                      FilledButton(
                        onPressed: () {
                          final channel = _current;
                          if (channel != null) _play(channel);
                        },
                        child: Text(zh('重试')),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          // 片名标识：常显=顶部居中一直显示；左上/右上/左下/右下=对应角落；
          // 关闭=不显示。播放设置「片名标识」里选。
          if (_nameTagMode != 'off' && _current != null && !pip)
            _nameTag(),
          // 屏显：标题（左上台名）/ 网速+时间（右上）/ 迷你进度条（底部）。
          if (!pip) ..._osdWidgets(),
          if (!pip) ...[
            // 最左中间锁屏：锁定后只留这个按钮，再点解锁恢复全部控制。
            // 画中画入口在 … 功能菜单里，播放器左上不再单独放图标。
            Positioned(
              left: 6,
              top: 0,
              bottom: 0,
              child: Center(
                child: _playerIcon(
                  _locked
                      ? Icons.lock_rounded
                      : Icons.lock_open_rounded,
                  _locked ? '解锁' : '锁屏',
                  () => setState(() => _locked = !_locked),
                ),
              ),
            ),
            if (!_locked) ...[
            // 右上比例图标（单独入口）+ … 菜单；左下播放/暂停；右下全屏。
            Positioned(
              top: 6,
              right: 6,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _playerIcon(
                    Icons.aspect_ratio_rounded,
                    '画面比例',
                    _showAspectMenu,
                  ),
                  const SizedBox(width: 6),
                  _playerIcon(
                    Icons.more_horiz_rounded,
                    '播放器菜单',
                    _showMoreMenu,
                  ),
                ],
              ),
            ),
            Positioned(
              bottom: 6,
              left: 6,
              child: _playerIcon(
                _playing
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                _playing ? '暂停' : '播放',
                _togglePlay,
              ),
            ),
            Positioned(
              bottom: 6,
              right: 6,
              child: _playerIcon(
                fullscreen
                    ? Icons.fullscreen_exit_rounded
                    : Icons.fullscreen_rounded,
                fullscreen ? '退出全屏' : '横屏全屏',
                () => unawaited(_setFullscreen(!fullscreen)),
              ),
            ),
            if (_castDevice != null)
              Positioned(
                bottom: 14,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      zh('正在投屏到 ${_castDevice!.name}'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
    return fullscreen
        ? SizedBox.expand(child: area)
        : AspectRatio(aspectRatio: 16 / 9, child: area);
  }

  Widget _currentCard(TvStore store) {
    final scheme = Theme.of(context).colorScheme;
    final channel = _current;
    final guide = store.guide;
    final current = channel == null ? null : guide?.currentFor(channel);
    final next = channel == null ? null : guide?.nextFor(channel);
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          _channelLogo(channel, size: 46),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  channel?.name ?? zh('未选择频道'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  current == null
                      ? zh(store.epgLoading ? '正在拉取节目单…' : '暂无节目信息')
                      : '${_hhmm(current.start)}–${_hhmm(current.stop)}  ${current.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (next != null)
                  Text(
                    zh('接下来 ${_hhmm(next.start)}  ${next.title}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.calendar_month_outlined, size: 28),
            tooltip: zh('节目预告'),
            onPressed: channel == null
                ? null
                : () => _showProgrammeSheet(store, channel),
          ),
        ],
      ),
    );
  }

  Widget _channelLogo(TvChannel? channel, {required double size}) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(
        Icons.smart_display_outlined,
        size: size * 0.58,
        color: scheme.onSurfaceVariant,
      ),
    );
    final logo = channel?.logo ?? '';
    if (logo.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.network(
        logo,
        width: size,
        height: size,
        fit: BoxFit.contain,
        cacheWidth: (size * 3).round(),
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }

  Widget _groupAndChannels() {
    final group = _group != null && _byGroup.containsKey(_group)
        ? _group!
        : (_groups.firstOrNull ?? '');
    final list = _byGroup[group] ?? const <TvChannel>[];
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 118,
            child: ListView.builder(
              controller: _groupScroll,
              itemExtent: _groupItemExtent,
              itemCount: _groups.length,
              itemBuilder: (context, index) {
                final name = _groups[index];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _groupTile(name, selected: name == group),
                );
              },
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ListView.builder(
              controller: _channelScroll,
              itemExtent: _channelItemExtent,
              itemCount: list.length,
              itemBuilder: (context, index) =>
                  _channelTile(list[index], index + 1),
            ),
          ),
        ],
      ),
    );
  }

  Widget _groupTile(String name, {required bool selected}) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? scheme.primaryContainer
          : scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () {
          setState(() => _group = name);
          if (_channelScroll.hasClients) _channelScroll.jumpTo(0);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected
                    ? scheme.onPrimaryContainer
                    : scheme.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _channelTile(TvChannel channel, int number, {bool showGroup = false}) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _current?.key == channel.key;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _play(channel),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Text(
                  number.toString().padLeft(3, '0'),
                  style: TextStyle(
                    fontSize: 14,
                    color: selected
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        channel.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected
                              ? scheme.onPrimaryContainer
                              : scheme.onSurface,
                        ),
                      ),
                      if (showGroup)
                        Text(
                          channel.group,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (selected && _playing)
                  Icon(
                    Icons.graphic_eq_rounded,
                    size: 20,
                    color: scheme.onPrimaryContainer,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _searchResults() {
    final query = _query.toLowerCase();
    final results = (_store?.channels ?? const <TvChannel>[])
        .where(
          (c) =>
              c.name.toLowerCase().contains(query) ||
              c.group.toLowerCase().contains(query),
        )
        .toList();
    if (results.isEmpty) {
      return Center(
        child: Text(
          zh('没找到这个频道'),
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
      itemExtent: _channelItemExtent,
      itemCount: results.length,
      itemBuilder: (context, index) {
        final channel = results[index];
        return _channelTile(
          channel,
          _numberOf[channel.key] ?? index + 1,
          showGroup: true,
        );
      },
    );
  }

  Widget _bottomBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = <(IconData, IconData, String)>[
      (Icons.live_tv_outlined, Icons.live_tv_rounded, '直播源切换'),
      (Icons.download_outlined, Icons.download_rounded, '直播源导入'),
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
                  // 「直播源切换」不切整页：回播放首页并弹出选源弹层；
                  // 「直播源导入」才切到导入页。
                  onTap: i == 0
                      ? () {
                          if (_tab != 0) setState(() => _tab = 0);
                          _showSourceSheet();
                        }
                      : () => setState(() => _tab = i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _tab == i ? items[i].$2 : items[i].$1,
                          size: 25,
                          color: _tab == i
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          zh(items[i].$3),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: _tab == i
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: _tab == i
                                ? scheme.primary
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

  // ---------------------------------------------------------- 选直播源弹层

  /// 点底部「直播源切换」：底部弹层选源（照 hao 截图），
  /// 点卡片切源并关弹层；齿轮在弹层里进管理（刷新/删除）。
  void _showSourceSheet() {
    final store = _store;
    if (store == null) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetContext) => _TvSourceSheet(
        store: store,
        onPick: _pickSource,
        onGoImport: () {
          if (mounted) setState(() => _tab = 1);
        },
        onSourceReady: _onSourceReady,
        onSourcesChanged: _onSourcesChanged,
      ),
    );
  }

  /// 弹层里点了某个源：切过去播它的台；点的就是当前源则什么都不做
  /// （弹层已关，播放不打断）。
  Future<void> _pickSource(TvSource source) async {
    final store = _store;
    if (store == null || source.id == store.activeSourceId) return;
    try {
      await store.setActive(source.id);
      if (mounted) _onSourceReady();
    } catch (e) {
      if (mounted) _toast(context, '切换直播源失败：$e');
    }
  }

  // ---------------------------------------------------------- 节目预告

  void _showProgrammeSheet(TvStore store, TvChannel channel) {
    unawaited(store.ensureEpg());
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final scheme = Theme.of(context).colorScheme;
            final programmes = store.guide?.programmesFor(channel) ?? const [];
            return SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.72,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${channel.name} · ${zh('节目预告')}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => Navigator.of(sheetContext).pop(),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: programmes.isEmpty
                        ? _programmeEmpty(store, scheme)
                        : _programmeList(programmes, scheme),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _programmeEmpty(TvStore store, ColorScheme scheme) {
    final source = store.activeSource;
    final String message;
    if (store.epgLoading) {
      message = '正在拉取节目单…';
    } else if (source == null || source.epgUrl.isEmpty) {
      message = '这个直播源没有提供节目单（EPG）';
    } else if (store.epgError != null) {
      message = '节目单拉取失败：${store.epgError}';
    } else {
      message = '暂无节目信息';
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (store.epgLoading) ...[
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
            ],
            Text(
              zh(message),
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            if (!store.epgLoading &&
                source != null &&
                source.epgUrl.isNotEmpty) ...[
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => unawaited(store.ensureEpg(force: true)),
                child: Text(zh('重新拉取节目单')),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _programmeList(List<EpgProgramme> programmes, ColorScheme scheme) {
    final now = DateTime.now();
    // 预先算滚动位置，让正在播的那档一打开就在眼前。
    var offset = 0.0;
    String? lastDay;
    for (final programme in programmes) {
      final day = _dayLabel(programme.start, now);
      if (day != lastDay) {
        offset += 38;
        lastDay = day;
      }
      if (programme.isOnAt(now) || programme.start.isAfter(now)) break;
      offset += 58;
    }
    final children = <Widget>[];
    lastDay = null;
    for (final programme in programmes) {
      final day = _dayLabel(programme.start, now);
      if (day != lastDay) {
        lastDay = day;
        children.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
            child: Text(
              zh(day),
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: scheme.primary,
              ),
            ),
          ),
        );
      }
      final onAir = programme.isOnAt(now);
      final past = !programme.stop.isAfter(now);
      children.add(
        Container(
          height: 58,
          margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: onAir ? scheme.primaryContainer : null,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Text(
                '${_hhmm(programme.start)}–${_hhmm(programme.stop)}',
                style: TextStyle(
                  fontSize: 13,
                  color: past && !onAir
                      ? scheme.onSurfaceVariant.withValues(alpha: 0.6)
                      : scheme.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      programme.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight:
                            onAir ? FontWeight.w700 : FontWeight.w500,
                        color: past && !onAir
                            ? scheme.onSurface.withValues(alpha: 0.45)
                            : scheme.onSurface,
                      ),
                    ),
                    if (programme.desc.isNotEmpty)
                      Text(
                        programme.desc,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              if (onAir)
                Text(
                  zh('正在播'),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return ListView(
      controller: ScrollController(
        initialScrollOffset: (offset - 80).clamp(0, double.infinity),
      ),
      padding: const EdgeInsets.only(bottom: 20),
      children: children,
    );
  }
}

String _hhmm(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

String _dayLabel(DateTime time, DateTime now) {
  final day = DateTime(time.year, time.month, time.day);
  final today = DateTime(now.year, now.month, now.day);
  final diff = day.difference(today).inDays;
  return switch (diff) {
    0 => '今天',
    1 => '明天',
    2 => '后天',
    _ => '${time.month}月${time.day}日',
  };
}

void _toast(BuildContext context, String text) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(zh(text))),
  );
}

/// 「选择直播源」底部弹层（照 hao 截图）：标题居中、右上齿轮、
/// 搜索框实时过滤、双列卡片网格（选中灰底 + 右下对勾），
/// 点卡片切源并关闭。齿轮切到弹层内的源管理（刷新/删除/去导入），
/// 左上返回箭头回选源，不留死按钮。

/// 电视投屏弹层：复用仓鼠直播 DLNA 搜设备/推送/结束。
class _TvCastSheet extends StatefulWidget {
  const _TvCastSheet({
    required this.castUrl,
    required this.title,
    required this.hasHeaders,
    required this.currentDevice,
    required this.onCasted,
    required this.onStopped,
  });

  final String? castUrl;
  final String title;
  final bool hasHeaders;
  final DlnaDevice? currentDevice;
  final ValueChanged<DlnaDevice> onCasted;
  final VoidCallback onStopped;

  @override
  State<_TvCastSheet> createState() => _TvCastSheetState();
}

class _TvCastSheetState extends State<_TvCastSheet> {
  var _searching = false;
  var _searched = false;
  List<DlnaDevice> _devices = const [];
  DlnaDevice? _casting;
  DlnaDevice? _busy;
  String? _message;
  var _messageIsError = false;

  @override
  void initState() {
    super.initState();
    _casting = widget.currentDevice;
    if (widget.castUrl != null && _casting == null) {
      unawaited(_search());
    }
  }

  Future<void> _search() async {
    setState(() {
      _searching = true;
      _message = null;
    });
    final devices = await LiveDlna.discover();
    if (!mounted) return;
    setState(() {
      _searching = false;
      _searched = true;
      _devices = devices;
    });
  }

  Future<void> _cast(DlnaDevice device) async {
    final url = widget.castUrl;
    if (url == null || _busy != null) return;
    setState(() {
      _busy = device;
      _message = null;
    });
    try {
      await LiveDlna.cast(device, url: url, title: widget.title);
      if (!mounted) return;
      setState(() {
        _casting = device;
        _message = '已投放到 ${device.name}，换台会自动跟过去';
        _messageIsError = false;
      });
      widget.onCasted(device);
    } on DlnaException catch (e) {
      if (!mounted) return;
      setState(() {
        _message = e.message;
        _messageIsError = true;
      });
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _stop() async {
    final device = _casting;
    if (device == null || _busy != null) return;
    setState(() => _busy = device);
    try {
      await LiveDlna.stop(device);
      if (!mounted) return;
      setState(() {
        _casting = null;
        _message = '已结束投屏';
        _messageIsError = false;
      });
      widget.onStopped();
    } on DlnaException catch (e) {
      if (!mounted) return;
      setState(() {
        _message = e.message;
        _messageIsError = true;
      });
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              zh('投屏到电视'),
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            if (widget.castUrl == null)
              Text(
                zh('先选一个正在播的频道再投屏'),
                style: TextStyle(color: scheme.onSurfaceVariant),
              )
            else if (_casting != null) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.cast_connected_rounded),
                title: Text(zh('正在投屏到 ${_casting!.name}')),
                subtitle: Text(zh(widget.title)),
                trailing: _busy != null
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : TextButton(
                        onPressed: _stop,
                        child: Text(zh('结束投屏')),
                      ),
              ),
            ] else ...[
              if (_searching)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 18),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      SizedBox(width: 12),
                      Text(zh('正在搜索电视…')),
                    ],
                  ),
                ),
              if (!_searching && _searched && _devices.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    zh('没搜到电视，确认电视和手机在同一个 Wi-Fi，'
                        '且电视开了 DLNA/投屏功能'),
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
              for (final device in _devices)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.tv_rounded),
                  title: Text(device.name),
                  subtitle: Text(device.controlUrl.host),
                  trailing: _busy == device
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : null,
                  onTap: _busy == null ? () => _cast(device) : null,
                ),
              const SizedBox(height: 6),
              OutlinedButton.icon(
                onPressed: _searching ? null : _search,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(zh('重新搜索')),
              ),
              if (widget.hasHeaders)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    zh('这个频道带自定义请求头，电视直连可能被拒，'
                        '投过去黑屏就换个频道试'),
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 12.5,
                    ),
                  ),
                ),
            ],
            if (_message != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  zh(_message!),
                  style: TextStyle(
                    color: _messageIsError ? scheme.error : scheme.primary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TvSourceSheet extends StatefulWidget {
  const _TvSourceSheet({
    required this.store,
    required this.onPick,
    required this.onGoImport,
    required this.onSourceReady,
    required this.onSourcesChanged,
  });

  final TvStore store;

  /// 点了源卡片（弹层先关，再由首页切源播放）。
  final Future<void> Function(TvSource source) onPick;

  /// 去直播源导入页签（弹层先关）。
  final VoidCallback onGoImport;

  /// 管理里刷新成功后回首页播放。
  final VoidCallback onSourceReady;

  /// 管理里删源后让首页同步当前频道。
  final VoidCallback onSourcesChanged;

  @override
  State<_TvSourceSheet> createState() => _TvSourceSheetState();
}

class _TvSourceSheetState extends State<_TvSourceSheet> {
  final _searchController = TextEditingController();
  var _query = '';
  var _managing = false;
  String? _busyId;

  TvStore get store => widget.store;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        // 搜索键盘弹起时按剩余高度缩，避免弹层溢出屏幕。
        final available = MediaQuery.sizeOf(context).height -
            MediaQuery.viewInsetsOf(context).bottom;
        return SizedBox(
          height: available * 0.82,
          child: Column(
            children: [
              _titleRow(scheme),
              if (!_managing) _searchField(scheme),
              Expanded(
                child: _managing ? _manageList(scheme) : _sourceGrid(scheme),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _titleRow(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Text(
            zh(_managing ? '直播源管理' : '选择直播源'),
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
          ),
          Row(
            children: [
              if (_managing)
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, size: 26),
                  tooltip: zh('返回选择直播源'),
                  onPressed: () => setState(() => _managing = false),
                ),
              const Spacer(),
              if (!_managing)
                IconButton(
                  icon: const Icon(Icons.settings_outlined, size: 27),
                  tooltip: zh('直播源管理'),
                  onPressed: () => setState(() => _managing = true),
                )
              else
                IconButton(
                  icon: const Icon(Icons.add_rounded, size: 27),
                  tooltip: zh('导入直播源'),
                  onPressed: () {
                    Navigator.of(context).pop();
                    widget.onGoImport();
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _searchField(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
      child: TextField(
        controller: _searchController,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: zh('搜索 直播源'),
          prefixIcon: const Icon(Icons.search_rounded, size: 26),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear_rounded),
                  onPressed: () => setState(() {
                    _query = '';
                    _searchController.clear();
                  }),
                ),
          filled: true,
          fillColor: scheme.surfaceContainerHighest,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide.none,
          ),
          contentPadding: const EdgeInsets.symmetric(vertical: 14),
        ),
        onChanged: (value) => setState(() => _query = value.trim()),
      ),
    );
  }

  Widget _sourceGrid(ColorScheme scheme) {
    if (store.sources.isEmpty) {
      return _sheetEmpty(
        scheme,
        '还没有直播源',
        '仓鼠电视不带内置源，先导入你自己的 M3U/TXT 直播源',
        showImportButton: true,
      );
    }
    final query = _query.toLowerCase();
    final sources = query.isEmpty
        ? store.sources
        : store.sources
              .where((s) => s.name.toLowerCase().contains(query))
              .toList();
    if (sources.isEmpty) {
      return _sheetEmpty(scheme, '没找到这个直播源', '换个关键词试试');
    }
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(
        18,
        0,
        18,
        18 + MediaQuery.paddingOf(context).bottom,
      ),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 12,
        mainAxisSpacing: 12,
        mainAxisExtent: 92,
      ),
      itemCount: sources.length,
      itemBuilder: (context, index) => _sourceCard(scheme, sources[index]),
    );
  }

  Widget _sourceCard(ColorScheme scheme, TvSource source) {
    final selected = source.id == store.activeSourceId;
    final dark = scheme.brightness == Brightness.dark;
    // 照截图：未选近白底细边框，选中整卡灰底、右下对勾。
    final fill = selected
        ? (dark ? const Color(0xFF4D4D4D) : const Color(0xFFDBDBDB))
        : (dark ? const Color(0xFF2B2B2B) : const Color(0xFFF8F8F8));
    final border = dark ? const Color(0xFF3D3D3D) : const Color(0xFFE2E2E2);
    return Material(
      color: fill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          Navigator.of(context).pop();
          unawaited(widget.onPick(source));
        },
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Align(
                alignment: Alignment.topLeft,
                child: Text(
                  source.name,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 16.5, height: 1.35),
                ),
              ),
            ),
            if (selected)
              const Positioned(
                right: 10,
                bottom: 8,
                child: Icon(Icons.check_rounded, size: 24),
              ),
          ],
        ),
      ),
    );
  }

  Widget _sheetEmpty(
    ColorScheme scheme,
    String title,
    String subtitle, {
    bool showImportButton = false,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              zh(title),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              zh(subtitle),
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            if (showImportButton) ...[
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: () {
                  Navigator.of(context).pop();
                  widget.onGoImport();
                },
                icon: const Icon(Icons.download_rounded),
                label: Text(zh('去导入直播源')),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------- 源管理

  Widget _manageList(ColorScheme scheme) {
    if (store.sources.isEmpty) {
      return _sheetEmpty(
        scheme,
        '还没有直播源',
        '先导入你自己的 M3U/TXT 直播源',
        showImportButton: true,
      );
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(
        18,
        2,
        18,
        18 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        for (final source in store.sources) _manageRow(scheme, source),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          onPressed: () {
            Navigator.of(context).pop();
            widget.onGoImport();
          },
          icon: const Icon(Icons.download_rounded),
          label: Text(zh('去直播源导入')),
        ),
      ],
    );
  }

  Widget _manageRow(ColorScheme scheme, TvSource source) {
    final active = source.id == store.activeSourceId;
    final busy = _busyId == source.id;
    final subtitle = [
      source.fromFile ? zh('本地文件') : source.url,
      zh('${source.channelCount} 个频道'),
      if (active) zh('使用中'),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Icon(
              Icons.live_tv_rounded,
              size: 27,
              color: active ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    source.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (!source.fromFile)
              IconButton(
                icon: busy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
                tooltip: zh('刷新这个源'),
                onPressed: _busyId == null
                    ? () => unawaited(_refresh(source))
                    : null,
              ),
            IconButton(
              icon: const Icon(Icons.delete_outline_rounded),
              tooltip: zh('删除'),
              onPressed: _busyId == null
                  ? () => unawaited(_delete(source))
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _refresh(TvSource source) async {
    setState(() => _busyId = source.id);
    try {
      final refreshed = await store.refreshSource(source);
      if (!mounted) return;
      _toast(context, '已刷新「${refreshed.name}」，共 ${refreshed.channelCount} 个频道');
      Navigator.of(context).pop();
      widget.onSourceReady();
    } catch (e) {
      if (mounted) _toast(context, '刷新失败：$e');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _delete(TvSource source) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh('删除直播源')),
        content: Text(zh('确定删除「${source.name}」吗？它的频道和节目单缓存会一起删掉。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(zh('删除')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busyId = source.id);
    try {
      await store.removeSource(source.id);
      if (!mounted) return;
      _toast(context, '已删除「${source.name}」');
      widget.onSourcesChanged();
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }
}

/// 直播源导入页签：地址/文件导入、源列表切换/刷新/删除。
class _TvImportPage extends StatefulWidget {
  const _TvImportPage({
    required this.store,
    required this.onSourceReady,
    required this.onSourcesChanged,
  });

  final TvStore store;

  /// 导入/切换/刷新成功后回首页播放。
  final VoidCallback onSourceReady;

  /// 删除源后让首页同步当前频道。
  final VoidCallback onSourcesChanged;

  @override
  State<_TvImportPage> createState() => _TvImportPageState();
}

class _TvImportPageState extends State<_TvImportPage> {
  final _nameController = TextEditingController();
  final _urlController = TextEditingController();
  var _busy = false;

  TvStore get store => widget.store;

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) _toast(context, '导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFromUrl() async {
    final url = _urlController.text.trim();
    if (url.isEmpty) {
      _toast(context, '先填直播源地址');
      return;
    }
    await _run(() async {
      final summary = await store.addFromUrl(
        name: _nameController.text,
        url: url,
      );
      if (!mounted) return;
      _urlController.clear();
      _nameController.clear();
      _toast(
        context,
        summary.sources.length == 1
            ? '已导入「${summary.sources.first.name}」，共 ${summary.channelCount} 个频道'
            : '已导入 ${summary.sources.length} 个直播源，共 ${summary.channelCount} 个频道'
                  '${summary.failed > 0 ? '，${summary.failed} 个失败' : ''}',
      );
      widget.onSourceReady();
    });
  }

  Future<void> _importFromFiles() async {
    final List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['m3u', 'm3u8', 'txt', 'json'],
      );
    } catch (error) {
      if (mounted) _toast(context, '导入失败：$error');
      return;
    }
    if (files.isEmpty || !mounted) return;
    await _run(() async {
      var added = 0;
      var failed = 0;
      for (final file in files) {
        try {
          if (((await file.length()) ?? 0) > 32 * 1024 * 1024) {
            failed++;
            continue;
          }
          final bytes = file.path != null
              ? await File(file.path!).readAsBytes()
              : await file.readAsBytes();
          final name = file.name.replaceAll(
            RegExp(r'\.(m3u8?|txt|json)$', caseSensitive: false),
            '',
          );
          final summary = await store.addFromBytes(name: name, bytes: bytes);
          added += summary.sources.length;
          failed += summary.failed;
        } catch (_) {
          failed++;
        }
      }
      if (!mounted) return;
      if (added > 0) {
        _toast(
          context,
          failed > 0 ? '已导入 $added 个直播源，$failed 个失败' : '已导入 $added 个直播源',
        );
        widget.onSourceReady();
      } else {
        _toast(context, '导入失败，没解析到频道，确认是 M3U/TXT/JSON 直播源');
      }
    });
  }

  Future<void> _switchTo(TvSource source) async {
    if (source.id == store.activeSourceId) {
      widget.onSourceReady();
      return;
    }
    await _run(() async {
      await store.setActive(source.id);
      if (mounted) widget.onSourceReady();
    });
  }

  Future<void> _refresh(TvSource source) async {
    await _run(() async {
      final refreshed = await store.refreshSource(source);
      if (!mounted) return;
      _toast(context, '已刷新「${refreshed.name}」，共 ${refreshed.channelCount} 个频道');
      widget.onSourceReady();
    });
  }

  Future<void> _delete(TvSource source) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh('删除直播源')),
        content: Text(zh('确定删除「${source.name}」吗？它的频道和节目单缓存会一起删掉。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(zh('删除')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await store.removeSource(source.id);
    if (!mounted) return;
    _toast(context, '已删除「${source.name}」');
    widget.onSourcesChanged();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return ListView(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
          children: [
            _addCard(scheme),
            const SizedBox(height: 18),
            Text(
              zh('已导入的直播源'),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              zh('点一个源就切换过去播放；仓鼠电视不带内置源，源只存在这台手机上'),
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            if (store.sources.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: Center(
                  child: Text(
                    zh('还没有直播源，在上面导入一个吧'),
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
              )
            else
              for (final source in store.sources) _sourceCard(scheme, source),
          ],
        );
      },
    );
  }

  Widget _addCard(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            zh('添加直播源'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            zh('支持 M3U、TXT（分类,#genre# + 台名,地址）和 JSON（多源一起导入），无扩展名地址按内容识别'),
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _nameController,
            decoration: InputDecoration(
              labelText: zh('名称（可不填）'),
              filled: true,
              fillColor: scheme.surface,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _urlController,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: zh('直播源地址'),
              hintText: 'https://…/playlist.m3u',
              filled: true,
              fillColor: scheme.surface,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _importFromUrl,
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.link_rounded),
                  label: Text(zh(_busy ? '导入中…' : '按地址导入')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _importFromFiles,
                  icon: const Icon(Icons.folder_open_rounded),
                  label: Text(zh('从文件导入')),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sourceCard(ColorScheme scheme, TvSource source) {
    final active = source.id == store.activeSourceId;
    final updated = DateTime.fromMillisecondsSinceEpoch(source.updatedAt);
    final subtitle = [
      source.fromFile ? zh('本地文件') : source.url,
      zh('${source.channelCount} 个频道'),
      zh(source.epgUrl.isEmpty ? '无节目单' : '带节目单'),
      '${updated.month.toString().padLeft(2, '0')}-${updated.day.toString().padLeft(2, '0')} ${_hhmm(updated)}',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: active
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _busy ? null : () => unawaited(_switchTo(source)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
            child: Row(
              children: [
                Icon(
                  Icons.live_tv_rounded,
                  size: 28,
                  color: active
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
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
                              source.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: active
                                    ? scheme.onPrimaryContainer
                                    : scheme.onSurface,
                              ),
                            ),
                          ),
                          if (active) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                zh('使用中'),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onPrimary,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: active
                              ? scheme.onPrimaryContainer
                                  .withValues(alpha: 0.75)
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!source.fromFile)
                  IconButton(
                    icon: const Icon(Icons.refresh_rounded),
                    tooltip: zh('刷新这个源'),
                    onPressed: _busy ? null : () => unawaited(_refresh(source)),
                  ),
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded),
                  tooltip: zh('删除'),
                  onPressed: _busy ? null : () => unawaited(_delete(source)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

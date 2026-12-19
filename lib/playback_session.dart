import 'dart:async';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'core_bridge.dart';
import 'danmaku_controller.dart';
import 'danmaku_style.dart';
import 'diary_service.dart';
import 'follow_state.dart';
import 'local_store.dart';
import 'media_controls.dart';
import 'models.dart';
import 'playback_kernel.dart';
import 'playback_loader.dart';
import 'playback_preferences.dart';
import 'playback_preloader.dart';
import 'playback_recovery.dart';
import 'zh_script.dart';

const _swapChromaSource = '''
//!HOOK NATIVE
//!BIND HOOKED
//!DESC swap chroma
vec4 hook() {
    return HOOKED_tex(HOOKED_pos).xzyw;
}
''';

Future<String> _swapChromaShader() async {
  final directory = await getApplicationSupportDirectory();
  final file = File('${directory.path}/swap_chroma.glsl');
  await file.writeAsString(_swapChromaSource);
  return file.path;
}

Size? videoDisplaySize(VideoParams parameters) {
  final width = (parameters.dw ?? 0) > 0 ? parameters.dw! : parameters.w ?? 0;
  final height = (parameters.dh ?? 0) > 0 ? parameters.dh! : parameters.h ?? 0;
  if (width <= 0 || height <= 0) return null;
  final rotation = (parameters.rotate ?? 0) % 180;
  return rotation == 90
      ? Size(height.toDouble(), width.toDouble())
      : Size(width.toDouble(), height.toDouble());
}

bool audioOnly(Tracks tracks) {
  bool real(String id) => id != 'auto' && id != 'no';
  return tracks.audio.any((track) => real(track.id)) &&
      !tracks.video.any(
        (track) =>
            real(track.id) && track.albumart != true && track.image != true,
      );
}

final _diagnosticAddress = RegExp(r'[a-z]+://\S+', caseSensitive: false);

String _diagnostic(Object error) {
  final text = error.toString().replaceAll(_diagnosticAddress, '[地址]');
  return text.length > 300 ? text.substring(0, 300) : text;
}

String _diagnosticPlaybackTarget(String? address) {
  if (address == null || address.isEmpty) return 'unknown';
  final uri = Uri.tryParse(address);
  if (uri == null) return 'unknown';
  if (uri.scheme == 'file') return 'local_file';
  if (!const {'http', 'https', 'tcp', 'tls'}.contains(uri.scheme)) {
    return 'unknown';
  }
  final host = uri.host;
  if (host.isEmpty) return 'unknown';
  if (host.toLowerCase() == 'localhost' ||
      InternetAddress.tryParse(host)?.isLoopback == true) {
    return 'loopback port=${uri.port}';
  }
  return 'remote';
}

class PlaybackSession extends ChangeNotifier {
  PlaybackSession({
    required this.repository,
    required this.store,
    required this.detail,
    required this._player,
    this._standby,
    required int index,
    double position = 0,
    bool autoplay = true,
    @visibleForTesting Map<PlaybackKernel, PlaybackKernelHandle>? nativeHandles,
  }) : _engaged = autoplay,
       _index = index,
       _epoch = store.profileEpoch {
    final preferences = store.playbackPreferences;
    _speed = preferences.speed;
    _quality = preferences.quality;
    _danmakuEnabled = preferences.danmaku;
    _videoFit = preferences.videoFit;
    _unmutedVolume = store.playerVolume.clamp(1.0, 100.0);
    _volume = _unmutedVolume;
    unawaited(_player.setVolume(_unmutedVolume));
    _loader = PlaybackLoader(repository);
    _preloader = PlaybackPreloader(repository)..addListener(_prime);
    danmaku = DanmakuController(repository)
      ..setEnabled(_danmakuEnabled)
      ..setMergeWindow(preferences.danmakuMerge)
      ..setBlockedWords(preferences.danmakuWords);
    store.addListener(_accessChanged);
    store.addListener(_syncDanmakuOptions);
    store.addListener(_syncMedia);
    // 原生內核 handle 按平台申報建立（iOS/macOS AVPlayer、Android
    // ExoPlayer），訂閱跟 session 一世，_bind（mpv standby swap）
    // 唔可以掂佢哋，dispose 先一齊釋放。
    for (final kernel in availablePlaybackKernels()) {
      final PlaybackKernelHandle? handle =
          nativeHandles?[kernel] ??
          switch (kernel) {
            PlaybackKernel.avplayer => AvPlayerKernelHandle(),
            PlaybackKernel.exoplayer => ExoPlayerKernelHandle(),
            PlaybackKernel.mpv => null,
          };
      if (handle == null) continue;
      _nativeHandles[kernel] = handle;
      _nativeSubscriptions.addAll([
        handle.stream.listen((state) => _nativeStateChanged(kernel, state)),
        handle.errors.listen((error) {
          if (_kernelKind == kernel) _kernelError(error);
        }),
      ]);
    }
    _bind();
    _saveTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => saveProgress(quiet: true),
    );
    _healthTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_closed || !_acceptErrors || _loading || _error != null) return;
      if (_health.stalled(
        position: kernelState.position,
        // 原生核 buffering 時 playing=false；唔包埋 buffering 嘅話
        // 中途卡 buffering 永遠唔觸發停滯恢復（mpv playing 唔會咁）。
        playing: (kernelState.playing || kernelState.buffering) && _playIntent,
        foreground: _foreground,
        now: DateTime.now(),
      )) {
        DiaryService.add(
          zh(
            '[Play] 停滞检测 位置=${kernelState.position.inSeconds}s '
            '播放=${kernelState.playing} 缓冲=${kernelState.buffering}',
          ),
        );
        unawaited(_recover('position_stalled_20s'));
      }
    });
    unawaited(play(index, position: position, playWhenReady: autoplay));
  }

  /// 只重綁 mpv Player 訂閱（standby swap 換 Player 時用）。
  /// 原生內核 handle／訂閱同 kernel streams 係 session 級，
  /// 唔可以喺呢度取消、dispose 或 close——舊版咁做令 constructor
  /// 建完 AVPlayer handle 即被殺、kernel stream 即 close。
  void _bind() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final size = videoDisplaySize(player.state.videoParams);
    if (size != null) _videoSize = size;
    _audioDetected = audioOnly(player.state.tracks);
    _buffering(kernelState.buffering);
    final stream = player.stream;
    _subscriptions.addAll([
      stream.error.listen(_playerError),
      stream.completed.listen(_completed),
      stream.position.listen((position) {
        if (!_closed && _openedIndex == _index && position > Duration.zero) {
          _resumePosition = position.inMilliseconds / 1000;
          if (position >= const Duration(seconds: 2)) {
            unawaited(_logVideoOutput(player.state.videoParams));
          }
        }
        _sync();
      }),
      stream.playing.listen((playing) {
        if (!playing) {
          endBoost();
          _networkSpeed = 0;
        }
        _sync();
      }),
      stream.buffering.listen((buffering) {
        _buffering(buffering);
        _sync();
      }),
      stream.duration.listen((duration) {
        if (duration > Duration.zero) {
          _lastDuration = duration.inMilliseconds / 1000;
          _guardResumePosition(duration);
        }
        _sync();
      }),
      for (final changes in [stream.buffer, stream.rate])
        changes.listen((_) => _sync()),
      stream.tracks.listen((tracks) {
        if (!_audioDetected && audioOnly(tracks)) _audioDetected = true;
        _notify();
      }),
      stream.track.listen((_) => _notify()),
      stream.videoParams.listen((parameters) {
        final size = videoDisplaySize(parameters);
        if (size == null || _closed) return;
        _videoSize = size;
        _notify();
        unawaited(_logVideoOutput(parameters));
      }),
    ]);
  }

  int? _networkSpeed;
  bool _speedReading = false;
  Duration? _speedResumeAt;
  DateTime? _speedResumeDeadline;

  void _holdNetworkSpeed() {
    _speedResumeAt = kernelState.position;
    _speedResumeDeadline = DateTime.now().add(const Duration(seconds: 15));
  }

  String _videoOutput = '';
  String _videoOutputSession = '';

  Future<void> _logVideoOutput(VideoParams parameters) async {
    if (_kernelKind != PlaybackKernel.mpv) return;
    final platform = player.platform;
    if (parameters.pixelformat == null || platform is! NativePlayer) return;
    if (!kernelState.playing ||
        kernelState.buffering ||
        kernelState.position < const Duration(seconds: 2)) {
      return;
    }
    final session = _plan?.session ?? '';
    if (session.isEmpty || session == _videoOutputSession) return;
    try {
      final values = [
        for (final name in [
          'hwdec-current',
          'current-vo',
          'video-codec',
          'container-fps',
        ])
          await platform.getProperty(name),
      ];
      if (_closed) return;
      _videoOutputSession = session;
      final line =
          '[Video] decoder=${store.playbackPreferences.televisionDecoder.name} hwdec=${values[0]} vo=${values[1]} codec=${values[2]} fps=${values[3]} format=${parameters.pixelformat} hw_format=${parameters.hwPixelformat} size=${parameters.w}x${parameters.h}';
      if (line == _videoOutput) return;
      _videoOutput = line;
      DiaryService.add(line);
    } catch (_) {}
  }

  final AppRepository repository;
  final LocalStore store;
  DramaDetail detail;
  Player _player;
  Player? _standby;
  final Map<PlaybackKernel, PlaybackKernelHandle> _nativeHandles = {};
  PlaybackKernel _kernelKind = PlaybackKernel.mpv;
  final _fallback = KernelFallback();
  final _kernelStates = StreamController<KernelState>.broadcast();
  final _kernelErrors = StreamController<String>.broadcast();
  late final KernelStreams _kernelStreams = KernelStreams(
    _kernelStates.stream,
    _kernelErrors.stream,
  );
  final List<StreamSubscription<dynamic>> _nativeSubscriptions = [];
  Timer? _noPictureTimer;
  bool _nativeCompletedHandled = false;
  // 原生核 open 完成前唔收 state：舊集/舊核嘅 stale state（尤其
  // completed）唔可以當新集事件，否則會跳集/誤觸發 recovery。
  bool _nativeOpen = false;
  bool _nativePlaying = false;
  bool _nativeBuffering = false;
  late final DanmakuController danmaku;
  late final PlaybackLoader _loader;
  late final PlaybackPreloader _preloader;
  final _recovery = PlaybackRecovery();
  final _health = PlaybackHealth();
  final int _epoch;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Timer? _saveTimer;
  Timer? _healthTimer;
  Timer? _errorTimer;
  Timer? _boostTimer;
  Timer? _stallTimer;
  Timer? _volumeTimer;
  Timer? _sleepTimer;
  Timer? _standbyIdleTimer;
  Timer? _resumeTimer;
  Timer? _seekWatchdog;
  DateTime? _pausedSince;
  DateTime? _sleepAt;
  int _sleepMinutes = 0;
  bool _sleepAtEpisodeEnd = false;
  bool _advancingSeason = false;
  Future<void> _operations = Future<void>.value();
  Future<void> _rates = Future<void>.value();
  int _index;
  int _openedIndex = -1;
  int _generation = 0;
  int _seekSequence = 0;
  // Seek 合併：一次 player.seek() 進行緊嗰陣再嚟嘅 seek 只記低最
  // 新目標，等今次完成先再 seek 一次，唔好同時出多個 seek。
  // 等緊合併結果嘅呼叫方共用同一個 Completer，攞最後一次 seek
  // 嘅結果。
  bool _seekInFlight = false;
  Duration? _pendingSeekTarget;
  Completer<bool>? _pendingSeekResult;
  bool _loading = true;
  bool _online = false;
  bool _localFailure = false;
  bool _loginRequired = false;
  bool _closed = false;
  bool _acceptErrors = false;
  bool _foreground = true;
  bool _visible = true;
  bool _playIntent = true;
  bool _pendingError = false;
  bool _boosting = false;
  bool _boostLocked = false;
  bool _locked = false;
  bool _engaged;
  bool _staleAudio = false;
  bool _audioDetected = false;
  bool _stalled = false;
  String _loadingMessage = zh('正在准备播放');
  String? _error;
  String? _routeNotice;
  Timer? _routeNoticeTimer;
  bool _switchingRoute = false;
  int? _routeRequest;
  String? _saveWarning;
  String? _savedProgressKey;
  bool _savedQuietly = false;
  PlaybackPlan? _plan;
  PlaybackPlan? _standbyPlan;
  int _standbyIndex = -1;
  bool _standbyOpen = false;
  DateTime _standbyAt = DateTime(2000);
  double _openedAt = 0;
  double _lastDuration = 0;
  bool _resumeGuardDone = true;
  double _speed = 1;
  int _quality = 0;
  bool _danmakuEnabled = true;
  Size? _videoSize;
  VideoFit _videoFit = VideoFit.auto;
  double _resumePosition = 0;
  double _unmutedVolume = 100;
  // 用戶而家揀嘅音量（含靜音 0）：原生核 state 係 ticker 回報，
  // 快速連撳/回退嗰陣唔可以靠 stale state，session 自己記住。
  double _volume = 100;

  Player get player => _player;

  /// 目前用緊邊個內核（UI 出原生 platform view 定 mpv Video）。
  PlaybackKernel get kernelKind => _kernelKind;

  /// 當前原生內核 handle；mpv 時 null。派發一律經呢度，
  /// 唔再逐處寫二元判斷，加內核唔使改派發。
  PlaybackKernelHandle? get _nativeHandle => _nativeHandles[_kernelKind];

  AvPlayerKernelHandle? get _av {
    final handle = _nativeHandles[PlaybackKernel.avplayer];
    return handle is AvPlayerKernelHandle ? handle : null;
  }

  /// 統一播放狀態，UI/session 只讀呢個，唔直接讀 media_kit state。
  KernelState get kernelState => _nativeHandle?.state ?? _mpvState(player);

  Stream<KernelState> get kernelStream => _kernelStates.stream;
  KernelStreams get kernelStreams => _kernelStreams;

  /// UI bind 身份：換內核/換 mpv Player（standby swap）時改變。
  Object get kernelBinding => _nativeHandle ?? player;

  KernelState _mpvState(Player target) => KernelState(
    position: target.state.position,
    duration: target.state.duration,
    buffer: target.state.buffer,
    playing: target.state.playing,
    buffering: target.state.buffering,
    completed: target.state.completed,
    volume: target.state.volume,
    rate: target.state.rate,
    videoSize: videoDisplaySize(target.state.videoParams),
  );

  void _emitKernelState() {
    if (!_closed && !_kernelStates.isClosed) {
      _kernelStates.add(kernelState);
    }
  }

  // 內核命令派發：原生內核行 channel handle，mpv 行 media_kit。
  Future<void> _kPause() => _nativeHandle?.pause() ?? player.pause();
  Future<void> _kPlay() => _nativeHandle?.play() ?? player.play();
  Future<void> _kPlayOrPause() {
    final handle = _nativeHandle;
    if (handle == null) {
      return _playIntent ? player.play() : player.pause();
    }
    return _playIntent ? handle.play() : handle.pause();
  }

  Future<void> _kSeek(Duration target) =>
      _nativeHandle?.seek(target) ?? player.seek(target);

  /// 停晒所有內核（換集/回退前唔好留舊核出聲出畫）。
  Future<void> _kStop() async {
    for (final handle in _nativeHandles.values) {
      await handle.stop().catchError((Object _) {});
    }
    await player.stop().catchError((Object _) {});
  }

  /// AirPlay 路由選擇（只有 AVPlayer 內核有；mpv 唔出掣）。
  Future<void> showAirPlayPicker() async {
    if (_kernelKind == PlaybackKernel.avplayer) {
      await _av?.showRoutePicker();
    }
  }

  bool get airPlayAvailable => _kernelKind == PlaybackKernel.avplayer;

  /// AVPlayer 畫面比例：stretch／4:3／16:9 要原生拉伸填盒，
  /// 其餘盒比例等於片源比例，fill 同 fit 一樣。每次 open 同
  /// 換 fit 都要下發，唔好繼承上一 session／預告片嘅 gravity。
  void _applyVideoGravity() {
    final av = _av;
    if (av == null || _kernelKind != PlaybackKernel.avplayer) return;
    unawaited(
      av.setVideoGravity(
        stretch: switch (_videoFit) {
          VideoFit.stretch || VideoFit.ratio4x3 || VideoFit.ratio16x9 => true,
          _ => false,
        },
      ),
    );
  }

  Future<void> startSystemPictureInPicture() async {
    if (_kernelKind == PlaybackKernel.avplayer) {
      await _av?.startPictureInPicture();
    }
  }

  Future<void> stopSystemPictureInPicture() async {
    // 唔睇當前內核：回退咗去 mpv 之後 AV 嗰邊可能仲開住 PiP，
    // 要照熄，唔好留個舊畫面 PiP。
    await _av?.stopPictureInPicture();
  }

  void setAutoPictureInPicture(bool enabled) {
    // 同上：換核後要熄 AV 自動 PiP，否則背景時會彈舊 AV 畫面。
    unawaited(
      _av?.setAutoPictureInPicture(
        enabled && _kernelKind == PlaybackKernel.avplayer,
      ),
    );
  }

  void _nativeStateChanged(PlaybackKernel kernel, KernelState state) {
    if (_closed || _kernelKind != kernel || !_nativeOpen) return;
    // 尺寸／純音頻變化要通知 listener：豎橫分流（PlaybackPage
    // _measure）、PiP 比例、詳情等尺寸都靠 session listener，
    // _sync 只派 kernel stream 唔 notify，唔通知就永遠停喺
    // 未知尺寸嗰邊（橫屏片入豎屏頁、打橫唔轉）。只喺首次已知
    // 尺寸、比例跨越 1（豎⇄橫分界）、audioOnly 變化嗰陣通知
    // 一次，唔好每個 ticker（250/500ms）都 notify 重畫成頁。
    // AVPlayer／ExoPlayer 共用呢條路徑，一齊生效。
    final previousSize = _videoSize;
    final previousAudio = _audioDetected;
    if (state.audioOnly) _audioDetected = true;
    if (state.videoSize != null) {
      _videoSize = state.videoSize;
      // 有畫面即唔係純音頻；清走開播初期誤判嘅 audioOnly 殘留。
      _audioDetected = false;
    }
    final size = _videoSize;
    final sizeNotify =
        size != null &&
        (previousSize == null ||
            (previousSize.aspectRatio >= 1) != (size.aspectRatio >= 1));
    if (sizeNotify || _audioDetected != previousAudio) {
      _notify();
    }
    // 原生 ticker 每 250/500ms 重複報同一狀態；buffering/endBoost
    // 只跟轉變行，唔好每次都重 arm stall timer/取消長按倍速。
    if (state.buffering != _nativeBuffering) {
      _nativeBuffering = state.buffering;
      _buffering(state.buffering);
    }
    if (state.duration > Duration.zero) {
      _lastDuration = state.duration.inMilliseconds / 1000;
      _guardResumePosition(state.duration);
    }
    if (state.position > Duration.zero && _openedIndex == _index) {
      _resumePosition = state.position.inMilliseconds / 1000;
    }
    // 原生核 buffering 時 playing=false，唔係用戶暫停：
    // 長按倍速唔可以俾一次卡頓取消（mpv buffering 時 playing
    // 保持 true，冇呢個問題）。
    if (_nativePlaying && !state.playing && !state.buffering) {
      endBoost();
      _networkSpeed = 0;
    }
    // buffering 當仲播緊追蹤，之後真暫停先識取消 boost。
    _nativePlaying = state.playing || state.buffering;
    if (!state.completed) _nativeCompletedHandled = false;
    _sync();
    if (state.completed && !_nativeCompletedHandled) {
      _nativeCompletedHandled = true;
      _completed(true);
    }
  }

  /// 內核失敗：先自動回退另一內核一次（保留集數/進度/倍速），
  /// 無得回退先入現有 recovery 路徑。唔無限循環。
  void _kernelError(String error) {
    if (_closed || !_acceptErrors || error.trim().isEmpty) return;
    final plan = _plan;
    if (plan != null) {
      final next = _fallback.next(
        current: _kernelKind,
        available: availablePlaybackKernels(),
        plan: plan,
      );
      if (next != null) {
        DiaryService.add(
          zh(
            '[Play] 内核失败自动切换 ${_kernelKind.name} -> ${next.name}：'
            '${_diagnostic(error)}',
          ),
        );
        unawaited(_fallbackOpen(next, plan));
        return;
      }
    }
    _queueRecovery('player_error');
  }

  Future<void> _fallbackOpen(PlaybackKernel next, PlaybackPlan plan) async {
    await _serialize(() async {
      if (_closed || !identical(_plan, plan)) return;
      // 排隊等 serialize 期間仲播緊，入到嚟先計位置先準。
      final position = currentPosition > 0 ? currentPosition : _resumePosition;
      _acceptErrors = true;
      _loading = true;
      _loadingMessage = zh('正在切换播放内核');
      _notify();
      try {
        await _openKernel(plan, position, force: next);
        if (_closed) return;
        _openedIndex = _index;
        _health.reset();
        await _setRate(_rate);
        _loading = false;
        _notify();
        // 回退成功先提示，唔好未切成先講已切換。
        _setRouteNotice(zh('已自动切换到 ${next.label}'));
        danmaku.setPlan(plan);
        _syncDanmaku();
      } catch (_) {
        if (_closed) return;
        _loading = false;
        _queueRecovery('open_exception');
      }
    });
  }

  /// 按設定優先＋怪源判定揀內核開 plan。open 失敗自動回退一次。
  Future<void> _openKernel(
    PlaybackPlan plan,
    double positionSeconds, {
    PlaybackKernel? force,
  }) async {
    final kind = chooseKernel(
      priority: store.playbackPreferences.kernelPriority,
      available: availablePlaybackKernels(),
      plan: plan,
      force: force,
    );
    _kernelKind = kind;
    _nativeCompletedHandled = false;
    _nativeOpen = false;
    _nativePlaying = false;
    _nativeBuffering = false;
    _audioDetected = false;
    DiaryService.add(
      zh('[Play] 内核=${kind.name} 判定=${kernelEligibility(kind, plan).reason}'),
    );
    try {
      final handle = _nativeHandles[kind];
      if (handle != null) {
        await player.stop().catchError((Object _) {});
        for (final entry in _nativeHandles.entries) {
          if (entry.key != kind) {
            await entry.value.stop().catchError((Object _) {});
          }
        }
        await handle.open(
          plan,
          positionSeconds: positionSeconds,
          play: _foreground && _playIntent,
          volume: _volume,
          rate: _rate,
        );
        _applyVideoGravity();
        _nativeOpen = true;
      } else {
        for (final native in _nativeHandles.values) {
          await native.stop().catchError((Object _) {});
        }
        await _configure(player, plan);
        // 回退去 mpv 要保留用戶音量/靜音，唔好用返 mpv 舊值。
        await player.setVolume(_volume);
        await _limitCache(player, !_engaged);
        await _selectAudio(player, true);
        await player.open(
          Media(
            plan.url,
            httpHeaders: plan.headers,
            start: positionSeconds > 0
                ? Duration(milliseconds: (positionSeconds * 1000).round())
                : null,
          ),
          play: _foreground && _playIntent,
        );
      }
    } catch (error) {
      final next = _fallback.next(
        current: kind,
        available: availablePlaybackKernels(),
        plan: plan,
      );
      if (next == null) rethrow;
      DiaryService.add(
        zh(
          '[Play] 内核打开失败自动切换 ${kind.name} -> ${next.name}：'
          '${_diagnostic(error)}',
        ),
      );
      await _openKernel(plan, positionSeconds, force: next);
      _setRouteNotice(zh('已自动切换到 ${next.label}'));
      return;
    }
    _armNoPictureWatchdog();
    _emitKernelState();
    _notify();
  }

  /// 開播後 12 秒仍無畫面/無進度，當失敗觸發回退（audio 集豁免畫面）。
  void _armNoPictureWatchdog() {
    _noPictureTimer?.cancel();
    final ticket = _generation;
    final started = DateTime.now();
    final startPosition = kernelState.position;
    void check() {
      if (_closed || ticket != _generation || !_acceptErrors) return;
      final elapsed = DateTime.now().difference(started);
      // 已經有畫面（或 audio 集已經前進）就唔使再睇。
      final state = kernelState;
      if (state.videoSize != null ||
          (audio &&
              state.position > startPosition + const Duration(seconds: 1))) {
        return;
      }
      if (!_loading &&
          _error == null &&
          kernelNoPicture(
            state: state,
            elapsed: elapsed,
            audio: audio,
            playIntent: _playIntent && _foreground,
            startPosition: startPosition,
          )) {
        _kernelError('no_picture_12s');
        return;
      }
      // 未判到死（慢源 buffering、暫停、背景、仲 loading）就再睇，
      // 唔好一次過咗就永遠唔查；上限 60 秒，之後交 health/續播 watchdog。
      if (elapsed < const Duration(seconds: 60)) {
        _noPictureTimer = Timer(const Duration(seconds: 6), check);
      }
    }

    _noPictureTimer = Timer(const Duration(seconds: 12), check);
  }

  Player? get standby => _standbyOpen ? _standby : null;
  int get standbyIndex => _standbyOpen ? _standbyIndex : -1;
  int get index => _index;
  Episode get episode => detail.episodes[_index];
  bool get loading => _loading;
  String get loadingMessage => _loadingMessage;
  String? get routeNotice => _routeNotice;
  int get routeIndex => _plan?.routeIndex ?? 0;
  int get routeCount => _plan?.routeCount ?? 1;
  bool get hasRoutes => !local && routeCount > 1;
  bool get switchingRoute => _switchingRoute;
  String get routeLabel => zh('线路 ${routeIndex + 1}/$routeCount');
  String? get error => _error;
  bool get localFailure => _localFailure;
  bool get loginRequired => _loginRequired;
  String? get saveWarning => _saveWarning;
  bool get ready => !_loading && _error == null;

  bool get stalled => _stalled;

  bool get paused => !_playIntent;
  bool get boosting => _boosting;
  bool get boostLocked => _boostLocked;
  bool get locked => _locked;
  Size? get videoSize => _videoSize;
  double get aspectRatio => switch (_videoSize) {
    final size? => size.width / size.height,
    null => 9 / 16,
  };
  bool get aspectKnown => _videoSize != null;
  bool get audio => episode.audio || _audioDetected;
  VideoFit get videoFit => _videoFit;
  double get speed => _speed;
  DateTime? get sleepAt => _sleepAt;
  int get sleepMinutes => _sleepMinutes;
  bool get sleepAtEpisodeEnd => _sleepAtEpisodeEnd;
  int get quality => _quality;
  bool get local => _plan?.local == true;
  List<int> get qualities => _plan?.qualities ?? const [];
  bool get danmakuSupported => SourceSite.byId(detail.drama.source).danmaku;
  bool get danmakuEnabled => _danmakuEnabled;
  PlaybackPreferences get preferences => _preferences;
  DanmakuStyle get danmakuStyle => DanmakuStyle.of(store.playbackPreferences);
  bool get hasPrevious => _index > 0;
  bool get hasNext => _index + 1 < detail.episodes.length;
  String get qualityLabel {
    final plan = _plan;
    if (plan != null && plan.local) {
      return plan.quality > 0 ? zh('本地 ${plan.quality}P') : zh('本地');
    }
    final routeLabel = plan?.label ?? '';
    if (_quality > 0) {
      return routeLabel.isNotEmpty && plan?.quality == _quality
          ? zh('${_quality}P · $routeLabel')
          : zh('${_quality}P');
    }
    return plan != null && plan.quality > 0
        ? (routeLabel.isNotEmpty
              ? zh('自动（${plan.quality}P · $routeLabel）')
              : zh('自动（${plan.quality}P）'))
        : zh('自动');
  }

  String qualityText(int value) {
    final label = _plan?.qualityLabels[value];
    return label == null || label.isEmpty
        ? zh('${value}P')
        : zh('${value}P · $label');
  }

  double get currentPosition =>
      _openedIndex == _index && kernelState.position > Duration.zero
      ? kernelState.position.inMilliseconds / 1000
      : _resumePosition;

  bool get _usable => !_closed && store.profileEpoch == _epoch;
  bool _current(int ticket) => _usable && ticket == _generation;

  PlaybackPreferences get _preferences => store.playbackPreferences.copyWith(
    speed: _speed,
    quality: _quality,
    danmaku: _danmakuEnabled,
    videoFit: _videoFit,
    autoAdvance: true,
    preload: true,
  );

  double get _rate => _boosting ? store.playbackPreferences.boostSpeed : _speed;

  void _buffering(bool buffering) {
    _stallTimer?.cancel();
    if (buffering) {
      _stallTimer = Timer(const Duration(milliseconds: 500), () {
        if (_closed || !kernelState.buffering) return;
        _stalled = true;
        _notify();
      });
    } else if (_stalled) {
      _stalled = false;
      _notify();
    }
  }

  void _notify() {
    if (_closed) return;
    notifyListeners();
    _syncMedia();
  }

  void _accessChanged() {
    if (_closed) return;
    if (store.profileEpoch != _epoch || store.locked) {
      _preloader.clear();
      _dropStandby();
      _playIntent = false;
      endBoost();
      unawaited(_kPause());
    }
    if (store.profileEpoch != _epoch ||
        store.locked ||
        !store.allowsSource(detail.drama.source)) {
      danmaku.setPlan(null);
    }
  }

  void _syncDanmakuOptions() {
    if (_closed) return;
    final preferences = store.playbackPreferences;
    danmaku.setMergeWindow(preferences.danmakuMerge);
    danmaku.setBlockedWords(preferences.danmakuWords);
  }

  void _sync() {
    _emitKernelState();
    _syncDanmaku();
    _syncPreload();
    _syncMedia();
  }

  bool get _backgroundPlayback => store.playbackPreferences.backgroundPlayback;

  bool get _videoHidden => Platform.isIOS && !_visible && _backgroundPlayback;

  void _syncMedia() {
    if (_closed) return;
    final controls = MediaControls.instance;
    if (!_backgroundPlayback || !_engaged || !_usable || store.locked) {
      controls.release(this);
      return;
    }
    if (!_playIntent && !controls.owns(this)) return;
    final state = kernelState;
    final opened = ready && _openedIndex == _index;
    controls.update(
      this,
      MediaState(
        title: detail.drama.title,
        subtitle: episode.title,
        artwork: repository.knownCover(detail.drama) ?? '',
        active: _playIntent && _error == null,
        playing: _playIntent && state.playing,
        position: opened ? state.position : Duration.zero,
        duration: opened ? state.duration : Duration.zero,
        rate: state.rate,
        hasPrevious: hasPrevious,
        hasNext: hasNext,
      ),
      _mediaCommand,
    );
  }

  void _mediaCommand(MediaCommand command, Duration? position) {
    if (_closed) return;
    switch (command) {
      case MediaCommand.play:
        if (paused) togglePlayback();
      case MediaCommand.pause:
        _pause();
      case MediaCommand.toggle:
        if (paused) {
          togglePlayback();
        } else {
          _pause();
        }
      case MediaCommand.next:
        unawaited(next());
      case MediaCommand.previous:
        unawaited(previous());
      case MediaCommand.seek:
        if (position != null) unawaited(seekTo(position));
    }
  }

  void pause() => _pause();

  void _pause() {
    if (!_usable || !_playIntent) return;
    if (ready && kernelState.playing) {
      togglePlayback();
      return;
    }
    _stop();
    _cancelResumeWatchdog();
    _pausedSince = DateTime.now();
    _scheduleStandbyIdle();
    _notify();
  }

  void _syncDanmaku() {
    if (_closed) return;
    final state = kernelState;
    danmaku.update(
      position: state.position,
      duration: state.duration,
      speed: state.rate,
      playing: state.playing && _playIntent && !state.completed,
      buffering: state.buffering,
      foreground: _foreground,
      available:
          ready &&
          _openedIndex == _index &&
          _usable &&
          !store.locked &&
          store.allowsSource(detail.drama.source),
    );
  }

  void _syncPreload() {
    if (_closed) return;
    if (!_foreground ||
        _plan?.local == true ||
        !ready ||
        _openedIndex != _index ||
        !_usable ||
        !_engaged ||
        store.locked ||
        !hasNext) {
      _preloader.clear();
      return;
    }
    final state = kernelState;
    final duration = state.duration.inMilliseconds;
    final position = state.position.inMilliseconds;
    final ahead = state.buffer.inMilliseconds - position;
    final remaining = duration - position;
    if (duration <= 0 || position < 15000) return;
    // A standby primed long before the switch can go stale (signed URL
    // expiry, drained buffer); refresh it instead of trusting it.
    if (_standbyOpen &&
        DateTime.now().difference(_standbyAt) > const Duration(minutes: 15)) {
      _dropStandby();
    }
    if (_standbyIndex >= 0) return;
    // Resolve the next episode well before the end so slow module
    // resolution (bridge fetches can take seconds) finishes in time;
    // only prime the standby player in the last stretch so its buffer
    // and credentials are still fresh at the switch.
    final nearEnd = remaining <= 240000;
    if (!state.playing || state.buffering || !_playIntent) {
      if (!nearEnd) {
        _preloader.pause();
        return;
      }
    } else if (!nearEnd && remaining > 600000 && position < duration ~/ 2) {
      return;
    }
    if (ahead < (nearEnd ? 3000 : 8000)) return;
    _preloader.prepare(
      detail.drama,
      detail.episodes[_index + 1],
      quality: _quality,
      online: _online,
      adBlock: store.playbackPreferences.adBlock,
    );
    if (nearEnd) _prime();
  }

  void _playerError(String error) {
    if (_closed || !_acceptErrors || error.trim().isEmpty) return;
    // mpv 唔係當前內核時佢嘅 error 唔算數（原生核行自己條 error stream）。
    if (_kernelKind != PlaybackKernel.mpv) return;
    final target = _diagnosticAddress.firstMatch(error)?.group(0);
    final plan = _plan;
    final planned = plan?.local == true
        ? 'local_file'
        : _diagnosticPlaybackTarget(plan?.url);
    DiaryService.add(
      zh(
        '[Play] 播放器报错：${_diagnostic(error)} '
        'error_target=${_diagnosticPlaybackTarget(target)} plan_target=$planned',
      ),
    );
    _kernelError(error);
  }

  void _completed(bool completed) {
    if (!completed || _loading || _closed || !_acceptErrors || _error != null) {
      return;
    }
    final duration = kernelState.duration;
    final position = kernelState.position;
    if (duration <= Duration.zero
        ? position <= Duration.zero
        : position < duration - const Duration(seconds: 2)) {
      _queueRecovery('early_completion');
    } else if (_foreground && hasNext && !_sleepAtEpisodeEnd) {
      unawaited(play(_index + 1));
    } else if (_foreground &&
        !_sleepAtEpisodeEnd &&
        detail.nextSeason != null) {
      unawaited(_playNextSeason());
    } else {
      final sleeping = _sleepAtEpisodeEnd;
      if (sleeping) _clearSleep();
      _stop();
      if (sleeping) _notify();
    }
  }

  void _stop() {
    _playIntent = false;
    endBoost();
    unawaited(_kPause());
    unawaited(saveProgress());
  }

  void syncSeasons(List<DramaSeason> seasons) {
    if (_closed ||
        seasons.isEmpty ||
        identical(seasons, detail.seasons) ||
        !seasons.any((season) => season.drama.id == detail.drama.id)) {
      return;
    }
    detail = DramaDetail(
      detail.drama,
      detail.episodes,
      warning: detail.warning,
      seasons: seasons,
    );
  }

  bool get switchingSeason => _advancingSeason;

  Future<void> _playNextSeason() async {
    final season = detail.nextSeason;
    if (season == null) return;
    DiaryService.add(zh('[Play] 本季播完，切换到${season.label}'));
    await _switchSeason(season, resume: false);
  }

  Future<bool> playSeason(DramaSeason season) async {
    if (season.drama.id == detail.drama.id) return true;
    DiaryService.add(zh('[Play] 手动切换到${season.label}'));
    return _switchSeason(season, resume: true);
  }

  Future<bool> _switchSeason(DramaSeason season, {required bool resume}) async {
    if (_advancingSeason || !_usable) return false;
    _advancingSeason = true;
    final ticket = _generation;
    _dropStandby();
    _preloader.clear();
    _notify();
    try {
      await saveProgress();
      final next = await repository.detail(season.drama);
      if (!_current(ticket) || !_foreground) return false;
      if (next.episodes.isEmpty) {
        throw AppFailure(zh('${season.label}暂时没有可播放的分集'));
      }
      final watch = resume ? store.watched(season.drama.id) : null;
      final index = resumeEpisodeIndex(next.episodes, watch);
      final position =
          watch != null &&
              !watch.finished &&
              watch.episode == next.episodes[index].number
          ? watch.position
          : 0.0;
      detail = DramaDetail(
        repository.catalogUpdates.current(season.drama).merge(next.drama),
        next.episodes,
        warning: next.warning,
        seasons: detail.seasons,
      );
      _openedIndex = -1;
      _index = index;
      _online = false;
      _notify();
      await play(index, position: position);
      return true;
    } catch (error) {
      DiaryService.add(zh('[Play] 切换${season.label}失败：${_diagnostic(error)}'));
      if (_current(ticket)) _stop();
      _notify();
      return false;
    } finally {
      _advancingSeason = false;
    }
  }

  void _clearSleep() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepAt = null;
    _sleepMinutes = 0;
    _sleepAtEpisodeEnd = false;
  }

  void setSleepTimer({int minutes = 0, bool episodeEnd = false}) {
    if (_closed) return;
    _clearSleep();
    if (episodeEnd) {
      _sleepAtEpisodeEnd = true;
    } else if (minutes > 0) {
      final after = Duration(minutes: minutes);
      _sleepMinutes = minutes;
      _sleepAt = DateTime.now().add(after);
      _sleepTimer = Timer(after, () {
        _clearSleep();
        if (!_closed) _stop();
        _notify();
      });
    }
    _notify();
  }

  void _queueRecovery(String reason) {
    if (_closed || !_acceptErrors || _error != null) return;
    _pendingError = true;
    if (!_foreground || (_errorTimer?.isActive ?? false)) return;
    final ticket = _generation;
    final position = kernelState.position;
    _errorTimer = Timer(const Duration(milliseconds: 900), () {
      if (!_current(ticket) || !_foreground || !_acceptErrors) return;
      _pendingError = false;
      final state = kernelState;
      if (state.playing &&
          !state.buffering &&
          (audio || (state.videoSize?.width ?? 0) > 0) &&
          state.position > position + const Duration(milliseconds: 300)) {
        return;
      }
      unawaited(_recover(reason));
    });
  }

  Future<void> _recover(String reason) async {
    final current = _plan;
    if (_closed ||
        !_acceptErrors ||
        !_foreground ||
        current == null ||
        _error != null) {
      return;
    }
    _acceptErrors = false;
    danmaku.setPlan(null);
    _errorTimer?.cancel();
    _pendingError = false;
    final position = currentPosition;
    final action = current.local
        ? PlaybackRecoveryAction.stop
        : _recovery.next(current);
    DiaryService.add(
      zh(
        '[Play] 自动恢复 原因=$reason 处理=${action.name} 线路=${current.routeIndex + 1}/${current.routeCount}',
      ),
    );
    if (action != PlaybackRecoveryAction.stop) {
      if (action == PlaybackRecoveryAction.alternative) {
        _setRouteNotice(
          zh(
            '当前线路异常，已自动切换至线路 ${current.routeIndex + 2}/'
            '${current.routeCount}',
          ),
        );
      } else if (action == PlaybackRecoveryAction.refresh) {
        _setRouteNotice(zh('当前线路卡顿，正在刷新播放地址…'));
      }
      await play(_index, position: position, recovery: action);
      return;
    }
    _resumePosition = position;
    final ticket = _generation;
    try {
      await _serialize(() async {
        if (!_current(ticket)) return;
        try {
          await saveProgress();
          _openedIndex = -1;
          await _kStop();
        } finally {
          await _release(current.session);
        }
      });
    } catch (_) {}
    if (!_current(ticket)) return;
    _loading = false;
    _localFailure = current.local;
    _loginRequired = false;
    final symptom = zh(switch (reason) {
      'position_stalled_20s' => '画面长时间没有进度',
      'early_completion' => '视频提前结束',
      'open_exception' => '视频打开失败',
      _ => '播放器报错',
    });
    _error = current.local
        ? zh('$symptom，本地视频没能播放。可重试或重新下载，也可以改为在线播放。')
        : zh('$symptom，自动恢复未成功。可重试、换一集或选择其他清晰度。');
    _notify();
  }

  Future<void> _release(String session) async {
    if (session.isEmpty) return;
    await repository.release(session).catchError((Object _) {});
  }

  Future<void> _serialize(Future<void> Function() operation) {
    final next = _operations.catchError((Object _) {}).then((_) => operation());
    _operations = next;
    return next;
  }

  Future<void> _configure(Player target, PlaybackPlan plan) async {
    final platform = target.platform;
    if (platform is! NativePlayer) return;
    final decoder = store.playbackPreferences.televisionDecoder;
    final hwdec = switch (decoder) {
      TelevisionDecoder.software => 'no',
      TelevisionDecoder.hardwareDirect when Platform.isAndroid => 'mediacodec',
      TelevisionDecoder.hardware || TelevisionDecoder.hardwareSwapUv
          when Platform.isAndroid =>
        'mediacodec-copy',
      TelevisionDecoder.hardware when Platform.isIOS || Platform.isMacOS =>
        'videotoolbox-copy',
      _ when Platform.isWindows => 'd3d11va',
      _ when Platform.isAndroid => 'auto-safe',
      _ when Platform.isMacOS => 'auto-safe',
      _ => null,
    };
    if (hwdec != null) await platform.setProperty('hwdec', hwdec);
    await platform.setProperty(
      'audio-delay',
      (store.playbackPreferences.audioDelayMs / 1000).toStringAsFixed(3),
    );
    if (Platform.isAndroid) {
      await platform.setProperty('hwdec-codecs', 'all');
      await platform.setProperty('vd-lavc-skiploopfilter', 'nonkey');
      await platform.setProperty('vd-lavc-threads', '4');
      await platform.setProperty('vd-lavc-fast', 'yes');
      await platform.setProperty('video-sync', 'audio');
      await platform.setProperty('framedrop', 'vo');
      await platform.setProperty(
        'glsl-shaders',
        decoder == TelevisionDecoder.hardwareSwapUv
            ? await _swapChromaShader()
            : '',
      );
    }
    await platform.setProperty(
      'demuxer-lavf-o',
      [
        'seg_max_retry=3',
        'strict=experimental',
        'allowed_extensions=ALL',
        plan.local
            ? 'protocol_whitelist=[file,crypto,data]'
            : 'protocol_whitelist=[http,https,tcp,tls,crypto,data,file]',
        if (plan.decryptionKey.isNotEmpty)
          'decryption_key=${plan.decryptionKey}',
      ].join(','),
    );
    await platform.setProperty('network-timeout', '20');
    if (Platform.isIOS) {
      await platform.setProperty('vid', _videoHidden ? 'no' : 'auto');
    }
  }

  Future<void> play(
    int index, {
    double position = 0,
    PlaybackRecoveryAction? recovery,
    bool playWhenReady = true,
  }) async {
    if (!_usable || index < 0 || index >= detail.episodes.length) return;
    endBoost();
    _staleAudio = false;
    _cancelResumeWatchdog();
    if (index != _index) _online = false;
    if (recovery == null &&
        position == 0 &&
        _standbyOpen &&
        _standbyIndex == index &&
        !_online) {
      return _swap(index, playWhenReady);
    }
    _dropStandby();
    final warmed = recovery == null
        ? _preloader.take(
            detail.drama,
            detail.episodes[index],
            quality: _quality,
            online: _online,
            adBlock: store.playbackPreferences.adBlock,
          )
        : null;
    _preloader.clear();
    final ticket = ++_generation;
    _fallback.reset();
    _noPictureTimer?.cancel();
    _seekSequence++;
    _seekWatchdog?.cancel();
    danmaku.setPlan(null);
    _acceptErrors = false;
    _pendingError = false;
    _errorTimer?.cancel();
    _health.reset();
    if (recovery == null) {
      _recovery.reset();
      _playIntent = playWhenReady;
    }
    _resumePosition = position;
    _openedAt = position;
    _nativeOpen = false;
    if (index != _index) {
      _lastDuration = 0;
      _videoSize = null;
      _audioDetected = false;
    }
    _resumeGuardDone = false;
    _index = index;
    _loading = true;
    _error = null;
    _localFailure = false;
    _loginRequired = false;
    _loadingMessage = zh(switch (recovery) {
      PlaybackRecoveryAction.alternative when _routeRequest != null => '正在切换线路',
      PlaybackRecoveryAction.alternative => '正在切换备用线路',
      PlaybackRecoveryAction.refresh => '正在重新获取播放地址',
      _ => '正在准备播放',
    });
    _notify();
    PlaybackPlan? prepared;
    PlaybackPlan? retained;
    var installed = false;
    try {
      await _serialize(() async {
        if (!_current(ticket)) return;
        await saveProgress();
        if (!_current(ticket)) return;
        _openedIndex = -1;
        await _kStop();
        final previous = _plan;
        _plan = null;
        if (recovery == PlaybackRecoveryAction.alternative) {
          retained = previous;
        } else if (previous != null) {
          await _release(previous.session);
        }
      });
      if (!_current(ticket)) return;
      prepared = retained != null
          ? switch (_routeRequest) {
              final route? => await _loader.selectRoute(retained!, route),
              null => await _loader.fallback(retained!),
            }
          : warmed != null
          ? await _loader.use(warmed)
          : await _loader.load(
              detail.drama,
              detail.episodes[index],
              quality: _quality,
              online: _online,
              adBlock: store.playbackPreferences.adBlock,
            );
      if (prepared == null) return;
      final plan = prepared;
      await _serialize(() async {
        if (!_current(ticket)) {
          await _release(plan.session);
          return;
        }
        if (plan.url.isEmpty) throw AppFailure(zh('站源未返回播放地址，请重试'));
        _plan = plan;
        installed = true;
        _acceptErrors = true;
        await _openKernel(plan, position);
        if (!_current(ticket)) return;
        _openedIndex = index;
        _health.reset();
        await _setRate(_rate);
        if (!_current(ticket)) return;
        _loading = false;
        _notify();
        danmaku.setPlan(plan);
        _syncDanmaku();
      });
    } catch (error) {
      if (_current(ticket)) {
        if (prepared != null && identical(_plan, prepared)) {
          _acceptErrors = true;
          _queueRecovery('open_exception');
        } else {
          if (prepared != null) await _release(prepared.session);
          if (_current(ticket)) {
            DiaryService.add(zh('[Play] 无法播放：${_diagnostic(error)}'));
            _loading = false;
            _localFailure = error is AppFailure && error.code == 'local_media';
            _loginRequired =
                error is AppFailure && error.code == 'source_login';
            _error = error is AppFailure
                ? error.message
                : zh('无法播放这一集，请重试或换一集。');
            _notify();
          }
        }
      } else if (prepared != null && !installed) {
        await _release(prepared.session);
      }
    } finally {
      if (warmed != null && !installed) await _release(warmed.session);
      if (retained != null) await _release(retained!.session);
    }
  }

  Future<void> _swap(int index, bool playWhenReady) async {
    final plan = _standbyPlan!;
    final next = _standby!;
    final previous = _player;
    final previousPlan = _plan;
    // 音量跟用戶設定，唔跟舊 mpv player（之前可能係原生核播緊，
    // mpv 嗰邊音量係舊值，靜音會唔見）。
    final volume = _volume;
    unawaited(saveProgress());
    _preloader.clear();
    final ticket = ++_generation;
    _seekSequence++;
    _seekWatchdog?.cancel();
    _pendingError = false;
    _errorTimer?.cancel();
    _health.reset();
    _recovery.reset();
    _playIntent = playWhenReady;
    _resumePosition = 0;
    _openedAt = 0;
    _index = index;
    _error = null;
    _localFailure = false;
    _loginRequired = false;
    _loading = false;
    _standbyPlan = null;
    _standbyIndex = -1;
    _standbyOpen = false;
    _player = next;
    _standby = previous;
    _kernelKind = PlaybackKernel.mpv;
    _nativeOpen = false;
    _nativeCompletedHandled = false;
    _videoSize = null;
    _lastDuration = 0;
    for (final handle in _nativeHandles.values) {
      unawaited(handle.stop().catchError((Object _) {}));
    }
    _fallback.reset();
    _plan = plan;
    _bind();
    _openedIndex = index;
    _acceptErrors = true;
    final stopping = previous.stop().catchError((Object _) {});
    if (previousPlan != null) unawaited(_release(previousPlan.session));
    danmaku.setPlan(plan);
    _notify();
    _syncDanmaku();
    _armNoPictureWatchdog();
    try {
      await _limitCache(next, false);
      await next.setVolume(volume);
      await _setRate(_rate);
      await stopping;
      await _selectAudio(next, true);
      if (_current(ticket) && _foreground && _playIntent) await next.play();
    } catch (_) {
      if (_current(ticket)) _queueRecovery('open_exception');
    }
  }

  void _prime() {
    // 原生內核優先（AVPlayer/ExoPlayer，含 Android 預設）時唔預開
    // mpv standby：下一集 plan 照預取，切集時原生核直接 open 預取
    // plan（降級，見架構報告）。mpv 優先先預開。
    final ordered = orderedKernels(
      store.playbackPreferences.kernelPriority,
      availablePlaybackKernels(),
    );
    if (ordered.isNotEmpty && ordered.first != PlaybackKernel.mpv) return;
    final standby = _standby;
    final next = _index + 1;
    if (_closed ||
        standby == null ||
        _standbyIndex >= 0 ||
        !_preloader.ready ||
        next >= detail.episodes.length) {
      return;
    }
    // Prime only in the last stretch of the current episode; priming
    // earlier leaves the standby buffer and signed URL to go stale.
    final state = kernelState;
    final duration = state.duration.inMilliseconds;
    if (duration <= 0 || duration - state.position.inMilliseconds > 240000) {
      return;
    }
    _standbyIndex = next;
    final plan = _preloader.take(
      detail.drama,
      detail.episodes[next],
      quality: _quality,
      online: _online,
      adBlock: store.playbackPreferences.adBlock,
    );
    if (plan == null) {
      _standbyIndex = -1;
      return;
    }
    _standbyPlan = plan;
    unawaited(_open(standby, plan));
  }

  Future<void> _open(Player standby, PlaybackPlan plan) async {
    try {
      await _configure(standby, plan);
      await _limitCache(standby, true);
      await _selectAudio(standby, false);
      await standby.open(
        Media(plan.url, httpHeaders: plan.headers),
        play: false,
      );
    } catch (_) {
      if (identical(_standbyPlan, plan)) _dropStandby();
      return;
    }
    if (_closed || !identical(_standbyPlan, plan)) return;
    _standbyOpen = true;
    _standbyAt = DateTime.now();
    _notify();
  }

  void _dropStandby() {
    _cancelStandbyIdle();
    final plan = _standbyPlan;
    final opened = _standbyOpen || plan != null;
    _standbyPlan = null;
    _standbyIndex = -1;
    _standbyOpen = false;
    if (opened) unawaited(_standby?.stop().catchError((Object _) {}));
    if (plan != null) unawaited(_release(plan.session));
  }

  Future<void> _limitCache(Player target, bool limited) async {
    final platform = target.platform;
    if (platform is! NativePlayer) return;
    await platform.setProperty(
      'demuxer-max-bytes',
      '${(limited ? 16 : 256) * 1024 * 1024}',
    );
  }

  Future<int?> networkSpeed() async {
    // 原生內核無 mpv cache-speed，網速顯示降級為無數據。
    if (_kernelKind != PlaybackKernel.mpv) return null;
    final platform = player.platform;
    if (_closed || local || platform is! NativePlayer) return null;
    if (_speedReading || _loading || !_foreground || !kernelState.playing) {
      return _networkSpeed;
    }
    final resumeAt = _speedResumeAt;
    if (resumeAt != null) {
      final progressed =
          kernelState.position > resumeAt + const Duration(milliseconds: 500);
      if (!progressed && DateTime.now().isBefore(_speedResumeDeadline!)) {
        return _networkSpeed;
      }
      _speedResumeAt = null;
      _speedResumeDeadline = null;
    }
    if (kernelState.buffering) return _networkSpeed;
    _speedReading = true;
    try {
      final value = await platform.getProperty('cache-speed');
      final speed = double.tryParse(value)?.round();
      if (speed != null) _networkSpeed = speed;
      return _networkSpeed;
    } catch (_) {
      return _networkSpeed;
    } finally {
      _speedReading = false;
    }
  }

  Future<void> _selectAudio(Player target, bool enabled) async {
    final platform = target.platform;
    if (platform is! NativePlayer || !Platform.isIOS) return;
    await platform.setProperty('aid', enabled ? 'auto' : 'no');
  }

  void start(int index, {double position = 0}) {
    if (!_usable) return;
    final wasEngaged = _engaged;
    _engaged = true;
    // 原生單例俾另一個 session 搶走咗（詳情預開疊頁、預告片）：
    // 底層 item 已經唔係呢集，唔可以就咁 play，重新載入呢集。
    final stolen =
        _kernelKind != PlaybackKernel.mpv && _nativeHandle?.isCurrent == false;
    if (stolen ||
        index != _index ||
        (position - _openedAt).abs() > .5 ||
        _error != null) {
      unawaited(play(index, position: position));
      return;
    }
    _playIntent = true;
    if (!wasEngaged) unawaited(_limitCache(player, false));
    if (ready) unawaited(_kPlay());
  }

  Future<void> retry() =>
      play(_index, position: currentPosition, playWhenReady: true);

  Future<void> retryFromStart() => play(_index);

  Future<void> switchOnline() {
    _online = true;
    return retry();
  }

  Future<bool> next() async {
    if (!hasNext) return false;
    await play(_index + 1);
    return true;
  }

  Future<bool> previous() async {
    if (!hasPrevious) return false;
    await play(_index - 1);
    return true;
  }

  /// 播緊或者 buffering 緊都當播緊：原生核 buffering 時
  /// playing=false，照 playing 判定會令暫停掣變播放掣。
  bool get _effectivePlaying =>
      kernelState.playing || (kernelState.buffering && _playIntent);

  void togglePlayback() {
    if (!_usable || !ready) return;
    endBoost();
    _playIntent = !_effectivePlaying;
    _health.reset();
    if (_playIntent) {
      _cancelStandbyIdle();
      final paused = _takePausedSeconds();
      if (paused >= 5) DiaryService.add(zh('[Play] 恢复播放，已暂停 $paused 秒'));
      if (!local && paused >= 5) _armResumeWatchdog();
      _holdNetworkSpeed();
    } else {
      _cancelResumeWatchdog();
      _pausedSince = DateTime.now();
      _scheduleStandbyIdle();
    }
    if (_playIntent &&
        _kernelKind != PlaybackKernel.mpv &&
        _nativeHandle?.isCurrent == false) {
      unawaited(play(_index, position: currentPosition));
      return;
    }
    if (_playIntent && kernelState.completed) {
      unawaited(play(_index));
      return;
    }
    if (_playIntent && _staleAudio) {
      _staleAudio = false;
      final position = kernelState.position;
      if (kernelState.duration > Duration.zero && position > Duration.zero) {
        unawaited(
          _kSeek(position)
              .then(
                (_) => kernelState.playing
                    ? Future<void>.value()
                    : _kPlayOrPause(),
              )
              .catchError((Object _) {}),
        );
      } else {
        unawaited(_kPlayOrPause());
      }
    } else {
      unawaited(_kPlayOrPause());
    }
    if (!_playIntent) unawaited(saveProgress());
    _syncDanmaku();
  }

  int _takePausedSeconds() {
    final since = _pausedSince;
    _pausedSince = null;
    if (since == null) return 0;
    return DateTime.now().difference(since).inSeconds;
  }

  void _armResumeWatchdog() {
    _cancelResumeWatchdog();
    final position = kernelState.position;
    _resumeTimer = Timer(const Duration(seconds: 5), () {
      _resumeTimer = null;
      if (_closed || !_playIntent) return;
      if (kernelState.position > position) return;
      DiaryService.add(zh('[Play] 恢复后 5 秒没有进展，重新加载当前集'));
      unawaited(_reviveCurrent());
    });
  }

  void _cancelResumeWatchdog() {
    _resumeTimer?.cancel();
    _resumeTimer = null;
  }

  Future<void> _reviveCurrent() =>
      _reopen(Duration(milliseconds: (_resumePosition * 1000).round()));

  void _guardResumePosition(Duration duration) {
    if (_resumeGuardDone || _closed || _openedIndex != _index) return;
    _resumeGuardDone = true;
    final seconds = duration.inMilliseconds / 1000;
    if (_openedAt <= 0 || seconds <= 1) return;
    if (_openedAt >= seconds - 5 || _openedAt >= seconds * .95) {
      DiaryService.add(
        zh(
          '[Play] 续播位置 ${_openedAt.toStringAsFixed(1)}s 已接近片尾 '
          '${seconds.toStringAsFixed(1)}s，改为从头播放',
        ),
      );
      _openedAt = 0;
      _resumePosition = 0;
      unawaited(_kSeek(Duration.zero).catchError((Object _) {}));
    }
  }

  Future<void> _reopen(Duration target) async {
    var position = target.inMilliseconds / 1000;
    if (_lastDuration > 1 &&
        (position >= _lastDuration - 5 || position >= _lastDuration * .95)) {
      position = 0;
    }
    _openedAt = position;
    _resumeGuardDone = false;
    final plan = _plan;
    if (plan == null || plan.local || plan.url.isEmpty) {
      if (!local) await play(_index, position: position);
      return;
    }
    try {
      _health.reset();
      _staleAudio = false;
      await _openKernel(plan, position);
      _openedIndex = _index;
    } catch (_) {
      if (_closed) return;
      await play(_index, position: position);
    }
  }

  void _scheduleStandbyIdle() {
    _cancelStandbyIdle();
    if (_standby == null) return;
    _standbyIdleTimer = Timer(const Duration(minutes: 1), () {
      _standbyIdleTimer = null;
      if (_closed || _playIntent || _standbyIndex < 0) return;
      _dropStandby();
    });
  }

  void _cancelStandbyIdle() {
    _standbyIdleTimer?.cancel();
    _standbyIdleTimer = null;
  }

  Future<bool> seekTo(Duration target) async {
    if (!_usable || !ready) return false;
    _cancelResumeWatchdog();
    if (_seekInFlight) {
      // 已有 seek 進行緊：只記低最新目標，等佢完成先再 seek 一次。
      _pendingSeekTarget = target;
      _pendingSeekResult ??= Completer<bool>();
      return _pendingSeekResult!.future;
    }
    return _runSeek(target);
  }

  /// 順序執行 seek：每次只跑一個 player.seek()，跑完檢查有冇
  /// 後嚟記低嘅最新目標，有就再跑一次；中途換集（generation 變
  /// 咗）就丟棄待處理嘅目標，等緊嘅呼叫方攞 false。
  Future<bool> _runSeek(Duration firstTarget) async {
    _seekInFlight = true;
    final generation = _generation;
    var target = firstTarget;
    var result = false;
    final waiters = <Completer<bool>>[];
    try {
      while (true) {
        result = await _doSeek(target);
        final next = _pendingSeekTarget;
        if (next == null) break;
        _pendingSeekTarget = null;
        final waiting = _pendingSeekResult;
        _pendingSeekResult = null;
        if (waiting != null) waiters.add(waiting);
        if (generation != _generation) {
          // 中途換集：待處理嘅目標唔再跑，等緊嘅呼叫方攞 false。
          result = false;
          break;
        }
        target = next;
      }
    } finally {
      _seekInFlight = false;
      for (final waiter in waiters) {
        if (!waiter.isCompleted) waiter.complete(result);
      }
    }
    return result;
  }

  /// 單次 seek：行 player.seek()，一樣行返 _watchSeek（合併後嘅
  /// seek 亦一樣）。ticket 機制不變：每次 _doSeek 都 ++_seekSequence，
  /// 舊嘅 watchdog 會被新嘅 _watchSeek 取消／ticket 對唔上而失效。
  Future<bool> _doSeek(Duration target) async {
    if (!_usable || !ready) return false;
    final ticket = ++_seekSequence;
    final generation = _generation;
    danmaku.beginSeek();
    var succeeded = false;
    try {
      await _kSeek(target);
      succeeded = true;
    } catch (error) {
      DiaryService.add(zh('[Play] 跳转失败 目标=${target.inSeconds}s：$error'));
    } finally {
      if (!_closed && ticket == _seekSequence && generation == _generation) {
        danmaku.endSeek(succeeded ? target : kernelState.position);
      }
    }
    if (succeeded && ticket == _seekSequence) {
      // seek 去邊就記邊（含 0）：之後回退／恢復唔好用 seek 前
      // 嘅舊位置（position stream 對 0 唔更新 _resumePosition）。
      _resumePosition = target.inMilliseconds / 1000;
      _watchSeek(target);
    }
    return succeeded;
  }

  void _watchSeek(Duration target) {
    _seekWatchdog?.cancel();
    final ticket = _seekSequence;
    Duration? settled;
    _seekWatchdog = Timer(const Duration(milliseconds: 2500), () {
      if (!_seekWatchStillValid(ticket)) return;
      settled = kernelState.position;
      _seekWatchdog = Timer(const Duration(milliseconds: 2500), () {
        _seekWatchdog = null;
        if (!_seekWatchStillValid(ticket)) return;
        final position = kernelState.position;
        if ((position - target).abs() <= const Duration(seconds: 2)) return;
        if (position > settled! + const Duration(milliseconds: 800)) return;
        DiaryService.add(
          zh(
            '[Play] 跳转未生效 目标=${target.inSeconds}s '
            '位置=${position.inSeconds}s，重新打开当前线路',
          ),
        );
        unawaited(_reopen(target));
      });
    });
  }

  bool _seekWatchStillValid(int ticket) =>
      !_closed &&
      ticket == _seekSequence &&
      _playIntent &&
      _foreground &&
      !_loading &&
      _error == null;

  Duration? seekBy(int seconds) {
    final duration = kernelState.duration;
    if (!ready || duration <= Duration.zero) return null;
    final target = Duration(
      milliseconds: (kernelState.position.inMilliseconds + seconds * 1000)
          .clamp(0, duration.inMilliseconds),
    );
    unawaited(seekTo(target));
    return target;
  }

  Future<void> _setRate(double value) {
    _rates = _rates
        .catchError((Object _) {})
        .then((_) => _nativeHandle?.setRate(value) ?? player.setRate(value));
    return _rates.catchError((Object _) {});
  }

  void beginBoost() {
    if (!ready || _boostTimer != null || _boosting) return;
    _boostTimer = Timer(const Duration(milliseconds: 350), () {
      _boostTimer = null;
      if (_closed || !ready || !kernelState.playing || kernelState.completed) {
        return;
      }
      _boosting = true;
      unawaited(_setRate(_rate));
      _notify();
    });
  }

  void holdBoost() {
    if (!_usable || _boosting) return;
    _boostTimer?.cancel();
    _boostTimer = null;
    _boosting = true;
    unawaited(_setRate(_rate));
    _notify();
  }

  void setBoostLocked(bool locked) {
    if (_boostLocked == locked) return;
    if (locked) {
      holdBoost();
      _boostLocked = true;
      _notify();
    } else {
      _boostLocked = false;
      endBoost();
      _notify();
    }
  }

  void setLocked(bool locked) {
    if (_locked == locked) return;
    _locked = locked;
    _notify();
  }

  bool endBoost() {
    if (_boostLocked) return false;
    final boosted = _boosting;
    _boostTimer?.cancel();
    _boostTimer = null;
    _boosting = false;
    if (boosted) {
      unawaited(_setRate(_speed));
      _notify();
    }
    return boosted;
  }

  void setVolume(double value) {
    final volume = value.clamp(0.0, 100.0);
    if (volume > 0) {
      _unmutedVolume = volume;
      _volumeTimer?.cancel();
      _volumeTimer = Timer(const Duration(milliseconds: 500), _saveVolume);
    }
    _applyVolume(volume);
  }

  void _saveVolume() {
    _volumeTimer = null;
    unawaited(store.setPlayerVolume(_unmutedVolume).catchError((Object _) {}));
  }

  void _applyVolume(double volume) {
    _volume = volume.clamp(0.0, 100.0);
    if (_kernelKind == PlaybackKernel.mpv && !kernelState.playing) {
      _staleAudio = true;
    }
    unawaited(_nativeHandle?.setVolume(_volume) ?? player.setVolume(_volume));
  }

  double changeVolume(double delta) {
    // 用 session 記住嘅音量，唔用原生 ticker 嘅 stale state，
    // 連撳音量鍵先會逐格累加。
    final volume = (_volume + delta).clamp(0.0, 100.0);
    setVolume(volume);
    return volume;
  }

  double toggleMute() {
    final current = _volume;
    if (current > 0) _unmutedVolume = current;
    final target = current > 0 ? 0.0 : _unmutedVolume;
    _applyVolume(target);
    return target;
  }

  Future<void> _savePreferences(PlaybackPreferences preferences) async {
    if (!_usable) throw StateError(zh('当前用户已变更'));
    await store.setPlaybackPreferences(preferences);
    if (!_usable) throw StateError(zh('当前用户已变更'));
  }

  Future<void> setSpeed(double value) async {
    if (value == _speed) return;
    await _savePreferences(_preferences.copyWith(speed: value));
    _speed = value;
    _notify();
    if (!_boosting) await _setRate(value);
  }

  // media_kit 的 tracks 清單永遠在最前帶 auto/no 兩個偽軌道
  // （auto = 自動選第一條、no = 停用），不是媒體本身的軌道，
  // 顯示前必須剔除，否則單音軌也會變成三條（auto/no/真軌道）。
  static bool _realTrack(String id) => id != 'auto' && id != 'no';

  // 軌道降級（AVPlayer/ExoPlayer 一致）：原生核本身有 track
  // selection，但呢度嘅軌道型別同選單係 media_kit 形狀，未接
  // protocol 橋接之前回空、唔出死掣；外掛字幕同理唔載入。
  List<AudioTrack> get audioTracks {
    if (_kernelKind != PlaybackKernel.mpv) return const [];
    final seen = <String>{};
    return [
      for (final track in _player.state.tracks.audio)
        if (_realTrack(track.id) && seen.add(track.id)) track,
    ];
  }

  List<SubtitleTrack> get subtitleTracks {
    if (_kernelKind != PlaybackKernel.mpv) return const [];
    final seen = <String>{};
    return [
      for (final track in _player.state.tracks.subtitle)
        if (_realTrack(track.id) && seen.add(track.id)) track,
    ];
  }

  /// 已下載嘅外掛字幕（今集解析嗰陣模組申報嘅）：字幕選單除咗
  /// 內嵌軌，仲會列出呢啲，撳即經 SubtitleTrack.uri 載入。
  List<ExternalSubtitle> get externalSubtitles =>
      _kernelKind != PlaybackKernel.mpv
      ? const []
      : List.unmodifiable(_plan?.subtitles ?? const []);

  // 目前選中的是 auto 時，實際播放的是第一條（或標記 default 的）真軌道，
  // 界面高亮要對應到那一條，而不是 auto 偽軌道。
  AudioTrack get audioTrack {
    if (_kernelKind != PlaybackKernel.mpv) return AudioTrack.auto();
    final current = _player.state.track.audio;
    if (current.id != 'auto') return current;
    final real = audioTracks;
    if (real.isEmpty) return current;
    return real.firstWhere(
      (track) => track.isDefault == true,
      orElse: () => real.first,
    );
  }

  SubtitleTrack get subtitleTrack {
    if (_kernelKind != PlaybackKernel.mpv) return SubtitleTrack.auto();
    final current = _player.state.track.subtitle;
    if (current.id != 'auto') return current;
    final real = subtitleTracks;
    if (real.isEmpty) return current;
    return real.firstWhere(
      (track) => track.isDefault == true,
      orElse: () => real.first,
    );
  }

  int get audioDelayMs => _preferences.audioDelayMs;

  /// 音画同步只有 mpv 有 audio-delay；原生核唔出死掣。
  bool get audioDelaySupported => _kernelKind == PlaybackKernel.mpv;

  Future<void> setAudioTrack(AudioTrack track) async {
    if (_kernelKind != PlaybackKernel.mpv) return;
    await _player.setAudioTrack(track);
    _notify();
  }

  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    if (_kernelKind != PlaybackKernel.mpv) return;
    await _player.setSubtitleTrack(track);
    _notify();
  }

  Future<void> setAudioDelay(int ms) async {
    if (ms == _preferences.audioDelayMs) return;
    await _savePreferences(_preferences.copyWith(audioDelayMs: ms));
    _applyAudioDelay();
    _notify();
  }

  void _applyAudioDelay() {
    final value = (_preferences.audioDelayMs / 1000).toStringAsFixed(3);
    for (final target in [_player, ?_standby]) {
      final platform = target.platform;
      if (platform is! NativePlayer) continue;
      unawaited(
        platform.setProperty('audio-delay', value).catchError((Object _) {}),
      );
    }
  }

  Future<void> setVideoFit(VideoFit value) async {
    if (value == _videoFit) return;
    final previous = _videoFit;
    _videoFit = value;
    _applyVideoGravity();
    _notify();
    try {
      await _savePreferences(_preferences);
    } catch (_) {
      if (_videoFit == value) {
        _videoFit = previous;
        _applyVideoGravity();
        _notify();
      }
      rethrow;
    }
  }

  Future<void> setQuality(int value) async {
    if (value == _quality) return;
    await _savePreferences(_preferences.copyWith(quality: value));
    _quality = value;
    _preloader.clear();
    _notify();
    if (_plan?.local == true) return;
    await play(
      _index,
      position: currentPosition,
      playWhenReady: _error != null || _playIntent,
    );
  }

  /// 显示一条几秒后自动消失的线路提示。
  void _setRouteNotice(String text) {
    _routeNoticeTimer?.cancel();
    _routeNotice = text;
    _notify();
    _routeNoticeTimer = Timer(const Duration(seconds: 4), () {
      _routeNotice = null;
      _notify();
    });
  }

  /// 手动切换线路：走与自动恢复同一条通道（先存进度、保留旧会话、装上新会话），
  /// 进度保留，切完给一条文字提示。
  Future<void> selectRoute(int route) async {
    final current = _plan;
    if (_closed || _switchingRoute || current == null || current.local) return;
    if (!_usable || route < 0 || route >= routeCount) return;
    if (route == current.routeIndex) return;
    _switchingRoute = true;
    _routeRequest = route;
    _setRouteNotice(zh('正在切换到线路 ${route + 1}/$routeCount'));
    try {
      await play(
        _index,
        position: currentPosition,
        recovery: PlaybackRecoveryAction.alternative,
        playWhenReady: _error != null || _playIntent,
      );
      // 用户手动换线不该算进「自动恢复已试过几条备线」的次数。
      _recovery.reset();
    } finally {
      _routeRequest = null;
      _switchingRoute = false;
      _notify();
    }
  }

  Future<void> toggleDanmaku() async {
    if (!danmakuSupported) return;
    final enabled = !_danmakuEnabled;
    await _savePreferences(_preferences.copyWith(danmaku: enabled));
    _danmakuEnabled = enabled;
    danmaku.setEnabled(enabled);
    _syncDanmaku();
    _notify();
  }

  Future<void> setDanmakuScale(double value) async {
    final scale = value.clamp(danmakuScaleMin, danmakuScaleMax);
    await _savePreferences(_preferences.copyWith(danmakuScale: scale));
    _notify();
  }

  Future<void> setDanmakuColor(int value) async {
    await _savePreferences(_preferences.copyWith(danmakuColor: value));
    _notify();
  }

  Future<void> setDanmakuOpacity(double value) async {
    final opacity = value.clamp(.1, 1.0);
    await _savePreferences(_preferences.copyWith(danmakuOpacity: opacity));
    _notify();
  }

  Future<void> setDanmakuBold(bool value) async {
    await _savePreferences(_preferences.copyWith(danmakuBold: value));
    _notify();
  }

  Future<void> setDanmakuStroke(double value) async {
    final stroke = value.clamp(danmakuStrokeMin, danmakuStrokeMax);
    await _savePreferences(_preferences.copyWith(danmakuStroke: stroke));
    _notify();
  }

  Future<void> setDanmakuShadow(double value) async {
    final shadow = value.clamp(danmakuShadowMin, danmakuShadowMax);
    await _savePreferences(_preferences.copyWith(danmakuShadow: shadow));
    _notify();
  }

  Future<void> setDanmakuSpeed(double value) async {
    final speed = value.clamp(danmakuSpeedMin, danmakuSpeedMax);
    await _savePreferences(_preferences.copyWith(danmakuSpeed: speed));
    _notify();
  }

  Future<void> setDanmakuCoverage(DanmakuCoverage value) async {
    await _savePreferences(_preferences.copyWith(danmakuCoverage: value));
    _notify();
  }

  Future<void> setDanmakuMerge(DanmakuMerge value) async {
    await _savePreferences(_preferences.copyWith(danmakuMerge: value));
    _notify();
  }

  Future<void> setDanmakuWords(List<String> words) async {
    final normalized = normalizeDanmakuWords(words);
    await _savePreferences(_preferences.copyWith(danmakuWords: normalized));
    _notify();
  }

  void setForeground(bool visible) {
    if (_closed) return;
    _setVisible(visible);
    final foreground = visible || _backgroundPlayback;
    if (_foreground == foreground) return;
    DiaryService.add(
      foreground ? zh('[Play] 应用回到前台') : zh('[Play] 应用不可见，暂停播放'),
    );
    _foreground = foreground;
    _health.reset();
    _sync();
    if (!foreground) {
      endBoost();
      _playIntent = false;
      _pausedSince = DateTime.now();
      _cancelResumeWatchdog();
      _cancelStandbyIdle();
      _dropStandby();
      _preloader.clear();
      unawaited(_kPause());
      unawaited(saveProgress());
    } else {
      _holdNetworkSpeed();
      if (_pendingError) _queueRecovery('foreground_pending_error');
    }
  }

  void _setVisible(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    if (!visible && _backgroundPlayback) {
      DiaryService.add(zh('[Play] 应用不可见，后台继续播放'));
    }
    if (!Platform.isIOS) return;
    if (visible) {
      _dropStandby();
      _preloader.clear();
    }
    for (final target in [_player, ?_standby]) {
      final platform = target.platform;
      if (platform is! NativePlayer) continue;
      unawaited(
        platform
            .setProperty('vid', _videoHidden ? 'no' : 'auto')
            .catchError((Object _) {}),
      );
    }
  }

  Future<void> saveProgress({bool quiet = false}) async {
    if (!_engaged || _openedIndex < 0 || store.profileEpoch != _epoch) return;
    final position = kernelState.position.inMilliseconds / 1000;
    var duration = kernelState.duration.inMilliseconds / 1000;
    if (duration <= 0 && _lastDuration > 0) duration = _lastDuration;
    if (position < .1) return;
    final key = '${detail.drama.id}:$_openedIndex:$position:$duration';
    if (_savedProgressKey == key &&
        _saveWarning == null &&
        (quiet || !_savedQuietly)) {
      return;
    }
    final entry = WatchEntry(
      drama: repository.catalogUpdates.current(detail.drama),
      episode: detail.episodes[_openedIndex].number,
      position: position,
      duration: duration,
      updatedAt: DateTime.now(),
    );
    try {
      await store.saveWatch(entry, quiet: quiet);
      _savedProgressKey = key;
      _savedQuietly = quiet;
      if (_saveWarning != null) {
        _saveWarning = null;
        _notify();
      }
    } catch (_) {
      if (_saveWarning == null) {
        _saveWarning = zh('观看进度尚未保存，请检查存储空间后重试。');
        _notify();
      }
    }
  }

  @override
  void dispose() {
    unawaited(saveProgress());
    _closed = true;
    _generation++;
    store.removeListener(_accessChanged);
    store.removeListener(_syncDanmakuOptions);
    store.removeListener(_syncMedia);
    MediaControls.instance.release(this);
    _saveTimer?.cancel();
    _healthTimer?.cancel();
    _errorTimer?.cancel();
    _boostTimer?.cancel();
    _stallTimer?.cancel();
    _seekWatchdog?.cancel();
    _volumeTimer?.cancel();
    _sleepTimer?.cancel();
    _standbyIdleTimer?.cancel();
    _resumeTimer?.cancel();
    _routeNoticeTimer?.cancel();
    if (_volumeTimer != null) _saveVolume();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _noPictureTimer?.cancel();
    // 原生內核同 kernel streams 喺呢度先釋放（唔係 _bind）：
    // 先取消訂閱免 dispose 期間 error 回呼，再 dispose handle。
    for (final subscription in _nativeSubscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_kernelStates.close());
    unawaited(_kernelErrors.close());
    // 原生 autoPiP 旗跨 session 保留，唔熄嘅話下個 session
    // 未經設定就會自動入 PiP（feed／電視／關閉設定都照入）。
    unawaited(_av?.setAutoPictureInPicture(false));
    danmaku.dispose();
    _preloader.dispose();
    final session = _plan?.session ?? '';
    unawaited(_release(session));
    final standbyPlan = _standbyPlan;
    if (standbyPlan != null) unawaited(_release(standbyPlan.session));
    final standby = _standby;
    unawaited(_loader.close().catchError((Object _) {}));
    unawaited(
      _operations.catchError((Object _) {}).then((_) async {
        await _rates.catchError((Object _) {});
        // 原生 handle 等 operations 行完先 dispose，唔好 operation
        // 之後再 open 一個無 session 嘅原生 player 出嚟出聲。
        for (final handle in _nativeHandles.values) {
          await handle.dispose().catchError((Object _) {});
        }
        await player.dispose();
        await standby?.dispose();
      }),
    );
    super.dispose();
  }
}

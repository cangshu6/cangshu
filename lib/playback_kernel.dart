import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'models.dart';
import 'playback_preferences.dart';
import 'zh_script.dart';

/// 播放內核。泛用申報：邊個平台有邊啲內核由 [playbackKernelsFor] 話事，
/// 設定頁同 PlaybackSession 只睇申報結果；加新內核只需加 enum 值＋
/// 申報表一行＋資格判定＋handle，設定頁自動出現。
enum PlaybackKernel {
  avplayer('AVPlayer'),
  exoplayer('ExoPlayer'),
  mpv('mpv');

  const PlaybackKernel(this.label);

  final String label;
}

/// 平台內核申報，順序即預設優先序（見 [orderedKernels]）。
/// iOS/macOS：AVPlayer＋mpv；Android：ExoPlayer＋mpv；其餘 mpv only。
/// 直播唔經 PlaybackSession（live 頁自己開 mpv），維持 mpv，唔入呢度。
List<PlaybackKernel> playbackKernelsFor(TargetPlatform platform) =>
    switch (platform) {
      TargetPlatform.iOS || TargetPlatform.macOS => const [
        PlaybackKernel.avplayer,
        PlaybackKernel.mpv,
      ],
      TargetPlatform.android => const [
        PlaybackKernel.exoplayer,
        PlaybackKernel.mpv,
      ],
      _ => const [PlaybackKernel.mpv],
    };

List<PlaybackKernel> availablePlaybackKernels() =>
    playbackKernelsFor(defaultTargetPlatform);

/// 內核對應嘅優先選項；加新內核喺呢度加映射，設定頁自動跟。
KernelPriority? priorityForKernel(PlaybackKernel kernel) => switch (kernel) {
  PlaybackKernel.avplayer => KernelPriority.avplayerFirst,
  PlaybackKernel.exoplayer => KernelPriority.exoplayerFirst,
  PlaybackKernel.mpv => KernelPriority.mpvFirst,
};

/// 按用戶優先排序申報咗嘅內核。
/// 預設邏輯（寫明，唔靠估）：優先內核唔喺申報表（例如 Android 存檔
/// 係預設/同步過嚟嘅 avplayerFirst、iOS 存檔係 exoplayerFirst）就
/// 唔郁申報順序，申報表第一個行先——Android 即 ExoPlayer 優先、
/// iOS/macOS 即 AVPlayer 優先。用戶喺設定頁揀過 mpvFirst 先會 mpv 行先。
List<PlaybackKernel> orderedKernels(
  KernelPriority priority,
  List<PlaybackKernel> available,
) {
  final first = switch (priority) {
    KernelPriority.avplayerFirst => PlaybackKernel.avplayer,
    KernelPriority.exoplayerFirst => PlaybackKernel.exoplayer,
    KernelPriority.mpvFirst => PlaybackKernel.mpv,
  };
  return [
    if (available.contains(first)) first,
    for (final kernel in available)
      if (kernel != first) kernel,
  ];
}

/// 怪源判定結果：原生內核開播前合唔合資格，唔合資格直接用 mpv，
/// 唔等死畫面、唔算失敗、唔觸發回退計數。
class KernelEligibility {
  const KernelEligibility(this.eligible, this.reason);

  final bool eligible;
  final String reason;
}

/// 舊名保留，AV 判定呼叫方唔使改。
typedef AvPlayerEligibility = KernelEligibility;

String _extensionOf(String path) {
  final clean = path.split('?').first.split('#').first;
  final name = clean.split('/').last;
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

bool _isLoopback(Uri uri) {
  final host = uri.host.toLowerCase();
  return host == 'localhost' ||
      InternetAddress.tryParse(host)?.isLoopback == true;
}

const _avLocalExtensions = {
  'mp4',
  'm4v',
  'mov',
  'mp3',
  'm4a',
  'aac',
  'wav',
  'aiff',
};

/// 開播前判定。依據見架構報告 §4：
/// - decryptionKey 非空（raw key/CENC）→ mpv；標準 AES-128 HLS 經代理可播。
/// - headers 非空且非 loopback 代理 → mpv（header/cookie 傳播無保證）。
/// - loopback 代理（PNG 包裝已剝頭、headers 已用喺拉源）→ AVPlayer。
/// - http/https 遠端無 headers → AVPlayer 試播，失敗自動回退。
/// - 本地檔只認 AVFoundation 原生容器，其餘（mkv/avi/flv/ts/m3u8 檔）→ mpv。
AvPlayerEligibility avPlayerEligibility(PlaybackPlan plan) {
  if (plan.subtitles.isNotEmpty) {
    // 原生核唔載入外掛字幕（.srt/.ass sidecar）；有字幕嘅 plan
    // 直接 mpv，唔好靜靜無咗字幕。
    return const KernelEligibility(false, 'external_subtitles');
  }
  if (plan.decryptionKey.isNotEmpty) {
    return const KernelEligibility(false, 'decryption_key');
  }
  final uri = Uri.tryParse(plan.url);
  if (uri == null || plan.url.isEmpty) {
    return const KernelEligibility(false, 'empty_url');
  }
  if (uri.scheme == 'file' || plan.local) {
    final path = uri.scheme == 'file' ? uri.path : plan.url;
    final extension = _extensionOf(path);
    return _avLocalExtensions.contains(extension)
        ? const KernelEligibility(true, 'local_native')
        : const KernelEligibility(false, 'local_container');
  }
  if (uri.scheme != 'http' && uri.scheme != 'https') {
    return const KernelEligibility(false, 'scheme');
  }
  if (_isLoopback(uri)) {
    return const KernelEligibility(true, 'loopback_proxy');
  }
  if (plan.headers.isNotEmpty) {
    return const KernelEligibility(false, 'headers_direct');
  }
  // AVFoundation 唔食嘅容器直連必死，唔好試完 12 秒先回退。
  const unsupported = {'mkv', 'flv', 'avi', 'rmvb', 'wmv', 'ts', 'mpd'};
  if (unsupported.contains(_extensionOf(uri.path))) {
    return const KernelEligibility(false, 'remote_container');
  }
  return const KernelEligibility(true, 'remote_plain');
}

const _exoLocalExtensions = {
  'mp4',
  'm4v',
  'mov',
  'mp3',
  'm4a',
  'aac',
  'wav',
  'flac',
  'ogg',
  'opus',
};

/// ExoPlayer 開播前判定，口徑同 AVPlayer 一致，差別：
/// - headers 直連合資格：DefaultHttpDataSource 嘅
///   defaultRequestProperties 會帶去 manifest／分片／key 請求，
///   唔似 AVPlayer 傳播無保證（原生側每集重建 data source factory）。
/// - decryptionKey 非空（raw key）→ mpv；標準 AES-128 HLS 由
///   media3-exoplayer-hls 處理，合資格。
/// - loopback 代理 → ExoPlayer（同 AV）。
/// - 本地檔只認 Media3 progressive extractor 穩陣嘅容器
///   （mp4/m4v/mov＋音訊）；mkv/flv/ts/avi/m3u8 本地檔 → mpv
///   （FLV 唔可 seek、TS/AVI extractor 支援弱，唔好試完先回退）。
/// - 遠端 .mpd/.ism（DASH/SmoothStreaming）無加對應模組 → mpv，
///   唔好明知播唔到都試。遠端其他容器照試，失敗回退。
/// - scheme 非 http/https/file → mpv。
KernelEligibility exoPlayerEligibility(PlaybackPlan plan) {
  if (plan.subtitles.isNotEmpty) {
    return const KernelEligibility(false, 'external_subtitles');
  }
  if (plan.decryptionKey.isNotEmpty) {
    return const KernelEligibility(false, 'decryption_key');
  }
  final uri = Uri.tryParse(plan.url);
  if (uri == null || plan.url.isEmpty) {
    return const KernelEligibility(false, 'empty_url');
  }
  if (uri.scheme == 'file' || plan.local) {
    final path = uri.scheme == 'file' ? uri.path : plan.url;
    return _exoLocalExtensions.contains(_extensionOf(path))
        ? const KernelEligibility(true, 'local_native')
        : const KernelEligibility(false, 'local_container');
  }
  if (uri.scheme != 'http' && uri.scheme != 'https') {
    return const KernelEligibility(false, 'scheme');
  }
  if (_isLoopback(uri)) {
    return const KernelEligibility(true, 'loopback_proxy');
  }
  final extension = _extensionOf(uri.path);
  if (extension == 'mpd' || extension == 'ism' || extension == 'ismc') {
    return const KernelEligibility(false, 'dash_smooth_unsupported');
  }
  // Media3 progressive extractor 唔支援呢啲容器（mkv 有 extractor，照試）。
  if (const {'flv', 'avi', 'rmvb', 'wmv'}.contains(extension)) {
    return const KernelEligibility(false, 'remote_container');
  }
  if (plan.headers.isNotEmpty) {
    return const KernelEligibility(true, 'headers_direct');
  }
  return const KernelEligibility(true, 'remote_plain');
}

/// 單一內核資格入口；mpv 永遠合資格（兜底）。
KernelEligibility kernelEligibility(PlaybackKernel kernel, PlaybackPlan plan) =>
    switch (kernel) {
      PlaybackKernel.avplayer => avPlayerEligibility(plan),
      PlaybackKernel.exoplayer => exoPlayerEligibility(plan),
      PlaybackKernel.mpv => const KernelEligibility(true, 'mpv_fallback'),
    };

/// 揀今次用邊個內核：按優先順序，第一個合資格嘅。
/// [force] 係回退時指定嘅內核，仍然要過合資格判定（唔合資格就唔回退去）。
PlaybackKernel chooseKernel({
  required KernelPriority priority,
  required List<PlaybackKernel> available,
  required PlaybackPlan plan,
  PlaybackKernel? force,
}) {
  bool usable(PlaybackKernel kernel) =>
      kernelEligibility(kernel, plan).eligible;
  if (force != null && available.contains(force) && usable(force)) {
    return force;
  }
  for (final kernel in orderedKernels(priority, available)) {
    if (usable(kernel)) return kernel;
  }
  return PlaybackKernel.mpv;
}

/// 回退計數：每集每 plan 只回退一次，唔無限循環。換集/換線路時 reset。
class KernelFallback {
  bool _used = false;

  bool get used => _used;

  void reset() => _used = false;

  /// 失敗後應該回退去邊個內核；無得回退（已用過/得一個內核/目標唔合資格）
  /// 回 null，交返現有 recovery/error 路徑。
  PlaybackKernel? next({
    required PlaybackKernel current,
    required List<PlaybackKernel> available,
    required PlaybackPlan plan,
  }) {
    if (_used) return null;
    for (final kernel in available) {
      if (kernel == current) continue;
      if (!kernelEligibility(kernel, plan).eligible) continue;
      _used = true;
      return kernel;
    }
    return null;
  }
}

/// 統一播放狀態快照，UI 同 session 只讀呢個，唔再直接讀 media_kit state。
class KernelState {
  const KernelState({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.buffer = Duration.zero,
    this.playing = false,
    this.buffering = false,
    this.completed = false,
    this.volume = 100,
    this.rate = 1,
    this.videoSize,
    this.audioOnly = false,
  });

  final Duration position;
  final Duration duration;
  final Duration buffer;
  final bool playing;
  final bool buffering;
  final bool completed;

  /// 0–100，同現有 mpv 音量刻度一致。
  final double volume;
  final double rate;
  final Size? videoSize;

  /// 原生核按軌道判定嘅純音頻（ExoPlayer currentTracks 無視頻軌）；
  /// 唔可以用 videoSize==null 代替，未出首幀都係 null。AV/mpv 唔填。
  final bool audioOnly;

  KernelState copyWith({
    Duration? position,
    Duration? duration,
    Duration? buffer,
    bool? playing,
    bool? buffering,
    bool? completed,
    double? volume,
    double? rate,
    Size? videoSize,
    bool? audioOnly,
  }) => KernelState(
    position: position ?? this.position,
    duration: duration ?? this.duration,
    buffer: buffer ?? this.buffer,
    playing: playing ?? this.playing,
    buffering: buffering ?? this.buffering,
    completed: completed ?? this.completed,
    volume: volume ?? this.volume,
    rate: rate ?? this.rate,
    videoSize: videoSize ?? this.videoSize,
    audioOnly: audioOnly ?? this.audioOnly,
  );

  @override
  bool operator ==(Object other) =>
      other is KernelState &&
      other.position == position &&
      other.duration == duration &&
      other.buffer == buffer &&
      other.playing == playing &&
      other.buffering == buffering &&
      other.completed == completed &&
      other.volume == volume &&
      other.rate == rate &&
      other.videoSize == videoSize &&
      other.audioOnly == audioOnly;

  @override
  int get hashCode => Object.hash(
    position,
    duration,
    buffer,
    playing,
    buffering,
    completed,
    volume,
    rate,
    videoSize,
    audioOnly,
  );
}

/// 由 KernelState stream 派生嘅分欄 stream，形狀對齊舊 player.stream 用法。
class KernelStreams {
  KernelStreams(this._source, this.error);

  final Stream<KernelState> _source;
  final Stream<String> error;

  Stream<Duration> get position =>
      _source.map((state) => state.position).distinct();
  Stream<Duration> get duration =>
      _source.map((state) => state.duration).distinct();
  Stream<Duration> get buffer =>
      _source.map((state) => state.buffer).distinct();
  Stream<bool> get playing => _source.map((state) => state.playing).distinct();
  Stream<bool> get buffering =>
      _source.map((state) => state.buffering).distinct();
  Stream<bool> get completed =>
      _source.map((state) => state.completed).distinct();
  Stream<double> get volume => _source.map((state) => state.volume).distinct();
  Stream<double> get rate => _source.map((state) => state.rate).distinct();
}

/// 開播後長時間無畫面判定：開播 [timeout] 後仍無 videoSize 且 position
/// 無前進（audio 集豁免畫面要求，只睇 position），當失敗觸發回退。
bool kernelNoPicture({
  required KernelState state,
  required Duration elapsed,
  required bool audio,
  required bool playIntent,
  Duration startPosition = Duration.zero,
  Duration timeout = const Duration(seconds: 12),
}) {
  if (!playIntent || elapsed < timeout || state.completed) return false;
  // 慢源仲 buffering 而且 buffer 已經喺 position 前面：係慢唔係死，
  // 唔好誤殺；session 會再 arm watchdog 之後再判，停滯另有 health 檢測。
  if (state.buffering &&
      state.buffer > state.position + const Duration(seconds: 2)) {
    return false;
  }
  // 用開播後前進量判定，唔用絕對位置：續播喺 600 秒但一格都無郁
  // 一樣係死；audio 集前進咗就唔使畫面。
  final advanced = state.position - startPosition;
  if (advanced > const Duration(seconds: 1)) {
    return !audio && !state.audioOnly && state.videoSize == null;
  }
  return true;
}

/// 內核操作介面。mpv 同 AVPlayer 各一份實作，session 經呢度派命令。
abstract class PlaybackKernelHandle {
  PlaybackKernel get kind;
  KernelState get state;
  Stream<KernelState> get stream;
  Stream<String> get errors;

  /// 呢個 handle 而家係咪真係揸住底層 player。原生核係單例，
  /// 另一個 session（詳情預開疊頁、預告片）open 咗就會搶走；
  /// 唔係 current 嗰陣 play/pause/seek 唔可以照派（會控制錯劇），
  /// session 要重新 open 自己嗰集先再播。mpv 每 session 一個
  /// Player，永遠 current。
  bool get isCurrent;

  Future<void> open(
    PlaybackPlan plan, {
    required double positionSeconds,
    required bool play,
    required double volume,
    required double rate,
  });
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration target);
  Future<void> setRate(double rate);
  Future<void> setVolume(double volume);
  Future<void> stop();
  Future<void> dispose();
}

/// mpv 實作：包現有 media_kit Player（identity 由 session 管理，standby
/// swap 換 Player 時經 getter 跟住換）。
class MpvKernelHandle implements PlaybackKernelHandle {
  MpvKernelHandle(this._player, this._stateOf);

  final Player Function() _player;
  final KernelState Function(Player) _stateOf;

  @override
  PlaybackKernel get kind => PlaybackKernel.mpv;

  @override
  bool get isCurrent => true;

  @override
  KernelState get state => _stateOf(_player());

  @override
  Stream<KernelState> get stream => _player().stream.position.map((_) => state);

  @override
  Stream<String> get errors => _player().stream.error;

  @override
  Future<void> open(
    PlaybackPlan plan, {
    required double positionSeconds,
    required bool play,
    required double volume,
    required double rate,
  }) => _player().open(
    Media(
      plan.url,
      httpHeaders: plan.headers,
      start: positionSeconds > 0
          ? Duration(milliseconds: (positionSeconds * 1000).round())
          : null,
    ),
    play: play,
  );

  @override
  Future<void> play() => _player().play();

  @override
  Future<void> pause() => _player().pause();

  @override
  Future<void> seek(Duration target) => _player().seek(target);

  @override
  Future<void> setRate(double rate) => _player().setRate(rate);

  @override
  Future<void> setVolume(double volume) => _player().setVolume(volume);

  @override
  Future<void> stop() => _player().stop();

  @override
  Future<void> dispose() => _player().dispose();
}

/// 原生 channel 內核共用實作：AVPlayer（iOS/macOS）同 ExoPlayer
/// （Android）行同一 protocol——MethodChannel 命令
/// open/play/pause/seek/setRate/setVolume/stop/dispose，
/// EventChannel 事件 {type:state,...}／{type:error,message}，
/// 欄位同 AV 原生側一致。原生側各自單例 player＋platform view。
/// open 失敗 throw，俾 session 回退 mpv；其他命令失敗靜默
/// （唔好因為 pause 失敗觸發回退）。
abstract class _ChannelKernelHandle implements PlaybackKernelHandle {
  _ChannelKernelHandle({
    required String channelName,
    MethodChannel? channel,
    Stream<dynamic>? events,
  }) : _channel = channel ?? MethodChannel(channelName),
       _eventSource = events != null
           ? (() {
               final broadcast = events.asBroadcastStream();
               return () => broadcast;
             })()
           : (() =>
                 EventChannel('$channelName/events').receiveBroadcastStream()) {
    _latest[_registryKey] = this;
    _subscribe();
  }

  final MethodChannel _channel;
  final Stream<dynamic> Function() _eventSource;

  String get _registryKey => _channel.name;

  // 原生 player 係單例，跨 session 共用：舊 session dispose 嘅 stop
  // 同新 session open 要排隊，唔好舊 stop 後到殺咗新播放（⇄切源/
  // 換劇快速重入）。按 channel 名分隊，AV/Exo 互不影響。
  static final _queues = <String, Future<void>>{};

  // 單例 ownership：最後 open 嘅 handle 先係 owner，佢嘅命令先
  // 派去原生；俾人搶走嘅舊 handle（詳情預開疊頁、預告片壓住
  // 預開 session）play/pause/seek 一律唔派，唔好控制錯劇。
  // _latest 係最後訂閱 EventChannel 嘅 handle：EventChannel
  // handler 同原生 eventSink 都係單例，舊 handle dispose 時
  // cancel 訂閱會連新 handle 嘅事件一齊熄，所以唔係 latest
  // 嘅 handle dispose 唔可以 cancel；open 時唔係 latest 就
  // 重新訂閱搶返事件流。
  static final _owners = <String, _ChannelKernelHandle>{};
  static final _latest = <String, _ChannelKernelHandle>{};

  @override
  bool get isCurrent =>
      !_disposed &&
      identical(_owners[_registryKey], this) &&
      identical(_latest[_registryKey], this);

  void _subscribe() {
    _subscription = _eventSource().listen(
      _onEvent,
      onError: (Object error) => _errors.add(error.toString()),
    );
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    final next = (_queues[_registryKey] ?? Future<void>.value())
        .catchError((Object _) {})
        .then((_) => operation());
    _queues[_registryKey] = next;
    return next;
  }

  final _states = StreamController<KernelState>.broadcast();
  final _errors = StreamController<String>.broadcast();
  late StreamSubscription<dynamic> _subscription;
  KernelState _state = const KernelState();
  bool _disposed = false;

  @override
  KernelState get state => _state;

  @override
  Stream<KernelState> get stream => _states.stream;

  @override
  Stream<String> get errors => _errors.stream;

  void _onEvent(dynamic raw) {
    if (_disposed || raw is! Map) return;
    final event = raw.map((key, value) => MapEntry(key.toString(), value));
    switch (event['type']) {
      case 'error':
        _errors.add(event['message']?.toString() ?? zh('播放失败'));
      case 'state':
        Duration ms(String key) {
          final value = (event[key] as num? ?? 0).round();
          return Duration(milliseconds: value < 0 ? 0 : value);
        }
        final width = (event['videoWidth'] as num? ?? 0).toDouble();
        final height = (event['videoHeight'] as num? ?? 0).toDouble();
        final position = ms('positionMs');
        final duration = ms('durationMs');
        final rate = (event['rate'] as num? ?? 0).toDouble();
        _state = KernelState(
          position: position,
          duration: duration,
          buffer: ms('bufferMs'),
          playing: event['playing'] == true,
          buffering: event['buffering'] == true,
          // 播完之後 seek 返去中間，原生 completed 旗可能未清；
          // 位置明顯未到尾就唔算 completed，唔好卡死重播/續播判定。
          completed:
              event['completed'] == true &&
              !(duration > Duration.zero &&
                  position < duration - const Duration(seconds: 2)),
          volume: (event['volume'] as num? ?? 100).toDouble().clamp(0, 100),
          // rate=0 多數係原生暫停語意，唔係用戶揀咗 0 倍速，保留舊值。
          rate: rate > 0 ? rate : _state.rate,
          videoSize: width > 0 && height > 0 ? Size(width, height) : null,
          audioOnly: event['audioOnly'] == true,
        );
        _states.add(_state);
    }
  }

  Future<void> _invoke(String method, [Map<String, Object?>? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } catch (_) {
      // 非 open 命令失敗靜默（原生未註冊、binding 未初始化等）；
      // open 另行處理，失敗 throw 俾 session 回退。
    }
  }

  @override
  Future<void> open(
    PlaybackPlan plan, {
    required double positionSeconds,
    required bool play,
    required double volume,
    required double rate,
  }) async {
    // 搶返單例：owner 同事件流一齊攞返，唔好開咗自己嗰集但
    // state 事件仲去緊另一個 handle（位置凍結、播完唔跳集）。
    _owners[_registryKey] = this;
    if (!identical(_latest[_registryKey], this)) {
      _latest[_registryKey] = this;
      unawaited(_subscription.cancel().catchError((Object _) {}));
      _subscribe();
    }
    _state = KernelState(
      position: Duration(milliseconds: (positionSeconds * 1000).round()),
      volume: volume,
      rate: rate,
    );
    _states.add(_state);
    // 本地下載 plan 嘅 url 係裸檔案路徑（Go localPlan），AVPlayer
    // URL(string:) 對裸路徑/中文/空格路徑會失敗；轉 file URI 先傳。
    final url = plan.local && !plan.url.startsWith('file://')
        ? Uri.file(plan.url).toString()
        : plan.url;
    // headers 照傳俾原生：AVPlayer 合資格 plan 直連本來無 headers
    // （loopback 代理已用嚟拉源，傳多份無害，同 mpv 行為一致）；
    // ExoPlayer 直連靠呢份 headers 帶去 manifest／分片。
    await _enqueue(
      () => _channel.invokeMethod<void>('open', {
        'url': url,
        'headers': plan.headers,
        'startMs': (positionSeconds * 1000).round(),
        'play': play,
        'volume': volume / 100,
        'rate': rate,
      }),
    );
  }

  // 俾人搶走單例之後嘅命令一律唔派：舊 session 嘅 pause/seek
  // 唔可以掂到而家播緊嗰劇。stop 同理（換集 _kStop 掃晒所有
  // handle，唔可以停咗人哋嗰集）；自己係 owner 先停。
  bool get _ownsPlayer => identical(_owners[_registryKey], this);

  @override
  Future<void> play() => _ownsPlayer ? _invoke('play') : Future<void>.value();

  @override
  Future<void> pause() => _ownsPlayer ? _invoke('pause') : Future<void>.value();

  @override
  Future<void> seek(Duration target) => _ownsPlayer
      ? _invoke('seek', {'positionMs': target.inMilliseconds})
      : Future<void>.value();

  @override
  Future<void> setRate(double rate) =>
      _ownsPlayer ? _invoke('setRate', {'rate': rate}) : Future<void>.value();

  @override
  Future<void> setVolume(double volume) => _ownsPlayer
      ? _invoke('setVolume', {'volume': volume / 100})
      : Future<void>.value();

  @override
  Future<void> stop() => _ownsPlayer ? _invoke('stop') : Future<void>.value();

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    // 原生 player 單例留返下個 session 重用，只 stop 唔 dispose；
    // 經 queue 排喺新 session open 之前，唔會殺錯。已經俾人
    // 搶走就唔好 stop 人哋嗰集。
    if (_ownsPlayer) {
      _owners.remove(_registryKey);
      await _enqueue(() => _invoke('stop'));
    }
    // 唔係 latest 唔可以 cancel：EventChannel handler 同原生
    // sink 都係單例，cancel 會熄埋而家嗰個 handle 嘅事件流。
    if (identical(_latest[_registryKey], this)) {
      _latest.remove(_registryKey);
      await _subscription.cancel();
    }
    await _states.close();
    await _errors.close();
  }
}

/// AVPlayer 實作（channel `duanju/avplayer`，viewType
/// `duanju/avplayer_view`）。
class AvPlayerKernelHandle extends _ChannelKernelHandle {
  AvPlayerKernelHandle({super.channel, super.events})
    : super(channelName: 'duanju/avplayer');

  @override
  PlaybackKernel get kind => PlaybackKernel.avplayer;

  /// 画面比例：Dart OverflowBox 已按 videoFit 定盒，stretch／
  /// 4:3／16:9 盒比例唔等於片源比例，原生要 .resize 拉伸填盒，
  /// 唔好 resizeAspectFill 裁切（同 mpv BoxFit.fill 口徑一致）。
  Future<void> setVideoGravity({required bool stretch}) => _ownsPlayer
      ? _invoke('setVideoGravity', {'stretch': stretch})
      : Future<void>.value();

  /// AirPlay 路由選擇（AVRoutePickerView）。
  Future<void> showRoutePicker() =>
      _ownsPlayer ? _invoke('showRoutePicker') : Future<void>.value();

  /// 系統畫中畫 start/stop＋自動進入（iOS）。
  Future<void> startPictureInPicture() =>
      _ownsPlayer ? _invoke('startPictureInPicture') : Future<void>.value();
  Future<void> stopPictureInPicture() =>
      _ownsPlayer ? _invoke('stopPictureInPicture') : Future<void>.value();
  Future<void> setAutoPictureInPicture(bool enabled) => _ownsPlayer
      ? _invoke('setAutoPictureInPicture', {'enabled': enabled})
      : Future<void>.value();
}

/// ExoPlayer 實作（channel `duanju/exoplayer`，viewType
/// `duanju/exoplayer_view`）。Android PiP 係 Activity 級、投屏行
/// Go core cast，唔經呢個 handle（見架構報告）。
class ExoPlayerKernelHandle extends _ChannelKernelHandle {
  ExoPlayerKernelHandle({super.channel, super.events})
    : super(channelName: 'duanju/exoplayer');

  @override
  PlaybackKernel get kind => PlaybackKernel.exoplayer;
}

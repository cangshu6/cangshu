import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../music/music_player.dart';
import 'radio_models.dart';
import 'radio_store.dart';

/// 仓鼠电台播放器：just_audio（ExoPlayer，与 WanderDial 同引擎），
/// MP3/AAC/HLS 直播流。多线路：加载失败或连续 5 秒无进度自动换
/// 下一条；记住上次播通线路优先。与仓鼠音乐互斥：电台开播暂停
/// 音乐，音乐开播（经 MusicPlayerController.onExternalPlay 回调）
/// 暂停电台。通知栏/锁屏走 audio_service，与音乐共用会话框架：
/// 谁先初始化谁持有通知，另一方降级无通知播放（不打架）。
class RadioPlayerController extends ChangeNotifier {
  RadioPlayerController._();
  static final RadioPlayerController instance = RadioPlayerController._();

  final AudioPlayer _player = AudioPlayer();
  _RadioAudioHandler? _handler;
  bool _handlerTried = false;
  RadioStore? _store;

  RadioStation? current;

  /// 上一台/下一台的队列（点台时传入所在列表）。
  List<RadioStation> queue = const [];
  int sourceIndex = 0;
  bool loading = false;
  String? error;

  bool get playing => _player.playing;
  bool get hasCurrent => current != null;

  Duration? sleepRemaining;
  Timer? _sleepTimer;
  DateTime? _sleepDeadline;

  Timer? _stallTimer;
  Duration _lastPosition = Duration.zero;
  int _generation = 0;
  bool _switching = false;

  void attachStore(RadioStore store) {
    _store = store;
    // 音乐开播时暂停电台（仲裁）。
    MusicPlayerController.onExternalPlay = () {
      if (_player.playing) unawaited(pause());
    };
  }

  Future<void> _ensureHandler() async {
    if (_handlerTried) return;
    _handlerTried = true;
    try {
      _handler = await AudioService.init(
        builder: () => _RadioAudioHandler(this),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'com.cangshu.app.radio',
          androidNotificationChannelName: '仓鼠电台',
          androidNotificationOngoing: true,
          androidStopForegroundOnPause: true,
        ),
      );
    } catch (_) {
      // 音乐已持有 audio_service 会话：电台无通知播放，不抢。
      _handler = null;
    }
  }

  Future<void> playStation(RadioStation station, {int? source, List<RadioStation>? queue}) async {
    if (queue != null && queue.isNotEmpty) this.queue = queue;
    final store = _store;
    current = station;
    error = null;
    loading = true;
    notifyListeners();
    // 仲裁：暂停音乐。
    await MusicPlayerController.instance.pauseExternal();
    await _ensureHandler();
    var start = source ?? store?.lastSourceIndex[station.key] ?? 0;
    if (start < 0 || start >= station.sources.length) start = 0;
    store?.recordRecent(station);
    await _playSource(start, generation: ++_generation);
  }

  Future<void> _playSource(int index, {required int generation}) async {
    final station = current;
    if (station == null || index >= station.sources.length) {
      loading = false;
      error = '这个台暂时播不了，换个台试试';
      notifyListeners();
      _handler?.syncState();
      return;
    }
    sourceIndex = index;
    loading = true;
    error = null;
    notifyListeners();
    _handler?.syncMediaItem();
    _handler?.syncState();
    final url = station.sources[index].url;
    try {
      await _player
          .setUrl(
            url,
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 13; Mobile) '
                  'AppleWebKit/537.36 (KHTML, like Gecko) '
                  'Chrome/120.0 Mobile Safari/537.36',
            },
          )
          .timeout(const Duration(seconds: 15));
      if (generation != _generation) return;
      unawaited(_player.play());
      _watchStall(generation);
    } catch (_) {
      if (generation != _generation) return;
      await _nextSource(generation);
    }
  }

  /// 5 秒无进度（且未出声）换下一条线路；出声后记下播通线路。
  void _watchStall(int generation) {
    _stallTimer?.cancel();
    _lastPosition = _player.position;
    var silentTicks = 0;
    _stallTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (generation != _generation || current == null) {
        timer.cancel();
        return;
      }
      final pos = _player.position;
      final progressed = pos > _lastPosition;
      _lastPosition = pos;
      if (_player.playing && progressed) {
        silentTicks = 0;
        if (loading) {
          loading = false;
          _store?.rememberSource(current!, sourceIndex);
          notifyListeners();
          _handler?.syncState();
        }
        return;
      }
      if (!_player.playing && !loading) return; // 用户暂停，不换线
      silentTicks++;
      if (silentTicks >= 6) {
        timer.cancel();
        unawaited(_nextSource(generation));
      }
    });
  }

  Future<void> _nextSource(int generation) async {
    if (_switching) return;
    _switching = true;
    try {
      final station = current;
      if (station == null) return;
      final next = sourceIndex + 1;
      if (next >= station.sources.length) {
        loading = false;
        error = station.sources.length > 1
            ? '所有线路都连不上，换个台试试'
            : '这个台暂时播不了，换个台试试';
        notifyListeners();
        _handler?.syncState();
        return;
      }
      await _playSource(next, generation: generation);
    } finally {
      _switching = false;
    }
  }

  /// 上一台/下一台（队列内循环；无队列返回 false 由 UI 随机听兜底）。
  Future<bool> playSibling(int delta) async {
    final station = current;
    if (station == null || queue.length < 2) return false;
    var index = queue.indexWhere((s) => s.key == station.key);
    if (index < 0) index = 0;
    final next = queue[(index + delta) % queue.length < 0
        ? (index + delta) % queue.length + queue.length
        : (index + delta) % queue.length];
    await playStation(next);
    return true;
  }

  /// 手动切线路。
  Future<void> switchSource(int index) async {
    if (current == null) return;
    await _playSource(index, generation: ++_generation);
  }

  Future<void> toggle() async {
    if (current == null) return;
    if (_player.playing) {
      await pause();
    } else {
      await MusicPlayerController.instance.pauseExternal();
      // 直播流暂停久了会断，恢复时重连当前线路。
      await _playSource(sourceIndex, generation: ++_generation);
    }
  }

  Future<void> pause() async {
    _stallTimer?.cancel();
    loading = false;
    await _player.pause();
    notifyListeners();
    _handler?.syncState();
  }

  Future<void> stop() async {
    _generation++;
    _stallTimer?.cancel();
    current = null;
    loading = false;
    error = null;
    await _player.stop();
    notifyListeners();
    _handler?.syncState();
  }

  /// 睡眠定时：null 关闭；到时暂停。
  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    if (duration == null) {
      sleepRemaining = null;
      _sleepDeadline = null;
      notifyListeners();
      return;
    }
    _sleepDeadline = DateTime.now().add(duration);
    sleepRemaining = duration;
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final deadline = _sleepDeadline;
      if (deadline == null) {
        timer.cancel();
        return;
      }
      final remain = deadline.difference(DateTime.now());
      if (remain <= Duration.zero) {
        timer.cancel();
        sleepRemaining = null;
        _sleepDeadline = null;
        unawaited(pause());
      } else {
        sleepRemaining = remain;
      }
      notifyListeners();
    });
    notifyListeners();
  }
}

class _RadioAudioHandler extends BaseAudioHandler {
  _RadioAudioHandler(this.controller);

  final RadioPlayerController controller;

  void syncMediaItem() {
    final station = controller.current;
    if (station == null) return;
    mediaItem.add(
      MediaItem(
        id: station.key,
        title: station.name,
        artist: station.subtitle,
        album: '仓鼠电台',
      ),
    );
  }

  void syncState() {
    playbackState.add(
      PlaybackState(
        controls: [
          if (controller.playing) MediaControl.pause else MediaControl.play,
          MediaControl.stop,
        ],
        androidCompactActionIndices: const [0, 1],
        processingState: controller.loading
            ? AudioProcessingState.loading
            : AudioProcessingState.ready,
        playing: controller.playing,
      ),
    );
  }

  @override
  Future<void> play() => controller.toggle();

  @override
  Future<void> pause() => controller.pause();

  @override
  Future<void> stop() async {
    await controller.stop();
    await super.stop();
  }
}

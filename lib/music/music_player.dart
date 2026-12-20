import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as path;

import '../app_http.dart';
import 'catalog_api.dart';
import 'lx_host.dart';
import 'music_models.dart';
import 'music_store.dart';

enum MusicPlayMode { loop, shuffle, single }

/// 仓鼠音乐播放器：just_audio + audio_service，后台播放、通知栏/
/// 锁屏控制、迷你播放条切回大厅不断播（单例，不随子软件页面销毁）。
class MusicPlayerController extends ChangeNotifier {
  MusicPlayerController._();
  static final MusicPlayerController instance = MusicPlayerController._();

  // Android 五段均衡（音效预设/自定义）：必须在建播放器时挂进
  // AudioPipeline，事后加不生效。非 Android 平台自动忽略。
  final AndroidEqualizer _equalizer = AndroidEqualizer();
  late final AudioPlayer _player = AudioPlayer(
    audioPipeline: AudioPipeline(androidAudioEffects: [_equalizer]),
  );
  _MusicAudioHandler? _handler;
  MusicStore? _store;

  List<MusicSong> queue = [];
  int index = -1;
  MusicPlayMode mode = MusicPlayMode.loop;
  bool resolving = false;
  String? error;
  List<LyricLine> lyrics = [];

  /// 点歌代次：连点多首时只认最后一次，慢的旧取链回来不抢播。
  var _playGeneration = 0;

  MusicSong? get current =>
      index >= 0 && index < queue.length ? queue[index] : null;
  bool get playing => _player.playing;
  Stream<Duration> get positionStream => _player.positionStream;
  Stream<Duration?> get durationStream => _player.durationStream;
  Duration get position => _player.position;
  Duration? get duration => _player.duration;
  double get volume => _player.volume;
  double get speed => _player.speed;
  double get pitch => _player.pitch;

  /// 定时关闭剩余（null 未开启）。
  Duration? sleepRemaining;
  Timer? _sleepTimer;
  DateTime? _sleepDeadline;

  Future<void> ensureInit(MusicStore store) async {
    _store = store;
    unawaited(_applyStoredAudio(store));
    // 后台预热音源脚本运行时，点歌时直接取链。
    LxHost.instance.prewarm(store);
    if (_handler != null) return;
    _handler = await AudioService.init(
      builder: () => _MusicAudioHandler(this),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.cangshu.app.music',
        androidNotificationChannelName: '仓鼠音乐',
        androidNotificationOngoing: true,
        androidStopForegroundOnPause: true,
      ),
    );
    _player.playerStateStream.listen((state) {
      // 已出声就清解析态，底栏不再挂着「正在解析播放链接…」。
      if (state.playing && resolving) resolving = false;
      notifyListeners();
      _handler?.syncState();
      if (state.processingState == ProcessingState.completed) {
        unawaited(_onCompleted());
      }
    });
    _player.positionStream.listen((_) => _handler?.syncState());
  }


  Future<void> _applyStoredAudio(MusicStore store) async {
    try {
      if (store.playSpeed != 1.0) await _player.setSpeed(store.playSpeed);
      if (store.playPitch != 1.0) await _player.setPitch(store.playPitch);
    } catch (_) {}
    await applyEqualizer(store.eqGains, enabled: store.eqPreset != '原声');
  }

  Future<void> setVolume(double value) async {
    await _player.setVolume(value.clamp(0, 1));
    notifyListeners();
  }

  Future<void> setSpeed(double value) async {
    await _player.setSpeed(value.clamp(0.5, 2.0));
    _store?.updateSettings((s) => s.playSpeed = value);
    notifyListeners();
  }

  /// 变调（Android ExoPlayer pitch，真机待验）。
  Future<void> setPitch(double value) async {
    try {
      await _player.setPitch(value.clamp(0.5, 2.0));
    } catch (_) {}
    _store?.updateSettings((s) => s.playPitch = value);
    notifyListeners();
  }

  /// 五段均衡增益（50/230/910/3.6k/14k Hz，dB）。设备实际频段
  /// 可能不同，按中心频率就近映射。原声 = 关闭均衡。
  Future<void> applyEqualizer(
    List<double> gains, {
    bool enabled = true,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _equalizer.setEnabled(enabled);
      if (!enabled) return;
      final params = await _equalizer.parameters;
      const targets = [50.0, 230.0, 910.0, 3600.0, 14000.0];
      for (final band in params.bands) {
        var best = 0;
        var bestDiff = double.infinity;
        for (var i = 0; i < targets.length; i++) {
          final diff = (band.centerFrequency - targets[i]).abs();
          if (diff < bestDiff) {
            bestDiff = diff;
            best = i;
          }
        }
        final gain = best < gains.length ? gains[best] : 0.0;
        await band.setGain(
          gain.clamp(params.minDecibels, params.maxDecibels),
        );
      }
    } catch (_) {
      // 均衡不可用（模拟器/个别 ROM）时静默，不挡播放。
    }
  }

  /// 定时关闭：到点暂停。传 null 取消。
  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (duration == null) {
      sleepRemaining = null;
      _sleepDeadline = null;
      notifyListeners();
      return;
    }
    _sleepDeadline = DateTime.now().add(duration);
    sleepRemaining = duration;
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final deadline = _sleepDeadline;
      if (deadline == null) return;
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) {
        _sleepTimer?.cancel();
        _sleepTimer = null;
        sleepRemaining = null;
        _sleepDeadline = null;
        unawaited(_player.pause());
      } else {
        sleepRemaining = left;
      }
      notifyListeners();
    });
    notifyListeners();
  }

  /// 下一首播放：插到当前歌曲之后（已在队列则先移除）。
  void playNext(MusicSong song) {
    if (queue.isEmpty) {
      queue = [song];
      index = 0;
      notifyListeners();
      return;
    }
    final existing = queue.indexWhere((item) => item.id == song.id);
    if (existing == index) return;
    final next = [...queue];
    if (existing >= 0) {
      next.removeAt(existing);
      if (existing < index) index--;
    }
    next.insert(index + 1, song);
    queue = next;
    notifyListeners();
  }

  /// 重新搜词后手动指定歌词文本。
  void setLyricsText(String text) {
    lyrics = parseLrc(text);
    notifyListeners();
  }

  /// 换音质重播当前歌（保留进度）。
  Future<void> replayCurrent() async {
    if (index < 0) return;
    final pos = _player.position;
    await _playAt(index);
    if (pos > Duration.zero) await _player.seek(pos);
  }

  Future<void> playSongs(
    List<MusicSong> songs,
    int startIndex, {
    MusicStore? store,
  }) async {
    if (store != null) await ensureInit(store);
    queue = [...songs];
    await _playAt(startIndex);
  }

  Future<void> _playAt(int target) async {
    final store = _store;
    if (store == null || target < 0 || target >= queue.length) return;
    index = target;
    final generation = ++_playGeneration;
    final song = queue[index];
    resolving = true;
    error = null;
    lyrics = [];
    notifyListeners();
    _handler?.syncMediaItem();
    try {
      if (song.isLocal) {
        await _player.setFilePath(song.localPath);
      } else {
        final url = await LxHost.instance.resolveMusicUrl(
          store,
          song,
          store.quality,
        );
        if (generation != _playGeneration) return;
        await _player.setUrl(
          url,
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 13; Mobile) '
                'AppleWebKit/537.36 (KHTML, like Gecko) '
                'Chrome/120.0 Mobile Safari/537.36',
          },
        );
      }
      if (generation != _playGeneration) return;
      store.recordRecent(song);
      // 先出声：歌词/封面都是后补，不挡播放。注意 just_audio 的
      // play() 返回的 Future 要等播完/暂停才完成，绝不能 await，
      // 否则 resolving 一直不清，底栏永远显示「正在解析播放链接…」。
      resolving = false;
      error = null;
      notifyListeners();
      _handler?.syncState();
      unawaited(_player.play());
      unawaited(_loadLyric(song));
      _prefetchNext(store);
    } catch (e) {
      if (generation == _playGeneration) error = '$e';
    } finally {
      if (generation == _playGeneration) resolving = false;
      notifyListeners();
      _handler?.syncState();
    }
  }

  /// 预取下一首播放链接进缓存（切歌/自动下一首直接命中）。
  void _prefetchNext(MusicStore store) {
    if (queue.length < 2 || mode == MusicPlayMode.single) return;
    final nextSong = queue[(index + 1) % queue.length];
    if (nextSong.isLocal) return;
    unawaited(
      LxHost.instance
          .resolveMusicUrl(store, nextSong, store.quality)
          .catchError((_) => ''),
    );
  }

  Future<void> _loadLyric(MusicSong song) async {
    if (song.isLocal) return;
    final text = await CatalogApi.instance.lyric(song);
    if (current?.id == song.id && text.isNotEmpty) {
      lyrics = parseLrc(text);
      notifyListeners();
    }
  }

  Future<void> _onCompleted() async {
    if (mode == MusicPlayMode.single) {
      await _player.seek(Duration.zero);
      unawaited(_player.play());
    } else {
      await next();
    }
  }

  Future<void> toggle() async {
    if (_player.playing) {
      await _player.pause();
    } else {
      unawaited(_player.play());
    }
    notifyListeners();
    _handler?.syncState();
  }

  Future<void> next() async {
    if (queue.isEmpty) return;
    final target = mode == MusicPlayMode.shuffle
        ? Random().nextInt(queue.length)
        : (index + 1) % queue.length;
    await _playAt(target);
  }

  Future<void> previous() async {
    if (queue.isEmpty) return;
    if (_player.position > const Duration(seconds: 3)) {
      await _player.seek(Duration.zero);
      return;
    }
    await _playAt((index - 1 + queue.length) % queue.length);
  }

  Future<void> seek(Duration position) => _player.seek(position);

  void cycleMode() {
    mode = switch (mode) {
      MusicPlayMode.loop => MusicPlayMode.shuffle,
      MusicPlayMode.shuffle => MusicPlayMode.single,
      MusicPlayMode.single => MusicPlayMode.loop,
    };
    notifyListeners();
  }

  void removeFromQueue(int target) {
    if (target < 0 || target >= queue.length) return;
    queue = [...queue]..removeAt(target);
    if (target < index) index--;
    notifyListeners();
  }

  /// 下载当前/指定歌曲到 music/downloads/，按下载设置命名。
  Future<File> download(MusicSong song) async {
    final store = _store;
    if (store == null) throw Exception('播放器未初始化');
    if (song.isLocal) return File(song.localPath);
    final url = await LxHost.instance.resolveMusicUrl(
      store,
      song,
      store.quality,
    );
    final baseName = switch (store.downloadNaming) {
      'singer-name' => '${song.singer} - ${song.name}',
      'name' => song.name,
      _ => '${song.name} - ${song.singer}',
    }.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_');
    final ext = url.split('?').first.toLowerCase().endsWith('.flac')
        ? 'flac'
        : 'mp3';
    final file = File(path.join(store.downloadsDir.path, '$baseName.$ext'));
    final client = HttpClient(context: appSecurityContext);
    try {
      final request = await client.getUrl(Uri.parse(url));
      final response = await request.close();
      if (response.statusCode != 200) {
        throw Exception('下载失败 HTTP ${response.statusCode}');
      }
      await response.pipe(file.openWrite());
    } finally {
      client.close(force: true);
    }
    if (store.downloadLyricFile) {
      final lyric = await CatalogApi.instance.lyric(song);
      if (lyric.isNotEmpty) {
        await File(
          path.join(store.downloadsDir.path, '$baseName.lrc'),
        ).writeAsString(lyric);
      }
    }
    store.recordDownload(
      MusicSong(
        id: song.id,
        name: song.name,
        singer: song.singer,
        albumName: song.albumName,
        durationSeconds: song.durationSeconds,
        coverUrl: song.coverUrl,
        source: song.source,
        hash: song.hash,
        platformId: song.platformId,
        localPath: file.path,
      ),
    );
    return file;
  }
}

class _MusicAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  _MusicAudioHandler(this.controller);

  final MusicPlayerController controller;

  void syncMediaItem() {
    final song = controller.current;
    if (song == null) return;
    mediaItem.add(
      MediaItem(
        id: song.id,
        title: song.name,
        artist: song.singer,
        album: song.albumName,
        duration: song.durationSeconds > 0
            ? Duration(seconds: song.durationSeconds)
            : null,
        artUri: song.coverUrl.isEmpty ? null : Uri.tryParse(song.coverUrl),
      ),
    );
  }

  void syncState() {
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (controller.playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: controller.resolving
            ? AudioProcessingState.loading
            : AudioProcessingState.ready,
        playing: controller.playing,
        updatePosition: controller.position,
      ),
    );
  }

  @override
  Future<void> play() => controller.toggle();

  @override
  Future<void> pause() => controller.toggle();

  @override
  Future<void> skipToNext() => controller.next();

  @override
  Future<void> skipToPrevious() => controller.previous();

  @override
  Future<void> seek(Duration position) => controller.seek(position);

  @override
  Future<void> stop() async {
    await controller._player.stop();
    await super.stop();
  }
}

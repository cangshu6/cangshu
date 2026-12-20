import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
  // 1.3.6 时均衡挂在 pipeline 里是能用的；1.3.7 加了「进音乐先
  // 探测」反而坏事：还没播歌时 ExoPlayer 的 audio session 没建好，
  // vivo 上 parameters 必抛 PlatformException（getNumberOfBands
  // null），被误判不可用直接摘掉，音效全灰（hao 实测）。
  // 改法：不预探测，播放出声后再挂均衡参数，失败延迟重试几次，
  // 真不行才标记不可用；绝不因一次失败就摘播放器。
  final AndroidEqualizer _equalizer = AndroidEqualizer();
  late AudioPlayer _player = AudioPlayer(
    audioPipeline: AudioPipeline(androidAudioEffects: [_equalizer]),
  );
  bool _eqAttached = true;

  /// 均衡是否可用（失败后置 false，音效面板据此显示不可用）。
  bool eqAvailable = true;
  bool _eqApplied = false;
  int _eqFailures = 0;
  Timer? _eqRetryTimer;
  Future<void>? _audioReady;
  double _volume = 1.0;
  final List<StreamSubscription<dynamic>> _playerSubs = [];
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
  bool _sleepAfterCurrent = false;

  Future<void> ensureInit(MusicStore store) async {
    _store = store;
    _audioReady ??= _applyStoredAudio(store);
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
    _listenToPlayer();
  }

  void _listenToPlayer() {
    for (final sub in _playerSubs) {
      unawaited(sub.cancel());
    }
    _playerSubs
      ..clear()
      ..add(
        _player.playerStateStream.listen((state) {
          // 已出声就清解析态，底栏不再挂着「正在解析播放链接…」。
          if (state.playing && resolving) resolving = false;
          notifyListeners();
          _handler?.syncState();
          if (state.processingState == ProcessingState.completed) {
            unawaited(_onCompleted());
          }
        }),
      )
      ..add(_player.positionStream.listen((_) => _handler?.syncState()));
  }

  static bool _isEqualizerError(Object e) =>
      '$e'.contains('Equalizer') || '$e'.contains('audiofx');

  /// 摘掉均衡换一个干净播放器（保留音量/变速/变调设置）。
  Future<void> _recreatePlayerWithoutEqualizer() async {
    eqAvailable = false;
    if (!_eqAttached) {
      notifyListeners();
      return;
    }
    _eqAttached = false;
    final old = _player;
    _player = AudioPlayer();
    _listenToPlayer();
    unawaited(old.dispose());
    try {
      await _player.setVolume(_volume);
      final store = _store;
      if (store != null) {
        if (store.playSpeed != 1.0) await _player.setSpeed(store.playSpeed);
        if (store.playPitch != 1.0) await _player.setPitch(store.playPitch);
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _applyStoredAudio(MusicStore store) async {
    try {
      if (store.playSpeed != 1.0) await _player.setSpeed(store.playSpeed);
      if (store.playPitch != 1.0) await _player.setPitch(store.playPitch);
    } catch (_) {}
    if (!Platform.isAndroid) eqAvailable = false;
    // 不在这里探测均衡：没播歌时 session 未建，探测必失败误判。
    // 等第一首出声后由 _scheduleEqualizerApply 挂参数。
  }

  /// 出声后挂均衡：session 建好后 parameters 才拿得到。
  /// 失败延迟重试（最多 3 次），都失败才标记不可用。
  void _scheduleEqualizerApply() {
    if (!Platform.isAndroid || !eqAvailable || _eqApplied) return;
    _eqRetryTimer?.cancel();
    _eqRetryTimer = Timer(const Duration(milliseconds: 700), () async {
      final store = _store;
      if (store == null || _eqApplied) return;
      final ok = await _tryApplyEqualizer(
        store.eqGains,
        enabled: store.eqPreset != '原声',
      );
      if (ok) {
        _eqApplied = true;
        _eqFailures = 0;
        notifyListeners();
        return;
      }
      _eqFailures++;
      if (_eqFailures >= 3) {
        eqAvailable = false;
        notifyListeners();
      } else {
        _scheduleEqualizerApply();
      }
    });
  }

  Future<bool> _tryApplyEqualizer(
    List<double> gains, {
    bool enabled = true,
  }) async {
    try {
      final params = await _equalizer.parameters.timeout(
        const Duration(seconds: 5),
      );
      await _equalizer.setEnabled(enabled);
      if (!enabled) return true;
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
        await band.setGain(gain.clamp(params.minDecibels, params.maxDecibels));
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> setVolume(double value) async {
    _volume = value.clamp(0, 1);
    await _player.setVolume(_volume);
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
  /// 没在播歌时失败不算数（session 未建），等出声后自动重试挂。
  Future<void> applyEqualizer(
    List<double> gains, {
    bool enabled = true,
  }) async {
    if (!Platform.isAndroid) return;
    if (!eqAvailable) {
      // 之前误判/真失败过：用户再点音效时给一次重新尝试机会。
      eqAvailable = true;
      _eqFailures = 0;
      _eqApplied = false;
    }
    final ok = await _tryApplyEqualizer(gains, enabled: enabled);
    if (ok) {
      _eqApplied = true;
      _eqFailures = 0;
    } else if (_player.playing) {
      _eqApplied = false;
      _scheduleEqualizerApply();
    } else {
      _eqApplied = false; // 出声后 _scheduleEqualizerApply 会挂
    }
    notifyListeners();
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
        if (_store?.sleepFinishCurrent == true && _player.playing) {
          _sleepAfterCurrent = true; // 播完当前首再停（_onCompleted 处理）
        } else {
          unawaited(_player.pause());
          if (_store?.sleepExitApp == true) {
            unawaited(SystemNavigator.pop());
          }
        }
      } else {
        sleepRemaining = left;
      }
      notifyListeners();
    });
    notifyListeners();
  }

  /// 下一首播放：真插队到当前歌曲之后（已在队列则先移除再插）。
  /// 点的就是当前歌时插一份副本，本首播完再播一次——以前直接
  /// return，点了跟没点一样（hao 实测没效果）。
  void playNext(MusicSong song) {
    if (queue.isEmpty) {
      queue = [song];
      index = 0;
      notifyListeners();
      return;
    }
    final existing = queue.indexWhere((item) => item.id == song.id);
    final next = [...queue];
    if (existing >= 0 && existing != index) {
      next.removeAt(existing);
      if (existing < index) index--;
    }
    next.insert(index + 1, song);
    queue = next;
    notifyListeners();
    final store = _store;
    if (store != null) _prefetchNext(store);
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
      // 等均衡探测完再播，避免探测失败换播放器时撞上正在 setUrl。
      await _audioReady;
      if (generation != _playGeneration) return;
      String? url;
      if (!song.isLocal) {
        url = await LxHost.instance.resolveMusicUrl(
          store,
          song,
          store.quality,
        );
        if (generation != _playGeneration) return;
      }
      Future<void> setSource() => song.isLocal
          ? _player.setFilePath(song.localPath)
          : _player.setUrl(
              url!,
              headers: const {
                'User-Agent':
                    'Mozilla/5.0 (Linux; Android 13; Mobile) '
                    'AppleWebKit/537.36 (KHTML, like Gecko) '
                    'Chrome/120.0 Mobile Safari/537.36',
              },
            );
      try {
        await setSource();
      } catch (e) {
        if (!_eqAttached || !_isEqualizerError(e)) rethrow;
        // 先原样延迟重试一次（session 刚建时偶发），还爆才摘均衡
        // 换播放器——1.3.6 挂着均衡能播，别一失败就摘。
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (generation != _playGeneration) return;
        try {
          await setSource();
        } catch (e2) {
          if (!_isEqualizerError(e2)) rethrow;
          await _recreatePlayerWithoutEqualizer();
          if (generation != _playGeneration) return;
          await setSource();
        }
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
      _scheduleEqualizerApply();
      unawaited(_loadLyric(song));
      _prefetchNext(store);
    } catch (e) {
      if (generation == _playGeneration) {
        // 平台异常原文太吓人（底栏/播放页会直接显示），换人话。
        error = e is PlatformException ? '播放失败，请重试' : '$e';
      }
    } finally {
      if (generation == _playGeneration) resolving = false;
      notifyListeners();
      _handler?.syncState();
    }
  }

  /// 预取下一首播放链接进缓存（切歌/自动下一首直接命中）。
  void _prefetchNext(MusicStore store) {
    if (queue.length < 2 || mode == MusicPlayMode.single || !store.preloadNext) return;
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
    if (_sleepAfterCurrent) {
      _sleepAfterCurrent = false;
      await _player.pause();
      if (_store?.sleepExitApp == true) await SystemNavigator.pop();
      notifyListeners();
      return;
    }
    if (mode == MusicPlayMode.single) {
      await _player.seek(Duration.zero);
      unawaited(_player.play());
    } else {
      await next();
    }
  }

  Future<void> toggle() async {
    final store = _store;
    final fade = store != null && store.fadeEnabled && store.fadeSeconds > 0;
    if (_player.playing) {
      if (fade) await _fadeVolume(0, store.fadeSeconds);
      await _player.pause();
      if (fade) await _player.setVolume(_volume);
    } else {
      if (fade) await _player.setVolume(0);
      unawaited(_player.play());
      _scheduleEqualizerApply();
      if (fade) unawaited(_fadeVolume(_volume, store.fadeSeconds));
    }
    notifyListeners();
    _handler?.syncState();
  }

  Future<void> _fadeVolume(double target, double seconds) async {
    final start = _player.volume;
    final steps = 10;
    for (var i = 1; i <= steps; i++) {
      await Future<void>.delayed(
        Duration(milliseconds: (seconds * 1000 / steps).round()),
      );
      await _player.setVolume(start + (target - start) * i / steps);
    }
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

  /// 清空播放列表：停播、队列/歌词/错误全清。
  Future<void> clearQueue() async {
    _playGeneration++;
    queue = [];
    index = -1;
    lyrics = [];
    error = null;
    resolving = false;
    try {
      await _player.stop();
    } catch (_) {}
    notifyListeners();
    _handler?.syncState();
  }

  /// 调音恢复：变速/变调回原样（音量不动）。
  Future<void> resetSpeedPitch() async {
    await setSpeed(1.0);
    await setPitch(1.0);
  }

  void removeFromQueue(int target) {
    if (target < 0 || target >= queue.length) return;
    queue = [...queue]..removeAt(target);
    if (target < index) index--;
    notifyListeners();
  }

  /// 下载当前/指定歌曲，按下载设置：保存目录、命名方式、同名
  /// 覆盖、内嵌歌词/封面（mp3 写 ID3v2 USLT/APIC）、另外下载
  /// 歌词/封面文件、歌词带翻译开关。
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
    final dir = store.effectiveDownloadsDir;
    await dir.create(recursive: true);
    var file = File(path.join(dir.path, '$baseName.$ext'));
    if (!store.overwriteSameName && await file.exists()) {
      var n = 1;
      while (await File(path.join(dir.path, '$baseName ($n).$ext')).exists()) {
        n++;
      }
      file = File(path.join(dir.path, '$baseName ($n).$ext'));
    }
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
    // 歌词（内嵌或另外文件才拉）。
    var lyric = '';
    if (store.downloadLyricFile || store.embedLyric) {
      lyric = await CatalogApi.instance.lyric(song);
      if (!store.downloadWithTranslation) {
        // 去掉译文行：LRC 里同时间戳的第二行多为翻译，保留首行。
        final seen = <String>{};
        lyric = lyric
            .split('\n')
            .where((line) {
              final match = RegExp(r'^\[(\d+:\d+)').firstMatch(line);
              if (match == null) return true;
              return seen.add(match.group(1)!);
            })
            .join('\n');
      }
      if (store.downloadLyricFile && lyric.isNotEmpty) {
        await File(
          path.join(dir.path, '${path.basenameWithoutExtension(file.path)}.lrc'),
        ).writeAsString(lyric);
      }
    }
    // 封面（内嵌或另外文件才拉）。
    List<int>? cover;
    if ((store.embedCover || store.downloadCoverFile) &&
        song.coverUrl.isNotEmpty) {
      try {
        final coverClient = HttpClient(context: appSecurityContext);
        final request = await coverClient.getUrl(Uri.parse(song.coverUrl));
        final response = await request.close();
        if (response.statusCode == 200) {
          cover = await response.fold<List<int>>(
            [],
            (bytes, chunk) => bytes..addAll(chunk),
          );
          if (store.downloadCoverFile) {
            await File(
              path.join(
                dir.path,
                '${path.basenameWithoutExtension(file.path)}.jpg',
              ),
            ).writeAsBytes(cover);
          }
        }
        coverClient.close(force: true);
      } catch (_) {}
    }
    // 内嵌：仅 mp3 写 ID3v2.3（USLT 歌词 + APIC 封面），flac 跳过。
    if (ext == 'mp3' &&
        ((store.embedLyric && lyric.isNotEmpty) ||
            (store.embedCover && cover != null))) {
      try {
        await _embedId3(file, lyric: store.embedLyric ? lyric : '', cover: store.embedCover ? cover : null);
      } catch (_) {}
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

  /// 给 mp3 写 ID3v2.3 标签（去掉旧 ID3v2 头后拼新头）。
  Future<void> _embedId3(
    File file, {
    required String lyric,
    required List<int>? cover,
  }) async {
    final audio = await file.readAsBytes();
    var offset = 0;
    if (audio.length > 10 &&
        audio[0] == 0x49 && audio[1] == 0x44 && audio[2] == 0x33) {
      final size = ((audio[6] & 0x7f) << 21) |
          ((audio[7] & 0x7f) << 14) |
          ((audio[8] & 0x7f) << 7) |
          (audio[9] & 0x7f);
      offset = 10 + size;
    }
    List<int> frame(String id, List<int> payload) => [
      ...id.codeUnits,
      (payload.length >> 24) & 0xff,
      (payload.length >> 16) & 0xff,
      (payload.length >> 8) & 0xff,
      payload.length & 0xff,
      0,
      0,
      ...payload,
    ];
    final frames = <int>[];
    if (lyric.isNotEmpty) {
      // USLT: 编码 3=UTF-8, 语言 chi, 描述空串, 歌词。
      frames.addAll(frame('USLT', [
        3,
        ...'chi'.codeUnits,
        0,
        ...utf8.encode(lyric),
      ]));
    }
    if (cover != null && cover.isNotEmpty) {
      final isPng = cover.length > 4 && cover[0] == 0x89 && cover[1] == 0x50;
      frames.addAll(frame('APIC', [
        3,
        ...utf8.encode(isPng ? 'image/png' : 'image/jpeg'),
        0,
        3, // 封面
        0,
        ...cover,
      ]));
    }
    final header = [
      0x49, 0x44, 0x33, 3, 0, 0,
      (frames.length >> 21) & 0x7f,
      (frames.length >> 14) & 0x7f,
      (frames.length >> 7) & 0x7f,
      frames.length & 0x7f,
    ];
    await file.writeAsBytes([...header, ...frames, ...audio.sublist(offset)]);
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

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

  final AudioPlayer _player = AudioPlayer();
  _MusicAudioHandler? _handler;
  MusicStore? _store;

  List<MusicSong> queue = [];
  int index = -1;
  MusicPlayMode mode = MusicPlayMode.loop;
  bool resolving = false;
  String? error;
  List<LyricLine> lyrics = [];

  MusicSong? get current =>
      index >= 0 && index < queue.length ? queue[index] : null;
  bool get playing => _player.playing;
  Stream<Duration> get positionStream => _player.positionStream;
  Stream<Duration?> get durationStream => _player.durationStream;
  Duration get position => _player.position;
  Duration? get duration => _player.duration;

  Future<void> ensureInit(MusicStore store) async {
    _store = store;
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
      notifyListeners();
      _handler?.syncState();
      if (state.processingState == ProcessingState.completed) {
        unawaited(_onCompleted());
      }
    });
    _player.positionStream.listen((_) => _handler?.syncState());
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
      store.recordRecent(song);
      await _player.play();
      unawaited(_loadLyric(song));
    } catch (e) {
      error = '$e';
    } finally {
      resolving = false;
      notifyListeners();
      _handler?.syncState();
    }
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
      await _player.play();
    } else {
      await next();
    }
  }

  Future<void> toggle() async {
    if (_player.playing) {
      await _player.pause();
    } else {
      await _player.play();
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

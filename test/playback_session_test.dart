import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_kernel.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/ui/player/playback_sheets.dart';
import 'package:duanju_app/zh_script.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _PlaybackRepository extends FakeRepository {
  final resolved = <({int episode, int quality})>[];
  final released = <String>[];
  final preloaded = <int>[];
  var fallbacks = 0;
  var resolveFailure = '';
  var _sessions = 0;

  PlaybackPlan _plan({int route = 0}) {
    _sessions++;
    return PlaybackPlan(
      url: 'https://media.test/$_sessions.m3u8',
      session: 'session-$_sessions',
      routeIndex: route,
      routeCount: 2,
      quality: 1080,
      qualities: const [1080, 720],
    );
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool adBlock = true,
  }) async {
    resolved.add((episode: episode.number, quality: quality));
    if (resolveFailure.isNotEmpty) throw AppFailure(resolveFailure);
    return _plan();
  }

  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) async {
    fallbacks++;
    return _plan(route: current.routeIndex + 1);
  }

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    bool adBlock = true,
  }) async {
    preloaded.add(episode.number);
    return _plan();
  }

  @override
  Future<void> release(String session) async => released.add(session);
}

final _show = drama('show', title: '测试剧');

class _FakeNativeHandle implements PlaybackKernelHandle {
  _FakeNativeHandle(this.kind);

  @override
  final PlaybackKernel kind;
  bool failOpen = false;
  bool current = true;
  var opens = 0;

  @override
  bool get isCurrent => current;
  KernelState _state = const KernelState();
  final _states = StreamController<KernelState>.broadcast();
  final _errors = StreamController<String>.broadcast();

  @override
  KernelState get state => _state;
  @override
  Stream<KernelState> get stream => _states.stream;
  @override
  Stream<String> get errors => _errors.stream;

  void emit(KernelState state) {
    _state = state;
    _states.add(state);
  }

  void emitError(String error) => _errors.add(error);

  @override
  Future<void> open(
    PlaybackPlan plan, {
    required double positionSeconds,
    required bool play,
    required double volume,
    required double rate,
  }) async {
    opens++;
    if (failOpen) throw StateError('native open failed');
    _state = KernelState(
      position: Duration(milliseconds: (positionSeconds * 1000).round()),
      playing: play,
      volume: volume,
      rate: rate,
    );
  }

  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration target) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {
    await _states.close();
    await _errors.close();
  }
}

Future<(PlaybackSession, FakePlayer)> _open(
  _PlaybackRepository repository,
  LocalStore store, {
  int index = 0,
  double position = 0,
  FakePlayer? standby,
  bool autoplay = true,
  Map<PlaybackKernel, PlaybackKernelHandle>? nativeHandles,
}) async {
  final player = FakePlayer();
  final session = PlaybackSession(
    repository: repository,
    store: store,
    detail: dramaDetail(_show, count: 3),
    player: player,
    standby: standby,
    index: index,
    position: position,
    autoplay: autoplay,
    nativeHandles: nativeHandles,
  );
  addTearDown(() {
    if (_closed.add(session)) session.dispose();
  });
  await pumpEventQueue();
  return (session, player);
}

final _closed = <PlaybackSession>{};

void _close(PlaybackSession session) {
  _closed.add(session);
  session.dispose();
}

Duration _seconds(num value) => Duration(milliseconds: (value * 1000).round());

Future<void> _settle(FakePlayer player) async {
  player.state = player.state.copyWith(buffer: _seconds(80));
  player.progress(_seconds(60), duration: _seconds(100));
  await Future<void>.delayed(const Duration(milliseconds: 700));
  await pumpEventQueue();
}

void main() {
  // 呢套係 mpv 行為測試（FakePlayer）：固定 mpv-only 平台，
  // 唔好俾 test 預設 Android 嘅 ExoPlayer 預設核干擾。
  // Exo 揀核/回退/handle 由 playback_kernel_test 覆蓋。
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.windows);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('blocked words saved elsewhere reach the playing session', () async {
    final store = await openStore();
    final (session, _) = await _open(_PlaybackRepository(), store);

    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(danmakuWords: const ['剧透']),
    );
    expect(session.danmaku.blockedWords, ['剧透']);
  });

  test('opens the episode at the resume position and saves progress', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(
      repository,
      store,
      index: 1,
      position: 30,
    );

    expect(session.ready, isTrue);
    expect(session.episode.number, 2);
    expect(repository.resolved.single, (episode: 2, quality: 0));
    expect(player.opened.single.uri, 'https://media.test/1.m3u8');
    expect(player.opened.single.start, _seconds(30));
    expect(player.rates, [1.0]);
    expect(session.qualityLabel, '自動（1080P）');

    player.progress(_seconds(40), duration: _seconds(100));
    await session.saveProgress();
    final watch = store.watched(_show.id)!;
    expect(watch.episode, 2);
    expect(watch.position, 40);
    expect(watch.duration, 100);
  });

  test('a finished episode moves on to the next one', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(99.5), duration: _seconds(100));
    player.finish();
    await pumpEventQueue();

    expect(session.index, 1);
    expect(session.ready, isTrue);
    expect(player.opened, hasLength(2));
    expect(player.opened.last.start, isNull);
    expect(repository.released, contains('session-1'));
    expect(store.watched(_show.id)!.episode, 1);
  });

  test('the last episode stops at its end instead of looping', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store, index: 2);

    player.progress(_seconds(99.5), duration: _seconds(100));
    player.finish();
    await pumpEventQueue();

    expect(session.index, 2);
    expect(player.opened, hasLength(1));
    expect(store.watched(_show.id)!.episode, 3);
  });

  test('a player error switches to the other route at the same spot', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(20), duration: _seconds(100));
    player.fail('connection reset by https://media.test/1.m3u8?token=x');
    await Future<void>.delayed(const Duration(milliseconds: 1000));
    await pumpEventQueue();

    expect(repository.fallbacks, 1);
    expect(repository.resolved, hasLength(1));
    expect(player.opened, hasLength(2));
    expect(player.opened.last.start, _seconds(20));
    expect(session.ready, isTrue);
    expect(repository.released, contains('session-1'));
  });

  test('a quality change is saved and reloads where it was', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(15), duration: _seconds(100));
    await session.setQuality(720);

    expect(store.playbackPreferences.quality, 720);
    expect(repository.resolved.last, (episode: 1, quality: 720));
    expect(player.opened.last.start, _seconds(15));
    expect(session.qualityLabel, '720P');
  });

  test('speed changes are saved and applied unless boosting', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    await session.setSpeed(1.5);
    expect(store.playbackPreferences.speed, 1.5);
    expect(player.rates.last, 1.5);

    session.beginBoost();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(session.boosting, isTrue);
    expect(player.rates.last, 2);
    expect(session.endBoost(), isTrue);
    await pumpEventQueue();
    expect(player.rates.last, 1.5);
    expect(session.endBoost(), isFalse);
  });

  test('a volume change while paused flushes audio before resuming', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(12), duration: _seconds(100));
    session.togglePlayback();
    await pumpEventQueue();
    expect(player.state.playing, isFalse);

    expect(session.toggleMute(), 0);
    session.togglePlayback();
    await pumpEventQueue();
    expect(player.seeks, [_seconds(12)]);
    expect(player.state.playing, isTrue);

    session.togglePlayback();
    session.togglePlayback();
    await pumpEventQueue();
    expect(player.seeks, hasLength(1));
  });

  test('a failed resolve shows the reason and retry loads again', () async {
    final repository = _PlaybackRepository()..resolveFailure = '站源暂时不可用';
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    expect(session.ready, isFalse);
    expect(session.error, '站源暂时不可用');
    expect(player.opened, isEmpty);

    repository.resolveFailure = '';
    await session.retry();
    expect(session.error, isNull);
    expect(session.ready, isTrue);
    expect(player.opened, hasLength(1));
  });

  test('restarting after a failure opens the same episode from zero', () async {
    final repository = _PlaybackRepository()..resolveFailure = '播放地址暂不可用';
    final store = await openStore();
    final (session, player) = await _open(
      repository,
      store,
      index: 1,
      position: 35,
    );
    expect(session.currentPosition, 35);
    expect(session.error, isNotNull);

    repository.resolveFailure = '';
    await session.retryFromStart();
    expect(repository.resolved.last.episode, 2);
    expect(player.opened.single.start, isNull);
    expect(session.currentPosition, 0);
  });

  test('closing saves progress and releases the session and player', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(50), duration: _seconds(100));
    _close(session);
    await pumpEventQueue();

    expect(store.watched(_show.id)!.position, 50);
    expect(repository.released, contains('session-1'));
    expect(player.disposed, isTrue);
  });

  test('video size sets the aspect ratio', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.resize(1920, 1080);
    expect(session.aspectRatio, closeTo(16 / 9, .001));
    expect(
      videoDisplaySize(const VideoParams(w: 1920, h: 1080, rotate: 90)),
      const Size(1080, 1920),
    );
  });

  test('a paused preopen records nothing until it starts', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(
      repository,
      store,
      position: 30,
      autoplay: false,
    );

    expect(player.opened.single.start, _seconds(30));
    expect(player.state.playing, isFalse);
    player.progress(_seconds(31), duration: _seconds(100));
    await session.saveProgress();
    expect(store.watched(_show.id), isNull);

    session.start(0, position: 30);
    await pumpEventQueue();
    expect(player.state.playing, isTrue);
    expect(player.opened, hasLength(1));
    await session.saveProgress();
    expect(store.watched(_show.id)!.position, 31);
  });

  test(
    'starting a different episode than the preopened one loads it',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(
        repository,
        store,
        position: 30,
        autoplay: false,
      );

      session.start(2);
      await pumpEventQueue();

      expect(session.index, 2);
      expect(repository.resolved.last.episode, 3);
      expect(player.opened.last.start, isNull);
      expect(player.state.playing, isTrue);
    },
  );

  test('the next episode waits paused in the standby player', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(repository, store, standby: standby);

    await _settle(player);

    expect(repository.preloaded, [2]);
    expect(session.standbyIndex, 1);
    expect(identical(session.standby, standby), isTrue);
    expect(standby.opened.single.uri, 'https://media.test/2.m3u8');
    expect(standby.state.playing, isFalse);

    player.finish();
    await pumpEventQueue();

    expect(session.index, 1);
    expect(identical(session.player, standby), isTrue);
    expect(standby.state.playing, isTrue);
    expect(standby.opened, hasLength(1));
    expect(repository.resolved, hasLength(1));
    expect(player.stops, greaterThan(0));
    expect(repository.released, contains('session-1'));
    expect(session.standbyIndex, -1);
  });

  test('jumping elsewhere drops the waiting next episode', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(repository, store, standby: standby);
    await _settle(player);

    await session.play(2);

    expect(identical(session.player, player), isTrue);
    expect(session.standbyIndex, -1);
    expect(standby.stops, greaterThan(0));
    expect(repository.released, contains('session-2'));
    expect(repository.resolved.last.episode, 3);
  });

  test('a locked boost survives pausing and switching episodes', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    session.setBoostLocked(true);
    await pumpEventQueue();
    expect(player.rates.last, 2);

    session.togglePlayback();
    await pumpEventQueue();
    expect(session.boosting, isTrue);

    await session.play(1);
    expect(player.rates.last, 2);
    expect(session.boostLocked, isTrue);

    session.setBoostLocked(false);
    await pumpEventQueue();
    expect(player.rates.last, 1);
    expect(session.boosting, isFalse);
  });

  test('holding boosts at once and letting go restores the speed', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    session.holdBoost();
    await pumpEventQueue();
    expect(player.rates.last, 2);

    session.endBoost();
    await pumpEventQueue();
    expect(player.rates.last, 1);

    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(boostSpeed: 3),
    );
    session.holdBoost();
    await pumpEventQueue();
    expect(player.rates.last, 3);
  });

  test(
    'the next episode opens near the end and keeps loading while paused',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final standby = FakePlayer();
      final (session, player) = await _open(
        repository,
        store,
        standby: standby,
      );

      session.togglePlayback();
      player.state = player.state.copyWith(buffer: _seconds(22));
      player.progress(_seconds(20), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();
      expect(repository.preloaded, isEmpty);
      expect(session.standbyIndex, -1);

      player.state = player.state.copyWith(buffer: _seconds(64));
      player.progress(_seconds(60), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      await pumpEventQueue();

      expect(player.state.playing, isFalse);
      expect(session.standbyIndex, 1);
    },
  );

  test('a paused preopen does not open the next episode', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(
      repository,
      store,
      standby: standby,
      autoplay: false,
    );

    await _settle(player);

    expect(repository.preloaded, isEmpty);
    expect(session.standbyIndex, -1);
  });

  test('switching to the waiting episode swaps players at once', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(repository, store, standby: standby);
    await _settle(player);

    final switching = session.play(1);

    expect(identical(session.player, standby), isTrue);
    expect(session.ready, isTrue);
    expect(session.paused, isFalse);
    await switching;
    expect(standby.state.playing, isTrue);
    expect(store.watched(_show.id)!.episode, 1);
  });

  test('only buffering that lasts counts as stalled', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.buffer(true);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    player.buffer(false);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(session.stalled, isFalse);

    player.buffer(true);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(session.stalled, isTrue);
    player.buffer(false);
    expect(session.stalled, isFalse);
  });
  test(
    'native size state notifies listeners for portrait/landscape split',
    () async {
      // AVPlayer（iOS）同 ExoPlayer（Android）共用 _nativeStateChanged，
      // 兩邊都要驗：首次尺寸、跨越 1、audioOnly 變化先 notify，
      // ticker 重複同一尺寸唔 notify。
      for (final (platform, kernel) in [
        (TargetPlatform.iOS, PlaybackKernel.avplayer),
        (TargetPlatform.android, PlaybackKernel.exoplayer),
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        final handle = _FakeNativeHandle(kernel);
        final store = await openStore();
        final (session, _) = await _open(
          _PlaybackRepository(),
          store,
          nativeHandles: {kernel: handle},
        );
        expect(session.kernelKind, kernel);
        expect(session.airPlayAvailable, kernel == PlaybackKernel.avplayer);
        expect(session.aspectKnown, isFalse);

        var notifications = 0;
        session.addListener(() => notifications++);
        KernelState state({Size? size, bool audioOnly = false}) => KernelState(
          position: const Duration(seconds: 1),
          duration: const Duration(seconds: 100),
          playing: true,
          videoSize: size,
          audioOnly: audioOnly,
        );

        // 首次已知尺寸（橫屏）：分流 listener 要收到。
        handle.emit(state(size: const Size(1920, 1080)));
        await pumpEventQueue();
        expect(notifications, 1, reason: '$kernel first size');
        expect(session.aspectRatio, greaterThan(1));

        // ticker 重複同一尺寸：唔再 notify。
        handle.emit(state(size: const Size(1920, 1080)));
        handle.emit(state(size: const Size(1280, 720)));
        await pumpEventQueue();
        expect(notifications, 1, reason: '$kernel ticker repeat');

        // 比例跨越 1（橫→豎）：notify。
        handle.emit(state(size: const Size(720, 1280)));
        await pumpEventQueue();
        expect(notifications, 2, reason: '$kernel crossing 1');
        expect(session.aspectRatio, lessThan(1));

        // audioOnly 變化：notify，audio 分流跟住變。
        handle.emit(state(audioOnly: true));
        await pumpEventQueue();
        expect(notifications, 3, reason: '$kernel audioOnly on');
        expect(session.audio, isTrue);

        handle.emit(state(size: const Size(720, 1280)));
        await pumpEventQueue();
        expect(notifications, 4, reason: '$kernel audioOnly off');
        expect(session.audio, isFalse);

        _close(session);
        await pumpEventQueue();
      }
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    },
  );

  test('native open failure falls back to mpv with a toast', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final handle = _FakeNativeHandle(PlaybackKernel.avplayer)..failOpen = true;
    final store = await openStore();
    final (session, _) = await _open(
      _PlaybackRepository(),
      store,
      nativeHandles: {PlaybackKernel.avplayer: handle},
    );
    await pumpEventQueue();

    expect(session.kernelKind, PlaybackKernel.mpv);
    expect(session.airPlayAvailable, isFalse);
    expect(session.routeNotice, zh('已自动切换到 mpv'));
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  });
  test('native buffering does not cancel a held boost', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final handle = _FakeNativeHandle(PlaybackKernel.avplayer);
    final store = await openStore();
    final (session, _) = await _open(
      _PlaybackRepository(),
      store,
      nativeHandles: {PlaybackKernel.avplayer: handle},
    );
    handle.emit(
      const KernelState(
        position: Duration(seconds: 10),
        duration: Duration(seconds: 100),
        playing: true,
        videoSize: Size(1920, 1080),
      ),
    );
    await pumpEventQueue();
    session.holdBoost();
    expect(session.boosting, isTrue);
    // 原生核 buffering：playing=false 但唔係暫停，boost 要留。
    handle.emit(
      const KernelState(
        position: Duration(seconds: 10),
        duration: Duration(seconds: 100),
        playing: false,
        buffering: true,
        videoSize: Size(1920, 1080),
      ),
    );
    await pumpEventQueue();
    expect(session.boosting, isTrue);
    // 真暫停先取消 boost。
    handle.emit(
      const KernelState(
        position: Duration(seconds: 10),
        duration: Duration(seconds: 100),
        playing: false,
        videoSize: Size(1920, 1080),
      ),
    );
    await pumpEventQueue();
    expect(session.boosting, isFalse);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  });

  test('starting after the native singleton was stolen reloads', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final handle = _FakeNativeHandle(PlaybackKernel.avplayer);
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, _) = await _open(
      repository,
      store,
      autoplay: false,
      nativeHandles: {PlaybackKernel.avplayer: handle},
    );
    final resolvedBefore = repository.resolved.length;
    // 另一個 session 搶走原生單例之後，start 唔可以就咁 play
    // 人哋嗰集，要重新載入自己嗰集。
    handle.current = false;
    session.start(0);
    await pumpEventQueue();
    expect(repository.resolved.length, greaterThan(resolvedBefore));
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  });

  testWidgets('settings sheet shows actual kernel and updates on fallback', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final handle = _FakeNativeHandle(PlaybackKernel.avplayer);
    // session 有真 timer（保存／健康檢查），開 session 同回退
    // 要行 runAsync，唔好喺 testWidgets fake async 入面等。
    final session = await tester.runAsync(() async {
      final store = await openStore();
      final (session, _) = await _open(
        _PlaybackRepository(),
        store,
        nativeHandles: {PlaybackKernel.avplayer: handle},
      );
      return session;
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlaybackSettingsList(
            session: session!,
            onFailure: () {},
            onCast: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('${zh('播放内核')}：AVPlayer'), findsOneWidget);

    // 原生核播放中失敗回退 mpv：設定頁即時跟住變，唔使重開。
    await tester.runAsync(() async {
      handle.emitError('native playback failed');
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(session.kernelKind, PlaybackKernel.mpv);
    expect(find.text('${zh('播放内核')}：mpv'), findsOneWidget);
    expect(session.routeNotice, zh('已自动切换到 mpv'));
    debugDefaultTargetPlatformOverride = null;
  });
}

import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_kernel.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

PlaybackPlan plan(
  String url, {
  Map<String, String> headers = const {},
  String decryptionKey = '',
  bool local = false,
  List<ExternalSubtitle> subtitles = const [],
}) => PlaybackPlan(
  url: url,
  headers: headers,
  decryptionKey: decryptionKey,
  local: local,
  subtitles: subtitles,
);

void main() {
  group('platform kernel declaration', () {
    test('iOS and macOS declare AVPlayer and mpv', () {
      expect(playbackKernelsFor(TargetPlatform.iOS), [
        PlaybackKernel.avplayer,
        PlaybackKernel.mpv,
      ]);
      expect(playbackKernelsFor(TargetPlatform.macOS), [
        PlaybackKernel.avplayer,
        PlaybackKernel.mpv,
      ]);
    });

    test('Android declares ExoPlayer and mpv, Windows mpv only', () {
      expect(playbackKernelsFor(TargetPlatform.android), [
        PlaybackKernel.exoplayer,
        PlaybackKernel.mpv,
      ]);
      expect(playbackKernelsFor(TargetPlatform.windows), [PlaybackKernel.mpv]);
    });

    test('priority orders the declared kernels', () {
      const available = [PlaybackKernel.avplayer, PlaybackKernel.mpv];
      expect(orderedKernels(KernelPriority.avplayerFirst, available), [
        PlaybackKernel.avplayer,
        PlaybackKernel.mpv,
      ]);
      expect(orderedKernels(KernelPriority.mpvFirst, available), [
        PlaybackKernel.mpv,
        PlaybackKernel.avplayer,
      ]);
      expect(
        orderedKernels(KernelPriority.avplayerFirst, const [
          PlaybackKernel.mpv,
        ]),
        [PlaybackKernel.mpv],
      );
    });

    test('priority for another platform falls back to declaration order', () {
      // Android 預設/舊檔 avplayerFirst → ExoPlayer 行先（預設 Exo 優先）。
      const android = [PlaybackKernel.exoplayer, PlaybackKernel.mpv];
      expect(orderedKernels(KernelPriority.avplayerFirst, android), android);
      expect(orderedKernels(KernelPriority.exoplayerFirst, android), android);
      expect(orderedKernels(KernelPriority.mpvFirst, android), [
        PlaybackKernel.mpv,
        PlaybackKernel.exoplayer,
      ]);
      // iOS 同步過嚟 exoplayerFirst → AVPlayer 行先。
      const ios = [PlaybackKernel.avplayer, PlaybackKernel.mpv];
      expect(orderedKernels(KernelPriority.exoplayerFirst, ios), ios);
    });
  });

  group('kernel priority preference', () {
    test('defaults to AVPlayer first for old payloads', () {
      expect(
        PlaybackPreferences.fromJson(const {}).kernelPriority,
        KernelPriority.avplayerFirst,
      );
      expect(
        const PlaybackPreferences().kernelPriority,
        KernelPriority.avplayerFirst,
      );
    });

    test('round trips and unknown values fall back to the default', () {
      const preferences = PlaybackPreferences(
        kernelPriority: KernelPriority.mpvFirst,
      );
      expect(
        PlaybackPreferences.fromJson(preferences.toJson()).kernelPriority,
        KernelPriority.mpvFirst,
      );
      expect(
        PlaybackPreferences.fromJson(const {
          'kernelPriority': 'futureFirst',
        }).kernelPriority,
        KernelPriority.avplayerFirst,
      );
      // 舊檔兩值照讀，新值 round trip。
      expect(
        PlaybackPreferences.fromJson(const {
          'kernelPriority': 'avplayerFirst',
        }).kernelPriority,
        KernelPriority.avplayerFirst,
      );
      expect(
        PlaybackPreferences.fromJson(const {
          'kernelPriority': 'mpvFirst',
        }).kernelPriority,
        KernelPriority.mpvFirst,
      );
      const exo = PlaybackPreferences(
        kernelPriority: KernelPriority.exoplayerFirst,
      );
      expect(
        PlaybackPreferences.fromJson(exo.toJson()).kernelPriority,
        KernelPriority.exoplayerFirst,
      );
      expect(
        preferences
            .copyWith(kernelPriority: KernelPriority.avplayerFirst)
            .kernelPriority,
        KernelPriority.avplayerFirst,
      );
    });
  });

  group('AVPlayer eligibility', () {
    test('loopback proxy plans are eligible even with headers', () {
      final result = avPlayerEligibility(
        plan(
          'http://127.0.0.1:12345/session/index.m3u8',
          headers: const {'Referer': 'https://example.com'},
        ),
      );
      expect(result.eligible, isTrue);
      expect(result.reason, 'loopback_proxy');
    });

    test('direct plans with headers go to mpv', () {
      final result = avPlayerEligibility(
        plan(
          'https://cdn.example.com/index.m3u8',
          headers: const {'Cookie': 'a=b'},
        ),
      );
      expect(result.eligible, isFalse);
      expect(result.reason, 'headers_direct');
    });

    test('raw decryption key plans go to mpv', () {
      final result = avPlayerEligibility(
        plan('http://127.0.0.1:12345/index.m3u8', decryptionKey: 'abcd'),
      );
      expect(result.eligible, isFalse);
      expect(result.reason, 'decryption_key');
    });

    test('plain remote http and https plans are eligible', () {
      expect(
        avPlayerEligibility(plan('https://cdn.example.com/a.m3u8')).eligible,
        isTrue,
      );
      expect(
        avPlayerEligibility(plan('http://cdn.example.com/a.mp4')).eligible,
        isTrue,
      );
    });

    test('local files only for native containers', () {
      expect(
        avPlayerEligibility(plan('file:///tmp/a.mp4', local: true)).eligible,
        isTrue,
      );
      expect(
        avPlayerEligibility(plan('file:///tmp/a.mkv', local: true)).eligible,
        isFalse,
      );
      expect(
        avPlayerEligibility(
          plan('file:///tmp/index.m3u8', local: true),
        ).eligible,
        isFalse,
      );
    });

    test('unknown schemes and empty urls go to mpv', () {
      expect(
        avPlayerEligibility(plan('rtmp://example.com/live')).eligible,
        isFalse,
      );
      expect(avPlayerEligibility(plan('')).eligible, isFalse);
    });
  });

  group('audit regressions eligibility', () {
    test('external subtitle plans go to mpv on both native kernels', () {
      final subtitled = plan(
        'http://127.0.0.1:12345/index.m3u8',
        subtitles: const [ExternalSubtitle(label: '中文', path: '/tmp/a.srt')],
      );
      expect(avPlayerEligibility(subtitled).reason, 'external_subtitles');
      expect(exoPlayerEligibility(subtitled).reason, 'external_subtitles');
      expect(
        chooseKernel(
          priority: KernelPriority.avplayerFirst,
          available: const [PlaybackKernel.avplayer, PlaybackKernel.mpv],
          plan: subtitled,
        ),
        PlaybackKernel.mpv,
      );
    });

    test('unsupported remote containers go to mpv without trying', () {
      for (final name in ['a.mkv', 'a.flv', 'a.avi', 'a.ts']) {
        expect(
          avPlayerEligibility(plan('https://cdn.example.com/$name')).eligible,
          isFalse,
          reason: name,
        );
      }
      for (final name in ['a.flv', 'a.avi', 'a.rmvb']) {
        expect(
          exoPlayerEligibility(plan('https://cdn.example.com/$name')).eligible,
          isFalse,
          reason: name,
        );
      }
      // ExoPlayer 有 Matroska extractor，遠端 mkv 照試。
      expect(
        exoPlayerEligibility(plan('https://cdn.example.com/a.mkv')).eligible,
        isTrue,
      );
    });
  });

  group('ExoPlayer eligibility', () {
    test('direct plans with headers are eligible', () {
      final result = exoPlayerEligibility(
        plan(
          'https://cdn.example.com/index.m3u8',
          headers: const {'Cookie': 'a=b', 'Referer': 'https://example.com'},
        ),
      );
      expect(result.eligible, isTrue);
      expect(result.reason, 'headers_direct');
    });

    test('loopback proxy and plain remote plans are eligible', () {
      expect(
        exoPlayerEligibility(
          plan(
            'http://127.0.0.1:12345/session/index.m3u8',
            headers: const {'Referer': 'https://example.com'},
          ),
        ).reason,
        'loopback_proxy',
      );
      expect(
        exoPlayerEligibility(plan('https://cdn.example.com/a.m3u8')).eligible,
        isTrue,
      );
      expect(
        exoPlayerEligibility(plan('http://cdn.example.com/a.mp4')).eligible,
        isTrue,
      );
    });

    test('raw decryption key plans go to mpv', () {
      final result = exoPlayerEligibility(
        plan('http://127.0.0.1:12345/index.m3u8', decryptionKey: 'abcd'),
      );
      expect(result.eligible, isFalse);
      expect(result.reason, 'decryption_key');
    });

    test('local native containers and audio are eligible', () {
      for (final name in ['a.mp4', 'a.m4v', 'a.mov', 'a.mp3', 'a.flac']) {
        expect(
          exoPlayerEligibility(plan('file:///tmp/$name', local: true)).eligible,
          isTrue,
          reason: name,
        );
      }
    });

    test('local mkv flv ts avi and playlist files go to mpv', () {
      for (final name in ['a.mkv', 'a.flv', 'a.ts', 'a.avi', 'index.m3u8']) {
        expect(
          exoPlayerEligibility(plan('file:///tmp/$name', local: true)).eligible,
          isFalse,
          reason: name,
        );
      }
    });

    test('dash manifests, unknown schemes and empty urls go to mpv', () {
      expect(
        exoPlayerEligibility(plan('https://cdn.example.com/a.mpd')).reason,
        'dash_smooth_unsupported',
      );
      expect(
        exoPlayerEligibility(plan('rtmp://example.com/live')).eligible,
        isFalse,
      );
      expect(exoPlayerEligibility(plan('')).eligible, isFalse);
    });
  });

  group('kernel choice and fallback', () {
    const available = [PlaybackKernel.avplayer, PlaybackKernel.mpv];
    final eligible = plan('http://127.0.0.1:12345/index.m3u8');
    final ineligible = plan(
      'https://cdn.example.com/index.m3u8',
      headers: const {'Referer': 'https://example.com'},
    );

    test('choice follows priority and eligibility', () {
      expect(
        chooseKernel(
          priority: KernelPriority.avplayerFirst,
          available: available,
          plan: eligible,
        ),
        PlaybackKernel.avplayer,
      );
      expect(
        chooseKernel(
          priority: KernelPriority.mpvFirst,
          available: available,
          plan: eligible,
        ),
        PlaybackKernel.mpv,
      );
      expect(
        chooseKernel(
          priority: KernelPriority.avplayerFirst,
          available: available,
          plan: ineligible,
        ),
        PlaybackKernel.mpv,
      );
      expect(
        chooseKernel(
          priority: KernelPriority.avplayerFirst,
          available: const [PlaybackKernel.mpv],
          plan: eligible,
        ),
        PlaybackKernel.mpv,
      );
    });

    test('fallback happens once in both directions', () {
      final fallback = KernelFallback();
      expect(
        fallback.next(
          current: PlaybackKernel.avplayer,
          available: available,
          plan: eligible,
        ),
        PlaybackKernel.mpv,
      );
      expect(
        fallback.next(
          current: PlaybackKernel.mpv,
          available: available,
          plan: eligible,
        ),
        isNull,
      );
      fallback.reset();
      expect(
        fallback.next(
          current: PlaybackKernel.mpv,
          available: available,
          plan: eligible,
        ),
        PlaybackKernel.avplayer,
      );
    });

    test('fallback never goes to an ineligible AVPlayer plan', () {
      final fallback = KernelFallback();
      expect(
        fallback.next(
          current: PlaybackKernel.mpv,
          available: available,
          plan: ineligible,
        ),
        isNull,
      );
      expect(fallback.used, isFalse);
    });

    test('android default chooses ExoPlayer, mpv priority chooses mpv', () {
      const android = [PlaybackKernel.exoplayer, PlaybackKernel.mpv];
      final direct = plan(
        'https://cdn.example.com/index.m3u8',
        headers: const {'Cookie': 'a=b'},
      );
      // 預設存檔 avplayerFirst 喺 Android 即 Exo 優先，headers 直連合資格。
      expect(
        chooseKernel(
          priority: KernelPriority.avplayerFirst,
          available: android,
          plan: direct,
        ),
        PlaybackKernel.exoplayer,
      );
      expect(
        chooseKernel(
          priority: KernelPriority.mpvFirst,
          available: android,
          plan: direct,
        ),
        PlaybackKernel.mpv,
      );
      // 本地 mkv 唔合資格，即使 Exo 優先都直接 mpv。
      expect(
        chooseKernel(
          priority: KernelPriority.exoplayerFirst,
          available: android,
          plan: plan('file:///tmp/a.mkv', local: true),
        ),
        PlaybackKernel.mpv,
      );
    });

    test('exoplayer fallback happens once in both directions', () {
      const android = [PlaybackKernel.exoplayer, PlaybackKernel.mpv];
      final fallback = KernelFallback();
      expect(
        fallback.next(
          current: PlaybackKernel.exoplayer,
          available: android,
          plan: eligible,
        ),
        PlaybackKernel.mpv,
      );
      expect(
        fallback.next(
          current: PlaybackKernel.mpv,
          available: android,
          plan: eligible,
        ),
        isNull,
      );
      fallback.reset();
      expect(
        fallback.next(
          current: PlaybackKernel.mpv,
          available: android,
          plan: eligible,
        ),
        PlaybackKernel.exoplayer,
      );
      // 唔合資格 plan 唔回退去 ExoPlayer，唔消耗回退次數。
      final blocked = KernelFallback();
      expect(
        blocked.next(
          current: PlaybackKernel.mpv,
          available: android,
          plan: plan('file:///tmp/a.mkv', local: true),
        ),
        isNull,
      );
      expect(blocked.used, isFalse);
    });

    test('single kernel platforms have no fallback', () {
      expect(
        KernelFallback().next(
          current: PlaybackKernel.mpv,
          available: const [PlaybackKernel.mpv],
          plan: eligible,
        ),
        isNull,
      );
    });
  });

  group('no picture detection', () {
    test('stalled without picture after timeout', () {
      expect(
        kernelNoPicture(
          state: const KernelState(buffering: true),
          elapsed: const Duration(seconds: 13),
          audio: false,
          playIntent: true,
        ),
        isTrue,
      );
      expect(
        kernelNoPicture(
          state: const KernelState(
            position: Duration(seconds: 5),
            videoSize: Size(1280, 720),
          ),
          elapsed: const Duration(seconds: 13),
          audio: false,
          playIntent: true,
        ),
        isFalse,
      );
      expect(
        kernelNoPicture(
          state: const KernelState(position: Duration(seconds: 5)),
          elapsed: const Duration(seconds: 13),
          audio: true,
          playIntent: true,
        ),
        isFalse,
      );
      expect(
        kernelNoPicture(
          state: const KernelState(),
          elapsed: const Duration(seconds: 3),
          audio: false,
          playIntent: true,
        ),
        isFalse,
      );
    });
  });

  group('no picture audit regressions', () {
    test('resume position without progress is still dead', () {
      expect(
        kernelNoPicture(
          state: const KernelState(position: Duration(seconds: 600)),
          elapsed: const Duration(seconds: 13),
          audio: false,
          playIntent: true,
          startPosition: const Duration(seconds: 600),
        ),
        isTrue,
      );
      expect(
        kernelNoPicture(
          state: const KernelState(position: Duration(seconds: 605)),
          elapsed: const Duration(seconds: 13),
          audio: true,
          playIntent: true,
          startPosition: const Duration(seconds: 600),
        ),
        isFalse,
      );
    });

    test('slow buffering with buffer ahead is not killed', () {
      expect(
        kernelNoPicture(
          state: const KernelState(
            buffering: true,
            buffer: Duration(seconds: 30),
          ),
          elapsed: const Duration(seconds: 13),
          audio: false,
          playIntent: true,
        ),
        isFalse,
      );
    });

    test('completed and audio-only states are exempt', () {
      expect(
        kernelNoPicture(
          state: const KernelState(completed: true),
          elapsed: const Duration(seconds: 13),
          audio: false,
          playIntent: true,
        ),
        isFalse,
      );
      expect(
        kernelNoPicture(
          state: const KernelState(
            position: Duration(seconds: 5),
            audioOnly: true,
          ),
          elapsed: const Duration(seconds: 13),
          audio: false,
          playIntent: true,
        ),
        isFalse,
      );
    });
  });

  group('AVPlayer handle with mock channel', () {
    test('open sends url and events update state', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final calls = <MethodCall>[];
      const channel = MethodChannel('test/avplayer');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });
      final events = StreamController<dynamic>();
      final handle = AvPlayerKernelHandle(
        channel: channel,
        events: events.stream,
      );
      await handle.open(
        plan('http://127.0.0.1:12345/index.m3u8'),
        positionSeconds: 12,
        play: true,
        volume: 80,
        rate: 1.5,
      );
      expect(calls.single.method, 'open');
      final arguments = calls.single.arguments as Map;
      expect(arguments['url'], 'http://127.0.0.1:12345/index.m3u8');
      expect(arguments['startMs'], 12000);
      expect(arguments['volume'], 0.8);
      expect(arguments['rate'], 1.5);

      final states = <KernelState>[];
      final subscription = handle.stream.listen(states.add);
      events.add({
        'type': 'state',
        'positionMs': 13000,
        'durationMs': 60000,
        'bufferMs': 20000,
        'playing': true,
        'buffering': false,
        'completed': false,
        'volume': 80,
        'rate': 1.5,
        'videoWidth': 1280,
        'videoHeight': 720,
      });
      await Future<void>.delayed(Duration.zero);
      expect(handle.state.position, const Duration(seconds: 13));
      expect(handle.state.videoSize, const Size(1280, 720));
      expect(states, isNotEmpty);

      final errors = <String>[];
      final errorSubscription = handle.errors.listen(errors.add);
      events.add({'type': 'error', 'message': 'boom'});
      await Future<void>.delayed(Duration.zero);
      expect(errors, ['boom']);

      await subscription.cancel();
      await errorSubscription.cancel();
      await handle.dispose();
      await events.close();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
  });

  group('channel handle audit regressions', () {
    test('local bare path becomes file uri and state normalizes', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final calls = <MethodCall>[];
      const channel = MethodChannel('test/audit');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });
      final events = StreamController<dynamic>();
      final handle = AvPlayerKernelHandle(
        channel: channel,
        events: events.stream,
      );
      await handle.open(
        plan('/tmp/中文 目錄/a.mp4', local: true),
        positionSeconds: 42,
        play: true,
        volume: 0,
        rate: 1.5,
      );
      final arguments = calls.single.arguments as Map;
      expect(arguments['url'], startsWith('file:///tmp/'));
      expect(arguments['url'], isNot(contains(' ')));
      // open 後 state 位置係續播位，唔係 0，唔會覆寫進度。
      expect(handle.state.position, const Duration(seconds: 42));
      expect(handle.state.volume, 0);

      // seek 返中間但原生 completed 旗未清、rate=0：正規化。
      events.add({
        'type': 'state',
        'positionMs': 10000,
        'durationMs': 60000,
        'bufferMs': 20000,
        'playing': false,
        'buffering': false,
        'completed': true,
        'volume': 0,
        'rate': 0,
        'videoWidth': 1280,
        'videoHeight': 720,
      });
      await Future<void>.delayed(Duration.zero);
      expect(handle.state.completed, isFalse);
      expect(handle.state.rate, 1.5);

      await handle.dispose();
      await events.close();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
  });

  group('channel handle cross-session order', () {
    test('old dispose stop runs before new session open', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final calls = <String>[];
      const channel = MethodChannel('test/order');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            return null;
          });
      final first = AvPlayerKernelHandle(
        channel: channel,
        events: const Stream<dynamic>.empty(),
      );
      final second = AvPlayerKernelHandle(
        channel: channel,
        events: const Stream<dynamic>.empty(),
      );
      await first.open(
        plan('https://cdn.example.com/a.m3u8'),
        positionSeconds: 0,
        play: true,
        volume: 100,
        rate: 1,
      );
      calls.clear();
      // 舊 session dispose 未等完，新 session 即刻 open（切源重入）。
      final disposing = first.dispose();
      await second.open(
        plan('https://cdn.example.com/a.m3u8'),
        positionSeconds: 0,
        play: true,
        volume: 100,
        rate: 1,
      );
      await disposing;
      expect(calls, ['stop', 'open']);
      await second.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
  });

  group('channel handle singleton ownership', () {
    test('stolen handle commands do not reach the native player', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final calls = <String>[];
      const channel = MethodChannel('test/owner');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            return null;
          });
      final first = AvPlayerKernelHandle(
        channel: channel,
        events: StreamController<dynamic>.broadcast().stream,
      );
      final second = AvPlayerKernelHandle(
        channel: channel,
        events: StreamController<dynamic>.broadcast().stream,
      );
      final episode = plan('https://cdn.example.com/a.m3u8');
      await first.open(
        episode,
        positionSeconds: 0,
        play: true,
        volume: 100,
        rate: 1,
      );
      // open 搶返 ownership 同事件流，唔理邊個 handle 後訂閱。
      expect(first.isCurrent, isTrue);
      await second.open(
        episode,
        positionSeconds: 0,
        play: true,
        volume: 100,
        rate: 1,
      );
      expect(second.isCurrent, isTrue);
      expect(first.isCurrent, isFalse);
      calls.clear();
      // 俾人搶走嘅舊 handle 嘅命令唔可以掂到而家播緊嗰劇。
      await first.pause();
      await first.seek(const Duration(seconds: 30));
      await first.stop();
      expect(calls, isEmpty);
      // 舊 handle 重新 open 搶返 ownership 同事件流。
      await first.open(
        episode,
        positionSeconds: 5,
        play: true,
        volume: 100,
        rate: 1,
      );
      expect(first.isCurrent, isTrue);
      expect(second.isCurrent, isFalse);
      calls.clear();
      await second.pause();
      expect(calls, isEmpty);
      // 唔係 latest 嘅 handle dispose 唔可以 stop 人哋嗰集。
      await second.dispose();
      expect(calls, isEmpty);
      await first.dispose();
      expect(calls, ['stop']);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
  });

  group('ExoPlayer handle with mock channel', () {
    test('open sends headers and events update state', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final calls = <MethodCall>[];
      const channel = MethodChannel('test/exoplayer');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });
      final events = StreamController<dynamic>();
      final handle = ExoPlayerKernelHandle(
        channel: channel,
        events: events.stream,
      );
      expect(handle.kind, PlaybackKernel.exoplayer);
      await handle.open(
        plan(
          'https://cdn.example.com/index.m3u8',
          headers: const {'Cookie': 'a=b'},
        ),
        positionSeconds: 3,
        play: true,
        volume: 50,
        rate: 1.25,
      );
      expect(calls.single.method, 'open');
      final arguments = calls.single.arguments as Map;
      expect(arguments['headers'], {'Cookie': 'a=b'});
      expect(arguments['startMs'], 3000);
      expect(arguments['volume'], 0.5);

      events.add({
        'type': 'state',
        'positionMs': 4000,
        'durationMs': 60000,
        'bufferMs': 9000,
        'playing': true,
        'buffering': false,
        'completed': false,
        'volume': 50,
        'rate': 1.25,
        'videoWidth': 1920,
        'videoHeight': 1080,
      });
      await Future<void>.delayed(Duration.zero);
      expect(handle.state.videoSize, const Size(1920, 1080));

      final errors = <String>[];
      final subscription = handle.errors.listen(errors.add);
      events.add({'type': 'error', 'message': 'exoplayer_error io'});
      await Future<void>.delayed(Duration.zero);
      expect(errors, ['exoplayer_error io']);

      await subscription.cancel();
      await handle.dispose();
      await events.close();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
  });
}

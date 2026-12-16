import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preloader.dart';

class _FakeRepository extends AppRepository {
  _FakeRepository(this.plans);
  final List<PlaybackPlan> plans;
  var preloadCalls = 0;
  final released = <String>[];

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    bool adBlock = true,
  }) async => plans[preloadCalls++];

  @override
  Future<void> release(String session) async => released.add(session);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final drama = Drama(id: 'demo:1', source: 'demo', title: '示範劇');
  final episode = Episode({'id': 'e2', 'currentEpisode': 2}, 2);
  final now = DateTime(2026, 12, 17, 2, 0);

  test('credential expiring within tolerance re-resolves once', () async {
    final repo = _FakeRepository([
      PlaybackPlan(
        url: 'https://example.com/stale.m3u8',
        session: 'stale',
        expiresAt: now.add(const Duration(minutes: 1)).millisecondsSinceEpoch,
      ),
      PlaybackPlan(
        url: 'https://example.com/fresh.m3u8',
        session: 'fresh',
        expiresAt: now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
      ),
    ]);
    final preloader = PlaybackPreloader(repo, now: () => now);
    preloader.prepare(drama, episode);
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(repo.preloadCalls, 2);
    expect(repo.released, ['stale']);
    expect(preloader.ready, isTrue);
    expect(preloader.error, isEmpty);
    expect(preloader.take(drama, episode)?.session, 'fresh');
  });

  test('fresh credential does not re-resolve', () async {
    final repo = _FakeRepository([
      PlaybackPlan(
        url: 'https://example.com/fresh.m3u8',
        session: 'fresh',
        expiresAt: now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
      ),
    ]);
    final preloader = PlaybackPreloader(repo, now: () => now);
    preloader.prepare(drama, episode);
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(repo.preloadCalls, 1);
    expect(preloader.ready, isTrue);
  });
}

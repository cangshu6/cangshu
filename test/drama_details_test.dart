import 'package:duanju_app/drama_details.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/local_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

DramaDetails _open(FakeRepository repository, LocalStore store, Drama drama) {
  final details = DramaDetails(repository, store, drama);
  addTearDown(details.dispose);
  return details;
}

class _VerifyRepository extends FakeRepository {
  int verifyRequests = 0;
  bool failFirstDetail = false;
  int seasonsRequests = 0;
  bool failFirstSeasons = false;

  @override
  Future<List<DramaSeason>> seasons(Drama drama) async {
    seasonsRequests++;
    if (failFirstSeasons && seasonsRequests == 1) {
      throw StateError('需要验证');
    }
    return [DramaSeason(number: 1, drama: drama)];
  }

  @override
  Future<void> ensureVerified(String source) async {
    verifyRequests++;
  }

  @override
  Future<DramaDetail> detail(Drama drama, {bool force = false}) async {
    if (failFirstDetail && detailRequests == 0) {
      detailRequests++;
      throw StateError('需要验证');
    }
    return super.detail(drama, force: force);
  }
}

void main() {
  final first = drama('a', title: '剧甲');

  test('loads episodes and opens the group of the resume episode', () async {
    final repository = FakeRepository()
      ..details[first.id] = dramaDetail(
        Drama(id: first.id, source: first.source, title: '剧甲', tags: ['甜宠']),
      );
    final store = await openStore();
    await store.saveWatch(watching(first, episode: 35));
    final details = _open(repository, store, first);
    await pumpEventQueue();

    expect(details.loading, isFalse);
    expect(details.drama.tags, ['甜宠']);
    expect(details.episodes, hasLength(80));
    expect(details.groupCount, 3);
    expect(details.group, 1);
    expect(details.groupLabel(2), '61-80');
    expect(details.groupEpisodes.first.number, 31);
    expect(details.currentIndex, 34);
    expect(details.resumeIndex, 34);

    details.selectGroup(2);
    expect(details.groupEpisodes.map((episode) => episode.number).last, 80);
  });

  test('a finished episode resumes from the next one', () async {
    final repository = FakeRepository()
      ..details[first.id] = dramaDetail(first, count: 10);
    final store = await openStore();
    await store.saveWatch(watching(first, episode: 4, position: 100));
    final details = _open(repository, store, first);
    await pumpEventQueue();

    expect(details.currentIndex, 3);
    expect(details.resumeIndex, 4);
    expect(details.groupCount, 1);
  });

  test('failures keep the drama and can be retried', () async {
    final repository = FakeRepository()..detailFailure = '站源超时';
    final details = _open(repository, await openStore(), first);
    await pumpEventQueue();

    expect(details.error, contains('站源超时'));
    expect(details.drama.title, '剧甲');
    expect(details.episodes, isEmpty);

    repository
      ..detailFailure = ''
      ..details[first.id] = dramaDetail(first, count: 3);
    await details.load();
    expect(details.error, isNull);
    expect(details.episodes, hasLength(3));
  });

  test('detail loads without waiting for verification', () async {
    final repository = _VerifyRepository()
      ..details[first.id] = dramaDetail(first, count: 3);
    final details = _open(repository, await openStore(), first);
    await pumpEventQueue();

    expect(details.loading, isFalse);
    expect(details.episodes, hasLength(3));
    // 首屏唔等 ensureVerified：成功就根本唔叫佢。
    expect(repository.verifyRequests, 0);
  });

  test('failed detail verifies once and retries', () async {
    final repository = _VerifyRepository()
      ..failFirstDetail = true
      ..details[first.id] = dramaDetail(first, count: 3);
    final details = _open(repository, await openStore(), first);
    await pumpEventQueue();

    expect(repository.verifyRequests, 1);
    expect(details.error, isNull);
    expect(details.episodes, hasLength(3));
  });

  test('seasons reload after verification retry succeeds', () async {
    final repository = _VerifyRepository()
      ..failFirstDetail = true
      ..failFirstSeasons = true
      ..details[first.id] = dramaDetail(first, count: 3);
    final details = _open(repository, await openStore(), first);
    await pumpEventQueue();

    expect(details.episodes, hasLength(3));
    expect(details.seasons, hasLength(1));
  });

  test('disabled sources are never requested', () async {
    final repository = FakeRepository();
    final store = await openStore();
    await store.setSourceEnabled('dsd', false);
    final details = _open(repository, store, drama('x', source: 'dsd'));
    await pumpEventQueue();

    expect(details.allowed, isFalse);
    expect(repository.detailRequests, 0);
  });
}

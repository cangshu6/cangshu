import 'dart:io';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

List<Future<Object?> Function()> _requests(
  NativeRepository repository,
  Drama drama,
) {
  final episode = Episode({'id': '1'}, 1);
  return [
    () => repository.catalog(drama.source),
    () => repository.cached(drama.source),
    () => repository.categories(drama.source),
    () => repository.detail(drama),
    () => repository.cover(drama),
    () => repository.resolve(drama, episode),
    () => repository.enqueueDownloads(DramaDetail(drama, [episode]), [episode]),
    () => repository.localPlayback(drama, episode),
  ];
}

Matcher _failure(Object message) => throwsA(
  isA<AppFailure>().having((failure) => failure.message, 'message', message),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('sources outside this edition never reach the native core', () async {
    final repository = NativeRepository(background: true);
    for (final source in [
      ...SourceSite.allValues
          .where((site) => !SourceSite.isAvailable(site.id))
          .map((site) => site.id),
      'unknown',
    ]) {
      for (final request in _requests(repository, drama('1', source: source))) {
        await expectLater(request(), _failure('當前版本不包含此站源'));
      }
    }
  });

  test('a source the user disabled is stopped first', () async {
    final store = await openStore();
    await store.setSourceEnabled('huangdou', false);
    final repository = NativeRepository()..access = store;
    expect(repository.supportsDownloads, isTrue);

    final denied = drama('2', source: 'huangdou');
    for (final request in _requests(repository, denied)) {
      await expectLater(request(), _failure('沒有此操作權限'));
    }
  });

  test('a locked store is stopped before any request', () async {
    final directory = Directory.systemTemp.createTempSync('local-store-');
    addTearDown(() => directory.delete(recursive: true));
    final root = Directory(path.join(directory.path, 'store'));
    for (final name in ['users.json', 'users.json.bak']) {
      final file = File(path.join(root.path, name));
      await file.parent.create(recursive: true);
      await file.writeAsString('[]');
    }
    // 有實質資料先鎖定；冇資料嘅殘缺 marker 會自癒（首次安裝）。
    await File(
      path.join(root.path, 'favorites.json'),
    ).writeAsString('[{"id":"hongguo:1","source":"hongguo"}]');
    SharedPreferences.setMockInitialValues({});
    final store = await LocalStore.open(
      await SharedPreferences.getInstance(),
      LocalFiles(root),
    );
    addTearDown(store.dispose);
    expect(store.locked, isTrue);
    final repository = NativeRepository()..access = store;
    await expectLater(repository.catalog('hongguo'), _failure('紀錄已鎖定'));
  });

  test('tmdb cover exempt only for official image host', () async {
    expect(
      tmdbCoverAllowed('tmdb', 'https://image.tmdb.org/t/p/w500/p.jpg'),
      isTrue,
    );
    expect(tmdbCoverAllowed('tmdb', 'https://example.com/p.jpg'), isFalse);
    expect(
      tmdbCoverAllowed('tmdb', 'https://image.tmdb.org.evil.com/p.jpg'),
      isFalse,
    );
    expect(
      tmdbCoverAllowed('unknown', 'https://image.tmdb.org/t/p/w500/p.jpg'),
      isFalse,
    );
    expect(
      tmdbCoverAllowed('tmdb', 'http://image.tmdb.org/t/p/w500/p.jpg'),
      isFalse,
    );
    final repository = NativeRepository(background: true);
    final evil = Drama(
      id: 'tmdb:movie:603',
      source: 'tmdb',
      title: 'x',
      cover: 'https://example.com/p.jpg',
    );
    await expectLater(repository.cover(evil), _failure('當前版本不包含此站源'));
    final good = Drama(
      id: 'tmdb:movie:603',
      source: 'tmdb',
      title: 'x',
      cover: 'https://image.tmdb.org/t/p/w500/p.jpg',
    );
    await expectLater(repository.detail(good), _failure('當前版本不包含此站源'));
  });
}

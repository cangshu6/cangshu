import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/same_title.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/detail/detail_page.dart';

import 'support/fakes.dart';

class _SameTitleRepository extends FakeRepository {
  final searched = <String>[];

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
    Map<String, String> filters = const {},
    bool tagSearch = false,
  }) async {
    searched.add(source);
    return CatalogPage([
      Drama(id: '$source:1', source: source, title: '总裁的替身娇妻'),
    ], page: page);
  }

  @override
  Future<String> cover(Drama drama, {bool force = false}) async => '';
}

void main() {
  setUp(() {
    SameTitleFinder.clearCache();
    SourceSite.install(const [
      SourceSite('mod-a', 'A 站', '', shortDrama: true, pagedSearch: true),
      SourceSite('mod-b', 'B 站', '', shortDrama: true, pagedSearch: true),
      SourceSite('mod-c', 'C 站', '', shortDrama: true, pagedSearch: true),
    ]);
  });

  testWidgets('same-title search is lazy: no pool search until swap tapped', (
    tester,
  ) async {
    final store = await openStore();
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(preopen: false),
    );
    final repository = _SameTitleRepository();
    const drama = Drama(
      id: 'mod-a:1',
      source: 'mod-a',
      title: '总裁的替身娇妻',
      episodes: 80,
    );
    repository.details[drama.id] = DramaDetail(drama, [
      Episode({'id': 'e1'}, 1),
      Episode({'id': 'e2'}, 2),
    ]);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        formFactor: FormFactor.phone,
        child: MaterialApp(
          home: DetailPage(store: store, drama: drama),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // 入頁等埋舊自動查詢嘅延遲時間，都唔應該查全池；
    // ⇄ 掣即刻出，唔等查詢結果。
    await tester.pump(const Duration(seconds: 2));
    expect(repository.searched, isEmpty);
    expect(find.byIcon(Icons.swap_horiz_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.swap_horiz_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // 撳完先查，而且唔查自己源 mod-a。
    expect(repository.searched, unorderedEquals(['mod-b', 'mod-c']));
    expect(find.text('B 站'), findsOneWidget);
    expect(find.text('C 站'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

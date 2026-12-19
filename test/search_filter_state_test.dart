import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/search/search_page.dart';
import 'package:flutter_test/flutter_test.dart';

CatalogFilterGroup _group(String id) => CatalogFilterGroup(id, id, const [
  CatalogFilterOption('', '全部'),
  CatalogFilterOption('x', '選項'),
]);

void main() {
  test('switching source mid-load does not strand the new source', () async {
    final state = SearchFilterState();
    final catalogA = Object();
    final catalogB = Object();
    var current = catalogA;
    final slowA = Completer<List<CatalogFilterGroup>>();

    final loadA = state.load(
      catalog: catalogA,
      epoch: 0,
      isCurrent: () => identical(current, catalogA),
      fetch: () => slowA.future,
    );
    // 切去 B：B 嘅載入唔可以俾 A 嘅在途載入擋走。
    current = catalogB;
    state.reset();
    final installedB = await state.load(
      catalog: catalogB,
      epoch: 0,
      isCurrent: () => identical(current, catalogB),
      fetch: () async => [_group('b')],
    );
    expect(installedB, isTrue);
    expect([for (final group in state.groups!) group.id], ['b']);

    // A 之後完成：舊源結果唔可以覆蓋 B。
    slowA.complete([_group('a')]);
    expect(await loadA, isFalse);
    expect([for (final group in state.groups!) group.id], ['b']);
  });

  test('same source and epoch loads once, epoch change reloads', () async {
    final state = SearchFilterState();
    final catalog = Object();
    var fetches = 0;
    Future<List<CatalogFilterGroup>> fetch() async {
      fetches++;
      return [_group('g$fetches')];
    }

    expect(
      await state.load(
        catalog: catalog,
        epoch: 1,
        isCurrent: () => true,
        fetch: fetch,
      ),
      isTrue,
    );
    expect(
      await state.load(
        catalog: catalog,
        epoch: 1,
        isCurrent: () => true,
        fetch: fetch,
      ),
      isFalse,
    );
    expect(fetches, 1);

    // 模組更新（epoch 加一）：舊 groups 即刻失效並重攞。
    expect(state.invalidateIfEpochChanged(2), isTrue);
    expect(state.groups, isNull);
    expect(
      await state.load(
        catalog: catalog,
        epoch: 2,
        isCurrent: () => true,
        fetch: fetch,
      ),
      isTrue,
    );
    expect(fetches, 2);
    expect([for (final group in state.groups!) group.id], ['g2']);
  });

  test(
    'failed fetch installs empty groups instead of retrying forever',
    () async {
      final state = SearchFilterState();
      final installed = await state.load(
        catalog: Object(),
        epoch: 0,
        isCurrent: () => true,
        fetch: () async => throw StateError('boom'),
      );
      expect(installed, isTrue);
      expect(state.groups, isEmpty);
    },
  );
}

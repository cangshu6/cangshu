import 'package:duanju_app/models.dart';
import 'package:duanju_app/sync_models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Drama _season(
  String key,
  String title, {
  String source = 'hongguo',
  String seriesId = 'series-1',
  String seriesTitle = '葬天塔',
  int episodes = 80,
}) => Drama(
  id: '$source:$key',
  source: source,
  title: title,
  cover: 'https://example.com/$key.jpg',
  episodes: episodes,
  seriesId: seriesId,
  seriesTitle: seriesTitle,
);

void main() {
  group('searchDisplayItems 合併季數開關', () {
    final items = [
      _season('s1', '葬天塔第一季', episodes: 80),
      _season('s2', '葬天塔第二季', episodes: 60),
      _season('live', '葬天塔真人版', episodes: 40),
      const Drama(id: 'hongguo:other', source: 'hongguo', title: '其他劇'),
    ];

    test('開：同 seriesId 合併成一張卡，標題用系列名，記季數', () {
      final shown = searchDisplayItems(items, mergeSeasons: true);
      expect(shown, hasLength(2));
      expect(shown.first.title, '葬天塔');
      expect(shown.first.seriesSeasons, 3);
      expect(shown.first.id, 'hongguo:s1');
      expect(shown.last.title, '其他劇');
    });

    test('關：逐條獨立顯示，用返各自標題、封面、集數，唔記季數', () {
      final shown = searchDisplayItems(items, mergeSeasons: false);
      expect(shown, hasLength(4));
      expect(
        [for (final drama in shown) drama.title],
        ['葬天塔第一季', '葬天塔第二季', '葬天塔真人版', '其他劇'],
      );
      expect(
        [for (final drama in shown) drama.cover],
        [
          'https://example.com/s1.jpg',
          'https://example.com/s2.jpg',
          'https://example.com/live.jpg',
          '',
        ],
      );
      expect([for (final drama in shown) drama.episodes], [80, 60, 40, 0]);
      expect(shown.every((drama) => drama.seriesSeasons == 0), isTrue);
      // 原始清單唔受影響，切返開即刻回復合併卡。
      expect(searchDisplayItems(items, mergeSeasons: true), hasLength(2));
    });

    test('跨頁追加：兩種模式都唔重複唔漏條目', () {
      // 第一頁得第一季，第二頁先嚟第二、三季（同 seriesId 跨頁）。
      final page1 = [_season('s1', '葬天塔第一季')];
      final page2 = [_season('s2', '葬天塔第二季'), _season('s3', '葬天塔第三季')];
      final all = [...page1, ...page2];

      final merged = searchDisplayItems(all, mergeSeasons: true);
      expect(merged, hasLength(1));
      expect(merged.single.seriesSeasons, 3);

      final split = searchDisplayItems(all, mergeSeasons: false);
      expect(
        [for (final drama in split) drama.id],
        ['hongguo:s1', 'hongguo:s2', 'hongguo:s3'],
      );
    });

    test('唔同站源同 seriesId 唔合併', () {
      final shown = searchDisplayItems([
        _season('a', '葬天塔第一季'),
        _season('b', '葬天塔第一季', source: 'other'),
      ], mergeSeasons: true);
      expect(shown, hasLength(2));
    });
  });

  group('searchMergeSeasons 持久化', () {
    test('預設開（維持舊行為）', () async {
      final store = await openStore();
      expect(store.searchMergeSeasons, isTrue);
    });

    test('關咗之後重開 App 記住選擇，開返亦記住', () async {
      final store = await openStore();
      await store.setSearchMergeSeasons(false);
      expect(store.searchMergeSeasons, isFalse);

      final restarted = await restartStore(store);
      expect(restarted.searchMergeSeasons, isFalse);

      await restarted.setSearchMergeSeasons(true);
      final again = await restartStore(restarted);
      expect(again.searchMergeSeasons, isTrue);
    });

    test('同其他搜尋偏好一樣跟同步，唔入排除清單', () {
      expect(syncExcludedGlobalKeys, isNot(contains('searchMergeSeasons')));
      expect(syncExcludedUserKeys, isNot(contains('searchMergeSeasons')));
    });
  });
}

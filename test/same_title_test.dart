import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/same_title.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('normalizeDramaTitle', () {
    test('strips punctuation, spaces and full-width forms', () {
      expect(normalizeDramaTitle('总裁的替身娇妻'), normalizeDramaTitle('《总裁的替身娇妻》'));
      expect(normalizeDramaTitle('总裁的替身娇妻'), normalizeDramaTitle('总裁 的 替身 娇妻'));
      expect(normalizeDramaTitle('总裁的替身娇妻'), normalizeDramaTitle('總裁的替身嬌妻'));
      expect(normalizeDramaTitle('ABC 123'), normalizeDramaTitle('ＡＢＣ１２３'));
    });

    test('simplified and traditional spellings share one key', () {
      expect(normalizeDramaTitle('霸总的替身娇妻'), normalizeDramaTitle('霸總的替身嬌妻'));
    });
  });

  group('searchQueryForTitle', () {
    test('strips generic bracketed suffixes, keeps spaces', () {
      expect(searchQueryForTitle('总裁的替身娇妻（全集）'), '总裁的替身娇妻');
      expect(searchQueryForTitle('总裁 的 替身娇妻 [短剧]'), '总裁 的 替身娇妻');
    });

    test('simplified and traditional spellings give one query', () {
      expect(
        searchQueryForTitle('總裁的替身嬌妻（短剧）'),
        searchQueryForTitle('总裁的替身娇妻'),
      );
      expect(searchQueryForTitle('總裁的替身嬌妻'), '总裁的替身娇妻');
    });

    test('strips outer book-title brackets and nested suffixes', () {
      expect(searchQueryForTitle('《总裁的替身娇妻》'), '总裁的替身娇妻');
      expect(searchQueryForTitle('《总裁的替身娇妻（全集）》'), '总裁的替身娇妻');
    });

    test('does not strip season suffixes', () {
      expect(searchQueryForTitle('总裁的替身娇妻第二季'), '总裁的替身娇妻第二季');
      expect(searchQueryForTitle('总裁的替身娇妻（重制版）'), '总裁的替身娇妻（重制版）');
    });
  });

  group('matchConfidence', () {
    test('exact normalized match is 1.0', () {
      expect(matchConfidence('总裁的替身娇妻', '總裁的替身嬌妻'), 1.0);
    });

    test('generic bracketed suffix still matches at 0.85', () {
      expect(matchConfidence('总裁的替身娇妻', '总裁的替身娇妻（全集）'), 0.85);
      expect(matchConfidence('总裁的替身娇妻（短剧）', '总裁的替身娇妻'), 0.85);
    });

    test('season suffix does not match', () {
      expect(matchConfidence('总裁的替身娇妻', '总裁的替身娇妻第二季'), 0);
    });

    test('non-generic bracketed suffix does not match', () {
      expect(matchConfidence('总裁的替身娇妻', '总裁的替身娇妻（重制版）'), 0);
    });

    test('different drama does not match', () {
      expect(matchConfidence('总裁的替身娇妻', '重生之我在霸总手下当保姆'), 0);
    });

    test('single-character titles never match', () {
      expect(matchConfidence('爱', '爱'), 0);
    });
  });

  group('SameTitleSnapshot', () {
    test('isStale follows the 7 day TTL', () {
      final fresh = SameTitleSnapshot(
        matches: const [],
        fetchedAt: DateTime.now().subtract(const Duration(days: 6)),
      );
      final stale = SameTitleSnapshot(
        matches: const [],
        fetchedAt: DateTime.now().subtract(const Duration(days: 8)),
      );
      expect(fresh.isStale, isFalse);
      expect(stale.isStale, isTrue);
    });

    test('age text counts minutes', () {
      expect(
        sameTitleAgeText(DateTime.now().subtract(const Duration(minutes: 5))),
        '更新于 5 分钟前',
      );
    });
  });

  group('isShortDramaWork trigger', () {
    Drama work({String category = '', List<String> tags = const []}) => Drama(
      id: 'mod:1',
      source: 'mod',
      title: '全族托举农门状元郎第六季',
      category: category,
      tags: tags,
    );

    test('shortDrama module: every work triggers', () {
      const site = SourceSite('mod', '短劇站', '', shortDrama: true);
      expect(site.isShortDramaWork(work()), isTrue);
      expect(site.isShortDramaWork(work(tags: const ['电影'])), isTrue);
    });

    test('hasShortDrama module: short category work triggers, '
        'local origin included', () {
      const local = SourceSite(
        'pandflix',
        'PandFlix',
        '',
        hasShortDrama: true,
        origin: 'local',
      );
      const store = SourceSite(
        'pandflix',
        'PandFlix',
        '',
        hasShortDrama: true,
        origin: 'store',
      );
      expect(local.isShortDramaWork(work(tags: const ['短剧'])), isTrue);
      expect(store.isShortDramaWork(work(tags: const ['短劇'])), isTrue);
      expect(local.isShortDramaWork(work(category: '短剧')), isTrue);
    });

    test('hasShortDrama module: non-short work does not trigger', () {
      const site = SourceSite('mod', '影視站', '', hasShortDrama: true);
      expect(site.isShortDramaWork(work(tags: const ['电影'])), isFalse);
      expect(site.isShortDramaWork(work()), isFalse);
    });

    test('undeclared module never triggers', () {
      const site = SourceSite('mod', '普通站', '');
      expect(site.isShortDramaWork(work(tags: const ['短剧'])), isFalse);
    });
  });

  group('SameTitleFinder', () {
    const sourceA = SourceSite(
      'mod-a',
      'A 站',
      '',
      shortDrama: true,
      pagedSearch: true,
    );
    const sourceB = SourceSite(
      'mod-b',
      'B 站',
      '',
      shortDrama: true,
      pagedSearch: true,
    );

    setUp(SameTitleFinder.clearCache);

    Future<CatalogPage> searchFake(String sourceId, String query, int page) async {
      if (sourceId == 'mod-a') {
        return CatalogPage([
          const Drama(id: 'mod-a:1', source: 'mod-a', title: '总裁的替身娇妻'),
          const Drama(id: 'mod-a:2', source: 'mod-a', title: '总裁的替身娇妻第二季'),
        ]);
      }
      throw StateError('boom');
    }

    test('names stream first, counts filled lazily on demand', () async {
      var searches = 0;
      var details = 0;
      Future<CatalogPage> search(String sourceId, String query, int page) async {
        searches++;
        return searchFake(sourceId, query, page);
      }

      Future<DramaDetail> detail(Drama drama, {bool force = false}) async {
        details++;
        return DramaDetail(drama, [
          for (var i = 0; i < 128; i++) Episode({}, i + 1),
        ]);
      }

      final seen = <SameTitleSnapshot>[];
      // find 只出劇名，唔補集數：搜尋問齊 2 個源，詳情一次都未開。
      final first = await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA, sourceB],
        search: search,
        onProgress: seen.add,
      );
      expect(searches, 2);
      expect(details, 0);
      expect(first.fromCache, isFalse);
      expect(first.matches, hasLength(1));
      expect(first.matches.single.source.id, 'mod-a');
      expect(first.matches.single.confidence, 1.0);
      expect(first.matches.single.knownEpisodes, isNull);
      // 串流：A 查完回一次（只有劇名）；B 出錯，內容冇變唔重複回。
      expect(seen, hasLength(1));
      expect(seen.single.matches.single.knownEpisodes, isNull);

      // 懶補集數：開下拉嗰陣先補，補到就經 onProgress 回一次。
      final filled = await SameTitleFinder().fillCounts(
        title: '总裁的替身娇妻',
        sources: [sourceA, sourceB],
        detail: detail,
        onProgress: seen.add,
      );
      expect(details, 1);
      expect(filled.matches.single.knownEpisodes, 128);
      expect(seen.length, 2);
      expect(seen.first.matches.single.knownEpisodes, isNull);
      expect(seen.last.matches.single.knownEpisodes, 128);

      // 快取齊集數：唔再問詳情；但 B 上次逾時／出錯，結果係 partial，
      // 呢次會只補查 B 一次（A 唔重查），B 繼續失敗就留返舊結果。
      final cached = await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA, sourceB],
        search: search,
        onProgress: seen.add,
      );
      expect(searches, 3);
      expect(details, 1);
      expect(cached.fromCache, isTrue);
      expect(cached.matches.single.knownEpisodes, 128);

      // 強制重查：搜尋再跑一次，舊集數唔合併，集數要再懶補先有。
      final forced = await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA, sourceB],
        search: search,
        force: true,
      );
      expect(searches, 5);
      expect(details, 1);
      expect(forced.matches.single.knownEpisodes, isNull);
      await SameTitleFinder().fillCounts(
        title: '总裁的替身娇妻',
        sources: [sourceA, sourceB],
        detail: detail,
      );
      expect(details, 2);
    });

    test('detail with no chapters leaves count unknown', () async {
      Future<DramaDetail> detail(Drama drama, {bool force = false}) async {
        return DramaDetail(
          const Drama(
            id: 'mod-a:1',
            source: 'mod-a',
            title: '总裁的替身娇妻',
            episodes: 77,
          ),
          const [],
        );
      }

      await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA],
        search: searchFake,
      );
      final result = await SameTitleFinder().fillCounts(
        title: '总裁的替身娇妻',
        sources: [sourceA],
        detail: detail,
      );
      // 章節清單為空就係未知：唔用搜尋／詳情 drama 自帶嘅 episodes
      // 頂替，嗰啲數唔可靠（有啲模組預設填 1）。
      expect(result.matches.single.hasEpisodeCount, isFalse);
      expect(result.matches.single.knownEpisodes, isNull);
    });

    test('search episodes never stand in when detail fails', () async {
      Future<CatalogPage> search(String sourceId, String query, int page) async {
        return CatalogPage([
          const Drama(
            id: 'mod-a:1',
            source: 'mod-a',
            title: '总裁的替身娇妻',
            episodes: 1,
          ),
        ]);
      }

      Future<DramaDetail> detail(Drama drama, {bool force = false}) async {
        throw StateError('boom');
      }

      await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA],
        search: search,
      );
      final result = await SameTitleFinder().fillCounts(
        title: '总裁的替身娇妻',
        sources: [sourceA],
        detail: detail,
      );
      expect(result.matches, hasLength(1));
      // 劇名照列，集數未知，唔顯示搜尋嗰個預設 1 集。
      expect(result.matches.single.hasEpisodeCount, isFalse);
      expect(result.matches.single.knownEpisodes, isNull);
    });

    test('detail failure leaves the name with unknown count', () async {
      Future<DramaDetail> detail(Drama drama, {bool force = false}) async {
        throw StateError('boom');
      }

      await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA],
        search: searchFake,
      );
      final result = await SameTitleFinder().fillCounts(
        title: '总裁的替身娇妻',
        sources: [sourceA],
        detail: detail,
      );
      expect(result.matches, hasLength(1));
      expect(result.matches.single.hasEpisodeCount, isFalse);
    });

    test('cache is shared across entry modules, current excluded', () async {
      const sourceC = SourceSite(
        'mod-c',
        'C 站',
        '',
        shortDrama: true,
        pagedSearch: true,
      );
      var searches = 0;
      final seenQueries = <String>{};
      Future<CatalogPage> search(String sourceId, String query, int page) async {
        searches++;
        seenQueries.add(query);
        return CatalogPage([
          Drama(id: '$sourceId:1', source: sourceId, title: '总裁的替身娇妻'),
        ]);
      }

      // 由 A 模組入去：唔查唔列 A，只查 B、C。
      final fromA = await SameTitleFinder().find(
        title: '总裁的替身娇妻（全集）',
        sources: [sourceA, sourceB, sourceC],
        search: search,
        excludeSourceId: 'mod-a',
      );
      expect(searches, 2);
      expect(fromA.matches.map((match) => match.source.id), ['mod-b', 'mod-c']);
      expect(fromA.fromCache, isFalse);

      // 由 B 模組入去同一套劇：命中同一個快取，之前排除嘅 A
      // 未覆蓋，只補查 A 一源；唔查唔列 B，其餘同 A 頁一致（A、C）。
      final fromB = await SameTitleFinder().find(
        title: '总裁的替身娇妻（短剧）',
        sources: [sourceA, sourceB, sourceC],
        search: search,
        excludeSourceId: 'mod-b',
      );
      expect(searches, 3);
      expect(fromB.fromCache, isTrue);
      expect(fromB.matches.map((match) => match.source.id), ['mod-a', 'mod-c']);
      // 兩次查詢字串相同：唔同寫法嘅原始標題唔會查出唔同結果。
      expect(seenQueries, {'总裁的替身娇妻'});
    });

    test('newly installed source is topped up, not a full refetch', () async {
      var searches = 0;
      Future<CatalogPage> search(String sourceId, String query, int page) async {
        searches++;
        return CatalogPage([
          Drama(id: '$sourceId:1', source: sourceId, title: '总裁的替身娇妻'),
        ]);
      }

      final first = await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA],
        search: search,
      );
      expect(searches, 1);
      expect(first.matches, hasLength(1));

      final second = await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA, sourceB],
        search: search,
      );
      // 只補查新源 B，A 用快取。
      expect(searches, 2);
      expect(second.matches.map((match) => match.source.id), [
        'mod-a',
        'mod-b',
      ]);
    });

    test('removed source is filtered out of a cached result', () async {
      var searches = 0;
      Future<CatalogPage> search(String sourceId, String query, int page) async {
        searches++;
        return CatalogPage([
          Drama(id: '$sourceId:1', source: sourceId, title: '总裁的替身娇妻'),
        ]);
      }

      await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA, sourceB],
        search: search,
      );
      expect(searches, 2);

      final afterRemoval = await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA],
        search: search,
      );
      expect(searches, 2);
      expect(afterRemoval.fromCache, isTrue);
      expect(afterRemoval.matches.map((match) => match.source.id), ['mod-a']);
    });

    test(
      'search streams per source in source order, not finish order',
      () async {
        const sourceC = SourceSite(
          'mod-c',
          'C 站',
          '',
          shortDrama: true,
          pagedSearch: true,
        );
        Future<CatalogPage> search(String sourceId, String query, int page) async {
          final delay = sourceId == 'mod-a'
              ? 10
              : sourceId == 'mod-b'
              ? 120
              : 50;
          await Future.delayed(Duration(milliseconds: delay));
          return CatalogPage([
            Drama(id: '$sourceId:1', source: sourceId, title: '总裁的替身娇妻'),
          ]);
        }

        final seen = <List<String>>[];
        final result = await SameTitleFinder().find(
          title: '总裁的替身娇妻',
          sources: [sourceA, sourceB, sourceC],
          search: search,
          onProgress: (snapshot) =>
              seen.add([for (final match in snapshot.matches) match.source.id]),
        );
        // B 最慢先返，但行位照源次序：先出 A，再加 C，最後先有齊 A、B、C。
        expect(seen, [
          ['mod-a'],
          ['mod-a', 'mod-c'],
          ['mod-a', 'mod-b', 'mod-c'],
        ]);
        expect(result.matches.map((match) => match.source.id), [
          'mod-a',
          'mod-b',
          'mod-c',
        ]);
        expect(result.complete, isTrue);
      },
    );

    test('search caps concurrent sources at five', () async {
      final sources = [
        for (var i = 0; i < 6; i++)
          SourceSite('mod-$i', '站 $i', '', shortDrama: true, pagedSearch: true),
      ];
      var running = 0;
      var maxRunning = 0;
      var searched = 0;
      Future<CatalogPage> search(String sourceId, String query, int page) async {
        running++;
        maxRunning = running > maxRunning ? running : maxRunning;
        searched++;
        await Future.delayed(const Duration(milliseconds: 100));
        running--;
        return CatalogPage([
          Drama(id: '$sourceId:1', source: sourceId, title: '总裁的替身娇妻'),
        ]);
      }

      final result = await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: sources,
        search: search,
      );
      expect(searched, 6);
      expect(result.matches, hasLength(6));
      expect(maxRunning, 5);
    });

    test('timed-out source stays pending and is topped up next time', () async {
      var callsA = 0;
      var callsB = 0;
      var bSlow = true;
      Future<CatalogPage> search(String sourceId, String query, int page) async {
        if (sourceId == 'mod-a') {
          callsA++;
          return CatalogPage([
            const Drama(id: 'mod-a:1', source: 'mod-a', title: '总裁的替身娇妻'),
          ]);
        }
        callsB++;
        if (bSlow) {
          // 永遠唔返：等逾時斬。
          await Completer<void>().future;
        }
        return CatalogPage([
          const Drama(id: 'mod-b:1', source: 'mod-b', title: '总裁的替身娇妻'),
        ]);
      }

      final first = await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA, sourceB],
        search: search,
        searchTimeout: const Duration(milliseconds: 100),
      );
      expect(callsA, 1);
      expect(callsB, 1);
      expect(first.matches.map((match) => match.source.id), ['mod-a']);
      // 慢源逾時唔係查完：結果係 partial，唔係完整。
      expect(first.complete, isFalse);
      expect(first.pendingSourceIds, ['mod-b']);

      // 下次再查：A 唔重查，只補查漏咗嘅 B；B 而家返得快，合併齊晒。
      bSlow = false;
      final seen = <SameTitleSnapshot>[];
      final second = await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA, sourceB],
        search: search,
        searchTimeout: const Duration(milliseconds: 100),
        onProgress: seen.add,
      );
      expect(callsA, 1);
      expect(callsB, 2);
      expect(second.matches.map((match) => match.source.id), [
        'mod-a',
        'mod-b',
      ]);
      expect(second.complete, isTrue);
      expect(second.pendingSourceIds, isEmpty);
      // 先回舊結果（得 A），補查返 B 先再回一次。
      expect(
        seen.map(
          (snapshot) => [for (final match in snapshot.matches) match.source.id],
        ),
        [
          ['mod-a'],
          ['mod-a', 'mod-b'],
        ],
      );
    });

    test('partial snapshots use the short TTL, complete ones use 7 days', () {
      final partial = SameTitleSnapshot(
        matches: const [],
        fetchedAt: DateTime.now().subtract(const Duration(minutes: 3)),
        pendingSourceIds: const ['mod-b'],
      );
      expect(partial.complete, isFalse);
      expect(partial.isStale, isTrue);

      final complete = SameTitleSnapshot(
        matches: const [],
        fetchedAt: DateTime.now().subtract(const Duration(minutes: 3)),
      );
      expect(complete.complete, isTrue);
      expect(complete.isStale, isFalse);

      final old = SameTitleSnapshot(
        matches: const [],
        fetchedAt: DateTime.now().subtract(const Duration(days: 8)),
      );
      expect(old.isStale, isTrue);
    });

    test(
      'fillCounts streams counts progressively and caps concurrency',
      () async {
        final sources = [
          for (var i = 0; i < 5; i++)
            SourceSite(
              'mod-$i',
              '站 $i',
              '',
              shortDrama: true,
              pagedSearch: true,
            ),
        ];
        Future<CatalogPage> search(String sourceId, String query, int page) async {
          return CatalogPage([
            Drama(id: '$sourceId:1', source: sourceId, title: '总裁的替身娇妻'),
          ]);
        }

        await SameTitleFinder().find(
          title: '总裁的替身娇妻',
          sources: sources,
          search: search,
        );

        var running = 0;
        var maxRunning = 0;
        var details = 0;
        Future<DramaDetail> detail(Drama drama, {bool force = false}) async {
          running++;
          maxRunning = running > maxRunning ? running : maxRunning;
          details++;
          // 唔同源唔同快慢，逐個返。
          final index = int.parse(drama.source.split('-').last);
          await Future.delayed(Duration(milliseconds: 10 + index * 20));
          running--;
          return DramaDetail(drama, [
            for (var i = 0; i < 10 + index; i++) Episode({}, i + 1),
          ]);
        }

        final seen = <List<int?>>[];
        final result = await SameTitleFinder().fillCounts(
          title: '总裁的替身娇妻',
          sources: sources,
          detail: detail,
          onProgress: (snapshot) => seen.add([
            for (final match in snapshot.matches) match.knownEpisodes,
          ]),
        );
        expect(details, 5);
        expect(maxRunning, 4);
        expect(result.matches.map((match) => match.knownEpisodes), [
          10,
          11,
          12,
          13,
          14,
        ]);
        // 逐個補到：最後一次先齊晒，之前每次只多一個有數。
        expect(seen.last, [10, 11, 12, 13, 14]);
        expect(seen.length, 5);
        for (var i = 0; i < seen.length; i++) {
          expect(seen[i].whereType<int>().length, i + 1);
        }
      },
    );

    test('counts filled before a top-up survive it', () async {
      var bSlow = true;
      Future<CatalogPage> search(String sourceId, String query, int page) async {
        if (sourceId == 'mod-a') {
          return CatalogPage([
            const Drama(id: 'mod-a:1', source: 'mod-a', title: '总裁的替身娇妻'),
          ]);
        }
        if (bSlow) {
          await Completer<void>().future;
        }
        return CatalogPage([
          const Drama(id: 'mod-b:1', source: 'mod-b', title: '总裁的替身娇妻'),
        ]);
      }

      Future<DramaDetail> detail(Drama drama, {bool force = false}) async {
        return DramaDetail(drama, [
          for (var i = 0; i < 88; i++) Episode({}, i + 1),
        ]);
      }

      await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA, sourceB],
        search: search,
        searchTimeout: const Duration(milliseconds: 100),
      );
      final filled = await SameTitleFinder().fillCounts(
        title: '总裁的替身娇妻',
        sources: [sourceA, sourceB],
        detail: detail,
      );
      expect(filled.matches.single.knownEpisodes, 88);

      // 補查 B：A 嘅 88 集唔可以因為補查洗走。
      bSlow = false;
      final second = await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [sourceA, sourceB],
        search: search,
        searchTimeout: const Duration(milliseconds: 100),
      );
      expect(second.matches.map((match) => match.source.id), [
        'mod-a',
        'mod-b',
      ]);
      expect(
        second.matches
            .firstWhere((match) => match.source.id == 'mod-a')
            .knownEpisodes,
        88,
      );
      expect(second.complete, isTrue);
    });

    test('fix25 persistent cache json roundtrip and 7 day ttl', () {
      expect(sameTitleCacheTtl, const Duration(days: 7));
      final snapshot = SameTitleSnapshot(
        matches: [
          SameTitleMatch(
            source: sourceA,
            drama: const Drama(
              id: 'mod-a:1',
              source: 'mod-a',
              title: '总裁的替身娇妻',
            ),
            confidence: 1,
            episodeCount: 88,
          ),
        ],
        fetchedAt: DateTime.now().subtract(const Duration(days: 6)),
        fromCache: false,
        sourceIds: const ['mod-a'],
      );
      final restored = SameTitleSnapshot.fromCacheJson(snapshot.toCacheJson())!;
      expect(restored.isStale, isFalse);
      expect(restored.matches.single.drama.id, 'mod-a:1');
      expect(restored.matches.single.episodeCount, 88);
      final expired = SameTitleSnapshot.fromCacheJson({
        ...snapshot.toCacheJson(),
        'at': DateTime.now()
            .subtract(const Duration(days: 8))
            .millisecondsSinceEpoch,
      })!;
      expect(expired.isStale, isTrue);
      expect(SameTitleSnapshot.fromCacheJson({'at': 'x'}), isNull);
      expect(SameTitleSnapshot.fromCacheJson(null), isNull);
    });
  });
  group('SameTitleFinder multi-page search', () {
    const source = SourceSite(
      'mod-paged',
      '分頁站',
      '',
      shortDrama: true,
      pagedSearch: true,
    );
    setUp(SameTitleFinder.clearCache);

    test('match on the second page is found', () async {
      final pages = <int>[];
      final result = await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [source],
        search: (sourceId, query, page) async {
          pages.add(page);
          if (page == 1) {
            return CatalogPage(
              [
                const Drama(
                  id: 'mod-paged:other',
                  source: 'mod-paged',
                  title: '别的剧',
                ),
              ],
              hasMore: true,
              page: page,
            );
          }
          return CatalogPage(
            [
              const Drama(
                id: 'mod-paged:hit',
                source: 'mod-paged',
                title: '总裁的替身娇妻',
              ),
            ],
            hasMore: true,
            page: page,
          );
        },
      );
      expect(pages, [1, 2]);
      expect(result.matches.single.drama.id, 'mod-paged:hit');
    });

    test('page search stops at the cap when nothing matches', () async {
      final pages = <int>[];
      final result = await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [source],
        search: (sourceId, query, page) async {
          pages.add(page);
          return CatalogPage(
            [
              Drama(
                id: 'mod-paged:$page',
                source: 'mod-paged',
                title: '别的剧$page',
              ),
            ],
            hasMore: true,
            page: page,
          );
        },
      );
      expect(pages, [1, 2, 3]);
      expect(pages.length, sameTitleMaxSearchPages);
      expect(result.matches, isEmpty);
      expect(result.complete, isTrue);
    });

    test('exact match on page one does not fetch more pages', () async {
      final pages = <int>[];
      await SameTitleFinder().find(
        title: '总裁的替身娇妻',
        sources: [source],
        search: (sourceId, query, page) async {
          pages.add(page);
          return CatalogPage(
            [
              const Drama(
                id: 'mod-paged:hit',
                source: 'mod-paged',
                title: '总裁的替身娇妻',
              ),
            ],
            hasMore: true,
            page: page,
          );
        },
      );
      expect(pages, [1]);
    });
  });
  group('collectSameTitleHits', () {
    test('finds a hit beyond page one and caps pages', () async {
      final pages = <int>[];
      final found = await collectSameTitleHits(
        fetch: (page) async {
          pages.add(page);
          return CatalogPage(
            [
              Drama(
                id: 'mod:$page',
                source: 'mod',
                title: page == 3 ? '目标剧' : '别的剧$page',
              ),
            ],
            hasMore: true,
            page: page,
          );
        },
        matches: (drama) => drama.title == '目标剧',
        pagedSearch: true,
      );
      expect(pages, [1, 2, 3]);
      expect(found.hits.single.id, 'mod:3');
      expect(found.complete, isTrue);
    });

    test('later page failure keeps hits but marks incomplete', () async {
      final found = await collectSameTitleHits(
        fetch: (page) async {
          if (page > 1) throw StateError('boom');
          return CatalogPage(
            [const Drama(id: 'mod:1', source: 'mod', title: '别的剧')],
            hasMore: true,
            page: page,
          );
        },
        matches: (drama) => drama.title == '目标剧',
        pagedSearch: true,
      );
      expect(found.hits, isEmpty);
      expect(found.complete, isFalse);
    });
  });
}

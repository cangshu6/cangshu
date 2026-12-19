import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/tmdb.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/tmdb/tmdb_pages.dart';

import 'support/fakes.dart';

void main() {
  test('tmdbVisible sponsor only', () {
    expect(tmdbVisible(sponsored: true), isTrue);
    expect(tmdbVisible(sponsored: false), isFalse);
  });
  group('TmdbItem.fromJson', () {
    test('movie fields', () {
      final item = TmdbItem.fromJson({
        'id': 603,
        'title': '黑客帝国',
        'original_title': 'The Matrix',
        'poster_path': '/p.jpg',
        'backdrop_path': '/b.jpg',
        'release_date': '1999-03-31',
        'vote_average': 8.2,
        'vote_count': 26000,
      }, mediaType: 'movie');
      expect(item, isNotNull);
      expect(item!.year, '1999');
      expect(item.poster, 'https://image.tmdb.org/t/p/w500/p.jpg');
      expect(item.dramaId, 'tmdb:movie:603');
    });

    test('tv name/date and multi search media_type', () {
      final item = TmdbItem.fromJson({
        'id': 1396,
        'media_type': 'tv',
        'name': '绝命毒师',
        'first_air_date': '2008-01-20',
      });
      expect(item!.mediaType, 'tv');
      expect(item.title, '绝命毒师');
    });

    test('follow category: anime genre wins, detail genres parsed', () {
      final anime = TmdbItem.fromJson({
        'id': 9,
        'name': '动画剧',
        'genres': [
          {'id': 16, 'name': '动画'},
        ],
      }, mediaType: 'tv');
      expect(anime!.followCategory, '动漫');
      final movie = TmdbItem.fromJson({
        'id': 10,
        'title': '电影',
        'genre_ids': [28],
      }, mediaType: 'movie');
      expect(movie!.followCategory, '电影');
    });

    test('person rows and missing title dropped', () {
      expect(
        TmdbItem.fromJson({'id': 1, 'media_type': 'person', 'name': 'x'}),
        isNull,
      );
      expect(TmdbItem.fromJson({'id': 1}, mediaType: 'movie'), isNull);
    });
  });

  group('pickTrailerKey', () {
    test('official trailer wins, no video means no button', () {
      expect(
        pickTrailerKey([
          {'site': 'YouTube', 'type': 'Teaser', 'key': 'teaser'},
          {
            'site': 'YouTube',
            'type': 'Trailer',
            'key': 'official',
            'official': true,
          },
          {'site': 'Vimeo', 'type': 'Trailer', 'key': 'vimeo'},
        ]),
        'official',
      );
      expect(pickTrailerKey(const []), '');
    });

    test('detail query asks for zh, en and unlabelled videos', () {
      expect(tmdbDetailQuery()['include_video_language'], 'zh,en,null');
      expect(tmdbDetailQuery()['append_to_response'], contains('videos'));
    });

    test('chinese by script region first, then english, then official', () {
      Map<String, Object?> video(
        String key,
        String language,
        String region, {
        String type = 'Trailer',
        bool official = false,
      }) => {
        'site': 'YouTube',
        'type': type,
        'key': key,
        'official': official,
        'iso_639_1': language,
        'iso_3166_1': region,
      };
      final videos = [
        video('en-official', 'en', 'US', official: true),
        video('zh-cn', 'zh', 'CN'),
        video('zh-tw', 'zh', 'TW'),
        video('ja-official', 'ja', 'JP', official: true),
      ];
      // 繁體：TW 中文行先，唔俾英文官方／日文官方搶。
      expect(pickTrailerKey(videos, language: 'zh-TW'), 'zh-tw');
      // 簡體：CN 中文行先。
      expect(pickTrailerKey(videos, language: 'zh-CN'), 'zh-cn');
      // 冇中文：英文行先過其他語言官方 Trailer。
      expect(
        pickTrailerKey(
          videos.sublist(3)..insert(0, videos[0]),
          language: 'zh-TW',
        ),
        'en-official',
      );
      // 同一層：官方 Trailer 勝普通 Trailer／Teaser。
      expect(
        pickTrailerKey([
          video('zh-tw-teaser', 'zh', 'TW', type: 'Teaser'),
          video('zh-tw-official', 'zh', 'TW', official: true),
        ], language: 'zh-TW'),
        'zh-tw-official',
      );
    });
  });

  group('ImageDecrypt.fromJsonOrNull', () {
    test('valid xor declaration', () {
      final decrypt = ImageDecrypt.fromJsonOrNull({
        'algorithm': 'xor',
        'key': '2020-zq3-888',
        'keyEncoding': 'utf8',
        'limit': 100,
      });
      expect(decrypt, isNotNull);
      expect(decrypt!.limit, 100);
    });

    test('undeclared or invalid stays null', () {
      expect(ImageDecrypt.fromJsonOrNull(null), isNull);
      expect(
        ImageDecrypt.fromJsonOrNull({'algorithm': 'aes', 'key': 'k'}),
        isNull,
      );
      expect(
        ImageDecrypt.fromJsonOrNull({'algorithm': 'xor', 'key': ''}),
        isNull,
      );
    });

    test('source site carries declaration', () {
      final site = SourceSite.fromJson({
        'id': 'demo',
        'name': 'Demo',
        'imageDecrypt': {'algorithm': 'xor', 'key': 'k', 'limit': 100},
      });
      expect(site.imageDecrypt?.key, 'k');
      final plain = SourceSite.fromJson({'id': 'plain', 'name': 'Plain'});
      expect(plain.imageDecrypt, isNull);
      expect(plain.imageDecrypts, isEmpty);
      expect(site.imageDecrypts.single.key, 'k');
    });

    test('multi-rule list carries hosts, skips invalid', () {
      final rules = ImageDecrypt.listFromJson([
        {
          'hosts': ['img-a.example.com'],
          'algorithm': 'xor',
          'key': 'a',
          'limit': 10,
        },
        {
          'host': '*.img-b.example.com',
          'algorithm': 'aes-128-ecb',
          'key': '00112233445566778899aabbccddeeff',
          'keyEncoding': 'hex',
        },
        {'algorithm': 'bogus', 'key': 'x'},
      ]);
      expect(rules, hasLength(2));
      expect(rules[0].hosts, ['img-a.example.com']);
      expect(rules[1].hosts, ['*.img-b.example.com']);
      final site = SourceSite.fromJson({
        'id': 'multi',
        'name': 'Multi',
        'imageDecrypts': [
          {
            'hosts': ['img-a.example.com'],
            'algorithm': 'xor',
            'key': 'a',
          },
          {'algorithm': 'xor', 'key': 'fallback'},
        ],
      });
      expect(site.imageDecrypts, hasLength(2));
      expect(site.imageDecrypts.last.hosts, isEmpty);
    });
  });

  group('parseTmdbGenres', () {
    test('keeps id for genre chip navigation, drops broken rows', () {
      final genres = parseTmdbGenres([
        {'id': 28, 'name': '动作'},
        {'name': '没有 id'},
        {'id': 35},
        'junk',
      ]);
      expect(genres, [(id: 28, name: '动作')]);
      expect(parseTmdbGenres(null), isEmpty);
    });
  });

  group('tmdbItemFromDramaId', () {
    test('favorite id round-trips to detail item', () {
      final item = tmdbItemFromDramaId(
        'tmdb:tv:1396',
        title: '绝命毒师',
        poster: 'https://image.tmdb.org/t/p/w500/p.jpg',
      );
      expect(item, isNotNull);
      expect(item!.mediaType, 'tv');
      expect(item.id, 1396);
      expect(item.dramaId, 'tmdb:tv:1396');
    });

    test('non-tmdb or malformed ids return null', () {
      expect(tmdbItemFromDramaId('javbus:123'), isNull);
      expect(tmdbItemFromDramaId('tmdb:person:1'), isNull);
      expect(tmdbItemFromDramaId('tmdb:movie:abc'), isNull);
      expect(tmdbItemFromDramaId(''), isNull);
    });
  });

  test('client without key refuses before request', () async {
    final client = TmdbClient('');
    expect(client.hasKey, isFalse);
    await expectLater(
      client.popularPeople(),
      throwsA(isA<TmdbException>().having((e) => e.code, 'code', 'no-key')),
    );
  });

  group('parseTmdbCrew', () {
    test('director writer kept, other jobs dropped, dedupe', () {
      final crew = parseTmdbCrew(
        [
          {'id': 1, 'name': '导演甲', 'job': 'Director', 'profile_path': '/a.jpg'},
          {'id': 2, 'name': '编剧乙', 'job': 'Screenplay'},
          {'id': 1, 'name': '导演甲', 'job': 'Writer'},
          {'id': 1, 'name': '导演甲', 'job': 'Director'},
          {'id': 3, 'name': '摄影丙', 'job': 'Director of Photography'},
        ],
        createdBy: [
          {'id': 4, 'name': '主创丁'},
        ],
      );
      expect(crew.map((e) => '${e.name}:${e.job}'), [
        '导演甲:Director',
        '导演甲:Writer',
        '编剧乙:Screenplay',
        '主创丁:Creator',
      ]);
      expect(crew.first.avatar, 'https://image.tmdb.org/t/p/w185/a.jpg');
      expect(parseTmdbCrew(null), isEmpty);
    });
  });

  group("parseTmdbSeasons/Episodes", () {
    test("specials first, fields kept", () {
      final seasons = parseTmdbSeasons([
        {
          "season_number": 1,
          "name": "第 1 季",
          "poster_path": "/s1.jpg",
          "air_date": "2020-01-01",
          "episode_count": 10,
          "vote_average": 8.1,
          "overview": "简介",
        },
        {"season_number": 0, "name": "", "episode_count": 2},
        {"name": "坏行"},
      ]);
      expect(seasons.map((e) => e.number), [0, 1]);
      expect(seasons.first.name, "特别篇");
      expect(seasons.last.poster, "https://image.tmdb.org/t/p/w342/s1.jpg");
      expect(seasons.last.year, "2020");
      final episodes = parseTmdbEpisodes([
        {
          "episode_number": 2,
          "name": "第二集",
          "still_path": "/e2.jpg",
          "air_date": "2020-01-08",
          "runtime": 52,
          "vote_average": 8.4,
          "overview": "集简介",
        },
        {"episode_number": 1, "name": "第一集"},
      ]);
      expect(episodes.map((e) => e.number), [1, 2]);
      expect(episodes.last.still, "https://image.tmdb.org/t/p/w500/e2.jpg");
      expect(episodes.last.runtime, 52);
      expect(parseTmdbSeasons(null), isEmpty);
      expect(parseTmdbEpisodes(null), isEmpty);
    });
  });

  group('TMDB followed actors on follow page', () {
    test('only tmdb:person follows, jav actresses excluded', () async {
      final store = await openStore();
      await store.toggleActressFollow(id: 'tmdb:person:31', name: '演员甲');
      await store.toggleActressFollow(id: 'actress-1', name: '女优乙');
      final people = tmdbFollowedPeople(store);
      expect(people.map((e) => e.id), [31]);
      expect(people.single.name, '演员甲');
    });

    testWidgets('follow list shows actor and filters by query', (tester) async {
      final store = await openStore();
      await store.toggleActressFollow(id: 'tmdb:person:31', name: '演员甲');
      await store.toggleActressFollow(id: 'actress-1', name: '女优乙');
      Widget app(String query) => MaterialApp(
        home: AppScope(
          repository: FakeRepository(),
          store: store,
          formFactor: FormFactor.phone,
          child: Scaffold(
            body: TmdbFollowList(store: store, query: query),
          ),
        ),
      );
      await tester.pumpWidget(app(''));
      await tester.pump();
      expect(find.text('演員甲'), findsOneWidget);
      expect(find.text('女優乙'), findsNothing);
      await tester.pumpWidget(app('不存在'));
      await tester.pump();
      expect(find.text('演員甲'), findsNothing);
    });
  });

  group('audit batch B', () {
    test('person works include crew, dedupe cast/crew same work', () {
      final works = parseTmdbPersonWorks({
        'cast': [
          {
            'id': 1,
            'media_type': 'movie',
            'title': '演员作',
            'release_date': '2020-01-01',
          },
          {
            'id': 2,
            'media_type': 'tv',
            'name': '兼任作',
            'first_air_date': '2022-01-01',
          },
        ],
        'crew': [
          {
            'id': 2,
            'media_type': 'tv',
            'name': '兼任作',
            'first_air_date': '2022-01-01',
            'job': 'Director',
          },
          {
            'id': 3,
            'media_type': 'movie',
            'title': '导演作',
            'release_date': '2023-01-01',
            'job': 'Director',
          },
          {'id': 4, 'media_type': 'person', 'name': '不是作品'},
        ],
      });
      expect(works.map((e) => e.title), ['导演作', '兼任作', '演员作']);
      expect(parseTmdbPersonWorks(null), isEmpty);
      expect(parseTmdbPersonWorks({'crew': 'junk'}), isEmpty);
    });

    test('multi search page: person rows out, hasMore counts pages', () {
      final personOnly = parseTmdbMultiSearchPage({
        'total_pages': 3,
        'results': [
          {'id': 31, 'media_type': 'person', 'name': '演员甲'},
        ],
      }, 1);
      expect(personOnly.items, isEmpty);
      expect(personOnly.hasMore, isTrue);
      final last = parseTmdbMultiSearchPage({
        'total_pages': 3,
        'results': [
          {'id': 603, 'media_type': 'movie', 'title': '黑客帝国'},
        ],
      }, 3);
      expect(last.items.single.title, '黑客帝国');
      expect(last.hasMore, isFalse);
    });

    test('hasMore caps at TMDB 500-page limit', () {
      expect(tmdbHasMore(1, 3), isTrue);
      expect(tmdbHasMore(3, 3), isFalse);
      expect(tmdbHasMore(499, 900), isTrue);
      expect(tmdbHasMore(500, 900), isFalse);
    });

    test('tv runtime falls back to episode_run_time', () {
      expect(tmdbDetailRuntime({'runtime': 120}), 120);
      expect(
        tmdbDetailRuntime({
          'episode_run_time': [52, 48],
        }),
        52,
      );
      expect(
        tmdbDetailRuntime({
          'episode_run_time': [0, 45],
        }),
        45,
      );
      expect(
        tmdbDetailRuntime({
          'episode_run_time': <int>[],
          'last_episode_to_air': {'runtime': 41},
        }),
        41,
      );
      expect(tmdbDetailRuntime({}), 0);
    });

    test('specials counted apart from regular seasons', () {
      final detail = TmdbDetail(
        item: TmdbItem(id: 1, mediaType: 'tv', title: '剧'),
        seasons: 2,
        episodes: 20,
        seasonList: parseTmdbSeasons([
          {'season_number': 0, 'episode_count': 3},
          {'season_number': 1, 'episode_count': 10},
          {'season_number': 2, 'episode_count': 10},
        ]),
      );
      expect(detail.regularSeasons, 2);
      expect(detail.hasSpecials, isTrue);
      expect(detail.specialEpisodes, 3);
    });

    test('versions title match: empty wanted never matches all', () {
      expect(tmdbVersionTitleMatches('任何作品', '', ''), isFalse);
      expect(tmdbVersionTitleMatches('任何作品', '', '任何作品'), isTrue);
      expect(tmdbVersionTitleMatches('黑客帝国4', '黑客帝国', ''), isTrue);
      expect(tmdbVersionTitleMatches('', '黑客帝国', ''), isFalse);
    });

    test('cached episode count: -1 treated as not filled', () {
      expect(tmdbCachedEpisodeCount(-1), isNull);
      expect(tmdbCachedEpisodeCount(null), isNull);
      expect(tmdbCachedEpisodeCount(0), 0);
      expect(tmdbCachedEpisodeCount(12), 12);
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/tmdb.dart';

void main() {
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
}

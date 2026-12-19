// TMDB 正常影視 tab 資料層（2.0.1 測試）：用戶自備 API Key
// （重用設定「演員資料」現有 tmdbApiKey，本機保存唔同步）。
// 單一主源：排行榜／演員／詳情／預告全部 TMDB，唔用標題配對
// 補圖，避免日本AV拼湊式錯封面。冇 key 唔發請求，UI 出指引。
import 'dart:convert';
import 'dart:io';

/// TMDB 可見門檻：只贊助（試用唔計），同日本AV同一口徑；
/// 綠色模式唔隱藏（正常影視）。
bool tmdbVisible({required bool sponsored}) => sponsored;

/// TMDB 分頁上限 500 頁：total_pages 可以大過 500，照碌落去
/// 第 501 頁上游回 400，列表尾變載入失敗。hasMore 喺 500 截停。
bool tmdbHasMore(int page, int totalPages) => page < totalPages && page < 500;

class TmdbItem {
  const TmdbItem({
    required this.id,
    required this.mediaType, // movie / tv
    required this.title,
    this.originalTitle = '',
    this.poster = '',
    this.backdrop = '',
    this.overview = '',
    this.date = '',
    this.rating = 0,
    this.votes = 0,
    this.genreIds = const [],
  });
  final int id;
  final String mediaType;
  final String title;
  final String originalTitle;
  final String poster;
  final String backdrop;
  final String overview;
  final String date;
  final double rating;
  final int votes;
  final List<int> genreIds;

  String get year => date.length >= 4 ? date.substring(0, 4) : '';
  String get dramaId => 'tmdb:$mediaType:$id';

  /// 追劇頁 TMDB 分類：動漫（genre 16）優先，其餘跟 mediaType。
  String get followCategory =>
      genreIds.contains(16) ? '动漫' : (mediaType == 'movie' ? '电影' : '剧集');

  static TmdbItem? fromJson(Map json, {String mediaType = ''}) {
    final id = json['id'];
    if (id is! num) return null;
    final type = mediaType.isNotEmpty
        ? mediaType
        : '${json['media_type'] ?? ''}';
    if (type != 'movie' && type != 'tv') return null;
    String s(Object? v) => v is String ? v : '';
    final title = s(json['title']).isNotEmpty
        ? s(json['title'])
        : s(json['name']);
    if (title.isEmpty) return null;
    return TmdbItem(
      id: id.toInt(),
      mediaType: type,
      title: title,
      originalTitle: s(json['original_title']).isNotEmpty
          ? s(json['original_title'])
          : s(json['original_name']),
      poster: tmdbImage(s(json['poster_path']), 'w500'),
      backdrop: tmdbImage(s(json['backdrop_path']), 'w780'),
      overview: s(json['overview']),
      date: s(json['release_date']).isNotEmpty
          ? s(json['release_date'])
          : s(json['first_air_date']),
      rating: json['vote_average'] is num
          ? (json['vote_average'] as num).toDouble()
          : 0,
      votes: json['vote_count'] is num
          ? (json['vote_count'] as num).toInt()
          : 0,
      // 列表用 genre_ids，詳情用 genres[{id,name}]，兩邊都收，
      // 收藏先分到動漫（genre 16）。
      genreIds: [
        for (final g in (json['genre_ids'] as List? ?? const []))
          if (g is num) g.toInt(),
        for (final g in (json['genres'] as List? ?? const []))
          if (g is Map && g['id'] is num) (g['id'] as num).toInt(),
      ],
    );
  }
}

class TmdbPerson {
  const TmdbPerson({
    required this.id,
    required this.name,
    this.avatar = '',
    this.knownFor = '',
    this.character = '',
    this.job = '',
    this.biography = '',
    this.birthday = '',
    this.placeOfBirth = '',
  });
  final int id;
  final String name;
  final String avatar;
  final String knownFor;
  final String character;

  /// crew 職位（Director／Writer…）；cast 為空。
  final String job;
  final String biography;
  final String birthday;
  final String placeOfBirth;

  static TmdbPerson? fromJson(Map json) {
    final id = json['id'];
    final name = json['name'];
    if (id is! num || name is! String || name.isEmpty) return null;
    String s(Object? v) => v is String ? v : '';
    final known = <String>[
      for (final row in (json['known_for'] as List? ?? const []))
        if (row is Map)
          s(row['title']).isNotEmpty ? s(row['title']) : s(row['name']),
    ].where((t) => t.isNotEmpty).take(3).join(' / ');
    return TmdbPerson(
      id: id.toInt(),
      name: name,
      avatar: tmdbImage(s(json['profile_path']), 'w185'),
      knownFor: known,
      character: s(json['character']),
      job: s(json['job']),
      biography: s(json['biography']),
      birthday: s(json['birthday']),
      placeOfBirth: s(json['place_of_birth']),
    );
  }
}

class TmdbDetail {
  const TmdbDetail({
    required this.item,
    this.runtime = 0,
    this.genres = const [],
    this.cast = const [],
    this.crew = const [],
    this.trailerKey = '',
    this.related = const [],
    this.seasons = 0,
    this.episodes = 0,
    this.seasonList = const [],
  });
  final TmdbItem item;
  final int runtime;

  /// 類型帶 id：詳情頁類型 chip 可撳入同類型列表（discover）。
  final List<({int id, String name})> genres;
  final List<TmdbPerson> cast;

  /// 導演／編劇等演職員（credits.crew 篩主要職位＋TV created_by）。
  final List<TmdbPerson> crew;

  /// YouTube 預告 key；空 = 冇預告，UI 唔出掣（唔出死掣）。
  final String trailerKey;
  final List<TmdbItem> related;
  final int seasons;
  final int episodes;

  /// 所有季（含特別篇）；電影為空。
  final List<TmdbSeason> seasonList;

  /// 正規季數：seasonList 入面 number>0 嘅數。number_of_seasons
  /// 本身唔計特別篇（season 0），但季集列表含特別篇，顯示數字
  /// 要分開講，唔好列表 3 行寫「2 季」令人以為數錯。
  int get regularSeasons =>
      seasonList.where((season) => season.number > 0).length;

  bool get hasSpecials => seasonList.any((season) => season.number == 0);

  int get specialEpisodes => seasonList
      .where((season) => season.number == 0)
      .fold(0, (sum, season) => sum + season.episodeCount);
}

/// 詳情時長：電影用 runtime；TV 冇 runtime，用 episode_run_time
/// （每集分鐘數陣列）第一個正數，冇就用最近一集 runtime。
int tmdbDetailRuntime(Map json) {
  int positive(Object? v) => v is num && v > 0 ? v.toInt() : 0;
  final runtime = positive(json['runtime']);
  if (runtime > 0) return runtime;
  final episodeRunTime = json['episode_run_time'];
  if (episodeRunTime is List) {
    for (final value in episodeRunTime) {
      final minutes = positive(value);
      if (minutes > 0) return minutes;
    }
  }
  final last = json['last_episode_to_air'];
  if (last is Map) return positive(last['runtime']);
  return 0;
}

/// 演員頁作品：cast＋crew 都要。導演／編劇等 crew-only 人物
/// 之前淨睇 cast 會成頁冇作品。同作品 cast/crew 重複只出一格。
List<TmdbItem> parseTmdbPersonWorks(Object? creditsRaw) {
  if (creditsRaw is! Map) return const [];
  final seen = <String>{};
  final works = <TmdbItem>[];
  for (final key in const ['cast', 'crew']) {
    final rows = creditsRaw[key];
    if (rows is! List) continue;
    for (final row in rows) {
      if (row is! Map) continue;
      final item = TmdbItem.fromJson(Map<String, dynamic>.from(row));
      if (item == null || !seen.add(item.dramaId)) continue;
      works.add(item);
    }
  }
  works.sort((a, b) => b.date.compareTo(a.date));
  return works;
}

/// multi 搜尋一頁解析：person 行唔係作品，唔入 items；hasMore
/// 跟 total_pages（person 都計入總頁數，呼叫方要跳過淨
/// person 嘅頁，唔好停喺空頁扮冇結果）。
({List<TmdbItem> items, bool hasMore, int totalPages}) parseTmdbMultiSearchPage(
  Map json,
  int page,
) {
  final totalPages = json['total_pages'] is num
      ? (json['total_pages'] as num).toInt()
      : page;
  return (
    items: [
      for (final row in (json['results'] as List? ?? const []))
        if (row is Map) ?TmdbItem.fromJson(Map<String, dynamic>.from(row)),
    ],
    hasMore: tmdbHasMore(page, totalPages),
    totalPages: totalPages,
  );
}

/// ⇄ 同名比對：wanted 空（標題淨符號 normalize 後冇字）唔可以
/// 用 contains('') 全入，只認原名完全一致；兩個都空就冇命中。
bool tmdbVersionTitleMatches(
  String normalizedTitle,
  String wanted,
  String wantedOriginal,
) =>
    normalizedTitle.isNotEmpty &&
    ((wanted.isNotEmpty &&
            (normalizedTitle == wanted || normalizedTitle.contains(wanted))) ||
        (wantedOriginal.isNotEmpty && normalizedTitle == wantedOriginal));

/// ⇄ 快取集數：-1（補唔到）唔入 7 日快取，讀返舊快取嘅 -1
/// 當未補，下次開再試，唔好鎖死 7 日顯示「集数未知」。
int? tmdbCachedEpisodeCount(Object? raw) =>
    raw is num && raw >= 0 ? raw.toInt() : null;

/// 電視劇一季（詳情 seasons[]，含特別篇 season 0）。
class TmdbSeason {
  const TmdbSeason({
    required this.number,
    required this.name,
    this.poster = '',
    this.airDate = '',
    this.episodeCount = 0,
    this.overview = '',
    this.rating = 0,
  });
  final int number;
  final String name;
  final String poster;
  final String airDate;
  final int episodeCount;
  final String overview;
  final double rating;
  String get year => airDate.length >= 4 ? airDate.substring(0, 4) : '';
}

/// 一集資料（/tv/{id}/season/{n} episodes[]）。
class TmdbEpisode {
  const TmdbEpisode({
    required this.number,
    required this.name,
    this.still = '',
    this.airDate = '',
    this.runtime = 0,
    this.overview = '',
    this.rating = 0,
  });
  final int number;
  final String name;
  final String still;
  final String airDate;
  final int runtime;
  final String overview;
  final double rating;
}

List<TmdbSeason> parseTmdbSeasons(Object? rows) {
  if (rows is! List) return const [];
  String s(Object? v) => v is String ? v : '';
  int n(Object? v) => v is num ? v.toInt() : 0;
  double d(Object? v) => v is num ? v.toDouble() : 0;
  final seasons = <TmdbSeason>[
    for (final row in rows)
      if (row is Map && row['season_number'] is num)
        TmdbSeason(
          number: n(row['season_number']),
          name: s(row['name']).isEmpty
              ? (n(row['season_number']) == 0
                    ? '特别篇'
                    : '第 ${n(row['season_number'])} 季')
              : s(row['name']),
          poster: tmdbImage(s(row['poster_path']), 'w342'),
          airDate: s(row['air_date']),
          episodeCount: n(row['episode_count']),
          overview: s(row['overview']),
          rating: d(row['vote_average']),
        ),
  ]..sort((a, b) => a.number.compareTo(b.number));
  return seasons;
}

List<TmdbEpisode> parseTmdbEpisodes(Object? rows) {
  if (rows is! List) return const [];
  String s(Object? v) => v is String ? v : '';
  int n(Object? v) => v is num ? v.toInt() : 0;
  double d(Object? v) => v is num ? v.toDouble() : 0;
  final episodes = <TmdbEpisode>[
    for (final row in rows)
      if (row is Map && row['episode_number'] is num)
        TmdbEpisode(
          number: n(row['episode_number']),
          name: s(row['name']),
          still: tmdbImage(s(row['still_path']), 'w500'),
          airDate: s(row['air_date']),
          runtime: n(row['runtime']),
          overview: s(row['overview']),
          rating: d(row['vote_average']),
        ),
  ]..sort((a, b) => a.number.compareTo(b.number));
  return episodes;
}

String tmdbImage(String path, String size) =>
    path.isEmpty ? '' : 'https://image.tmdb.org/t/p/$size$path';

/// crew 主要職位（跟 TMDB 詳情頁演職員名單：導演／編劇／
/// 原著／主創），其餘職位唔顯示，免名單爆長。
const tmdbCrewJobs = [
  'Director',
  'Writer',
  'Screenplay',
  'Story',
  'Novel',
  'Creator',
];

/// 解析 credits.crew＋TV created_by：只留主要職位、按職位
/// 優先序排、同人同職去重（同人兼任導演編劇出兩格，
/// 職位標籤分得清）。created_by 冇 job 欄，標 Creator。
List<TmdbPerson> parseTmdbCrew(Object? crewRows, {Object? createdBy}) {
  final seen = <String>{};
  final people = <TmdbPerson>[];
  void add(Map row, String job) {
    final person = TmdbPerson.fromJson({...row, 'job': job});
    if (person == null) return;
    if (!seen.add('${person.id}|$job')) return;
    people.add(person);
  }

  if (createdBy is List) {
    for (final row in createdBy) {
      if (row is Map) add(Map<String, dynamic>.from(row), 'Creator');
    }
  }
  if (crewRows is List) {
    for (final row in crewRows) {
      if (row is! Map) continue;
      final job = '${row['job'] ?? ''}';
      if (!tmdbCrewJobs.contains(job)) continue;
      add(Map<String, dynamic>.from(row), job);
    }
  }
  people.sort(
    (a, b) =>
        tmdbCrewJobs.indexOf(a.job).compareTo(tmdbCrewJobs.indexOf(b.job)),
  );
  return people.take(24).toList();
}

/// 詳情請求參數：videos 要中英文都攞，唔跟請求語言過濾——
/// TMDB videos 跟 language 過濾，繁體請求只回繁體地區預告、
/// 簡體只回簡體地區，另一邊有預告都攞唔到（用戶轉繁體預告掣
/// 即出返就係咁）。include_video_language 明示 zh,en,null
/// （null = 無語言標記嗰啲），揀邊條由 [pickTrailerKey] 按
/// 中文（跟繁簡地區）優先決定。
Map<String, String> tmdbDetailQuery() => const {
  'append_to_response': 'credits,videos,recommendations',
  'include_video_language': 'zh,en,null',
};

/// 由 videos 結果揀預告：中文（跟繁簡地區）優先，其次英文，
/// 再其他語言／無語言標記；同一層入面官方 Trailer 優先，
/// 其次 Trailer，再 Teaser。冇就回空，UI 收起預告掣。
/// [language] 係請求語言（zh-TW 繁體／zh-CN 簡體），決定
/// 中文預告邊個地區行先（繁體 TW/HK/MO、簡體 CN/SG）。
String pickTrailerKey(List videos, {String language = 'zh-CN'}) {
  final traditional =
      language.contains('TW') ||
      language.contains('HK') ||
      language.contains('MO') ||
      language.contains('Hant');
  final preferredRegions = traditional
      ? const {'TW', 'HK', 'MO'}
      : const {'CN', 'SG'};
  Map? best;
  var bestScore = -1;
  for (final row in videos) {
    if (row is! Map) continue;
    if ('${row['site'] ?? ''}' != 'YouTube') continue;
    final key = row['key'];
    if (key is! String || key.isEmpty) continue;
    final isoLanguage = '${row['iso_639_1'] ?? ''}'.toLowerCase();
    final isoRegion = '${row['iso_3166_1'] ?? ''}'.toUpperCase();
    final tier = switch (isoLanguage) {
      'zh' => preferredRegions.contains(isoRegion) ? 40 : 30,
      'en' => 20,
      _ => 10,
    };
    final type = '${row['type'] ?? ''}';
    var score =
        tier +
        switch (type) {
          'Trailer' => 2,
          'Teaser' => 1,
          _ => 0,
        };
    if (row['official'] == true) score += 2;
    if (score > bestScore) {
      bestScore = score;
      best = row;
    }
  }
  return best == null ? '' : '${best['key']}';
}

/// 排行榜／分類定義：id 對 TMDB endpoint，UI chips 直接用。
class TmdbListDef {
  const TmdbListDef(this.id, this.label, this.path, [this.query = const {}]);
  final String id;
  final String label;
  final String path;
  final Map<String, String> query;
}

const tmdbMovieLists = [
  TmdbListDef('trending', '本周热门', '/trending/movie/week'),
  TmdbListDef('popular', '受欢迎', '/movie/popular'),
  TmdbListDef('top', '最高评分', '/movie/top_rated'),
  TmdbListDef('now', '正在上映', '/movie/now_playing'),
  TmdbListDef('upcoming', '即将上映', '/movie/upcoming'),
];
const tmdbTvLists = [
  TmdbListDef('trending', '本周热门', '/trending/tv/week'),
  TmdbListDef('popular', '受欢迎', '/tv/popular'),
  TmdbListDef('top', '最高评分', '/tv/top_rated'),
  TmdbListDef('airing', '正在播出', '/tv/on_the_air'),
];
const tmdbAnimeLists = [
  TmdbListDef('popular', '受欢迎', '/discover/tv', {
    'with_genres': '16',
    'sort_by': 'popularity.desc',
  }),
  TmdbListDef('top', '最高评分', '/discover/tv', {
    'with_genres': '16',
    'sort_by': 'vote_average.desc',
    'vote_count.gte': '200',
  }),
  TmdbListDef('new', '最新', '/discover/tv', {
    'with_genres': '16',
    'sort_by': 'first_air_date.desc',
  }),
];

class TmdbClient {
  TmdbClient(this.key, {this.language = 'zh-CN'});
  final String key;
  final String language;

  bool get hasKey => key.trim().isNotEmpty;
  bool get _bearer => key.trim().startsWith('eyJ');

  Future<Map<String, dynamic>> _get(
    String path, [
    Map<String, String> query = const {},
  ]) async {
    if (!hasKey) throw const TmdbException('no-key');
    final uri = Uri.https('api.themoviedb.org', '/3$path', {
      if (!_bearer) 'api_key': key.trim(),
      'language': language,
      ...query,
    });
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final request = await client.getUrl(uri);
      if (_bearer) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${key.trim()}',
        );
      }
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      // close() timeout 只包到收到 header；body 慢滴唔加 timeout
      // 會永遠載入中，成頁卡死冇得重試。
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 401) throw const TmdbException('bad-key');
      if (response.statusCode == 429) throw const TmdbException('rate-limit');
      if (response.statusCode != 200) {
        throw TmdbException('http-${response.statusCode}');
      }
      final json = jsonDecode(body);
      if (json is! Map) throw const TmdbException('bad-json');
      return Map<String, dynamic>.from(json);
    } finally {
      client.close(force: true);
    }
  }

  Future<({List<TmdbItem> items, bool hasMore})> list(
    TmdbListDef def, {
    required String mediaType,
    int page = 1,
    Map<String, String> filters = const {},
  }) async {
    final json = await _get(def.path, {
      ...def.query,
      ...filters,
      'page': '$page',
      'include_adult': 'false',
    });
    final items = <TmdbItem>[
      for (final row in (json['results'] as List? ?? const []))
        if (row is Map)
          ?TmdbItem.fromJson(
            Map<String, dynamic>.from(row),
            mediaType: def.path.startsWith('/trending') ? '' : mediaType,
          ),
    ];
    final totalPages = json['total_pages'] is num
        ? (json['total_pages'] as num).toInt()
        : page;
    return (items: items, hasMore: tmdbHasMore(page, totalPages));
  }

  /// discover 篩選（類型／年份／評分）：上游支援先出，UI 只俾
  /// 呢三組，唔出死篩選。
  Future<({List<TmdbItem> items, bool hasMore})> discover({
    required String mediaType,
    int page = 1,
    String genreId = '',
    String year = '',
    String minRating = '',
    bool animeOnly = false,
  }) {
    final def = TmdbListDef('discover', '', '/discover/$mediaType', {
      'sort_by': 'popularity.desc',
      // 動漫（16）同揀咗嘅類型用 AND 疊加，唔好類型篩選
      // 喺動漫 section 變死掣。
      if (animeOnly && genreId.isNotEmpty && genreId != '16')
        'with_genres': '16,$genreId'
      else if (animeOnly)
        'with_genres': '16'
      else if (genreId.isNotEmpty)
        'with_genres': genreId,
      if (year.isNotEmpty)
        (mediaType == 'movie' ? 'primary_release_year' : 'first_air_date_year'):
            year,
      if (minRating.isNotEmpty) 'vote_average.gte': minRating,
      if (minRating.isNotEmpty) 'vote_count.gte': '100',
    });
    return list(def, mediaType: mediaType, page: page);
  }

  Future<List<({int id, String name})>> genres(String mediaType) async {
    final json = await _get('/genre/$mediaType/list');
    return [
      for (final row in (json['genres'] as List? ?? const []))
        if (row is Map && row['id'] is num && row['name'] is String)
          (id: (row['id'] as num).toInt(), name: row['name'] as String),
    ];
  }

  Future<({List<TmdbPerson> people, bool hasMore})> popularPeople({
    int page = 1,
  }) async {
    final json = await _get('/person/popular', {'page': '$page'});
    final people = <TmdbPerson>[
      for (final row in (json['results'] as List? ?? const []))
        if (row is Map) ?TmdbPerson.fromJson(Map<String, dynamic>.from(row)),
    ];
    final totalPages = json['total_pages'] is num
        ? (json['total_pages'] as num).toInt()
        : page;
    return (people: people, hasMore: tmdbHasMore(page, totalPages));
  }

  Future<TmdbDetail> detail(String mediaType, int id) async {
    final json = await _get('/$mediaType/$id', tmdbDetailQuery());
    final item = TmdbItem.fromJson(json, mediaType: mediaType);
    if (item == null) throw const TmdbException('bad-json');
    final credits = json['credits'] is Map
        ? Map<String, dynamic>.from(json['credits'] as Map)
        : const <String, dynamic>{};
    final videos = json['videos'] is Map
        ? (json['videos'] as Map)['results']
        : null;
    final related = json['recommendations'] is Map
        ? (json['recommendations'] as Map)['results']
        : null;
    int n(Object? v) => v is num ? v.toInt() : 0;
    return TmdbDetail(
      item: item,
      runtime: tmdbDetailRuntime(json),
      genres: parseTmdbGenres(json['genres']),
      cast: [
        for (final row in (credits['cast'] as List? ?? const []).take(30))
          if (row is Map) ?TmdbPerson.fromJson(Map<String, dynamic>.from(row)),
      ],
      crew: parseTmdbCrew(credits['crew'], createdBy: json['created_by']),
      trailerKey: pickTrailerKey(
        videos is List ? videos : const [],
        language: language,
      ),
      related: [
        for (final row in (related is List ? related : const []))
          if (row is Map)
            ?TmdbItem.fromJson(
              Map<String, dynamic>.from(row),
              mediaType: mediaType,
            ),
      ],
      seasons: n(json['number_of_seasons']),
      episodes: n(json['number_of_episodes']),
      seasonList: parseTmdbSeasons(json['seasons']),
    );
  }

  /// 一季所有集（劇照／集名／評分／日期／時長／簡介）。
  Future<List<TmdbEpisode>> seasonEpisodes(int tvId, int season) async {
    final json = await _get('/tv/$tvId/season/$season');
    return parseTmdbEpisodes(json['episodes']);
  }

  Future<({TmdbPerson person, List<TmdbItem> works})> person(int id) async {
    final json = await _get('/person/$id', {
      'append_to_response': 'combined_credits',
    });
    final person = TmdbPerson.fromJson(json);
    if (person == null) throw const TmdbException('bad-json');
    // cast＋crew：導演／編劇頁之前淨睇 cast 會冇作品。
    return (
      person: person,
      works: parseTmdbPersonWorks(json['combined_credits']),
    );
  }

  Future<List<TmdbItem>> search(String query) async =>
      (await searchPage(query)).items;

  /// 作品搜尋（分頁）：搜尋頁續載用，同列表一樣 hasMore
  /// 跟 total_pages，唔停第一頁。
  Future<({List<TmdbItem> items, bool hasMore, int page})> searchPage(
    String query, {
    int page = 1,
  }) async {
    // multi 結果混 person 行，total_pages 計埋 person：一頁
    // 淨 person 時 items 空但 hasMore 真，UI 會停喺空頁。
    // 跳過淨 person 嘅頁（最多連跳 10 頁防爆打），回實際
    // 停低嗰頁俾呼叫方續載唔好重覆。
    var current = page;
    for (var skipped = 0; ; skipped++) {
      final json = await _get('/search/multi', {
        'query': query,
        'include_adult': 'false',
        'page': '$current',
      });
      final result = parseTmdbMultiSearchPage(json, current);
      if (result.items.isNotEmpty || !result.hasMore || skipped >= 10) {
        return (items: result.items, hasMore: result.hasMore, page: current);
      }
      current++;
    }
  }

  /// 演員搜尋（分頁）：搜尋頁「演员」tab 用。
  Future<({List<TmdbPerson> people, bool hasMore})> searchPeoplePage(
    String query, {
    int page = 1,
  }) async {
    final json = await _get('/search/person', {
      'query': query,
      'include_adult': 'false',
      'page': '$page',
    });
    final totalPages = json['total_pages'] is num
        ? (json['total_pages'] as num).toInt()
        : page;
    return (
      people: [
        for (final row in (json['results'] as List? ?? const []))
          if (row is Map) ?TmdbPerson.fromJson(Map<String, dynamic>.from(row)),
      ],
      hasMore: tmdbHasMore(page, totalPages),
    );
  }
}

/// 詳情 genres 解析：保留 id 俾類型 chip 跳同類型列表；
/// 冇 id／冇名嘅行丟棄，唔出撳唔到嘅死 chip。
List<({int id, String name})> parseTmdbGenres(Object? raw) => [
  for (final row in (raw is List ? raw : const []))
    if (row is Map && row['id'] is num && row['name'] is String)
      (id: (row['id'] as num).toInt(), name: row['name'] as String),
];

/// 收藏記錄（Drama id `tmdb:movie:603`）還原做 TmdbItem，
/// 追劇頁撳收藏入返 TMDB 詳情，唔好跌去模組詳情。
/// 形狀唔啱回 null，呼叫方跌返原本行為。
TmdbItem? tmdbItemFromDramaId(
  String dramaId, {
  String title = '',
  String poster = '',
}) {
  final parts = dramaId.split(':');
  if (parts.length != 3 || parts[0] != 'tmdb') return null;
  if (parts[1] != 'movie' && parts[1] != 'tv') return null;
  final id = int.tryParse(parts[2]);
  if (id == null) return null;
  return TmdbItem(id: id, mediaType: parts[1], title: title, poster: poster);
}

class TmdbException implements Exception {
  const TmdbException(this.code);
  final String code;
  @override
  String toString() => 'TmdbException($code)';
}

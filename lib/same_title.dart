import 'dart:async';
import 'dart:math' as math;

import 'models.dart';
import 'zh_script.dart';

/// 跨模組同名劇集：用正規化後嘅標準劇名去問其他已安裝短劇模組嘅搜尋，
/// 正規化比對後列出同名劇。泛用邏輯，唔寫死任何模組 id。
///
/// 一致性（各模組入去見到同一批結果）靠兩點：
/// 1. 查詢字串統一：唔用當前詳情頁嘅原始劇名（各模組寫法唔同，
///    例如「（全集）」「（短剧）」後綴、繁簡唔同，查出嚟唔同），
///    改用 [searchQueryForTitle] 產出嘅標準搜尋名——剝走通用後綴、
///    統一轉簡體、保留空格標點先至送得去各站搜尋。正規化 key
///    （[normalizeDramaTitle]）去晒標點空格，只用嚟做比對，唔做查詢。
/// 2. 快取全域共用：key 只用正規化劇名，唔混入來源清單，唔同模組
///    入去命中同一個快取。查詢排除目前模組（excludeSourceId）——
///    自己嗰源唔使查、唔列，慳返一次搜尋；快取 sourceIds 記低
///    查過邊啲源，之後由另一模組入去，之前排除嗰源未覆蓋就只
///    補查嗰源（topUp），唔成池重查，所以 A 頁見 {B..K}、B 頁
///    補查 A 後見 {A,C..K}，其餘一致。新裝模組一樣只補查新源；
///    停用／卸載咗嘅模組會由顯示嗰陣濾走。
///
/// 配對門檻：正規化後完全相同先算同名（可信度 1.0）；只差一個通用
/// 後綴（例如「（全集）」「（短剧）」）算 0.85。低過 0.85 唔列，
/// 同名唔同劇／改編版／第 X 季唔會誤列（季數後綴唔係通用後綴）。
///
/// 快取：同一套劇 30 分鐘內唔重查（[sameTitleCacheTtl]），過期自動
/// 重查；快取只放記憶體，app 重開即失效，唔會顯示隔夜舊集數。
/// 有源逾時／出錯嗰輪結果係 partial，唔用 30 分鐘鎖死，只用短
/// TTL（[sameTitlePartialCacheTtl]），過後補查漏咗嘅源。
///
/// 集數只信詳情頁數出嚟嘅數：搜尋結果自帶嘅 episodes 係站方列表
/// 數字，有啲模組搵唔到就填 1（例如黃瓜短劇），唔可以頂替；
/// 詳情攞唔到就顯示「集數未知」，唔好用搜尋數字冒充。
///
/// 漸進式顯示：搜尋逐源串流，每查完一個源就經 onProgress 回一次
/// 增量快照，唔等齊晒先出；集數唔喺搜尋嗰陣補，只喺用戶開 ⇄
/// 下拉嗰陣先經 [SameTitleFinder.fillCounts] 懶補，補到邊顯示邊。

const sameTitleCacheTtl = Duration(days: 7); // fix25：用戶定 7 日

/// 單一模組搜尋逾時：個別模組慢／出錯唔阻住其他模組同詳情頁本身。
/// 多頁查詢共用呢個總預算，唔係每頁各計一次。
const _perSourceTimeout = Duration(seconds: 8);

/// 每個源最多查幾多頁搜尋結果：同名劇可能唔喺第一頁（站方排序
/// 將熱門／新劇排前），淨查第一頁會漏。查到完全同名（1.0）即停；
/// 上限 3 頁，唔無限翻落去拖慢成輪 ⇄ 查詢。
const sameTitleMaxSearchPages = 3;

/// 單一命中結果開詳情頁數集數嘅逾時（背景補集數用）。要長過模組
/// 嘅重試預算先至數到：例如黃瓜短劇詳情拉頁 3 次重試 × 22 秒，
/// 15 秒一定斬；Go 側模組呼叫上限 60 秒、Dart _call 詳情上限
/// 70 秒，呢度取 60 秒，等背景補集數同點入詳情頁嗰次睇齊。
const _perDetailTimeout = Duration(seconds: 60);

/// 同名查詢限流：同時問嘅源上限 5 個。25 個短劇源一齊出會爭網絡／
/// CPU／Go 引擎，慢網下集體逾時；限流後慢源拖唔冧成輪查詢。
const _maxConcurrentSearches = 5;

/// 懶補集數限流：同時開嘅詳情頁上限 4 個。
const _maxConcurrentDetails = 4;

/// 未完成（有源逾時／出錯）嘅快取短 TTL：唔好用 30 分鐘鎖死
/// partial 結果；2 分鐘內重入先直接用舊結果，過後補查漏咗嘅源。
const sameTitlePartialCacheTtl = Duration(minutes: 2);

/// 列出嘅最低可信度。
const _minConfidence = 0.85;

/// 括號通用後綴：剝走呢啲字眼後相同先算次級配對。季數／部數／
/// 「重制版」等後綴唔喺度，唔會誤當同名。
const _genericSuffixWords = [
  '短劇',
  '全集',
  '合集',
  '完整版',
  '免費版',
  '高清',
  '獨播',
  '熱播',
  '大結局',
];

/// 劇名正規化：繁簡統一轉繁體、全形轉半形、去標點去空格、英文轉小寫。
/// 只用嚟做比對 key，唔用嚟顯示。
String normalizeDramaTitle(String title) {
  var text = zhCanonical(title);
  final buffer = StringBuffer();
  for (var i = 0; i < text.length; i++) {
    var code = text.codeUnitAt(i);
    if (code == 0x3000) {
      code = 0x20; // 全形空格
    } else if (code >= 0xFF01 && code <= 0xFF5E) {
      code -= 0xFEE0; // 全形 ASCII
    }
    buffer.writeCharCode(code);
  }
  text = buffer.toString().toLowerCase();
  // 只留字母、數字同 CJK：標點（包括《》「」等）、空格、符號全部去掉。
  return text.replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
}

/// 剝走尾部通用後綴後嘅顯示用標題：尾部括號通用後綴（「（全集）」
/// 「[短剧]」等）、成對書名號包住成個標題（《XXX》）、尾部裸通用詞
/// （「XXX全集」冇括號嗰種寫法）都會剝走，循環剝到穩定為止。
/// 空格同標點保留——呢個係搜尋用嘅字串，唔係正規化 key。
/// 季數／部數／「重制版」等後綴唔喺通用詞表，唔會誤剝。
String _stripTrailingGenericSuffixes(String title) {
  var text = title.trim();
  while (true) {
    final before = text;
    final bracket = RegExp(
      r'[（(【\[][^（）()【】\[\]]*[）)】\]]\s*$',
    ).firstMatch(text);
    if (bracket != null) {
      final inner = zhCanonical(bracket.group(0)!);
      if (_genericSuffixWords.any(inner.contains)) {
        text = text.substring(0, bracket.start).trim();
      }
    }
    if (text.length >= 2) {
      const wrappers = {'《': '》', '「': '」', '『': '』', '“': '”'};
      final close = wrappers[text[0]];
      if (close != null && text.endsWith(close)) {
        text = text.substring(1, text.length - 1).trim();
      }
    }
    // 裸通用詞要按繁簡統一後比對（簡體「短剧」對傳統詞表「短劇」），
    // 兩種寫法字數相同，直接由尾部剝走同等字數就得。
    final canonicalTail = zhCanonical(text);
    for (final word in _genericSuffixWords) {
      if (canonicalTail.endsWith(word) &&
          normalizeDramaTitle(
                text.substring(0, text.length - word.length),
              ).length >=
              2) {
        text = text.substring(0, text.length - word.length).trim();
        break;
      }
    }
    if (text == before) break;
  }
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 標準搜尋名：各模組入去查同一套劇都用同一個查詢字串。
/// 剝走通用後綴、統一轉簡體（短劇站絕大多數用簡體索引）、保留
/// 空格標點。唔好直接將 [normalizeDramaTitle] 嘅去標點 key 當
/// 查詢送出——各站搜尋認唔到冇空格標點嘅字串。剝完剩低唔夠
/// 兩個字時退回原始標題，免查個空字串／單位字。
String searchQueryForTitle(String title) {
  final stripped = _stripTrailingGenericSuffixes(title);
  final query = zhSimplified(stripped);
  if (query.isEmpty || normalizeDramaTitle(query).length < 2) {
    return title.trim();
  }
  return query;
}

/// 剝走尾部通用後綴後嘅正規化 key；冇通用後綴回 null。
String? _genericStrippedKey(String title) {
  final stripped = _stripTrailingGenericSuffixes(title.trim());
  if (stripped == title.trim()) return null;
  final key = normalizeDramaTitle(stripped);
  return key.isEmpty ? null : key;
}

/// 兩劇名係咪同名：1.0 完全相同；0.85 只差通用後綴；否則 0。
/// 過短標題（少於 2 字）唔配對，免單位字撞名。
double matchConfidence(String queryTitle, String candidateTitle) {
  final query = normalizeDramaTitle(queryTitle);
  final candidate = normalizeDramaTitle(candidateTitle);
  if (query.length < 2 || candidate.length < 2) return 0;
  if (query == candidate) return 1.0;
  final queryStripped = _genericStrippedKey(queryTitle);
  final candidateStripped = _genericStrippedKey(candidateTitle);
  if (queryStripped != null &&
      (queryStripped == candidate || queryStripped == candidateStripped)) {
    return 0.85;
  }
  if (candidateStripped != null && candidateStripped == query) return 0.85;
  return 0;
}

class SameTitleMatch {
  const SameTitleMatch({
    required this.source,
    required this.drama,
    required this.confidence,
    this.episodeCount,
  });
  final SourceSite source;
  final Drama drama;
  final double confidence;

  /// 經詳情頁數出嚟嘅集數（背景逐個補）；null 表示未查到。
  final int? episodeCount;

  /// 已知集數：只信開詳情頁數出嚟嘅 [episodeCount]。搜尋結果自帶嘅
  /// [Drama.episodes] 係站方列表數字，有啲模組搵唔到就填 1，唔可以
  /// 頂替——否則詳情攞唔到嗰陣會將錯數當真數顯示。null 即係未知。
  int? get knownEpisodes => episodeCount;

  bool get hasEpisodeCount => knownEpisodes != null;

  SameTitleMatch copyWith({int? episodeCount}) => SameTitleMatch(
    source: source,
    drama: drama,
    confidence: confidence,
    episodeCount: episodeCount ?? this.episodeCount,
  );
}

/// 一輪同名查詢結果連檢查時間：[fetchedAt] 係搜到呢批結果嘅時間，
/// 介面用佢顯示「更新於 X 分鐘前」；[isStale] 過咗 TTL 就要重查。
/// [sourceIds] 係查呢批結果嗰陣問過嘅模組 id：快取命中時用嚟判斷
/// 有冇新裝模組未覆蓋（有就重查）；為空表示未知，視為已覆蓋。
/// [pendingSourceIds] 係呢輪未成功查完嘅源（逾時／出錯）：結果
/// 係 partial，唔喺 [matches] 入面，下次補查淨係問返呢啲源。
class SameTitleSnapshot {
  const SameTitleSnapshot({
    required this.matches,
    required this.fetchedAt,
    this.fromCache = false,
    this.sourceIds = const [],
    this.pendingSourceIds = const [],
  });
  final List<SameTitleMatch> matches;
  final DateTime fetchedAt;
  final bool fromCache;
  final List<String> sourceIds;

  /// 呢輪未成功查完嘅源（逾時／出錯）。為空即係全部源都查過，
  /// 結果完整；查完冇同名劇嘅源唔計入度——佢查過，只係冇結果。
  final List<String> pendingSourceIds;

  /// 全部源都查過，結果完整。
  bool get complete => pendingSourceIds.isEmpty;

  /// 完整結果 30 分鐘 TTL；partial 結果只用短 TTL，等下次補查
  /// 漏咗嘅源，唔好鎖死半份結果。
  bool get isStale {
    final ttl = complete ? sameTitleCacheTtl : sameTitlePartialCacheTtl;
    return DateTime.now().difference(fetchedAt) >= ttl;
  }

  Duration get age => DateTime.now().difference(fetchedAt);

  Map<String, Object?> toCacheJson() => {
    'at': fetchedAt.millisecondsSinceEpoch,
    'sourceIds': sourceIds,
    'pendingSourceIds': pendingSourceIds,
    'matches': [
      for (final match in matches)
        {
          'source': match.source.id,
          'drama': match.drama.toJson(),
          'confidence': match.confidence,
          if (match.episodeCount != null) 'episodeCount': match.episodeCount,
        },
    ],
  };

  static SameTitleSnapshot? fromCacheJson(Object? raw) {
    if (raw is! Map) return null;
    final at = raw['at'];
    if (at is! num) return null;
    final matches = <SameTitleMatch>[];
    final rows = raw['matches'];
    if (rows is List) {
      for (final row in rows) {
        if (row is! Map) continue;
        final dramaRaw = row['drama'];
        if (dramaRaw is! Map) continue;
        matches.add(
          SameTitleMatch(
            source: SourceSite.byId('${row['source'] ?? ''}'),
            drama: Drama.fromJson(Map<String, dynamic>.from(dramaRaw)),
            confidence: (row['confidence'] as num?)?.toDouble() ?? 1,
            episodeCount: (row['episodeCount'] as num?)?.toInt(),
          ),
        );
      }
    }
    List<String> ids(Object? value) => [
      if (value is List)
        for (final id in value) '$id',
    ];
    return SameTitleSnapshot(
      matches: matches,
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(at.toInt()),
      fromCache: true,
      sourceIds: ids(raw['sourceIds']),
      pendingSourceIds: ids(raw['pendingSourceIds']),
    );
  }
}

/// 「X 分鐘前更新」之類嘅新鮮度文字（簡體原文，呼叫方用 zh() 跟繁簡）。
String sameTitleAgeText(DateTime fetchedAt) {
  final age = DateTime.now().difference(fetchedAt);
  if (age < const Duration(minutes: 1)) return '刚刚更新';
  if (age < const Duration(hours: 1)) return '更新于 ${age.inMinutes} 分钟前';
  if (age < const Duration(days: 1)) return '更新于 ${age.inHours} 小时前';
  return '更新于 ${age.inDays} 天前';
}

/// 單一模組搜尋：回該模組搜尋劇名嘅第 [page] 頁（由 1 起）。
/// Finder 會按 hasMore 翻頁，上限 [sameTitleMaxSearchPages]。
typedef SameTitleSearch =
    Future<CatalogPage> Function(String sourceId, String query, int page);

/// ⇄ 同名搜尋逐頁搵命中（TMDB ⇄ 用；短劇 ⇄ 行 SameTitleFinder
/// 自己嘅 best-match 版）：第一頁冇命中就翻落去，上限
/// [sameTitleMaxSearchPages] 頁、共用 [timeout] 總預算。任何一頁
/// 有命中就停（唔為咗搵齊所有版本翻晒成個搜尋結果）；模組唔
/// 支援分頁、冇下一頁、或者回重複頁都停。complete=false 表示
/// 中途出錯／逾時，結果可能唔齊，呼叫方唔好入長快取。
Future<({List<Drama> hits, bool complete})> collectSameTitleHits({
  required Future<CatalogPage> Function(int page) fetch,
  required bool Function(Drama drama) matches,
  required bool pagedSearch,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final hits = <Drama>[];
  final seenIds = <String>{};
  final deadline = DateTime.now().add(timeout);
  try {
    for (var pageNumber = 1;
        pageNumber <= sameTitleMaxSearchPages;
        pageNumber++) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException('same-title search', timeout);
      }
      final page = await fetch(pageNumber).timeout(remaining);
      var freshItems = 0;
      for (final item in page.items) {
        if (!seenIds.add(item.id)) continue;
        freshItems++;
        if (matches(item)) hits.add(item);
      }
      if (hits.isNotEmpty) break;
      if (!page.hasMore || !pagedSearch) break;
      if (page.items.isNotEmpty && freshItems == 0) break;
    }
    return (hits: hits, complete: true);
  } catch (_) {
    return (hits: hits, complete: false);
  }
}

/// 單一命中結果開詳情頁攞集數：回詳情，集清單長度即最新集數；
/// 清單為空即係集數未知，唔用任何自帶 episodes 數字頂替。
typedef SameTitleDetail = Future<DramaDetail> Function(Drama drama);

class SameTitleFinder {
  static final _cache = <String, SameTitleSnapshot>{};

  /// 持久化回調（fix25）：完整結果寫入本機 7 日快取，
  /// 由 UI 層注入 LocalStore，finder 本身唔依賴 store。
  static void Function(String key, SameTitleSnapshot snapshot)? onPersist;

  static void clearCache() => _cache.clear();

  /// 開機／入頁時將本機快取灌入記憶體，命中即顯示唔重搜。
  static void hydrate(String key, Object? raw) {
    if (_cache.containsKey(key)) return;
    final snapshot = SameTitleSnapshot.fromCacheJson(raw);
    if (snapshot != null && !snapshot.isStale) _cache[key] = snapshot;
  }

  /// 全域快取 key：只用正規化劇名。唔混入來源清單，等唔同模組
  /// 入去命中同一個快取、見到同一批結果。注意 key 唔可以直接由
  /// 原始標題正規化——「（全集）」「（短剧）」等後綴會令唔同模組
  /// 嘅同一套劇得出唔同 key；要先經 [searchQueryForTitle] 攞到
  /// 標準搜尋名再正規化，等各寫法對應同一個 key。
  static String cacheKey(String title) =>
      normalizeDramaTitle(searchQueryForTitle(title));

  /// 顯示用視圖：由完整快取結果濾走目前模組（[excludeSourceId]）
  /// 同埋而家已經唔喺 [sources] 入面嘅模組（停用／卸載咗）。
  /// 快取本身永遠存完整結果，唔好喺度改寫佢。
  SameTitleSnapshot _visible(
    SameTitleSnapshot snapshot,
    String? excludeSourceId,
    List<SourceSite> sources,
  ) {
    final currentIds = sources.map((site) => site.id).toSet();
    return SameTitleSnapshot(
      matches: [
        for (final match in snapshot.matches)
          if (match.source.id != excludeSourceId &&
              currentIds.contains(match.source.id))
            match,
      ],
      fetchedAt: snapshot.fetchedAt,
      fromCache: snapshot.fromCache,
      sourceIds: snapshot.sourceIds,
      pendingSourceIds: [
        for (final id in snapshot.pendingSourceIds)
          if (id != excludeSourceId && currentIds.contains(id)) id,
      ],
    );
  }

  bool _hasNewSource(SameTitleSnapshot hit, List<SourceSite> sources) {
    if (hit.sourceIds.isEmpty) return false;
    final covered = hit.sourceIds.toSet();
    return sources.any((site) => !covered.contains(site.id));
  }

  /// 查同名劇：新鮮快取直接用；過期／冇快取／有新裝模組未覆蓋就
  /// 逐源串流問各模組；[force] 跳過快取即查。個別模組出錯／逾時
  /// 只跳過該模組，記入 [SameTitleSnapshot.pendingSourceIds]。
  ///
  /// [sources] 係全部候選模組（包括目前模組）；
  /// [excludeSourceId] 係目前模組，查詢同顯示都排除佢——自己嗰源
  /// 唔查唔列。快取未覆蓋嘅源（之前排除過／新裝）只補查嗰啲。
  ///
  /// 串流：每查完一個源就經 [onProgress] 回一次增量快照（按源次序
  /// 排列），唔等齊晒先出；快取隨住增量更新。集數唔喺度補——
  /// [find] 只出劇名，集數等用戶開下拉嗰陣先經 [fillCounts] 懶補。
  /// [searchTimeout] 只係測試用，預設每源 8 秒。
  Future<SameTitleSnapshot> find({
    required String title,
    required List<SourceSite> sources,
    required SameTitleSearch search,
    String? excludeSourceId,
    void Function(SameTitleSnapshot snapshot)? onProgress,
    bool force = false,
    Duration searchTimeout = _perSourceTimeout,
  }) async {
    final key = cacheKey(title);
    final query = searchQueryForTitle(title);
    // 自己嗰源唔查：查詢清單先排除，顯示再濾一次兜底（快取可能
    // 有之前由其他模組入去查到嘅自己源結果）。
    final searchable = [
      for (final source in sources)
        if (source.id != excludeSourceId) source,
    ];
    if (!force) {
      final hit = _cache[key];
      if (hit != null && !hit.isStale) {
        final cached = SameTitleSnapshot(
          matches: hit.matches,
          fetchedAt: hit.fetchedAt,
          fromCache: true,
          sourceIds: hit.sourceIds,
          pendingSourceIds: hit.pendingSourceIds,
        );
        final visible = _visible(cached, excludeSourceId, sources);
        if (hit.complete && !_hasNewSource(hit, searchable)) {
          return visible;
        }
        // Partial（有源上次失敗）或者有源未覆蓋（之前排除過嘅
        // 自己源／新裝模組）：先回舊結果，再只補查漏咗嗰啲源，
        // 唔使全部源由頭查過。
        onProgress?.call(visible);
        final topped = await _topUp(
          key: key,
          cached: cached,
          query: query,
          sources: searchable,
          search: search,
          searchTimeout: searchTimeout,
          onProgress: (full) =>
              onProgress?.call(_visible(full, excludeSourceId, sources)),
        );
        return _visible(topped, excludeSourceId, sources);
      }
    }
    final searched = await _fetch(
      key: key,
      query: query,
      sources: searchable,
      search: search,
      searchTimeout: searchTimeout,
      // 強制重查係要最新集數：唔好將舊快取嘅集數合併返入新結果，
      // 等開下拉嗰陣重新補過。
      mergeCachedCounts: !force,
      onProgress: (partial) {
        // 快取隨住增量更新，唔等成輪查完先寫。
        _cache[key] = partial;
        onProgress?.call(_visible(partial, excludeSourceId, sources));
      },
    );
    _cache[key] = searched;
    if (searched.complete) onPersist?.call(key, searched);
    return _visible(searched, excludeSourceId, sources);
  }

  /// 懶補集數：只喺用戶開 ⇄ 下拉嗰陣先叫，入頁唔補。由快取拎而家
  /// 呢套劇嘅完整結果，逐個未有集數嘅命中結果開詳情頁數集數
  /// （同時最多 [_maxConcurrentDetails] 個），補到一個就寫入快取
  /// 並經 [onProgress] 回一次，等下拉逐行更新。
  /// 集數只數詳情回嚟嘅章節清單長度，唔用搜尋／詳情 drama 自帶
  /// 嘅 episodes 數字頂替（嗰啲數唔可靠）。
  /// [detailTimeout] 只係測試用，預設每詳情 60 秒。
  Future<SameTitleSnapshot> fillCounts({
    required String title,
    required List<SourceSite> sources,
    required SameTitleDetail detail,
    String? excludeSourceId,
    void Function(SameTitleSnapshot snapshot)? onProgress,
    Duration detailTimeout = _perDetailTimeout,
  }) async {
    final key = cacheKey(title);
    final cached = _cache[key];
    if (cached == null) {
      return SameTitleSnapshot(matches: const [], fetchedAt: DateTime.now());
    }
    final pending = <String>[
      for (final match in cached.matches)
        if (!match.hasEpisodeCount && match.source.id != excludeSourceId)
          match.source.id,
    ];
    if (pending.isEmpty) {
      return _visible(cached, excludeSourceId, sources);
    }
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final slot = next++;
        if (slot >= pending.length) return;
        final sourceId = pending[slot];
        final drama = cached.matches
            .firstWhere((match) => match.source.id == sourceId)
            .drama;
        try {
          final detailResult = await detail(drama).timeout(detailTimeout);
          final count = detailResult.episodes.isNotEmpty
              ? detailResult.episodes.length
              : null;
          if (count == null || count <= 0) continue;
          // 對住最新快取合併，唔好用開始嗰陣嘅舊快照洗走串流搜尋
          // 啱啱加咗嘅新命中結果。
          final latest = _cache[key];
          if (latest == null) continue;
          final index = latest.matches.indexWhere(
            (match) => match.source.id == sourceId,
          );
          if (index < 0 || latest.matches[index].hasEpisodeCount) continue;
          final nextMatches = [...latest.matches]
            ..[index] = latest.matches[index].copyWith(episodeCount: count);
          final merged = SameTitleSnapshot(
            matches: nextMatches,
            fetchedAt: latest.fetchedAt,
            fromCache: latest.fromCache,
            sourceIds: latest.sourceIds,
            pendingSourceIds: latest.pendingSourceIds,
          );
          _cache[key] = merged;
          // 集數持久化：補到即寫 7 日快取，重開唔使逐個再補；
          // 閂 sheet 中途都已寫低補到嗰啲。
          if (merged.complete) onPersist?.call(key, merged);
          onProgress?.call(_visible(merged, excludeSourceId, sources));
        } catch (_) {}
      }
    }

    await Future.wait(
      List.generate(
        math.min(_maxConcurrentDetails, pending.length),
        (_) => worker(),
      ),
    );
    return _visible(_cache[key] ?? cached, excludeSourceId, sources);
  }

  /// 將快取入面已知嘅集數合併返入 [snapshot]：搜尋串流嗰陣快取
  /// 可能已經有另一路（懶補集數）寫入咗嘅集數，唔好因為新一輪
  /// 搜尋出咗只有劇名嘅快照就洗走佢哋。只合併新鮮快取嘅集數，
  /// 過期快取嘅舊集數唔合併（等開下拉嗰陣重新補）。
  SameTitleSnapshot _withCachedCounts(SameTitleSnapshot snapshot, String key) {
    final prev = _cache[key];
    if (prev == null || prev.isStale) return snapshot;
    final counts = <String, int>{
      for (final match in prev.matches)
        if (match.episodeCount != null) match.source.id: match.episodeCount!,
    };
    if (counts.isEmpty) return snapshot;
    var changed = false;
    final matches = <SameTitleMatch>[];
    for (final match in snapshot.matches) {
      if (!match.hasEpisodeCount && counts.containsKey(match.source.id)) {
        changed = true;
        matches.add(match.copyWith(episodeCount: counts[match.source.id]));
      } else {
        matches.add(match);
      }
    }
    if (!changed) return snapshot;
    return SameTitleSnapshot(
      matches: matches,
      fetchedAt: snapshot.fetchedAt,
      fromCache: snapshot.fromCache,
      sourceIds: snapshot.sourceIds,
      pendingSourceIds: snapshot.pendingSourceIds,
    );
  }

  /// 限流搜尋一批源：同時最多 [_maxConcurrentSearches] 個；每完成
  /// 一個源就經 [onEach] 回一次。[searched] 為 true 表示該源成功
  /// 回咗搜尋結果（即使冇同名劇都算查過）；false 表示出錯／逾時，
  /// 該源未查完，要記入 pending 等下次補查。
  Future<void> _searchEach({
    required String query,
    required List<SourceSite> sources,
    required SameTitleSearch search,
    required Duration timeout,
    required void Function(
      SourceSite source,
      SameTitleMatch? match,
      bool searched,
    )
    onEach,
  }) async {
    if (sources.isEmpty) return;
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final index = next++;
        if (index >= sources.length) return;
        final source = sources[index];
        SameTitleMatch? best;
        var searched = false;
        try {
          final deadline = DateTime.now().add(timeout);
          final seenIds = <String>{};
          for (var pageNumber = 1;
              pageNumber <= sameTitleMaxSearchPages;
              pageNumber++) {
            final remaining = deadline.difference(DateTime.now());
            if (remaining <= Duration.zero) {
              throw TimeoutException('same-title search', timeout);
            }
            final page = await search(source.id, query, pageNumber)
                .timeout(remaining);
            var freshItems = 0;
            for (final item in page.items) {
              if (item.source != source.id) continue;
              if (!seenIds.add(item.id)) continue;
              freshItems++;
              // 用標準搜尋名做比對，唔用各模組唔同寫法嘅原始標題。
              final confidence = matchConfidence(query, item.title);
              if (confidence < _minConfidence) continue;
              if (best == null ||
                  confidence > best.confidence ||
                  (confidence == best.confidence &&
                      item.episodes > best.drama.episodes)) {
                best = SameTitleMatch(
                  source: source,
                  drama: item,
                  confidence: confidence,
                );
              }
            }
            // 查完嘅條件：搵到完全同名、冇下一頁、模組唔支援
            // 分頁搜尋、或者呢頁全部係重複項目（模組忽略 page
            // 參數回返第一頁，翻落去都係同一批）。
            if (best != null && best.confidence >= 1.0) break;
            if (!page.hasMore || !source.pagedSearch) break;
            if (page.items.isNotEmpty && freshItems == 0) break;
          }
          searched = true;
        } catch (_) {
          // 第一頁都失敗：best 係 null、searched false，記入
          // pending 等補查。後面頁先失敗：保留已搵到嘅 best，
          // 但 searched 維持 false，成輪當 partial、短 TTL 後
          // 補查，唔好用未查完嘅結果鎖死 7 日快取。
        }
        onEach(source, best, searched);
      }
    }

    await Future.wait(
      List.generate(
        math.min(_maxConcurrentSearches, sources.length),
        (_) => worker(),
      ),
    );
  }

  /// 全量搜尋：逐源串流出增量快照（按源次序排列，唔按完成次序，
  /// 等下拉每源行位固定）。出錯／逾時嘅源留喺 pendingSourceIds，
  /// 成輪結果寫入快取嗰陣都係 partial——只用短 TTL，唔鎖死。
  Future<SameTitleSnapshot> _fetch({
    required String key,
    required String query,
    required List<SourceSite> sources,
    required SameTitleSearch search,
    required Duration searchTimeout,
    required bool mergeCachedCounts,
    void Function(SameTitleSnapshot snapshot)? onProgress,
  }) async {
    if (query.isEmpty || sources.isEmpty) {
      return SameTitleSnapshot(
        matches: const [],
        fetchedAt: DateTime.now(),
        sourceIds: sources.map((site) => site.id).toList(),
      );
    }
    final fetchedAt = DateTime.now();
    final found = <String, SameTitleMatch>{};
    final searchedIds = <String>{};
    String? lastEmitted;
    void emit() {
      final raw = SameTitleSnapshot(
        matches: [
          for (final source in sources)
            if (found.containsKey(source.id)) found[source.id]!,
        ],
        fetchedAt: fetchedAt,
        sourceIds: sources.map((site) => site.id).toList(),
        // 未查完嘅源：仲排緊隊／查緊嘅，同埋已出錯／逾時嘅。
        pendingSourceIds: [
          for (final source in sources)
            if (!searchedIds.contains(source.id)) source.id,
        ],
      );
      final merged = mergeCachedCounts ? _withCachedCounts(raw, key) : raw;
      final signature = [
        for (final match in merged.matches)
          '${match.source.id}:${match.episodeCount}',
        'pending:${merged.pendingSourceIds.join(',')}',
      ].join('|');
      // 內容冇變唔重複回（例如某源出錯，matches 同 pending 都唔變），
      // 免介面無謂重畫。
      if (signature == lastEmitted) return;
      lastEmitted = signature;
      onProgress?.call(merged);
    }

    await _searchEach(
      query: query,
      sources: sources,
      search: search,
      timeout: searchTimeout,
      onEach: (source, match, searched) {
        if (searched) {
          searchedIds.add(source.id);
          if (match != null) found[source.id] = match;
        }
        emit();
      },
    );
    final result = SameTitleSnapshot(
      matches: [
        for (final source in sources)
          if (found.containsKey(source.id)) found[source.id]!,
      ],
      fetchedAt: fetchedAt,
      sourceIds: sources.map((site) => site.id).toList(),
      pendingSourceIds: [
        for (final source in sources)
          if (!searchedIds.contains(source.id)) source.id,
      ],
    );
    return mergeCachedCounts ? _withCachedCounts(result, key) : result;
  }

  /// 補查：快取係 partial（有源上次逾時／出錯）但未過短 TTL 嗰陣，
  /// 只問返漏咗嘅源，合併入舊結果，唔使全部源由頭查過。
  /// 補查嗰陣每完成一個源就回一次增量快照，快取隨住更新。
  Future<SameTitleSnapshot> _topUp({
    required String key,
    required SameTitleSnapshot cached,
    required String query,
    required List<SourceSite> sources,
    required SameTitleSearch search,
    required Duration searchTimeout,
    void Function(SameTitleSnapshot snapshot)? onProgress,
  }) async {
    final todo = [
      for (final source in sources)
        if (cached.pendingSourceIds.contains(source.id) ||
            // sourceIds 為空係舊快取未知覆蓋，視為已覆蓋，
            // 唔好成池補查；有記錄先知邊啲源未覆蓋。
            (cached.sourceIds.isNotEmpty &&
                !cached.sourceIds.contains(source.id)))
          source,
    ];
    if (todo.isEmpty) return cached;
    final order = <String, int>{
      for (var i = 0; i < sources.length; i++) sources[i].id: i,
    };
    final bySource = <String, SameTitleMatch>{
      for (final match in cached.matches) match.source.id: match,
    };
    final searchedIds = <String>{
      for (final source in sources)
        if ((cached.sourceIds.isEmpty ||
                cached.sourceIds.contains(source.id)) &&
            !cached.pendingSourceIds.contains(source.id))
          source.id,
    };
    // 補查完覆蓋範圍擴大：舊覆蓋＋今次查嘅源，下次唔再當未覆蓋。
    final coveredIds = <String>{
      ...cached.sourceIds,
      for (final source in sources) source.id,
    }.toList();
    String? lastEmitted;
    void emit() {
      final raw = SameTitleSnapshot(
        matches: [
          for (final source in sources)
            if (bySource.containsKey(source.id)) bySource[source.id]!,
          // 快取入面有、而家 sources 已經冇嘅源（停用／卸載）照保留
          // 喺快取，顯示嗰陣先濾走。
          for (final entry in bySource.entries)
            if (!order.containsKey(entry.key)) entry.value,
        ],
        fetchedAt: cached.fetchedAt,
        fromCache: cached.fromCache,
        sourceIds: coveredIds,
        pendingSourceIds: [
          for (final source in sources)
            if (!searchedIds.contains(source.id)) source.id,
        ],
      );
      final merged = _withCachedCounts(raw, key);
      final signature = [
        for (final match in merged.matches)
          '${match.source.id}:${match.episodeCount}',
        'pending:${merged.pendingSourceIds.join(',')}',
      ].join('|');
      if (signature == lastEmitted) return;
      lastEmitted = signature;
      _cache[key] = merged;
      onProgress?.call(merged);
    }

    await _searchEach(
      query: query,
      sources: todo,
      search: search,
      timeout: searchTimeout,
      onEach: (source, match, searched) {
        if (searched) {
          searchedIds.add(source.id);
          if (match != null) {
            bySource[source.id] = match;
          } else {
            bySource.remove(source.id);
          }
        }
        emit();
      },
    );
    // 最後一次 emit 已經寫咗快取；直接由快取拎最終結果。
    return _cache[key] ?? cached;
  }
}

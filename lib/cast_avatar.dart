import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'app_http.dart';
import 'local_store.dart';
import 'zh_script.dart';

/// 演員頭像外部補完：模組 detail() 冇畀 avatar 時，app 按演員名
/// 向外部資料源查詢頭像，結果（連查唔到嘅負結果）存入
/// LocalStore 本機快取（castAvatarCache，唔同步）。
///
/// 查詢鏈按內容類型分流（呼叫方按站源 adult 旗標傳入）：
/// - 限制級：gfriends 女優頭像倉庫（免 key；Filetree.json 索引
///   本機快取，每日自動更新）→ JavDB 女優搜尋（精確別名配對，
///   結果連負結果快取本機，減限流風險）→ ThePornDB
///   performers（要設定入面有 token 先行）
/// - 正常影視：TMDB person search（要設定入面有 TMDB API Key 或
///   Read Access Token 先行，兩種都接受）→ Wikipedia
///   （zh → ja → ko → en，免 key）
/// - WebDAV（webdav: true）：gfriends → TMDB（有 key 先行），
///   兩邊都冇就唔顯示頭像（首字佔位）。WebDAV 演員嚟自 .nfo，
///   行正常鏈會撞名搵錯人（例：秋野千寻 → 《千与千寻》千尋）。
///   WebDAV 鏈用獨立快取 key（`webdav:<名>`），唔同其他鏈共用。
///
/// 快取以演員名為 key、兩條鏈共用：邊條鏈查到嘅相都啱用；
/// 邊條鏈行就由每次呼叫決定。
///
/// 每步都試名變體：原名、去空格、去括號後綴，同繁體→日文
/// 新字體轉換（櫻→桜、澤→沢、國→国…）——TMDB／日文維基
/// 用日文寫法存名，繁體原名直查會查唔到（例：今田美櫻
/// 要用今田美桜先搵到）。
///
/// 另外試簡→繁轉換（[zhCanonical]）及其組合：MissAV /cn/
/// 詳情頁返簡體名（例：彩月七绪、川上优），而 gfriends
/// 索引 key 全部係繁體（彩月七緒、川上優），唔轉就永遠
/// 查唔到。顯示嗰陣經 [zhContent] 轉咗繁體，用戶睇唔出
/// 底層係簡體。
///
/// 再查 AVDB 演員別名對照（中文名 → 日文名，bundle 嘅
/// assets/actor_alias.json，由 li-peifeng/Jav-Actors-Mapping
/// actor-mapping.xml 精簡而成，只保留日文名喺 gfriends
/// 索引入面搵到、而且有中文名 key 唔同日文名嘅條目）：
/// gfriends 有啲相用日文名登記（例：椎名ゆな.jpg、
/// 明里つむぎ.jpg），中文名點變體都搵唔到，查表將日文名
/// 加入變體先搵到。查唔到對照嘅名（例：圓城瞳）維持原狀，
/// 唔會估。
///
/// 公開 static 純粹為咗 test 可以直接驗證（唔經網絡）。
///
/// 只會將演員名送去以上服務。查詢經單一佇列逐個行，避免
/// 一頁 30 位演員同時爆出 30 個請求；同名查詢合併。
class CastAvatarResolver {
  CastAvatarResolver(this.store);

  final LocalStore store;
  final Map<String, Future<String?>> _inFlight = {};
  Future<void> _queue = Future<void>.value();

  /// 本次 app 運行內已經強制重查過負快取嘅「名＋鏈」key
  /// （每名每鏈只重查一次，避免同一演員喺唔同詳情頁反覆
  /// 行成條查詢鏈）。
  final Set<String> _negativeRefreshed = {};

  /// 回傳頭像 URL；查唔到回 null。正快取命中即時回。
  ///
  /// [forceRefreshNegative]：詳情頁載入時傳 true——負快取
  /// （7 日 TTL）唔再鎖死，忽略佢即時重查一次（每名每
  /// session 一次）；查到新相就覆寫快取，查唔到就刷新
  /// 負快取時間戳。正快取唔受影響。
  ///
  /// [adult]：內容係限制級就傳 true，行限制級查詢鏈
  /// （gfriends → ThePornDB）；false 行正常影視鏈
  /// （TMDB → Wikipedia）。快取 key 只用演員名、兩鏈共用，
  /// 邊條鏈行由每次呼叫決定。
  ///
  /// [webdav]：WebDAV 站源傳 true，行 WebDAV 專用鏈
  /// （gfriends → TMDB，冇就 null），其他鏈唔行；快取 key
  /// 獨立（`webdav:<名>`），唔同上面兩條鏈共用——正常鏈查錯
  /// 咗嘅相（正快取無過期）唔可以漏入 WebDAV。
  Future<String?> resolve(
    String rawName, {
    bool forceRefreshNegative = false,
    bool adult = false,
    bool webdav = false,
  }) {
    final name = rawName.trim();
    if (name.isEmpty) return Future<String?>.value(null);
    // 佇列合併同負快取重查守衛按「名＋鏈」分開：同一演員
    // 喺限制級同正常內容出現時，兩條鏈各自查一次。
    final key = webdav
        ? 'webdav:$name'
        : adult
        ? 'adult:$name'
        : 'normal:$name';
    final cached = store.castAvatarCached(name, webdav: webdav);
    if (cached != null && cached.isNotEmpty) {
      return Future<String?>.value(cached);
    }
    if (cached != null && cached.isEmpty) {
      // 負快取命中：除非詳情頁要求強制重查，否則即時回 null。
      if (!forceRefreshNegative || !_negativeRefreshed.add(key)) {
        return Future<String?>.value(null);
      }
    }
    return _inFlight.putIfAbsent(key, () {
      final task = _queue.then(
        (_) => _resolve(name, adult: adult, webdav: webdav),
      );
      _queue = task.then(
        (_) => Future<void>.delayed(const Duration(milliseconds: 120)),
        onError: (_) {},
      );
      // whenComplete 嘅 callback 唔可以 return Future：之前寫
      // `() => _inFlight.remove(key)`，remove 回傳嘅正正係呢個
      // future 本身，結果 future 自己等自己、永遠唔完成——
      // 查詢照行、快取照寫，但 widget 嘅 .then 永遠唔觸發，
      // 要重載先見到相。用 block body 令 callback 回 void。
      return task.whenComplete(() {
        _inFlight.remove(key);
      });
    });
  }

  Future<String?> _resolve(
    String name, {
    required bool adult,
    bool webdav = false,
  }) async {
    String? url;
    if (webdav) {
      // WebDAV 專用鏈：gfriends → TMDB（有 key 先行），兩邊都
      // 冇就 null（首字佔位）。ThePornDB／Wikipedia 唔行。
      url = await _gfriends(name);
      if (url == null) {
        final tmdbKey = store.tmdbApiKey;
        if (tmdbKey.isNotEmpty) url = await _tmdb(name, tmdbKey);
      }
    } else if (adult) {
      // 限制級鏈：gfriends → ThePornDB（有 token 先行）。
      // gfriends 每日自動更新、最新女優都有相，唔再行慢速
      // 後備（+213 刪除）。
      url = await _gfriends(name);
      // gfriends 搵唔到先查 JavDB（模組頭像維持 gfriends 優先，
      // 日本AV／女優頁本身用 JavDB 頭像，呢度只係後備）。
      url ??= await _javdb(name);
      final tpdbToken = store.theporndbToken;
      if (url == null && tpdbToken.isNotEmpty) {
        url = await _theporndb(name, tpdbToken);
      }
    } else {
      final tmdbKey = store.tmdbApiKey;
      if (tmdbKey.isNotEmpty) url = await _tmdb(name, tmdbKey);
      url ??= await _wikipedia(name);
    }
    // 快取寫入失敗唔好丟失已經查到嘅相（亦唔好令成個
    // task 出錯，連累佇列同 widget 嘅 future）。
    try {
      await store.cacheCastAvatar(name, url ?? '', webdav: webdav);
    } catch (_) {}
    return url;
  }

  /// JavDB 女優搜尋後備：逐個名變體查 actor search，結果
  /// 別名精確配對（逗號分隔別名逐個對，繁簡／日文漢字形
  /// 變體都試）先用其頭像；同名多人／配唔到回 null 唔估。
  /// 經單一佇列逐個行＋結果快取本機，唔會爆請求觸發限流。
  Future<String?> _javdb(String name) async {
    final variants = await _variants(name);
    final wanted = <String>{
      for (final variant in variants) ...[
        variant,
        zhCanonical(variant),
        toJapaneseKanji(variant),
      ],
    };
    for (final variant in variants.take(4)) {
      for (final base in const [
          'https://javdb.com',
          'https://javdb581.com',
          'https://javdb582.com',
        ]) {
        final uri = Uri.parse(
          '$base/search?q=${Uri.encodeQueryComponent(variant)}&f=actor',
        );
        final body = await _get(
          uri,
          headers: const {
            'Accept-Language': 'zh-TW,zh;q=0.9,ja;q=0.8',
            'Referer': 'https://javdb.com/',
          },
        );
        if (body == null || body.contains('/login')) continue;
        final avatar = parseJavdbActorAvatar(body, wanted);
        if (avatar != null) return avatar;
        // 呢個 base 有回應但配唔到：唔使再試鏡像，試下個變體。
        break;
      }
    }
    return null;
  }

  /// 解析 JavDB actor search 結果：每項含頭像 img 同別名
  /// title；別名同 [wanted] 精確配對先回頭像 URL。純函數
  /// 方便測試。
  static String? parseJavdbActorAvatar(String html, Set<String> wanted) {
    final itemPattern = RegExp(
      r'<a[^>]+href="/actors/[^"]+"[^>]*>(.*?)</a>',
      dotAll: true,
    );
    String? found;
    var matches = 0;
    for (final item in itemPattern.allMatches(html)) {
      final block = item.group(1) ?? '';
      final avatarMatch = RegExp(
        r'<img[^>]+src="(https://c0\.jdbstatic\.com/avatars/[^"]+)"',
      ).firstMatch(block);
      if (avatarMatch == null) continue;
      final titleMatch =
          RegExp(r'title="([^"]+)"').firstMatch(block) ??
          RegExp(r'<strong>([^<]+)</strong>').firstMatch(block);
      final names = (titleMatch?.group(1) ?? '')
          .split(RegExp(r'[,，、]'))
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty);
      final hit = names.any(
        (alias) =>
            wanted.contains(alias) ||
            wanted.contains(zhCanonical(alias)) ||
            wanted.contains(toJapaneseKanji(alias)),
      );
      if (!hit) continue;
      matches++;
      found = avatarMatch.group(1);
    }
    // 同名多人唔估：精確唯一先用。
    return matches == 1 ? found : null;
  }

  Future<String?> _get(Uri uri, {Map<String, String>? headers}) async {
    final client = HttpClient(context: appSecurityContext)
      ..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.getUrl(uri);
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Hopeapp/1.1 (cast avatar lookup)',
      );
      headers?.forEach(request.headers.set);
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      if (response.statusCode != 200) {
        await response.drain<void>().catchError((_) {});
        return null;
      }
      return await response.transform(utf8.decoder).join();
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  // ---- gfriends ----

  static const _gfriendsCdn =
      'https://cdn.jsdelivr.net/gh/xinxin8816/gfriends@master/';
  static const _gfriendsRaw =
      'https://raw.githubusercontent.com/gfriends/gfriends/master/';
  static const _gfriendsMaxAge = Duration(days: 7);

  /// gfriends 索引（演員名 → 頭像 URL），lazy 載入後常駐記憶體。
  Map<String, String>? _gfriendsIndex;
  Future<Map<String, String>?>? _gfriendsLoading;

  /// gfriends 女優頭像倉庫（github.com/gfriends/gfriends，免 key）：
  /// Filetree.json 將 Content/<廠牌>/<名>.jpg 對應到實際檔案
  /// （含多語別名 key，按質量升序，後者較佳）。索引 ~6.5MB，
  /// 下載後存本機檔案快取，7 日內唔重拉；過期先用舊索引答，
  /// 背景再更新，唔阻頭像顯示。
  Future<String?> _gfriends(String name) async {
    final index = await _loadGfriendsIndex();
    if (index == null || index.isEmpty) return null;
    for (final variant in await _variants(name)) {
      final url = index[variant];
      if (url != null) return url;
    }
    return null;
  }

  /// 名變體：原名及其去空格／去括號／繁→日新字體組合，
  /// 再加簡→繁（[zhCanonical]）及其組合。原名行先，保
  /// 持現有行為；繁體名嗰陣 canonical 同原名一樣，去重
  /// 後無多餘變體。
  ///
  /// 括號內容都係一個變體：MissAV 女優名係「中文名（日文名）」
  /// 格式（例：「瀬户环奈 (瀬戸環奈)」），括號入面嗰個日文名
  /// 先係 gfriends 用嘅 key；淨係剝走括號會搵唔到。
  ///
  /// [aliases] 傳入 AVDB 演員別名對照（中文名 → 日文名）
  /// 時，每個變體再查表：查到就將日文名（及其去空格／去
  /// 括號形）加入變體（例：椎名由奈 → 椎名ゆな；明里紬
  /// 經 keyword 查到 → 明里つむぎ）。查唔到對照嘅名
  /// （例：圓城瞳）唔會多出變體。
  static Iterable<String> nameVariants(
    String name, {
    Map<String, String>? aliases,
  }) sync* {
    final seen = <String>{};
    Iterable<String> withAlias(String value) sync* {
      if (value.isEmpty || !seen.add(value)) return;
      yield value;
      final alias = aliases?[value];
      if (alias == null || alias.isEmpty) return;
      for (final aliasVariant in [
        alias,
        alias.replaceAll(RegExp(r'\s+'), ''),
        alias.replaceAll(RegExp(r'[（(][^）)]*[）)]'), '').trim(),
      ]) {
        if (aliasVariant.isNotEmpty && seen.add(aliasVariant)) {
          yield aliasVariant;
        }
      }
    }

    for (final base in [name, zhCanonical(name)]) {
      for (final variant in [
        base,
        base.replaceAll(RegExp(r'\s+'), ''),
        base.replaceAll(RegExp(r'[（(][^）)]*[）)]'), '').trim(),
        toJapaneseKanji(base),
      ]) {
        yield* withAlias(variant);
        final inner = _bracketContent(variant);
        if (inner.isNotEmpty) {
          yield* withAlias(inner);
          yield* withAlias(inner.replaceAll(RegExp(r'\s+'), ''));
        }
      }
    }
  }

  /// 第一個括號入面嘅內容（例：「瀬户环奈 (瀬戸環奈)」→
  /// 「瀬戸環奈」）；冇括號回空字串。
  static String _bracketContent(String value) {
    final match = RegExp(r'[（(]([^）)]*)[）)]').firstMatch(value);
    if (match == null) return '';
    return (match.group(1) ?? '').trim();
  }

  /// 繁體→日文新字體常用字對照（只收人名常見嘅差異字）。
  static const _tcToJp = {
    '櫻': '桜',
    '澤': '沢',
    '國': '国',
    '龍': '竜',
    '廣': '広',
    '關': '関',
    '齋': '斎',
    '濱': '浜',
    '邊': '辺',
    '澀': '渋',
    '瀨': '瀬',
    '戶': '戸',
    '嶋': '島',
    '嵜': '崎',
    '鐵': '鉄',
    '鹽': '塩',
    '藝': '芸',
    '藥': '薬',
    '讓': '譲',
    '豐': '豊',
    '顏': '顔',
    '顯': '顕',
    '龜': '亀',
    '圓': '円',
    '萬': '万',
    '與': '与',
    '寫': '写',
    '畫': '画',
    '會': '会',
    '對': '対',
    '應': '応',
    '壓': '圧',
    '圍': '囲',
    '團': '団',
    '圖': '図',
    '聲': '声',
    '聽': '聴',
    '舊': '旧',
    '來': '来',
    '樂': '楽',
    '歲': '歳',
    '歷': '歴',
    '歸': '帰',
    '殘': '残',
    '氣': '気',
    '淨': '浄',
    '滿': '満',
    '灣': '湾',
    '燈': '灯',
    '燒': '焼',
    '營': '営',
    '爭': '争',
    '產': '産',
    '當': '当',
    '發': '発',
    '禮': '礼',
    '禪': '禅',
    '稻': '稲',
    '穗': '穂',
    '絲': '糸',
    '經': '経',
    '總': '総',
    '繪': '絵',
    '續': '続',
    '纖': '繊',
    '聯': '連',
    '腦': '脳',
    '莊': '荘',
    '處': '処',
    '號': '号',
    '裝': '装',
    '觀': '観',
    '觸': '触',
    '譯': '訳',
    '證': '証',
    '讀': '読',
    '變': '変',
    '輕': '軽',
    '輛': '両',
    '醫': '医',
    '釋': '釈',
    '錄': '録',
    '鑄': '鋳',
    '鑒': '鑑',
    '隨': '随',
    '險': '険',
    '隱': '隠',
    '雜': '雑',
    '雞': '鶏',
    '靜': '静',
    '髮': '髪',
    '鬥': '闘',
    '麥': '麦',
    '黃': '黄',
    '黑': '黒',
    '點': '点',
    '黨': '党',
    '齊': '斉',
    '齒': '歯',
    '齡': '齢',
    '頰': '頬',
    '驗': '験',
    '驅': '駆',
    '賣': '売',
    '賴': '頼',
    '贊': '賛',
    '竊': '窃',
    '獸': '獣',
    '盜': '盗',
    '犧': '犠',
    '舘': '館',
    '髙': '高',
    '淸': '清',
    '凉': '涼',
  };

  /// 繁體→日文新字體（櫻→桜、澤→沢、戶→戸…），公開俾
  /// JavBus 女優名對照做候選名。
  static String toJapaneseKanji(String name) {
    final buffer = StringBuffer();
    for (final rune in name.runes) {
      final char = String.fromCharCode(rune);
      buffer.write(_tcToJp[char] ?? char);
    }
    return buffer.toString();
  }

  /// AVDB 演員別名對照（中文名 → 日文名），bundle 嘅 compact JSON
  /// （assets/actor_alias.json）。來源：li-peifeng/Jav-Actors-Mapping
  /// actor-mapping.xml（28,001 條），只保留日文名同中文名唔同、
  /// 而且日文名喺 gfriends 索引入面搵到嘅 2,068 條（9,423 個
  /// key，~303KB）。lazy 載入後常駐記憶體；載唔到就當無對照，
  /// resolver 照常行（+211 嘅變體唔受影響）。
  Map<String, String>? _aliasMap;
  Future<Map<String, String>>? _aliasLoading;

  Future<Map<String, String>> _loadAliasMap() {
    final ready = _aliasMap;
    if (ready != null) return Future<Map<String, String>>.value(ready);
    return _aliasLoading ??= _readAliasMap().whenComplete(() {
      _aliasLoading = null;
    });
  }

  Future<Map<String, String>> _readAliasMap() async {
    try {
      final body = await rootBundle.loadString('assets/actor_alias.json');
      final json = jsonDecode(body);
      if (json is Map) {
        final map = <String, String>{};
        for (final entry in json.entries) {
          final value = entry.value;
          if (value is String && value.isNotEmpty) {
            map[entry.key.toString()] = value;
          }
        }
        _aliasMap = map;
        return map;
      }
    } catch (_) {}
    _aliasMap = const {};
    return const {};
  }

  /// 名變體（含別名對照）：查詢鏈嘅 instance 方法用。
  Future<List<String>> _variants(String name) async {
    return nameVariants(name, aliases: await _loadAliasMap()).toList();
  }

  /// 中文名 → 日文名候選（俾 JavBus 女優對照用）：AVDB 別名表
  /// 查到嘅日文名（例：椎名由奈 → 椎名ゆな、濑户环奈 →
  /// 瀬戸環奈），加 gfriends 索引入面同名條目嘅實際檔名
  /// （相用日文名登記嗰啲，檔名就係日文名）。查唔到回空，
  /// 唔估。gfriends 索引未載入又下載慢就跳過嗰部分，
  /// 唔阻撳頭像跳轉（別名表係 bundle asset，即時有）。
  Future<List<String>> japaneseNameCandidates(String name) async {
    final seen = <String>{};
    final out = <String>[];
    void add(String value) {
      final text = value.trim().replaceAll(RegExp(r'\s+'), '');
      if (text.isNotEmpty && seen.add(text)) out.add(text);
    }

    final aliases = await _loadAliasMap();
    for (final variant in nameVariants(name)) {
      final alias = aliases[variant];
      if (alias != null) add(alias);
    }
    final index = await _loadGfriendsIndex().timeout(
      const Duration(seconds: 6),
      onTimeout: () => null,
    );
    if (index != null && index.isNotEmpty) {
      for (final variant in nameVariants(name, aliases: aliases)) {
        final url = index[variant];
        if (url == null) continue;
        // URL 尾段係實際檔名（<日文名>.jpg），解碼後剝副檔名。
        final segment = Uri.decodeComponent(
          url.split('/').last.split('?').first,
        );
        final stem = segment.toLowerCase().endsWith('.jpg')
            ? segment.substring(0, segment.length - 4)
            : segment;
        add(stem.replaceAll(RegExp(r'[（(][^）)]*[）)]'), ''));
      }
    }
    return out;
  }

  Future<Map<String, String>?> _loadGfriendsIndex() {
    final ready = _gfriendsIndex;
    if (ready != null) return Future<Map<String, String>?>.value(ready);
    return _gfriendsLoading ??= _readGfriendsIndex().whenComplete(() {
      _gfriendsLoading = null;
    });
  }

  Future<Map<String, String>?> _readGfriendsIndex() async {
    File? cacheFile;
    try {
      final dir = await getApplicationSupportDirectory();
      cacheFile = File('${dir.path}/gfriends_filetree.json');
    } catch (_) {}
    String? body;
    var stale = true;
    if (cacheFile != null) {
      try {
        final stat = await cacheFile.stat();
        if (stat.type == FileSystemEntityType.file && stat.size > 0) {
          body = await cacheFile.readAsString();
          stale = DateTime.now().difference(stat.modified) > _gfriendsMaxAge;
        }
      } catch (_) {}
    }
    if (body == null) {
      body = await _fetchGfriendsTree();
      if (body != null && cacheFile != null) {
        try {
          await cacheFile.writeAsString(body);
        } catch (_) {}
      }
    } else if (stale) {
      // 有舊索引先答，背景更新唔阻顯示。
      unawaited(_refreshGfriendsTree(cacheFile));
    }
    if (body == null) return null;
    final index = _parseGfriendsTree(body);
    if (index != null) _gfriendsIndex = index;
    return index;
  }

  Future<void> _refreshGfriendsTree(File? cacheFile) async {
    final body = await _fetchGfriendsTree();
    if (body == null) return;
    final index = _parseGfriendsTree(body);
    if (index == null) return;
    _gfriendsIndex = index;
    if (cacheFile != null) {
      try {
        await cacheFile.writeAsString(body);
      } catch (_) {}
    }
  }

  Future<String?> _fetchGfriendsTree() async {
    for (final base in const [_gfriendsCdn, _gfriendsRaw]) {
      final body = await _get(Uri.parse('${base}Filetree.json'));
      if (body != null && body.contains('"Content"')) return body;
    }
    return null;
  }

  Map<String, String>? _parseGfriendsTree(String body) {
    try {
      final json = jsonDecode(body);
      if (json is! Map) return null;
      final content = json['Content'];
      if (content is! Map) return null;
      final index = <String, String>{};
      // Filetree 按質量升序排列，後寫入嘅覆蓋先前 = 用較佳嗰張。
      for (final company in content.entries) {
        final files = company.value;
        if (files is! Map) continue;
        for (final file in files.entries) {
          final key = file.key;
          final value = file.value;
          if (key is! String || value is! String) continue;
          if (!key.toLowerCase().endsWith('.jpg')) continue;
          final name = key.substring(0, key.length - 4);
          final queryAt = value.indexOf('?');
          final fileName = queryAt < 0 ? value : value.substring(0, queryAt);
          final query = queryAt < 0 ? '' : value.substring(queryAt);
          index[name] =
              '${_gfriendsCdn}Content/'
              '${Uri.encodeComponent('${company.key}')}/'
              '${Uri.encodeComponent(fileName)}$query';
        }
      }
      return index.isEmpty ? null : index;
    } catch (_) {
      return null;
    }
  }

  // ---- TMDB ----

  Future<String?> _tmdb(String name, String key) async {
    // TMDB 有兩種憑證：v3 API Key（短 hex，用 api_key query）
    // 同 v4 Read Access Token（JWT，eyJ 開頭，要用 Bearer
    // header）。用戶貼邊種都接受，唔好靜默失效。
    final isBearer = key.startsWith('eyJ');
    final variants = await _variants(name);
    for (final query in variants) {
      final uri = Uri.https('api.themoviedb.org', '/3/search/person', {
        if (!isBearer) 'api_key': key,
        'query': query,
        'language': 'zh-CN',
        'include_adult': 'false',
      });
      final body = await _get(
        uri,
        headers: isBearer
            ? {HttpHeaders.authorizationHeader: 'Bearer $key'}
            : null,
      );
      if (body == null) continue;
      try {
        final json = jsonDecode(body);
        if (json is! Map) continue;
        final results = json['results'];
        if (results is! List) continue;
        Map? exact;
        Map? firstWithPhoto;
        for (final row in results) {
          if (row is! Map) continue;
          final path = row['profile_path'];
          if (path is! String || path.isEmpty) continue;
          firstWithPhoto ??= row;
          // 對任何一個名變體（原名／日文寫法…）完全匹配先算數。
          if (variants.contains(row['name']) ||
              variants.contains(row['original_name'])) {
            exact = row;
            break;
          }
        }
        final pick = exact ?? firstWithPhoto;
        final path = pick?['profile_path'];
        if (path is String && path.isNotEmpty) {
          return 'https://image.tmdb.org/t/p/w185$path';
        }
      } catch (_) {}
    }
    return null;
  }

  // ---- ThePornDB ----

  Future<String?> _theporndb(String name, String token) async {
    final uri = Uri.https('api.theporndb.net', '/performers', {'q': name});
    final body = await _get(
      uri,
      headers: {HttpHeaders.authorizationHeader: 'Bearer $token'},
    );
    if (body == null) return null;
    try {
      final json = jsonDecode(body);
      if (json is! Map) return null;
      final data = json['data'];
      if (data is! List) return null;
      Map? exact;
      Map? first;
      for (final row in data) {
        if (row is! Map) continue;
        first ??= row;
        final rowName = row['name'];
        if (rowName is String && rowName.toLowerCase() == name.toLowerCase()) {
          exact = row;
          break;
        }
      }
      final pick = exact ?? first;
      if (pick == null) return null;
      for (final key in const ['face', 'image']) {
        final value = pick[key];
        if (value is String && value.isNotEmpty) return value;
      }
      final posters = pick['posters'];
      if (posters is List) {
        for (final poster in posters) {
          if (poster is Map) {
            final url = poster['url'];
            if (url is String && url.isNotEmpty) return url;
          } else if (poster is String && poster.isNotEmpty) {
            return poster;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  // ---- Wikipedia ----

  Future<String?> _wikipedia(String name) async {
    // zh 覆蓋中/日/韓演員最廣；ja 對日本演員（要用日文寫法）、
    // ko 對韓國演員（韓文名由搜尋跳轉）、en 兜底。
    final variants = await _variants(name);
    for (final lang in const ['zh', 'ja', 'ko', 'en']) {
      for (final variant in variants) {
        final direct = await _wikiSummary(lang, variant);
        if (direct != null) return direct;
      }
      final searched = await _wikiSearch(lang, name);
      if (searched != null) return searched;
    }
    return null;
  }

  Future<String?> _wikiSummary(String lang, String title) async {
    // 用 Uri.parse 而唔用 Uri.https：Uri.https 會將 path 再編碼一次，
    // encodeComponent 出嚟嘅 %XX 會變 %25XX（double-encoding），
    // 中日韓標題全部 404。Uri.parse 唔會重編碼。
    final uri = Uri.parse(
      'https://$lang.wikipedia.org/api/rest_v1/page/summary/${Uri.encodeComponent(title)}',
    );
    final body = await _get(uri);
    if (body == null) return null;
    try {
      final json = jsonDecode(body);
      if (json is! Map) return null;
      if (json['type'] == 'disambiguation') return null;
      final thumbnail = json['thumbnail'];
      if (thumbnail is Map) {
        final source = thumbnail['source'];
        if (source is String && source.isNotEmpty) return source;
      }
      final original = json['originalimage'];
      if (original is Map) {
        final source = original['source'];
        if (source is String && source.isNotEmpty) return source;
      }
    } catch (_) {}
    return null;
  }

  Future<String?> _wikiSearch(String lang, String name) async {
    final uri = Uri.https('$lang.wikipedia.org', '/w/api.php', {
      'action': 'query',
      'list': 'search',
      'srsearch': name,
      'srlimit': '3',
      'format': 'json',
    });
    final body = await _get(uri);
    if (body == null) return null;
    try {
      final json = jsonDecode(body);
      if (json is! Map) return null;
      final query = json['query'];
      if (query is! Map) return null;
      final search = query['search'];
      if (search is! List) return null;
      for (final row in search) {
        if (row is! Map) continue;
        final title = row['title'];
        if (title is! String || title.isEmpty) continue;
        final url = await _wikiSummary(lang, title);
        if (url != null) return url;
      }
    } catch (_) {}
    return null;
  }
}

CastAvatarResolver? _sharedResolver;

/// 全 app 共用一個 resolver（單一 LocalStore）。
CastAvatarResolver castAvatarResolver(LocalStore store) {
  final current = _sharedResolver;
  if (current != null && identical(current.store, store)) return current;
  return _sharedResolver = CastAvatarResolver(store);
}

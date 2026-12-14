import 'models.dart';
import 'zh_script.dart';

/// 日本AV（JavBus 內建源）純邏輯：番號配對、詳情 refs 解析、
/// 可見門檻、底部欄收納、女優追蹤記錄與新作 diff、演員名變體。
/// 唔依賴 Flutter，方便單元測試；UI 在 lib/ui/javbus/。

const javbusSourceId = 'javbus';

/// 番號列表 filter 分類。實測 2026-12-14：全部/有碼 JavDB 公開，
/// 無碼 JavDB 要登入行 JavBus 後備，FC2 兩邊都冇公開列表
/// （JavDB 登入牆、JavBus 無 FC2 目錄），UI chip 停用。
enum JavbusListKind { censored, uncensored, fc2 }

/// 排序：發布日期（JavDB vft=1&vst=1）／熱播（公開排行榜
/// daily，熱播頁本身要登入）。含字幕 vft=2 同熱播唔可組合，
/// 無碼（JavBus 後備）唔支援含字幕/熱播。
enum JavbusSort { releaseDate, hot }

bool javbusFilterSupported(JavbusListKind kind) =>
    kind == JavbusListKind.censored;

/// 排行榜分類（JavDB）：只有有碼日榜公開，熱播/TOP250 要登入、
/// 無碼/FC2 榜回 403，UI chip 停用唔俾撳入死路。
const javbusRankCensoredCategory = 'rank:censored';

/// 組 catalog category 字串俾核心 JS：`censored`、`censored|sub`、
/// `censored|hot`、`uncensored`。唔支援嘅組合自動跌返基本分類，
/// 唔俾用戶揀到死路（UI 亦會停用嗰啲 chip）。
String javbusCatalogCategory(
  JavbusListKind kind, {
  JavbusSort sort = JavbusSort.releaseDate,
  bool subtitles = false,
}) {
  final base = kind.name;
  if (!javbusFilterSupported(kind)) return base;
  if (sort == JavbusSort.hot) return '$base|hot';
  if (subtitles) return '$base|sub';
  return base;
}

/// 日本AV可見門檻：只贊助（試用唔計）而且唔係綠色模式。
bool javbusVisible({required bool sponsored, required bool showAdultContent}) =>
    sponsored && showAdultContent;

/// 舊伺服器 entitlements 冇 sponsored 欄位時嘅 fallback：
/// 有成人權益而且唔喺試用期內，當係贊助。
bool sponsoredFallback({
  required bool adultUnlocked,
  required bool trialActive,
}) => adultUnlocked && !trialActive;

// ---- 底部欄收納 ----

/// 可收納嘅底部 tab（發現／我的固定唔收納）。
enum StowableTab { maccms, live, follow, javbus }

/// settings key（全域 settings，自動同步）。
String stowSettingKey(StowableTab tab) => switch (tab) {
  StowableTab.maccms => 'tabBarMaccms',
  StowableTab.live => 'tabBarLive',
  StowableTab.follow => 'tabBarFollow',
  StowableTab.javbus => 'tabBarJavbus',
};

/// 某 tab 係咪應該出現喺底部欄：本身可用（available）而且
/// 未被用戶收納（showInBar，預設 true）。
bool tabInBar({required bool available, required bool showInBar}) =>
    available && showInBar;

/// 某 tab 係咪應該喺「我的」頁出收納入口行：本身可用但被收納。
bool tabStowedEntry({required bool available, required bool showInBar}) =>
    available && !showInBar;

// ---- 番號配對（⇄ 跨模組同番號）----

/// 番號正規化：全形轉半形、去 dash／空格／底線／點、轉大寫。
/// ABC-123 ≡ ABC123 ≡ abc_123。
String normalizeCode(String code) {
  final buffer = StringBuffer();
  for (var i = 0; i < code.length; i++) {
    var unit = code.codeUnitAt(i);
    if (unit == 0x3000) unit = 0x20;
    if (unit >= 0xFF01 && unit <= 0xFF5E) unit -= 0xFEE0;
    final char = String.fromCharCode(unit);
    if (char == '-' ||
        char == '_' ||
        char == ' ' ||
        char == '.' ||
        char == '・' ||
        char == '·') {
      continue;
    }
    buffer.write(char);
  }
  return buffer.toString().toUpperCase();
}

/// [text] 入面係咪含正規化後嘅 [code]（番號前後唔可以黐住
/// 其他字母數字，避免 ABC-1234 誤配 ABC-123）。
bool textContainsCode(String text, String code) {
  final target = normalizeCode(code);
  if (target.isEmpty) return false;
  final haystack = normalizeCode(text);
  var from = 0;
  while (true) {
    final at = haystack.indexOf(target, from);
    if (at < 0) return false;
    final before = at == 0 ? '' : haystack[at - 1];
    final end = at + target.length;
    final after = end >= haystack.length ? '' : haystack[end];
    bool alnum(String c) => c.isNotEmpty && RegExp(r'[A-Z0-9]').hasMatch(c);
    if (!alnum(before) && !alnum(after)) return true;
    from = at + 1;
  }
}

/// 搜尋結果係咪嚴格配對番號：標題、badge、badges 或 remark
/// 含正規化番號先算。
bool dramaMatchesCode(Drama drama, String code) =>
    textContainsCode(drama.title, code) ||
    textContainsCode(drama.badge, code) ||
    textContainsCode(drama.remark, code) ||
    drama.badges.any((badge) => textContainsCode(badge, code));

/// 版本標籤顯示：模組 badges（中文字幕／無碼流出等）原樣，
/// 冇 badge 顯示「原版」。回傳未轉繁簡嘅原文，UI 用 zhContent。
List<String> versionBadgeLabels(Drama drama) {
  final labels = [
    for (final badge in drama.badges)
      if (badge.trim().isNotEmpty) badge.trim(),
  ];
  return labels.isEmpty ? const ['原版'] : labels;
}

// ---- 詳情 refs / description 解析 ----

/// detail tags 編碼嘅一個參照：'genre|id|名' 等。
class JavbusRef {
  const JavbusRef({required this.kind, required this.id, required this.name});
  final String kind;
  final String id;
  final String name;

  /// catalogPage category；id 空（無連結）回 null，唔可撳。
  String? get category => id.isEmpty ? null : '$kind:$id';
}

JavbusRef? parseJavbusRef(String tag) {
  final parts = tag.split('|');
  if (parts.length < 3) return null;
  final kind = parts[0].trim();
  const kinds = {
    'genre',
    'studio',
    'label',
    'series',
    'director',
    'uncensored-genre',
    'uncensored-studio',
    'uncensored-label',
    'uncensored-series',
    'uncensored-director',
  };
  if (!kinds.contains(kind)) return null;
  final name = parts.sublist(2).join('|').trim();
  if (name.isEmpty) return null;
  return JavbusRef(kind: kind, id: parts[1].trim(), name: name);
}

List<JavbusRef> javbusRefs(List<String> tags) => [
  for (final tag in tags) ?parseJavbusRef(tag),
];

/// description 多行 '欄位: 值' 解析（保持次序）。
List<({String label, String value})> parseJavbusDescription(
  String description,
) {
  final rows = <({String label, String value})>[];
  for (final line in description.split('\n')) {
    final text = line.trim();
    if (text.isEmpty) continue;
    final at = text.indexOf(':');
    final fullAt = text.indexOf('：');
    final cut = at < 0 ? fullAt : (fullAt < 0 || at < fullAt ? at : fullAt);
    if (cut <= 0) {
      rows.add((label: '', value: text));
    } else {
      rows.add((
        label: text.substring(0, cut).trim(),
        value: text.substring(cut + 1).trim(),
      ));
    }
  }
  return rows;
}

/// 女優簡介緊湊排版：description 逐行「欄位: 值」配成兩欄行。
/// 已知欄位固定配對（生日／年齡、身高／罩杯、三圍一行、
/// 出生地／愛好，繁簡標籤都認）；其餘欄位保持原次序兩兩並排，
/// 值太長或者無標籤嘅獨佔一行。回傳每行 1–2 個欄位。
List<List<({String label, String value})>> actressBioRows(String description) {
  final fields = parseJavbusDescription(description);
  final used = List.filled(fields.length, false);
  int find(List<String> labels) {
    for (var i = 0; i < fields.length; i++) {
      if (!used[i] && labels.contains(fields[i].label.trim())) return i;
    }
    return -1;
  }

  final rows = <List<({String label, String value})>>[];
  const pairs = [
    (['生日'], ['年齡', '年龄']),
    (['身高'], ['罩杯']),
    (['三圍', '三围'], <String>[]),
    (['出生地'], ['愛好', '爱好']),
  ];
  for (final (leftLabels, rightLabels) in pairs) {
    final left = find(leftLabels);
    final right = rightLabels.isEmpty ? -1 : find(rightLabels);
    if (left < 0 && right < 0) continue;
    final row = <({String label, String value})>[];
    if (left >= 0) {
      used[left] = true;
      row.add(fields[left]);
    }
    if (right >= 0) {
      used[right] = true;
      row.add(fields[right]);
    }
    rows.add(row);
  }
  var pending = -1;
  void flush() {
    if (pending >= 0) {
      rows.add([fields[pending]]);
      pending = -1;
    }
  }

  for (var i = 0; i < fields.length; i++) {
    if (used[i]) continue;
    final field = fields[i];
    if (field.label.isEmpty || field.value.length > 14) {
      flush();
      rows.add([field]);
    } else if (pending < 0) {
      pending = i;
    } else {
      rows.add([fields[pending], field]);
      pending = -1;
    }
  }
  flush();
  return rows;
}

// ---- 女優追蹤 ----

/// 一位追蹤中女優：id（starId）、名、頭像、已知作品 slug 集合
/// （新作 diff 基準）、未睇新作 slug 集合、最後檢查時間。
class ActressFollow {
  const ActressFollow({
    required this.id,
    required this.name,
    this.avatar = '',
    this.knownSlugs = const {},
    this.newSlugs = const {},
    this.checkedAtMs = 0,
    this.baselineDone = false,
  });

  final String id;
  final String name;
  final String avatar;
  final Set<String> knownSlugs;
  final Set<String> newSlugs;
  final int checkedAtMs;

  /// 首次基準建好未：未建好之前唔通知新作。
  final bool baselineDone;

  bool get hasNew => newSlugs.isNotEmpty;

  ActressFollow copyWith({
    String? name,
    String? avatar,
    Set<String>? knownSlugs,
    Set<String>? newSlugs,
    int? checkedAtMs,
    bool? baselineDone,
  }) => ActressFollow(
    id: id,
    name: name ?? this.name,
    avatar: avatar ?? this.avatar,
    knownSlugs: knownSlugs ?? this.knownSlugs,
    newSlugs: newSlugs ?? this.newSlugs,
    checkedAtMs: checkedAtMs ?? this.checkedAtMs,
    baselineDone: baselineDone ?? this.baselineDone,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'avatar': avatar,
    'known': knownSlugs.toList(),
    'new': newSlugs.toList(),
    'checkedAtMs': checkedAtMs,
    'baselineDone': baselineDone,
  };

  static ActressFollow? fromJson(Object? value) {
    if (value is! Map) return null;
    final id = (value['id'] as String? ?? '').trim();
    if (id.isEmpty) return null;
    Set<String> slugs(Object? raw) => {
      for (final row in raw as List? ?? const [])
        if (row is String && row.isNotEmpty) row,
    };
    return ActressFollow(
      id: id,
      name: (value['name'] as String? ?? '').trim(),
      avatar: (value['avatar'] as String? ?? '').trim(),
      knownSlugs: slugs(value['known']),
      newSlugs: slugs(value['new']),
      checkedAtMs: (value['checkedAtMs'] as num?)?.toInt() ?? 0,
      baselineDone: value['baselineDone'] == true,
    );
  }
}

/// 新作 diff：[currentSlugs] 係今次查到嘅作品 slug（第一頁）。
/// 首次（未建基準）：全部當已知、唔標新作。之後：唔喺已知
/// 集合嘅 slug 標新作並併入已知；已標新作未睇嘅保留。
ActressFollow applyActressCheck(
  ActressFollow follow,
  Iterable<String> currentSlugs, {
  required int nowMs,
}) {
  final current = currentSlugs.where((slug) => slug.isNotEmpty).toSet();
  if (!follow.baselineDone) {
    return follow.copyWith(
      knownSlugs: {...follow.knownSlugs, ...current},
      checkedAtMs: nowMs,
      baselineDone: true,
    );
  }
  final fresh = current.difference(follow.knownSlugs);
  return follow.copyWith(
    knownSlugs: {...follow.knownSlugs, ...current},
    newSlugs: {...follow.newSlugs, ...fresh},
    checkedAtMs: nowMs,
  );
}

/// 睇過女優詳情：清走未睇新作提示（已知集合保留）。
ActressFollow markActressSeen(ActressFollow follow) =>
    follow.newSlugs.isEmpty ? follow : follow.copyWith(newSlugs: const {});

/// 追蹤清單排序：有新作排前，其餘按名。
List<ActressFollow> sortedActressFollows(List<ActressFollow> follows) {
  final list = [...follows];
  list.sort((a, b) {
    if (a.hasNew != b.hasNew) return a.hasNew ? -1 : 1;
    return a.name.compareTo(b.name);
  });
  return list;
}

int actressNewCount(List<ActressFollow> follows) =>
    follows.where((follow) => follow.hasNew).length;

// ---- 演員名變體（模組詳情點頭像對 JavBus）----

const _variantChars = <String, List<String>>{
  '亜': ['亞', '亚'],
  '亞': ['亜', '亚'],
  '亚': ['亞', '亜'],
  '沢': ['澤', '泽'],
  '澤': ['沢', '泽'],
  '泽': ['澤', '沢'],
  '浜': ['濱', '滨'],
  '濱': ['浜', '滨'],
  '滨': ['濱', '浜'],
  '斉': ['齊', '齐'],
  '齊': ['斉', '齐'],
  '齐': ['齊', '斉'],
  '恵': ['惠'],
  '惠': ['恵'],
  '絵': ['繪', '绘'],
  '繪': ['絵', '绘'],
  '绘': ['繪', '絵'],
  '桜': ['櫻', '樱'],
  '櫻': ['桜', '樱'],
  '樱': ['櫻', '桜'],
  '凛': ['凜'],
  '凜': ['凛'],
  '遥': ['遙'],
  '遙': ['遥'],
  '咲': ['笑'],
  '真': ['眞'],
  '眞': ['真'],
  '緒': ['绪'],
  '绪': ['緒'],
  '綾': ['绫'],
  '绫': ['綾'],
  '鈴': ['铃'],
  '铃': ['鈴'],
  '愛': ['爱'],
  '爱': ['愛'],
  '優': ['优'],
  '优': ['優'],
  '麗': ['丽'],
  '丽': ['麗'],
  '蘭': ['兰'],
  '兰': ['蘭'],
  '華': ['华'],
  '华': ['華'],
  '夢': ['梦'],
  '梦': ['夢'],
  '島': ['岛'],
  '岛': ['島'],
  '崎': ['﨑'],
  '﨑': ['崎'],
  '国': ['國'],
  '國': ['国'],
  '戸': ['戶', '户'],
  '戶': ['戸', '户'],
  '户': ['戸', '戶'],
  '瀬': ['瀨', '濑'],
  '瀨': ['瀬', '濑'],
  '濑': ['瀬', '瀨'],
  '斎': ['齋', '斋'],
  '齋': ['斎', '斋'],
  '斋': ['斎', '齋'],
  '辺': ['邊', '边'],
  '邊': ['辺', '边'],
  '边': ['辺', '邊'],
  '広': ['廣', '广'],
  '廣': ['広', '广'],
  '广': ['広', '廣'],
  '関': ['關', '关'],
  '關': ['関', '关'],
  '关': ['関', '關'],
  '竜': ['龍', '龙'],
  '龍': ['竜', '龙'],
  '龙': ['竜', '龍'],
  '渋': ['澀', '涩'],
  '澀': ['渋', '涩'],
  '涩': ['渋', '澀'],
  '嶋': ['島', '岛'],
  '嵜': ['崎'],
  '鉄': ['鐵', '铁'],
  '鐵': ['鉄', '铁'],
  '铁': ['鉄', '鐵'],
  '塩': ['鹽', '盐'],
  '鹽': ['塩', '盐'],
  '盐': ['塩', '鹽'],
  '芸': ['藝', '艺'],
  '藝': ['芸', '艺'],
  '艺': ['芸', '藝'],
  '顔': ['顏', '颜'],
  '顏': ['顔', '颜'],
  '颜': ['顔', '顏'],
  '顕': ['顯', '显'],
  '顯': ['顕', '显'],
  '显': ['顕', '顯'],
  '亀': ['龜', '龟'],
  '龜': ['亀', '龟'],
  '龟': ['亀', '龜'],
  '円': ['圓', '圆'],
  '圓': ['円', '圆'],
  '圆': ['円', '圓'],
  '万': ['萬'],
  '萬': ['万'],
  '写': ['寫'],
  '寫': ['写'],
  '画': ['畫'],
  '畫': ['画'],
  '会': ['會'],
  '會': ['会'],
  '対': ['對', '对'],
  '對': ['対', '对'],
  '对': ['対', '對'],
  '応': ['應', '应'],
  '應': ['応', '应'],
  '应': ['応', '應'],
  '圧': ['壓', '压'],
  '壓': ['圧', '压'],
  '压': ['圧', '壓'],
  '囲': ['圍', '围'],
  '圍': ['囲', '围'],
  '围': ['囲', '圍'],
  '団': ['團', '团'],
  '團': ['団', '团'],
  '团': ['団', '團'],
  '図': ['圖', '图'],
  '圖': ['図', '图'],
  '图': ['図', '圖'],
  '声': ['聲'],
  '聲': ['声'],
  '旧': ['舊'],
  '舊': ['旧'],
  '楽': ['樂', '乐'],
  '樂': ['楽', '乐'],
  '乐': ['楽', '樂'],
  '歳': ['歲', '岁'],
  '歲': ['歳', '岁'],
  '岁': ['歳', '歲'],
  '気': ['氣', '气'],
  '氣': ['気', '气'],
  '气': ['気', '氣'],
  '浄': ['淨', '净'],
  '淨': ['浄', '净'],
  '净': ['浄', '淨'],
  '満': ['滿', '满'],
  '滿': ['満', '满'],
  '满': ['満', '滿'],
  '湾': ['灣'],
  '灣': ['湾'],
  '営': ['營', '营'],
  '營': ['営', '营'],
  '营': ['営', '營'],
  '争': ['爭'],
  '爭': ['争'],
  '産': ['產', '产'],
  '產': ['産', '产'],
  '产': ['産', '產'],
  '当': ['當'],
  '當': ['当'],
  '発': ['發', '发'],
  '發': ['発', '发'],
  '发': ['発', '發'],
  '礼': ['禮'],
  '禮': ['礼'],
  '稲': ['稻'],
  '稻': ['稲'],
  '穂': ['穗'],
  '穗': ['穂'],
  '糸': ['絲', '丝'],
  '絲': ['糸', '丝'],
  '丝': ['糸', '絲'],
  '経': ['經', '经'],
  '經': ['経', '经'],
  '经': ['経', '經'],
  '総': ['總', '总'],
  '總': ['総', '总'],
  '总': ['総', '總'],
  '続': ['續', '续'],
  '續': ['続', '续'],
  '续': ['続', '續'],
  '脳': ['腦', '脑'],
  '腦': ['脳', '脑'],
  '脑': ['脳', '腦'],
  '荘': ['莊', '庄'],
  '莊': ['荘', '庄'],
  '庄': ['荘', '莊'],
  '処': ['處', '处'],
  '處': ['処', '处'],
  '处': ['処', '處'],
  '号': ['號'],
  '號': ['号'],
  '装': ['裝'],
  '裝': ['装'],
  '観': ['觀', '观'],
  '觀': ['観', '观'],
  '观': ['観', '觀'],
  '触': ['觸'],
  '觸': ['触'],
  '訳': ['譯', '译'],
  '譯': ['訳', '译'],
  '译': ['訳', '譯'],
  '証': ['證', '证'],
  '證': ['証', '证'],
  '证': ['証', '證'],
  '読': ['讀', '读'],
  '讀': ['読', '读'],
  '读': ['読', '讀'],
  '変': ['變', '变'],
  '變': ['変', '变'],
  '变': ['変', '變'],
  '軽': ['輕', '轻'],
  '輕': ['軽', '轻'],
  '轻': ['軽', '輕'],
  '両': ['輛', '两'],
  '輛': ['両', '两'],
  '两': ['両', '輛'],
  '医': ['醫'],
  '醫': ['医'],
  '釈': ['釋', '释'],
  '釋': ['釈', '释'],
  '释': ['釈', '釋'],
  '録': ['錄', '录'],
  '錄': ['録', '录'],
  '录': ['録', '錄'],
  '随': ['隨'],
  '隨': ['随'],
  '険': ['險', '险'],
  '險': ['険', '险'],
  '险': ['険', '險'],
  '隠': ['隱', '隐'],
  '隱': ['隠', '隐'],
  '隐': ['隠', '隱'],
  '雑': ['雜', '杂'],
  '雜': ['雑', '杂'],
  '杂': ['雑', '雜'],
  '静': ['靜'],
  '靜': ['静'],
  '髪': ['髮'],
  '髮': ['髪'],
  '麦': ['麥'],
  '麥': ['麦'],
  '黄': ['黃'],
  '黃': ['黄'],
  '黒': ['黑'],
  '黑': ['黒'],
  '点': ['點'],
  '點': ['点'],
  '齢': ['齡', '龄'],
  '齡': ['齢', '龄'],
  '龄': ['齢', '齡'],
  '頬': ['頰'],
  '頰': ['頬'],
  '駆': ['驅', '驱'],
  '驅': ['駆', '驱'],
  '驱': ['駆', '驅'],
  '売': ['賣', '卖'],
  '賣': ['売', '卖'],
  '卖': ['売', '賣'],
  '頼': ['賴', '赖'],
  '賴': ['頼', '赖'],
  '赖': ['頼', '賴'],
  '賛': ['贊', '赞'],
  '贊': ['賛', '赞'],
  '赞': ['賛', '贊'],
  '獣': ['獸', '兽'],
  '獸': ['獣', '兽'],
  '兽': ['獣', '獸'],
  '盗': ['盜'],
  '盜': ['盗'],
  '館': ['舘'],
  '舘': ['館'],
  '高': ['髙'],
  '髙': ['高'],
  '清': ['淸'],
  '淸': ['清'],
  '涼': ['凉'],
  '凉': ['涼'],
  '笑': ['咲'],
};

/// 演員名搜尋變體（去重、保持次序）：原文、繁體化、簡體化，
/// 再逐字換常見異體字（每次只換一個位置）。
List<String> actressNameVariants(String name) {
  final base = name.trim().replaceAll(RegExp(r'\s+'), '');
  if (base.isEmpty) return const [];
  final seen = <String>{};
  final out = <String>[];
  void add(String value) {
    final text = value.trim();
    if (text.isNotEmpty && seen.add(text)) out.add(text);
  }

  add(name.trim());
  add(base);
  add(zhCanonical(base));
  add(zhSimplified(base));
  final seeds = [...out];
  for (final seed in seeds) {
    for (var i = 0; i < seed.length; i++) {
      final variants = _variantChars[seed[i]];
      if (variants == null) continue;
      for (final variant in variants) {
        add(seed.replaceRange(i, i + 1, variant));
      }
    }
  }
  return out;
}

/// 名字精確配對（去空格、繁簡統一後相同）。
bool actressNameMatches(String candidate, String name) {
  String norm(String text) =>
      zhCanonical(text).replaceAll(RegExp(r'\s+'), '').trim();
  return norm(candidate) == norm(name) && norm(name).isNotEmpty;
}

/// [markActressSeen] 別名（LocalStore 同名方法入面避免遮蔽）。
ActressFollow markActressSeenFollow(ActressFollow follow) =>
    markActressSeen(follow);

/// 模組演員名 → JavBus 女優搜尋候選名（優先序，去空格去重）：
/// MissAV 等模組返中文名（多數係日文漢字名嘅簡體／繁體形，
/// 有時係「中文名（日文名）」格式），JavBus 女優庫係日文名。
/// 順序：括號內日文名 → [extra]（AVDB 別名表／gfriends 檔名／
/// 繁→日漢字形，由呼叫方經 CastAvatarResolver 提供）→
/// 繁體化 → 原文（去括號）→ 簡體化 → 異體字逐字變體。
List<String> actressSearchNames(
  String name, {
  Iterable<String> extra = const [],
}) {
  final raw = name.trim();
  if (raw.isEmpty) return const [];
  final bracket = RegExp(r'[（(]([^）)]*)[）)]').firstMatch(raw);
  final inner = (bracket?.group(1) ?? '').replaceAll(RegExp(r'\s+'), '');
  final base = raw
      .replaceAll(RegExp(r'[（(][^）)]*[）)]'), '')
      .replaceAll(RegExp(r'\s+'), '');
  final seen = <String>{};
  final out = <String>[];
  void add(String value) {
    final text = value.trim().replaceAll(RegExp(r'\s+'), '');
    if (text.isNotEmpty && seen.add(text)) out.add(text);
  }

  add(inner);
  for (final value in extra) {
    add(value);
  }
  add(zhCanonical(base));
  add(base);
  add(zhSimplified(base));
  // 異體字逐字變體（日文新字體／繁／簡互換），種子用上面
  // 已經排好嘅候選，唔好用帶括號原文。
  final seeds = [...out];
  for (final seed in seeds) {
    for (var i = 0; i < seed.length; i++) {
      final variants = _variantChars[seed[i]];
      if (variants == null) continue;
      for (final variant in variants) {
        add(seed.replaceRange(i, i + 1, variant));
      }
    }
  }
  return out;
}

/// JavBus 女優名係咪同候選名精確對上：去空格逐字相同，或者
/// 繁簡統一後相同（彩月七緒 ≡ 彩月七绪）。唔做模糊配對，
/// 搜尋結果入面嘅近似名唔算。
bool actressTitleMatches(String title, Iterable<String> candidates) {
  final text = title.trim().replaceAll(RegExp(r'\s+'), '');
  if (text.isEmpty) return false;
  for (final candidate in candidates) {
    if (text == candidate.replaceAll(RegExp(r'\s+'), '')) return true;
    if (actressNameMatches(text, candidate)) return true;
  }
  return false;
}

/// searchstar 結果入面精確對上候選名嘅女優（按 id 去重）。
/// 呼叫方規則：啱啱 1 個先跳女優頁；0 個試下一個候選名；
/// 多過 1 個（同名多人）唔跳，跌返舊行為。
List<Drama> javbusActressMatches(
  Iterable<Drama> items,
  Iterable<String> candidates,
) {
  final byId = <String, Drama>{};
  for (final item in items) {
    if (!actressTitleMatches(item.title, candidates)) continue;
    final id = item.sourceId.startsWith('actress:')
        ? item.sourceId.substring('actress:'.length)
        : item.id;
    if (id.isNotEmpty) byId[id] = item;
  }
  return byId.values.toList();
}

/// 追劇頁女優格搜尋過濾：名包含關鍵字（繁簡統一後比對，
/// 日文名照原文包含）。空關鍵字全部顯示。
bool actressFollowMatches(String name, String query) {
  final text = query.trim().replaceAll(RegExp(r'\s+'), '');
  if (text.isEmpty) return true;
  final target = name.replaceAll(RegExp(r'\s+'), '');
  return target.contains(text) ||
      zhCanonical(target).contains(zhCanonical(text)) ||
      zhSimplified(target).contains(zhSimplified(text));
}

/// 日本AV搜尋預設 tab：0 番號、1 女優。純英數／dash（番號或
/// 前綴，例 abw-001、ABW）去番號；含漢字／假名（女優名）去女優。
int javbusSearchTabFor(String query) {
  final text = query.trim();
  if (text.isEmpty) return 0;
  return RegExp(r'^[A-Za-z0-9\-_ ]+$').hasMatch(text) ? 0 : 1;
}

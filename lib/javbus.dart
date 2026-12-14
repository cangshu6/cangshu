import 'models.dart';
import 'zh_script.dart';

/// 日本AV（JavBus 內建源）純邏輯：番號配對、詳情 refs 解析、
/// 可見門檻、底部欄收納、女優追蹤記錄與新作 diff、演員名變體。
/// 唔依賴 Flutter，方便單元測試；UI 在 lib/ui/javbus/。

const javbusSourceId = 'javbus';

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
  for (final tag in tags)
    ?parseJavbusRef(tag),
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

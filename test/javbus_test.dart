import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/javbus.dart';
import 'package:duanju_app/app_update.dart';
import 'package:duanju_app/cast_avatar.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/module_errors.dart';

Drama drama({
  String title = '',
  String badge = '',
  List<String> badges = const [],
  String remark = '',
  String category = '',
  String sourceId = '',
}) => Drama(
  id: 'x',
  source: 's',
  title: title,
  badge: badge,
  badges: badges,
  remark: remark,
  category: category,
  sourceId: sourceId,
);

void main() {
  group('番號配對', () {
    test('ABC-123 ≡ ABC123 ≡ abc_123', () {
      expect(normalizeCode('ABC-123'), 'ABC123');
      expect(normalizeCode('abc_123'), 'ABC123');
      expect(normalizeCode('ＡＢＣ １２３'), 'ABC123');
    });
    test('標題含番號先配，黐住其他字母數字唔配', () {
      expect(dramaMatchesCode(drama(title: 'ABC-123 标题'), 'ABC123'), isTrue);
      expect(
        dramaMatchesCode(drama(title: '[ABC123] 中文字幕'), 'ABC-123'),
        isTrue,
      );
      expect(dramaMatchesCode(drama(title: 'ABC-1234'), 'ABC-123'), isFalse);
      expect(dramaMatchesCode(drama(title: 'XABC-123'), 'ABC-123'), isFalse);
      expect(dramaMatchesCode(drama(title: '无关标题'), 'ABC-123'), isFalse);
    });
    test('badges／remark 配對', () {
      expect(dramaMatchesCode(drama(badges: ['ABC-123']), 'abc123'), isTrue);
      expect(dramaMatchesCode(drama(remark: 'ABC-123'), 'ABC123'), isTrue);
    });
    test('版本標籤：冇 badge 顯示原版', () {
      expect(versionBadgeLabels(drama()), ['原版']);
      expect(versionBadgeLabels(drama(badges: ['中文字幕'])), ['中文字幕']);
    });
    test('版本標籤：按標題字眼判（ABP-013 式）', () {
      expect(
        versionBadgeLabels(drama(title: 'ABP-013 无码破解版')),
        contains('无码破解'),
      );
      expect(
        versionBadgeLabels(drama(title: 'ABP-013 去码流出')),
        containsAll(['去码', '无码流出']),
      );
      expect(
        versionBadgeLabels(drama(title: '[ABP-013] 中文字幕 高清')),
        containsAll(['中文字幕', '高清']),
      );
      expect(versionBadgeLabels(drama(title: 'ABP-013 普通标题')), ['原版']);
      // badges 只寫原版但標題判到版本：以判到嘅為準，唔俾原版蓋過。
      expect(
        versionBadgeLabels(drama(title: 'ABP-013 无码破解', badges: ['原版'])),
        ['无码破解'],
      );
      // 單字破解係劇情字眼唔當版本；版本語境先算。
      expect(
        versionBadgeLabels(drama(title: 'TUE-163 强暴犯人破解自动上锁')),
        ['原版'],
      );
      expect(
        versionBadgeLabels(drama(title: 'ABP-013【破解】中文字幕')),
        containsAll(['无码破解', '中文字幕']),
      );
      expect(
        versionBadgeLabels(drama(title: 'ABP-013 ［破解］ＨＤ')),
        containsAll(['无码破解', '高清']),
      );
    });
    test('版本標籤：7MMTV 實測格式（版本喺 category／sourceId）', () {
      // 2026-12-14 實測 ABP-013：標題冇版本字眼、冇 badges，
      // 版本寫喺 categoryName（去碼／有碼）同 sourceId 前綴，
      // chinese_content 嗰版 category 為空。
      expect(
        versionBadgeLabels(
          drama(
            title: 'ABP-013 天然成分來源 水咲羅拉汁 120',
            category: '去碼',
            sourceId: 'reducing-mosaic_content/13138/ABP-013',
          ),
        ),
        ['去码'],
      );
      expect(
        versionBadgeLabels(
          drama(
            title: 'ABP-013 天然成分來自水咲羅拉的汁液120 水咲羅拉的體液',
            category: '有碼',
            sourceId: 'censored_content/55046/ABP-013',
          ),
        ),
        ['有码'],
      );
      expect(
        versionBadgeLabels(
          drama(
            title: 'ABP-013 天然成分來自水咲羅拉的汁液120 水咲羅拉的體液',
            sourceId: 'chinese_content/64099/ABP-013',
          ),
        ),
        ['中文字幕'],
      );
      expect(
        versionBadgeLabels(
          drama(title: 'SSIS-001 標題', sourceId: 'uncensored_content/1/SSIS-001'),
        ),
        ['无码'],
      );
    });
    test('⇄ 快取 key：番號寫法唔影響，模組清單變即失效', () {
      final key = codeVersionsCacheKey('ABP-013', ['7mmtv|7MMTV|https://x']);
      expect(codeVersionsCacheKey('abp013', ['7mmtv|7MMTV|https://x']), key);
      // 次序唔影響。
      expect(
        codeVersionsCacheKey('ABP-013', ['b|B|', 'a|A|']),
        codeVersionsCacheKey('ABP-013', ['a|A|', 'b|B|']),
      );
      // 裝／卸模組、換站址、換番號都係另一條 key。
      expect(
        codeVersionsCacheKey('ABP-013', ['7mmtv|7MMTV|https://x', 'm|M|']),
        isNot(key),
      );
      expect(codeVersionsCacheKey('ABP-013', ['7mmtv|7MMTV|https://y']), isNot(key));
      expect(codeVersionsCacheKey('SSIS-001', ['7mmtv|7MMTV|https://x']), isNot(key));
    });
    test('女優顯示名只取第一個', () {
      expect(actressDisplayName('田中檸檬, 田中レモン, 楓カレン'), '田中檸檬');
      expect(actressDisplayName('三上悠亜，三上悠亞'), '三上悠亜');
      expect(actressDisplayName('椎名ゆな'), '椎名ゆな');
      expect(actressDisplayName(''), '');
    });
    test('對外版本剝走內部 build 號', () {
      expect(displayAppVersion('2.0.0+221'), '2.0.0');
      expect(displayAppVersion('2.0.1+222'), '2.0.1');
      expect(displayAppVersion('2.0.0'), '2.0.0');
      expect(baseBuildNumber('221'), 221);
    });
    test('限流錯誤唔當登入', () {
      expect(isRateLimitError('HTTP 503 请求太频繁'), isTrue);
      expect(isLoginRequiredError('HTTP 503 请登录后再试'), isFalse);
      expect(isLoginRequiredError('需要登录后才可查看'), isTrue);
      expect(isTransientModuleError('connection timeout'), isTrue);
      expect(isLoginRequiredError(''), isFalse);
    });
    test('JavDB actor search 頭像精確別名配對', () {
      const html = '<a href="/actors/Av2e"><img src="https://c0.jdbstatic.com/avatars/av/Av2e.jpg" title="三上悠亜, 三上悠亞"></a>'
          '<a href="/actors/Xx"><img src="https://c0.jdbstatic.com/avatars/xx/Xx.jpg" title="三上悠"></a>';
      expect(
        CastAvatarResolver.parseJavdbActorAvatar(html, {'三上悠亞'}),
        'https://c0.jdbstatic.com/avatars/av/Av2e.jpg',
      );
      expect(
        CastAvatarResolver.parseJavdbActorAvatar(html, {'不存在'}),
        isNull,
      );
    });
  });

  group('gate', () {
    test('只贊助＋非綠色先見', () {
      expect(javbusVisible(sponsored: true, showAdultContent: true), isTrue);
      expect(javbusVisible(sponsored: false, showAdultContent: true), isFalse);
      expect(javbusVisible(sponsored: true, showAdultContent: false), isFalse);
    });
    test('舊伺服器 fallback：成人權益＋非試用', () {
      expect(
        sponsoredFallback(adultUnlocked: true, trialActive: false),
        isTrue,
      );
      expect(
        sponsoredFallback(adultUnlocked: true, trialActive: true),
        isFalse,
      );
      expect(
        sponsoredFallback(adultUnlocked: false, trialActive: false),
        isFalse,
      );
    });
  });

  group('底部欄收納', () {
    test('可用＋未收納入底部欄；可用＋收納出我的頁入口', () {
      expect(tabInBar(available: true, showInBar: true), isTrue);
      expect(tabInBar(available: true, showInBar: false), isFalse);
      expect(tabStowedEntry(available: true, showInBar: false), isTrue);
      expect(tabStowedEntry(available: false, showInBar: false), isFalse);
      expect(tabStowedEntry(available: true, showInBar: true), isFalse);
    });
    test('settings key', () {
      expect(stowSettingKey(StowableTab.maccms), 'tabBarMaccms');
      expect(stowSettingKey(StowableTab.javbus), 'tabBarJavbus');
    });
  });

  group('女優追蹤 diff', () {
    test('首次基準唔通知，之後新 slug 標新作', () {
      var follow = const ActressFollow(id: 'a', name: '甲');
      follow = applyActressCheck(follow, ['S-1', 'S-2'], nowMs: 1);
      expect(follow.baselineDone, isTrue);
      expect(follow.hasNew, isFalse);
      follow = applyActressCheck(follow, ['S-3', 'S-1'], nowMs: 2);
      expect(follow.newSlugs, {'S-3'});
      follow = applyActressCheck(follow, ['S-3', 'S-4'], nowMs: 3);
      expect(follow.newSlugs, {'S-3', 'S-4'});
      follow = markActressSeen(follow);
      expect(follow.hasNew, isFalse);
      expect(follow.knownSlugs, containsAll(['S-1', 'S-3', 'S-4']));
    });
    test('排序新作排前＋計數', () {
      final list = sortedActressFollows(const [
        ActressFollow(id: 'b', name: '乙'),
        ActressFollow(id: 'a', name: '甲', newSlugs: {'S-1'}),
      ]);
      expect(list.first.id, 'a');
      expect(actressNewCount(list), 1);
    });
    test('json round trip', () {
      const follow = ActressFollow(
        id: 'a',
        name: '甲',
        knownSlugs: {'S-1'},
        newSlugs: {'S-2'},
        baselineDone: true,
      );
      final back = ActressFollow.fromJson(follow.toJson())!;
      expect(back.knownSlugs, {'S-1'});
      expect(back.newSlugs, {'S-2'});
      expect(back.baselineDone, isTrue);
    });
  });

  group('refs／description', () {
    test('ref 解析同 category', () {
      final ref = parseJavbusRef('genre|abc|剧情')!;
      expect(ref.category, 'genre:abc');
      expect(parseJavbusRef('studio||制作商')!.category, isNull);
      expect(parseJavbusRef('高清'), isNull);
      expect(
        parseJavbusRef('uncensored-genre|x|类别')!.category,
        'uncensored-genre:x',
      );
    });
    test('description 解析', () {
      final rows = parseJavbusDescription('识别码: ABC-123\n发行日期: 2026-01-01');
      expect(rows.length, 2);
      expect(rows.first.label, '识别码');
      expect(rows.first.value, 'ABC-123');
    });
    test('女優簡介兩欄配對', () {
      final rows = actressBioRows(
        '生日: 1996-03-07\n年龄: 29\n身高: 160cm\n罩杯: F\n'
        '三围: B88 W58 H85\n出生地: 日本 东京\n爱好: 旅行、料理\n'
        '血型: A\n星座: 双鱼座',
      );
      expect(rows.map((row) => row.map((f) => f.label).join('/')).toList(), [
        '生日/年龄',
        '身高/罩杯',
        '三围',
        '出生地/爱好',
        '血型/星座',
      ]);
    });
    test('女優簡介長值獨佔一行、缺欄唔留空位', () {
      final rows = actressBioRows(
        '生日: 1996-03-07\n备注: 这是一个很长的备注文字超过十四个字\n身高: 160cm',
      );
      expect(rows.map((row) => row.map((f) => f.label).join('/')).toList(), [
        '生日',
        '身高',
        '备注',
      ]);
      expect(actressBioRows(''), isEmpty);
    });
  });

  group('演員名變體', () {
    test('原文／繁簡／異體字', () {
      final variants = actressNameVariants('亜沢');
      expect(variants, contains('亜沢'));
      expect(variants.any((v) => v.contains('亞')), isTrue);
      expect(variants.any((v) => v.contains('澤') || v.contains('泽')), isTrue);
    });
    test('精確配對繁簡統一', () {
      expect(actressNameMatches('亚泽', '亞澤'), isTrue);
      expect(actressNameMatches('亚泽子', '亞澤'), isFalse);
    });
  });

  group('中文名對 JavBus 日文名', () {
    Drama actress(String id, String title) => Drama(
      id: 'javbus:actress:$id',
      source: 'javbus',
      sourceId: 'actress:$id',
      title: title,
    );

    test('括號內日文名排第一', () {
      final candidates = actressSearchNames('瀬户环奈 (瀬戸環奈)');
      expect(candidates.first, '瀬戸環奈');
      expect(actressTitleMatches('瀬戸環奈', candidates), isTrue);
    });
    test('簡體中文名繁體化對日文漢字名', () {
      final candidates = actressSearchNames('彩月七绪');
      expect(candidates.first, '彩月七緒');
      expect(actressTitleMatches('彩月七緒', candidates), isTrue);
      expect(actressTitleMatches('彩月七绪', candidates), isTrue);
    });
    test('異體字變體（櫻→桜）', () {
      final candidates = actressSearchNames('今田美櫻');
      expect(candidates, contains('今田美桜'));
      expect(actressTitleMatches('今田美桜', candidates), isTrue);
    });
    test('AVDB 別名日文名經 extra 入候選', () {
      final candidates = actressSearchNames('椎名由奈', extra: const ['椎名ゆな']);
      expect(candidates.first, '椎名ゆな');
      expect(actressTitleMatches('椎名ゆな', candidates), isTrue);
    });
    test('精確唯一先算配對，同人重複去重', () {
      final candidates = actressSearchNames('三上悠亞', extra: const ['三上悠亜']);
      final matches = javbusActressMatches([
        actress('a1', '三上悠亜'),
        actress('a1', '三上悠亜'),
        actress('a2', '三上悠'),
      ], candidates);
      expect(matches.length, 1);
      expect(matches.first.sourceId, 'actress:a1');
    });
    test('同名多人唔跳（多過一個配對）', () {
      final candidates = actressSearchNames('田中美咲');
      final matches = javbusActressMatches([
        actress('a1', '田中美咲'),
        actress('a2', '田中美咲'),
      ], candidates);
      expect(matches.length, 2);
    });
    test('搜尋預設 tab：番號／前綴去番號，女優名去女優', () {
      expect(javbusSearchTabFor('abw-001'), 0);
      expect(javbusSearchTabFor('ABW-001'), 0);
      expect(javbusSearchTabFor('abw'), 0);
      expect(javbusSearchTabFor('三上悠亜'), 1);
      expect(javbusSearchTabFor('椎名ゆな'), 1);
      expect(javbusSearchTabFor(''), 0);
    });
    test('女優格搜尋過濾（繁簡／日文原文）', () {
      expect(actressFollowMatches('三上悠亜', ''), isTrue);
      expect(actressFollowMatches('三上悠亜', '三上'), isTrue);
      expect(actressFollowMatches('彩月七緒', '七绪'), isTrue);
      expect(actressFollowMatches('彩月七緒', '七緒'), isTrue);
      expect(actressFollowMatches('椎名ゆな', 'ゆな'), isTrue);
      expect(actressFollowMatches('椎名ゆな', '明里'), isFalse);
    });
    test('搵唔到精確名回空，跌返舊行為', () {
      final candidates = actressSearchNames('圓城瞳');
      final matches = javbusActressMatches([
        actress('a1', '円城瞳子'),
        actress('a2', '瞳'),
      ], candidates);
      expect(matches, isEmpty);
      expect(actressSearchNames(''), isEmpty);
    });
  });
  test('取消錯誤判定（自動重試、唔顯示英文原文）', () {
    expect(javbusIsCancelledError('context canceled'), isTrue);
    expect(javbusIsCancelledError(Exception('Context Cancelled')), isTrue);
    expect(javbusIsCancelledError('载入失败'), isFalse);
    expect(javbusIsCancelledError('HTTP 503'), isFalse);
  });
  test('filter category 組合（類別組互斥，無基本/排序）', () {
    expect(javbusCatalogCategory(JavbusListKind.censored), 'censored');
    // 舊 basic pick 唔再影響 category（組已刪）；排序 date
    // 加 |date 後綴（核心行 JavDB vst=1 發布日期排序）。
    expect(
      javbusCatalogCategory(
        JavbusListKind.censored,
        picks: const {'basic': 'sub'},
      ),
      'censored',
    );
    expect(
      javbusCatalogCategory(
        JavbusListKind.censored,
        picks: const {'sort': 'date'},
      ),
      'censored|date',
    );
    expect(
      javbusCatalogCategory(
        JavbusListKind.uncensored,
        picks: const {'sort': 'date'},
      ),
      'uncensored|date',
    );
    expect(
      javbusCatalogCategory(
        JavbusListKind.censored,
        picks: const {'genre-主題': '62', 'sort': 'date'},
      ),
      'genre:62|date',
    );
    // 揀類別唔清排序，揀排序唔清類別。
    var withSort = javbusApplyPick(const {'sort': 'date'}, 'genre-主題', '62');
    expect(withSort['sort'], 'date');
    withSort = javbusApplyPick(withSort, 'sort', '');
    expect(withSort['genre-主題'], '62');
    // 本地日期排序：降序、空日期最後、同日保持原次序。
    Drama dated(String id, String date) =>
        Drama(id: id, source: 'javbus', title: id, onlineDate: date);
    expect(
      sortDramasByReleaseDate([
        dated('a', '2026-01-01'),
        dated('b', ''),
        dated('c', '2027-01-13'),
        dated('d', '2026-01-01'),
      ]).map((row) => row.id).toList(),
      ['c', 'a', 'd', 'b'],
    );
    expect(
      javbusCatalogCategory(
        JavbusListKind.censored,
        picks: const {'genre-主題': '62'},
      ),
      'genre:62',
    );
    expect(
      javbusCatalogCategory(
        JavbusListKind.uncensored,
        picks: const {'genre-主題': 'sub'},
      ),
      'uncensored-genre:sub',
    );
    expect(javbusCatalogCategory(JavbusListKind.uncensored), 'uncensored');
    // 揀新類別組清走其他類別組。
    var picks = javbusApplyPick(const {'genre-主題': '62'}, 'genre-角色', '5w');
    expect(picks['genre-主題'], '');
    expect(picks['genre-角色'], '5w');
    // 篩選組跟 JavDB 類別組：冇基本，有排序（發布日期），
    // 年份/時長登入牆唔出死 chip。
    final names = [
      for (final group in javbusFilterGroups(JavbusListKind.censored))
        group.name,
    ];
    expect(names, containsAll(['主題', '角色', '服裝', '體型', '行為', '玩法', '類別']));
    expect(names, isNot(contains('基本')));
    expect(names.first, '排序');
    expect(
      javbusFilterGroups(JavbusListKind.uncensored).first.name,
      '排序',
    );
    expect(names, isNot(contains('年份')));
    expect(names, isNot(contains('時長')));
    // 登入牆項目未登入唔出：排行榜只有公開四項；登入後
    // 熱播／TOP250／無碼榜／FC2榜加返（fix14）。
    expect(javbusRankOptions.length, 4);
    expect(javbusRankOptionsFor(loggedIn: false).length, 4);
    final loggedRanks = javbusRankOptionsFor(loggedIn: true);
    expect(loggedRanks.length, 12);
    expect(
      loggedRanks.map((row) => row.$1),
      containsAll([
        'rank:playback',
        'rank:top',
        'rank:uncensored-daily',
        'rank:fc2-monthly',
      ]),
    );
    // 年份／時長登入後先出篩選組；FC2 分類同篩選組合。
    final loggedNames = [
      for (final group in javbusFilterGroups(
        JavbusListKind.censored,
        loggedIn: true,
      ))
        group.name,
    ];
    expect(loggedNames, containsAll(['年份', '時長']));
    expect(loggedNames[1], '年份');
    expect(javbusCatalogCategory(JavbusListKind.fc2), 'fc2');
    expect(
      javbusCatalogCategory(
        JavbusListKind.fc2,
        picks: const {'year': '2024', 'duration': '90-120', 'sort': 'date'},
      ),
      'fc2|year=2024+dur=90-120+date',
    );
    expect(
      javbusCatalogCategory(
        JavbusListKind.uncensored,
        picks: const {'duration': 'lt60'},
      ),
      'uncensored|dur=lt60',
    );
    // 類別同年份／時長互斥（唔同站方路徑唔可以組合）。
    var mixed = javbusApplyPick(const {'genre-主題': '62'}, 'year', '2024');
    expect(mixed['genre-主題'], '');
    expect(mixed['year'], '2024');
    mixed = javbusApplyPick(mixed, 'genre-主題', '62');
    expect(mixed['year'], '');
    expect(
      javbusActressesCategory(JavbusListKind.uncensored),
      'actresses-uncensored',
    );
  });

  test('fix18 詳情診斷 token 解析成人話', () {
    final lines = javbusDiagnosticLines(
      'source=javdb.com;page=authed;trailer=page;tile=authed;box=1;'
      'cookies=11;expired=0;ua=1;cache=0;fail=none;stills=10',
    );
    expect(lines.length, greaterThanOrEqualTo(8));
    expect(lines.join('\n'), contains('javdb.com'));
    expect(lines.join('\n'), contains('11'));
    // 後備來源＋失敗原因要講明，唔好靜默冇預告片掣。
    final fallback = javbusDiagnosticLines(
      'source=www.javbus.com;page=fallback;trailer=none;tile=none;'
      'box=0;cookies=11;expired=1;ua=1;cache=1;fail=loginwall;stills=8',
    );
    expect(fallback.join('\n'), contains('www.javbus.com'));
    expect(fallback.length, greaterThan(lines.length));
    // fix20：逐域名直連嘗試＋保存探測要講明，截圖分到
    // 邊個域名回匿名版／登入牆，唔係淨係知跌咗後備。
    final attempts = javbusDiagnosticLines(
      'source=www.javbus.com;page=fallback;trailer=none;tile=none;'
      'box=0;cookies=11;expired=0;ua=1;cache=0;fail=loginwall;'
      'probe=unknown;'
      'attempts=javdb.com-anonpage/javdb581.com-anonpage/'
      'javdb582.com-loginwall403;stills=20;api=geo',
    );
    expect(attempts.join('\n'), contains('javdb.com'));
    expect(attempts.join('\n'), contains('Cookie 未生效'));
    expect(attempts.join('\n'), contains('403'));
    expect(attempts.join('\n'), contains('未能確認'));
    // fix22 avbase 版診斷：來源標明 avbase、公開頁面、
    // JavTrailers／MGS 預告片來源，唔出 Cookie 行。
    final avbase = javbusDiagnosticLines(
      'source=www.avbase.net;page=public;trailer=javtrailers;'
      'tile=none;box=0;cookies=0;expired=0;ua=0;cache=0;'
      'fail=none;probe=none;attempts=none;mode=avbase;stills=12',
    );
    expect(avbase.join('\n'), contains('avbase'));
    expect(avbase.join('\n'), contains('JavTrailers'));
    expect(avbase.join('\n'), isNot(contains('Cookie')));
    final mgs = javbusDiagnosticLines(
      'source=www.avbase.net;page=public;trailer=mgs;tile=none;'
      'box=0;cookies=0;expired=0;ua=0;cache=1;fail=none;'
      'mode=avbase;stills=0',
    );
    expect(mgs.join('\n'), contains('MGS'));
    // 空／認唔到嘅 token 唔顯示診斷區。
    expect(javbusDiagnosticLines(''), isEmpty);
    expect(javbusDiagnosticLines('garbage'), isEmpty);
  });

}

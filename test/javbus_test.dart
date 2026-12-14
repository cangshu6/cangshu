import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/javbus.dart';
import 'package:duanju_app/models.dart';

Drama drama({
  String title = '',
  String badge = '',
  List<String> badges = const [],
  String remark = '',
}) => Drama(
  id: 'x',
  source: 's',
  title: title,
  badge: badge,
  badges: badges,
  remark: remark,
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
  test('filter category 組合（基本/排序/類別互斥）', () {
    expect(javbusCatalogCategory(JavbusListKind.censored), 'censored');
    expect(
      javbusCatalogCategory(
        JavbusListKind.censored,
        picks: const {'basic': 'sub'},
      ),
      'censored|sub',
    );
    expect(
      javbusCatalogCategory(
        JavbusListKind.censored,
        picks: const {'basic': 'sub', 'sort': 'date'},
      ),
      'censored|sub+date',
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
    // 揀類別清走基本/排序同其他類別組；揀基本清走類別。
    var picks = javbusApplyPick(const {'basic': 'sub'}, 'genre-角色', '5w');
    expect(picks['basic'], '');
    expect(picks['genre-角色'], '5w');
    picks = javbusApplyPick(picks, 'basic', 'review');
    expect(picks['genre-角色'], '');
    expect(picks['basic'], 'review');
    // 篩選組齊：基本/排序/主題/角色/服裝/體型/行為/玩法/類別/其他。
    final names = [
      for (final group in javbusFilterGroups(JavbusListKind.censored))
        group.name,
    ];
    expect(
      names,
      containsAll(['基本', '排序', '主題', '角色', '服裝', '體型', '行為', '玩法', '類別', '其他']),
    );
    // 登入牆項目唔出：排行榜只有公開四項。
    expect(javbusRankOptions.length, 4);
    expect(
      javbusActressesCategory(JavbusListKind.uncensored),
      'actresses-uncensored',
    );
  });
}

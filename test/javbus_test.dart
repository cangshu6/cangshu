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
}

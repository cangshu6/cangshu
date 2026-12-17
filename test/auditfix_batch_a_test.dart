import 'dart:convert';

import 'package:duanju_app/javbus.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/sync_models.dart';
import 'package:duanju_app/ui/search/search_page.dart';
import 'package:duanju_app/ui/shell/app_shell.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('綠色模式', () {
    test('exploreSources 唔出 adult 源，當前 adult 源跌返可用源', () async {
      SourceSite.install(const [
        SourceSite('hongguo', '红果', ''),
        SourceSite('adult1', '成人源', '', adult: true),
      ]);
      final store = await openStore();
      await store.setSource('adult1');
      expect(store.source, 'adult1');
      await store.setShowAdultContent(false);
      expect(store.exploreSources.map((site) => site.id), ['hongguo']);
      expect(store.source, 'hongguo');
      await store.setShowAdultContent(true);
      expect(store.exploreSources.map((site) => site.id), contains('adult1'));
    });

    test('scoped 搜尋開頁源俾綠色模式過濾都保留，picked 唔會空', () {
      const normal = SourceSite('hongguo', '红果', '');
      const adult = SourceSite('adult1', '成人源', '', adult: true);
      const otherAdult = SourceSite('adult2', '成人源二', '', adult: true);
      final picker = searchPickerSources(
        sources: const [normal, adult, otherAdult],
        current: adult,
        showAdultContent: false,
      );
      // 開頁源保留（scoped 預選佢），其他 adult 源照隱藏。
      expect(picker.map((site) => site.id), ['adult1', 'hongguo']);
      // 非綠色模式全部照出，開頁源唔重複。
      final all = searchPickerSources(
        sources: const [normal, adult, otherAdult],
        current: adult,
        showAdultContent: true,
      );
      expect(all.map((site) => site.id), ['hongguo', 'adult1', 'adult2']);
    });
  });

  group('試用贊助顯示', () {
    test('試用中 adultUnlocked 都唔顯示已贊助，贊助碼入口照出', () {
      final trial = SyncState(adultUnlocked: true, sponsored: false);
      expect(trial.showsSponsored, isFalse);
      expect(trial.showRedeemEntry, isTrue);
      final sponsored = SyncState(adultUnlocked: true, sponsored: true);
      expect(sponsored.showsSponsored, isTrue);
      expect(sponsored.showRedeemEntry, isFalse);
    });
  });

  group('備份還原', () {
    test('tabOrder／tabBarTmdb／showAdultContent round trip', () async {
      final store = await openStore();
      await store.setTabOrder(const [
        'mine',
        'javbus',
        'tmdb',
        'follow',
        'live',
        'maccms',
        'explore',
      ]);
      await store.setTabBarShown(StowableTab.tmdb, false);
      await store.setShowAdultContent(false);
      final backup = await store.exportBackup();
      final decoded = jsonDecode(backup) as Map<String, dynamic>;
      expect(decoded['tabBarTmdb'], isFalse);
      expect(decoded['showAdultContent'], isFalse);
      expect((decoded['tabOrder'] as List).first, 'mine');

      await store.setTabOrder(const ['explore', 'mine']);
      await store.setTabBarShown(StowableTab.tmdb, true);
      await store.setShowAdultContent(true);
      await store.importBackup(backup);

      final restarted = await restartStore(store);
      expect(restarted.tabOrder.first, 'mine');
      expect(restarted.tabOrder, [
        'mine',
        'javbus',
        'tmdb',
        'follow',
        'live',
        'maccms',
        'explore',
      ]);
      expect(restarted.tabBarTmdb, isFalse);
      expect(restarted.showAdultContent, isFalse);
    });

    test('tabOrder 壞數據備份被拒', () async {
      final store = await openStore();
      final backup =
          jsonDecode(await store.exportBackup()) as Map<String, dynamic>;
      backup['tabOrder'] = ['explore', 'nope'];
      expect(
        () => store.validateBackup(jsonEncode(backup)),
        throwsFormatException,
      );
    });
  });

  group('shell tab 邏輯', () {
    const tabs = [AppTab.explore, AppTab.follow, AppTab.mine];

    test('收納 tab 高亮「我的」，在列 tab 高亮自己（側欄／TV／底欄共用）', () {
      expect(highlightedShellTab(tabs, AppTab.follow), AppTab.follow);
      expect(highlightedShellTab(tabs, AppTab.live), AppTab.mine);
      expect(highlightedShellTab(tabs, AppTab.javbus), AppTab.mine);
    });

    test('Ctrl 數字跟顯示次序，超出範圍唔食鍵', () {
      const reordered = [AppTab.mine, AppTab.explore, AppTab.follow];
      expect(shellTabForDigit(reordered, 1), AppTab.mine);
      expect(shellTabForDigit(reordered, 2), AppTab.explore);
      expect(shellTabForDigit(reordered, 3), AppTab.follow);
      expect(shellTabForDigit(reordered, 4), isNull);
      expect(shellTabForDigit(reordered, 0), isNull);
    });

    test('直播收納入口探測冇內容都入得，唔係死掣；其他收納 tab 要可用', () {
      expect(canOpenStowedShellTab(AppTab.live, available: false), isTrue);
      expect(canOpenStowedShellTab(AppTab.javbus, available: false), isFalse);
      expect(canOpenStowedShellTab(AppTab.javbus, available: true), isTrue);
    });

    test('直播使用中探測變冇內容唔踢走；日本AV變不可用照兜底', () {
      expect(
        shellTabNeedsFallback(AppTab.live, inBar: false, available: false),
        isFalse,
      );
      expect(
        shellTabNeedsFallback(AppTab.javbus, inBar: false, available: false),
        isTrue,
      );
      expect(
        shellTabNeedsFallback(AppTab.javbus, inBar: false, available: true),
        isFalse,
      );
      expect(
        shellTabNeedsFallback(AppTab.explore, inBar: true, available: true),
        isFalse,
      );
    });
  });
}

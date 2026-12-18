import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/diary_service.dart';
import 'package:duanju_app/module_errors.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/store_gate.dart';
import 'package:duanju_app/sync_models.dart';
import 'package:duanju_app/webview_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _leak =
    '读取模块索引失败：Get "https://raw.githubusercontent.com/someaccount/hopeapp/main/module-store/index.json": HTTP 404；'
    'https://cdn.jsdelivr.net/gh/someaccount/hopeapp@main/module-store/index.json HTTP 404';

void main() {
  group('maskErrorText', () {
    test('URL 收窄做 [地址]，唔漏帳號路徑', () {
      final masked = maskErrorText(_leak);
      expect(masked, contains('[地址]'));
      expect(masked, isNot(contains('someaccount')));
      expect(masked, isNot(contains('module-store')));
      expect(masked, isNot(contains('github')));
      expect(masked, contains('HTTP 404'));
    });

    test('裸 GitHub 路徑淨留 host', () {
      final masked = maskErrorText('fetch github.com/someaccount/hopeapp 失败');
      expect(masked, contains('github.com/[地址]'));
      expect(masked, isNot(contains('someaccount')));
    });

    test('截長 300', () {
      expect(maskErrorText('x' * 1000).length, 300);
    });

    test('AppFailure 同 StoreGateException 出街前遮蔽', () {
      expect(AppFailure(_leak).message, isNot(contains('someaccount')));
      expect(
        StoreGateException(StoreGateFailure.other, _leak).message,
        isNot(contains('someaccount')),
      );
    });

    test('displayModuleError 遮蔽', () {
      final shown = displayModuleError(
        _leak,
        loggedIn: true,
        adultUnlocked: true,
      );
      expect(shown, isNot(contains('someaccount')));
    });
  });

  group('maskDiaryText / DiaryService', () {
    test('淨留 host 同 status，剝帳號路徑', () {
      final masked = maskDiaryText(_leak);
      expect(masked, contains('https://raw.githubusercontent.com'));
      expect(masked, contains('HTTP 404'));
      expect(masked, isNot(contains('someaccount')));
      expect(masked, isNot(contains('module-store')));
    });

    test('DiaryService.add 入庫前遮蔽', () async {
      await DiaryService.clear();
      DiaryService.add(_leak);
      expect(DiaryService.entries.last, isNot(contains('someaccount')));
      expect(DiaryService.entries.last, contains('raw.githubusercontent.com'));
      await DiaryService.clear();
    });
  });

  group('StoreGate.fetchIndex 伺服器失敗', () {
    testWidgets('出內置清單＋通用 warning，冇帳號字串', (tester) async {
      final store = await openStore();
      await store.saveSyncState(
        SyncState(token: 'token', serverUrl: 'http://127.0.0.1:9'),
      );
      final gate = StoreGate(store, _BundledRepository());
      final index = await tester.runAsync(() => gate.fetchIndex());
      expect(index, isNotNull);
      expect(index!.entries.map((entry) => entry.id), ['baozimh']);
      expect(index.warning, contains('讀取模組索引失敗'));
      expect(index.warning, isNot(contains('someaccount')));
      expect(index.warning, isNot(contains('http')));
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: Text(index.warning))),
      );
      expect(find.textContaining('讀取模組索引失敗'), findsOneWidget);
      expect(find.textContaining('someaccount'), findsNothing);
    });
  });

  group('ChallengePage 手動／背景', () {
    Future<ChallengeResult?> pumpPage(
      WidgetTester tester, {
      required bool manual,
    }) async {
      ChallengeResult? result;
      var popped = false;
      var loadStopped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () async {
                  result = await Navigator.of(context).push<ChallengeResult>(
                    MaterialPageRoute(
                      builder: (_) => ChallengePage(
                        url: 'https://example.com/search',
                        source: 'hongguo',
                        manual: manual,
                        webViewBuilder: (context, onLoadStop) {
                          if (!loadStopped) {
                            loadStopped = true;
                            WidgetsBinding.instance.addPostFrameCallback(
                              (_) => onLoadStop(),
                            );
                          }
                          return const SizedBox.expand();
                        },
                        captureCookies: () async => 'msToken=abc',
                        probeChallenge: () async => 'ok',
                      ),
                    ),
                  );
                  popped = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.descendant(of: find.byType(ChallengePage), matching: find.byType(FilledButton)), findsOneWidget);
      // 連續 poll 多輪（約 8 秒）：探測話冇挑戰。
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(seconds: 2));
      }
      if (manual) {
        expect(popped, isFalse, reason: '手動頁唔可以自動 noChallenge 收起');
        expect(find.descendant(of: find.byType(ChallengePage), matching: find.byType(FilledButton)), findsOneWidget);
        await tester.tap(find.descendant(of: find.byType(ChallengePage), matching: find.byType(FilledButton)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(popped, isTrue);
        expect(result?.outcome, VerifyOutcome.success);
        expect(result?.cookies, 'msToken=abc');
      } else {
        expect(popped, isTrue, reason: '背景／排隊頁保留自動探測收起');
        expect(result?.outcome, VerifyOutcome.noChallenge);
      }
      return result;
    }

    testWidgets('手動頁唔自動收，完成掣登記 cookie', (tester) async {
      await pumpPage(tester, manual: true);
    });

    testWidgets('背景頁自動探測 noChallenge 收起', (tester) async {
      await pumpPage(tester, manual: false);
    });
  });
}

class _BundledRepository extends FakeRepository {
  @override
  Future<List<ModuleIndexEntry>> bundledIndex() async => const [
    ModuleIndexEntry(
      id: 'baozimh',
      name: '包子漫画',
      version: '1.0.0',
      bundled: true,
    ),
  ];
}

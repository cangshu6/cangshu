import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/settings/appearance_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

// fix26 第 11 樣：未贊助／綠色模式設定頁唔出「底部栏显示
// 日本AV」開關，已贊助＋非綠色先出（同底部欄同一門檻）。
void main() {
  Future<void> pumpSettings(WidgetTester tester, LocalStore store) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: AppScope(
          repository: FakeRepository(),
          store: store,
          child: Scaffold(
            body: SingleChildScrollView(
              child: AppearanceSettings(store: store),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('未贊助設定頁冇日本AV開關', (tester) async {
    final store = await openStore();
    store.syncState.sponsored = false;
    await pumpSettings(tester, store);
    expect(find.text('底部欄顯示日本AV'), findsNothing);
    // 其他底部欄開關照出，唔係成版冇渲染。
    expect(find.text('底部欄顯示追劇'), findsOneWidget);
  });

  testWidgets('已贊助但綠色模式設定頁冇日本AV開關', (tester) async {
    final store = await openStore();
    store.syncState.sponsored = true;
    await store.setShowAdultContent(false);
    await pumpSettings(tester, store);
    expect(find.text('底部欄顯示日本AV'), findsNothing);
    expect(find.text('底部欄顯示追劇'), findsOneWidget);
  });

  testWidgets('已贊助非綠色設定頁出日本AV開關', (tester) async {
    final store = await openStore();
    store.syncState.sponsored = true;
    await pumpSettings(tester, store);
    expect(find.text('底部欄顯示日本AV'), findsOneWidget);
  });
}

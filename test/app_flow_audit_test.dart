import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/ui/app.dart';

import 'support/fakes.dart';

List<String> texts(WidgetTester tester) => tester
    .widgetList(find.byType(Text))
    .map((w) => (w as Text).data)
    .whereType<String>()
    .take(40)
    .toList();

void main() {
  testWidgets('app shell flow', (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await openStore();
    await tester.pumpWidget(DuanjuApp(
      repository: FakeRepository(),
      store: store,
      version: '2.0.2',
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
    await tester.pump(const Duration(seconds: 9));
    await tester.pump(const Duration(seconds: 2));
    debugPrint('stage1=${texts(tester)}');
    if (find.text('同意並繼續').evaluate().isNotEmpty) {
      await tester.ensureVisible(find.byType(Checkbox).first);
      await tester.pump();
      await tester.tap(find.byType(Checkbox).first);
      await tester.pump();
      debugPrint('checkbox=${tester.widget<Checkbox>(find.byType(Checkbox).first).value}');
      await tester.ensureVisible(find.text('同意並繼續'));
      await tester.pump();
      await tester.tap(find.text('同意並繼續'));
      await tester.pump(const Duration(seconds: 2));
      debugPrint('stage2=${texts(tester)}');
    }
    // 新人教學：逐頁撳下一步／開始／跳過
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
    await tester.pump(const Duration(seconds: 2));
    for (var i = 0; i < 6; i++) {
      var tapped = false;
      for (final label in ['開始使用', '下一步', '跳過', '完成', '知道了']) {
        if (find.text(label).evaluate().isNotEmpty) {
          await tester.tap(find.text(label).last);
          await tester.pumpAndSettle();
          debugPrint('onboarding $label -> ${texts(tester)}');
          tapped = true;
          break;
        }
      }
      if (!tapped) break;
    }
    expect(tester.takeException(), isNull);
    for (final label in ['追劇', 'TMDB', '我的', '發現', '影視庫', '直播']) {
      final finder = find.text(label);
      if (finder.evaluate().isEmpty) {
        debugPrint('tab $label not found');
        continue;
      }
      await tester.tap(finder.last);
      await tester.pump(const Duration(seconds: 2));
      debugPrint('after $label=${texts(tester)}');
      expect(tester.takeException(), isNull, reason: 'tab $label');
    }
    // 我的入口逐個開再返回
    await tester.tap(find.text('我的').last);
    await tester.pumpAndSettle();
    for (final label in ['下載']) {
      final finder = find.text(label);
      if (finder.evaluate().isEmpty) {
        debugPrint('mine $label not found');
        continue;
      }
      await tester.ensureVisible(finder.last);
      await tester.pump();
      await tester.tap(finder.last);
      await tester.pump(const Duration(seconds: 2));
      debugPrint('mine $label -> ${texts(tester)}');
      expect(tester.takeException(), isNull, reason: 'mine $label');
      final back = find.byIcon(Icons.arrow_back_rounded);
      if (back.evaluate().isNotEmpty) {
        await tester.tap(back.last);
      }
      await tester.pumpAndSettle();
      debugPrint('back from $label -> ${texts(tester)}');
      expect(tester.takeException(), isNull, reason: 'back $label');
    }
  });
}

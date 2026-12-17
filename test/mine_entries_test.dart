import 'package:duanju_app/download_converter.dart';
import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/merge_queue.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/zh_script.dart';
import 'package:duanju_app/ui/mine/mine_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final formFactor in [
    FormFactor.phone,
    FormFactor.window,
    FormFactor.television,
  ]) {
    testWidgets('mine page has no module health entry ($formFactor)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = await openStore();
      final repository = FakeRepository();
      final downloads = DownloadOverview(repository, store);
      addTearDown(downloads.dispose);
      await tester.pumpWidget(
        AppScope(
          repository: repository,
          formFactor: formFactor,
          child: MaterialApp(
            home: MinePage(
              store: store,
              downloads: downloads,
              converter: DownloadConverter(repository, downloads),
              merges: MergeQueue(repository),
              entryFocus: FocusNode(),
              onExitUp: () {},
              onOpenTab: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('模块健康检查'), findsNothing);
      expect(find.text('模組健康檢查'), findsNothing);
      expect(find.text(zh('模块')), findsWidgets);
      expect(find.text(zh('设置')), findsWidgets);
    });
  }
}

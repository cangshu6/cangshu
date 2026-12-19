import 'package:duanju_app/app_update.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/update_prompt.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'support/fakes.dart';

/// 有齊四平台資產嘅更新：平台閘門（冇本平台包唔彈提示）
/// 喺 macOS/Windows CI 上先行得到，Linux 本地平台名係空會跳過。
const _updateWithAssets = AppUpdate(
  version: '2.0.3+224',
  url: '',
  assets: [
    AppUpdateAsset(
      name: 'hopeapp-2.0.3-windows-x64-setup.exe',
      url: '',
      size: 1,
    ),
    AppUpdateAsset(name: 'hopeapp-2.0.3-arm64-v8a.apk', url: '', size: 1),
    AppUpdateAsset(name: 'hopeapp-2.0.3-ios-unsigned.ipa', url: '', size: 1),
    AppUpdateAsset(name: 'hopeapp-2.0.3-macos-universal.dmg', url: '', size: 1),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugResetUpdatePromptState();
    PackageInfo.setMockInitialValues(
      appName: 'Hope',
      packageName: 'com.hopeapp.app',
      version: '2.0.2',
      buildNumber: '223',
      buildSignature: '',
    );
  });

  tearDown(debugResetUpdatePromptState);

  Future<void> pumpHome(
    WidgetTester tester,
    LocalStore store, {
    required void Function(BuildContext) onPressed,
  }) async {
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        store: store,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => onPressed(context),
                child: const Text('check'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('關於頁手動檢查：有新版彈更新提示', (tester) async {
    final store = await openStore();
    debugUpdateCheckerOverride = (current) async {
      expect(current, '2.0.2+223');
      return _updateWithAssets;
    };
    await pumpHome(
      tester,
      store,
      onPressed: (context) => checkUpdateManually(context),
    );
    await tester.tap(find.text('check'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2.0.3'), findsWidgets);
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets('關於頁手動檢查：已是最新出提示', (tester) async {
    final store = await openStore();
    debugUpdateCheckerOverride = (_) async => null;
    await pumpHome(
      tester,
      store,
      onPressed: (context) => checkUpdateManually(context),
    );
    await tester.tap(find.text('check'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('最新版本'), findsOneWidget);
  });

  testWidgets('啟動靜默檢查：有新版彈提示，失敗唔彈唔拋', (tester) async {
    final store = await openStore();
    debugUpdateCheckerOverride = (_) async => _updateWithAssets;
    await pumpHome(
      tester,
      store,
      onPressed: (context) =>
          runStartupChecks(context, store, checkModules: false),
    );
    await tester.tap(find.text('check'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('忽略'));
    await tester.pumpAndSettle();

    debugResetUpdatePromptState();
    debugUpdateCheckerOverride = (_) async => throw Exception('network down');
    await pumpHome(
      tester,
      store,
      onPressed: (context) =>
          runStartupChecks(context, store, checkModules: false),
    );
    await tester.tap(find.text('check'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

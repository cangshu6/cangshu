import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/module_health.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/sync_engine.dart';
import 'package:duanju_app/sync_models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/modules/module_health_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'support/fakes.dart';

SourceModule mod(
  String id, {
  String version = '1.0.0',
  String error = '',
  bool live = false,
}) => SourceModule(
  id: id,
  name: id,
  version: version,
  installed: true,
  error: error,
  live: live,
);

/// 按 source 分流嘅假 repository：good 正常、badcat 目錄 503、
/// baddetail 詳情空集數、loadfail 載入錯誤、off 正常（停用都照檢）。
class HealthFakeRepository extends FakeRepository {
  int concurrentCatalog = 0;
  int maxConcurrentCatalog = 0;

  @override
  Future<List<SourceModule>> modules() async => [
    mod('good'),
    mod('badcat'),
    mod('baddetail'),
    mod('loadfail', error: 'SyntaxError: unexpected token'),
    mod('off'),
    mod('locked', error: 'decrypt failed: module locked, sponsor required'),
  ];

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => const [CatalogCategory('movie', '电影')];

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
    Map<String, String> filters = const {},
  }) async {
    concurrentCatalog++;
    if (concurrentCatalog > maxConcurrentCatalog) {
      maxConcurrentCatalog = concurrentCatalog;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
    concurrentCatalog--;
    if (source == 'badcat') {
      throw AppFailure('服务器返回 503 https://example.com/x?token=secret123');
    }
    return CatalogPage([
      drama('d1', source: source, title: '秘密标题剧'),
    ], page: page);
  }

  @override
  Future<DramaDetail> detail(Drama drama, {bool force = false}) async {
    if (drama.source == 'baddetail') {
      return DramaDetail(drama, const [], warning: '秘密标题剧 暂无分集');
    }
    return dramaDetail(drama, count: 3);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PackageInfo.setMockInitialValues(
    appName: 'Hope',
    packageName: 'com.hopeapp.app',
    version: '2.0.2',
    buildNumber: '223',
    buildSignature: '',
  );

  group('classify + sanitize', () {
    test('error codes split transient/auth/real failure', () {
      expect(classifyHealthError(AppFailure('服务器返回 503')), 'http');
      expect(
        classifyHealthError(AppFailure('HTTP 429 too many')),
        'rate_limit',
      );
      expect(classifyHealthError(AppFailure('请先登录')), 'auth');
      expect(
        classifyHealthError(AppFailure('SocketException: failed host lookup')),
        'network',
      );
      expect(classifyHealthError(AppFailure('请求超时')), 'timeout');
    });

    test('sanitize strips url, credentials, titles, truncates', () {
      final cleaned = sanitizeHealthErrorText(
        '秘密标题剧 fail https://x.example/a?token=abc Bearer abc123 '
        'password=hunter2 ${'a' * 400}',
        strip: ['秘密标题剧'],
      );
      expect(cleaned, isNot(contains('秘密标题剧')));
      expect(cleaned, isNot(contains('token=abc')));
      expect(cleaned, isNot(contains('hunter2')));
      expect(cleaned.length, lessThanOrEqualTo(300));
    });
  });

  group('runModuleHealthCheck', () {
    test('stages, skipped disabled, bounded concurrency', () async {
      final repo = HealthFakeRepository();
      final progress = <int>[];
      final summary = await runModuleHealthCheck(
        repository: repo,
        concurrency: 2,
        onProgress: (done, total, _) => progress.add(done),
      );
      // 全部已安裝都檢：成人/非免費/停用唔排除
      expect(summary.checkedCount, 6);
      expect(summary.okCount, 2);
      expect(summary.skippedCount, 0);
      final byId = {for (final f in summary.failures) f.moduleId: f};
      expect(
        byId.keys,
        containsAll(['badcat', 'baddetail', 'loadfail', 'locked']),
      );
      expect(byId['badcat']!.stage, 'catalog');
      expect(byId['badcat']!.errorCode, 'http');
      expect(byId['badcat']!.error, isNot(contains('secret123')));
      expect(byId['baddetail']!.stage, 'detail');
      expect(byId['baddetail']!.errorCode, 'empty');
      expect(byId['baddetail']!.error, isNot(contains('秘密标题剧')));
      expect(byId['loadfail']!.stage, 'load');
      expect(byId['loadfail']!.errorCode, 'load_error');
      // 未解鎖/未贊助唔係模組壞：歸 auth，照回報唔排除
      expect(byId['locked']!.stage, 'load');
      expect(byId['locked']!.errorCode, 'auth');
      expect(progress.length, 6);
      expect(repo.maxConcurrentCatalog, lessThanOrEqualTo(2));
    });

    test('payload matches server contract, no titles/credentials', () async {
      final summary = await runModuleHealthCheck(
        repository: HealthFakeRepository(),
      );
      final payload = buildHealthReportPayload(
        appVersion: '2.0.2',
        appBuild: 223,
        platform: 'windows',
        summary: summary,
        failuresToReport: summary.failures,
      );
      expect(payload['appVersion'], '2.0.2');
      expect(payload['checkedCount'], 6);
      expect(payload['okCount'], 2);
      expect(payload['skippedCount'], 0);
      final encoded = jsonEncode(payload);
      expect(encoded, isNot(contains('秘密标题剧')));
      expect(encoded, isNot(contains('secret123')));
      for (final failure in payload['failures'] as List) {
        final row = failure as Map;
        expect(
          row.keys,
          containsAll([
            'moduleId',
            'moduleVersion',
            'stage',
            'errorCode',
            'error',
          ]),
        );
        expect([
          'load',
          'categories',
          'catalog',
          'detail',
        ], contains(row['stage']));
      }
    });
  });

  group('widget flow', () {
    testWidgets('tap run -> results -> upload -> dedupe on rerun', (
      tester,
    ) async {
      final store = await openStore();
      final repo = HealthFakeRepository();
      final uploads = <Map<String, Object?>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: AppScope(
            repository: repo,
            store: store,
            formFactor: FormFactor.phone,
            child: ModuleHealthPage(
              store: store,
              repository: repo,
              paired: true,
              uploader: (payload) async {
                uploads.add(payload);
                return (payload['failures'] as List).length;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      // 撳「開始檢測」
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(uploads, hasLength(1));
      expect((uploads.single['failures'] as List).length, 4);
      expect(jsonEncode(uploads.single), isNot(contains('秘密标题剧')));
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Text &&
              ((w.data?.contains('上传') ?? false) ||
                  (w.data?.contains('上傳') ?? false)),
        ),
        findsWidgets,
      );
      expect(find.text('badcat'), findsOneWidget);
      expect(find.text('good'), findsOneWidget);
      // 再檢測一次：本地去重，唔再上傳
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(uploads, hasLength(1));
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Text &&
              ((w.data?.contains('已经回报过') ?? false) ||
                  (w.data?.contains('已經回報過') ?? false)),
        ),
        findsOneWidget,
      );
    });

    testWidgets('not paired shows login hint, no upload', (tester) async {
      final store = await openStore();
      final repo = HealthFakeRepository();
      var uploadCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: AppScope(
            repository: repo,
            store: store,
            formFactor: FormFactor.phone,
            child: ModuleHealthPage(
              store: store,
              repository: repo,
              paired: false,
              uploader: (payload) async {
                uploadCalls++;
                return 0;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(uploadCalls, 0);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Text &&
              ((w.data?.contains('登录账号后') ?? false) ||
                  (w.data?.contains('登入帳號後') ?? false)),
        ),
        findsOneWidget,
      );
    });
  });

  group('mock server upload', () {
    test('SyncEngine.reportModuleHealth posts bearer payload', () async {
      HttpOverrides.global = null;
      final captured = <String, Object?>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        captured['path'] = request.uri.path;
        captured['auth'] = request.headers.value(
          HttpHeaders.authorizationHeader,
        );
        captured['build'] = request.headers.value('x-hopeapp-build');
        captured['body'] = jsonDecode(await utf8.decoder.bind(request).join());
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'ok': true, 'accepted': 2}));
        await request.response.close();
      });
      final store = await openStore();
      await store.saveSyncState(
        SyncState(
          token: 'test-token',
          serverUrl: 'http://127.0.0.1:${server.port}',
        ),
      );
      final engine = SyncEngine(store, FakeRepository());
      addTearDown(engine.dispose);
      final accepted = await engine.reportModuleHealth({
        'appVersion': '2.0.2',
        'appBuild': 223,
        'platform': 'windows',
        'checkedCount': 4,
        'okCount': 1,
        'skippedCount': 1,
        'failures': [
          {
            'moduleId': 'badcat',
            'moduleVersion': '1.0.0',
            'stage': 'catalog',
            'errorCode': 'http',
            'error': '服务器返回 503 [url]',
          },
        ],
      });
      expect(accepted, 2);
      expect(captured['path'], '/module-health/report');
      expect(captured['auth'], 'Bearer test-token');
      expect(captured['build'], '223');
      final body = captured['body'] as Map;
      expect(body['appVersion'], '2.0.2');
      expect((body['failures'] as List).single['moduleId'], 'badcat');
    });
  });

  group('cross-device playback progress', () {
    WatchEntry entry(DateTime at, {int episode = 3, double position = 754}) =>
        WatchEntry(
          drama: drama('show1'),
          episode: episode,
          position: position,
          duration: 1800,
          updatedAt: at,
        );

    test(
      'phone progress syncs to computer, stale write cannot regress',
      () async {
        final phone = await openStore();
        final computer = await openStore();
        final t2 = DateTime(2026, 12, 17, 20, 0);
        // 手機睇到第 3 集 754 秒
        await phone.saveWatch(entry(t2));
        final items = phone
            .syncSnapshot(syncableSources: {'hongguo'})
            .where((item) => item.collection == 'history')
            .toList();
        expect(items, hasLength(1));
        // 電腦 pull 套用（同 SyncEngine.syncNow 一條路）
        await computer.applySyncItems(items, epoch: computer.profileEpoch);
        final resumed = computer.watched('hongguo:show1');
        expect(resumed, isNotNull);
        expect(resumed!.episode, 3);
        expect(resumed.position, 754);
        expect(resumed.finished, isFalse);
        // 舊裝置遲到寫入（較舊時間戳）唔可以覆蓋
        await computer.saveWatch(
          entry(
            t2.subtract(const Duration(hours: 1)),
            episode: 1,
            position: 10,
          ),
        );
        expect(computer.watched('hongguo:show1')!.episode, 3);
        expect(computer.watched('hongguo:show1')!.position, 754);
        // 較新寫入照常更新（電腦繼續睇）
        await computer.saveWatch(
          entry(t2.add(const Duration(minutes: 5)), position: 900),
        );
        expect(computer.watched('hongguo:show1')!.position, 900);
        // 電腦新進度再同步返手機
        final back = computer
            .syncSnapshot(syncableSources: {'hongguo'})
            .where((item) => item.collection == 'history')
            .toList();
        await phone.applySyncItems(back, epoch: phone.profileEpoch);
        expect(phone.watched('hongguo:show1')!.position, 900);
      },
    );
  });
}

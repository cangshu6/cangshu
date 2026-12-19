import 'dart:convert';

import 'package:duanju_app/app_update.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/sync_models.dart';
import 'package:duanju_app/trial_status.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(installSourceFixture);

  group('app update', () {
    test('超長版本數字段回 null 唔 throw', () {
      expect(AppVersion.tryParse('2.0.99999999999999999999'), isNull);
      expect(isNewerAppVersion('2.0.3+224', '99999999999.0.0'), isFalse);
    });

    test('Android 通用包係 ABI 後備，唔派唔相容 ABI', () {
      const universal = AppUpdateAsset(
        name: 'hopeapp-2.0.4.apk',
        url: '',
        size: 1,
        platform: 'android',
      );
      const arm = AppUpdateAsset(
        name: 'hopeapp-2.0.4-arm64-v8a.apk',
        url: '',
        size: 1,
        platform: 'android',
        abi: 'arm64-v8a',
      );
      expect(
        selectPlatformAsset(
          const [arm, universal],
          platform: 'android',
          androidAbis: const ['x86_64'],
        ),
        universal,
      );
      expect(
        selectPlatformAsset(
          const [arm],
          platform: 'android',
          androidAbis: const ['x86_64'],
        ),
        isNull,
      );
      expect(
        selectPlatformAsset(
          const [universal, arm],
          platform: 'android',
          androidAbis: const ['arm64-v8a'],
        ),
        arm,
      );
    });
  });

  group('trial', () {
    test('巢狀 trial.expired 認到', () {
      final status = TrialStatus.fromEntitlements({
        'trial': {'expired': true},
      }, now: DateTime(2026, 12, 19));
      expect(status.hasTrial, isTrue);
      expect(status.expired, isTrue);
    });

    test('不足一日唔當到期，壞 epoch 唔 throw', () {
      final status = TrialStatus.fromEntitlements({
        'trial_days_left': 0.5,
      }, now: DateTime(2026, 12, 19));
      expect(status.daysLeft, 1);
      expect(status.expired, isFalse);
      final bad = TrialStatus.fromEntitlements({
        'trial_until': 99999999999999999,
      }, now: DateTime(2026, 12, 19));
      expect(bad.trialUntil, isNull);
    });
  });

  group('sync models', () {
    test('touch 時間戳唔倒退、相等都 bump', () {
      final meta = SyncMeta();
      meta.touch('history', 'a', updatedAt: 5000);
      meta.touch('history', 'a', updatedAt: 4000);
      expect(meta.localUpdatedAt('history', 'a'), 5001);
      meta.touch('history', 'a', updatedAt: 5001);
      expect(meta.localUpdatedAt('history', 'a'), 5002);
    });

    test('超大 sync 項識別', () {
      final big = SyncItem(
        collection: 'settings',
        id: 'global:x',
        data: 'x' * (64 * 1024 + 1),
        updatedAt: 1,
      );
      final small = SyncItem(
        collection: 'settings',
        id: 'global:x',
        data: 'x',
        updatedAt: 1,
      );
      expect(syncItemDataTooLarge(big), isTrue);
      expect(syncItemDataTooLarge(small), isFalse);
    });

    test('模組版本負數段唔當新版', () {
      expect(isNewerModuleVersion('-1.0.0', '1.0.0'), isFalse);
    });
  });

  group('local store sync apply', () {
    test('同批多個 moduleSetting 同 favoriteTag 唔互相覆蓋', () async {
      final store = await openStore(const {}, temporaryFiles());
      await store.applySyncItems([
        const SyncItem(
          collection: 'settings',
          id: 'global:moduleSettings:hongguo:quality',
          data: 'hd',
          updatedAt: 1000,
        ),
        const SyncItem(
          collection: 'settings',
          id: 'global:moduleSettings:hanxiaoquan:quality',
          data: 'sd',
          updatedAt: 1001,
        ),
        SyncItem(
          collection: 'settings',
          id: 'user:favoriteTag:hongguo:热血',
          data: {'source': 'hongguo', 'tag': '热血', 'addedAt': 1},
          updatedAt: 1002,
        ),
        SyncItem(
          collection: 'settings',
          id: 'user:favoriteTag:hanxiaoquan:悬疑',
          data: {'source': 'hanxiaoquan', 'tag': '悬疑', 'addedAt': 2},
          updatedAt: 1003,
        ),
      ], epoch: store.profileEpoch);
      expect(store.moduleSettingsMap['hongguo']?['quality'], 'hd');
      expect(store.moduleSettingsMap['hanxiaoquan']?['quality'], 'sd');
      expect(store.isFavoriteTag('hongguo', '热血'), isTrue);
      expect(store.isFavoriteTag('hanxiaoquan', '悬疑'), isTrue);
    });

    test('tracking id 對唔上唔收，冇 state 收藏 markRead 唔冧', () async {
      final store = await openStore(const {}, temporaryFiles());
      final item = drama('1');
      await store.applySyncItems([
        SyncItem(
          collection: 'tracking',
          id: 'hongguo:other',
          data: {'drama': item.toJson()},
          updatedAt: 1000,
        ),
      ], epoch: store.profileEpoch);
      expect(store.isFavorite(item.id), isFalse);

      await store.applySyncItems([
        SyncItem(
          collection: 'tracking',
          id: item.id,
          data: {'drama': item.toJson()},
          updatedAt: 1001,
        ),
      ], epoch: store.profileEpoch);
      expect(store.isFavorite(item.id), isTrue);
      await store.markUpdatesRead(item.id);
      await store.refreshDramas([item]);
      expect(store.following(item.id), isNotNull);
    });
  });

  group('backup validate', () {
    Map<String, dynamic> backup(Map<String, dynamic> extra) => {
      'schema': 2,
      'app': 'zhenguojian',
      'library': {
        'history': [],
        'favorites': [],
        'followStates': {},
        'source': '',
        ...?extra.remove('library') as Map<String, dynamic>?,
      },
      ...extra,
    };

    test('tabOrder 重複、pinned 形狀壞、library 缺失都拒收', () async {
      final store = await openStore(const {}, temporaryFiles());
      expect(
        () => store.validateBackup(
          jsonEncode(
            backup({
              'tabOrder': ['explore', 'explore'],
            }),
          ),
        ),
        throwsFormatException,
      );
      expect(
        () => store.validateBackup(
          jsonEncode(backup({'pinnedSources': 'hongguo'})),
        ),
        throwsFormatException,
      );
      expect(
        () => store.validateBackup(
          jsonEncode({'schema': 2, 'app': 'zhenguojian'}),
        ),
        throwsFormatException,
      );
    });

    test('actressFollows 去重，壞行拒收', () async {
      final store = await openStore(const {}, temporaryFiles());
      final data = store.validateBackup(
        jsonEncode(
          backup({
            'library': {
              'actressFollows': [
                {'id': 'a', 'name': 'A'},
                {'id': 'a', 'name': 'A2'},
                {'id': 'b', 'name': 'B'},
              ],
            },
          }),
        ),
      );
      final follows = (data['library'] as Map)['actressFollows'] as List;
      expect(follows.length, 2);
      expect(
        () => store.validateBackup(
          jsonEncode(
            backup({
              'library': {
                'actressFollows': [
                  {'name': '冇 id'},
                ],
              },
            }),
          ),
        ),
        throwsFormatException,
      );
    });
  });
}

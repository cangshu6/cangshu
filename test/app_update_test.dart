import 'package:duanju_app/app_update.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('拆分架构 APK 的版本号还原为构建号', () {
    expect(baseBuildNumber('101'), 101);
    expect(baseBuildNumber('2101'), 101);
    expect(baseBuildNumber('4101'), 101);
    expect(baseBuildNumber(''), 0);
  });

  group('版本比較矩陣', () {
    test('v2.0.3 新過 2.0.2+223', () {
      expect(isNewerAppVersion('2.0.2+223', 'v2.0.3'), isTrue);
      expect(compareAppVersions('v2.0.3', '2.0.2+223'), greaterThan(0));
    });
    test('2.0.3+224 新過 v2.0.3（build 缺失當 0）', () {
      expect(isNewerAppVersion('v2.0.3', '2.0.3+224'), isTrue);
      expect(isNewerAppVersion('2.0.3+224', 'v2.0.3'), isFalse);
    });
    test('同版高 build 係新版，同 build 唔係', () {
      expect(isNewerAppVersion('2.0.3+224', '2.0.3+225'), isTrue);
      expect(isNewerAppVersion('2.0.3+224', '2.0.3+224'), isFalse);
      expect(compareAppVersions('2.0.3+224', 'v2.0.3+224'), 0);
    });
    test('semver 優先過 build', () {
      expect(isNewerAppVersion('2.0.9+999', '2.1.0'), isTrue);
      expect(isNewerAppVersion('2.1.0', '2.0.9+999'), isFalse);
    });
    test('壞格式回 null / 唔當新版', () {
      for (final bad in ['', '2.0', 'v2.0.3+', '2.0.3-beta', 'latest']) {
        expect(AppVersion.tryParse(bad), isNull, reason: bad);
        expect(compareAppVersions(bad, '2.0.3'), isNull, reason: bad);
        expect(isNewerAppVersion('2.0.2+223', bad), isFalse, reason: bad);
      }
    });
  });

  group('平台資產選擇', () {
    const assets = [
      AppUpdateAsset(
        name: 'hopeapp-2.0.3-armeabi-v7a.apk',
        url: '',
        size: 1,
        id: 11,
        platform: 'android',
        abi: 'armeabi-v7a',
      ),
      AppUpdateAsset(
        name: 'hopeapp-2.0.3-arm64-v8a.apk',
        url: '',
        size: 1,
        id: 12,
        platform: 'android',
        abi: 'arm64-v8a',
      ),
      AppUpdateAsset(
        name: 'hopeapp-2.0.3-x86_64.apk',
        url: '',
        size: 1,
        id: 13,
        platform: 'android',
        abi: 'x86_64',
      ),
      AppUpdateAsset(
        name: 'hopeapp-2.0.3-windows-x64.zip',
        url: '',
        size: 1,
        id: 14,
        platform: 'windows',
        abi: 'x64',
      ),
      AppUpdateAsset(
        name: 'hopeapp-2.0.3-windows-x64-setup.exe',
        url: '',
        size: 1,
        id: 15,
        platform: 'windows',
        abi: 'x64',
      ),
      AppUpdateAsset(
        name: 'hopeapp-2.0.3-ios-unsigned.ipa',
        url: '',
        size: 1,
        id: 16,
        platform: 'ios',
      ),
      AppUpdateAsset(
        name: 'hopeapp-2.0.3-macos-universal.dmg',
        url: '',
        size: 1,
        id: 17,
        platform: 'macos',
        abi: 'universal',
      ),
    ];

    test('Android 按裝置 ABI 揀', () {
      expect(
        selectPlatformAsset(
          assets,
          platform: 'android',
          androidAbis: const ['arm64-v8a', 'armeabi-v7a'],
        )?.id,
        12,
      );
      expect(
        selectPlatformAsset(
          assets,
          platform: 'android',
          androidAbis: const ['armeabi-v7a'],
        )?.id,
        11,
      );
      expect(
        selectPlatformAsset(
          assets,
          platform: 'android',
          androidAbis: const ['x86_64'],
        )?.id,
        13,
      );
    });

    test('Windows 揀 setup.exe 唔揀 zip；iOS/macOS 各揀啱', () {
      expect(selectPlatformAsset(assets, platform: 'windows')?.id, 15);
      expect(selectPlatformAsset(assets, platform: 'ios')?.id, 16);
      expect(selectPlatformAsset(assets, platform: 'macos')?.id, 17);
      expect(selectPlatformAsset(assets, platform: 'linux'), isNull);
    });

    test('舊形狀（冇 platform/abi 欄位）由檔名推', () {
      const legacy = [
        AppUpdateAsset(name: 'hopeapp-2.0.2-arm64-v8a.apk', url: '', size: 1),
        AppUpdateAsset(
          name: 'hopeapp-2.0.2-windows-x64-setup.exe',
          url: '',
          size: 1,
        ),
      ];
      expect(
        selectPlatformAsset(
          legacy,
          platform: 'android',
          androidAbis: const ['arm64-v8a'],
        )?.name,
        contains('arm64'),
      );
      expect(selectPlatformAsset(legacy, platform: 'windows'), isNotNull);
    });
  });
}

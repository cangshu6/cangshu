import 'dart:ffi';
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';

class AppUpdateAsset {
  const AppUpdateAsset({
    required this.name,
    required this.url,
    required this.size,
    this.digest = '',
    this.id = 0,
    this.platform = '',
    this.abi = '',
  });

  factory AppUpdateAsset.fromJson(Map<String, dynamic> json) => AppUpdateAsset(
    name: json['name'] as String? ?? '',
    url: json['url'] as String? ?? '',
    size: (json['size'] as num?)?.toInt() ?? 0,
    digest: json['digest'] as String? ?? '',
    id: (json['id'] as num?)?.toInt() ?? 0,
    platform: json['platform'] as String? ?? '',
    abi: json['abi'] as String? ?? '',
  );

  final String name;
  final String url;
  final int size;
  final String digest;

  /// 伺服器 release 資產 id（換簽名下載地址用）；0 = 未知。
  final int id;

  /// 伺服器申報平台（windows/android/ios/macos）；空 = 由檔名推。
  final String platform;

  /// Android ABI（arm64-v8a/armeabi-v7a/x86_64）；空 = 由檔名推。
  final String abi;

  AppUpdateAsset withUrl(String nextUrl) => AppUpdateAsset(
    name: name,
    url: nextUrl,
    size: size,
    digest: digest,
    id: id,
    platform: platform,
    abi: abi,
  );
}

class AppUpdate {
  const AppUpdate({
    required this.version,
    required this.url,
    this.assets = const [],
  });
  final String version;
  final String url;
  final List<AppUpdateAsset> assets;
}

/// App 版本（對外 semver＋內部 build）：比較一律行呢度，
/// (major, minor, patch, build) 字典序，build 缺失當 0。
/// 接受 `v2.0.3+224`、`2.0.3+224`、`v2.0.3`、`2.0.3`；
/// 其他格式回 null，唔好估。
class AppVersion implements Comparable<AppVersion> {
  const AppVersion(this.major, this.minor, this.patch, [this.build = 0]);

  final int major;
  final int minor;
  final int patch;
  final int build;

  static final _pattern = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?$');

  static AppVersion? tryParse(String raw) {
    final match = _pattern.firstMatch(raw.trim());
    if (match == null) return null;
    // 超長數字段 int.parse 會 throw；格式壞一律回 null，唔好
    // 俾伺服器一個壞版本字串整冧更新檢查。
    for (var group = 1; group <= 4; group++) {
      final part = match.group(group);
      if (part != null && part.length > 9) return null;
    }
    return AppVersion(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      match.group(4) == null ? 0 : int.parse(match.group(4)!),
    );
  }

  @override
  int compareTo(AppVersion other) {
    for (final (a, b) in [
      (major, other.major),
      (minor, other.minor),
      (patch, other.patch),
      (build, other.build),
    ]) {
      if (a != b) return a.compareTo(b);
    }
    return 0;
  }

  /// 正規化內部版本字串（2.0.3+224），忽略/顯示去重用。
  @override
  String toString() => '$major.$minor.$patch+$build';
}

/// 比較兩個版本字串；任一格式壞回 null。
int? compareAppVersions(String a, String b) {
  final left = AppVersion.tryParse(a);
  final right = AppVersion.tryParse(b);
  if (left == null || right == null) return null;
  return left.compareTo(right);
}

/// latest 係咪新過 current；格式壞當唔係新版（唔好彈假更新）。
bool isNewerAppVersion(String current, String latest) {
  final cmp = compareAppVersions(latest, current);
  return cmp != null && cmp > 0;
}

String _assetPlatform(AppUpdateAsset asset) {
  if (asset.platform.isNotEmpty) return asset.platform;
  final name = asset.name.toLowerCase();
  if (name.endsWith('.apk')) return 'android';
  if (name.endsWith('.exe')) return 'windows';
  if (name.endsWith('.zip') && name.contains('windows')) return 'windows';
  if (name.endsWith('.ipa')) return 'ios';
  if (name.endsWith('.dmg')) return 'macos';
  return '';
}

String _assetAbi(AppUpdateAsset asset) {
  if (asset.abi.isNotEmpty) return asset.abi;
  final name = asset.name.toLowerCase();
  for (final abi in const ['arm64-v8a', 'armeabi-v7a', 'x86_64']) {
    if (name.contains(abi)) return abi;
  }
  return '';
}

/// 平台資產選擇（唯一一份，StoreGate 同更新提示共用）：
/// Windows 揀 setup.exe；Android 按裝置 ABI 優先序揀 APK
/// （冇俾 ABI 就 arm64 > armeabi > x86_64）；iOS 揀 IPA；
/// macOS 揀 DMG。揀唔到回 null，唔好亂派其他平台包。
AppUpdateAsset? selectPlatformAsset(
  List<AppUpdateAsset> assets, {
  required String platform,
  List<String> androidAbis = const [],
}) {
  final mine = assets.where((a) => _assetPlatform(a) == platform).toList();
  if (mine.isEmpty) return null;
  switch (platform) {
    case 'windows':
      for (final asset in mine) {
        if (asset.name.toLowerCase().endsWith('-setup.exe')) return asset;
      }
      return null;
    case 'android':
      final order = androidAbis.isNotEmpty
          ? androidAbis
          : const ['arm64-v8a', 'armeabi-v7a', 'x86_64'];
      for (final abi in order) {
        for (final asset in mine) {
          if (_assetAbi(asset) == abi) return asset;
        }
      }
      // 通用包（冇申報 ABI、檔名冇 ABI）任何裝置都裝得，
      // 精確 ABI 揀唔到先用佢，唔好當冇更新包。
      for (final asset in mine) {
        if (_assetAbi(asset).isEmpty) return asset;
      }
      return null;
    case 'ios':
    case 'macos':
      return mine.first;
    default:
      return null;
  }
}

/// 而家部機嘅更新平台名（selectPlatformAsset 用）。
String currentUpdatePlatform() {
  if (Platform.isWindows) return 'windows';
  if (Platform.isAndroid) return 'android';
  if (Platform.isIOS) return 'ios';
  if (Platform.isMacOS) return 'macos';
  return '';
}

/// Android 裝置 ABI 優先序（跟行緊嘅 process ABI，拆分 APK
/// 要裝返同一 ABI 先覆蓋升級到）；非 Android 回空。
List<String> currentAndroidAbis() {
  if (!Platform.isAndroid) return const [];
  return switch (Abi.current()) {
    Abi.androidArm64 => const ['arm64-v8a', 'armeabi-v7a'],
    Abi.androidArm => const ['armeabi-v7a'],
    // x86 裝置裝唔到 ARM 包、32 位裝唔到 64 位包：寧願只揀
    // 通用包（selectPlatformAsset 後備），唔好派裝唔到嘅包。
    Abi.androidX64 => const ['x86_64'],
    Abi.androidIA32 => const [],
    _ => const [],
  };
}

int baseBuildNumber(String buildNumber) =>
    (int.tryParse(buildNumber) ?? 0) % 1000;

int? _cachedBuildNumber;

/// App 內部 build 號（pubspec +221 嗰個數字），同步伺服器
/// 逼更新門檻用，唔對外顯示。對外版本號係 2.0.0、2.0.1…
/// 咁落去，build 號照遞增（221、222…）。
/// 第一次攞要行 platform channel，之後用快取；攞唔到回 0
///（伺服器開咗檢查嗰陣會當成未知版本拒絕）。
Future<int> currentBuildNumber() async {
  final cached = _cachedBuildNumber;
  if (cached != null) return cached;
  try {
    final info = await PackageInfo.fromPlatform();
    return _cachedBuildNumber = baseBuildNumber(info.buildNumber);
  } catch (_) {
    return _cachedBuildNumber = 0;
  }
}

/// 完整內部版本（例如 2.0.0+221）：更新檢查比較用，build 號
/// 係比較基準（舊版 1.1.0+220 < 2.0.0+221，認到新版）。
/// 唔好直接顯示俾用戶，顯示用 [displayAppVersion]。
Future<String> currentAppVersion() async {
  final info = await PackageInfo.fromPlatform();
  return '${info.version}+${baseBuildNumber(info.buildNumber)}';
}

/// 對外顯示版本：剝走內部 build 號（2.0.0+221 → 2.0.0）。
/// App 介面／關於頁／更新提示只顯示呢個。
String displayAppVersion(String version) => version.trim().split('+').first;

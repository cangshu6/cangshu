import 'package:package_info_plus/package_info_plus.dart';

class AppUpdateAsset {
  const AppUpdateAsset({
    required this.name,
    required this.url,
    required this.size,
    this.digest = '',
  });

  factory AppUpdateAsset.fromJson(Map<String, dynamic> json) =>
      AppUpdateAsset(
        name: json['name'] as String? ?? '',
        url: json['url'] as String? ?? '',
        size: (json['size'] as num?)?.toInt() ?? 0,
        digest: json['digest'] as String? ?? '',
      );

  final String name;
  final String url;
  final int size;
  final String digest;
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
String displayAppVersion(String version) =>
    version.trim().split('+').first;

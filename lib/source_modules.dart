import 'models.dart';
import 'zh_script.dart';

class SourceModule {
  const SourceModule({
    required this.id,
    required this.name,
    this.version = '',
    this.description = '',
    this.hosts = const [],
    this.capabilities = const [],
    this.adult = false,
    this.coverAlign = '',
    this.imageDecrypt,
    this.imageDecrypts = const [],
    this.authUrl = '',
    this.libraryKinds = const [],
    this.auth,
    this.settings = const [],
    this.detailActions = const [],
    this.browserFetch = false,
    this.verifyUrl = '',
    this.coverAspect = '',
    this.live = false,
    this.livePublic = false,
    this.comic = false,
    this.image = false,
    this.novel = false,
    this.shortDrama = false,
    this.shortVideo = false,
    this.sameCodeVersions = false,
    this.baseUrl = '',
    this.installed = false,
    this.bundled = false,
    this.origin = '',
    this.scope = '',
    this.previous = '',
    this.token = '',
    this.error = '',
    this.encrypted = false,
    this.python = false,
    this.tvbox = false,
  });
  String get displayName => zhContent(name);

  factory SourceModule.fromJson(Map<String, dynamic> json) => SourceModule(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '',
    version: json['version'] as String? ?? '',
    description: json['description'] as String? ?? '',
    hosts: (json['hosts'] as List? ?? const []).whereType<String>().toList(),
    capabilities: (json['capabilities'] as List? ?? const [])
        .whereType<String>()
        .toList(),
    adult: json['adult'] == true,
    coverAlign: json['coverAlign'] as String? ?? '',
    imageDecrypt: ImageDecrypt.fromJsonOrNull(json['imageDecrypt']),
    imageDecrypts: ImageDecrypt.listFromJson(
      json['imageDecrypts'] ?? json['imageDecrypt'],
    ),
    authUrl: json['authUrl'] as String? ?? '',
    libraryKinds: LibraryKind.listFromJson(json['libraryKinds']),
    auth: ModuleAuth.fromJsonOrNull(json['auth']),
    settings: ModuleSetting.listFromJson(json['settings']),
    detailActions: ModuleDetailAction.listFromJson(json['detailActions']),
    browserFetch: json['browserFetch'] == true,
    verifyUrl: json['verifyUrl'] as String? ?? '',
    coverAspect: switch ((json['coverAspect'] as String? ?? '').trim()) {
      'portrait' => 'portrait',
      'landscape' => 'landscape',
      _ => '',
    },
    live: json['live'] == true,
    livePublic: json['live'] == true && json['livePublic'] == true,
    comic: json['comic'] == true,
    image: json['image'] == true,
    novel: json['novel'] == true,
    shortDrama: json['shortDrama'] == true,
    shortVideo: json['shortVideo'] == true,
    sameCodeVersions: json['sameCodeVersions'] == true,
    baseUrl: json['baseUrl'] as String? ?? '',
    installed: json['installed'] == true,
    bundled: json['bundled'] == true,
    origin: json['origin'] as String? ?? '',
    scope: json['scope'] as String? ?? '',
    encrypted: json['encrypted'] == true,
    previous: json['previous'] as String? ?? '',
    token: json['token'] as String? ?? '',
    error: json['error'] as String? ?? '',
    python: json['python'] == true,
    tvbox: json['tvbox'] == true,
  );
  final String id;
  final String name;
  final String version;
  final String description;
  final List<String> hosts;
  final List<String> capabilities;
  final bool adult;
  final String coverAlign;
  final ImageDecrypt? imageDecrypt;
  final List<ImageDecrypt> imageDecrypts;
  final String authUrl;
  final List<LibraryKind> libraryKinds;
  final ModuleAuth? auth;
  final List<ModuleSetting> settings;
  final List<ModuleDetailAction> detailActions;
  final bool browserFetch;
  final String verifyUrl;
  final String coverAspect;
  // 模組申報自己係直播源（live）同屬公開平台（livePublic）；
  // 語意同 SourceSite.live/livePublic。
  final bool live;
  final bool livePublic;
  final bool comic;
  // 圖片圖集源申報（image）：分組歸入「圖片」組，語意同
  // SourceSite.image。
  final bool image;
  // 小說源申報（novel）：分組歸入「小說」組，語意同
  // SourceSite.novel。
  final bool novel;
  // 短劇源申報（shortDrama）：分組歸入「短劇」組，語意同
  // SourceSite.shortDrama。
  final bool shortDrama;
  // 同一番號多版本申報（sameCodeVersions）：語意同
  // SourceSite.sameCodeVersions。
  final bool sameCodeVersions;
  // 豎屏短視頻源申報（shortVideo）：入源開豎屏 feed，語意同
  // SourceSite.shortVideo。
  final bool shortVideo;
  final String baseUrl;
  final bool installed;

  /// 隨安裝包派送的內置模組（核心 bundled 目錄）：首次啟動自動
  /// 安裝，唔可以卸載（只可以停用），可以經商店更新。
  final bool bundled;

  /// 安裝來源（核心記錄）：store / builtin / local；空字串代表
  /// 舊安裝未記錄，要按商店索引推斷。同步同篩選功能只支援
  /// store/builtin，本機側載（local）模組一律排除。
  final String origin;
  final String scope;

  /// 檔案以帳號密鑰加密儲存（加密派送）：登入後先可用，登出後
  /// 顯示不可用。
  final bool encrypted;
  final bool python;
  final bool tvbox;

  /// 實際生效的登入方式（同 SourceSite.effectiveAuth 同一規則）：
  /// 有 auth 申報用申報；冇申報行舊模組 fallback（authUrl→手動
  /// 瀏覽器登入；account 能力＋固定 hosts→自動保存＋橋接；
  /// hosts 含 '*' 嘅自架伺服器型唔行瀏覽器 fallback）。
  ModuleAuth? get effectiveAuth {
    final declared = auth;
    if (declared != null) return declared;
    if (authUrl.isNotEmpty) {
      return ModuleAuth(type: 'browser', url: authUrl);
    }
    if (capabilities.contains('account') &&
        baseUrl.isNotEmpty &&
        !hosts.contains('*')) {
      return ModuleAuth(
        type: 'browser',
        url: baseUrl,
        saveMode: 'auto',
        bridge: true,
      );
    }
    return null;
  }

  final String previous;
  final String token;
  final String error;
}

class ModuleIndexEntry {
  const ModuleIndexEntry({
    required this.id,
    required this.name,
    required this.version,
    this.description = '',
    this.repo = '',
    this.tag = '',
    this.sha256 = const {},
    this.adult = false,
    this.comic = false,
    this.image = false,
    this.novel = false,
    this.shortDrama = false,
    this.shortVideo = false,
    this.sameCodeVersions = false,
    this.bundled = false,
    this.locked = false,
    this.encrypted = false,
  });
  factory ModuleIndexEntry.fromJson(Map<String, dynamic> json) =>
      ModuleIndexEntry(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        version: json['version'] as String? ?? '',
        description: json['description'] as String? ?? '',
        repo: json['repo'] as String? ?? '',
        tag: json['tag'] as String? ?? '',
        sha256: switch (json['sha256']) {
          final Map raw => {
            for (final entry in raw.entries)
              if (entry.key is String && entry.value is String)
                entry.key as String: entry.value as String,
          },
          _ => const {},
        },
        adult: json['adult'] == true,
        comic: json['comic'] == true,
        image: json['image'] == true,
        novel: json['novel'] == true,
        shortDrama: json['shortDrama'] == true,
        shortVideo: json['shortVideo'] == true,
        sameCodeVersions: json['sameCodeVersions'] == true,
        bundled: json['bundled'] == true,
        locked: json['locked'] == true,
        encrypted: json['encrypted'] == true,
      );
  final String id;
  final String name;
  final String version;
  final String description;
  final String repo;

  /// 模組發佈標籤（例如 v1.0.129）同逐檔 SHA256：經同步伺服器
  /// /store/file 下載時用嚟定位同驗證，公開倉庫路徑由核心處理。
  final String tag;
  final Map<String, String> sha256;
  final bool adult;

  /// 漫畫源申報（索引 comic 欄位）：模組頁分組用，漫畫組優先於
  /// 限制級組。舊索引冇此欄位時為 false。
  final bool comic;

  /// 圖片圖集源申報（索引 image 欄位）：模組頁分組用，圖片組
  /// 優先於漫畫/限制級組。舊索引冇此欄位時為 false。
  final bool image;

  /// 小說源申報（索引 novel 欄位）：模組頁分組用，小說組優先
  /// 於圖片/漫畫/限制級組。舊索引冇此欄位時為 false。
  final bool novel;

  /// 短劇源申報（索引 shortDrama 欄位）：模組頁分組用，短劇組
  /// 優先於限制級組。舊索引冇此欄位時為 false。
  final bool shortDrama;

  /// 同一番號多版本申報（索引 sameCodeVersions 欄位）：舊索引
  /// 冇此欄位時為 false。
  final bool sameCodeVersions;

  /// 豎屏短視頻源申報（索引 shortVideo 欄位）：入源開豎屏
  /// feed。舊索引冇此欄位時為 false。
  final bool shortVideo;
  final bool bundled;

  /// 伺服器按帳號權益計算的鎖定標記（限制級且未解鎖）：鎖定模組
  /// 只可瀏覽，撳下載會出贊助碼對話框。公開倉庫 fallback 時由
  /// 本地權益快取推算。
  final bool locked;

  /// 伺服器標記此模組檔案以帳號密鑰加密派送（限制級模組）：下載
  /// 後以密文落盤，核心用帳號密鑰喺記憶體解密。舊索引冇此欄位
  /// 時為 false。
  final bool encrypted;

  ModuleIndexEntry copyWith({bool? locked}) => ModuleIndexEntry(
    id: id,
    name: name,
    version: version,
    description: description,
    repo: repo,
    tag: tag,
    sha256: sha256,
    adult: adult,
    comic: comic,
    image: image,
    novel: novel,
    shortDrama: shortDrama,
    shortVideo: shortVideo,
    sameCodeVersions: sameCodeVersions,
    bundled: bundled,
    locked: locked ?? this.locked,
    encrypted: encrypted,
  );
}

class ModuleStore {
  const ModuleStore(this.entries, {this.warning = ''});
  final List<ModuleIndexEntry> entries;
  final String warning;
}

bool isNewerModuleVersion(String latest, String installed) {
  List<int>? parse(String version) {
    final parts = version.split('.').map(int.tryParse).toList();
    return parts.length == 3 && parts.every((part) => part != null && part >= 0)
        ? parts.cast<int>()
        : null;
  }

  final next = parse(latest);
  final current = parse(installed);
  if (next == null) return false;
  if (current == null) return latest != installed;
  for (var index = 0; index < 3; index++) {
    if (next[index] != current[index]) return next[index] > current[index];
  }
  return false;
}

const moduleCapabilityNames = {
  'search': '搜索',
  'account': '账号登录',
  'suggestions': '搜索联想',
  'recommendations': '推荐',
  'danmaku': '弹幕',
  'devices': '设备注册',
  'rankings': '榜单',
  'seasons': '分季',
  'cover': '封面',
  'metadata': '补充信息',
  'catalogState': '目录状态',
  'library': '收藏同步',
  'comic': '漫画阅读',
  'novel': '小说阅读',
};

String? missingSourceHint(Map<String, int> counts, String unit) {
  final total = counts.values.fold(0, (sum, count) => sum + count);
  return total == 0 ? null : '有 $total $unit来自未安装的站源，在 我的 › 模块 安装后恢复显示';
}

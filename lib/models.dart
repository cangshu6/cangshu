import 'dart:convert';

import 'zh_script.dart';

const hongguoSourceId = 'hongguo';

bool validSourceId(String id) => RegExp(r'^[a-z0-9_-]{1,64}$').hasMatch(id);

/// 模組在 manifest 申報的一個帳號收藏種類（libraryKinds）：
/// id 是 libraryItems 的 kind 參數，name 是追劇頁子頁標籤，
/// style 是渲染方式（'cover' 標準封面卡格／'avatar' 圓形頭像格）。
/// id='favorites' 是協議約定的同步/寫入 kind（拉取存 site list＋
/// 詳情頁收藏掣 write-through 對象），其餘 kind 即時攞、不存檔。
class LibraryKind {
  const LibraryKind({
    required this.id,
    required this.name,
    this.style = 'cover',
  });

  factory LibraryKind.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] as String? ?? '').trim();
    final name = (json['name'] as String? ?? '').trim();
    return LibraryKind(
      id: id,
      name: name.isEmpty ? id : name,
      style: (json['style'] as String? ?? '').trim() == 'avatar'
          ? 'avatar'
          : 'cover',
    );
  }

  final String id;
  final String name;
  final String style;

  bool get isFavorites => id == 'favorites';
  bool get isAvatar => style == 'avatar';

  static List<LibraryKind> listFromJson(Object? value) {
    final seen = <String>{};
    return [
      for (final row in value as List? ?? const [])
        if (row is Map) LibraryKind.fromJson(Map<String, dynamic>.from(row)),
    ].where((kind) => kind.id.isNotEmpty && seen.add(kind.id)).toList();
  }
}

/// 模組在 manifest 申報的登入方式（auth）：type 決定登入入口
/// 形態——'browser' 瀏覽器登入（url 登入頁、saveMode
/// 'auto'/'manual'、bridge 保存後登記橋接與否）、'form' 表格
/// 登入（fields 申報欄位，值經 sourceAccount('login', ...) 交
/// 模組）、'captcha' 滑塊驗證碼登入（registerUrl 可選註冊頁）、
/// 'qr' 掃碼登入（模組出 authQr/authQrPoll/authQrCancel，
/// app 彈二維碼對話框輪詢，確認後經 setCookies 寫回模組）。
class ModuleAuth {
  const ModuleAuth({
    required this.type,
    this.url = '',
    this.saveMode = 'manual',
    this.bridge = false,
    this.label = '',
    this.fields = const [],
    this.registerUrl = '',
    this.localStorageKeys = const [],
  });

  factory ModuleAuth.fromJson(Map<String, dynamic> json) => ModuleAuth(
    type: (json['type'] as String? ?? '').trim(),
    url: (json['url'] as String? ?? '').trim(),
    saveMode: (json['saveMode'] as String? ?? '').trim() == 'auto'
        ? 'auto'
        : 'manual',
    bridge: json['bridge'] == true,
    label: (json['label'] as String? ?? '').trim(),
    fields: ModuleAuthField.listFromJson(json['fields']),
    registerUrl: (json['registerUrl'] as String? ?? '').trim(),
    localStorageKeys: localStorageKeysFromJson(json['localStorage']),
  );

  /// 解析 auth.localStorage 申報（browser 登入時要一併擷取的
  /// localStorage key 清單）：只認字串、去空白、丟空值、去重、
  /// 單 key 最長 128 字元、最多 16 個。站方用 Bearer JWT 認證
  /// 而 token 存 localStorage（非 Cookie）時申報；保存登入時
  /// App 讀取這些 key 的值，跟 Cookie 一齊交回模組。
  static List<String> localStorageKeysFromJson(Object? value) {
    if (value is! List) return const [];
    final seen = <String>{};
    final keys = <String>[];
    for (final row in value) {
      if (row is! String) continue;
      final key = row.trim();
      if (key.isEmpty || key.length > 128 || !seen.add(key)) continue;
      keys.add(key);
      if (keys.length >= 16) break;
    }
    return keys;
  }

  static ModuleAuth? fromJsonOrNull(Object? value) {
    if (value is! Map) return null;
    final auth = ModuleAuth.fromJson(Map<String, dynamic>.from(value));
    return auth.isValid ? auth : null;
  }

  final String type;
  final String url;
  final String saveMode;
  final bool bridge;
  final String label;
  final List<ModuleAuthField> fields;
  final String registerUrl;

  /// browser 登入保存時要一併擷取的 localStorage key 清單
  /// （manifest auth.localStorage 申報）；空 = 只擷取 Cookie，
  /// 行為跟以往一樣。
  final List<String> localStorageKeys;

  bool get isBrowser => type == 'browser';
  bool get isForm => type == 'form';
  bool get isCaptcha => type == 'captcha';
  bool get isQr => type == 'qr';
  bool get isValid =>
      isBrowser || isCaptcha || isQr || (isForm && fields.isNotEmpty);
  bool get autoSave => saveMode == 'auto';
  String get entryLabel => label.isNotEmpty
      ? label
      : isQr
      ? zh('扫码登录')
      : (autoSave ? zh('浏览器验证') : zh('登录'));
}

/// 表格登入的一個欄位申報：id 是交畀模組的 payload key，
/// label 是顯示名，type 只認 'text'/'password'。
class ModuleAuthField {
  const ModuleAuthField({
    required this.id,
    required this.label,
    this.type = 'text',
    this.required = false,
    this.hint = '',
  });

  factory ModuleAuthField.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] as String? ?? '').trim();
    final label = (json['label'] as String? ?? '').trim();
    return ModuleAuthField(
      id: id,
      label: label.isEmpty ? id : label,
      type:
          (json['type'] as String? ?? '').trim() ==
              'pass'
                  'word'
          ? 'pass'
                'word'
          : 'text',
      required: json['required'] == true,
      hint: (json['hint'] as String? ?? '').trim(),
    );
  }

  final String id;
  final String label;
  final String type;
  final bool required;
  final String hint;

  bool get isSecret =>
      type ==
      'pass'
          'word';

  static List<ModuleAuthField> listFromJson(Object? value) {
    final seen = <String>{};
    return [
      for (final row in value as List? ?? const [])
        if (row is Map)
          ModuleAuthField.fromJson(Map<String, dynamic>.from(row)),
    ].where((field) => field.id.isNotEmpty && seen.add(field.id)).toList();
  }
}

/// 模組在 manifest 申報的一個設定項（settings）：id 是
/// host.settings() 回傳物件的 key，label 是顯示名，type 只認
/// 'text'/'toggle'/'select'/'list'（list 是字串清單，逐行
/// 輸入、逐行刪除，值以 JSON 陣列存），defaultValue 是
/// 未設定時的預設值，options 是 select 的選項清單。
class ModuleSetting {
  const ModuleSetting({
    required this.id,
    required this.label,
    this.type = 'text',
    this.defaultValue,
    this.options = const [],
  });

  factory ModuleSetting.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] as String? ?? '').trim();
    final label = (json['label'] as String? ?? '').trim();
    var type = (json['type'] as String? ?? '').trim();
    if (type != 'toggle' && type != 'select' && type != 'list') type = 'text';
    final options = ModuleSettingOption.listFromJson(json['options']);
    if (type == 'select' && options.isEmpty) type = 'text';
    return ModuleSetting(
      id: id,
      label: label.isEmpty ? id : label,
      type: type,
      defaultValue: json['default'],
      options: options,
    );
  }

  final String id;
  final String label;
  final String type;
  final Object? defaultValue;
  final List<ModuleSettingOption> options;

  bool get isToggle => type == 'toggle';
  bool get isSelect => type == 'select';
  bool get isList => type == 'list';

  static List<ModuleSetting> listFromJson(Object? value) {
    final seen = <String>{};
    return [
          for (final row in value as List? ?? const [])
            if (row is Map)
              ModuleSetting.fromJson(Map<String, dynamic>.from(row)),
        ]
        .where((setting) => setting.id.isNotEmpty && seen.add(setting.id))
        .toList();
  }
}

/// select 設定的一個選項：id 是存入的值，name 是顯示名。
class ModuleSettingOption {
  const ModuleSettingOption({required this.id, required this.name});

  factory ModuleSettingOption.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] as String? ?? '').trim();
    final name = (json['name'] as String? ?? '').trim();
    return ModuleSettingOption(id: id, name: name.isEmpty ? id : name);
  }

  final String id;
  final String name;

  static List<ModuleSettingOption> listFromJson(Object? value) {
    final seen = <String>{};
    return [
      for (final row in value as List? ?? const [])
        if (row is Map)
          ModuleSettingOption.fromJson(Map<String, dynamic>.from(row)),
    ].where((option) => option.id.isNotEmpty && seen.add(option.id)).toList();
  }
}

/// 模組在 manifest 申報的一個詳情頁自訂動作（detailActions）：
/// id 是呼叫模組 detailAction(id, drama) 的動作標識，label
/// 是掣名。
class ModuleDetailAction {
  const ModuleDetailAction({required this.id, required this.label});

  factory ModuleDetailAction.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] as String? ?? '').trim();
    final label = (json['label'] as String? ?? '').trim();
    return ModuleDetailAction(id: id, label: label.isEmpty ? id : label);
  }

  final String id;
  final String label;

  static List<ModuleDetailAction> listFromJson(Object? value) {
    final seen = <String>{};
    return [
      for (final row in value as List? ?? const [])
        if (row is Map)
          ModuleDetailAction.fromJson(Map<String, dynamic>.from(row)),
    ].where((action) => action.id.isNotEmpty && seen.add(action.id)).toList();
  }
}

/// 模組 manifest 申報的圖片解密（imageDecrypt／coverDecrypt
/// 映射）：核心封面下載後按 algorithm 解密（xor 頭 limit bytes；
/// aes-128-ecb／aes-ecb／aes-cbc 全圖或頭 limit bytes，limit
/// 須為 16 倍數）；未申報 null 照舊。同義詞 aes128ecb 正規化為
/// aes-128-ecb、aes-128-cbc 併入 aes-cbc，type 是 algorithm 別名。
/// 多條規則時每條帶 hosts，核心按封面 host 分流（見 Go
/// image_decrypt.go）；Dart 只保存申報，解密喺核心做。
class ImageDecrypt {
  const ImageDecrypt({
    required this.algorithm,
    required this.key,
    this.keyEncoding = 'utf8',
    this.limit = 0,
    this.iv = '',
    this.ivEncoding = '',
    this.padding = '',
    this.hosts = const [],
  });
  final String algorithm;
  final String key;
  final String keyEncoding;
  final int limit;
  final String iv;
  final String ivEncoding;
  final String padding;

  /// 呢條規則適用嘅封面 host；空 = 兜底規則。
  final List<String> hosts;

  static ImageDecrypt? fromJsonOrNull(Object? value) {
    if (value is! Map) return null;
    final json = Map<String, dynamic>.from(value);
    final raw = '${json['algorithm'] ?? json['type'] ?? ''}'
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[-_ ]'), '');
    final algorithm = switch (raw) {
      'xor' => 'xor',
      'aes128ecb' => 'aes-128-ecb',
      'aesecb' => 'aes-ecb',
      'aescbc' || 'aes128cbc' => 'aes-cbc',
      _ => '',
    };
    final key = '${json['key'] ?? ''}';
    final iv = '${json['iv'] ?? ''}';
    if (algorithm.isEmpty || key.isEmpty) return null;
    if (algorithm == 'aes-cbc' && iv.isEmpty) return null;
    final keyEncoding = '${json['keyEncoding'] ?? 'utf8'}';
    return ImageDecrypt(
      algorithm: algorithm,
      key: key,
      keyEncoding: keyEncoding,
      limit: json['limit'] is num ? (json['limit'] as num).toInt() : 0,
      iv: iv,
      ivEncoding: '${json['ivEncoding'] ?? keyEncoding}',
      padding: '${json['padding'] ?? ''}',
      hosts: [
        ...(json['hosts'] as List? ?? const []).whereType<String>(),
        if (json['host'] is String && (json['host'] as String).isNotEmpty)
          json['host'] as String,
      ],
    );
  }

  /// 多條規則申報：接受陣列（每條物件）或單條物件，唔合法
  /// 嘅規則逐條跳過。核心 imageDecrypts 欄位行呢條路。
  static List<ImageDecrypt> listFromJson(Object? value) {
    if (value is List) {
      return [for (final row in value) ?fromJsonOrNull(row)];
    }
    final single = fromJsonOrNull(value);
    return single == null ? const [] : [single];
  }
}

class SourceSite {
  const SourceSite(
    this.id,
    this.name,
    this.description, {
    this.group = '',
    this.groupLabel = '',
    this.entryLabel = '',
    this.available = true,
    this.pagedSearch = false,
    this.searchSuggestions = false,
    this.recommends = false,
    this.danmaku = false,
    this.devices = false,
    this.account = false,
    this.metadata = false,
    this.library = false,
    this.adult = false,
    this.vipPrompt = true,
    this.coverAlign = '',
    this.imageDecrypt,
    this.imageDecrypts = const [],
    this.authUrl = '',
    this.libraryKinds = const [],
    this.baseUrl = '',
    this.hosts = const [],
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
    this.hasShortDrama = false,
    this.shortVideo = false,
    this.sameCodeVersions = false,
    this.download = true,
    this.origin = '',
    this.macCms = false,
    this.tabOnly = false,
  });
  factory SourceSite.fromJson(Map<String, dynamic> json) => SourceSite(
    stringValue(json['id']),
    stringValue(json['name']),
    stringValue(json['description']),
    group: stringValue(json['group']),
    groupLabel: stringValue(json['groupName']),
    entryLabel: stringValue(json['entryName']),
    available: json['available'] == true,
    pagedSearch: json['search'] == true,
    searchSuggestions: json['suggestions'] == true,
    recommends: json['recommendations'] == true,
    danmaku: json['danmaku'] == true,
    devices: json['devices'] == true,
    account: json['account'] == true,
    metadata: json['metadata'] == true,
    library: json['library'] == true,
    adult: json['adult'] == true,
    vipPrompt: json['vipPrompt'] != false,
    coverAlign: stringValue(json['coverAlign']),
    imageDecrypt: ImageDecrypt.fromJsonOrNull(json['imageDecrypt']),
    imageDecrypts: ImageDecrypt.listFromJson(
      json['imageDecrypts'] ?? json['imageDecrypt'],
    ),
    authUrl: stringValue(json['authUrl']),
    libraryKinds: LibraryKind.listFromJson(json['libraryKinds']),
    baseUrl: stringValue(json['baseUrl']),
    hosts: listValue(json['hosts']).whereType<String>().toList(),
    auth: ModuleAuth.fromJsonOrNull(json['auth']),
    settings: ModuleSetting.listFromJson(json['settings']),
    detailActions: ModuleDetailAction.listFromJson(json['detailActions']),
    browserFetch: json['browserFetch'] == true,
    verifyUrl: stringValue(json['verifyUrl']),
    coverAspect: switch (stringValue(json['coverAspect']).trim()) {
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
    hasShortDrama: json['hasShortDrama'] == true,
    shortVideo: json['shortVideo'] == true,
    sameCodeVersions: json['sameCodeVersions'] == true,
    // 模組 manifest 申報 download=false 先唔准下載（例如 Emby
    // 伺服器會封下載者）；未申報預設容許。
    download: json['download'] != false,
    origin: stringValue(json['origin']),
    macCms: json['maccms'] == true,
    tabOnly: json['tabOnly'] == true,
  );
  final String id;
  final String name;
  final String description;
  final String group;
  final String groupLabel;
  final String entryLabel;
  final bool available;
  final bool pagedSearch;
  final bool searchSuggestions;
  final bool recommends;
  final bool danmaku;
  final bool devices;
  final bool account;
  final bool metadata;
  // 模組有 library 能力：可提供站方個人收藏列表畀追劇同步引擎合併，
  // 並可將本地新增/移除推送回站方。
  final bool library;
  final bool adult;
  final bool vipPrompt;
  // 模組 manifest 申報的封面裁切方向（'right'/'left'/''），供封面組件決定
  // 橫幅封面在直身卡片的裁切位置；未申報時為空字串。
  final String coverAlign;
  final ImageDecrypt? imageDecrypt;
  final List<ImageDecrypt> imageDecrypts;
  // 模組 manifest 申報的瀏覽器登入/驗證頁地址；有此欄位且有 account
  // 能力時，模組頁顯示瀏覽器登入入口。未申報時為空字串。
  final String authUrl;
  // 模組 manifest 申報的帳號收藏種類清單（libraryKinds）；追劇頁
  // 「{來源} 收藏」tab 按申報順序生成子頁。未申報時為空，見
  // effectiveLibraryKinds 的向後相容預設。
  final List<LibraryKind> libraryKinds;
  // 模組 manifest 申報的站點主地址（baseUrl）同可訪問域名清單
  // （hosts）；舊模組登入 fallback 用 baseUrl 做登入頁地址。
  final String baseUrl;
  final List<String> hosts;
  // 模組 manifest 申報的登入方式（auth）；未申報時為 null，見
  // effectiveAuth 的向後相容 fallback。
  final ModuleAuth? auth;
  // 模組 manifest 申報的設定項清單（settings）；模組頁按申報
  // 生成設定入口同泛用設定頁。未申報時為空。
  final List<ModuleSetting> settings;
  // 模組 manifest 申報的詳情頁自訂動作（detailActions）；詳情頁
  // 按申報出掣。未申報時為空。
  final List<ModuleDetailAction> detailActions;
  // 模組申報攞頁要行瀏覽器橋接（browserFetch）：模組卡自動出
  // 「瀏覽器驗證」入口。
  final bool browserFetch;
  // 模組申報的瀏覽器驗證頁地址（verifyUrl）；核心
  // sourceChallengeURL 優先用申報值。
  final String verifyUrl;
  // 模組申報的封面卡預設比例（'portrait'/'landscape'/''）：
  // 該來源 tab 未有使用者 per-tab 設定時用此預設。
  final String coverAspect;
  // 模組申報自己係直播源（live）：已安裝後併入直播區來源清單
  // （平台用 categories()、房間用 catalogPage()、播放用
  // resolveMedia），探索頁來源清單唔再重複列出。未申報為 false。
  final bool live;
  // 模組申報直播源屬公開平台（livePublic）：綠色模式下仍可見；
  // 未申報（預設 false）跟成人源一樣喺綠色模式整源隱藏。
  final bool livePublic;
  // 模組申報自己係漫畫源（comic）：詳情頁改開漫畫閱讀器，章節
  // 用 comicPages 攞頁圖。未申報為 false。
  final bool comic;
  // 模組申報自己係圖片圖集源（image）：來源分組歸入「圖片」組
  // （優先於漫畫/限制級分組，adult 仍控制權益把關）；內容仍經
  // comicPages 攞圖、開圖片檢視器。未申報為 false。
  final bool image;
  // 模組申報自己係小說源（novel）：來源分組歸入「小說」組
  // （優先於圖片/漫畫/限制級分組，adult 仍控制權益把關）；
  // 詳情頁改開小說閱讀器，章節用 novelText 攞正文段落。
  // 未申報為 false。
  final bool novel;
  // 模組申報自己係短劇源（shortDrama）：來源分組歸入「短劇」組
  // （優先於限制級組，adult 仍控制權益把關）。未申報為 false。
  final bool shortDrama;
  // 模組申報自己有短劇分類（hasShortDrama）：正常影視模組唔歸入
  // 短劇組，但入短劇同名搜尋候選池。未申報為 false。
  final bool hasShortDrama;
  // 模組申報同一番號有多個版本（sameCodeVersions）：詳情頁經
  // relatedVersions 問同一模組攞同一番號嘅唔同版本（中文字幕、
  // 無碼破解等）。未申報為 false，詳情頁保留原有行為。
  final bool sameCodeVersions;
  // 模組申報自己係豎屏短視頻源（shortVideo）：探索/搜尋入源
  // 改開全屏豎屏 feed，唔經一般列表/詳情頁；數據仍經
  // catalogPage/resolveMedia。未申報為 false。
  final bool shortVideo;
  // 模組申報可唔可以下載（download）：false 時詳情/播放器
  // 隱藏下載入口，核心 enqueueDownloads 亦拒絕（例如 Emby
  // 伺服器會封下載者）。未申報為 true。
  final bool download;
  // 安裝來源（核心記錄）：store / builtin / local；空字串代表
  // 舊安裝未記錄。篩選功能只支援 store/builtin，local 模組的
  // filters 申報會被忽略（見 SourceCatalog）。
  final String origin;
  // 核心標記嘅 MacCMS 通用源（影視庫，伺服器管理、唔係模組）：
  // 影視庫範圍用嚟同伺服器清單快取取聯集。
  final bool macCms;
  // 核心標記嘅 tab 專用源（例如日本AV JavBus）：只喺自己嘅
  // 底部 tab 出現，唔入探索／多模組搜尋源清單。
  final bool tabOnly;

  /// 實際生效的收藏種類：有申報用申報；有 library 能力但冇申報
  /// 時預設只有 favorites（向後相容舊模組）；冇 library 能力回空。
  List<LibraryKind> get effectiveLibraryKinds => libraryKinds.isNotEmpty
      ? libraryKinds
      : library
      ? const [LibraryKind(id: 'favorites', name: '收藏')]
      : const [];

  /// 是否申報了協議約定的同步/寫入 kind（favorites）：冇申報時
  /// 唔出收藏掣、同步對該來源無動作。
  bool get hasFavoritesKind =>
      effectiveLibraryKinds.any((kind) => kind.isFavorites);

  /// 實際生效的登入方式：有 auth 申報用申報；冇申報行舊模組
  /// fallback——有 authUrl 嘅係帳號登入（手動保存、唔登記橋接，
  /// MissAV 現行行為）；有 account 能力但冇 authUrl 嘅係
  /// Cloudflare 驗證型（cf_clearance 自動保存＋登記橋接，登入頁
  /// 用 baseUrl）；hosts 含 '*'（使用者自架伺服器型模組）嘅冇
  /// 固定登入頁，唔行瀏覽器 fallback，要申報 form 先有入口；
  /// 其餘（冇 account 能力）回 null，唔出登入入口。
  ModuleAuth? get effectiveAuth {
    final declared = auth;
    if (declared != null) return declared;
    if (authUrl.isNotEmpty) {
      return ModuleAuth(type: 'browser', url: authUrl);
    }
    if (account && baseUrl.isNotEmpty && !hosts.contains('*')) {
      return ModuleAuth(
        type: 'browser',
        url: baseUrl,
        saveMode: 'auto',
        bridge: true,
      );
    }
    return null;
  }

  bool get onlineSearch => pagedSearch;

  /// 呢部作品係咪行短劇同名搜：成個模組係短劇源（shortDrama）
  /// 全部作品都行；正常影視模組申報有短劇分類（hasShortDrama）
  /// 就淨係短劇分類作品行，靠作品 category／tags 嘅分類名認
  /// （模組詳情 tags 慣例帶分類名，例如 PandFlix「短剧」）。
  /// 本地定商店安裝一樣，唔睇 origin。
  bool isShortDramaWork(Drama drama) {
    if (shortDrama) return true;
    if (!hasShortDrama) return false;
    bool isShortLabel(String label) {
      final text = label.trim();
      return text.contains('短剧') || text.contains('短劇');
    }

    return isShortLabel(drama.category) || drama.tags.any(isShortLabel);
  }

  String get groupId => group.isEmpty ? id : group;
  String get groupName => groupLabel.isEmpty ? name : groupLabel;
  String get entryName => entryLabel.isEmpty ? name : entryLabel;

  /// Display-only script-converted names (module-authored text may be
  /// Simplified or Traditional; follow the user's 繁簡 setting).
  /// Never use for ids, keys, matching or stored data.
  String get displayName => zhContent(name);
  String get displayGroupName => zhContent(groupName);
  String get displayEntryName => zhContent(entryName);

  static List<SourceSite> _installed = const [];
  static List<String> _order = const [];
  static List<SourceSite> _all = const [];
  static List<SourceSite> _available = const [];

  static void install(Iterable<SourceSite> sites) {
    _installed = List.unmodifiable(sites.where((site) => site.id.isNotEmpty));
    _arrange();
  }

  static void arrange(Iterable<String> order) {
    _order = List.unmodifiable(order);
    _arrange();
  }

  static void _arrange() {
    int rank(SourceSite site) {
      final index = _order.indexOf(site.id);
      return index < 0 ? _order.length + _installed.indexOf(site) : index;
    }

    _all = List.unmodifiable(
      [..._installed]..sort((a, b) => rank(a).compareTo(rank(b))),
    );
    _available = List.unmodifiable(_all.where((site) => site.available));
  }

  static List<SourceSite> get allValues => _all;
  static List<SourceSite> get values => _available;
  static bool isAvailable(String id) => _available.any((site) => site.id == id);
  static bool isKnown(String id) => _all.any((site) => site.id == id);
  static bool isAdult(String id) =>
      _all.any((site) => site.id == id && site.adult);
  static SourceSite byId(String id) => _all.firstWhere(
    (site) => site.id == id,
    orElse: () => SourceSite(id, id, '', available: false),
  );
}

class SourceGroup {
  const SourceGroup(this.id, this.name, this.sources);
  final String id;
  final String name;
  final List<SourceSite> sources;

  static List<SourceGroup> fromSources(Iterable<SourceSite> sources) {
    final groups = <String, List<SourceSite>>{};
    for (final source in sources) {
      (groups[source.groupId] ??= []).add(source);
    }
    return [
      for (final group in groups.entries)
        SourceGroup(group.key, group.value.first.groupName, group.value),
    ];
  }
}

/// 內容類型申報值：模組按分類（categories 回傳 kind）或逐件
/// （item kind）申報，app 按類型路由播放器／漫畫閱讀器／小說
/// 閱讀器。未申報為空，沿用站源級 comic/novel，舊模組唔使改。
String contentKindOf(Object? value) => switch (stringValue(value).trim()) {
  'video' || 'comic' || 'image' || 'novel' => stringValue(value).trim(),
  _ => '',
};

class CatalogCategory {
  const CatalogCategory(
    this.id,
    this.name, {
    this.local = false,
    this.kind = '',
  });
  static const all = CatalogCategory('', '全部');
  final String id;
  final String name;
  final bool local;
  final String kind;
  factory CatalogCategory.fromJson(Map<String, dynamic> json) =>
      CatalogCategory(
        stringValue(json['id']),
        stringOr(json['name'], '全部'),
        kind: contentKindOf(json['kind']),
      );
}

class CatalogFilterOption {
  const CatalogFilterOption(this.id, this.name);
  final String id;
  final String name;
  factory CatalogFilterOption.fromJson(Map<String, dynamic> json) =>
      CatalogFilterOption(stringValue(json['id']), stringValue(json['name']));
}

class CatalogFilterGroup {
  const CatalogFilterGroup(this.id, this.name, this.options);
  final String id;
  final String name;
  final List<CatalogFilterOption> options;
  factory CatalogFilterGroup.fromJson(Map<String, dynamic> json) =>
      CatalogFilterGroup(stringValue(json['id']), stringValue(json['name']), [
        for (final row in listValue(json['options']))
          if (row is Map) CatalogFilterOption.fromJson(mapValue(row)),
      ]);
}

int intValue(Object? value) =>
    value is num ? value.toInt() : int.tryParse('$value') ?? 0;

/// 模組／核心回傳嘅 JSON 欄位類型唔保證：字串欄位可能係數字
/// （例如 score）、列表可能唔係 List、row 可能唔係 Map。用安全
/// 轉換代替 `as String?`／`as List?`／`row as Map` cast，避免
/// 個別壞數據令成頁 parse 拋例外、release 版變灰屏。
String stringValue(Object? value) => switch (value) {
  String text => text,
  num number => '$number',
  bool flag => '$flag',
  _ => '',
};

String stringOr(Object? value, String fallback) =>
    value == null ? fallback : stringValue(value);

List<dynamic> listValue(Object? value) => value is List ? value : const [];

Map<String, dynamic> mapValue(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : const {};

class Drama {
  const Drama({
    required this.id,
    required this.source,
    required this.title,
    this.sourceId = '',
    this.description = '',
    this.cover = '',
    this.episodes = 0,
    this.category = '',
    bool? vip,
    this.heat = '',
    this.views = '',
    this.onlineDate = '',
    this.score = '',
    this.tags = const [],
    this.releaseStatus = '',
    this.badge = '',
    this.badges = const [],
    this.remark = '',
    this.openAsSearch = false,
    this.folder = false,
    this.comic = false,
    this.novel = false,
    this.kind = '',
    this.seriesId = '',
    this.seriesTitle = '',
    this.seriesSeasons = 0,
    this.peers = const [],
    this.images = const [],
    this.trailerUrl = '',
    this.diagnostic = '',
  }) : vipStatus = vip;
  final String id;
  final String source;
  final String sourceId;
  final String title;
  final String description;
  final String cover;
  final int episodes;
  final String category;
  final bool? vipStatus;
  bool get vip => vipStatus == true;
  final String heat;
  final String views;
  final String onlineDate;
  final String score;
  final List<String> tags;
  final String releaseStatus;
  final String badge;
  // 模組在目錄/搜尋項目上申報的版本標籤（例如中文字幕、無碼流出）：
  // 封面左上角小 pill 顯示，方便分辨同一部片的不同版本。邊啲 tag
  // 算版本標籤完全由模組決定，app 不寫死任何關鍵字。未申報時為空。
  final List<String> badges;
  // 模組在目錄項目上申報的附加文字（例如女優項目的影片數/出道年份）；
  // 只供有需要的介面顯示（如追劇頁女優格），不影響其他列表行為。
  final String remark;
  // 模組申報的導航標記：撳入此項目時改開搜尋頁（標題為搜尋詞），
  // 不入詳情頁。用於女優列表等「撳入即搜尋」項目。
  final bool openAsSearch;
  // 模組申報的文件夾標記：撳入此項目時開文件夾目錄頁（經
  // catalogPage 第三參數 opts.folder 傳文件夾 id），不入詳情頁。
  // 文件夾嘅 sourceId 慣例係 "folder:<id>"，app 剝走前綴傳 id
  // 俾模組。未申報時為 false。
  final bool folder;
  // 模組申報的漫畫標記：呢部係漫畫，詳情頁開漫畫閱讀器（唔入
  // 播放器），下載時當漫畫任務處理。同一模組可以同時有影片同
  // 漫畫項目；未申報時為 false，沿用站源級 comic 設定。
  final bool comic;
  // 模組申報的小說標記：呢部係小說，詳情頁開小說閱讀器（唔入
  // 播放器）。同一模組可以同時有影片同小說項目；未申報時為
  // false，沿用站源級 novel 設定。
  final bool novel;
  // 逐件內容類型（video/comic/image/novel）：分類申報或 item
  // 申報蓋章入嚟。video 明示時蓋過站源級 comic/novel。
  final String kind;
  bool get isComicKind =>
      kind == 'comic' || kind == 'image' || (kind.isEmpty && comic);
  bool get isImageKind => kind == 'image';
  bool get isNovelKind => kind == 'novel' || (kind.isEmpty && novel);

  /// 圖片圖集路由：逐件 kind=image 明示優先；冇逐件 kind 時跟
  /// 站源 manifest 嘅 image 申報。explicit comic/video 唔會俾
  /// image 站源蓋過，混合模組逐件類型仍然準確。
  bool get usesImageViewer {
    if (isImageKind) return true;
    if (kind.isNotEmpty) return false;
    return SourceSite.byId(source).image;
  }

  /// 集數單位：逐件 kind 優先，冇申報先跟站源級 comic／novel／
  /// image 申報。圖片「组」、漫畫「话」、小說「章」、影片「集」
  /// （簡體原文，顯示時經 zh()／zhContent() 轉繁簡）。
  String get episodeUnit {
    final site = SourceSite.byId(source);
    if (isNovelKind || (kind.isEmpty && site.novel)) return '章';
    if (usesImageViewer) return '组';
    if (isComicKind || (kind.isEmpty && site.comic)) return '话';
    return '集';
  }

  // 模組申報的系列標識：同一系列（例如同一部劇嘅多季）共用同一
  // seriesId，搜尋結果會將同 seriesId 嘅項目合併成一張卡。
  // seriesTitle 係系列名（唔帶季數後綴），合併卡用佢做標題。
  // 未申報時為空字串，行為不變。
  final String seriesId;
  final String seriesTitle;
  // 合併卡嘅季數（同 seriesId 項目數目）：只存在於搜尋結果嘅
  // 顯示合併入面，不寫進 toJson（同 peers 一樣不進本機存儲）。
  final int seriesSeasons;

  /// 跨源聚合搜索里其它站源的同一部剧。核心已改為平鋪回傳
  /// （每個站源的結果各自一條，peers 恆空）；此欄位只為相容
  /// 舊快照保留，界面會把帶 peers 的條目展開成獨立卡。
  /// 只存在于搜索会话的快照里，不写进 toJson（不进本机存储）。
  final List<Drama> peers;
  // 模組在 detail() 回傳的劇照 URL 列表（可選）：詳情頁封面下
  // 橫碌顯示、撳入全屏左右滑。未申報時為空。
  final List<String> images;
  // 模組在 detail() 回傳的公開預告片直鏈（可選）：詳情頁有
  // 先出「預告片」掣。未申報/登入牆攞唔到時為空。
  final String trailerUrl;
  // 模組在 detail() 回傳的診斷分類 token（可選，fix18）：
  // 日本AV詳情頁解析成人話顯示（來源域名／頁面登入狀態／
  // 預告片直鏈來源／保存 Cookie 數目等），俾用戶截圖睇邊
  // 一步斷。只含分類，唔含 Cookie 內容／帳號資料；唔寫入
  // toJson（唔入本機存儲／同步，避免過時診斷殘留）。
  final String diagnostic;
  String get releaseLabel => zh(switch (releaseStatus) {
    'finished' || 'completed' => '已完结',
    'ongoing' => '连载中',
    _ => '状态未知',
  });

  factory Drama.fromJson(Map<String, dynamic> json) => Drama(
    id: stringValue(json['id']),
    source: stringOr(json['source'], 'hongguo'),
    sourceId: stringValue(json['sourceId']),
    title: stringOr(json['title'], '短剧'),
    description: stringValue(json['description']),
    cover: stringValue(json['cover']),
    episodes: intValue(json['episodes']),
    category: stringValue(json['category']),
    vip: json['vip'] == true
        ? true
        : json['vip'] == false &&
              (json['source'] != 'huangdou' ||
                  intValue(json['metadataSchema']) >= 1)
        ? false
        : null,
    heat: stringValue(json['heat']),
    views: stringValue(json['views']),
    onlineDate: stringValue(json['onlineDate']),
    score: stringValue(json['score']),
    tags: [
      for (final tag in listValue(json['tags']))
        if (stringValue(tag).isNotEmpty) stringValue(tag),
    ],
    releaseStatus: stringValue(json['releaseStatus']),
    badge: stringValue(json['badge']),
    badges: [
      for (final badge in listValue(json['badges']))
        if (stringValue(badge).isNotEmpty) stringValue(badge),
    ],
    remark: stringValue(json['remark']),
    openAsSearch: json['openAsSearch'] == true,
    folder: json['folder'] == true,
    comic: json['comic'] == true,
    novel: json['novel'] == true,
    kind: contentKindOf(json['kind']),
    seriesId: stringValue(json['seriesId']),
    seriesTitle: stringValue(json['seriesTitle']),
    peers: [
      for (final row in listValue(json['peers']))
        if (row is Map) Drama.fromJson(mapValue(row)),
    ],
    images: [
      for (final row in listValue(json['images']))
        if (stringValue(row).isNotEmpty) stringValue(row),
    ],
    trailerUrl: stringValue(json['trailerUrl']),
    diagnostic: stringValue(json['diagnostic']),
  );
  Map<String, dynamic> toJson() => {
    'metadataSchema': 1,
    'id': id,
    'source': source,
    'sourceId': sourceId,
    'title': title,
    'description': description,
    'cover': cover,
    'episodes': episodes,
    'category': category,
    'vip': vipStatus,
    'heat': heat,
    'views': views,
    'onlineDate': onlineDate,
    'score': score,
    'tags': tags,
    'releaseStatus': releaseStatus,
    'badge': badge,
    if (badges.isNotEmpty) 'badges': badges,
    if (remark.isNotEmpty) 'remark': remark,
    if (openAsSearch) 'openAsSearch': true,
    if (folder) 'folder': true,
    if (comic) 'comic': true,
    if (novel) 'novel': true,
    if (kind.isNotEmpty) 'kind': kind,
    if (seriesId.isNotEmpty) 'seriesId': seriesId,
    if (seriesTitle.isNotEmpty) 'seriesTitle': seriesTitle,
    if (images.isNotEmpty) 'images': images,
    if (trailerUrl.isNotEmpty) 'trailerUrl': trailerUrl,
  };

  Drama copyWith({
    String? title,
    String? cover,
    bool? folder,
    bool? comic,
    bool? novel,
    String? kind,
    int? seriesSeasons,
    List<Drama>? peers,
  }) => Drama(
    id: id,
    source: source,
    sourceId: sourceId,
    title: title ?? this.title,
    description: description,
    cover: cover ?? this.cover,
    episodes: episodes,
    category: category,
    vip: vipStatus,
    heat: heat,
    views: views,
    onlineDate: onlineDate,
    score: score,
    tags: tags,
    releaseStatus: releaseStatus,
    badge: badge,
    badges: badges,
    remark: remark,
    openAsSearch: openAsSearch,
    folder: folder ?? this.folder,
    comic: comic ?? this.comic,
    kind: kind ?? this.kind,
    novel: novel ?? this.novel,
    seriesId: seriesId,
    seriesTitle: seriesTitle,
    seriesSeasons: seriesSeasons ?? this.seriesSeasons,
    peers: peers ?? this.peers,
    images: images,
    trailerUrl: trailerUrl,
    diagnostic: diagnostic,
  );

  Drama merge(Drama fresh) {
    if (id != fresh.id) return fresh;
    const genericCategories = {
      '短剧',
      '真人剧',
      '漫剧',
      'AI剧',
      'AI 剧',
      'AI短剧',
      'AI 短剧',
      'AI漫剧',
      'AI 漫剧',
    };
    return Drama(
      id: id,
      source: fresh.source.isEmpty ? source : fresh.source,
      sourceId: fresh.sourceId.isEmpty ? sourceId : fresh.sourceId,
      title: fresh.title.isEmpty || fresh.title == '短剧' ? title : fresh.title,
      description: fresh.description.isEmpty ? description : fresh.description,
      cover: fresh.cover.isEmpty || _sameImage(cover, fresh.cover)
          ? cover
          : fresh.cover,
      episodes: fresh.episodes > 0 ? fresh.episodes : episodes,
      category:
          fresh.category.isEmpty ||
              genericCategories.contains(fresh.category) &&
                  category.isNotEmpty &&
                  !genericCategories.contains(category)
          ? category
          : fresh.category,
      vip: fresh.vipStatus ?? vipStatus,
      heat: fresh.heat.isEmpty ? heat : fresh.heat,
      views: fresh.views.isEmpty ? views : fresh.views,
      onlineDate: fresh.onlineDate.isEmpty ? onlineDate : fresh.onlineDate,
      score: fresh.score.isEmpty ? score : fresh.score,
      tags: fresh.tags.isEmpty ? tags : fresh.tags,
      releaseStatus:
          fresh.releaseStatus.isEmpty || fresh.releaseStatus == 'unknown'
          ? releaseStatus
          : fresh.releaseStatus,
      badge: fresh.badge.isEmpty ? badge : fresh.badge,
      badges: fresh.badges.isEmpty ? badges : fresh.badges,
      remark: fresh.remark.isEmpty ? remark : fresh.remark,
      openAsSearch: fresh.openAsSearch || openAsSearch,
      comic: fresh.comic || comic,
      kind: fresh.kind.isNotEmpty ? fresh.kind : kind,
      novel: fresh.novel || novel,
      seriesId: fresh.seriesId.isEmpty ? seriesId : fresh.seriesId,
      seriesTitle: fresh.seriesTitle.isEmpty ? seriesTitle : fresh.seriesTitle,
      images: fresh.images.isEmpty ? images : fresh.images,
      trailerUrl: fresh.trailerUrl.isEmpty ? trailerUrl : fresh.trailerUrl,
      diagnostic: fresh.diagnostic,
    );
  }
}

/// 搜尋結果顯示清單：[mergeSeasons] 開就同系列合併成一張卡
/// （[mergeSeriesItems]）；關就逐條獨立顯示，用返各自標題、
/// 封面同集數，唔出「共 N 季」。原始結果唔受影響，開關
/// 即時切換只係重新分組，唔使重新搜尋。
List<Drama> searchDisplayItems(
  List<Drama> items, {
  required bool mergeSeasons,
}) => mergeSeasons ? mergeSeriesItems(items) : items;

/// 搜尋結果系列合併：同站源同 seriesId 嘅項目（例如同一部劇嘅
/// 多季）合併成一張卡，位置跟首個出現嘅項目，標題用 seriesTitle
/// （冇就用首個項目標題），seriesSeasons 記同組項目數目供介面
/// 顯示「共 N 季」。冇 seriesId 嘅項目原樣保留。只有一項嘅組
/// 唔算合併（seriesSeasons 保持 0），標題唔改。
List<Drama> mergeSeriesItems(List<Drama> items) {
  final counts = <String, int>{};
  for (final drama in items) {
    if (drama.seriesId.isEmpty) continue;
    final key = '${drama.source}\u0000${drama.seriesId}';
    counts[key] = (counts[key] ?? 0) + 1;
  }
  if (!counts.values.any((count) => count > 1)) return items;
  final seen = <String>{};
  final merged = <Drama>[];
  for (final drama in items) {
    if (drama.seriesId.isEmpty) {
      merged.add(drama);
      continue;
    }
    final key = '${drama.source}\u0000${drama.seriesId}';
    final count = counts[key]!;
    if (count < 2) {
      merged.add(drama);
      continue;
    }
    if (!seen.add(key)) continue;
    merged.add(
      drama.copyWith(
        title: drama.seriesTitle.isEmpty ? drama.title : drama.seriesTitle,
        seriesSeasons: count,
      ),
    );
  }
  return merged;
}

bool _sameImage(String a, String b) {
  if (a.isEmpty) return false;
  final left = Uri.tryParse(a);
  final right = Uri.tryParse(b);
  return left != null &&
      right != null &&
      left.hasAuthority &&
      left.host == right.host &&
      left.path == right.path;
}

class Episode {
  Episode(this.raw, int fallback)
    : id = stringValue(raw['id']),
      title = stringOr(raw['title'], '第$fallback集'),
      number = intValue(raw['currentEpisode']) > 0
          ? intValue(raw['currentEpisode'])
          : fallback,
      vip = raw['vip'] == true,
      vertical = raw['vertical'] is bool ? raw['vertical'] as bool : null,
      audio = raw['mediaType'] == 'audio';
  final Map<String, dynamic> raw;
  final String id;
  final String title;
  final int number;
  final bool vip;
  final bool? vertical;
  final bool audio;

  static final _numbered = RegExp(
    r'^(第|ep|e)?\s*\d+\s*[集章话話回期节節]?$',
    caseSensitive: false,
  );

  bool get named {
    final text = title.trim();
    return text.isNotEmpty && !_numbered.hasMatch(text);
  }

  /// 章節檔案地址（videoUrl 否則 pageUrl）：EPUB 小說用佢判斷
  /// 係咪 .epub 檔；普通小說章節就係空字串。
  String get fileUrl {
    final url = stringValue(raw['videoUrl']);
    return url.isNotEmpty ? url : stringValue(raw['pageUrl']);
  }

  String get label => named ? title.trim() : '第 $number 集';
}

bool episodesNamed(List<Episode> episodes) =>
    episodes.where((episode) => episode.named).length * 2 > episodes.length;

/// detail() 可選回傳的一位演員（主演陣容）：name 必填，avatar
/// （頭像 URL）與 role（飾演角色）可選，冇頭像時前端以首字佔位。
/// actor 為模組自知的演員參照（例如女優 slug）：有 actor 時撳演員
/// 開該演員作品目錄（分類 "actor:<actor>"），冇就以名搜尋。
class CastMember {
  const CastMember({
    required this.name,
    this.avatar = '',
    this.role = '',
    this.actor = '',
  });
  final String name;
  final String avatar;
  final String role;
  final String actor;

  factory CastMember.fromJson(Map<String, dynamic> json) => CastMember(
    name: stringValue(json['name']).trim(),
    avatar: stringValue(json['avatar']).trim(),
    role: stringValue(json['role']).trim(),
    actor: stringValue(json['actor']).trim(),
  );
}

class DramaDetail {
  DramaDetail(
    this.drama,
    this.episodes, {
    this.warning = '',
    this.seasons = const [],
    this.cast = const [],
  });
  final Drama drama;
  final List<Episode> episodes;
  final String warning;
  final List<DramaSeason> seasons;
  final List<CastMember> cast;

  DramaSeason? get nextSeason {
    final index = seasons.indexWhere((season) => season.drama.id == drama.id);
    return index < 0 || index + 1 >= seasons.length ? null : seasons[index + 1];
  }

  factory DramaDetail.fromJson(Map<String, dynamic> json) {
    final rows = listValue(json['chapters']);
    return DramaDetail(
      Drama.fromJson(mapValue(json['drama'])),
      [
        for (var i = 0; i < rows.length; i++)
          if (rows[i] is Map) Episode(mapValue(rows[i]), i + 1),
      ],
      warning: stringValue(json['warning']),
      cast: [
        for (final row in listValue(json['cast']))
          if (row is Map) CastMember.fromJson(mapValue(row)),
      ].where((member) => member.name.isNotEmpty).toList(),
    );
  }
}

class ComicPage {
  const ComicPage({required this.url, this.referer = '', this.bands = 0});
  final String url;
  final String referer;
  final int bands;

  factory ComicPage.fromJson(Map<String, dynamic> json) => ComicPage(
    url: stringValue(json['url']),
    referer: stringValue(json['referer']),
    bands: intValue(json['bands']),
  );
}

/// 小說一章的正文（novel 能力）：模組回傳明文段落，app 按次序
/// 渲染，顯示時跟全域繁簡設定轉換（zhContent，原文不改）。
/// nextId/prevId 為模組自知的相鄰章 id，可選。
class NovelChapter {
  const NovelChapter({
    required this.title,
    required this.paragraphs,
    this.nextId = '',
    this.prevId = '',
  });
  final String title;
  final List<String> paragraphs;
  final String nextId;
  final String prevId;

  factory NovelChapter.fromJson(Map<String, dynamic> json) => NovelChapter(
    title: stringValue(json['title']),
    paragraphs: listValue(json['paragraphs']).whereType<String>().toList(),
    nextId: stringValue(json['nextId']),
    prevId: stringValue(json['prevId']),
  );
}

class DramaSeason {
  const DramaSeason({required this.number, required this.drama});
  final int number;
  final Drama drama;

  String get label => '第$number季';

  bool get upcoming {
    final date = DateTime.tryParse(drama.onlineDate);
    if (date == null) return drama.episodes == 0;
    final now = DateTime.now();
    return date.isAfter(DateTime(now.year, now.month, now.day));
  }

  String? get onlineLabel {
    final date = DateTime.tryParse(drama.onlineDate);
    if (date == null) return null;
    String two(int value) => value.toString().padLeft(2, '0');
    final day = '${two(date.month)}-${two(date.day)}';
    return upcoming ? zh('$day 待上线') : zh('$day 上线');
  }

  factory DramaSeason.fromJson(Map<String, dynamic> json) => DramaSeason(
    number: json['number'] as int? ?? 0,
    drama: Drama.fromJson(Map<String, dynamic>.from(json['drama'] as Map)),
  );
}

class CatalogPage {
  CatalogPage(
    this.items, {
    this.hasMore = false,
    this.warning = '',
    this.page = 1,
    this.fresh = false,
  });
  final List<Drama> items;
  final bool hasMore;
  final String warning;
  final int page;
  final bool fresh;
  factory CatalogPage.fromJson(Map<String, dynamic> json) => CatalogPage(
    [
      for (final row in listValue(json['items']))
        if (row is Map) Drama.fromJson(mapValue(row)),
    ],
    hasMore: json['hasMore'] == true,
    warning: stringValue(json['warning']),
    page: intValue(json['page']) > 0 ? intValue(json['page']) : 1,
    fresh: json['fresh'] == true,
  );
}

/// 一轮跨源聚合搜索的增量快照。
/// 核心侧每个站源返回后都会更新快照，前端按 [id] 轮询即可看到结果陆续到位，
/// 不必等所有站源搜完；[pending] 是仍在搜的站源，[failures] 记录失败原因。
/// [items] 是各站源结果平铺后的列表（不按标题合并）：同一部剧在
/// 不同站源各出一条，副标题标明所属站源，点开直接进该源详情。
class SearchProgress {
  const SearchProgress({
    this.id = '',
    this.query = '',
    this.items = const [],
    this.sources = const [],
    this.pending = const [],
    this.failures = const {},
    this.warning = '',
    this.total = 0,
    this.done = 0,
    this.finished = false,
  });
  final String id;
  final String query;
  final List<Drama> items;

  /// 已成功返回的站源。
  final List<String> sources;

  /// 仍在搜索中的站源。
  final List<String> pending;
  final Map<String, String> failures;
  final String warning;
  final int total;
  final int done;
  final bool finished;

  bool get running => !finished;

  factory SearchProgress.fromJson(Map<String, dynamic> json) => SearchProgress(
    id: stringValue(json['search']),
    query: stringValue(json['query']),
    items: [
      for (final row in listValue(json['items']))
        if (row is Map) Drama.fromJson(mapValue(row)),
    ],
    sources: listValue(json['sources']).whereType<String>().toList(),
    pending: listValue(json['pending']).whereType<String>().toList(),
    failures: {
      for (final entry in mapValue(json['failures']).entries)
        entry.key: '${entry.value}',
    },
    warning: stringValue(json['warning']),
    total: intValue(json['total']),
    done: intValue(json['done']),
    finished: json['finished'] == true,
  );
}

/// 一條已下載嘅外掛字幕：label 顯示名（例如「中文」），path 係
/// app 快取入面嘅本地檔路徑（.srt／.ass）。模組喺 resolveMedia
/// 申報 subtitles，Go 側解析播放嗰陣下載；播放器經
/// SubtitleTrack.uri 載入，喺原有字幕選單入面一齊揀。
class ExternalSubtitle {
  const ExternalSubtitle({required this.label, required this.path});
  final String label;
  final String path;

  factory ExternalSubtitle.fromJson(Map<String, dynamic> json) =>
      ExternalSubtitle(
        label: stringValue(json['label']),
        path: stringValue(json['path']),
      );
}

class PlaybackPlan {
  const PlaybackPlan({
    required this.url,
    this.headers = const {},
    this.decryptionKey = '',
    this.quality = 0,
    this.qualities = const [],
    this.label = '',
    this.qualityLabels = const {},
    this.session = '',
    this.danmakuId = '',
    this.prefetchedBytes = 0,
    this.expiresAt = 0,
    this.routeIndex = 0,
    this.routeCount = 1,
    this.local = false,
    this.verify = '',
    this.subtitles = const [],
  });
  final String url;
  final Map<String, String> headers;
  final String decryptionKey;
  final int quality;
  final List<int> qualities;
  final String label;
  final Map<int, String> qualityLabels;
  final String session;
  final String danmakuId;
  final int prefetchedBytes;
  final int expiresAt;
  final int routeIndex;
  final int routeCount;
  final bool local;

  /// 非空表示这一集要先用浏览器完成验证；值是 browser:// 后面的短链地址。
  final String verify;

  /// 已下載嘅外掛字幕（label＋本地檔路徑）：未申報時為空。
  final List<ExternalSubtitle> subtitles;
  bool get hasAlternative => session.isNotEmpty && routeIndex + 1 < routeCount;
  factory PlaybackPlan.fromJson(Map<String, dynamic> json) => PlaybackPlan(
    url: json['url'] as String? ?? '',
    local: json['local'] == true,
    headers: (json['headers'] as Map? ?? {}).map(
      (key, value) => MapEntry(key.toString(), value.toString()),
    ),
    decryptionKey: json['decryptionKey'] as String? ?? '',
    quality: intValue(json['quality']),
    qualities: (json['qualities'] as List? ?? []).map(intValue).toSet().toList()
      ..sort((a, b) => b.compareTo(a)),
    label: json['label'] as String? ?? '',
    qualityLabels: (json['qualityLabels'] as Map? ?? {}).map(
      (key, value) => MapEntry(intValue(key), value.toString()),
    ),
    session: json['session'] as String? ?? '',
    danmakuId: json['danmakuId'] as String? ?? '',
    prefetchedBytes: intValue(json['prefetchedBytes']),
    expiresAt: intValue(json['expiresAt']),
    routeIndex: intValue(json['routeIndex']),
    routeCount: intValue(json['routeCount']) > 0
        ? intValue(json['routeCount'])
        : 1,
    verify: json['verify'] as String? ?? '',
    subtitles: [
      for (final row in listValue(json['subtitles']))
        if (row is Map)
          ExternalSubtitle.fromJson(Map<String, dynamic>.from(row)),
    ],
  );
}

class WatchEntry {
  WatchEntry({
    required this.drama,
    required this.episode,
    required this.position,
    required this.duration,
    required this.updatedAt,
  });
  final Drama drama;
  final int episode;
  final double position;
  final double duration;
  final DateTime updatedAt;
  bool get finished =>
      duration > 1 && (position >= duration - 5 || position >= duration * .95);
  Map<String, dynamic> toJson() => {
    'drama': drama.toJson(),
    'episode': episode,
    'position': position,
    'duration': duration,
    'updatedAt': updatedAt.toIso8601String(),
  };
  factory WatchEntry.fromJson(Map<String, dynamic> json) => WatchEntry(
    drama: Drama.fromJson(Map<String, dynamic>.from(json['drama'] as Map)),
    episode: intValue(json['episode']),
    position: (json['position'] as num?)?.toDouble() ?? 0,
    duration: (json['duration'] as num?)?.toDouble() ?? 0,
    updatedAt:
        DateTime.tryParse(json['updatedAt'].toString()) ?? DateTime(2000),
  );
}

/// 一批作品共用嘅集數單位：全部同一單位先用嗰個，混合類型
/// （例如下載清單同時有影片同圖片）跌返通用「集」。
String uniformEpisodeUnit(Iterable<Drama> dramas) {
  String? unit;
  for (final drama in dramas) {
    final next = drama.episodeUnit;
    if (unit == null) {
      unit = next;
    } else if (unit != next) {
      return '集';
    }
  }
  return unit ?? '集';
}

class DownloadJob {
  const DownloadJob({
    required this.id,
    required this.drama,
    required this.episode,
    required this.state,
    this.bytes = 0,
    this.total = 0,
    this.progress = 0,
    this.quality = 0,
    this.actualQuality = 0,
    this.error = '',
    this.created = 0,
    this.revision = 0,
    this.archived = false,
    this.kind = '',
    this.pagesDone = 0,
    this.pagesTotal = 0,
  });
  final int created;
  final int revision;
  final bool archived;
  final String kind;
  final int pagesDone;
  final int pagesTotal;
  bool get comic => kind == 'comic';

  /// 下載單位跟作品類型（圖片「组」／漫畫「话」／影片「集」）；
  /// 舊 job 嘅 drama 可能冇 kind，靠 job kind=comic 後備出「话」。
  String get episodeUnit {
    final unit = drama.episodeUnit;
    return unit == '集' && comic ? '话' : unit;
  }

  final String id;
  final Drama drama;
  final Episode episode;
  final String state;
  final int bytes;
  final int total;
  final double progress;
  final int quality;
  final int actualQuality;
  final String error;
  bool get completed => state == 'completed';
  bool get active => state == 'queued' || state == 'downloading';
  bool get resumable => state == 'paused' || state == 'failed';
  bool get converting => state == 'converting';
  String get stateLabel => zh(switch (state) {
    'queued' => '等待下载',
    'downloading' => '正在下载',
    'converting' => '正在处理',
    'paused' => '已暂停',
    'failed' => '下载失败',
    'completed' => '已下载',
    'removing' => '正在取消',
    _ => '等待更新',
  });
  factory DownloadJob.fromJson(Map<String, dynamic> value) => DownloadJob(
    id: value['id'] as String? ?? '',
    drama: Drama.fromJson(Map<String, dynamic>.from(value['drama'] as Map)),
    episode: Episode(
      Map<String, dynamic>.from(value['chapter'] as Map),
      intValue(value['index']),
    ),
    state: value['state'] as String? ?? 'failed',
    bytes: intValue(value['bytes']),
    total: intValue(value['total']),
    progress: ((value['progress'] as num?)?.toDouble() ?? 0).clamp(0, 1),
    quality: intValue(value['quality']),
    actualQuality: intValue(value['actualQuality']),
    error: value['error'] as String? ?? '',
    created: intValue(value['created']),
    revision: intValue(value['revision']),
    archived: value['archived'] == true,
    kind: value['kind'] as String? ?? '',
    pagesDone: intValue(value['pagesDone']),
    pagesTotal: intValue(value['pagesTotal']),
  );
}

typedef DownloadConversion = ({String input, String key, String output});
typedef CastDevice = ({String id, String name});
typedef CastStatus = ({String state, double position, double duration});

List<Map<String, dynamic>> readJsonList(String? value) {
  try {
    return (jsonDecode(value ?? '[]') as List)
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  } catch (_) {
    return [];
  }
}

class FavoriteTag {
  const FavoriteTag({
    required this.source,
    required this.tag,
    required this.addedAt,
  });

  final String source;
  final String tag;
  final int addedAt;

  String get id => '$source:$tag';

  factory FavoriteTag.fromJson(Map<String, dynamic> json) => FavoriteTag(
    source: (json['source'] as String? ?? '').trim(),
    tag: (json['tag'] as String? ?? '').trim(),
    addedAt: intValue(json['addedAt']),
  );

  Map<String, dynamic> toJson() => {
    'source': source,
    'tag': tag,
    'addedAt': addedAt,
  };
}

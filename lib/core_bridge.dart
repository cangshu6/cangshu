import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'danmaku_models.dart';
import 'background_downloads.dart';
import 'bridge_restore.dart';
import 'local_store.dart';
import 'module_errors.dart';
import 'ranking_models.dart';
import 'cover_decoder.dart';
import 'catalog_updates.dart';
import 'download_collections.dart';
import 'resource_settings.dart';
import 'diary_service.dart';
import 'app_update.dart';
import 'webview_bridge.dart';
import 'captcha_account.dart';
import 'py_sources.dart';
import 'tvbox_sources.dart';
import 'source_modules.dart';
import 'zh_script.dart';

typedef _NativeRequest = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _DartRequest = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _NativeFree = Void Function(Pointer<Utf8>);
typedef _DartFree = void Function(Pointer<Utf8>);

String _nativeRequest(String body) {
  final DynamicLibrary library;
  if (Platform.isAndroid) {
    library = DynamicLibrary.open('libduanju_core.so');
  } else if (Platform.isWindows) {
    library = DynamicLibrary.open(
      path.join(path.dirname(Platform.resolvedExecutable), 'duanju_core.dll'),
    );
  } else if (Platform.isIOS || Platform.isMacOS) {
    library = DynamicLibrary.process();
  } else {
    throw UnsupportedError(zh('当前支持 Android、iOS、Windows 和 macOS'));
  }
  final request = library.lookupFunction<_NativeRequest, _DartRequest>(
    'DuanjuRequest',
  );
  final free = library.lookupFunction<_NativeFree, _DartFree>('DuanjuFree');
  final input = body.toNativeUtf8();
  Pointer<Utf8> output = nullptr;
  try {
    output = request(input);
    if (output == nullptr) {
      throw StateError(zh('本地核心没有返回结果'));
    }
    return output.toDartString();
  } finally {
    malloc.free(input);
    if (output != nullptr) {
      free(output);
    }
  }
}

abstract final class _NativeWorkers {
  static const _maxIdle = 8;
  static final _idle = <SendPort>[];

  static Future<Map<String, dynamic>> request(String body) async {
    final worker = _idle.isNotEmpty ? _idle.removeLast() : await _spawn();
    final reply = ReceivePort();
    worker.send((body, reply.sendPort));
    final (result, error, stack) =
        await reply.first as (Map<String, dynamic>?, Object?, StackTrace?);
    if (_idle.length < _maxIdle) {
      _idle.add(worker);
    } else {
      worker.send(null);
    }
    if (error != null) Error.throwWithStackTrace(error, stack!);
    return result!;
  }

  static Future<SendPort> _spawn() async {
    final ready = ReceivePort();
    await Isolate.spawn(_serve, ready.sendPort);
    return await ready.first as SendPort;
  }

  static void _serve(SendPort ready) {
    final requests = ReceivePort();
    ready.send(requests.sendPort);
    requests.listen((message) {
      if (message == null) return requests.close();
      final (body, reply) = message as (String, SendPort);
      try {
        reply.send((
          jsonDecode(_nativeRequest(body)) as Map<String, dynamic>,
          null,
          null,
        ));
      } catch (error, stack) {
        try {
          reply.send((null, error, stack));
        } catch (_) {
          reply.send((null, RemoteError('$error', '$stack'), stack));
        }
      }
    });
  }
}

class AppFailure implements Exception {
  // 統一遮蔽：核心錯誤原樣帶站源 URL／帳號路徑嗰陣，喺呢度
  // 收窄做「[地址]」先出街（搜尋／詳情／更新／商店共用）。
  AppFailure(String message, {this.code = ''})
    : message = maskErrorText(message);
  final String message;
  final String code;
  @override
  String toString() => message;
}

abstract class AppRepository {
  Future<ResourceSettings> resourceSettings() async => const ResourceSettings();
  Future<ResourceSettings> saveResourceSettings(
    ResourceSettings settings,
  ) async => throw AppFailure(zh('当前环境不支持资源设置'));
  final catalogUpdates = CatalogUpdates();

  /// 每個站源嘅目錄世代：模組安裝／更新／卸載嗰陣加一。
  /// SourceCatalog 用佢嚟判斷自己手上嘅 _library 係咪舊版模組
  /// 攞返嚟嘅——世代唔同就先清空再記新項目，否則 Drama.merge
  /// 會將舊集數／徽章合併入新目錄（見 source_catalog.dart）。
  final _catalogEpochs = <String, int>{};
  int catalogEpoch(String source) => _catalogEpochs[source] ?? 0;
  void bumpCatalogEpoch(String source) {
    _catalogEpochs[source] = catalogEpoch(source) + 1;
  }

  /// Bumped every time the core (re)installs the source registry
  /// (initialize, module install/uninstall, setModuleKey after the
  /// account key arrives). Pages that resolved a source before the
  /// registry was complete listen to this and retry instead of
  /// stranding on a 「当前版本不包含此站源」 empty state.
  final sourcesRevision = ValueNotifier<int>(0);
  Future<void> cancelPreload() async {}
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    bool adBlock = true,
  }) async => null;
  Future<List<CastDevice>> castDevices() async =>
      throw AppFailure(zh('当前环境不支持投屏'));
  Future<void> castPlay(
    CastDevice device,
    Drama drama,
    Episode episode, {
    int quality = 0,
    double position = 0,
  }) async => throw AppFailure(zh('当前环境不支持投屏'));
  Future<CastStatus> castStatus() async => throw AppFailure(zh('当前环境不支持投屏'));
  Future<void> castControl(String command, {double position = 0}) async {}
  Future<void> cancelDanmaku() async {}
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async => throw AppFailure(zh('当前环境不支持弹幕'));

  /// 只取消指定站源的目錄讀取（source 空＝全部）。探索頁換源／
  /// dispose 只取消自己站源，唔好全域取消誤殺其他 tab（例如
  /// 日本AV列表開 app 已在 IndexedStack 預載）。
  Future<void> cancelCatalog({String source = ''}) async {}
  Future<void> cancelSuggestions() async {}
  Future<void> cancelRecommendations({String source = ''}) async {}
  Future<Drama?> supplementMetadata(Drama drama) async => null;
  Future<List<DramaSeason>> seasons(Drama drama) async => const [];
  Future<Drama> followCheck(Drama drama) async => (await detail(drama)).drama;
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
    String lane = '',
  }) async => throw AppFailure(zh('当前环境不支持推荐'));
  Future<List<RankingBoard>> rankingBoards() async => const [];
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async => throw AppFailure(zh('当前环境不支持榜单'));
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
    String lane = '',
  }) async => const [];
  Future<List<CatalogFilterGroup>> catalogFilters(
    String source, {
    String category = '',
  }) async => const [];

  /// 跨源聚合搜索：启动一轮搜索并立刻返回首个快照，
  /// 之后用 [searchPoll] 增量取结果，无需等所有站源搜完。
  Future<SearchProgress> searchStart(
    List<String> sources,
    String query, {
    bool tagSearch = false,
  }) => throw AppFailure(zh('当前环境不支持跨站源搜索'));
  Future<SearchProgress> searchPoll(String id) =>
      throw AppFailure(zh('当前环境不支持跨站源搜索'));
  Future<void> searchCancel(String id) async {}
  bool get supportsSourceManagement => false;
  Future<List<SourceModule>> modules({String scope = ''}) async => const [];
  Future<ModuleStore> moduleIndex() async =>
      throw AppFailure(zh('当前环境不支持模块商店'));

  /// 只攞內置模組索引（唔上網）：商店閘門經伺服器攞線上索引時，
  /// 用嚟補返內置清單。
  Future<List<ModuleIndexEntry>> bundledIndex() async => const [];
  Future<SourceModule> prepareModule({
    String file = '',
    String url = '',
    String indexed = '',
    bool bundled = false,
    String scope = '',
  }) async => throw AppFailure(zh('当前环境不支持安装模块'));
  Future<String> installModule(
    String token, {
    String origin = '',
    String scope = '',
  }) async => throw AppFailure(zh('当前环境不支持安装模块'));
  Future<void> uninstallModule(String id, {String scope = ''}) async =>
      throw AppFailure(zh('当前环境不支持卸载模块'));

  /// 导入 TVBox 订阅地址到指定子软件（py 源+采集站+lives）。
  Future<TvBoxImportReport> importTvBoxSubscription(
    String url, {
    String scope = '',
  }) async => throw AppFailure(zh('当前环境不支持 TVBox 订阅'));

  /// 傳帳號模組密鑰（base64）俾核心解密加密派送的模組檔案；
  /// 空字串清除（登出）。預設環境唔支援時靜默忽略。
  Future<void> setModuleKey(String key) async {}

  /// 將伺服器 MacCMS 站源清單同步入核心動態註冊（唔經模組安裝）。
  /// 預設環境唔支援時靜默忽略。
  Future<void> syncMacCmsSources(List<Map<String, dynamic>> sources) async {}
  Map<String, int> missingSourceDownloads() => const {};
  Future<List<String>> suggestions(String source, String query) async =>
      const [];
  Future<Map<String, dynamic>> storage() async => {};
  Future<String> downloadDirectory() async =>
      (await storage())['directory'] as String? ?? '';
  Future<({String path, String reason})> moveDownloads(
    String directory,
  ) async => throw AppFailure(zh('当前环境不支持迁移'));
  Future<int> workLease(String id, String command) async => 0;
  Future<int> cacheBytes() async => 0;
  Future<void> clearCache() async => throw AppFailure(zh('当前环境不支持清理缓存'));
  Future<List<String>> deleteAllData() async =>
      throw AppFailure(zh('当前环境不支持删除数据'));
  bool get supportsDownloads => false;
  Future<List<DownloadJob>> downloads() async => [];
  Future<int> enqueueDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async => throw AppFailure(zh('当前环境不支持下载'));

  /// 將已下載漫畫一話打包成 CBZ，回傳檔案路徑。
  Future<String> exportComicCBZ(String jobId) async =>
      throw AppFailure(zh('当前环境不支持导出'));

  /// 開始上傳一個已下載任務到 WebDAV，回傳上傳 id；上傳喺背景做，
  /// 經 webdavUploadStatus 輪詢進度。
  Future<String> startWebDAVUpload(String jobId) async =>
      throw AppFailure(zh('当前环境不支持上传'));
  Future<Map<String, dynamic>> webdavUploadStatus(String uploadId) async =>
      throw AppFailure(zh('当前环境不支持上传'));
  Future<void> cancelWebDAVUpload(String uploadId) async {}
  Future<void> controlDownloads(String command, {String id = ''}) async {}
  Future<DownloadConversion> beginConversion(String id) async =>
      throw AppFailure(zh('当前环境不支持处理下载'));
  Future<void> finishConversion(String id, String result) async {}
  Future<DownloadBatchResult> controlDownloadBatch(
    String command,
    List<String> ids,
  ) async {
    final completed = <String>[], failures = <String, String>{};
    for (final id in ids.toSet()) {
      try {
        await controlDownloads(command, id: id);
        completed.add(id);
      } catch (error) {
        failures[id] = error.toString();
      }
    }
    return DownloadBatchResult(completed: completed, failures: failures);
  }

  Future<int> updateDownloadCollection(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) => enqueueDownloads(detail, episodes, quality: quality);
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async =>
      null;
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool adBlock = true,
  }) => resolve(drama, episode, quality: quality, adBlock: adBlock);
  Future<AppUpdate?> checkUpdate(String version) async => null;
  Future<bool> sourceDevices(String source, {bool register = false}) async =>
      true;

  /// 调用站源模块的 account(command, payload)，用于浏览器验证后回写 Cookie/UA。
  Future<Map<String, dynamic>> sourceAccount(
    String source,
    String command,
    Map<String, dynamic> payload,
  ) async => throw AppFailure(zh('当前版本不支持站源账号验证'));

  /// 掃碼登入（模組 manifest auth type='qr'）：三步直接對應模組
  /// JS 頂層 export authQr/authQrPoll/authQrCancel（Go 核心經
  /// QrAuthProvider 調用，唔經 account 轉發）。
  /// authQr 回 {image, token, expiresInSec, hint?}；
  /// authQrPoll 回 {status, cookies?, account?, message?}；
  /// authQrCancel 取消未完成的掃碼（模組未導出時核心吞錯回 ok）。
  Future<Map<String, dynamic>> authQr(String source) async =>
      throw AppFailure(zh('当前版本不支持扫码登录'));
  Future<Map<String, dynamic>> authQrPoll(String source, String token) async =>
      throw AppFailure(zh('当前版本不支持扫码登录'));
  Future<Map<String, dynamic>> authQrCancel(
    String source,
    String token,
  ) async => throw AppFailure(zh('当前版本不支持扫码登录'));

  /// 拉取站源模組站方個人收藏列表的一頁（library 能力），供追劇
  /// 同步引擎逐頁拉齊後與本地收藏做 diff 合併。
  Future<CatalogPage> libraryItems(
    String source, {
    String kind = 'favorites',
    int page = 1,
  }) async => throw AppFailure(zh('当前版本不支持收藏同步'));

  /// 將本地收藏的新增/移除推送回站方（library 能力）。模組未實作
  /// 寫入時拋 code 為 library_write_unsupported 的 AppFailure，
  /// 同步引擎保留本地狀態下次再試。
  Future<void> libraryWrite(
    String source,
    Drama drama, {
    String kind = 'favorites',
    required bool add,
  }) async => throw AppFailure(zh('当前版本不支持收藏同步'));

  /// 執行模組申報的詳情頁自訂動作（detailActions）：回
  /// {ok, message}，前端彈 snackbar。
  Future<Map<String, dynamic>> detailAction(
    String source,
    String actionId,
    Drama drama,
  ) async => throw AppFailure(zh('当前版本不支持此动作'));

  /// 問同一模組攞同一番號嘅唔同版本（manifest
  /// sameCodeVersions 申報、模組導出 relatedVersions）：回
  /// catalog-item 形狀嘅版本清單（已濾走當前呢項）。模組未
  /// 導出時回空清單，唔拋錯。
  Future<List<Drama>> relatedVersions(Drama drama) async => const [];

  /// 拉取漫畫一章的頁圖清單（comic 能力），按閱讀次序。
  Future<List<ComicPage>> comicPages(Drama drama, Episode episode) async =>
      throw AppFailure(zh('当前版本不支持漫画阅读'));

  /// 拉取小說一章的正文段落（novel 能力），按閱讀次序。
  Future<NovelChapter> novelText(Drama drama, Episode episode) async =>
      throw AppFailure(zh('当前版本不支持小说阅读'));

  /// 下載一本 EPUB（帶模組媒體授權），回本地快取路徑；解析喺
  /// Dart 側做（lib/ui/novel/epub_book.dart）。分集 URL 以
  /// .epub 結尾嘅小說項目先會用到。
  Future<String> downloadEpubFile(Drama drama, Episode episode) async =>
      throw AppFailure(zh('当前版本不支持小说阅读'));

  /// 攞一頁漫畫圖（核心負責下載、還原同快取），回本地檔案路徑。
  Future<String> comicPageImage(Drama drama, ComicPage page) async =>
      throw AppFailure(zh('当前版本不支持漫画阅读'));

  /// 將前端 LocalStore 的模組設定值成份同步入核心，供模組經
  /// host.settings() 讀取。
  Future<void> syncModuleSettings(
    Map<String, Map<String, dynamic>> values,
  ) async {}
  Future<CaptchaAccount> captchaAccount(String source) async =>
      const CaptchaAccount();
  Future<CaptchaChallenge> captchaChallenge(String source) async =>
      throw AppFailure(zh('当前版本不支持滑块验证登录'));
  Future<CaptchaAccount> captchaLogin(
    String source, {
    required String identifier,
    required String password,
    required String captchaId,
    required CaptchaTrack track,
  }) async => throw AppFailure(zh('当前版本不支持滑块验证登录'));
  Future<CaptchaAccount> captchaLogout(String source) async =>
      const CaptchaAccount();
  Future<void> initialize();
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
    Map<String, String> filters = const {},
    bool tagSearch = false,
  });
  Future<CatalogPage> cached(String source, {String category = ''});
  Future<String> cover(Drama drama, {bool force = false});
  bool coverCached(Drama drama) => false;
  String? knownCover(Drama drama) => null;

  /// [force] 跳過 90 秒詳情快取直接問核心（小說空章節重試用：
  /// 快取入面嗰份正係冇章節嗰份，唔繞過重試永遠攞返同一份）。
  Future<DramaDetail> detail(Drama drama, {bool force = false});
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool adBlock = true,
  });
  Future<PlaybackPlan> fallback(PlaybackPlan current);

  /// 切到第 [route] 条线路（从 0 开始）。核心只认识「下一条」，
  /// 这里沿 fallback 往前翻，翻不到就报错。
  Future<PlaybackPlan> selectRoute(PlaybackPlan current, int route) async {
    var plan = current;
    for (var step = 0; step <= 8 && plan.routeIndex != route; step++) {
      plan = await fallback(plan);
    }
    if (plan.routeIndex != route) {
      throw AppFailure(zh('线路切换失败，换一条试试'));
    }
    return plan;
  }

  Future<void> cancelPlayback();
  Future<void> release(String session);

  // ---- 人机验证桥接：站源需要 Cloudflare 校验时用它 ----
  /// 返回该站源建议打开的验证地址；没有可用地址时返回空串。
  Future<String> sourceChallengeUrl(String source) async => '';

  /// 登记 WebView 回环抓取端口与验证后的 Cookie / UA，核心之后会用它取页面。
  Future<void> registerWebViewBridge({
    required int port,
    required String url,
    required String source,
    String cookies = '',
    String userAgent = '',
  }) async {}

  /// 当前平台是否支持应用内浏览器完成人机验证。
  bool get supportsWebViewVerify => false;

  /// 打开应用内验证页，通过后把 Cookie / UA 交给核心。
  Future<bool> verifySource(String source, {bool manual = true}) async => false;

  /// [verifySource] 的詳細版（成功／無需驗證／跳過／逾時／取消／
  /// 不可用），供一鍵驗證排隊用；[timeout] 逾時自動收起、[progressLabel]
  /// 喺驗證頁標題顯示排隊進度並出「跳過」掣。
  Future<VerifyOutcome> verifySourceDetailed(
    String source, {
    Duration? timeout,
    String? progressLabel,
    bool manual = false,
  }) async => VerifyOutcome.unavailable;

  /// 按需驗證（+210 第 9 項）：開模組目錄／詳情攞頁之前叫一次。
  /// 預設實作唔做嘢；NativeRepository 實作見下面。
  Future<void> ensureVerified(String source) async {}
}

/// TMDB 內建源唔入 SourceSite 清單，追劇頁封面要行核心
/// cover 下載，授權閘唔可以一刀擋死。只豁免 TMDB 官方
/// 圖床封面：source 冒充 tmdb 指向任意 URL／任意源照擋，
/// detail／resolve 等其他動作唔豁免。
bool tmdbCoverAllowed(String source, String cover) {
  if (source != 'tmdb') return false;
  final uri = Uri.tryParse(cover.trim());
  return uri != null && uri.scheme == 'https' && uri.host == 'image.tmdb.org';
}

class NativeRepository extends AppRepository {
  /// 驗證有效期：同 AuthHub 一鍵驗證、BackgroundVerifier 一致，
  /// 超過呢個時間就算過期要重新驗。
  static const verifyStaleAfter = Duration(hours: 24);
  static final _coverDecoder = CoverDecoder();
  static final _coverPaths = <String, String>{};
  static final _comicPaths = <String, String>{};
  NativeRepository({this.background = false});
  final bool background;
  LocalStore? access;
  final _readOwner = DateTime.now().microsecondsSinceEpoch.toString();
  int _readSequence = 0;
  final _activeReads = <String, int>{};

  void _adminPermission() {
    if (access != null && access!.locked) {
      throw AppFailure(zh('记录已锁定'));
    }
  }

  @override
  Future<ResourceSettings> resourceSettings() async {
    _adminPermission();
    return ResourceSettings.fromJson(
      await _call({'action': 'resourceSettings'}),
    );
  }

  @override
  Future<ResourceSettings> saveResourceSettings(
    ResourceSettings settings,
  ) async {
    _adminPermission();
    return ResourceSettings.fromJson(
      await _call({
        'action': 'saveResourceSettings',
        'settings': settings.toJson(),
      }),
    );
  }

  // Maps an arbitrary string to a `_read` scope segment. The scope becomes
  // the Go read session, and validNativeRead only allows [0-9A-Za-z\-_:.]
  // — a module-controlled string such as a category id (MissAV's 素人) or
  // a filter option id (ikanbot's tv-热门) would otherwise make the whole
  // read fail with "請求標記無效" while the caller silently keeps stale
  // data. Safe strings pass through unchanged so scopes stay readable;
  // anything else becomes a short hash (the scope is only a read-stream
  // identity, so a hash distinguishes categories/options just as well).
  static String _scopeSegment(String value) {
    if (value.isEmpty) return '';
    var safe = true;
    for (var i = 0; i < value.length; i++) {
      final c = value.codeUnitAt(i);
      if (!(c >= 48 && c <= 57 ||
          c >= 97 && c <= 122 ||
          c >= 65 && c <= 90 ||
          c == 45 ||
          c == 95 ||
          c == 58 ||
          c == 46)) {
        safe = false;
        break;
      }
    }
    if (safe) return value;
    return 'h${sha256.convert(utf8.encode(value)).toString().substring(0, 16)}';
  }

  Future<Map<String, dynamic>> _read(
    String scope,
    Map<String, dynamic> input, {
    bool retryOnTimeout = true,
  }) async {
    final sequence = ++_readSequence;
    _activeReads[scope] = sequence;
    try {
      return await _call({
        ...input,
        'session': '$_readOwner:$scope',
        'sequence': sequence,
      });
    } on AppFailure catch (error) {
      // 弱網超時重試一次：遞迴調用會再 ++_readSequence，用新
      // sequence 起一個新讀取；retryOnTimeout=false 防無限遞迴。
      // 只重試 timeout，其他失敗（取消、站源錯誤等）直接拋出。
      if (retryOnTimeout && error.code == 'timeout') {
        return _read(scope, input, retryOnTimeout: false);
      }
      rethrow;
    } finally {
      if (_activeReads[scope] == sequence) _activeReads.remove(scope);
    }
  }

  /// 行 _call 唔行 _read 嘅唯讀請求（detail/seasons）：超時重試一次。
  Future<Map<String, dynamic>> _callRetryTimeout(
    Map<String, dynamic> input,
  ) async {
    try {
      return await _call(input);
    } on AppFailure catch (error) {
      if (error.code == 'timeout') return _call(input);
      rethrow;
    }
  }

  Future<void> _cancelReads(String prefix) =>
      _cancelReadsWhere((key) => key.startsWith(prefix));

  /// 只取消某站源的讀取：scope 形態 catalog-<source>[-lane...]，
  /// 用邊界配對，唔好俾 source 前綴撞名（javbus vs javbus2）誤殺。
  Future<void> _cancelSourceReads(String kind, String source) {
    if (source.isEmpty) return _cancelReads('$kind-');
    final exact = '$kind-$source';
    return _cancelReadsWhere(
      (key) => key == exact || key.startsWith('$exact-'),
    );
  }

  Future<void> _cancelReadsWhere(bool Function(String key) match) async {
    final reads = _activeReads.entries
        .where((entry) => match(entry.key))
        .toList();
    await Future.wait(
      reads.map((entry) async {
        try {
          await _call({
            'action': 'cancelRead',
            'session': '$_readOwner:${entry.key}',
            'sequence': entry.value,
          });
        } catch (_) {}
      }),
    );
  }

  @override
  Future<void> cancelDanmaku() => _cancelReads('danmaku');

  @override
  Future<void> cancelPreload() => _cancelReads('preload');

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    bool adBlock = true,
  }) async => PlaybackPlan.fromJson(
    await _read('preload', {
      'action': 'preload',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'adBlock': adBlock,
      'force': online || access?.canDownload == false,
    }),
  );

  @override
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async {
    if (plan.local || plan.session.isEmpty || plan.danmakuId.isEmpty) {
      throw AppFailure(zh('本集暂不支持弹幕'));
    }
    return DanmakuPage.fromJson(
      await _read('danmaku', {
        'action': 'danmaku',
        'playbackSession': plan.session,
        'startMs': startMs,
        'durationMs': durationMs,
      }),
      episodeId: plan.danmakuId,
      startMs: startMs,
      durationMs: durationMs,
    );
  }

  @override
  Future<List<CastDevice>> castDevices() async {
    final result = await _call({'action': 'cast', 'command': 'discover'});
    return [
      for (final row in (result['items'] as List? ?? []).whereType<Map>())
        (id: row['id'] as String? ?? '', name: row['name'] as String? ?? ''),
    ];
  }

  @override
  Future<void> castPlay(
    CastDevice device,
    Drama drama,
    Episode episode, {
    int quality = 0,
    double position = 0,
  }) async {
    await _call({
      'action': 'cast',
      'command': 'play',
      'device': device.id,
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'startMs': (position * 1000).round(),
    });
  }

  @override
  Future<CastStatus> castStatus() async {
    final result = await _call({'action': 'cast', 'command': 'status'});
    return (
      state: result['state'] as String? ?? 'stopped',
      position: intValue(result['positionMs']) / 1000,
      duration: intValue(result['durationMs']) / 1000,
    );
  }

  @override
  Future<void> castControl(String command, {double position = 0}) async {
    await _call({
      'action': 'cast',
      'command': command,
      'startMs': (position * 1000).round(),
    });
  }

  @override
  Future<void> cancelCatalog({String source = ''}) =>
      _cancelSourceReads('catalog', source);
  @override
  Future<void> cancelSuggestions() => _cancelReads('suggestions');
  @override
  Future<void> cancelRecommendations({String source = ''}) =>
      _cancelSourceReads('recommendations', source);

  @override
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
    String lane = '',
  }) async {
    _authorize(source);
    return CatalogPage.fromJson(
      await _read(
        'recommendations-$source-$genre${lane.isEmpty ? '' : '-$lane'}',
        {
          'action': 'recommendations',
          'source': source,
          'category': genre,
          'command': more ? 'more' : '',
          'force': force,
        },
      ),
    );
  }

  @override
  Future<Drama?> supplementMetadata(Drama drama) async {
    if (!SourceSite.byId(drama.source).metadata) return null;
    final result = await _read('metadata', {
      'action': 'metadata',
      'drama': drama.toJson(),
    });
    return Drama.fromJson(Map<String, dynamic>.from(result['drama'] as Map));
  }

  @override
  Future<Drama> followCheck(Drama drama) async {
    _authorize(drama.source);
    final result = await _call({
      'action': 'followCheck',
      'drama': drama.toJson(),
    });
    return Drama.fromJson(Map<String, dynamic>.from(result['drama'] as Map));
  }

  @override
  bool get supportsSourceManagement => true;

  @override
  Future<List<RankingBoard>> rankingBoards() async {
    final result = await _call({'action': 'rankingBoards'});
    return [
          for (final row in result['items'] as List? ?? [])
            RankingBoard.fromJson(Map<String, dynamic>.from(row as Map)),
        ]
        .where(
          (board) =>
              SourceSite.isAvailable(board.source) &&
              (access?.allowsSource(board.source) ?? true),
        )
        .toList();
  }

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async {
    _authorize(board.source);
    return RankingPage.fromJson(
      await _call({
        'action': 'rankings',
        'board': board.id,
        'page': page,
        'force': force,
      }),
    );
  }

  /// Cold-start guard: on first launch after an update the source
  /// registry may still be incomplete when a page resolves a
  /// source by id (encrypted modules register only after the
  /// account key arrives via setModuleKey). Wait briefly for the
  /// registry to gain [source] instead of failing immediately
  /// with 「当前版本不包含此站源」; gives up after the timeout so
  /// genuinely absent sources still error normally.
  Future<void> _awaitSource(String source) async {
    if (SourceSite.isAvailable(source)) return;
    final done = Completer<void>();
    void check() {
      if (SourceSite.isAvailable(source) && !done.isCompleted) {
        done.complete();
      }
    }

    sourcesRevision.addListener(check);
    try {
      await done.future.timeout(const Duration(seconds: 8), onTimeout: () {});
    } finally {
      sourcesRevision.removeListener(check);
    }
  }

  void _authorize(
    String source, {
    bool download = false,
    String coverUrl = '',
  }) {
    if (tmdbCoverAllowed(source, coverUrl)) {
      if (access?.locked == true) {
        throw AppFailure(zh('没有此操作权限'));
      }
      return;
    }
    if (!SourceSite.isAvailable(source)) {
      throw AppFailure(zh('当前版本不包含此站源'));
    }
    if (access == null) return;
    if (access!.locked ||
        !access!.allowsSource(source) ||
        download && !access!.canDownload) {
      throw AppFailure(zh('没有此操作权限'));
    }
  }

  void _downloadPermission() {
    if (access != null && (access!.locked || !access!.canDownload)) {
      throw AppFailure(zh('记录已锁定，仅支持在线观看'));
    }
  }

  @override
  Future<List<String>> suggestions(String source, String query) async {
    _authorize(source);
    final result = await _read('suggestions', {
      'action': 'suggestions',
      'source': source,
      'query': query,
    });
    return (result['items'] as List? ?? []).whereType<String>().toList();
  }

  @override
  Future<String> downloadDirectory() async {
    _downloadPermission();
    return (await _call({'action': 'downloadDirectory'}))['directory']
            as String? ??
        '';
  }

  @override
  Future<Map<String, dynamic>> storage() async {
    _downloadPermission();
    return _call({'action': 'storage'});
  }

  @override
  Future<({String path, String reason})> moveDownloads(String directory) async {
    _downloadPermission();
    await BackgroundDownloads.ensureStarted();
    await workLease('storage', 'start');
    try {
      final result = await _call({
        'action': 'moveDownloads',
        'directory': directory,
      });
      return (
        path: result['leftover'] as String? ?? '',
        reason: result['leftoverReason'] as String? ?? '',
      );
    } finally {
      await workLease('storage', 'end');
    }
  }

  @override
  Future<int> workLease(String id, String command) async => intValue(
    (await _call({
      'action': 'workLease',
      'jobId': id,
      'command': command,
    }))['count'],
  );

  @override
  Future<int> cacheBytes() async =>
      intValue((await _call({'action': 'cache'}))['bytes']);

  @override
  Future<void> clearCache() async {
    await _call({'action': 'clearCache'});
    _coverPaths.clear();
    _comicPaths.clear();
  }

  @override
  Future<List<String>> deleteAllData() async {
    await workLease('storage', 'start');
    try {
      final result = await _call({'action': 'deleteAllData'});
      return [
        for (final item in result['leftover'] as List? ?? const []) '$item',
      ];
    } catch (_) {
      await workLease('storage', 'end');
      rethrow;
    }
  }

  int _playbackSequence = DateTime.now().microsecondsSinceEpoch;
  (String, List<DownloadJob>) _downloadCache = ('', const []);
  List<DownloadJob> _visibleDownloads = const [];

  @override
  Future<AppUpdate?> checkUpdate(String version) async {
    final result = await _call({'action': 'checkUpdate', 'version': version});
    return result['available'] == true
        ? AppUpdate(
            version: result['version'] as String,
            url: result['url'] as String,
            assets: [
              for (final asset in result['assets'] as List? ?? const [])
                if (asset is Map)
                  AppUpdateAsset.fromJson(asset.cast<String, dynamic>()),
            ],
          )
        : null;
  }

  @override
  Future<bool> sourceDevices(String source, {bool register = false}) async =>
      (await _call({
        'action': 'sourceDevices',
        'source': source,
        if (register) 'command': 'register',
      }))['ready'] ==
      true;

  @override
  Future<Map<String, dynamic>> sourceAccount(
    String source,
    String command,
    Map<String, dynamic> payload,
  ) async {
    final result = await _call({
      'action': 'sourceAccount',
      'source': source,
      'command': command,
      'account': payload,
    });
    // fix15：登入／登出前後詳情內容唔同（例如 JavDB 登入後
    // 先有預告片），90 秒詳情快取唔清會繼續出登入前詳情。
    if (const {
      'setCookies',
      'clearCookies',
      'login',
      'logout',
    }.contains(command)) {
      _detailCache.removeWhere((key, _) => key.startsWith('$source\u0000'));
    }
    return result;
  }

  @override
  Future<Map<String, dynamic>> authQr(String source) =>
      _call({'action': 'authQr', 'source': source});

  @override
  Future<Map<String, dynamic>> authQrPoll(String source, String token) =>
      _call({'action': 'authQrPoll', 'source': source, 'token': token});

  @override
  Future<Map<String, dynamic>> authQrCancel(String source, String token) =>
      _call({'action': 'authQrCancel', 'source': source, 'token': token});

  @override
  Future<CatalogPage> libraryItems(
    String source, {
    String kind = 'favorites',
    int page = 1,
  }) async {
    final result = await _call({
      'action': 'libraryItems',
      'source': source,
      'kind': kind,
      'page': page,
    });
    return CatalogPage(
      [
        for (final row in result['items'] as List? ?? const [])
          Drama.fromJson(Map<String, dynamic>.from(row as Map)),
      ],
      hasMore: result['hasMore'] == true,
      page: page,
    );
  }

  @override
  Future<void> libraryWrite(
    String source,
    Drama drama, {
    String kind = 'favorites',
    required bool add,
  }) async {
    await _call({
      'action': 'libraryWrite',
      'source': source,
      'kind': kind,
      'command': add ? 'add' : 'remove',
      'drama': drama.toJson(),
    });
  }

  @override
  Future<Map<String, dynamic>> detailAction(
    String source,
    String actionId,
    Drama drama,
  ) async => _call({
    'action': 'detailAction',
    'source': source,
    'command': actionId,
    'drama': drama.toJson(),
  });

  @override
  Future<List<Drama>> relatedVersions(Drama drama) async {
    final result = await _call({
      'action': 'relatedVersions',
      'source': drama.source,
      'drama': drama.toJson(),
    });
    return [
      for (final row in result['items'] as List? ?? const [])
        if (row is Map) Drama.fromJson(Map<String, dynamic>.from(row)),
    ].where((version) => version.id != drama.id).toList();
  }

  @override
  Future<void> syncModuleSettings(
    Map<String, Map<String, dynamic>> values,
  ) async {
    await _call({'action': 'moduleSettings', 'moduleSettings': values});
  }

  @override
  Future<String> sourceChallengeUrl(String source) async {
    final result = await _call({
      'action': 'sourceChallengeUrl',
      'source': source,
    });
    return result['url'] as String? ?? '';
  }

  @override
  Future<void> registerWebViewBridge({
    required int port,
    required String url,
    required String source,
    String cookies = '',
    String userAgent = '',
  }) async {
    await _call({
      'action': 'webViewBridge',
      'index': port,
      'url': url,
      'source': source,
      'token': cookies,
      'device': userAgent,
    });
    // 持久記低呢個 source 需要橋接：冇申報 browserFetch 嘅模組
    // 撞挑戰驗證登記過之後，重啟 restore 當 browserFetch 處理，
    // 唔再跌返直連撞牆 loop。所有登記路（全屏驗證／無頭驗證／
    // BrowserAuth 保存）都經呢度，喺呢度記一次 cover 晒。
    if (source.isNotEmpty) {
      await access?.markBridgeNeeded(source);
    }
  }

  @override
  bool get supportsWebViewVerify => WebViewBridge.supported;

  @override
  Future<bool> verifySource(String source, {bool manual = true}) =>
      WebViewBridge.verifySource(this, source, manual: manual);

  @override
  Future<VerifyOutcome> verifySourceDetailed(
    String source, {
    Duration? timeout,
    String? progressLabel,
    bool manual = false,
  }) => WebViewBridge.verifySourceDetailed(
    this,
    source,
    timeout: timeout,
    progressLabel: progressLabel,
    manual: manual,
  );

  /// 按需驗證（+210 第 9 項）：用戶開模組目錄／詳情攞頁嗰陣，先
  /// 檢查 verifiedAt。24 小時內驗過就零延遲、零驗證直接行；未驗
  /// 過／已過期先跑一次靜默無頭驗證，全程唔出 UI；靜默過到（有
  /// clearance 或 noChallenge）就靜靜地 markVerified，之後原本
  /// 嗰次攞頁自動重試（呼叫方照常行 catalog／detail 就係重試）；
  /// 靜默探到互動挑戰就即時彈 _ChallengePage 畀用戶撳一次驗證框，
  /// 撳完靠現有 2 秒 poll 自動偵測 clearance、自動收起、自動儲存，
  /// 之後原本嗰次攞頁一樣自動重試，唔使用戶再撳「完成验证」。
  ///
  /// 只由 UI 入口叫（SourceCatalog.fetch／DramaDetails.load 等）：
  /// 追劇檢查、下一集詳情、背景下載等非用戶主動開模組嘅調用方
  /// 唔經呢度，唔會喺背景／播放途中彈驗證頁出嚟。同一源同時多個
  /// 請求只跑一次驗證（[_verifying] 守衛）。驗證本身失敗（無頭
  /// 出錯／用戶取消／逾時）唔拋錯，照行原本攞頁，失敗嗰陣自愈頁
  /// 會再兜（手動驗證掣＋403 補驗）。
  /// 在途驗證 job（源 → job 連參數）：參數唔同嘅請求唔可以
  /// 互相頂替，覆蓋判斷見 verifyJobCovers。
  final _verifying =
      <String,
          ({
            Future<void> job,
            bool restoreOnly,
            bool registerBridgeOnNoChallenge,
          })>{};

  @override
  Future<void> ensureVerified(String source) async {
    if (!WebViewBridge.supported) return;
    final store = access;
    if (store == null) return;
    // 參數唔同嘅在途 job 唔覆蓋自己嗰份嗰陣，等佢完再重新
    // 評估：狀態可能已經滿足（唔使再跑），仲未滿足就跑自己
    // 參數嗰份。唔可以等完就當自己嗰份做咗（例如 restore job
    // 唔彈驗證頁、或者無挑戰唔登記橋接）。
    while (true) {
      final site = SourceSite.byId(source);
      final at = store.verifiedAt(source);
      final loginSaved = store.loginSavedAt(source) != null;
      final authBridge = site.effectiveAuth?.bridge ?? false;
      // 決策見 bridge_restore.dart：已保存登入＋auth.bridge 模組、
      // 同 browserFetch＋verifiedAt 新鮮模組，重啟後橋接登記冇咗
      // 都要靜默重新登記，唔可以俾 verifiedAt 新鮮跳過，亦唔受
      // 背景自動驗證開關影響。
      final persistedBridgeNeeded = store.bridgeNeededAt(source) != null;
      final action = bridgeEnsureAction(
        browserFetch: site.browserFetch,
        hasVerifyUrl: site.verifyUrl.isNotEmpty,
        authBridge: authBridge,
        loginSaved: loginSaved,
        bridgeRegistered: WebViewBridge.isRegistered(source),
        verifiedFresh:
            at != null && DateTime.now().difference(at) < verifyStaleAfter,
        autoVerifyEnabled: store.backgroundAutoVerify,
        persistedBridgeNeeded: persistedBridgeNeeded,
      );
      if (action == BridgeEnsureAction.none) return;
      final restoreOnly = action == BridgeEnsureAction.restore;
      // restore 路：無挑戰頁都要登記橋接——登入型靠登入 Cookie
      // 渲染、browserFetch 型每頁靠橋接攞，唔登記恢復唔到。
      // verify 路（未驗／過期）維持原行為：一般 CF 模組無挑戰
      // 即直連可用，唔好改走串行橋接。
      final registerBridgeOnNoChallenge =
          (authBridge && loginSaved) ||
          (restoreOnly && (site.browserFetch || persistedBridgeNeeded));
      final ongoing = _verifying[source];
      if (ongoing != null) {
        final covers = verifyJobCovers(
          ongoingRestoreOnly: ongoing.restoreOnly,
          ongoingRegisterBridgeOnNoChallenge:
              ongoing.registerBridgeOnNoChallenge,
          restoreOnly: restoreOnly,
          registerBridgeOnNoChallenge: registerBridgeOnNoChallenge,
        );
        await ongoing.job;
        if (covers) return;
        continue;
      }
      final job = _verifyOnDemand(
        source,
        restoreOnly: restoreOnly,
        registerBridgeOnNoChallenge: registerBridgeOnNoChallenge,
      );
      _verifying[source] = (
        job: job,
        restoreOnly: restoreOnly,
        registerBridgeOnNoChallenge: registerBridgeOnNoChallenge,
      );
      try {
        await job;
      } finally {
        if (identical(_verifying[source]?.job, job)) {
          _verifying.remove(source);
        }
      }
      return;
    }
  }
  Future<void> _verifyOnDemand(
    String source, {
    bool restoreOnly = false,
    bool registerBridgeOnNoChallenge = false,
  }) async {
    final store = access;
    if (store == null) return;
    HeadlessVerifyOutcome outcome;
    try {
      outcome = await WebViewBridge.verifyHeadless(
        this,
        source,
        registerBridgeOnNoChallenge: registerBridgeOnNoChallenge,
      );
    } catch (_) {
      return;
    }
    switch (outcome) {
      case HeadlessVerifyOutcome.success:
      case HeadlessVerifyOutcome.noChallenge:
        await store.markVerified(source);
      case HeadlessVerifyOutcome.needsInteraction:
        // 靜默恢復路徑唔彈任何 UI：探到挑戰就安靜收起，之後
        // 攞頁失敗自愈頁會再兜（手動驗證入口）。
        if (restoreOnly) return;
        try {
          final result = await WebViewBridge.verifySourceDetailed(
            this,
            source,
            manual: false,
          );
          if (result == VerifyOutcome.success ||
              result == VerifyOutcome.noChallenge) {
            await store.markVerified(source);
          }
        } catch (_) {}
      case HeadlessVerifyOutcome.timedOut:
      case HeadlessVerifyOutcome.unavailable:
        break;
    }
  }

  void _accountPermission() {
    if (access != null && access!.locked) {
      throw AppFailure(zh('记录已锁定'));
    }
  }

  @override
  Future<CaptchaAccount> captchaAccount(String source) async =>
      CaptchaAccount.fromJson(
        await _call({'action': 'sourceAccount', 'source': source}),
      );

  @override
  Future<CaptchaChallenge> captchaChallenge(String source) async {
    _accountPermission();
    return CaptchaChallenge.fromJson(
      await _call({
        'action': 'sourceAccount',
        'source': source,
        'command': 'captcha',
      }),
    );
  }

  @override
  Future<CaptchaAccount> captchaLogin(
    String source, {
    required String identifier,
    required String password,
    required String captchaId,
    required CaptchaTrack track,
  }) async {
    _accountPermission();
    return CaptchaAccount.fromJson(
      await _call({
        'action': 'sourceAccount',
        'source': source,
        'command': 'login',
        'account': {
          'identifier': identifier,
          'password': password,
          'captchaId': captchaId,
          'track': track.toJson(),
        },
      }),
    );
  }

  @override
  Future<CaptchaAccount> captchaLogout(String source) async {
    _accountPermission();
    return CaptchaAccount.fromJson(
      await _call({
        'action': 'sourceAccount',
        'source': source,
        'command': 'logout',
      }),
    );
  }

  Future<Map<String, dynamic>> _call(Map<String, dynamic> input) async {
    try {
      final action = input['action'] as String;
      final unrestricted =
          {
            'initialize',
            'release',
            'cancelPlayback',
            'cancelRead',
            'updateSystemProxy',
            'moduleSettings',
          }.contains(action) ||
          action == 'workLease' && input['command'] == 'end' ||
          action == 'finishConversion' ||
          action == 'cast' && {'stop', 'active'}.contains(input['command']) ||
          action == 'lan' &&
              {
                'stop',
                'respond',
                'cancel',
                'disconnect',
              }.contains(input['command']);
      final epoch = access?.profileEpoch;
      if (!unrestricted && access?.locked == true)
        throw AppFailure(zh('记录已锁定'));
      if ({
        'catalog',
        'cached',
        'categories',
        'recommendations',
        'cachedRecommendations',
        'suggestions',
      }.contains(action)) {
        _authorize(input['source'] as String);
      }
      if (action == 'cover' || action == 'prepareCover') {
        final drama = input['drama'] as Map;
        _authorize(
          drama['source'] as String,
          coverUrl: '${drama['cover'] ?? ''}',
        );
      } else if ({
            'detail',
            'seasons',
            'metadata',
            'resolve',
            'preload',
            'enqueueDownloads',
            'localPlayback',
            'comicPages',
            'comicPage',
            'novelText',
          }.contains(action) ||
          action == 'cast' && input['command'] == 'play') {
        _authorize(
          (input['drama'] as Map)['source'] as String,
          download: action == 'enqueueDownloads' || action == 'localPlayback',
        );
      }
      if (!unrestricted &&
          {
            'downloads',
            'controlDownloads',
            'controlDownloadBatch',
            'beginConversion',
            'storage',
            'downloadDirectory',
            'moveDownloads',
            'workLease',
            'startWebDAVUpload',
            'webdavUploadStatus',
            'cancelWebDAVUpload',
          }.contains(action)) {
        _downloadPermission();
      }
      if (action == 'resolve' && access != null && !access!.canDownload) {
        input['force'] = true;
      }
      final body = jsonEncode(input);
      // 模組管理動作（下載/編譯/全量重載）喺慢裝置（例如模擬器
      // ARM 轉譯行 arm64 核心）需時遠超一般請求：prepare 要
      // goja 編譯成個 main.js，install 再編譯＋啟動 JS runtime，
      // setModuleKey 更會重載全部已裝模組。俾 180 秒專用預算
      // （Go 側對應 ctx 170 秒），一般請求維持 70 秒不變。
      final response = await _NativeWorkers.request(body).timeout(
        Duration(
          seconds: action == 'moveDownloads' || action == 'deleteAllData'
              ? 620
              : action == 'comicPage' || action == 'downloadEpubFile'
              ? 320
              : const {
                  'prepareModule',
                  'installModule',
                  'uninstallModule',
                  'setModuleKey',
                  'modules',
                  'moduleIndex',
                  'bundledIndex',
                }.contains(action)
              ? 180
              : action == 'danmaku'
              ? 15
              : action == 'preload'
              ? 20
              : 70,
        ),
      );
      if (response['ok'] != true) {
        throw AppFailure(
          response['error'] as String? ?? zh('读取失败，请重试'),
          code: response['code'] as String? ?? '',
        );
      }
      final data = response['data'];
      if (!unrestricted && epoch != access?.profileEpoch) {
        if (data is Map && data['session'] is String) {
          await release(data['session'] as String);
        }
        if (action == 'workLease' && input['command'] == 'start') {
          await workLease(input['jobId'] as String, 'end');
        }
        throw AppFailure(zh('数据已变更，请重新操作'));
      }
      return data is Map ? Map<String, dynamic>.from(data) : {};
    } on AppFailure {
      rethrow;
    } on TimeoutException {
      if (input['session'] is String &&
          input['sequence'] is int &&
          {
            'catalog',
            'categories',
            'suggestions',
            'recommendations',
            'metadata',
            'danmaku',
            'preload',
          }.contains(input['action'])) {
        unawaited(
          _call({
            'action': 'cancelRead',
            'session': input['session'],
            'sequence': input['sequence'],
          }).catchError((Object _) => <String, dynamic>{}),
        );
      }
      DiaryService.add(zh('[Core] ${input['action']} 超时'));
      throw AppFailure(
        const {
              'catalog',
              'categories',
              'suggestions',
              'recommendations',
              'rankings',
              'rankingBoards',
              'metadata',
              'danmaku',
              'preload',
              'detail',
              'seasons',
              'followCheck',
              'resolve',
              'fallback',
            }.contains(input['action'])
            ? zh('站源响应超时，请重试')
            : zh('操作超时，请重试'),
        // 弱網重試一次嘅識別：_read() 同 detail()/seasons()
        // 只重試 code 為 timeout 嘅失敗，其他失敗唔重試。
        code: 'timeout',
      );
    } catch (error) {
      DiaryService.add(zh('[Core] ${input['action']} 调用异常：$error'));
      final text = '$error';
      throw AppFailure(
        error is UnsupportedError ||
                text.contains('Failed to load dynamic library') ||
                text.contains('Failed to lookup symbol')
            ? zh('本地核心加载失败，请使用完整安装包重新安装')
            : zh('应用内部出错，请重试；反复出现时请带上日记反馈'),
      );
    }
  }

  void _installSources(Object? rows) {
    SourceSite.install([
      for (final row in rows as List? ?? const [])
        SourceSite.fromJson(Map<String, dynamic>.from(row as Map)),
    ]);
    access?.sourcesChanged();
    sourcesRevision.value++;
  }


  /// py 源导入拦截：.py 文件/直链，或 zip 内含 .py（无 JS 模块
  /// 标记）。非 py 返回 null 走 Go 核心原流程。
  Future<SourceModule?> _preparePyModule({
    required String file,
    required String url,
    required String scope,
  }) async {
    final effectiveScope = scope.isEmpty ? 'video' : scope;
    if (file.isNotEmpty) {
      final lower = file.toLowerCase();
      if (lower.endsWith('.py')) {
        return PySources.instance.importBytes(
          await File(file).readAsBytes(),
          scope: effectiveScope,
          fileName: path.basename(file),
          origin: 'local',
        );
      }
      if (lower.endsWith('.zip')) {
        final bytes = await File(file).readAsBytes();
        if (_zipLooksPy(bytes)) {
          return PySources.instance.importBytes(
            bytes,
            scope: effectiveScope,
            fileName: path.basename(file),
            origin: 'local',
          );
        }
        return null;
      }
      // 扩展名被文件管理器/缓存路径改掉时按内容嗅探：
      // PK 开头是 zip，含 Spider 类的文本是 py 源。
      // 嗅探不到才交 Go 核心（保持原报错语义）。
      final bytes = await File(file).readAsBytes();
      if (bytes.length > 2 && bytes[0] == 0x50 && bytes[1] == 0x4B) {
        if (_zipLooksPy(bytes)) {
          return PySources.instance.importBytes(
            bytes,
            scope: effectiveScope,
            fileName: '${path.basenameWithoutExtension(file)}.zip',
            origin: 'local',
          );
        }
        return null;
      }
      final text = utf8.decode(bytes, allowMalformed: true);
      if (text.contains('class Spider')) {
        return PySources.instance.importBytes(
          bytes,
          scope: effectiveScope,
          fileName: '${path.basenameWithoutExtension(file)}.py',
          origin: 'local',
        );
      }
      return null;
    }
    if (url.isNotEmpty && PySources.looksLikePy(url)) {
      final bytes = await _downloadBytes(url);
      return PySources.instance.importBytes(
        bytes,
        scope: effectiveScope,
        fileName: path.basename(Uri.parse(url).path),
        origin: 'local',
      );
    }
    return null;
  }

  bool _zipLooksPy(List<int> bytes) {
    try {
      // 只看中央目录文件名，不解压：含 .py 且无 manifest/main.js。
      final text = String.fromCharCodes(bytes);
      final hasPy = RegExp(r'[^\s/]+\.py').hasMatch(text);
      final hasJs = text.contains('main.js') || text.contains('manifest.json');
      return hasPy && !hasJs;
    } catch (_) {
      return false;
    }
  }

  Future<List<int>> _downloadBytes(String url) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120.0 Mobile Safari/537.36',
      );
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      if (response.statusCode != 200) {
        throw AppFailure(zh('下载 py 源失败（HTTP ${response.statusCode}）'));
      }
      final bytes = <int>[];
      await for (final chunk in response) {
        bytes.addAll(chunk);
        if (bytes.length > 8 * 1024 * 1024) {
          throw AppFailure(zh('py 源文件过大'));
        }
      }
      return bytes;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<List<SourceModule>> modules({String scope = ''}) async {
    _adminPermission();
    final result = await _call({'action': 'modules', 'scope': scope});
    await PySources.instance.ensureLoaded();
    await TvBoxSources.instance.ensureLoaded();
    return [
      for (final row in result['items'] as List? ?? const [])
        SourceModule.fromJson(Map<String, dynamic>.from(row as Map)),
      for (final info in PySources.instance.list(scope: scope))
        info.toModule(),
      for (final info in TvBoxSources.instance.list(scope: scope))
        info.toModule(),
    ];
  }

  @override
  Future<ModuleStore> moduleIndex() async {
    _adminPermission();
    final result = await _call({'action': 'moduleIndex'});
    return ModuleStore([
      for (final row in result['items'] as List? ?? const [])
        ModuleIndexEntry.fromJson(Map<String, dynamic>.from(row as Map)),
    ], warning: maskErrorText(result['warning'] as String? ?? ''));
  }

  @override
  Future<List<ModuleIndexEntry>> bundledIndex() async {
    _adminPermission();
    final result = await _call({'action': 'bundledIndex'});
    return [
      for (final row in result['items'] as List? ?? const [])
        ModuleIndexEntry.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<SourceModule> prepareModule({
    String file = '',
    String url = '',
    String indexed = '',
    bool bundled = false,
    String scope = '',
  }) async {
    _adminPermission();
    final pyModule = await _preparePyModule(file: file, url: url, scope: scope);
    if (pyModule != null) return pyModule;
    return SourceModule.fromJson(
      await _call({
        'action': 'prepareModule',
        'file': file,
        'url': url,
        'source': indexed,
        'bundled': bundled,
        'scope': scope,
      }),
    );
  }

  @override
  Future<String> installModule(
    String token, {
    String origin = '',
    String scope = '',
  }) async {
    _adminPermission();
    await PySources.instance.ensureLoaded();
    await TvBoxSources.instance.ensureLoaded();
    if (PySources.instance.isPy(token) ||
        TvBoxSources.instance.isTvBox(token)) {
      sourcesRevision.value++;
      return token;
    }
    // py/tvbox 形态的 token 不该落到 Go 核心（它只会报
    // 「安装包已失效」误导排查）；查不到就是已卸载/未落盘。
    if (PySources.isPyId(token) || TvBoxSources.isTvBoxId(token)) {
      throw AppFailure(zh('源文件已失效，请重新导入'));
    }
    final result = await _call({
      'action': 'installModule',
      'token': token,
      if (origin.isNotEmpty) 'origin': origin,
      'scope': scope,
    });
    final source = result['source'] as String;
    // 模組裝完／更新完，清走該站源喺 Dart 側合併快取入面嘅舊
    // 項目同埋加一目錄世代，等新目錄唔會再同舊集數／徽章合併；
    // Go 側 catalogs.json 由核心喺安裝嗰陣一併清（見 app_runtime）。
    catalogUpdates.clearSource(source);
    bumpCatalogEpoch(source);
    _installSources(result['sources']);
    return source;
  }

  @override
  Future<void> uninstallModule(String id, {String scope = ''}) async {
    _adminPermission();
    await PySources.instance.ensureLoaded();
    await TvBoxSources.instance.ensureLoaded();
    if (TvBoxSources.instance.isTvBox(id)) {
      await TvBoxSources.instance.uninstall(id);
      catalogUpdates.clearSource(id);
      bumpCatalogEpoch(id);
      sourcesRevision.value++;
      return;
    }
    if (PySources.instance.isPy(id)) {
      await PySources.instance.uninstall(id);
      catalogUpdates.clearSource(id);
      bumpCatalogEpoch(id);
      sourcesRevision.value++;
      return;
    }
    final result = await _call({
      'action': 'uninstallModule',
      'source': id,
      'scope': scope,
    });
    catalogUpdates.clearSource(id);
    bumpCatalogEpoch(id);
    _installSources(result['sources']);
  }

  @override
  Future<TvBoxImportReport> importTvBoxSubscription(
    String url, {
    String scope = '',
  }) async {
    _adminPermission();
    final report = await TvBoxSources.instance.importSubscription(
      url,
      scope: scope.isEmpty ? 'video' : scope,
    );
    sourcesRevision.value++;
    return report;
  }

  @override
  Future<void> syncMacCmsSources(List<Map<String, dynamic>> sources) async {
    // 仓鼠：服务器下发源已停用，不同步、不注册。
    return;
    // ignore: dead_code
    final result = await _call({
      'action': 'macCmsSources',
      'macCmsSources': sources,
    });
    // 核心按清單重新註冊後回傳最新站源清單，刷新 Dart 註冊表
    // （新加嘅源即時可用、刪咗嘅即時消失）。
    if (result['sources'] is List) _installSources(result['sources']);
  }

  @override
  Future<void> setModuleKey(String key) async {
    final result = await _call({'action': 'setModuleKey', 'moduleKey': key});
    // 核心重載模組後回傳最新站源清單：冷啟動 initialize 時密鑰
    // 未到，加密模組唔喺清單入面；密鑰到手後要用呢份清單刷新，
    // 否則成個 session 都當加密模組未註冊（登入頁顯示模組 id、
    // 「未申报名登录页地址」）。登出清密鑰時同樣刷新（模組停用）。
    if (result['sources'] is List) _installSources(result['sources']);
  }

  @override
  Map<String, int> missingSourceDownloads() {
    final counts = <String, int>{};
    for (final job in _downloadCache.$2) {
      final source = job.drama.source;
      if (!SourceSite.isAvailable(source)) {
        counts[source] = (counts[source] ?? 0) + 1;
      }
    }
    return counts;
  }

  @override
  Future<void> initialize() async {
    final directory = await getApplicationSupportDirectory();
    if (!background) {
      DiaryService.nativeLogPath = path.join(directory.path, 'logs', 'app.log');
    }
    final external = Platform.isAndroid
        ? await getExternalStorageDirectory()
        : null;
    final build = await _call({
      'action': 'initialize',
      'directory': directory.path,
      'cache': (await getApplicationCacheDirectory()).path,
      if (external != null) 'downloads': path.join(external.path, 'downloads'),
    });
    _installSources(build['sources']);
    await PySources.instance.refresh();
    await TvBoxSources.instance.refresh();
    // BackgroundDownloads.prepare() 只喺 Android 先做嘢，而且同首頁
    // 顯示無關：唔 await，失敗吞錯唔阻冷啟動。SystemProxyMonitor
    // 要同步監聽，唔郁。
    if (!background) {
      unawaited(BackgroundDownloads.prepare().catchError((Object _) {}));
    }
    if (!background) {
      SystemProxyMonitor.start((value) async {
        await _call({'action': 'updateSystemProxy', 'systemProxy': value});
      });
    }
  }

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
    String lane = '',
  }) async {
    await PySources.instance.ensureLoaded();
    await TvBoxSources.instance.ensureLoaded();
    if (PySources.instance.isPy(source)) {
      return PySources.instance.categories(source);
    }
    if (TvBoxSources.instance.isTvBox(source)) {
      return TvBoxSources.instance.categories(source);
    }
    await _awaitSource(source);
    final scope = 'categories-$source${lane.isEmpty ? '' : '-$lane'}';
    final result = await _read(scope, {
      'action': 'categories',
      'source': source,
      'force': force,
    });
    return [
      for (final row in result['items'] as List? ?? const [])
        CatalogCategory.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<List<CatalogFilterGroup>> catalogFilters(
    String source, {
    String category = '',
  }) async {
    // NOTE: the category itself still travels in the request body below;
    // only the scope is sanitised — a raw category id such as 素人 would
    // fail validNativeRead and the filters call would never reach Go.
    final result = await _read('filters-$source-${_scopeSegment(category)}', {
      'action': 'filters',
      'source': source,
      'category': category,
    });
    return [
      for (final row in result['items'] as List? ?? const [])
        CatalogFilterGroup.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
    Map<String, String> filters = const {},
    bool tagSearch = false,
  }) async {
    await PySources.instance.ensureLoaded();
    await TvBoxSources.instance.ensureLoaded();
    if (PySources.instance.isPy(source)) {
      return PySources.instance.catalog(
        source,
        page: page,
        query: query,
        category: category,
        filters: filters,
      );
    }
    if (TvBoxSources.instance.isTvBox(source)) {
      return TvBoxSources.instance.catalog(
        source,
        page: page,
        query: query,
        category: category,
        filters: filters,
      );
    }
    return CatalogPage.fromJson(
      await _read(
      (switch ((query.isEmpty, lane.isEmpty)) {
            // 搜尋都要帶 lane：唔帶嘅話同站源搜尋（例如日本AV
            // ⇄ 查番號）同模組搜尋頁共用 scope 互相取消。
            (false, _) =>
              'catalog-$source-search${lane.isEmpty ? '' : '-$lane'}',
            (true, true) => 'catalog-$source',
            (true, false) => 'catalog-$source-$lane',
          }) +
          (filters.isEmpty
              ? ''
              // NOTE: the scope becomes the Go read session, and
              // validNativeRead only allows [0-9A-Za-z\-_:.] — '=' and '&'
              // would make every filtered catalog request fail with
              // "請求標記無效" while the feed silently keeps its old items.
              // The same applies to module-declared option ids: a CJK id
              // such as ikanbot's tv-热门 would break the read, so each
              // key/value goes through _scopeSegment first.
              : '-f${filters.entries.map((entry) => '${_scopeSegment(entry.key)}-${_scopeSegment(entry.value)}').join('.')}'),
      {
        'action': 'catalog',
        'source': source,
        'page': page,
        'query': query,
        'category': category,
        'force': force,
        if (filters.isNotEmpty) 'filters': filters,
        if (tagSearch) 'tagSearch': true,
      },
      ),
    );
  }

  @override
  Future<CatalogPage> cached(String source, {String category = ''}) async {
    await PySources.instance.ensureLoaded();
    await TvBoxSources.instance.ensureLoaded();
    if (PySources.instance.isPy(source) ||
        TvBoxSources.instance.isTvBox(source)) {
      return CatalogPage(const []);
    }
    return CatalogPage.fromJson(
        await _call({
          'action': 'cached',
          'source': source,
          'category': category,
        }),
      );
  }

  // py 源聚合搜索结果暂存（searchId -> 快照），poll 时与 Go 合并。
  final _pySearches = <String, SearchProgress>{};

  @override
  Future<SearchProgress> searchStart(
    List<String> sources,
    String query, {
    bool tagSearch = false,
  }) async {
    await PySources.instance.ensureLoaded();
    await TvBoxSources.instance.ensureLoaded();
    bool isDart(String s) =>
        PySources.instance.isPy(s) || TvBoxSources.instance.isTvBox(s);
    final pySources = sources.where(isDart).toList();
    final goSources = sources.where((s) => !isDart(s)).toList();
    SearchProgress? goProgress;
    if (goSources.isNotEmpty) {
      goProgress = SearchProgress.fromJson(
        await _call({
          'action': 'searchStart',
          'sources': goSources,
          'query': query,
          'page': 1,
          if (tagSearch) 'tagSearch': true,
        }),
      );
    }
    if (pySources.isEmpty) return goProgress!;
    final items = <Drama>[];
    final doneSources = <String>[];
    final failures = <String, String>{};
    for (final source in pySources) {
      try {
        final page = PySources.instance.isPy(source)
            ? await PySources.instance.catalog(source, query: query)
            : await TvBoxSources.instance.catalog(source, query: query);
        items.addAll(page.items);
        doneSources.add(source);
      } catch (e) {
        failures[source] = '$e';
      }
    }
    final id = goProgress?.id ?? 'py-search-${DateTime.now().microsecondsSinceEpoch}';
    final merged = SearchProgress(
      id: id,
      query: query,
      items: [...?goProgress?.items, ...items],
      sources: [...?goProgress?.sources, ...doneSources],
      pending: goProgress?.pending ?? const [],
      failures: {...?goProgress?.failures, ...failures},
      total: sources.length,
      done: (goProgress?.done ?? 0) + doneSources.length + failures.length,
      finished: goProgress?.finished ?? true,
    );
    _pySearches[id] = merged;
    return merged;
  }

  @override
  Future<SearchProgress> searchPoll(String id) async {
    final py = _pySearches[id];
    if (id.startsWith('py-search-')) {
      return py ?? const SearchProgress(finished: true);
    }
    final go = SearchProgress.fromJson(
      await _call({'action': 'searchPoll', 'search': id}),
    );
    if (py == null) return go;
    final merged = SearchProgress(
      id: id,
      query: go.query,
      items: [
        ...go.items,
        ...py.items.where(
          (d) =>
              PySources.instance.isPy(d.source) ||
              TvBoxSources.instance.isTvBox(d.source),
        ),
      ],
      sources: [
        ...go.sources,
        ...py.sources.where(
          (s) =>
              PySources.instance.isPy(s) || TvBoxSources.instance.isTvBox(s),
        ),
      ],
      pending: go.pending,
      failures: {...go.failures, ...py.failures},
      total: py.total,
      done: go.done + py.sources.length + py.failures.length,
      finished: go.finished,
    );
    if (go.finished) _pySearches.remove(id);
    return merged;
  }
  @override
  Future<void> searchCancel(String id) async {
    try {
      await _call({'action': 'searchCancel', 'search': id});
    } catch (_) {
      // 会话已结束或核心正在重启：取消失败不算错误。
    }
  }

  @override
  bool coverCached(Drama drama) =>
      _coverPaths.containsKey('${drama.id}\u0000${drama.cover}');

  @override
  String? knownCover(Drama drama) =>
      _coverPaths['${drama.id}\u0000${drama.cover}'];

  @override
  Future<String> cover(Drama drama, {bool force = false}) async {
    await PySources.instance.ensureLoaded();
    await TvBoxSources.instance.ensureLoaded();
    if (PySources.instance.isPy(drama.source) ||
        TvBoxSources.instance.isTvBox(drama.source)) {
      return _pyCover(drama, force: force);
    }
    final key = '${drama.id}\u0000${drama.cover}';
    final known = force ? null : _coverPaths[key];
    if (known != null) {
      _authorize(drama.source, coverUrl: drama.cover);
      if (await File(known).exists()) return known;
      _coverPaths.remove(key);
    }
    final epoch = access?.profileEpoch;
    final result = await _call({
      'action': 'cover',
      'drama': drama.toJson(),
      'force': force,
    });
    final file = result['path'] as String? ?? '';
    if (file.isEmpty) throw AppFailure(zh('海报暂不可用'));
    if (result['heic'] != true) return _rememberCover(key, file);
    final converted = await _coverDecoder.convert(
      file,
      () => _call({'action': 'prepareCover', 'drama': drama.toJson()}),
      force: force,
    );
    _authorize(drama.source, coverUrl: drama.cover);
    if (epoch != access?.profileEpoch) throw AppFailure(zh('数据已变更，请重新操作'));
    return _rememberCover(key, converted);
  }


  Future<String> _pyCover(Drama drama, {bool force = false}) async {
    if (drama.cover.isEmpty) throw AppFailure(zh('海报暂不可用'));
    final key = '${drama.id}\u0000${drama.cover}';
    final known = force ? null : _coverPaths[key];
    if (known != null && await File(known).exists()) return known;
    final bytes = await _downloadBytes(drama.cover);
    final cache = await getApplicationCacheDirectory();
    final file = File(
      path.join(
        cache.path,
        'py-cover-${sha256.convert(utf8.encode(key)).toString().substring(0, 16)}',
      ),
    );
    await file.writeAsBytes(bytes, flush: true);
    return _rememberCover(key, file.path);
  }

  String _rememberCover(String key, String path) {
    _coverPaths.remove(key);
    _coverPaths[key] = path;
    if (_coverPaths.length > 2000) _coverPaths.remove(_coverPaths.keys.first);
    return path;
  }

  // 詳情頁記憶體快取：key 為 source＋drama id，成功先存，90 秒內
  // 重入同一詳情直接回快取，唔再行核心；失敗唔存。只係短命快取，
  // 集數／詳情變動最多 90 秒後先見到。
  static const _detailCacheTtl = Duration(seconds: 90);
  final _detailCache = <String, ({DramaDetail detail, DateTime at})>{};

  @override
  Future<DramaDetail> detail(Drama drama, {bool force = false}) async {
    final key = '${drama.source}\u0000${drama.id}';
    final cached = _detailCache[key];
    if (!force &&
        cached != null &&
        DateTime.now().difference(cached.at) < _detailCacheTtl) {
      return cached.detail;
    }
    _detailCache.remove(key);
    await PySources.instance.ensureLoaded();
    await TvBoxSources.instance.ensureLoaded();
    if (PySources.instance.isPy(drama.source) ||
        TvBoxSources.instance.isTvBox(drama.source)) {
      final result = PySources.instance.isPy(drama.source)
          ? await PySources.instance.detail(drama)
          : await TvBoxSources.instance.detail(drama);
      _detailCache[key] = (detail: result, at: DateTime.now());
      return result;
    }
    await _awaitSource(drama.source);
    final result = DramaDetail.fromJson(
      await _callRetryTimeout({'action': 'detail', 'drama': drama.toJson()}),
    );
    // 詳情冇劇照多數係限流跌後備嘅殘缺結果，唔好快取足
    // 90 秒令重入都冇劇照：只留約 4 秒，背景重試／重入
    // 好快攞返完整詳情。有劇照照舊 90 秒。
    _detailCache[key] = (
      detail: result,
      at: result.drama.images.isEmpty
          ? DateTime.now().subtract(const Duration(seconds: 86))
          : DateTime.now(),
    );
    if (_detailCache.length > 200) {
      _detailCache.remove(_detailCache.keys.first);
    }
    return result;
  }

  @override
  Future<List<ComicPage>> comicPages(Drama drama, Episode episode) async {
    await PySources.instance.ensureLoaded();
    if (PySources.instance.isPy(drama.source)) {
      return PySources.instance.comicPages(drama, episode);
    }
    final result = await _call({
      'action': 'comicPages',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
    });
    return [
      for (final row in result['pages'] as List? ?? const [])
        ComicPage.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<NovelChapter> novelText(Drama drama, Episode episode) async {
    final result = await _call({
      'action': 'novelText',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
    });
    return NovelChapter.fromJson(
      Map<String, dynamic>.from(result['chapter'] as Map? ?? const {}),
    );
  }

  @override
  Future<String> downloadEpubFile(Drama drama, Episode episode) async {
    final result = await _call({
      'action': 'downloadEpubFile',
      'drama': drama.toJson(),
      'url': episode.fileUrl,
      'referer': episode.raw['referer'] as String? ?? '',
    });
    return stringValue(result['path']);
  }

  @override
  Future<String> comicPageImage(Drama drama, ComicPage page) async {
    // 已下載章節的頁圖 URL 是本地絕對路徑，直接用，唔經橋接。
    if ((page.url.startsWith('/') ||
            RegExp(r'^[A-Za-z]:[\\/]').hasMatch(page.url)) &&
        await File(page.url).exists()) {
      _authorize(drama.source);
      return page.url;
    }
    final key = '${page.url}\u0000${page.bands}\u0000${page.referer}';
    final known = _comicPaths[key];
    if (known != null) {
      _authorize(drama.source);
      if (await File(known).exists()) return known;
      _comicPaths.remove(key);
    }
    final result = await _call({
      'action': 'comicPage',
      'drama': drama.toJson(),
      'url': page.url,
      'referer': page.referer,
      'bands': page.bands,
    });
    final file = result['path'] as String? ?? '';
    if (file.isEmpty) throw AppFailure(zh('页面图片暂不可用'));
    _comicPaths.remove(key);
    _comicPaths[key] = file;
    if (_comicPaths.length > 5000) _comicPaths.remove(_comicPaths.keys.first);
    return file;
  }

  @override
  Future<List<DramaSeason>> seasons(Drama drama) async {
    final result = await _callRetryTimeout({
      'action': 'seasons',
      'drama': drama.toJson(),
    });
    return [
      for (final row in result['items'] as List? ?? const [])
        DramaSeason.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool adBlock = true,
  }) async {
    await PySources.instance.ensureLoaded();
    await TvBoxSources.instance.ensureLoaded();
    if (PySources.instance.isPy(drama.source)) {
      return PySources.instance.resolve(drama, episode);
    }
    if (TvBoxSources.instance.isTvBox(drama.source)) {
      return TvBoxSources.instance.resolve(drama, episode);
    }
    return PlaybackPlan.fromJson(
      await _call({
        'action': 'resolve',
        'drama': drama.toJson(),
        'chapter': episode.raw,
        'index': episode.number,
        'quality': quality,
        'adBlock': adBlock,
        'sequence': ++_playbackSequence,
      }),
    );
  }
  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) async =>
      PlaybackPlan.fromJson(
        await _call({
          'action': 'fallback',
          'session': current.session,
          'sequence': ++_playbackSequence,
        }),
      );
  @override
  Future<void> cancelPlayback() async {
    await _call({'action': 'cancelPlayback', 'sequence': ++_playbackSequence});
  }

  @override
  bool get supportsDownloads => access?.canDownload ?? true;

  @override
  Future<List<DownloadJob>> downloads() async {
    final result = await _call({
      'action': 'downloads',
      'since': _downloadCache.$1,
    });
    if (result['jobs'] case final List jobs) {
      _downloadCache = (
        result['fingerprint'] as String? ?? '',
        jobs
            .whereType<Map>()
            .map(
              (value) => DownloadJob.fromJson(Map<String, dynamic>.from(value)),
            )
            .toList(),
      );
    }
    final visible = _downloadCache.$2
        .where(
          (job) =>
              SourceSite.isAvailable(job.drama.source) &&
              (access == null || access!.allowsSource(job.drama.source)),
        )
        .toList();
    final previous = _visibleDownloads;
    if (visible.length == previous.length &&
        visible.indexed.every(
          (entry) => identical(entry.$2, previous[entry.$1]),
        )) {
      return previous;
    }
    return _visibleDownloads = List.unmodifiable(visible);
  }

  @override
  Future<int> enqueueDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async {
    _authorize(detail.drama.source, download: true);
    final epoch = access?.profileEpoch;
    await BackgroundDownloads.ensureStarted();
    if (epoch != access?.profileEpoch) throw AppFailure(zh('数据已变更，请重新操作'));
    final result = await _call({
      'action': 'enqueueDownloads',
      'kind': (detail.drama.comic || SourceSite.byId(detail.drama.source).comic)
          ? 'comic'
          : '',
      'drama': detail.drama.toJson(),
      'quality': quality,
      'entries': episodes
          .map((episode) => {'chapter': episode.raw, 'index': episode.number})
          .toList(),
    });
    return intValue(result['added']);
  }

  @override
  Future<String> exportComicCBZ(String jobId) async {
    final result = await _call({'action': 'exportComicCBZ', 'jobId': jobId});
    final file = result['path'] as String? ?? '';
    if (file.isEmpty) throw AppFailure(zh('导出失败，请重试'));
    return file;
  }

  @override
  Future<String> startWebDAVUpload(String jobId) async {
    final result = await _call({'action': 'startWebDAVUpload', 'jobId': jobId});
    final id = result['uploadId'] as String? ?? '';
    if (id.isEmpty) throw AppFailure(zh('上传失败，请重试'));
    return id;
  }

  @override
  Future<Map<String, dynamic>> webdavUploadStatus(String uploadId) async =>
      _call({'action': 'webdavUploadStatus', 'uploadId': uploadId});

  @override
  Future<void> cancelWebDAVUpload(String uploadId) async {
    await _call({'action': 'cancelWebDAVUpload', 'uploadId': uploadId});
  }

  @override
  Future<int> updateDownloadCollection(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async {
    _authorize(detail.drama.source, download: true);
    final epoch = access?.profileEpoch;
    await BackgroundDownloads.ensureStarted();
    if (epoch != access?.profileEpoch) throw AppFailure(zh('数据已变更，请重新操作'));
    final result = await _call({
      'action': 'enqueueDownloads',
      'force': true,
      'kind': (detail.drama.comic || SourceSite.byId(detail.drama.source).comic)
          ? 'comic'
          : '',
      'drama': detail.drama.toJson(),
      'quality': quality,
      'entries': episodes
          .map((episode) => {'chapter': episode.raw, 'index': episode.number})
          .toList(),
    });
    return intValue(result['added']);
  }

  @override
  Future<DownloadBatchResult> controlDownloadBatch(
    String command,
    List<String> ids,
  ) async {
    _downloadPermission();
    final epoch = access?.profileEpoch;
    if (ids.isEmpty || ids.length > 500)
      throw AppFailure(zh('每批请选择 1 至 500 个任务'));
    final visible = (await downloads()).map((job) => job.id).toSet();
    if (ids.any((id) => !visible.contains(id))) {
      throw AppFailure(zh('部分任务已删除，请刷新'));
    }
    if (command == 'resume') await BackgroundDownloads.ensureStarted();
    if (epoch != access?.profileEpoch) throw AppFailure(zh('数据已变更，请重新操作'));
    return DownloadBatchResult.fromJson(
      await _call({
        'action': 'controlDownloadBatch',
        'command': command,
        'jobIds': ids,
      }),
    );
  }

  @override
  Future<void> controlDownloads(String command, {String id = ''}) async {
    _downloadPermission();
    if (command == 'resume' || command == 'resumeAll') {
      await BackgroundDownloads.ensureStarted();
    }
    await _call({
      'action': 'controlDownloads',
      'command': command,
      'jobId': id,
    });
  }

  @override
  Future<DownloadConversion> beginConversion(String id) async {
    final result = await _call({'action': 'beginConversion', 'jobId': id});
    return (
      input: result['input'] as String? ?? '',
      key: result['key'] as String? ?? '',
      output: result['output'] as String? ?? '',
    );
  }

  @override
  Future<void> finishConversion(String id, String result) async {
    await _call({'action': 'finishConversion', 'jobId': id, 'command': result});
  }

  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async {
    final result = await _call({
      'action': 'localPlayback',
      'drama': drama.toJson(),
      'index': episode.number,
    });
    if ((result['url'] as String? ?? '').isEmpty) return null;
    return PlaybackPlan.fromJson(result);
  }

  @override
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool adBlock = true,
  }) async => PlaybackPlan.fromJson(
    await _call({
      'action': 'resolve',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'adBlock': adBlock,
      'force': true,
      'sequence': ++_playbackSequence,
    }),
  );

  @override
  Future<void> release(String session) async {
    if (session.isEmpty) {
      return;
    }
    try {
      await _call({'action': 'release', 'session': session});
    } catch (_) {}
  }
}

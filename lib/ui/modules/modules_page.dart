import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../core_bridge.dart';
import '../../library_sync.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../module_updates.dart';
import '../../module_errors.dart';
import '../../source_modules.dart';
import '../../store_gate.dart';
import '../../webview_bridge.dart';
import '../app_scope.dart';
import '../redeem_dialog.dart';
import '../settings/captcha_account_view.dart';
import '../settings/settings_rows.dart';
import 'module_groups.dart';
import 'module_install.dart';
import '../../zh_script.dart';
import '../shell/app_shell.dart' show openPage;
import 'auth_hub_page.dart';
import 'browser_auth_view.dart';
import 'module_form_login_view.dart';
import 'module_qr_login_view.dart';
import 'module_settings_view.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import '../widgets/scroll_arrows.dart';
import '../widgets/search_field.dart';
import '../widgets/skeleton.dart';
import '../widgets/glass.dart';

part 'modules_cards.dart';
part 'modules_dialogs.dart';

class ModulesPage extends StatefulWidget {
  const ModulesPage({
    super.key,
    required this.store,
    this.comicOnly = false,
    this.scope,
  });
  final LocalStore store;

  /// 仓鼠漫画版模块页：true 只列漫画源，false（影视版）排除
  /// 漫画源，两边导入入口分开、不串台。手动导入逻辑共用；
  /// 在漫画版导入非漫画源会装上但不在此列表显示（去影视版看），
  /// 反之亦然。
  final bool comicOnly;

  /// 仓鼠：子软件 scope（video/comic/anime/shortdrama）。
  /// 非空且合法时优先于 [comicOnly]：只列/只导入到该 scope
  /// （modules/<scope>/ 物理分开），排序也写该 scope 自己的键。
  /// 为空或不合法时回退到 [comicOnly] 的旧语义。
  final String? scope;

  @override
  State<ModulesPage> createState() => _ModulesPageState();
}

ModuleIndexEntry? _updateFor(SourceModule module, ModuleIndexEntry? entry) =>
    entry != null && isNewerModuleVersion(entry.version, module.version)
    ? entry
    : null;

Map<String, String> _missingSources(
  LocalStore store,
  AppRepository repository,
) {
  final records = store.missingSourceRecords();
  final downloads = repository.missingSourceDownloads();
  final sources = {
    ...records.follows.keys,
    ...records.history.keys,
    ...downloads.keys,
  }.toList()..sort();
  String describe(String source) => [
    if (records.follows[source] case final count?) '追剧 $count 部',
    if (records.history[source] case final count?) '观看记录 $count 条',
    if (downloads[source] case final count?) '下载 $count 集',
  ].join('，');
  return {for (final source in sources) source: describe(source)};
}

List<SourceModule> _arranged(List<SourceModule> modules, List<String> order) {
  final byId = {for (final module in modules) module.id: module};
  return [for (final id in order) ?byId.remove(id), ...byId.values];
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    required this.count,
    this.onSelectAll,
  });
  final String title;
  final int count;

  /// 批量模式時右邊的「全选本组」掣；null 唔顯示。
  final VoidCallback? onSelectAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: Row(
        spacing: 8,
        children: [
          Text(
            zh(title),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          Text(
            '$count',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (onSelectAll case final onSelectAll?) ...[
            const Spacer(),
            TextButton(
              onPressed: onSelectAll,
              child: Text(zh('全选本组')),
            ),
          ],
        ],
      ),
    );
  }
}

/// 已安裝 tab 篩選：全部／已啟用／已停用／需登入／18+／有更新。
enum _ModuleFilter { all, enabled, disabled, needsLogin, adult, hasUpdate }

/// 仓鼠版只保留已安装／手动两个页签；在线仓库／内置的底层
/// 代码（_catalogTab 等）保留但不再有入口。
const _tabLabels = ['已安装', '手动'];

class _ModulesPageState extends State<ModulesPage>
    with SingleTickerProviderStateMixin {
  /// 当前子软件 scope：[ModulesPage.scope] 非空且合法时优先，
  /// 否则按旧 [ModulesPage.comicOnly] 推断（comic/video）。
  String get _scope {
    final scope = widget.scope;
    if (scope != null &&
        const {'video', 'comic', 'anime', 'shortdrama'}.contains(scope)) {
      return scope;
    }
    return widget.comicOnly ? 'comic' : 'video';
  }

  /// 页标题：动漫/短剧显示动漫源/短剧源，影视/漫画沿用「模块」。
  String get _title => switch (_scope) {
    'anime' => '动漫源',
    'shortdrama' => '短剧源',
    _ => '模块',
  };

  /// 空列表文案：动漫/短剧点明导入只进本子软件，互不串台。
  String get _emptyInstalledNote => switch (_scope) {
    'anime' => '还没有安装动漫源。可以在「手动」里导入源地址或选择本地文件安装，导入的源只存在动漫这边。',
    'shortdrama' => '还没有安装短剧源。可以在「手动」里导入源地址或选择本地文件安装，导入的源只存在短剧这边。',
    _ => '还没有安装模块。站源以模块的形式提供，可以在「手动」里导入源地址或选择本地文件安装。',
  };
  late final _tabs = TabController(length: _tabLabels.length, vsync: this)
    ..addListener(_tabChanged);
  List<SourceModule>? _modules;

  /// 健康檢查結果：模組 id → (成功, 延遲毫秒)；未檢查唔喺入面。
  final _health = <String, (bool, int)>{};
  bool _checkingHealth = false;

  Future<void> _checkHealth() async {
    final modules = _modules;
    if (modules == null || _checkingHealth) return;
    setState(() => _checkingHealth = true);
    final installed = modules.where((m) => m.installed).toList();
    final latency = {..._store.sourceLatency};
    for (final module in installed) {
      if (!mounted) return;
      final watch = Stopwatch()..start();
      var ok = false;
      try {
        final categories = await _repository
            .categories(module.id, force: true)
            .timeout(const Duration(seconds: 15));
        ok = categories.isNotEmpty;
      } catch (_) {
        ok = false;
      }
      watch.stop();
      final ms = watch.elapsedMilliseconds;
      if (ok) latency[module.id] = ms;
      if (mounted) setState(() => _health[module.id] = (ok, ms));
    }
    await saveSetting(context, () => _store.setSourceLatency(latency));
    if (mounted) setState(() => _checkingHealth = false);
  }
  List<String>? _moving;
  String? _error;
  ModuleStore? _index;
  String? _indexError;
  bool _busy = false;
  final _groupsScope = FocusScopeNode(
    debugLabel: 'modules-groups',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _detailScope = FocusScopeNode(
    debugLabel: 'modules-detail',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _groupFocus = [for (final _ in _tabLabels) FocusNode()];
  var _detailFocused = false;
  final _searchController = TextEditingController();
  var _query = '';

  /// 已安裝 tab 篩選同批量管理狀態。
  var _filter = _ModuleFilter.all;

  /// 在線倉庫分類 chips 揀咗邊組（moduleGroupTitles 索引）；
  /// null 即全部。
  int? _catalogGroup;
  var _batchMode = false;
  final _selected = <String>{};

  /// 新手引導（+217）：高亮線上倉庫第一個安裝掣。
  final _coachInstallKey = GlobalKey();

  LocalStore get _store => widget.store;

  AppRepository get _repository => AppScope.of(context).repository;

  StoreGate get _gate => StoreGate(_store, _repository);

  bool _lastPaired = false;
  bool _lastAdult = false;
  String _lastFreeIds = '';

  /// 登入狀態、權益或免費名單變咗（例如喺帳號頁登入/兌換完返嚟，
  /// 或者伺服器改咗免費名單）就刷新索引，鎖定標記先跟得上。
  void _onStoreChanged() {
    final state = _store.syncState;
    final freeIds = state.freeModuleIds.join(',');
    if (state.paired == _lastPaired &&
        state.adultUnlocked == _lastAdult &&
        freeIds == _lastFreeIds) {
      return;
    }
    _lastPaired = state.paired;
    _lastAdult = state.adultUnlocked;
    _lastFreeIds = freeIds;
    if (mounted) unawaited(_loadIndex());
  }

  /// 瀏覽器登入保存成功後即刻同步一次站方收藏入追劇（模組冇 library
  /// 能力時 LibrarySync 會自行略過）。失敗靜默，追劇頁有手動同步掣。
  void _syncLibrary(String source) {
    if (!mounted) return;
    unawaited(
      LibrarySync(
        _repository,
        _store,
      ).run(source).catchError((Object _) => const LibrarySyncResult()),
    );
  }

  bool get _canInstall => !_store.locked && !_busy;

  /// 綠色模式（成人內容關閉）：商店已安裝／在線倉庫／內置
  /// 三個 tab 一律隱藏成人模組，同選源／搜尋／直播同一開關。
  /// 手動 tab 係用戶自己嘅嘢，不受影響。
  bool get _showAdult => _store.showAdultContent;

  /// 綠色模式下 18+ chip 唔出；之前揀咗 18+ 篩選就當全部，
  /// 唔好困喺空清單。
  _ModuleFilter get _effectiveFilter =>
      !_showAdult && _filter == _ModuleFilter.adult
      ? _ModuleFilter.all
      : _filter;

  @override
  void initState() {
    super.initState();
    _lastPaired = _store.syncState.paired;
    _lastAdult = _store.syncState.adultUnlocked;
    _lastFreeIds = _store.syncState.freeModuleIds.join(',');
    _store.addListener(_onStoreChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refresh();
      _loadIndex();
    });
  }

  @override
  void dispose() {
    _store.removeListener(_onStoreChanged);
    _tabs.dispose();
    _groupsScope.dispose();
    _detailScope.dispose();
    for (final node in _groupFocus) {
      node.dispose();
    }
    _searchController.dispose();
    super.dispose();
  }

  void _tabChanged() {
    if (!_tabs.indexIsChanging) {
      setState(() {
        // 離開已安裝 tab 就退出批量模式，唔好帶住選取狀態去第二頁。
        if (_tabs.index != 0 && _batchMode) {
          _batchMode = false;
          _selected.clear();
        }
      });
    }
  }

  Future<void> _refresh() async {
    try {
      final modules = await _repository.modules(scope: _scope);
      if (mounted) {
        setState(() {
          _modules = modules;
          _error = null;
        });
      }
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    }
  }

  Future<void> _loadIndex() async {
    setState(() {
      _index = null;
      _indexError = null;
    });
    try {
      final index = await _gate.fetchIndex();
      if (mounted) {
        setState(() => _index = index);
      }
    } catch (failure) {
      if (mounted) setState(() => _indexError = '$failure');
    }
  }

  void _show(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work();
    } catch (failure) {
      _show(zh('$failure'));
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  ModuleIndexEntry? _freshEntry(ModuleIndexEntry entry) {
    for (final candidate in _index?.entries ?? const <ModuleIndexEntry>[]) {
      if (candidate.id == entry.id && candidate.bundled == entry.bundled) {
        return candidate;
      }
    }
    return null;
  }

  /// 線上安裝先過商店閘門：未登入出登入提示，鎖定出贊助碼
  /// 對話框（兌換成功刷新索引後繼續下載）。內置模組唔使下載，
  /// 直行。真正下載經 StoreGate（伺服器優先）。
  Future<void> _installIndexed(ModuleIndexEntry entry) async {
    if (!entry.bundled) {
      final gate = _gate;
      // 仓鼠：安装源不再要求登录账号/赞助码。
      if (gate.needsRedeem(entry)) {
        final unlocked = await showRedeemDialog(context, _store, gateIntro: true);
        if (!unlocked || !mounted) return;
        await _loadIndex();
        if (!mounted) return;
        entry = _freshEntry(entry) ?? entry.copyWith(locked: false);
        _show(zh('已解鎖，正在下載 ${zhContent(entry.name)}'));
      }
    }
    await _run(
      () async => _install(
        await _gate.prepareIndexed(entry),
        origin: entry.bundled ? 'builtin' : 'store',
      ),
    );
  }

  Future<void> _install(SourceModule module, {String origin = ''}) async {
    if (!mounted) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => _ModuleDialog(module: module, install: true),
    );
    if (accepted != true) return;
    _show(
      await _applyInstall(module, origin: origin) ??
          zh('${module.displayName} 已安装'),
    );
  }

  Future<String?> _applyInstall(SourceModule module, {String origin = ''}) =>
      applyModuleInstall(_repository, _store, module, origin: origin, scope: _scope);

  Future<void> _installAll(List<ModuleIndexEntry> entries) async {
    final gate = _gate;
    final downloadable = [
      for (final entry in entries)
        if (gate.canDownload(entry)) entry,
    ];
    final lockedCount = entries.length - downloadable.length;
    if (downloadable.isEmpty) {
      _show(zh('未安裝的站源都需要贊助碼解鎖，請按個別站源的「解鎖」兌換'));
      return;
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => BatchInstallDialog(
        entries: downloadable,
        title: '安装 ${downloadable.length} 个站源？',
        message: lockedCount > 0
            ? zh('这些站源会逐个安装并启用。另有 $lockedCount 个需要赞助码解锁，本次将跳过。')
            : '这些站源会逐个安装并启用。',
      ),
    );
    if (accepted != true) return;
    final epoch = _store.profileEpoch;
    await _run(
      () async => _show(
        (await installIndexedModules(
          _repository,
          _store,
          downloadable,
          canContinue: () => !_store.locked && _store.profileEpoch == epoch,
        )).message,
      ),
    );
  }

  /// 一鍵更新全部：跟單個更新同一閘門——未登入出登入提示唔
  /// 開始；需要贊助碼解鎖的跳過（總結提示）；其餘逐個經
  /// BatchUpdateDialog 顯示進度更新，保留啟用狀態同設定。
  Future<void> _updateAll(List<ModuleUpdate> updates) async {
    final gate = _gate;
    final downloadable = [
      for (final update in updates)
        if (gate.canDownload(update.latest)) update,
    ];
    final lockedCount = updates.length - downloadable.length;
    if (downloadable.isEmpty) {
      _show(zh('可更新的站源都需要贊助碼解鎖，請按個別站源的「更新」兌換'));
      return;
    }
    final epoch = _store.profileEpoch;
    await _run(() async {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => BatchUpdateDialog(
          updates: downloadable,
          repository: _repository,
          store: _store,
          skippedLocked: lockedCount,
          canContinue: () => !_store.locked && _store.profileEpoch == epoch,
        ),
      );
    });
  }

  /// 选择本地文件：可多选多个模块 zip。单个走原流程（先看
  /// 模块详情再确认安装）；多个逐个安装，复用批量导入的进度
  /// 对话框逐项显示成功／失败，个别失败不阻碍其余。
  Future<void> _installFile() => _run(() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip', 'py'],
    );
    if (files.isEmpty) return;
    if (files.length == 1) {
      await _install(
        await _repository.prepareModule(
          scope: _scope,
          file: await _pickedFileLocation(files.single, 0),
        ),
        origin: 'local',
      );
      return;
    }
    if (!mounted) return;
    // 对话框以文件名作条目标签；同名文件按队列逐个取出。
    final queue = [...files];
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _BatchAddressInstallDialog(
        addresses: [for (final file in files) file.name],
        installOne: (name) async {
          final index = queue.indexWhere((file) => file.name == name);
          final file = queue.removeAt(index < 0 ? 0 : index);
          final module = await _repository.prepareModule(
            scope: _scope,
            file: await _pickedFileLocation(
              file,
              files.length - queue.length,
            ),
          );
          final warning = await _applyInstall(module, origin: 'local');
          return warning ?? zh('${module.displayName} 已安装');
        },
      ),
    );
  });

  /// 取得所选文件的本地路径；平台未提供路径时（如部分安卓
  /// 文件管理器）读入字节写到缓存文件，文件名带序号避免多选
  /// 时互相覆盖。
  Future<String> _pickedFileLocation(PlatformFile file, int index) async {
    // 扩展名以选择器给的原文件名为准：prepareModule 靠扩展名
    // 分流 py/zip。平台缓存路径可能丢扩展名，无路径时旧代码
    // 一律写成 .zip，.py 源会被当成坏 zip 安装包。
    final extension = path.extension(file.name).toLowerCase();
    final location = file.path;
    if (location != null &&
        (extension.isEmpty || location.toLowerCase().endsWith(extension))) {
      return location;
    }
    final size = await file.length();
    if (size == null || size > 8 * 1024 * 1024) {
      throw AppFailure(zh('安装包过大或无法读取'));
    }
    final cached = path.join(
      (await getApplicationCacheDirectory()).path,
      'module-picked-$index${extension.isEmpty ? '.zip' : extension}',
    );
    await File(cached).writeAsBytes(await file.readAsBytes());
    return cached;
  }

  /// 桌面拖拽導入：將模組 zip 拖入模組頁即安裝（Windows/macOS/Linux）。
  Future<void> _installDropped(List<String> paths) async {
    for (final dropped in paths) {
      if (!dropped.toLowerCase().endsWith('.zip') &&
          !dropped.toLowerCase().endsWith('.py')) {
        continue;
      }
      await _run(() async {
        await _install(
          await _repository.prepareModule(file: dropped, scope: _scope),
          origin: 'local',
        );
      });
    }
  }

  /// 导入源地址：可粘贴多行地址批量导入（每行一个模块 zip
  /// 下载地址，空格分隔亦可，重复地址自动去重）。单个地址走
  /// 原流程（先看模块详情再确认安装）；多个地址逐个下载安装，
  /// 进度对话框逐项显示成功／失败，个别失败不阻碍其余。
  Future<void> _installAddress() async {
    final input = await showDialog<String>(
      context: context,
      builder: (_) => const _AddressDialog(),
    );
    if (input == null) return;
    final addresses = <String>[];
    for (final token in input.split(RegExp(r'\s+'))) {
      final address = token.trim();
      if (address.isNotEmpty && !addresses.contains(address)) {
        addresses.add(address);
      }
    }
    if (addresses.isEmpty) return;
    if (addresses.length == 1) {
      await _run(
        () async => _install(
          await _repository.prepareModule(url: addresses.single, scope: _scope),
          origin: 'local',
        ),
      );
      return;
    }
    await _run(() async {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _BatchAddressInstallDialog(
          addresses: addresses,
          installOne: (address) async {
            final module = await _repository.prepareModule(url: address, scope: _scope);
            final warning = await _applyInstall(module, origin: 'local');
            return warning ?? zh('${module.displayName} 已安装');
          },
        ),
      );
    });
  }

  /// 导入 TVBox 订阅地址：py 源/采集站装进本子软件（物理分开），
  /// lives 进电视，JAR/JS 源跳过并在结果里逐条列出，不静默丢。
  Future<void> _installSubscription() async {
    final input = await showDialog<String>(
      context: context,
      builder: (_) => const _AddressDialog(),
    );
    if (input == null) return;
    final url = input.split(RegExp(r'\s+')).firstWhere(
      (token) => token.trim().isNotEmpty,
      orElse: () => '',
    );
    if (url.isEmpty) return;
    await _run(() async {
      final report = await _repository.importTvBoxSubscription(
        url.trim(),
        scope: _scope,
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(zh('订阅导入结果')),
          content: SingleChildScrollView(child: Text(zh(report.summaryText()))),
          actions: [
            FocusRing(
              radius: 20,
              child: FilledButton(
                autofocus: true,
                onPressed: () => Navigator.pop(context),
                child: Text(zh('知道了')),
              ),
            ),
          ],
        ),
      );
    });
  }

  Future<void> _uninstall(SourceModule module) async {
    // 內置模組隨安裝包派送，唔可以卸載，只可以停用（核心亦會拒絕）。
    if (module.bundled) return;
    if (await _confirmUninstall(module)) await _remove(module);
  }

  Future<bool> _confirmUninstall(SourceModule module) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zh('卸载 ${module.displayName}？')),
        content: Text(zh('该站源的追剧、观看记录和已下载视频会保留，但在重新安装前不再显示，正在下载的集会暂停。')),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(zh('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(zh('卸载')),
            ),
          ),
        ],
      ),
    );
    return accepted == true;
  }

  Future<void> _remove(SourceModule module) => _run(() async {
    if (module.bundled) return; // 內置模組唔可以卸載，只可以停用。
    if (_repository.supportsDownloads && SourceSite.isAvailable(module.id)) {
      await _repository.controlDownloads('pauseSource', id: module.id);
    }
    await _repository.uninstallModule(module.id, scope: _scope);
    _show(zh('${module.displayName} 已卸载'));
  });

  Future<void> _toggle(SourceModule module, bool value) {
    final repository = _repository;
    return saveSetting(context, () async {
      await _store.setSourceEnabled(module.id, value);
      if (!value && repository.supportsDownloads) {
        await repository.controlDownloads('pauseSource', id: module.id);
      }
    });
  }

  ValueChanged<bool>? _toggleFor(SourceModule module) =>
      module.error.isEmpty && SourceSite.isAvailable(module.id)
      ? (value) => _toggle(module, value)
      : null;

  Future<void> _details(SourceModule module) => showDialog<void>(
    context: context,
    builder: (_) => _ModuleDialog(module: module, install: false),
  );

  Future<void> _menu(SourceModule module, ModuleIndexEntry? update) =>
      showDialog<void>(
        context: context,
        builder: (menu) => ListenableBuilder(
          listenable: _store,
          builder: (menu, _) {
            final enabled = _canInstall;
            return _ModuleMenu(
              module: module,
              update: update,
              enabled: _store.sourceEnabled(module.id),
              onToggle: _toggleFor(module),
              store: _store,
              onLibrarySync: () => _syncLibrary(module.id),
              onUpdate: update != null && enabled
                  ? () {
                      Navigator.pop(menu);
                      _installIndexed(update);
                    }
                  : null,
              onUninstall: enabled
                  ? () async {
                      if (!await _confirmUninstall(module) || !menu.mounted) {
                        return;
                      }
                      Navigator.pop(menu);
                      await _remove(module);
                    }
                  : null,
            );
          },
        ),
      );

  Widget _list(List<Widget> children) => ListView.separated(
    padding: AppScope.of(context).television
        ? const EdgeInsets.fromLTRB(24, 8, televisionInset, 27)
        : const EdgeInsets.fromLTRB(16, 8, 16, 24),
    itemCount: children.length,
    itemBuilder: (_, index) => children[index],
    separatorBuilder: (_, _) => const SizedBox(height: 12),
  );

  /// 搜尋過濾：名稱或標識包含關鍵字（唔分大小寫）。
  bool _matches(String name, String id) {
    final query = _query.trim().toLowerCase();
    return query.isEmpty ||
        name.toLowerCase().contains(query) ||
        id.toLowerCase().contains(query);
  }

  /// 已安裝/線上倉庫 tab 頂部搜尋框，輸入即時過濾。
  Widget _searchBar() => Padding(
    padding: AppScope.of(context).television
        ? const EdgeInsets.fromLTRB(24, 8, televisionInset, 4)
        : const EdgeInsets.fromLTRB(16, 8, 16, 4),
    child: SearchField(
      hint: '搜索模块名称或标识',
      controller: _searchController,
      onChanged: (value) => setState(() => _query = value),
      onSubmitted: (_) {},
    ),
  );

  bool get _searchableTab => _tabs.index == 0;

  /// 「需登入」判定同登入與驗證專頁一致：manifest 有 auth 申報
  /// （含 authUrl fallback）而且有 account 能力。
  bool _needsLogin(SourceModule module) =>
      module.effectiveAuth != null &&
      module.capabilities.contains('account');

  /// [updateIds] 係有可用更新嘅已安裝模組 id（跟「更新全部」
  /// 同一偵測 availableModuleUpdates，尊重「此版本不再提醒」）。
  bool _matchesFilter(
    _ModuleFilter filter,
    SourceModule module,
    Set<String> updateIds,
  ) => switch (filter) {
    _ModuleFilter.all => true,
    _ModuleFilter.enabled => _store.sourceEnabled(module.id),
    _ModuleFilter.disabled => !_store.sourceEnabled(module.id),
    _ModuleFilter.needsLogin => _needsLogin(module),
    _ModuleFilter.adult => module.adult,
    _ModuleFilter.hasUpdate => updateIds.contains(module.id),
  };

  List<SourceModule> _selectedModules(List<SourceModule> modules) => [
    for (final module in modules)
      if (_selected.contains(module.id)) module,
  ];

  void _toggleSelected(String id) => setState(() {
    if (!_selected.remove(id)) _selected.add(id);
  });

  /// 全選／取消全選一組模組（本組或當前可見清單共用）。
  void _toggleSelectAll(List<SourceModule> group) => setState(() {
    final ids = group.map((module) => module.id);
    if (group.isNotEmpty && ids.every(_selected.contains)) {
      _selected.removeAll(ids);
    } else {
      _selected.addAll(ids);
    }
  });

  /// 批量啟用／停用：逐個行返單個開關嘅邏輯（停用時暫停該源下載）。
  Future<void> _batchSetEnabled(
    List<SourceModule> modules,
    bool value,
  ) async {
    final targets = _selectedModules(modules)
        .where(
          (module) =>
              _toggleFor(module) != null &&
              _store.sourceEnabled(module.id) != value,
        )
        .toList();
    if (targets.isEmpty) {
      _show(zh(value ? '所选模块已全部启用' : '所选模块已全部停用'));
      return;
    }
    await _run(() async {
      for (final module in targets) {
        await _store.setSourceEnabled(module.id, value);
        if (!value && _repository.supportsDownloads) {
          await _repository.controlDownloads('pauseSource', id: module.id);
        }
      }
      _show(zh(value ? '已启用 ${targets.length} 个模块' : '已停用 ${targets.length} 个模块'));
    });
  }

  /// 批量卸載：先確認（列明數目），再逐個行返單個卸載嘅邏輯
  /// （暫停下載→uninstallModule，同步 tombstone 照舊）；內置模組
  /// 自動跳過，唔會卸載。
  Future<void> _batchUninstall(List<SourceModule> modules) async {
    // 內置模組唔可以卸載：批量卸載自動跳過，只可以停用。
    final selected = _selectedModules(modules);
    final targets = [
      for (final module in selected)
        if (!module.bundled) module,
    ];
    final skipped = selected.length - targets.length;
    if (targets.isEmpty) {
      if (skipped > 0) _show(zh('所选均为内置模块，只能停用不能卸载'));
      return;
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zh('卸载 ${targets.length} 个模块？')),
        content: Text(
          zh(
            '这些站源的追剧、观看记录和已下载视频会保留，但在重新安装前不再显示，正在下载的集会暂停。'
            '${skipped > 0 ? '另有 $skipped 個內置模組只能停用，本次將跳過。' : ''}',
          ),
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(zh('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(zh('卸载')),
            ),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    await _run(() async {
      for (final module in targets) {
        if (_repository.supportsDownloads &&
            SourceSite.isAvailable(module.id)) {
          await _repository.controlDownloads('pauseSource', id: module.id);
        }
        await _repository.uninstallModule(module.id, scope: _scope);
      }
      _selected.removeAll(targets.map((module) => module.id));
      _show(zh('已卸载 ${targets.length} 个模块'));
    });
  }

  /// 已安裝 tab 頂部篩選列：分类 chips 整行（测速/批量管理在页签行）。
  Widget _filterBar(List<SourceModule> modules, Set<String> updateIds) {
    int count(_ModuleFilter filter) => modules
        .where(
          (module) =>
              _matches(module.name, module.id) &&
              _matchesFilter(filter, module, updateIds),
        )
        .length;
    Widget chip(_ModuleFilter filter, String label) => GlassChip(
      label: zh(label),
      badge: '${count(filter)}',
      selected: _effectiveFilter == filter,
      onTap: () => setState(() => _filter = filter),
    );
    // 测速/批量管理已上移到页签行（手动后面），分类 chips 独占整行完整显示。
    return HorizontalScrollArrows(
      builder: (context, controller) => SingleChildScrollView(
        controller: controller,
        scrollDirection: Axis.horizontal,
        child: Row(
          spacing: 8,
          children: [
            chip(_ModuleFilter.all, '全部'),
            chip(_ModuleFilter.enabled, '已启用'),
            chip(_ModuleFilter.disabled, '已停用'),
            chip(_ModuleFilter.needsLogin, '需登录'),
            if (_showAdult) chip(_ModuleFilter.adult, '18+'),
            chip(_ModuleFilter.hasUpdate, '有更新'),
          ],
        ),
      ),
    );
  }

  /// 批量模式底部浮動操作列：已選數、全選當前、批量啟用／停用／卸載。
  Widget _batchBar(List<SourceModule> modules, List<SourceModule> visible) {
    final theme = Theme.of(context);
    final enabled = !_busy && _selected.isNotEmpty;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: GlassSurface(
          borderRadius: BorderRadius.circular(24),
          child: Material(
            type: MaterialType.transparency,
            child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  zh('已选 ${_selected.length} 个'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                TextButton(
                  onPressed: visible.isEmpty
                      ? null
                      : () => _toggleSelectAll(visible),
                  child: Text(zh('全选当前')),
                ),
                FilledButton.tonal(
                  onPressed: enabled
                      ? () => _batchSetEnabled(modules, true)
                      : null,
                  child: Text(zh('批量启用')),
                ),
                FilledButton.tonal(
                  onPressed: enabled
                      ? () => _batchSetEnabled(modules, false)
                      : null,
                  child: Text(zh('批量停用')),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: theme.colorScheme.errorContainer,
                    foregroundColor: theme.colorScheme.onErrorContainer,
                  ),
                  onPressed: enabled ? () => _batchUninstall(modules) : null,
                  child: Text(zh('批量卸载')),
                ),
              ],
            ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _reorder(List<SourceModule> modules, int from, int to) async {
    final ids = [for (final module in modules) module.id];
    ids.insert(to, ids.removeAt(from));
    // 仓鼠：排序按子软件分开存，只写本边（scope）顺序。
    setState(() => _moving = ids);
    await saveSetting(
      context,
      () => _store.setSourceOrder(ids, scope: _scope),
    );
    if (mounted) setState(() => _moving = null);
  }

  /// 分組顯示次序：組內跟 [modules] 原次序，組間按正常影視→
  /// 限制級→漫畫→圖片。拖動排序以此顯示次序為準寫回 sourceOrder。
  List<SourceModule> _grouped(List<SourceModule> modules) => [
    for (var group = 0; group < moduleGroupTitles.length; group++)
      for (final module in modules)
        if (moduleGroupOf(adult: module.adult, comic: module.comic, image: module.image, novel: module.novel, shortDrama: module.shortDrama) == group)
          module,
  ];

  Widget _reorderable(
    List<SourceModule> modules,
    List<Widget> header,
    Widget Function(SourceModule) card,
  ) {
    final display = _grouped(modules);
    // children 混入分組標題（不可拖）；拖動索引要換算回模組索引。
    final children = <Widget>[];
    final isModuleChild = <bool>[];
    var childIndex = 0;
    for (var group = 0; group < moduleGroupTitles.length; group++) {
      final members = [
        for (final module in display)
          if (moduleGroupOf(adult: module.adult, comic: module.comic, image: module.image, novel: module.novel, shortDrama: module.shortDrama) == group)
            module,
      ];
      if (members.isEmpty) continue;
      children.add(
        Padding(
          key: ValueKey('group-$group'),
          padding: const EdgeInsets.only(bottom: 12),
          child: _SectionHeader(
            title: moduleGroupTitles[group],
            count: members.length,
          ),
        ),
      );
      isModuleChild.add(false);
      childIndex++;
      for (final module in members) {
        children.add(
          ReorderableDelayedDragStartListener(
            key: ValueKey(module.id),
            index: childIndex,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: card(module),
            ),
          ),
        );
        isModuleChild.add(true);
        childIndex++;
      }
    }
    int moduleIndexOf(int child) =>
        isModuleChild.take(child).where((value) => value).length;
    return ReorderableListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      buildDefaultDragHandles: false,
      header: header.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(spacing: 12, children: header),
            ),
      onReorderItem: (from, to) {
        final fromModule = moduleIndexOf(from);
        var toModule = moduleIndexOf(to);
        if (from < to && isModuleChild[from]) toModule--;
        if (fromModule == toModule) return;
        _reorder(display, fromModule, toModule);
      },
      proxyDecorator: (child, _, animation) => ScaleTransition(
        scale: Tween(begin: 1.0, end: 1.03).animate(animation),
        child: Material(type: MaterialType.transparency, child: child),
      ),
      children: children,
    );
  }

  Widget _installedTab() {
    final modules = switch (_modules) {
      final loaded? => visibleInstalledModules(
        _arranged(
          [
            for (final module in loaded)
              if (module.scope == _scope) module,
          ],
          // 仓鼠：先按本 scope 自己的排序，未排过的按全域次序兜底
          // （影视 scope 的排序键即旧 sourceOrder，行为不变）。
          _moving ??
              [
                ..._store.sourceOrderForScope(_scope),
                for (final site in SourceSite.allValues) site.id,
              ],
        ),
        showAdultContent: _showAdult,
      ),
      null => null,
    };
    // 綠色模式隱藏咗已安裝成人模組：清單係子集，唔俾拖動
    // 排序（寫回 sourceOrder 會跌咗隱藏模組嘅位置）。
    final hidesAdult =
        !_showAdult && (_modules?.any((module) => module.adult) ?? false);
    final enabled = _canInstall;
    final latest = <String, ModuleIndexEntry>{};
    for (final entry in _index?.entries ?? const <ModuleIndexEntry>[]) {
      final current = latest[entry.id];
      if (current == null ||
          isNewerModuleVersion(entry.version, current.version)) {
        latest[entry.id] = entry;
      }
    }
    Widget card(SourceModule module) => _InstalledCard(
      module: module,
      health: _health[module.id],
      update: _updateFor(module, latest[module.id]),
      enabled: _store.sourceEnabled(module.id),
      onToggle: _toggleFor(module),
      store: _store,
      onLibrarySync: () => _syncLibrary(module.id),
      onDetails: AppScope.of(context).television
          ? () => _menu(module, _updateFor(module, latest[module.id]))
          : () => _details(module),
      onUpdate: enabled ? () => _installIndexed(latest[module.id]!) : null,
      onUninstall: enabled ? () => _uninstall(module) : null,
      batchMode: _batchMode,
      selected: _selected.contains(module.id),
      onSelectToggle: () => _toggleSelected(module.id),
    );
    // 一鍵更新全部的數目跟啟動提示同一偵測（availableModuleUpdates，
    // 尊重「此版本不再提醒」）；冇可更新就唔出掣。
    final updates = availableModuleUpdates(
      modules ?? const [],
      _index?.entries ?? const [],
      ModuleUpdatePreferences(_store.preferences).ignored,
    );
    final updateIds = {for (final update in updates) update.module.id};
    final header = [
      if (_error case final error?) _Note(error),
      if (updates.isNotEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: FocusRing(
            radius: 20,
            child: FilledButton.icon(
              onPressed: enabled ? () => _updateAll(updates) : null,
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text(zh('更新全部（${updates.length}）')),
            ),
          ),
        ),
      if (modules != null) _filterBar(modules, updateIds),
    ];
    // 搜尋中唔俾拖動排序：過濾後嘅子集寫回 sourceOrder 會亂序。
    final visible = modules == null
        ? null
        : [
            for (final module in modules)
              if (_matches(module.name, module.id) &&
                  _matchesFilter(_effectiveFilter, module, updateIds))
                module,
          ];
    // 篩選中／批量模式唔俾拖動排序（同搜尋中一樣，子集寫回會亂序；
    // 批量模式撳行係選取，唔係拖動）。
    if (visible != null &&
        _query.trim().isEmpty &&
        _effectiveFilter == _ModuleFilter.all &&
        !hidesAdult &&
        !_batchMode &&
        visible.length > 1 &&
        !_store.locked &&
        !AppScope.of(context).television) {
      return _reorderable(visible, header, card);
    }
    final list = _list([
      ...header,
      if (visible == null && _error == null)
        const _Loading()
      else if (visible != null && visible.isEmpty && modules!.isEmpty)
        _Note(zh(hidesAdult ? '没有符合的模块' : _emptyInstalledNote))
      else if (visible != null && visible.isEmpty)
        _Note(zh('没有符合的模块'))
      else if (visible != null)
        for (var group = 0; group < moduleGroupTitles.length; group++)
          if (visible.any(
            (module) =>
                moduleGroupOf(adult: module.adult, comic: module.comic, image: module.image, novel: module.novel, shortDrama: module.shortDrama) == group,
          )) ...[
            _SectionHeader(
              title: moduleGroupTitles[group],
              count: visible
                  .where(
                    (module) =>
                        moduleGroupOf(
                          adult: module.adult,
                          comic: module.comic,
                          image: module.image,
                          novel: module.novel,
                          shortDrama: module.shortDrama,
                        ) ==
                        group,
                  )
                  .length,
              onSelectAll: _batchMode
                  ? () => _toggleSelectAll([
                      for (final module in visible)
                        if (moduleGroupOf(
                              adult: module.adult,
                              comic: module.comic,
                              image: module.image,
                              novel: module.novel,
                              shortDrama: module.shortDrama,
                            ) ==
                            group)
                          module,
                    ])
                  : null,
            ),
            for (final module in visible)
              if (moduleGroupOf(adult: module.adult, comic: module.comic, image: module.image, novel: module.novel, shortDrama: module.shortDrama) ==
                  group)
                card(module),
          ],
    ]);
    if (!_batchMode || modules == null) return list;
    return Column(
      children: [
        Expanded(child: list),
        _batchBar(modules, visible ?? const []),
      ],
    );
  }

  /// 在線倉庫頂部分類 chips：全部＋各組（只出有未安裝模組嘅組），
  /// 數目係未安裝總數，唔隨搜尋跳動；同搜尋框一齊過濾。
  Widget _catalogGroupBar(List<int> counts, int? selectedGroup) {
    Widget chip(int? group, String label, int count) => GlassChip(
      label: zh(label),
      badge: '$count',
      selected: selectedGroup == group,
      onTap: () => setState(() => _catalogGroup = group),
    );
    return HorizontalScrollArrows(
      builder: (context, controller) => SingleChildScrollView(
        controller: controller,
        scrollDirection: Axis.horizontal,
        child: Row(
          spacing: 8,
          children: [
            chip(null, '全部', counts.fold(0, (sum, count) => sum + count)),
            for (var group = 0; group < moduleGroupTitles.length; group++)
              if (counts[group] > 0)
                chip(group, moduleGroupTitles[group], counts[group]),
          ],
        ),
      ),
    );
  }

  Widget _catalogTab({required bool bundled}) {
    final enabled = _canInstall;
    final installed = {for (final module in _modules ?? const []) module.id};
    final installedVersions = {
      for (final module in _modules ?? const []) module.id: module.version,
    };
    final missing = _missingSources(_store, _repository);
    final warning = bundled ? '' : _index?.warning ?? '';
    // 綠色模式：成人模組唔入清單，分類 chips 數目同
    // 「安裝全部」自然唔計佢哋，口徑跟顯示一致。
    final listed = visibleCatalogEntries(
      [
        for (final entry in _index?.entries ?? const <ModuleIndexEntry>[])
          if (entry.bundled == bundled) entry,
      ],
      showAdultContent: _showAdult,
    );
    // 清單空但其實有成人模組俾綠色模式隱藏：空狀態唔好講
    // 「還沒有模組／都已安裝」，講沒有符合的模組。
    final hiddenUninstalled =
        !_showAdult &&
        (_index?.entries.any(
              (entry) =>
                  entry.bundled == bundled &&
                  entry.adult &&
                  (bundled || !installed.contains(entry.id)),
            ) ??
            false);
    // 內置 tab 連已安裝嘅內置模組都列出（標示已安裝），等用戶
    // 知道邊啲係內置；線上倉庫照舊只列未安裝。
    final unordered = [
      for (final entry in listed)
        if (bundled || !installed.contains(entry.id)) entry,
    ];
    // 組內排序：有待恢復記錄的排前，其餘跟索引原次序（Dart sort
    // 唔穩定，加原索引做 tiebreak）。
    final entries = [
      for (var group = 0; group < moduleGroupTitles.length; group++)
        ...([
              for (final (index, entry) in unordered.indexed)
                if (moduleGroupOf(adult: entry.adult, comic: entry.comic, image: entry.image, novel: entry.novel, shortDrama: entry.shortDrama) ==
                    group)
                  (index, entry),
            ]..sort((a, b) {
              final byMissing = (missing.containsKey(a.$2.id) ? 0 : 1)
                  .compareTo(missing.containsKey(b.$2.id) ? 0 : 1);
              return byMissing != 0 ? byMissing : a.$1.compareTo(b.$1);
            }))
            .map((pair) => pair.$2),
    ];
    // 線上倉庫跟分類 chips 同搜尋框一齊過濾顯示（AND）；
    // 「安裝全部」仍以全部未安裝為準。揀咗嗰組已經冇未安裝
    // 模組（例如啱啱裝晒）就當全部，唔好俾用戶困喺空清單。
    final counts = catalogGroupCounts(entries);
    final selectedGroup = bundled ||
            (_catalogGroup != null && counts[_catalogGroup!] == 0)
        ? null
        : _catalogGroup;
    final visible = bundled
        ? entries
        : filterCatalogEntries(entries, group: selectedGroup, query: _query);
    return _list([
      if (warning.isNotEmpty) _Note(warning),
      if (!bundled && entries.isNotEmpty) _catalogGroupBar(counts, selectedGroup),
      if (!bundled && entries.isNotEmpty)
        SettingsCard(
          children: [
            SettingsTile(
              icon: Icons.download_rounded,
              title: '安装全部站源',
              subtitle: '在线仓库里还有 ${entries.length} 个未安装',
              enabled: enabled,
              onTap: enabled ? () => _installAll(entries) : null,
            ),
          ],
        ),
      if (_indexError ?? _error case final error?)
        _Note(error)
      else if (_index == null || _modules == null)
        const _Loading()
      else if (listed.isEmpty && warning.isEmpty)
        _Note(
          zh(
            hiddenUninstalled
                ? '没有符合的模块'
                : bundled
                ? '这个安装包没有内置模块。'
                : '仓库里还没有模块。',
          ),
        )
      else if (entries.isEmpty && listed.isNotEmpty)
        _Note(
          zh(
            hiddenUninstalled
                ? '没有符合的模块'
                : bundled
                ? '内置模块都已安装。'
                : '仓库里的模块都已安装。',
          ),
        )
      else if (visible.isEmpty && entries.isNotEmpty)
        _Note(zh('没有符合的模块'))
      else
        for (var group = 0; group < moduleGroupTitles.length; group++)
          if (visible.any(
            (entry) =>
                moduleGroupOf(adult: entry.adult, comic: entry.comic, image: entry.image, novel: entry.novel, shortDrama: entry.shortDrama) == group,
          )) ...[
            // 揀咗單一分類時 chip 本身已標明，唔重複分段標題。
            if (selectedGroup == null)
              _SectionHeader(
                title: moduleGroupTitles[group],
                count: visible
                    .where(
                      (entry) =>
                          moduleGroupOf(adult: entry.adult, comic: entry.comic, image: entry.image, novel: entry.novel, shortDrama: entry.shortDrama) ==
                          group,
                    )
                    .length,
              ),
            for (final entry in visible)
              if (moduleGroupOf(adult: entry.adult, comic: entry.comic, image: entry.image, novel: entry.novel, shortDrama: entry.shortDrama) == group)
                _IndexCard(
                  entry: entry,
                  installButtonKey:
                      !bundled && entry.id == visible.first.id
                      ? _coachInstallKey
                      : null,
                  records: missing[entry.id],
                  installedVersion: bundled
                      ? installedVersions[entry.id]
                      : null,
                  onInstall: enabled && !installed.contains(entry.id)
                      ? () => _installIndexed(entry)
                      : null,
                ),
          ],
    ]);
  }

  Widget _manualTab() {
    final enabled = _canInstall;
    // 仓鼠：动漫/短剧导入入口点明只进本子软件，不串台。
    final scopeSuffix = switch (_scope) {
      'anime' => '，只导入到动漫',
      'shortdrama' => '，只导入到短剧',
      _ => '',
    };
    return _list([
      GroupCard(
        children: [
          SettingsTile(
            title: '选择本地文件',
            subtitle: '可多选多个模块 zip 批量安装$scopeSuffix',
            enabled: enabled,
            onTap: enabled ? _installFile : null,
          ),
        ],
      ),
      GroupCard(
        children: [
          SettingsTile(
            title: '导入源地址',
            subtitle: '粘贴模块 zip 地址，可多行批量导入$scopeSuffix',
            enabled: enabled,
            onTap: enabled ? _installAddress : null,
          ),
        ],
      ),
      // TVBox 订阅：影视/动漫/短剧手动区入口，源只进本子软件。
      if (_scope == 'video' || _scope == 'anime' || _scope == 'shortdrama')
        GroupCard(
          children: [
            SettingsTile(
              title: '导入订阅地址',
              subtitle: 'TVBox 订阅：py 源与采集站装到本子软件，直播进电视$scopeSuffix',
              enabled: enabled,
              onTap: enabled ? _installSubscription : null,
            ),
          ],
        ),
    ]);
  }

  // 在线仓库页签已移除，刷新按钮不再显示（索引仍在后台加载，
  // 供已安装页的更新提示使用）。
  Widget? _refreshButton() => null;

  /// 测速＋批量管理（原在已安装分类行，hao 要求上移到页签行、
  /// 放在「手动」后面同一行；只在已安装页签显示）。
  Widget _speedBatchButtons() {
    final hasModules =
        _modules?.any((module) => module.scope == _scope) ?? false;
    final style = OutlinedButton.styleFrom(
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      textStyle: const TextStyle(fontSize: 13),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!_batchMode) ...[
          OutlinedButton.icon(
            style: style,
            onPressed: _checkingHealth || !hasModules ? null : _checkHealth,
            icon: _checkingHealth
                ? const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.speed_rounded, size: 16),
            label: Text(zh(_checkingHealth ? '测速中' : '测速')),
          ),
          const SizedBox(width: 6),
        ],
        if (_batchMode)
          FilledButton.tonalIcon(
            style: style,
            onPressed: () => setState(() {
              _batchMode = false;
              _selected.clear();
            }),
            icon: const Icon(Icons.check_rounded, size: 16),
            label: Text(zh('完成批量')),
          )
        else
          OutlinedButton.icon(
            style: style,
            onPressed: hasModules
                ? () => setState(() => _batchMode = true)
                : null,
            icon: const Icon(Icons.checklist_rounded, size: 16),
            label: Text(zh('批量管理')),
          ),
      ],
    );
  }

  Widget _tabBar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: Row(
      children: [
        Flexible(
          child: TabBar(
            controller: _tabs,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelStyle: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
            unselectedLabelStyle: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w500,
            ),
            tabs: [for (final label in _tabLabels) Tab(text: zh(label))],
          ),
        ),
        if (_tabs.index == 0) ...[
          _speedBatchButtons(),
          const SizedBox(width: 8),
        ],
      ],
    ),
  );

  Widget _body() => Column(
    children: [
      if (_busy) const LinearProgressIndicator(),
      if (_searchableTab) _searchBar(),
      Expanded(
        child: TabBarView(
          controller: _tabs,
          children: [_installedTab(), _manualTab()],
        ),
      ),
    ],
  );

  Widget _content() => switch (_tabs.index) {
    0 => _installedTab(),
    _ => _manualTab(),
  };

  void _select(int index) => _tabs.index = index;

  FocusNode? _detailTarget({required bool resume}) {
    final last = _detailScope.focusedChild;
    if (resume && last != null && last.canRequestFocus) return last;
    final first = FocusTraversalGroup.of(
      context,
    ).findFirstFocus(_detailScope, ignoreCurrentFocus: true);
    return first == _detailScope ? null : first;
  }

  KeyEventResult _onGroupsKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final target = _detailTarget(resume: true);
    if (target == null) return KeyEventResult.ignored;
    revealFocus(target);
    return KeyEventResult.handled;
  }

  KeyEventResult _onDetailKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    if (focus != null && focus.focusInDirection(TraversalDirection.left)) {
      return KeyEventResult.handled;
    }
    revealFocus(_groupFocus[_tabs.index]);
    return KeyEventResult.handled;
  }

  Widget _groupList() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(televisionInset, 27, 12, 0),
        child: SizedBox(
          height: 48,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                zh(_title),
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
      ),
      Expanded(
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(televisionInset, 4, 16, 27),
            children: [
              for (final (index, label) in _tabLabels.indexed)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: SettingsGroupItem(
                    label: label,
                    selected: index == _tabs.index,
                    focusNode: _groupFocus[index],
                    autofocus: index == _tabs.index,
                    onTap: () => _select(index),
                    onFocus: () => _select(index),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _detail() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 27, televisionInset, 0),
        child: SizedBox(
          height: 48,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    zh(_tabLabels[_tabs.index]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              if (_tabs.index == 0) _speedBatchButtons(),
              ?_refreshButton(),
            ],
          ),
        ),
      ),
      if (_busy) const LinearProgressIndicator(),
      if (_searchableTab) _searchBar(),
      Expanded(
        child: KeyedSubtree(key: ValueKey(_tabs.index), child: _content()),
      ),
    ],
  );

  Widget _television() => PopScope(
    canPop: !_detailFocused,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) revealFocus(_groupFocus[_tabs.index]);
    },
    child: Scaffold(
      body: SafeArea(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 280,
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (_, event) => _onGroupsKey(event),
                child: FocusScope(node: _groupsScope, child: _groupList()),
              ),
            ),
            Expanded(
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: (focused) =>
                    setState(() => _detailFocused = focused),
                onKeyEvent: (_, event) => _onDetailKey(event),
                child: FocusScope(node: _detailScope, child: _detail()),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _store,
    builder: (context, _) => AppScope.of(context).television
        ? _television()
        : Scaffold(
            appBar: AppBar(
              title: Text(zh(_title)),
              actions: [
                IconButton(
                  icon: _checkingHealth
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.monitor_heart_outlined),
                  tooltip: zh('健康检查'),
                  onPressed: _checkingHealth ? null : _checkHealth,
                ),
                IconButton(
                  icon: Icon(
                    _store.sortSourcesByLatency
                        ? Icons.sort_rounded
                        : Icons.sort_outlined,
                  ),
                  tooltip: zh('按延迟排序站源'),
                  onPressed: () => saveSetting(
                    context,
                    () => _store.setSortSourcesByLatency(
                      !_store.sortSourcesByLatency,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.key_outlined),
                  tooltip: zh('登入與驗證'),
                  onPressed: () => openPage<void>(
                    context,
                    (_) => AuthHubPage(store: _store),
                  ),
                ),
                ?_refreshButton(),
                const SizedBox(width: 8),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: _tabBar(),
              ),
            ),
            body: DropTarget(
              onDragDone: (details) => unawaited(
                _installDropped([
                  for (final file in details.files) file.path,
                ]),
              ),
              child: _body(),
            ),
          ),
  );
}


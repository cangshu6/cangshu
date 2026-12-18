import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../module_updates.dart';
import '../../source_modules.dart';
import '../../store_gate.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';

Future<String?> applyModuleInstall(
  AppRepository repository,
  LocalStore store,
  SourceModule module, {
  bool enable = true,
  String origin = '',
}) async {
  final id = await repository.installModule(module.token, origin: origin);
  // 記錄安裝來源（store/builtin/local）：同步同篩選功能只支援
  // store/builtin，本機側載模組一律排除。核心亦會寫一份 sidecar。
  if (origin.isNotEmpty) {
    await store.recordModuleOrigin(id, origin);
  }
  // 成人旗標快照：之後卸載模組，綠色模式仍判斷到佢的記錄。
  await store.recordAdultSnapshot(
    id,
    module.adult || (module.live && !module.livePublic),
  );
  if (enable && !module.installed) {
    await store.setSourceEnabled(id, true);
  }
  final site = SourceSite.byId(id);
  if (site.devices && !await repository.sourceDevices(id)) {
    try {
      if (!await repository.sourceDevices(id, register: true)) {
        throw AppFailure(zh('设备注册未完成'));
      }
    } catch (failure) {
      return zh('${module.displayName} 已安装，但$failure；下次打开应用时会再次注册');
    }
  }
  return null;
}

/// 批量安裝進度回報：逐個項目開始（running）同完成
/// （succeeded/failed，failed 帶錯誤訊息）時通知。
enum IndexedInstallStatus { running, succeeded, failed }

Future<({int succeeded, int failed, String message})> installIndexedModules(
  AppRepository repository,
  LocalStore store,
  List<ModuleIndexEntry> entries, {
  bool enable = true,
  String verb = '安装',
  bool Function()? canContinue,
  void Function(int index, IndexedInstallStatus status, String? error)?
  onProgress,
}) async {
  final failures = <String>[];
  final notices = <String>[];
  var succeeded = 0;
  final gate = StoreGate(store, repository);
  for (var index = 0; index < entries.length; index++) {
    final entry = entries[index];
    if (canContinue != null && !canContinue()) break;
    onProgress?.call(index, IndexedInstallStatus.running, null);
    try {
      final warning = await applyModuleInstall(
        repository,
        store,
        await gate.prepareIndexed(entry),
        enable: enable,
        origin: entry.bundled ? 'builtin' : 'store',
      );
      succeeded++;
      if (warning != null) notices.add(warning);
      onProgress?.call(index, IndexedInstallStatus.succeeded, null);
    } catch (failure) {
      failures.add('${zhContent(entry.name)}：$failure');
      onProgress?.call(index, IndexedInstallStatus.failed, '$failure');
    }
  }
  final message = succeeded == 0 && failures.isNotEmpty
      ? '站源$verb失败：${failures.join('；')}'
      : [
          '已$verb $succeeded 个站源',
          if (failures.isNotEmpty)
            '${failures.length} 个失败：${failures.join('；')}',
          ...notices,
        ].join('，');
  return (succeeded: succeeded, failed: failures.length, message: zh(message));
}

Future<void> offerRestoredModules(
  BuildContext context,
  LocalStore store,
) async {
  final wanted = store.takeRestoredModules();
  if (wanted.isEmpty || store.locked) return;
  final epoch = store.profileEpoch;
  final repository = AppScope.of(context).repository;
  final messenger = ScaffoldMessenger.of(context);
  final List<ModuleIndexEntry> entries;
  final List<String> unknown;
  try {
    final installed = {
      for (final module in await repository.modules()) module.id,
    };
    final latest = <String, ModuleIndexEntry>{};
    for (final entry in (await StoreGate(store, repository).fetchIndex())
        .entries) {
      final current = latest[entry.id];
      if (current == null ||
          isNewerModuleVersion(entry.version, current.version)) {
        latest[entry.id] = entry;
      }
    }
    final missing = [
      for (final id in wanted)
        if (!installed.contains(id)) id,
    ];
    entries = [for (final id in missing) ?latest[id]];
    unknown = [
      for (final id in missing)
        if (!latest.containsKey(id)) id,
    ];
  } catch (failure) {
    messenger.showSnackBar(
      SnackBar(content: Text(zh('无法读取模块仓库，备份里的模块未安装：$failure'))),
    );
    return;
  }
  if (entries.isEmpty ||
      !context.mounted ||
      store.locked ||
      store.profileEpoch != epoch) {
    return;
  }
  final accepted = await showDialog<bool>(
    context: context,
    builder: (_) => BatchInstallDialog(
      entries: entries,
      title: '安装备份里的模块？',
      message: [
        '备份里有 ${entries.length} 个模块本机还没有安装，安装后按备份里的站源开关启用。',
        if (unknown.isNotEmpty) '另有 ${unknown.length} 个模块不在仓库里，需要手动安装。',
      ].join(''),
    ),
  );
  if (accepted != true ||
      !context.mounted ||
      store.locked ||
      store.profileEpoch != epoch) {
    return;
  }
  messenger.showSnackBar(
    SnackBar(content: Text(zh('正在安装 ${entries.length} 个模块'))),
  );
  final result = await installIndexedModules(
    repository,
    store,
    entries,
    enable: false,
    canContinue: () => !store.locked && store.profileEpoch == epoch,
  );
  if (context.mounted && store.profileEpoch == epoch) {
    messenger.showSnackBar(SnackBar(content: Text(zh(result.message))));
  }
}

class BatchInstallDialog extends StatelessWidget {
  const BatchInstallDialog({
    super.key,
    required this.entries,
    required this.title,
    required this.message,
  });
  final List<ModuleIndexEntry> entries;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final adult = entries.where((entry) => entry.adult).length;
    return AlertDialog(
      title: Text(zh(title)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(zh(message)),
            Text(zh('各站源可访问的域名和功能，安装后可在「已安装」里查看。')),
            for (final entry in entries)
              Row(
                spacing: 8,
                children: [
                  Expanded(child: Text(zh('${zhContent(entry.name)} · ${entry.version}'))),
                  if (entry.adult)
                    Text(zh('限制级'), style: TextStyle(color: colors.error)),
                ],
              ),
            if (adult > 0)
              Text(
                zh('包含 $adult 个限制级站源。'),
                style: TextStyle(color: colors.error),
              ),
            Text(zh('安装失败的会跳过，完成后提示结果。')),
          ],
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
            child: Text(zh('全部安装')),
          ),
        ),
      ],
    );
  }
}

enum _BatchItemStatus { pending, running, succeeded, failed, cancelled }

/// 一鍵更新全部的進度對話框：逐個行返單個更新路徑
/// （StoreGate 下載＋驗證＋安裝，enable:false 保留啟用狀態同
/// 設定），逐項顯示等待／更新中／完成／失敗。撳取消會完成
/// 當前一個再停，其餘標已取消；個別失敗唔阻礙其餘，完結
/// 出成功／失敗總結（連失敗名單）。
class BatchUpdateDialog extends StatefulWidget {
  const BatchUpdateDialog({
    super.key,
    required this.updates,
    required this.repository,
    required this.store,
    this.skippedLocked = 0,
    this.canContinue,
  });
  final List<ModuleUpdate> updates;
  final AppRepository repository;
  final LocalStore store;

  /// 因贊助碼未解鎖而跳過的更新數，總結時提示。
  final int skippedLocked;
  final bool Function()? canContinue;

  @override
  State<BatchUpdateDialog> createState() => _BatchUpdateDialogState();
}

class _BatchUpdateDialogState extends State<BatchUpdateDialog> {
  late final _statuses = List.filled(
    widget.updates.length,
    _BatchItemStatus.pending,
  );
  late final _errors = List<String?>.filled(widget.updates.length, null);
  var _cancelled = false;
  var _done = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Future<void> _run() async {
    await installIndexedModules(
      widget.repository,
      widget.store,
      [for (final update in widget.updates) update.latest],
      enable: false,
      verb: '更新',
      canContinue: () =>
          !_cancelled && (widget.canContinue?.call() ?? true),
      onProgress: (index, status, error) {
        if (!mounted) return;
        setState(() {
          _statuses[index] = switch (status) {
            IndexedInstallStatus.running => _BatchItemStatus.running,
            IndexedInstallStatus.succeeded => _BatchItemStatus.succeeded,
            IndexedInstallStatus.failed => _BatchItemStatus.failed,
          };
          if (error != null) _errors[index] = error;
        });
      },
    );
    if (!mounted) return;
    setState(() {
      // 取消（或 canContinue 中止）後未開始的標已取消。
      for (var i = 0; i < _statuses.length; i++) {
        if (_statuses[i] == _BatchItemStatus.pending) {
          _statuses[i] = _BatchItemStatus.cancelled;
        }
      }
      _done = true;
    });
  }

  int _count(_BatchItemStatus status) =>
      _statuses.where((value) => value == status).length;

  Widget _statusIcon(_BatchItemStatus status, ColorScheme colors) =>
      switch (status) {
        _BatchItemStatus.pending => Icon(
          Icons.schedule_rounded,
          color: colors.onSurfaceVariant,
        ),
        _BatchItemStatus.running => const SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        _BatchItemStatus.succeeded => Icon(
          Icons.check_circle_rounded,
          color: colors.primary,
        ),
        _BatchItemStatus.failed => Icon(
          Icons.error_rounded,
          color: colors.error,
        ),
        _BatchItemStatus.cancelled => Icon(
          Icons.cancel_rounded,
          color: colors.onSurfaceVariant,
        ),
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final total = widget.updates.length;
    final finished =
        _count(_BatchItemStatus.succeeded) + _count(_BatchItemStatus.failed);
    final failedNames = [
      for (var i = 0; i < total; i++)
        if (_statuses[i] == _BatchItemStatus.failed)
          widget.updates[i].module.displayName,
    ];
    return PopScope(
      canPop: _done,
      child: AlertDialog(
        title: Text(zh(_done ? '更新完成' : '正在更新站源')),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                Text(zh('已完成 $finished/$total')),
                LinearProgressIndicator(
                  value: total == 0 ? null : finished / total,
                ),
                for (var i = 0; i < total; i++)
                  Row(
                    spacing: 10,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: _statusIcon(_statuses[i], colors),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(zh(widget.updates[i].module.displayName)),
                            Text(
                              zh(
                                widget.updates[i].module.version.isEmpty
                                    ? '→ ${widget.updates[i].latest.version}'
                                    : '${widget.updates[i].module.version} → ${widget.updates[i].latest.version}',
                              ),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                            if (_errors[i] case final error?)
                              Text(
                                error,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.error,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                if (_done) ...[
                  const Divider(height: 1),
                  Text(
                    zh(
                      '成功 ${_count(_BatchItemStatus.succeeded)} · '
                      '失败 ${_count(_BatchItemStatus.failed)}'
                      '${failedNames.isEmpty ? '' : '（${failedNames.join('、')}）'}'
                      '${_count(_BatchItemStatus.cancelled) > 0 ? ' · 已取消 ${_count(_BatchItemStatus.cancelled)}' : ''}',
                    ),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (widget.skippedLocked > 0)
                    Text(
                      zh(
                        '另有 ${widget.skippedLocked} 個需要贊助碼解鎖，已跳過；請按個別站源的「更新」兌換。',
                      ),
                      style: TextStyle(color: colors.error),
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (_done)
            FocusRing(
              radius: 20,
              child: FilledButton(
                autofocus: true,
                onPressed: () => Navigator.pop(context),
                child: Text(zh('完成')),
              ),
            )
          else
            FocusRing(
              radius: 20,
              child: TextButton(
                onPressed: _cancelled
                    ? null
                    : () => setState(() => _cancelled = true),
                child: Text(zh(_cancelled ? '取消中…' : '取消')),
              ),
            ),
        ],
      ),
    );
  }
}

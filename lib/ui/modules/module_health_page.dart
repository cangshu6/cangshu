import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_update.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../module_health.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../widgets/adaptive_page_scaffold.dart';

/// 模組健康檢查頁（我的 → 模組健康檢查）：手動檢測已安裝模組，
/// 壞咗自動上傳回報俾伺服器（登入咗先上傳到；同模組同版本
/// 本地去重，唔重複上傳）。檢測只行分類/目錄/詳情各一次，
/// 唔傳帳號密碼、觀看紀錄或作品標題。
class ModuleHealthPage extends StatefulWidget {
  const ModuleHealthPage({
    super.key,
    required this.store,
    this.repository,
    this.uploader,
    this.paired,
  });

  final LocalStore store;

  /// 測試注入用；正式由 AppScope 攞。
  final AppRepository? repository;

  /// 上傳回報（回 accepted 數）；測試注入用，正式行 SyncEngine。
  final Future<int> Function(Map<String, Object?> payload)? uploader;

  /// 有冇登入同步帳號；測試注入用，正式睇 store.syncState。
  final bool? paired;

  @override
  State<ModuleHealthPage> createState() => _ModuleHealthPageState();
}

class _ModuleHealthPageState extends State<ModuleHealthPage> {
  bool _running = false;
  bool _uploading = false;
  bool _cancelled = false;
  int _done = 0;
  int _total = 0;
  final _results = <ModuleHealthResult>[];
  ModuleHealthSummary? _summary;
  String _status = '';

  /// 已檢測但未成功上傳嘅新故障（上傳失敗可以撳掣重試）。
  List<ModuleHealthFailure> _pendingReport = const [];

  @override
  void dispose() {
    _cancelled = true;
    super.dispose();
  }

  String get _platform => switch (Platform.operatingSystem) {
    'windows' || 'ios' || 'android' || 'macos' => Platform.operatingSystem,
    _ => 'unknown',
  };

  Future<void> _run() async {
    if (_running) return;
    final repository = widget.repository ?? AppScope.of(context).repository;
    setState(() {
      _running = true;
      _cancelled = false;
      _done = 0;
      _total = 0;
      _results.clear();
      _summary = null;
      _pendingReport = const [];
      _status = zh('正在检测已安装模块…');
    });
    try {
      final summary = await runModuleHealthCheck(
        repository: repository,
        isEnabled: widget.store.sourceEnabled,
        cancelled: () => _cancelled,
        onProgress: (done, total, result) {
          if (!mounted) return;
          setState(() {
            _done = done;
            _total = total;
            _results.add(result);
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _summary = summary;
        _running = false;
      });
      await _upload(summary);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _status = zh('检测失败：$error');
      });
    }
  }

  Future<void> _upload(ModuleHealthSummary summary) async {
    final reported = widget.store.moduleHealthReportedKeys;
    final fresh = [
      for (final failure in summary.failures)
        if (!reported.contains(failure.dedupeKey)) failure,
    ];
    if (summary.failures.isEmpty) {
      setState(
        () => _status = zh(
          '检测完成：${summary.okCount} 个模块正常'
          '${summary.skippedCount > 0 ? '，${summary.skippedCount} 个已停用跳过' : ''}，没有故障需要回报。',
        ),
      );
      return;
    }
    if (fresh.isEmpty) {
      setState(
        () => _status = zh(
          '检测完成：${summary.failures.length} 个模块有问题，'
          '之前已经回报过，不重复上传。',
        ),
      );
      return;
    }
    final paired = widget.paired ?? widget.store.syncState.paired;
    if (!paired) {
      setState(() {
        _pendingReport = fresh;
        _status = zh(
          '检测完成：${summary.failures.length} 个模块有问题。'
          '登录账号后才可以上传回报。',
        );
      });
      return;
    }
    setState(() {
      _uploading = true;
      _pendingReport = fresh;
      _status = zh('检测完成，正在上传 ${fresh.length} 个故障回报…');
    });
    try {
      final payload = buildHealthReportPayload(
        appVersion: displayAppVersion(await currentAppVersion()),
        appBuild: await currentBuildNumber(),
        platform: _platform,
        summary: summary,
        failuresToReport: fresh,
      );
      final uploader =
          widget.uploader ??
          (Map<String, Object?> body) =>
              AppScope.of(context).syncEngine!.reportModuleHealth(body);
      final accepted = await uploader(payload);
      await widget.store.markModuleHealthReported([
        for (final failure in fresh) failure.dedupeKey,
      ]);
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _pendingReport = const [];
        _status = zh(
          '检测完成：${summary.okCount} 个正常、'
          '${summary.failures.length} 个有问题，'
          '已上传 $accepted 个故障回报，谢谢。',
        );
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _status = zh('故障回报上传失败：$error。可以稍后再试。');
      });
    }
  }

  Future<void> _retryUpload() async {
    final summary = _summary;
    if (summary == null || _uploading || _running) return;
    await _upload(summary);
  }

  String _stageLabel(String stage) => zh(switch (stage) {
    'load' => '载入失败',
    'categories' => '分类失败',
    'catalog' => '目录失败',
    'detail' => '详情失败',
    _ => '检测失败',
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final sorted = [..._results]
      ..sort((a, b) {
        int rank(ModuleHealthResult r) => r.failure != null
            ? 0
            : r.skipped
            ? 2
            : 1;
        return rank(a).compareTo(rank(b));
      });
    return AdaptivePageScaffold(
      title: '模块健康检查',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Text(
            zh(
              '逐个检测已安装模块的分类、目录同详情是否正常。'
              '发现故障会自动上传回报（只传模块名、版本同错误类型，'
              '不传账号密码、观看记录或作品标题），方便尽快修复。',
            ),
            style: TextStyle(color: colors.onSurfaceVariant, height: 1.45),
          ),
          FilledButton.icon(
            onPressed: _running ? null : _run,
            icon: _running
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.health_and_safety_outlined),
            label: Text(
              zh(
                _running
                    ? '检测中 $_done/$_total'
                    : _summary == null
                    ? '开始检测'
                    : '重新检测',
              ),
            ),
          ),
          if (_running && _total > 0)
            LinearProgressIndicator(value: _done / _total),
          if (_status.isNotEmpty)
            Text(_status, style: const TextStyle(height: 1.45)),
          if (_pendingReport.isNotEmpty && !_uploading && !_running)
            OutlinedButton.icon(
              onPressed: _retryUpload,
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text(zh('重新上传回报')),
            ),
          for (final result in sorted)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                result.failure != null
                    ? Icons.error_outline_rounded
                    : result.skipped
                    ? Icons.pause_circle_outline_rounded
                    : Icons.check_circle_outline_rounded,
                color: result.failure != null
                    ? colors.error
                    : colors.onSurfaceVariant,
              ),
              title: Text(
                result.module.displayName.isEmpty
                    ? result.module.id
                    : result.module.displayName,
              ),
              subtitle: Text(
                result.failure != null
                    ? '${_stageLabel(result.failure!.stage)}'
                          '（${result.failure!.errorCode}）'
                    : result.skipped
                    ? zh(result.skippedReason)
                    : zh('正常'),
              ),
            ),
        ],
      ),
    );
  }
}

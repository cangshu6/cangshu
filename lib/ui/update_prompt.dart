import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../app_device.dart';
import '../app_http.dart';
import '../app_update.dart';
import '../core_bridge.dart';
import '../local_store.dart';
import '../module_errors.dart';
import '../store_gate.dart';
import '../sync_models.dart';
import '../zh_script.dart';
import 'app_scope.dart';
import 'modules/module_update_prompt.dart';
import 'widgets/focus_ring.dart';
import 'windows_update_helper.dart';

var _checked = false;
const _manualCooldown = Duration(seconds: 30);
DateTime? _lastManualCheck;
AppUpdate? _lastManualUpdate;

/// Widget test 注入點：換走真查更新（唔上網）；生產永遠 null。
@visibleForTesting
Future<AppUpdate?> Function(String currentVersion)? debugUpdateCheckerOverride;

@visibleForTesting
void debugResetUpdatePromptState() {
  _checked = false;
  _lastManualCheck = null;
  _lastManualUpdate = null;
  debugUpdateCheckerOverride = null;
}

enum _UpdateChoice { mute, skip, dismiss, download }

Future<void> runStartupChecks(
  BuildContext context,
  LocalStore store, {
  bool checkModules = true,
}) async {
  await _checkAppUpdateAtStartup(context, store);
  if (checkModules && context.mounted) {
    await checkModuleUpdatesAtStartup(context, store);
  }
}

Future<void> _checkAppUpdateAtStartup(
  BuildContext context,
  LocalStore store,
) async {
  if (_checked) return;
  _checked = true;
  final repository = AppScope.of(context).repository;
  final String current;
  final AppUpdate update;
  try {
    current = await currentAppVersion();
    if (!store.checkUpdates) return;
    final checker = debugUpdateCheckerOverride;
    final latest = checker != null
        ? await checker(current)
        : await StoreGate(store, repository).checkUpdate(current);
    if (latest == null) return;
    update = latest;
  } catch (_) {
    return;
  }
  if (update.version == store.ignoredUpdate || !context.mounted) return;
  // 呢個平台冇可下載安裝包就唔好彈：彈咗撳更新只會死路，
  // 之後每次啟動再彈。
  if (currentUpdatePlatform().isNotEmpty && _platformAsset(update) == null) {
    return;
  }
  final choice = await _askUpdate(context, current, update, manual: false);
  switch (choice) {
    case _UpdateChoice.mute:
      await store.setCheckUpdates(false);
    case _UpdateChoice.skip:
      await store.setIgnoredUpdate(update.version);
    case _UpdateChoice.download:
      if (context.mounted) await _downloadAndInstall(context, update);
    case _UpdateChoice.dismiss || null:
      return;
  }
}

Future<void> checkUpdateManually(BuildContext context) async {
  final scope = AppScope.of(context);
  final repository = scope.repository;
  final syncStore = scope.store ?? scope.syncEngine?.store;
  final messenger = ScaffoldMessenger.of(context);
  final String current;
  final AppUpdate? update;
  try {
    current = await currentAppVersion();
    final last = _lastManualCheck;
    if (last != null && DateTime.now().difference(last) < _manualCooldown) {
      update = _lastManualUpdate;
    } else {
      final checker = debugUpdateCheckerOverride;
      // syncStore 為 null 都行伺服器路（預設地址、未登入查），
      // 唔再跌返核心公開檢查（repo 私有必 404）。
      update = checker != null
          ? await checker(current)
          : syncStore != null
          ? await StoreGate(syncStore, repository).checkUpdate(current)
          : await StoreGate.checkUpdateOnServer(
              serverUrl: defaultSyncServerUrl,
              currentVersion: current,
            );
      _lastManualCheck = DateTime.now();
      _lastManualUpdate = update;
    }
  } catch (failure) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          failure is AppFailure ? zh('检查更新失败：$failure') : zh('检查更新失败，请稍后再试'),
        ),
      ),
    );
    return;
  }
  if (update == null) {
    messenger.showSnackBar(SnackBar(content: Text(zh('已是最新版本'))));
    return;
  }
  if (currentUpdatePlatform().isNotEmpty && _platformAsset(update) == null) {
    messenger.showSnackBar(SnackBar(content: Text(zh('此平台暂无可下载的安装包，请稍后再试'))));
    return;
  }
  if (!context.mounted) return;
  final choice = await _askUpdate(context, current, update, manual: true);
  if (choice == _UpdateChoice.download && context.mounted) {
    await _downloadAndInstall(context, update);
  }
}

Future<_UpdateChoice?> _askUpdate(
  BuildContext context,
  String current,
  AppUpdate update, {
  required bool manual,
}) {
  return showDialog<_UpdateChoice>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(zh('发现新版本 ${displayAppVersion(update.version)}')),
      content: Text(
        manual
            ? zh('当前版本 ${displayAppVersion(current)}。')
            : zh(
                '当前版本 ${displayAppVersion(current)}。选「不再提醒」后可在设置 › 关于中重新打开检查更新。',
              ),
      ),
      actions: [
        for (final (choice, label) in [
          if (!manual) (_UpdateChoice.mute, zh('不再提醒')),
          if (!manual) (_UpdateChoice.skip, zh('忽略此版本')),
          (_UpdateChoice.dismiss, zh('忽略')),
        ])
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () => Navigator.pop(dialogContext, choice),
              child: Text(label),
            ),
          ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            autofocus: true,
            onPressed: () =>
                Navigator.pop(dialogContext, _UpdateChoice.download),
            child: Text(zh('更新')),
          ),
        ),
      ],
    ),
  );
}

AppUpdateAsset? _platformAsset(AppUpdate update) {
  // StoreGate 已揀好平台資產（assets 通常得一個）；呢度用同一份
  // 選擇邏輯再確認，唔好兩邊各寫一份揀錯 ABI。
  // 只認平台揀中嗰個：得一個資產但係其他平台包嗰陣，
  // 照派會裝錯平台，寧願當冇包。
  return selectPlatformAsset(
    update.assets,
    platform: currentUpdatePlatform(),
    androidAbis: currentAndroidAbis(),
  );
}

Future<void> _downloadAndInstall(BuildContext context, AppUpdate update) async {
  final asset = _platformAsset(update);
  if (asset == null) {
    // The release page lives in a private repo and 404s for users, so
    // without a downloadable asset there is nowhere useful to send them.
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(zh('此平台暂无可下载的安装包，请稍后再试'))));
    return;
  }
  final messenger = ScaffoldMessenger.of(context);
  final result = await showDialog<Object?>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UpdateDownloadDialog(asset: asset),
  );
  if (result == null) {
    messenger.showSnackBar(SnackBar(content: Text(zh('已取消更新'))));
    return;
  }
  if (result is _DownloadFailure) {
    messenger.showSnackBar(
      SnackBar(content: Text(zh('更新失败：${maskErrorText('${result.failure}')}'))),
    );
    return;
  }
  final file = result as File;
  try {
    if (Platform.isWindows) {
      await _installWindows(file);
    } else if (Platform.isAndroid) {
      await _installAndroid(file);
    } else if (Platform.isIOS) {
      await _saveIosIpa(file);
      messenger.showSnackBar(
        SnackBar(content: Text(zh('安装包已保存，请用 Sideloadly 签名安装'))),
      );
    } else if (Platform.isMacOS) {
      await _openMacDmg(file);
      messenger.showSnackBar(
        SnackBar(content: Text(zh('安装包已打开，请将应用拖到「应用程序」文件夹'))),
      );
    }
  } catch (failure) {
    messenger.showSnackBar(
      SnackBar(content: Text(zh('更新失败：${maskErrorText('$failure')}'))),
    );
  }
}

class _DownloadFailure {
  const _DownloadFailure(this.failure);
  final Object failure;
}

class _UpdateDownloadDialog extends StatefulWidget {
  const _UpdateDownloadDialog({required this.asset});
  final AppUpdateAsset asset;

  @override
  State<_UpdateDownloadDialog> createState() => _UpdateDownloadDialogState();
}

class _UpdateDownloadDialogState extends State<_UpdateDownloadDialog> {
  double? _progress;
  var _status = zh('正在下载…');
  HttpClientRequest? _request;
  var _cancelled = false;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    try {
      final file = await _download();
      if (!mounted) return;
      Navigator.pop(context, file);
    } catch (failure) {
      if (!mounted) return;
      Navigator.pop(context, _cancelled ? null : _DownloadFailure(failure));
    }
  }

  void _cancel() {
    _cancelled = true;
    _request?.abort();
  }

  Future<File> _download() async {
    final directory = await getTemporaryDirectory();
    // 資產名嚟自伺服器：只取 basename，唔好俾 ../ 寫出暫存目錄。
    final rawName = widget.asset.name.split(RegExp(r'[/\\]')).last.trim();
    final safeName = rawName.isEmpty || rawName == '.' || rawName == '..'
        ? 'hopeapp-update'
        : rawName;
    final file = File('${directory.path}${Platform.pathSeparator}$safeName');
    final complete =
        widget.asset.size > 0 &&
        await file.exists() &&
        await file.length() == widget.asset.size;
    if (!complete) {
      final client = HttpClient(context: appSecurityContext);
      try {
        final request = await client.getUrl(Uri.parse(widget.asset.url));
        _request = request;
        final response = await request.close();
        if (response.statusCode != HttpStatus.ok) {
          throw zh('下载失败：HTTP ${response.statusCode}');
        }
        final total = response.contentLength > 0
            ? response.contentLength
            : widget.asset.size;
        final sink = file.openWrite();
        var received = 0;
        try {
          await for (final chunk in response) {
            if (_cancelled) throw zh('已取消');
            sink.add(chunk);
            received += chunk.length;
            if (mounted) {
              setState(
                () => _progress = total > 0
                    ? (received / total).clamp(0.0, 1.0)
                    : null,
              );
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
      } finally {
        client.close(force: true);
      }
      if (_cancelled) {
        await file.delete().catchError((_) => file);
        throw zh('已取消');
      }
    }
    if (widget.asset.size > 0 && await file.length() != widget.asset.size) {
      await file.delete().catchError((_) => file);
      throw zh('下载文件大小不符，请重试');
    }
    final digest = widget.asset.digest.trim().toLowerCase();
    final expected = digest.startsWith('sha256:')
        ? digest.substring('sha256:'.length)
        : digest;
    // 帶前綴同裸 hex 都驗；格式唔啱先跳過（舊伺服器冇 digest）。
    if (RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) {
      if (mounted) setState(() => _status = zh('正在验证…'));
      final actual = await sha256.bind(file.openRead()).first;
      if (actual.toString() != expected) {
        await file.delete().catchError((_) => file);
        throw zh('下载文件验证失败，请重试');
      }
    }
    return file;
  }

  @override
  Widget build(BuildContext context) {
    final progress = _progress;
    return AlertDialog(
      title: Text(zh('正在更新')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LinearProgressIndicator(value: progress),
          const SizedBox(height: 12),
          Text(
            progress == null
                ? _status
                : '$_status ${(progress * 100).toStringAsFixed(0)}%',
          ),
        ],
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(onPressed: _cancel, child: Text(zh('取消'))),
        ),
      ],
    );
  }
}

Future<void> _installWindows(File setup) async {
  final directory = await getTemporaryDirectory();
  final separator = Platform.pathSeparator;
  final logPath = '${directory.path}${separator}hopeapp-update.log';
  final nonce = newWindowsUpdateNonce();
  final readyPath =
      '${directory.path}$separator${windowsUpdateReadyFileName(nonce)}';
  final readyFile = File(readyPath);
  if (await readyFile.exists()) {
    await readyFile.delete().catchError((_) => readyFile);
  }
  final currentExe = Platform.resolvedExecutable;
  // Re-launch this exe in its native --hopeapp-update-helper mode (see
  // windows/runner/update_helper.cpp). No script hosts are involved, so
  // AV/ASR rules against hidden PowerShell cannot silently kill the update.
  await Process.start(
    currentExe,
    windowsUpdateHelperArgs(
      setupPath: setup.path,
      appPid: pid,
      currentExe: currentExe,
      logPath: logPath,
      readyPath: readyPath,
      nonce: nonce,
    ),
    mode: ProcessStartMode.detached,
  );
  // Only exit once the helper proves it is running by writing the ready
  // file with this attempt's nonce. Otherwise keep the app open and let
  // the caller show an error.
  final deadline = DateTime.now().add(const Duration(seconds: 8));
  while (DateTime.now().isBefore(deadline)) {
    String? content;
    try {
      if (await readyFile.exists()) {
        content = await readyFile.readAsString();
      }
    } catch (_) {
      content = null;
    }
    if (isWindowsUpdateReady(content, nonce)) {
      exit(0);
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw zh('更新助手未能启动，请稍后再试或手动下载安装程式');
}

Future<void> _installAndroid(File apk) async {
  try {
    await AppDevice.channel.invokeMethod('installApk', {'path': apk.path});
  } on PlatformException catch (failure) {
    if (failure.code == 'install_permission') {
      throw zh('请先允许本应用安装未知应用，然后再按更新');
    }
    rethrow;
  }
}

Future<void> _saveIosIpa(File ipa) async {
  // iOS cannot install an unsigned IPA in-app; hand the downloaded file
  // to the Files picker so the user can save it and sideload as usual.
  final saved = await FilePicker.saveFile(
    fileName: ipa.path.split(Platform.pathSeparator).last,
    bytes: await ipa.readAsBytes(),
    mimeType: 'application/octet-stream',
  );
  if (saved == null) throw zh('已取消保存');
}

Future<void> _openMacDmg(File dmg) async {
  final result = await Process.run('open', [dmg.path]);
  if (result.exitCode != 0) throw zh('无法打开安装包，请重试');
}

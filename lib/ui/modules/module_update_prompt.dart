import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../module_updates.dart';
import '../../store_gate.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import 'module_install.dart';

var _checked = false;
var _checking = false;
var _retried = false;

enum _ModuleUpdateChoice { later, ignore, update }

Future<void> checkModuleUpdatesAtStartup(
  BuildContext context,
  LocalStore store,
) async {
  bool allowed() => context.mounted && !store.locked && store.checkUpdates;
  if (_checked || _checking || !allowed()) return;
  _checking = true;
  final epoch = store.profileEpoch;
  final repository = AppScope.of(context).repository;
  final preferences = ModuleUpdatePreferences(store.preferences);
  final List<ModuleUpdate> updates;
  try {
    final gate = StoreGate(store, repository);
    // 加密模組要核心有密鑰先讀到 manifest/版本；啟動檢查行喺
    // syncEngine.start() 之前，唔先傳已存密鑰，加密模組版本會
    // 係空而俾誤判成全部可更新。applyStoredModuleKey 唔上網、
    // 失敗靜默，start() 之後再傳一次亦無妨。
    await gate.applyStoredModuleKey();
    final installed = await repository.modules();
    if (installed.isEmpty) {
      _checked = true;
      return;
    }
    final entries = (await gate.fetchIndex()).entries;
    // 先刷新權益快取，限制級更新唔會俾舊快取誤濾。
    await gate.refreshEntitlements();
    updates =
        availableModuleUpdates(
              installed,
              entries,
              // 「稍後」略過嘅批次同「不再提醒」一樣唔入啟動提示；
              // 商店出再新版（版本唔同）先再提。模組頁一鍵更新唔受
              // snooze 影響，嗰邊只尊重 ignored。
              {...preferences.snoozed, ...preferences.ignored},
            )
            .where(
              (update) =>
                  gate.canDownload(update.latest) &&
                  // 綠色模式唔彈成人模組更新，同商店隱藏一致；
                  // 新版改咗成人分類都要擋，唔好淨睇已安裝嗰個旗標。
                  (store.showAdultContent ||
                      (!update.module.adult && !update.latest.adult)),
            )
            .toList();
    _checked = true;
  } catch (_) {
    // 啟動嗰刻網絡未就緒之類嘅暫時失敗：30 秒後重試一次，
    // 唔好成個 session 都冇提示。
    if (!_retried) {
      _retried = true;
      Future.delayed(const Duration(seconds: 30), () {
        if (context.mounted) checkModuleUpdatesAtStartup(context, store);
      });
    }
    return;
  } finally {
    _checking = false;
  }
  if (!context.mounted ||
      !allowed() ||
      store.profileEpoch != epoch ||
      updates.isEmpty) {
    return;
  }
  final choice = await showDialog<_ModuleUpdateChoice>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(zh('站源有新版本')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Text(zh('${updates.length} 个已安装站源可以更新。')),
            Text(zh('站源更新可能修复播放、搜索等问题，建议及时更新。')),
            for (final update in updates)
              Text(
                update.module.version.isEmpty
                    ? '${zhContent(update.module.displayName)}  → ${update.latest.version}'
                    : '${zhContent(update.module.displayName)}  ${update.module.version} → ${update.latest.version}',
              ),
          ],
        ),
      ),
      actions: [
        for (final (choice, label) in [
          (
            _ModuleUpdateChoice.ignore,
            updates.length == 1 ? zh('此版本不再提醒') : zh('这些版本不再提醒'),
          ),
          (_ModuleUpdateChoice.later, zh('稍后')),
        ])
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () => Navigator.pop(dialog, choice),
              child: Text(label),
            ),
          ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(dialog, _ModuleUpdateChoice.update),
            child: Text(updates.length == 1 ? zh('更新') : zh('全部更新')),
          ),
        ),
      ],
    ),
  );
  if (!context.mounted || !allowed() || store.profileEpoch != epoch) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    if (choice == _ModuleUpdateChoice.ignore) {
      await preferences.ignore(updates);
    } else if (choice == _ModuleUpdateChoice.later || choice == null) {
      // 「稍後」或撳出對話框外關閉：記低呢批版本，下次開 app
      // 唔再彈同一批；商店出再新版先再提。
      await preferences.snooze(updates);
    } else if (choice == _ModuleUpdateChoice.update) {
      messenger.showSnackBar(
        SnackBar(content: Text(zh('正在更新 ${updates.length} 个站源'))),
      );
      final result = await installIndexedModules(
        repository,
        store,
        [for (final update in updates) update.latest],
        enable: false,
        verb: '更新',
        canContinue: () => !store.locked && store.profileEpoch == epoch,
      );
      if (allowed() && store.profileEpoch == epoch) {
        final text = result.succeeded == 0 && result.failed > 0
            ? result.message
            : zh('更新完成：${result.message}');
        messenger.showSnackBar(SnackBar(content: Text(text)));
      }
    }
  } catch (failure) {
    if (allowed() && store.profileEpoch == epoch) {
      messenger.showSnackBar(SnackBar(content: Text(zh('站源更新失败：$failure'))));
    }
  }
}

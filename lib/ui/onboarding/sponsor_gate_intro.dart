import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../onboarding_state.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../settings/settings_page.dart';
import '../widgets/focus_ring.dart';

/// 第一次撞贊助閘嘅說明彈窗（+217）。回 true 表示用戶揀
/// 「去贊助」，呼叫方繼續出既有兌換對話框；揀「遲啲先」
/// 或未登入（引導去登入，唔出贊助連結）回 false。
/// 已經出過就直接回 true，唔再打擾。
Future<bool> showSponsorGateIntroIfNeeded(
  BuildContext context,
  LocalStore store,
) async {
  if (store.coachSeen(CoachTip.sponsorGate)) return true;
  if (AppScope.of(context).television) return true;
  final loggedIn = store.syncState.paired;
  final go = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(zh('此模組需贊助後使用')),
      content: Text(
        zh(
          '目前可免費使用 11 個免費模組，其餘模組需贊助後使用。贊助一次，永久解鎖全部模組，透過 Telegram bot 辦理。',
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(zh('稍後再說')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(zh(loggedIn ? '前往贊助' : '前往登入')),
          ),
        ),
      ],
    ),
  );
  await store.setCoachSeen(CoachTip.sponsorGate);
  if (go != true || !context.mounted) return false;
  if (!loggedIn) {
    // 贊助連結只俾已登入帳號睇：未登入先引導登入。
    openSyncAccount(context, store);
    return false;
  }
  return true;
}

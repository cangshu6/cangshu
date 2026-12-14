import 'package:flutter/material.dart';

import '../local_store.dart';
import '../zh_script.dart';
import 'redeem_dialog.dart';
import 'widgets/focus_ring.dart';

/// 試用期三個提示（全部標準書面語中文，經 zh() 跟繁簡設定）：
///   1. 註冊成功：伺服器派咗試用先彈，話俾用戶聽有幾多日試用
///      （見 [showTrialWelcomeDialog]）；2026-12-15 起新註冊
///      無試用，伺服器唔再派 trial，呢個提示就唔彈。
///   2. 試用到期：提示需贊助先解鎖，去贊助入口（見 [maybeShowTrialPrompts]）。
///   3. 試用剩 1 日：開 app 時提示一次（見 [maybeShowTrialPrompts]）。
///
/// 去重規則：到期提示同剩 1 日提示各以 trialUntilMs 為 key 記入
/// SyncState（trialExpiredPromptShownForMs /
/// trialOneDayPromptShownForMs），同一個試用期各只彈一次；
/// 新試用（新註冊、trialUntilMs 唔同）可再彈。標記喺彈出之前
/// 已經寫入，就算用戶撳走對話框都計已提示，唔會重複彈。
/// 觸發點：開 app 時（AppShell 啟動檢查）同開帳號頁時
/// （SyncAccountView 已登入畫面首次顯示），兩個都行同一個
/// [maybeShowTrialPrompts]，唔會每次開頁都彈。

/// 同一次啟動內已認領咗嘅提示（防兩個觸發點併發重彈；
/// 持久去重靠 SyncState 標記）。
final _claimedPrompts = <String>{};

bool _claim(String key) => _claimedPrompts.add(key);

/// 註冊成功提示：只喺伺服器真係派咗試用嗰陣彈，話俾用戶聽有幾多日
/// 試用。日數用伺服器俾嘅實際剩餘日數；伺服器只話有試用、唔知幾多日時
/// 用約定嘅 3 日。2026-12-15 起新註冊無試用，伺服器唔再派 trial，
/// 呢個提示就唔彈，唔好再用舊嘅「註冊送 3 日」假設呃用戶。
/// 呼叫前要等權益刷新完成（經 [refreshEntitlements] 做一次新鮮嘅
/// /entitlements，唔用註冊嗰刻未刷新嘅舊快取做決定）：伺服器係權威，
/// app 唔加自己嘅截止判斷。由帳號頁喺註冊成功後呼叫一次。
Future<void> showTrialWelcomeDialog(
  BuildContext context,
  LocalStore store, {
  required Future<void> Function() refreshEntitlements,
}) async {
  // 註冊嗰陣 _acceptToken 只係 unawaited 咁觸發刷新，呢度讀快取
  // 可能仲係舊嘅；做多次新鮮查詢先決定，確保唔會向無試用嘅新帳號
  // 承諾試用。失敗靜默（refreshEntitlements 內部已吞錯），用返
  // 舊快取判斷——無試用資料就唔彈，寧缺勿假。
  await refreshEntitlements();
  if (!context.mounted) return;
  final trial = store.syncState.trialStatus;
  if (!trial.hasTrial || trial.expired) return;
  final days = trial.daysLeft ?? 3;
  // 伺服器俾咗準確到期時間就顯示埋（例如「试用期至 1 月 2 日」）；
  // 只有日數推算嘅唔當準確日期顯示（見 TrialStatus.untilIsExact）。
  final until = trial.untilIsExact ? trial.trialUntil : null;
  final endDate = until == null
      ? ''
      : '试用期至 ${until.month} 月 ${until.day} 日。';
  final goSponsor = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(zh('注册成功')),
      content: Text(
        zh(
          '你已获得 $days 日免费试用，试用期内可使用限制级站源。'
          '$endDate'
          '试用结束后，赞助即可继续使用。',
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(zh('去赞助')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(zh('知道了')),
          ),
        ),
      ],
    ),
  );
  if (goSponsor == true && context.mounted) {
    await openSponsorBot(context);
  }
}

/// 試用到期 / 剩 1 日提示（二揀一，唔會同一次彈兩個）：
/// 到期優先；未到期但剩 1 日就彈剩 1 日提示。
/// 每次呼叫前會先檢查持久標記，未彈過先彈。
Future<void> maybeShowTrialPrompts(
  BuildContext context,
  LocalStore store,
) async {
  final state = store.syncState;
  if (!state.paired) return;
  final trial = state.trialStatus;
  if (!trial.hasTrial) return;
  final untilMs = state.trialUntilMs;
  if (untilMs <= 0) return;

  if (trial.expired) {
    // 已贊助帳號唔彈到期提示：贊助後 adult 長期 true，
    // 試用到期唔影響解鎖，唔使騷擾。
    if (state.adultUnlocked) return;
    if (state.trialExpiredPromptShownForMs == untilMs) return;
    if (!_claim('expired:$untilMs')) return;
    await store.saveSyncState(
      state.copyWith(trialExpiredPromptShownForMs: untilMs),
    );
    if (!context.mounted) return;
    final goSponsor = await _askTrialExpired(context);
    if (goSponsor == true && context.mounted) {
      await openSponsorBot(context);
    }
    return;
  }

  if (trial.daysLeft == 1) {
    // 唔以 adultUnlocked 做閘：試用期內 adult 本來就係 true
    // （試用授權），用佢做閘會令提示永遠唔彈。假設伺服器對
    // 已贊助帳號唔再回傳 trial 欄位；若之後伺服器加咗
    // 區分贊助 / 試用嘅欄位，喺呢度加返閘。
    if (state.trialOneDayPromptShownForMs == untilMs) return;
    if (!_claim('oneday:$untilMs')) return;
    await store.saveSyncState(
      state.copyWith(trialOneDayPromptShownForMs: untilMs),
    );
    if (!context.mounted) return;
    final goSponsor = await _askTrialExpiring(context);
    if (goSponsor == true && context.mounted) {
      await openSponsorBot(context);
    }
  }
}

Future<bool?> _askTrialExpired(BuildContext context) => showDialog<bool>(
  context: context,
  builder: (dialog) => AlertDialog(
    title: Text(zh('试用期已结束')),
    content: Text(
      zh(
        '你的试用期已结束，限制级站源已锁定。'
        '赞助后即可继续使用，并可在所有装置上解锁。',
      ),
    ),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: () => Navigator.pop(dialog, false),
          child: Text(zh('暂不赞助')),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(
          autofocus: true,
          onPressed: () => Navigator.pop(dialog, true),
          child: Text(zh('去赞助')),
        ),
      ),
    ],
  ),
);

Future<bool?> _askTrialExpiring(BuildContext context) => showDialog<bool>(
  context: context,
  builder: (dialog) => AlertDialog(
    title: Text(zh('试用期将于明天结束')),
    content: Text(
      zh(
        '你的试用期还剩 1 天，明天结束后限制级站源将会锁定。'
        '赞助后即可继续使用，并可在所有装置上解锁。',
      ),
    ),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: () => Navigator.pop(dialog, false),
          child: Text(zh('暂不赞助')),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(
          autofocus: true,
          onPressed: () => Navigator.pop(dialog, true),
          child: Text(zh('去赞助')),
        ),
      ),
    ],
  ),
);

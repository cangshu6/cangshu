import 'dart:async';

import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../zh_script.dart';
import '../shell/app_shell.dart' show openPage;
import '../settings/settings_rows.dart';
import 'onboarding_page.dart';

/// 設定「使用說明」（+217）：常見問題可展開，底部有
/// 「重看新手教學」重置引導狀態並重播首開教學。
class HelpSection extends StatelessWidget {
  const HelpSection({super.key, required this.store});
  final LocalStore store;

  static const _faqs = [
    (
      '如何註冊帳號？',
      '帳號名稱為 3–32 個字元，只可使用英文字母、數字及 _ . -，首字須為英文字母或數字，不支援中文；密碼至少 8 位，須包含大寫字母、小寫字母與數字。',
    ),
    (
      '試用期如何計算？',
      '自註冊起計 3 日，可試用全部模組；同一裝置不可重複申請試用；2026 年 12 月 15 日 00:00（香港時間）起，新註冊帳號不再提供試用期，已開始的試用期照常計算至結束。',
    ),
    (
      '如何贊助與兌換？',
      '透過 Telegram bot @hopeappvip_bot 贊助（¥38，付款連結支援支付寶與信用卡），取得贊助碼後在 App 帳號同步頁兌換，即可永久解鎖；贊助碼未使用不會過期。',
    ),
    (
      '已贊助為何仍顯示試用倒數？',
      '贊助狀態與試用期分開顯示。已贊助為永久解鎖，試用期結束不會影響使用。',
    ),
    (
      '商店找不到模組？',
      '請下拉刷新商店或重新開啟 App；綠色模式會隱藏成人模組；下載模組需先登入帳號。',
    ),
    (
      '綠色模式是甚麼？',
      '開啟後會隱藏成人模組與成人直播源。',
    ),
    (
      'iOS 如何更新？',
      '在 App 內檢查更新，下載 IPA 後使用簽名工具（Sideloadly）安裝。',
    ),
    (
      '播放設定在哪裡？',
      '豎屏播放時點擊頂欄齒輪按鈕（或長按畫面中央），橫屏播放有可見按鈕；清晰度需片源提供多個畫質才可選擇，彈幕需模組提供彈幕來源才會顯示。',
    ),
  ];

  Future<void> _replay(BuildContext context) async {
    await store.resetCoachTips();
    if (!context.mounted) return;
    openPage<void>(context, (_) => OnboardingPage(store: store));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        SettingsCard(
          children: [
            for (final (question, answer) in _faqs)
              ExpansionTile(
                title: Text(zh(question)),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    zh(answer),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      height: 1.6,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
          ],
        ),
        SettingsCard(
          children: [
            ListTile(
              leading: const Icon(Icons.school_outlined),
              title: Text(zh('重新觀看新手教學')),
              subtitle: Text(zh('重播首開教學，並重置各處引導提示')),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => unawaited(_replay(context)),
            ),
          ],
        ),
      ],
    );
  }
}

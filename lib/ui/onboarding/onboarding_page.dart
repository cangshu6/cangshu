import 'dart:async';

import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../onboarding_state.dart';
import '../../zh_script.dart';
import '../widgets/focus_ring.dart';

/// 首開新手教學（+217）：3 頁，可跳過，睇完唔再出。
/// 顯示條件見 onboarding_state.dart；說明頁「重看新手教學」
/// 亦經呢頁重播（推出路由，睇完 pop 返）。
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  final _pages = PageController();
  var _index = 0;
  var _busy = false;

  static const _slides = [
    (
      Icons.grid_view_rounded,
      '歡迎使用 Hopeapp',
      '內容由模組提供。先到模組商店下載模組，即可開始觀看影片、漫畫與小說。',
    ),
    (
      Icons.timer_outlined,
      '註冊即享 3 日試用',
      '試用期內可試用全部模組。試用結束後保留 12 個免費模組，其餘模組需贊助後使用。2026 年 12 月 15 日起，新註冊帳號不再提供試用期。',
    ),
    (
      Icons.favorite_rounded,
      '贊助永久全解鎖',
      '透過 Telegram bot 贊助並兌換，即可永久解鎖全部模組。如不想看到成人內容，可開啟綠色模式隱藏。',
    ),
  ];

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<void> _finish() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.store.setOnboardingSeenVersion(onboardingVersion);
    } catch (_) {
      // 保存失敗都照入 App，唔好卡住新用戶喺教學頁。
    }
    if (!mounted) return;
    // 重播（說明頁推出）就 pop 返；首開（home）標記寫入後
    // home 會自動切去 AppShell，canPop 為 false。
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  void _next() {
    if (_index >= _slides.length - 1) {
      unawaited(_finish());
    } else {
      unawaited(
        _pages.nextPage(
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final last = _index >= _slides.length - 1;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              children: [
                Expanded(
                  child: PageView.builder(
                    controller: _pages,
                    itemCount: _slides.length,
                    onPageChanged: (index) =>
                        setState(() => _index = index),
                    itemBuilder: (context, index) {
                      final (icon, title, body) = _slides[index];
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(32, 48, 32, 16),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 76,
                              height: 76,
                              decoration: BoxDecoration(
                                color: colors.primaryContainer,
                                borderRadius: BorderRadius.circular(22),
                              ),
                              child: Icon(
                                icon,
                                size: 38,
                                color: colors.onPrimaryContainer,
                              ),
                            ),
                            const SizedBox(height: 28),
                            Text(
                              zh(title),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              zh(body),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                height: 1.65,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < _slides.length; i++)
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 240),
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        width: i == _index ? 20 : 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: i == _index
                              ? colors.primary
                              : colors.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: FocusRing(
                      radius: 14,
                      child: FilledButton(
                        autofocus: true,
                        onPressed: _busy ? null : _next,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Text(zh(last ? '開始使用' : '下一步')),
                      ),
                    ),
                  ),
                ),
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    onPressed: _busy ? null : () => unawaited(_finish()),
                    child: Text(zh('跳過')),
                  ),
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

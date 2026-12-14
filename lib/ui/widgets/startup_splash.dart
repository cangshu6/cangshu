import 'package:flutter/material.dart';

import '../../app_build.dart';
import '../../zh_script.dart';

/// 啟動動畫最短顯示時間：太短會閃一下，太長拖慢入 App。
const startupSplashMinDuration = Duration(milliseconds: 700);

/// 啟動動畫上限：初始源／模組清單遲遲未就緒都唔無限等，
/// 到時淡出露返主畫面（loading skeleton／錯誤頁）。
const startupSplashMaxDuration = Duration(seconds: 4);

/// 啟動動畫係咪可以淡出：bootstrap 失敗即刻露錯誤頁；
/// 主畫面（shell）要等 store 就緒＋初始源入到探索清單
/// （模組註冊表／加密 key 到齊，唔會先閃內置紅果再跳模組）
/// 先淡出；條款／鎖定／教學頁唔使等初始源。最短顯示
/// [startupSplashMinDuration]，最長 [startupSplashMaxDuration]。
bool startupSplashReady({
  required bool storeReady,
  required bool shellVisible,
  required bool initialSourceReady,
  required Duration elapsed,
  bool bootstrapFailed = false,
}) {
  if (bootstrapFailed) return true;
  if (elapsed >= startupSplashMaxDuration) return true;
  if (!storeReady || elapsed < startupSplashMinDuration) return false;
  return !shellVisible || initialSourceReady;
}

/// 啟動動畫：品牌標記（菲林框＋H）淡入放大、App 名、細進度條。
/// 蓋住主畫面 loading，載入完成由呼叫方淡出（AnimatedOpacity）。
class StartupSplash extends StatefulWidget {
  const StartupSplash({super.key});

  @override
  State<StartupSplash> createState() => _StartupSplashState();
}

class _StartupSplashState extends State<StartupSplash>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
  )..forward();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final curve = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );
    return ColoredBox(
      color: theme.scaffoldBackgroundColor,
      child: Center(
        child: FadeTransition(
          opacity: curve,
          child: ScaleTransition(
            scale: Tween(begin: 0.92, end: 1.0).animate(curve),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 88,
                  height: 88,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(22),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [colors.primary, colors.tertiary],
                    ),
                  ),
                  child: Stack(
                    children: [
                      // 菲林孔：左右兩列小圓點。
                      for (final side in [10.0, 68.0])
                        Positioned(
                          left: side,
                          top: 12,
                          child: Column(
                            spacing: 10,
                            children: [
                              for (var i = 0; i < 4; i++)
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: colors.onPrimary.withValues(
                                      alpha: 0.75,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      Center(
                        child: Text(
                          'H',
                          style: TextStyle(
                            fontSize: 44,
                            fontWeight: FontWeight.w800,
                            color: colors.onPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  zh(appName),
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 22),
                SizedBox(
                  width: 120,
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    borderRadius: BorderRadius.circular(2),
                    backgroundColor: colors.surfaceContainerHighest,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

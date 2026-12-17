import 'package:flutter/material.dart';

import '../../javbus.dart';
import '../../local_store.dart';
import '../../theme_color.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import '../widgets/motion/motion_widgets.dart';
import 'settings_rows.dart';

const themeModes = {'light': '浅色', 'dark': '深色', 'system': '跟随系统'};

const themeStyles = {'classic': '原版', 'neon': '霓虹'};

const displayModes = {
  'auto': '自动识别设备',
  'television': '电视',
  'phone': '手机',
  'pad': '平板',
  'window': '窗口',
};

Map<String, String> get availableDisplayModes => {
  for (final MapEntry(:key, :value) in displayModes.entries)
    if (desktopPlatform || key != 'window') key: value,
};

String platformDisplayMode(String mode) =>
    mode == 'window' && !desktopPlatform ? 'pad' : mode;

class AppearanceSettings extends StatelessWidget {
  const AppearanceSettings({super.key, required this.store});
  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final systemColorAvailable = AppScope.of(context).systemColorAvailable;
    final following = systemColorAvailable && store.followSystemColor;
    return Column(
      spacing: 12,
      children: [
        GroupCard(
          children: [
            SettingsTile(
              title: '界面语言',
              subtitle:
                  chineseScriptModes[store.chineseScript] ??
                  chineseScriptModes['traditional']!,
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: '界面语言',
                  options: chineseScriptModes,
                  selected: store.chineseScript,
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setChineseScript(selection),
                  );
                }
              },
            ),
            const Divider(indent: 16, endIndent: 16),
            SettingsTile(
              title: '主题模式',
              subtitle: themeModes[store.themeMode] ?? themeModes['system']!,
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: '主题模式',
                  options: themeModes,
                  selected: store.themeMode,
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setThemeMode(selection),
                  );
                }
              },
            ),
            const Divider(indent: 16, endIndent: 16),
            SettingsTile(
              title: '主题风格',
              subtitle: themeStyles[store.themeStyle] ?? themeStyles['neon']!,
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: '主题风格',
                  options: themeStyles,
                  selected: store.themeStyle,
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setThemeStyle(selection),
                  );
                }
              },
            ),
            const Divider(indent: 16, endIndent: 16),
            SwitchTile(
              title: '纯黑深色模式',
              subtitle: '深色时背景改为纯黑，适合 OLED 屏幕',
              value: store.pureBlack,
              onChanged: (value) =>
                  saveSetting(context, () => store.setPureBlack(value)),
            ),
            const Divider(indent: 16, endIndent: 16),
            SettingsTile(
              title: '液态玻璃效果',
              subtitle: glassModes[store.glassMode] ?? glassModes['standard']!,
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: '液态玻璃效果',
                  options: glassModes,
                  selected: store.glassMode,
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setGlassMode(selection),
                  );
                }
              },
            ),
            const Divider(indent: 16, endIndent: 16),
            TileFocus(
              builder: (focusNode) => SwitchListTile(
                focusNode: focusNode,
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                title: Text(zh('跟随系统取色')),
                subtitle: Text(
                  zh(
                    systemColorAvailable
                        ? 'Android 12 及以上跟随壁纸，Windows 跟随系统强调色'
                        : '本机不支持系统取色，使用预设色板',
                  ),
                ),
                value: following,
                onChanged: systemColorAvailable
                    ? (value) => saveSetting(
                        context,
                        () => store.setFollowSystemColor(value),
                      )
                    : null,
              ),
            ),
            const Divider(indent: 16, endIndent: 16),
            Opacity(
              opacity: following ? 0.45 : 1,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(zh('预设色板'), style: text.titleMedium),
                        Text(
                          zh(following ? '关闭「跟随系统取色」后可选' : '选一个种子色生成整套配色'),
                          style: text.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        const colors = ThemeColor.values;
                        final columns =
                            constraints.maxWidth >= colors.length * 50
                            ? colors.length
                            : 4;
                        return Wrap(
                          runSpacing: 12,
                          children: [
                            for (final color in colors)
                              SizedBox(
                                width: constraints.maxWidth / columns,
                                child: _Swatch(
                                  color: color,
                                  selected:
                                      !following && store.themeColor == color,
                                  onPressed: following
                                      ? null
                                      : () => saveSetting(
                                          context,
                                          () => store.setThemeColor(color),
                                        ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        GroupCard(
          children: [
            if (!AppScope.of(context).television) ...[
              SwitchTile(
                title: '在主页显示「继续观看」',
                subtitle: '探索页顶部显示未看完的剧集大图',
                value: store.heroResume,
                onChanged: (value) =>
                    saveSetting(context, () => store.setHeroResume(value)),
              ),
              const Divider(indent: 16, endIndent: 16),
              SwitchTile(
                title: '在主页显示「今日推荐」',
                subtitle: '探索页顶部显示推荐剧集大图',
                value: store.heroFeatured,
                onChanged: (value) =>
                    saveSetting(context, () => store.setHeroFeatured(value)),
              ),
              const Divider(indent: 16, endIndent: 16),
              SettingsTile(
                title: '进入模块时顶部显示',
                subtitle: heroModes[store.heroMode] ?? heroModes['featured']!,
                onTap: () async {
                  final selection = await showOptionDialog(
                    context,
                    title: '进入模块时顶部显示',
                    options: heroModes,
                    selected: store.heroMode,
                  );
                  if (selection != null && context.mounted) {
                    await saveSetting(
                      context,
                      () => store.setHeroMode(selection),
                    );
                  }
                },
              ),
              const Divider(indent: 16, endIndent: 16),
              SwitchTile(
                title: '在主页显示模糊封面按钮',
                subtitle: '发现页站源按钮左边显示眼睛按钮，点一下模糊封面，再点恢复',
                value: store.blurCoversButton,
                onChanged: (value) => saveSetting(
                  context,
                  () => store.setBlurCoversButton(value),
                ),
              ),
              const Divider(indent: 16, endIndent: 16),
              SwitchTile(
                title: '模糊所有界面的封面',
                subtitle: store.blurCoversButton
                    ? '关闭后只模糊发现页的封面'
                    : '需先打开在主页显示模糊封面按钮',
                value: store.blurCoversButton && store.blurAllCovers,
                onChanged: store.blurCoversButton
                    ? (value) => saveSetting(
                        context,
                        () => store.setBlurAllCovers(value),
                      )
                    : null,
              ),
              const Divider(indent: 16, endIndent: 16),
              SettingsTile(
                title: '开屏自动模糊封面',
                subtitle: store.blurCoversButton
                    ? coverBlurLaunchModes[store.blurCoversLaunch]!
                    : '需先打开在主页显示模糊封面按钮',
                enabled: store.blurCoversButton,
                onTap: store.blurCoversButton
                    ? () async {
                        final selection = await showOptionDialog(
                          context,
                          title: '开屏自动模糊封面',
                          options: coverBlurLaunchModes,
                          selected: store.blurCoversLaunch,
                        );
                        if (selection != null && context.mounted) {
                          await saveSetting(
                            context,
                            () => store.setBlurCoversLaunch(selection),
                          );
                        }
                      }
                    : null,
              ),
              const Divider(indent: 16, endIndent: 16),
              SettingsTile(
                title: '卡片封面',
                subtitle:
                    '${coverCardAspectModes[store.coverCardAspect]}（发现页可按分类单独切换）',
                onTap: () async {
                  final selection = await showOptionDialog(
                    context,
                    title: '卡片封面',
                    options: coverCardAspectModes,
                    selected: store.coverCardAspect,
                  );
                  if (selection != null && context.mounted) {
                    await saveSetting(
                      context,
                      () => store.setCoverCardAspect(selection),
                    );
                  }
                },
              ),
            ],
            if (AppScope.of(context).television)
              SwitchTile(
                title: '搜索用字母键盘',
                subtitle: '开启后按确认键弹出字母键盘，可按拼音首字母搜；关闭时使用系统输入法',
                value: store.televisionKeyboard,
                onChanged: (value) => saveSetting(
                  context,
                  () => store.setTelevisionKeyboard(value),
                ),
              ),
          ],
        ),
        GroupCard(
          children: [
            SwitchTile(
              title: '内建思源黑体（推荐）',
              subtitle: '全 app 统一思源黑体；关闭改用系统原生字体',
              value: store.useBundledFont,
              onChanged: (value) =>
                  saveSetting(context, () => store.setUseBundledFont(value)),
            ),
            const Divider(indent: 16, endIndent: 16),
            SwitchTile(
              title: '底部栏显示影视库',
              subtitle: '关闭后收纳到「我的」页面入口',
              value: store.tabBarMaccms,
              onChanged: (value) => saveSetting(
                context,
                () => store.setTabBarShown(StowableTab.maccms, value),
              ),
            ),
            const Divider(indent: 16, endIndent: 16),
            SwitchTile(
              title: '底部栏显示直播',
              subtitle: '关闭后收纳到「我的」页面入口',
              value: store.tabBarLive,
              onChanged: (value) => saveSetting(
                context,
                () => store.setTabBarShown(StowableTab.live, value),
              ),
            ),
            const Divider(indent: 16, endIndent: 16),
            SwitchTile(
              title: '底部栏显示追剧',
              subtitle: '关闭后收纳到「我的」页面入口',
              value: store.tabBarFollow,
              onChanged: (value) => saveSetting(
                context,
                () => store.setTabBarShown(StowableTab.follow, value),
              ),
            ),
            // TMDB 只贊助：未贊助連設定開關都唔出。
            if (store.syncState.sponsored) ...[
              const Divider(indent: 16, endIndent: 16),
              SwitchTile(
                title: '底部栏显示 TMDB',
                subtitle: '关闭后收纳到「我的」页面入口',
                value: store.tabBarTmdb,
                onChanged: (value) => saveSetting(
                  context,
                  () => store.setTabBarShown(StowableTab.tmdb, value),
                ),
              ),
            ],
            // fix26 第 11 樣：未贊助／綠色模式完全隱藏日本AV，
            // 連設定開關都唔出（同底部欄／追劇頁同一門檻）。
            if (javbusVisible(
              sponsored: store.syncState.sponsored,
              showAdultContent: store.showAdultContent,
            )) ...[
              const Divider(indent: 16, endIndent: 16),
              SwitchTile(
                title: '底部栏显示日本AV',
                subtitle: '关闭后收纳到「我的」页面入口',
                value: store.tabBarJavbus,
                onChanged: (value) => saveSetting(
                  context,
                  () => store.setTabBarShown(StowableTab.javbus, value),
                ),
              ),
            ],
            const Divider(indent: 16, endIndent: 16),
            SwitchTile(
              title: '显示成人内容（18+ 片源）',
              subtitle: '关闭后限制级站源会在选源、搜索与直播中隐藏（绿色模式）',
              value: store.showAdultContent,
              onChanged: (value) =>
                  saveSetting(context, () => store.setShowAdultContent(value)),
            ),
          ],
        ),
        GroupCard(
          children: [
            SettingsTile(
              title: '界面模式',
              subtitle: displayModes[platformDisplayMode(store.displayMode)]!,
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: '界面模式',
                  options: availableDisplayModes,
                  selected: platformDisplayMode(store.displayMode),
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setDisplayMode(selection),
                  );
                }
              },
            ),
          ],
        ),
      ],
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.color,
    required this.selected,
    required this.onPressed,
  });
  final ThemeColor color;
  final bool selected;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = ColorScheme.fromSeed(
      seedColor: Color(color.seed),
      brightness: theme.brightness,
    );
    final white = color == ThemeColor.white;
    final ring = white ? theme.colorScheme.onSurface : scheme.primary;
    return Column(
      spacing: 6,
      children: [
        Semantics(
          button: true,
          selected: selected,
          label: zh(color.label),
          excludeSemantics: true,
          child: FocusRing(
            radius: 999,
            child: AnimatedContainer(
              duration: Motion.of(context, Motion.short),
              curve: Motion.standard,
              width: 50,
              height: 50,
              padding: const EdgeInsets.all(3),
              decoration: ShapeDecoration(
                shape: CircleBorder(
                  side: BorderSide(
                    color: selected ? ring : Colors.transparent,
                    width: 2,
                  ),
                ),
              ),
              child: Material(
                color: white ? Colors.white : scheme.primary,
                shape: CircleBorder(
                  side: white
                      ? BorderSide(color: theme.colorScheme.outline)
                      : BorderSide.none,
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onPressed,
                  child: ToggleIconSwitcher(
                    child: selected
                        ? Icon(
                            Icons.check_rounded,
                            key: const ValueKey(true),
                            color: white ? Colors.black : scheme.onPrimary,
                          )
                        : const SizedBox.shrink(key: ValueKey(false)),
                  ),
                ),
              ),
            ),
          ),
        ),
        Text(
          zh(color.label),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

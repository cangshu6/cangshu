import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_build.dart';
import '../../app_device.dart';
import '../../core_bridge.dart';
import '../../download_preferences.dart';
import '../../local_store.dart';
import '../../media_controls.dart';
import '../../mini_edge_snap.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../resource_settings.dart';
import '../../resource_settings_editor.dart';
import '../../window_on_top.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../onboarding/help_section.dart';
import '../player/danmaku_settings.dart';
import '../update_prompt.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import 'appearance_settings.dart';
import 'backup_actions.dart';
import 'boss_key_tile.dart';
import 'diary_view.dart';
import 'settings_rows.dart';
import 'sync_account_view.dart';
import 'storage_view.dart';

enum SettingsGroup {
  appearance('外观', Icons.palette_outlined),
  playback('播放', Icons.play_arrow_rounded),
  danmaku('弹幕', Icons.subtitles_outlined),
  slacking('摸鱼', Icons.set_meal_outlined),
  download('下载', Icons.download_rounded),
  storage('存储', Icons.folder_outlined),
  proxy('代理', Icons.language_rounded),
  metadata('演员资料', Icons.person_search_rounded),
  sync('账号同步', Icons.sync_rounded),
  help('使用说明', Icons.help_outline_rounded),
  about('关于', Icons.info_outline_rounded),
  diagnostics('诊断', Icons.receipt_long_outlined);

  const SettingsGroup(this._label, this.icon);
  final String _label;
  final IconData icon;

  /// Display label converted to the current script setting. Enum values
  /// must stay const, so conversion happens here instead of at the
  /// declaration; every display site (`Text(group.label)`,
  /// `_DetailHeader`, `SettingsTile`, `SettingsGroupItem`) reads this.
  String get label => zh(_label);

  // 仓鼠版设置页不显示「账号同步」（用户）、「关于」（含版本/检查更新）、
  // 「演员资料」与「使用说明」入口；分组与底层逻辑保留，仅隐藏 UI 入口。
  bool get visible => visibleIn(comic: false);

  /// 仓鼠漫画设置不显示「播放」「弹幕」（影视版保留）。
  bool visibleIn({required bool comic}) =>
      this != sync &&
      this != about &&
      this != metadata &&
      this != help &&
      (!comic || (this != playback && this != danmaku)) &&
      (this != slacking || Platform.isWindows || Platform.isMacOS);
}

typedef OpenSubpage = void Function(String title, WidgetBuilder body);

const _noDownload = '记录已锁定';
const _proxyModes = {'auto': '自动', 'direct': '直连', 'manual': '手动代理'};
const _sourceProxyModes = {'follow': '跟随全局', ..._proxyModes};
const _counts = {1: '1', 2: '2', 3: '3', 4: '4', 5: '5', 6: '6'};
const _decoders = {
  TelevisionDecoder.optimized: '默认',
  TelevisionDecoder.hardware: '硬解（兼容）',
  TelevisionDecoder.software: '软解（兼容）',
};
const _androidDecoders = {
  ..._decoders,
  TelevisionDecoder.hardwareSwapUv: '硬解（修正偏蓝）',
  TelevisionDecoder.hardwareDirect: '硬解（直通）',
};
const _links = [
  [('GitHub · 重建版', String.fromEnvironment('PROJECT_URL'))],
  [
    (
      'Telegram · 公告频道',
      String.fromEnvironment(
        'TELEGRAM_CHANNEL_URL',
        defaultValue: 'https://t.me/hopeapppost',
      ),
    ),
    (
      'Telegram · 交流群组',
      String.fromEnvironment(
        'TELEGRAM_GROUP_URL',
        defaultValue: 'https://t.me/hopeallchat',
      ),
    ),
  ],
];

class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.group,
    required this.store,
    required this.editor,
    required this.open,
    this.comic = false,
    this.scope,
  });
  final SettingsGroup group;
  // 当前子软件上下文：true=仓鼠漫画，false=仓鼠影视。
  final bool comic;

  /// 仓鼠：子软件 scope（video/comic/anime/shortdrama）。
  /// 非空且合法时优先于 [comic]，代理列表只列该 scope 的源、
  /// 代理键为 <scope>:<group>；为空或不合法时回退旧 comic 语义。
  final String? scope;
  final LocalStore store;
  final ResourceSettingsEditor editor;
  final OpenSubpage open;

  /// 当前子软件 scope（代理隔离用）。
  String get _scope {
    final scope = this.scope;
    if (scope != null &&
        const {'video', 'comic', 'anime', 'shortdrama'}.contains(scope)) {
      return scope;
    }
    return comic ? 'comic' : 'video';
  }

  Future<void> _saveResource(BuildContext context, ResourceSettings settings) =>
      saveSetting(context, () => editor.save(settings));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, editor]),
    builder: (context, _) => group == SettingsGroup.appearance
        ? AppearanceSettings(store: store)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: switch (group) {
              SettingsGroup.playback => _playback(context),
              SettingsGroup.danmaku => _danmaku(context),
              SettingsGroup.slacking => _slacking(context),
              SettingsGroup.download => _download(context),
              SettingsGroup.storage => _storage(),
              SettingsGroup.proxy => _proxy(context),
              SettingsGroup.metadata => _metadata(context),
              SettingsGroup.sync => [SyncAccountView(store: store)],
              SettingsGroup.help => [HelpSection(store: store)],
              SettingsGroup.about => _about(context),
              SettingsGroup.diagnostics => _diagnostics(),
              _ => const [],
            },
          ),
  );

  Widget? _editorError() => switch (editor.error) {
    final error? => SettingsTile(
      title: '无法读取网络与下载设置',
      subtitle: error,
      trailing: const Icon(Icons.refresh_rounded),
      onTap: editor.load,
    ),
    null => null,
  };

  List<Widget> _danmaku(BuildContext context) {
    final preferences = store.playbackPreferences;
    void savePreferences(PlaybackPreferences next) =>
        saveSetting(context, () => store.setPlaybackPreferences(next));
    return [
      SettingsCard(
        children: [
          SwitchTile(
            title: '显示弹幕',
            subtitle: '与播放页的弹幕开关同步',
            value: preferences.danmaku,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmaku: value)),
          ),
        ],
      ),
      SettingsCard(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: DanmakuSettings(
              preferences: preferences,
              save: savePreferences,
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _playback(BuildContext context) {
    final preferences = store.playbackPreferences;
    final television = AppScope.of(context).television;
    void savePreferences(PlaybackPreferences next) =>
        saveSetting(context, () => store.setPlaybackPreferences(next));
    return [
      SettingsCard(
        children: [
          ValueTile<double>(
            title: '默认倍速',
            subtitle: '与播放器内设置同步',
            options: {for (final speed in playbackSpeeds) speed: '${speed}x'},
            value: preferences.speed,
            onChanged: (speed) =>
                savePreferences(preferences.copyWith(speed: speed)),
          ),
          ValueTile<double>(
            title: '长按倍速',
            subtitle: '按住画面或方向键时临时使用的倍速',
            options: {for (final speed in boostSpeeds) speed: '${speed}x'},
            value: preferences.boostSpeed,
            onChanged: (speed) =>
                savePreferences(preferences.copyWith(boostSpeed: speed)),
          ),
          ValueTile<int>(
            title: '默认清晰度',
            subtitle: '指定清晰度不可用时，使用源站可用画质',
            options: {
              for (final quality in {
                ...DownloadPreferences.qualities,
                preferences.quality,
              }.toList()..sort((a, b) => b - a))
                quality: quality == 0 ? '自动（优先高清）' : '${quality}P',
            },
            value: preferences.quality,
            onChanged: (quality) =>
                savePreferences(preferences.copyWith(quality: quality)),
          ),
        ],
      ),
      SettingsCard(
        children: [
          ValueTile<TelevisionDecoder>(
            title: '解码方式',
            subtitle: '有声音没画面或卡顿时可换兼容方式，下次打开视频时生效',
            options: Platform.isAndroid ? _androidDecoders : _decoders,
            value: preferences.televisionDecoder,
            onChanged: (decoder) => savePreferences(
              preferences.copyWith(televisionDecoder: decoder),
            ),
          ),
          ValueTile<int>(
            title: '快退/快进秒数',
            subtitle: '播放器快退、快进按钮每次跳过的秒数',
            options: {
              for (final seconds in seekStepOptions) seconds: '$seconds 秒',
            },
            value: preferences.seekSeconds,
            onChanged: (seconds) =>
                savePreferences(preferences.copyWith(seekSeconds: seconds)),
          ),
          if (Platform.isAndroid) const _RenderingTile(),
          SwitchTile(
            title: '去广告',
            subtitle: '剔除播放列表里插播的广告分片；整段贴片无法与正片区分，不做处理',
            value: preferences.adBlock,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(adBlock: value)),
          ),
          SwitchTile(
            title: '预开下一集',
            subtitle: '提前打开下一集的播放器，切集无需等待',
            value: preferences.preopens(television: television),
            onChanged: (value) =>
                savePreferences(preferences.copyWith(preopen: value)),
          ),
          if (!television)
            SwitchTile(
              title: '横屏视频也使用竖屏样式',
              subtitle: Platform.isAndroid || Platform.isIOS
                  ? '竖屏观看横屏视频时画面居中，上下滑动切集，点选集右边的按钮进入全屏'
                  : '窗口竖长时横屏视频画面居中，滚轮切集，点选集右边的按钮进入全屏',
              value: preferences.portraitStyleForWide,
              onChanged: (value) => savePreferences(
                preferences.copyWith(portraitStyleForWide: value),
              ),
            ),
          if (!television)
            SwitchTile(
              title: '点开剧集直接播放',
              subtitle: '跳过详情页直接进入播放，返回时回到列表',
              value: preferences.directPlay,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(directPlay: value)),
            ),
        ],
      ),
      if ((Platform.isAndroid || Platform.isIOS) && !television)
        SettingsCard(
          children: [
            SwitchTile(
              title: '双击快退/快进',
              subtitle: '左侧双击快退，右侧双击快进，关闭时均为暂停',
              value: preferences.doubleTapSeek,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(doubleTapSeek: value)),
            ),
            SwitchTile(
              title: '滑动调节亮度/音量',
              subtitle: '左侧上下滑动调整亮度，右侧上下滑动调整音量',
              value: preferences.swipeLevels,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(swipeLevels: value)),
            ),
            SwitchTile(
              title: '上下滑动切换剧集',
              subtitle: preferences.swipeLevels
                  ? '需先关闭滑动调节亮度/音量'
                  : '横屏全屏时上滑播放下一集，下滑播放上一集',
              value: preferences.swipeEpisodes,
              onChanged: preferences.swipeLevels
                  ? null
                  : (value) => savePreferences(
                      preferences.copyWith(swipeEpisodes: value),
                    ),
            ),
            SwitchTile(
              title: '竖屏自动隐藏播控',
              subtitle: '竖屏播放几秒后隐藏标题、进度条和选集，单击暂停时重新显示',
              value: preferences.autoHideControls,
              onChanged: (value) => savePreferences(
                preferences.copyWith(autoHideControls: value),
              ),
            ),
            SwitchTile(
              title: '状态栏跟随播控隐藏',
              subtitle: preferences.autoHideControls
                  ? '播控隐藏时一起收起系统状态栏和导航栏'
                  : '需先打开竖屏自动隐藏播控',
              value: preferences.hideSystemBars,
              onChanged: preferences.autoHideControls
                  ? (value) => savePreferences(
                      preferences.copyWith(hideSystemBars: value),
                    )
                  : null,
            ),
            SwitchTile(
              title: '横屏底部进度线',
              subtitle: '横屏全屏播控隐藏后，在画面底边保留一条细进度线',
              value: preferences.progressLine,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(progressLine: value)),
            ),
          ],
        ),
      SettingsCard(
        children: [
          SwitchTile(
            title: '全屏显示时间',
            subtitle: '全屏播放时在画面顶部显示当前时间',
            value: preferences.showClock,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(showClock: value)),
          ),
          SwitchTile(
            title: '全屏显示网速',
            subtitle: '全屏播放时在画面顶部显示当前下载速度',
            value: preferences.showNetworkSpeed,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(showNetworkSpeed: value)),
          ),
        ],
      ),
      if (MediaControls.supported)
        SettingsCard(
          children: [
            SwitchTile(
              title: '后台播放',
              subtitle: Platform.isAndroid || Platform.isIOS
                  ? '离开应用或锁屏后继续播放，可在通知栏、锁屏和耳机上控制'
                  : '最小化后继续播放，可用键盘媒体键和系统媒体控件控制',
              value: preferences.backgroundPlayback,
              onChanged: (value) => savePreferences(
                preferences.copyWith(backgroundPlayback: value),
              ),
            ),
          ],
        ),
      if ((Platform.isAndroid || Platform.isIOS) && !television)
        SettingsCard(
          children: [
            SwitchTile(
              title: '离开应用时自动小窗',
              subtitle: '播放中回到桌面时自动进入画中画',
              value: preferences.autoPictureInPicture,
              onChanged: (value) => savePreferences(
                preferences.copyWith(autoPictureInPicture: value),
              ),
            ),
          ],
        ),
      if (Platform.isWindows || Platform.isMacOS)
        SettingsCard(
          children: [
            ValueListenableBuilder(
              valueListenable: windowOnTop,
              builder: (context, enabled, _) => SwitchTile(
                title: '窗口置顶',
                subtitle: '窗口始终显示在其他窗口上方，重启应用后仍然生效',
                value: enabled,
                onChanged: (value) =>
                    saveSetting(context, () => setWindowOnTop(value)),
              ),
            ),
          ],
        ),
    ];
  }

  List<Widget> _slacking(BuildContext context) => [
    SettingsCard(
      children: [
        const BossKeyTile(),
        if (Platform.isWindows)
          ValueListenableBuilder(
            valueListenable: miniEdgeSnap,
            builder: (context, enabled, _) => SwitchTile(
              title: '小窗贴边隐藏',
              subtitle: '小窗拖到屏幕边缘时自动收起，鼠标移到边缘展开',
              value: enabled,
              onChanged: (value) =>
                  saveSetting(context, () => setMiniEdgeSnap(value)),
            ),
          ),
        if (Platform.isWindows)
          ListenableBuilder(
            listenable: Listenable.merge([miniEdgeSnap, miniEdgePause]),
            builder: (context, _) => SwitchTile(
              title: '贴边自动暂停',
              subtitle: '小窗贴边收起时暂停播放，展开后继续',
              value: miniEdgePause.value,
              onChanged: miniEdgeSnap.value
                  ? (value) =>
                        saveSetting(context, () => setMiniEdgePause(value))
                  : null,
            ),
          ),
      ],
    ),
  ];

  List<Widget> _download(BuildContext context) {
    final canDownload = store.canDownload;
    final preferences = store.downloadPreferences;
    final settings = editor.settings;
    final editable = settings != null && !editor.saving;
    void savePreferences(DownloadPreferences next) =>
        saveSetting(context, () => store.setDownloadPreferences(next));
    return [
      SettingsCard(
        children: [
          ValueTile<int>(
            title: '默认画质',
            subtitle: canDownload ? '指定画质不可用时，使用源站可用画质' : _noDownload,
            options: {
              for (final quality in DownloadPreferences.qualities)
                quality: quality == 0 ? '自动（优先高清）' : '${quality}P',
            },
            value: preferences.quality,
            onChanged: canDownload
                ? (quality) =>
                      savePreferences(preferences.copyWith(quality: quality))
                : null,
          ),
          SwitchTile(
            title: '默认包含 VIP 集',
            subtitle: canDownload ? 'VIP 集可能仅提供试看内容，下载前仍可调整选择' : _noDownload,
            value: preferences.includeVip,
            onChanged: canDownload
                ? (value) =>
                      savePreferences(preferences.copyWith(includeVip: value))
                : null,
          ),
        ],
      ),
      SettingsCard(
        children: [
          ?_editorError(),
          ValueTile<int>(
            title: '同时下载数量',
            options: _counts,
            value: settings?.downloadConcurrency,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(downloadConcurrency: value),
                  )
                : null,
          ),
          SwitchTile(
            title: '按站源分类保存',
            subtitle: '新任务放入各站源的子目录，已有下载继续使用原位置',
            value: settings?.downloadBySource ?? false,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(downloadBySource: value),
                  )
                : null,
          ),
        ],
      ),
      if (Platform.isAndroid)
        SettingsCard(
          children: [
            SwitchTile(
              title: '下载完成后自动导出',
              subtitle: canDownload
                  ? '导出到 Movies/剧名/，相册和文件管理器可见，卸载后保留'
                  : _noDownload,
              value: store.autoExport,
              onChanged: canDownload
                  ? (value) => _setAutoExport(context, value)
                  : null,
            ),
            SwitchTile(
              title: '自动导出后删除 App 内副本',
              subtitle: canDownload ? '删除后 App 内不能再离线播放' : _noDownload,
              value: store.deleteAfterAutoExport,
              onChanged: canDownload
                  ? (value) => saveSetting(
                      context,
                      () => store.setDeleteAfterAutoExport(value),
                    )
                  : null,
            ),
            SwitchTile(
              title: '手动导出后删除 App 内副本',
              subtitle: canDownload ? '在已下载剧页「编辑」里点「导出」后删除' : _noDownload,
              value: store.deleteAfterManualExport,
              onChanged: canDownload
                  ? (value) => saveSetting(
                      context,
                      () => store.setDeleteAfterManualExport(value),
                    )
                  : null,
            ),
          ],
        ),
      if (Platform.isIOS) const _Note('iOS 下载和媒体处理需要保持应用在前台；切到后台会暂停，回到前台后可继续。'),
    ];
  }

  Future<void> _setAutoExport(BuildContext context, bool value) =>
      saveSetting(context, () async {
        if (value && !await AppDevice.requestVideoExport()) {
          throw AppFailure(zh('未获得存储权限，无法自动导出'));
        }
        await store.setAutoExport(value);
      });

  List<Widget> _storage() => [
    if (!store.canDownload) const _Note(_noDownload),
    StorageView(store: store),
  ];

  List<Widget> _proxy(BuildContext context) {
    final settings = editor.settings;
    final editable = settings != null && !editor.saving;
    final mode = settings?.proxyMode;
    return [
      if (settings != null && settings.warning.isNotEmpty)
        _Note(settings.warning),
      SettingsCard(
        children: [
          ?_editorError(),
          ValueTile<String>(
            title: '连接方式',
            subtitle: switch (mode) {
                    'auto' when settings!.systemProxyStatus.isNotEmpty =>
                      settings.systemProxyStatus,
                    'auto' => '使用系统静态代理；未配置时使用环境变量或直连',
                    'direct' => '不使用代理服务器；无法绕过系统 VPN（梯子）的全局模式，如需绕过请在 VPN 中设置分流',
                    _ => null,
                  },
            options: _proxyModes,
            value: mode,
            onChanged: editable
                ? (value) => value == 'manual'
                      ? _editProxy(context, settings)
                      : _saveResource(
                          context,
                          settings.copyWith(proxyMode: value),
                        )
                : null,
          ),
          if (mode == 'manual')
            SettingsTile(
              title: '代理地址',
              subtitle: '支持 HTTP、HTTPS、SOCKS5；仅保存在本机，不进入配置备份',
              value: settings!.proxyUrl.isEmpty ? '未设置' : '已设置',
              enabled: editable,
              onTap: () => _editProxy(context, settings),
            ),
        ],
      ),
      SettingsCard(
        children: [
          SwitchTile(
            title: '只显示标题含关键词',
            subtitle: '搜索时只保留标题（连系列标题、标签）含全部关键词的结果，繁简互通；关掉则显示站源返回的全部结果',
            value: settings?.searchKeywordFilter ?? true,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(searchKeywordFilter: value),
                  )
                : null,
          ),
        ],
      ),
      SettingsCard(
        children: [
          SwitchTile(
            title: '背景自動驗證',
            subtitle: '開模組嗰陣自動驗證：24 小時內驗過就直接行，過期先靜默驗，攞到驗證或者根本無挑戰就靜靜地通過；要人手撳驗證框嗰啲先會即時彈出嚟畀你撳一次，唔會自動撳',
            value: store.backgroundAutoVerify,
            onChanged: (value) =>
                saveSetting(context, () => store.setBackgroundAutoVerify(value)),
          ),
        ],
      ),
      if (settings != null) ..._sourceProxies(context, settings, editable),
    ];
  }

  List<Widget> _sourceProxies(
    BuildContext context,
    ResourceSettings settings,
    bool editable,
  ) {
    // 只列已安装模块：核心 MacCMS 源（量子/非凡等资源站，含
    // 服务器清单下发的如「日本AV」）不是用户安装的模块，
    // 不显示单独代理设置。判定三重：macCms 标记、origin 为
    // builtin（MacCMS/内置）、服务器清单缓存 id。
    final serverIds = {
      for (final source in store.macCmsServerSources)
        source['id'] as String? ?? '',
    }..remove('');
    // 仓鼠：代理列表按子软件分开——影视只列影视已安装模块，
    // 漫画/动漫/短剧只列各自 scope 已安装模块；内置/服务器源
    // 一律不列。代理键 <scope>:<group> 与核心 proxyRouter 的
    // scopeOf 判定一致（核心按模块实际所在 scope 查键）。
    // scope 为空的旧模块只按 comic 申報归漫画/影视，不进
    // 动漫/短剧列表（归属不明不串台）。
    final scope = _scope;
    final groups = <String, String>{
      for (final site in SourceSite.allValues)
        if (!site.macCms &&
            !site.tabOnly &&
            site.origin != 'builtin' &&
            !serverIds.contains(site.id) &&
            (site.scope == scope ||
                (site.scope.isEmpty &&
                    (scope == 'comic'
                        ? site.comic
                        : scope == 'video' && !site.comic))))
          '$scope:${site.groupId}': site.displayGroupName,
    };
    if (groups.isEmpty) return const [];
    return [
      const _Note('站源单独设置后，该站源的请求、播放与下载优先使用这里的方式'),
      SettingsCard(
        children: [
          for (final MapEntry(key: group, value: name) in groups.entries) ...[
            ValueTile<String>(
              title: name,
              options: _sourceProxyModes,
              value: settings.sourceProxies[group]?.mode ?? 'follow',
              onChanged: editable
                  ? (value) => switch (value) {
                      'manual' => _editSourceProxy(context, settings, group),
                      'follow' => _saveResource(
                        context,
                        settings.withSourceProxy(group, null),
                      ),
                      _ => _saveResource(
                        context,
                        settings.withSourceProxy(group, SourceProxy(value)),
                      ),
                    }
                  : null,
            ),
            if (settings.sourceProxies[group]?.mode == 'manual')
              SettingsTile(
                title: '$name · 代理地址',
                value: '已设置',
                enabled: editable,
                onTap: () => _editSourceProxy(context, settings, group),
              ),
          ],
        ],
      ),
    ];
  }

  Future<void> _editSourceProxy(
    BuildContext context,
    ResourceSettings settings,
    String group,
  ) async {
    final address = await showDialog<String>(
      context: context,
      builder: (_) =>
          _ProxyDialog(initial: settings.sourceProxies[group]?.url ?? ''),
    );
    if (address == null || !context.mounted) return;
    await _saveResource(
      context,
      settings.withSourceProxy(group, SourceProxy('manual', address)),
    );
  }

  Future<void> _editProxy(
    BuildContext context,
    ResourceSettings settings,
  ) async {
    final address = await showDialog<String>(
      context: context,
      builder: (_) => _ProxyDialog(initial: settings.proxyUrl),
    );
    if (address == null || !context.mounted) return;
    await _saveResource(
      context,
      settings.copyWith(proxyMode: 'manual', proxyUrl: address),
    );
  }

  List<Widget> _metadata(BuildContext context) => [
    const _Note(
      '站源未提供演员头像时，应用会按演员名向外部资料源查询头像'
      '（gfriends → TMDB → ThePornDB → Wikipedia），结果缓存在本机。'
      '只会发送演员名；以下密钥仅保存在本机，不参与账号同步。',
    ),
    SettingsCard(
      children: [
        SettingsTile(
          title: 'TMDB API Key',
          subtitle: '可选。在 themoviedb.org 免费注册后于「设置 → API」获取',
          value: store.tmdbApiKey.isEmpty ? '未设置' : '已设置',
          onTap: () => _editKey(
            context,
            title: 'TMDB API Key',
            initial: store.tmdbApiKey,
            hint: '留空表示不使用 TMDB',
            save: store.setTmdbApiKey,
          ),
        ),
        SettingsTile(
          title: 'ThePornDB Token',
          subtitle: '可选。西方演员头像来源，在 theporndb.net 注册后获取',
          value: store.theporndbToken.isEmpty ? '未设置' : '已设置',
          onTap: () => _editKey(
            context,
            title: 'ThePornDB Token',
            initial: store.theporndbToken,
            hint: '留空表示不使用 ThePornDB',
            save: store.setTheporndbToken,
          ),
        ),
      ],
    ),
  ];

  Future<void> _editKey(
    BuildContext context, {
    required String title,
    required String initial,
    required String hint,
    required Future<void> Function(String) save,
  }) async {
    final value = await showDialog<String>(
      context: context,
      builder: (_) => _KeyDialog(title: title, initial: initial, hint: hint),
    );
    if (value == null || !context.mounted) return;
    await saveSetting(context, () => save(value));
  }

  List<Widget> _about(BuildContext context) {
    final version = AppScope.of(context).version;
    return [
      SettingsCard(
        children: [
          SettingsTile(
            title: appName,
            value: version.isEmpty ? '版本未知' : '版本 $version',
          ),
          const _UpdateCheckTile(),
          SwitchTile(
            title: '启动时检查更新',
            subtitle: '应用或已安装站源有新版本时启动提示，可忽略指定版本',
            value: store.checkUpdates,
            onChanged: (value) =>
                saveSetting(context, () => store.setCheckUpdates(value)),
          ),
        ],
      ),
      for (final links in _links)
        if (links.any((link) => link.$2.isNotEmpty))
          SettingsCard(
            children: [
              for (final (title, url) in links)
                if (url.isNotEmpty)
                  SettingsTile(
                    title: title,
                    subtitle: url.replaceFirst('https://', ''),
                    onTap: () => _openLink(context, url),
                  ),
            ],
          ),
    ];
  }

  Future<void> _openLink(BuildContext context, String url) async {
    final opened = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    ).catchError((_) => false);
    if (opened) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(zh('无法打开浏览器，链接已复制'))));
    }
  }

  List<Widget> _diagnostics() => [
    SettingsCard(
      children: [
        SettingsTile(
          title: '播放调试日记',
          subtitle: '查看并复制应用运行与播放器的详细事件日志',
          onTap: () => open(zh('播放调试日记'), (_) => const DiaryView()),
        ),
      ],
    ),
    _BackupCard(store: store),
  ];
}

class _UpdateCheckTile extends StatefulWidget {
  const _UpdateCheckTile();

  @override
  State<_UpdateCheckTile> createState() => _UpdateCheckTileState();
}

class _UpdateCheckTileState extends State<_UpdateCheckTile> {
  var _busy = false;

  Future<void> _check() async {
    setState(() => _busy = true);
    try {
      await checkUpdateManually(context);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    title: '检查更新',
    value: _busy ? '检查中' : null,
    enabled: !_busy,
    onTap: _check,
  );
}

class _BackupCard extends StatefulWidget {
  const _BackupCard({required this.store});
  final LocalStore store;

  @override
  State<_BackupCard> createState() => _BackupCardState();
}

class _BackupCardState extends State<_BackupCard> {
  var _busy = false;

  Future<void> _run(Future<String?> Function() task) async {
    setState(() => _busy = true);
    String? message;
    try {
      message = await task();
    } catch (failure) {
      message = '$failure';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (message != null && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(zh(message))));
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsCard(
      children: [
        SettingsTile(
          title: '导出备份',
          subtitle: '包含追剧、观看记录、设置、站源开关和已安装模块，不含视频文件',
          enabled: !_busy,
          onTap: () => _run(() => exportBackupFile(context, widget.store)),
        ),
        SettingsTile(
          title: '恢复备份',
          subtitle: '替换本机的追剧、观看记录、设置和站源开关，已下载视频保留，完成后可安装备份里的模块；恢复后需重新配对同步',
          enabled: !_busy,
          onTap: () => _run(() => restoreBackupFile(context, widget.store)),
        ),
      ],
    );
  }
}

class _RenderingTile extends StatefulWidget {
  const _RenderingTile();

  @override
  State<_RenderingTile> createState() => _RenderingTileState();
}

class _RenderingTileState extends State<_RenderingTile> {
  bool? _compatible;

  @override
  void initState() {
    super.initState();
    AppDevice.compatibleRendering().then((value) {
      if (mounted) setState(() => _compatible = value);
    });
  }

  Future<void> _switch(bool enabled) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(enabled ? zh('开启兼容渲染模式？') : zh('关闭兼容渲染模式？')),
        content: Text(zh('需要重启应用才能生效，正在进行的下载会中断。')),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(zh('立即重启')),
            ),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    if (!await AppDevice.setCompatibleRendering(enabled) && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(zh('兼容渲染模式未能保存，请重试'))));
    }
  }

  @override
  Widget build(BuildContext context) => SwitchTile(
    title: '兼容渲染模式',
    subtitle: '改用 Skia 渲染（关闭 Impeller），用于换了解码方式仍没有画面的设备',
    value: _compatible ?? false,
    onChanged: _compatible == null ? null : _switch,
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Text(
      zh(text),
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

class _KeyDialog extends StatefulWidget {
  const _KeyDialog({
    required this.title,
    required this.initial,
    required this.hint,
  });
  final String title;
  final String initial;
  final String hint;

  @override
  State<_KeyDialog> createState() => _KeyDialogState();
}

class _KeyDialogState extends State<_KeyDialog> {
  late final _value = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _value.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 420,
      child: FormTextField(
        controller: _value,
        autofocus: true,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          hintText: widget.hint,
          helperText: zh('仅保存在本机，不参与账号同步'),
        ),
      ),
    ),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(onPressed: _submit, child: const Text('保存')),
      ),
    ],
  );
}

class _ProxyDialog extends StatefulWidget {
  const _ProxyDialog({required this.initial});
  final String initial;

  @override
  State<_ProxyDialog> createState() => _ProxyDialogState();
}

class _ProxyDialogState extends State<_ProxyDialog> {
  late final _address = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _submit() {
    final address = _address.text.trim();
    if (address.isNotEmpty) Navigator.pop(context, address);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('代理地址'),
    content: SizedBox(
      width: 420,
      child: FormTextField(
        controller: _address,
        autofocus: true,
        url: true,
        onSubmitted: (_) => _submit(),
        decoration: const InputDecoration(
          hintText: 'http://127.0.0.1:7890',
          helperText: '支持 HTTP、HTTPS、SOCKS5',
        ),
      ),
    ),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(onPressed: _submit, child: const Text('保存')),
      ),
    ],
  );
}

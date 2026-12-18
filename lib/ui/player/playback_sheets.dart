import 'dart:async';

import 'package:flutter/material.dart';

import '../widgets/glass.dart';
import 'package:media_kit/media_kit.dart';

import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../../zh_script.dart';
import '../theme/app_theme.dart';
import 'cast_page.dart';
import 'danmaku_settings.dart';

(Color, ThemeData)? _darkPlayerTheme;

ThemeData playerTheme(BuildContext context) {
  final theme = Theme.of(context);
  if (theme.brightness == Brightness.dark) return theme;
  final seed = theme.colorScheme.primary;
  if (_darkPlayerTheme case (final cached, final dark) when cached == seed) {
    return dark;
  }
  final dark = AppTheme.build(seed, Brightness.dark, television: false);
  _darkPlayerTheme = (seed, dark);
  return dark;
}

Future<void> showPlayerSheet(
  BuildContext context,
  WidgetBuilder builder, {
  bool dark = true,
  bool fitContent = false,
  Color? barrierColor,
}) {
  final theme = dark ? playerTheme(context) : Theme.of(context);
  final height = MediaQuery.sizeOf(context).height * .6;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    barrierColor: barrierColor,
    backgroundColor: theme.colorScheme.surfaceContainerLow.withValues(
      alpha: .88,
    ),
    constraints: fitContent
        ? BoxConstraints(maxHeight: height)
        : BoxConstraints.tightFor(height: height),
    builder: (context) => Theme(
      data: theme,
      child: DefaultTextStyle.merge(
        style: TextStyle(color: theme.colorScheme.onSurface),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 32,
                height: 4,
                margin: const EdgeInsets.only(top: 10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurfaceVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Flexible(child: Builder(builder: builder)),
          ],
        ),
      ),
    ),
  );
}

class SheetHeader extends StatelessWidget {
  const SheetHeader({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
      child: Row(spacing: 8, children: children),
    ),
  );
}

const sheetTitle = TextStyle(fontSize: 20, fontWeight: FontWeight.w700);

class PlaybackSettings extends StatelessWidget {
  const PlaybackSettings({
    super.key,
    required this.session,
    required this.onFailure,
    this.onMiniWindow,
  });
  final PlaybackSession session;
  final VoidCallback onFailure;
  final VoidCallback? onMiniWindow;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SheetHeader(
        children: [
          Expanded(child: Text(zh('播放设置'), style: sheetTitle)),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded),
            tooltip: zh('关闭'),
          ),
        ],
      ),
      Expanded(
        child: PlaybackSettingsList(
          session: session,
          onFailure: onFailure,
          onMiniWindow: onMiniWindow,
          onCast: () {
            final navigator = Navigator.of(context);
            navigator.pop();
            unawaited(startCast(navigator.context, session));
          },
        ),
      ),
    ],
  );
}

class PlaybackSettingsList extends StatelessWidget {
  const PlaybackSettingsList({
    super.key,
    required this.session,
    required this.onFailure,
    this.onMiniWindow,
    required this.onCast,
  });
  final PlaybackSession session;
  final VoidCallback onFailure;
  final VoidCallback? onMiniWindow;
  final VoidCallback onCast;

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      onFailure();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final label = TextStyle(fontSize: 14, color: colors.onSurfaceVariant);
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          // 實際用緊邊個內核（唔係設定優先）：回退切換後即時跟住變，
          // ListenableBuilder 聽 session，_openKernel 完成有 notify。
          Text('${zh('播放内核')}：${session.kernelKind.label}', style: label),
          const SizedBox(height: 18),
          Text(zh('倍速'), style: label),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final speed in playbackSpeeds)
                _Choice(
                  label: '${speed}x',
                  selected: speed == session.speed,
                  onSelected: () => _change(() => session.setSpeed(speed)),
                ),
            ],
          ),
          const SizedBox(height: 18),
          Text(zh('清晰度'), style: label),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: session.local
                ? [
                    _Choice(
                      label: zh(session.qualityLabel),
                      selected: true,
                      onSelected: null,
                    ),
                  ]
                : [
                    for (final quality in [...session.qualities, 0])
                      _Choice(
                        label: quality == 0
                            ? (session.quality == 0
                                  ? zh(session.qualityLabel)
                                  : zh('自动'))
                            : session.qualityText(quality),
                        selected: quality == session.quality,
                        onSelected: session.ready
                            ? () => _change(() => session.setQuality(quality))
                            : null,
                      ),
                  ],
          ),
          if (session.audioTracks.length > 1) ...[
            const SizedBox(height: 18),
            Text(zh('音轨'), style: label),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (index, track) in session.audioTracks.indexed)
                  _Choice(
                    label: _audioTrackLabel(track, index),
                    selected: track.id == session.audioTrack.id,
                    onSelected: () =>
                        _change(() => session.setAudioTrack(track)),
                  ),
              ],
            ),
          ],
          if (session.subtitleTracks.isNotEmpty ||
              session.externalSubtitles.isNotEmpty) ...[
            const SizedBox(height: 18),
            Text(zh('字幕'), style: label),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _Choice(
                  label: zh('关闭'),
                  selected: session.subtitleTrack.id == 'no',
                  onSelected: () => _change(
                    () => session.setSubtitleTrack(SubtitleTrack.no()),
                  ),
                ),
                for (final (index, track) in session.subtitleTracks.indexed)
                  _Choice(
                    label: _subtitleTrackLabel(track, index),
                    selected: track.id == session.subtitleTrack.id,
                    onSelected: () =>
                        _change(() => session.setSubtitleTrack(track)),
                  ),
                // 外掛字幕（已下載成本地檔）：撳即經 SubtitleTrack.uri
                // 載入；載入後會出現喺上面嘅軌道清單，呢度就唔再重複列出。
                for (final subtitle in session.externalSubtitles)
                  if (!session.subtitleTracks.any(
                    (track) => track.title == subtitle.label,
                  ))
                    _Choice(
                      label: zhContent(subtitle.label),
                      selected:
                          session.subtitleTrack.id != 'no' &&
                          session.subtitleTrack.title == subtitle.label,
                      onSelected: () => _change(
                        () => session.setSubtitleTrack(
                          SubtitleTrack.uri(
                            Uri.file(subtitle.path).toString(),
                            title: subtitle.label,
                          ),
                        ),
                      ),
                    ),
              ],
            ),
          ],
          if (session.audioDelaySupported) ...[
            const SizedBox(height: 18),
            Text(zh('音画同步'), style: label),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final ms in audioDelayOptions)
                  _Choice(
                    label: ms == 0
                        ? zh('0 秒')
                        : '${ms > 0 ? '+' : '-'}${(ms.abs() / 1000).toStringAsFixed(1)} ${zh('秒')}',
                    selected: ms == session.audioDelayMs,
                    onSelected: () => _change(() => session.setAudioDelay(ms)),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              zh('声音慢于画面调负数，快于画面调正数；蓝牙耳机延迟通常调负数。'),
              style: TextStyle(fontSize: 12, color: label.color),
            ),
          ],
          if (!session.audio) ...[
            const SizedBox(height: 18),
            Text(zh('画面比例'), style: label),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final fit in VideoFit.values)
                  _Choice(
                    label: zh(fit.label),
                    selected: fit == session.videoFit,
                    onSelected: () => _change(() => session.setVideoFit(fit)),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 18),
          Text(zh(sleepTimerLabel(session)), style: label),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final choice in sleepChoices)
                _Choice(
                  label: zh(choice.label),
                  selected: choice.selected(session),
                  onSelected: () => choice.apply(session),
                ),
            ],
          ),
          if (session.danmakuSupported) ...[
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(zh('弹幕')),
              value: session.danmakuEnabled,
              onChanged: (_) => _change(session.toggleDanmaku),
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              shape: const Border(),
              collapsedShape: const Border(),
              leading: const Icon(Icons.text_fields_rounded),
              title: Text(zh('弹幕样式')),
              subtitle: Text(
                zh('字号、颜色、透明度、合并与显示区域'),
                style: TextStyle(fontSize: 12, color: label.color),
              ),
              children: [
                DanmakuSettings(
                  session: session,
                  onFailure: onFailure,
                  dense: true,
                ),
              ],
            ),
          ],
          if (onMiniWindow case final onMiniWindow?)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.picture_in_picture_alt_rounded),
              title: Text(zh('小窗播放')),
              onTap: onMiniWindow,
            ),
          if (castSupported)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.cast_rounded),
              title: Text(zh('投屏')),
              onTap: onCast,
            ),
        ],
      );
    },
  );
}

String _audioTrackLabel(AudioTrack track, int index) {
  final title = track.title;
  if (title != null && title.isNotEmpty) return zhContent(title);
  final language = track.language;
  if (language != null && language.isNotEmpty) return zhContent(language);
  return zh('音轨 ${index + 1}');
}

String _subtitleTrackLabel(SubtitleTrack track, int index) {
  final title = track.title;
  if (title != null && title.isNotEmpty) return zhContent(title);
  final language = track.language;
  if (language != null && language.isNotEmpty) return zhContent(language);
  return zh('字幕 ${index + 1}');
}

typedef SleepChoice = ({
  String label,
  bool Function(PlaybackSession) selected,
  void Function(PlaybackSession) apply,
});

final List<SleepChoice> sleepChoices = [
  (
    label: '关闭',
    selected: (session) =>
        session.sleepMinutes == 0 && !session.sleepAtEpisodeEnd,
    apply: (session) => session.setSleepTimer(),
  ),
  (
    label: '播完本集',
    selected: (session) => session.sleepAtEpisodeEnd,
    apply: (session) => session.setSleepTimer(episodeEnd: true),
  ),
  for (final minutes in const [15, 30, 60, 90])
    (
      label: '$minutes 分钟',
      selected: (session) => session.sleepMinutes == minutes,
      apply: (session) => session.setSleepTimer(minutes: minutes),
    ),
];

String sleepTimerLabel(PlaybackSession session) {
  if (session.sleepAtEpisodeEnd) return zh('定时停止 · 本集播完后暂停');
  final at = session.sleepAt;
  if (at == null) return zh('定时停止');
  final time =
      '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  return zh('定时停止 · $time 暂停');
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.selected,
    required this.onSelected,
  });
  final String label;
  final bool selected;
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: onSelected == null ? 0.45 : 1,
    child: GlassChip(
      label: label,
      selected: selected,
      onTap: onSelected ?? () {},
    ),
  );
}

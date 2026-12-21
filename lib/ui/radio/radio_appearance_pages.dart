import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:video_player/video_player.dart';

import '../../radio/radio_store.dart';
import '../../zh_script.dart';
import '../widgets/glass.dart';

/// 仓鼠电台「外观与主题」：主题定制 / 背景设置 / 字体与字号三子页，
/// 只作用电台子软件，设置存 radio/store.json 的 appearance 键，
/// 背景文件存 radio/backgrounds/、字体存 radio/fonts/；
/// 播放器背景替换也在这一组里（RadioPlayerBgPage）。
/// 结构照直播外观划分，代码为仓鼠自有实现。

// ------------------------------------------------------------ 字体注册

/// 已注册字体（family|文件|大小|修改时间），同名文件被覆盖后能重新注册。
final _registeredRadioFonts = <String>{};

/// 把 radio/fonts/ 下的字体文件用 FontLoader 注册为 [name] family。
/// 文件不存在/损坏返回 false，调用方降级默认字体，不崩。
Future<bool> registerRadioFont(RadioStore store, String name, String file) async {
  if (name.isEmpty || file.isEmpty) return false;
  try {
    final fontFile = File(path.join(store.fontsDir.path, file));
    if (!await fontFile.exists()) return false;
    final stat = await fontFile.stat();
    final key =
        '$name|$file|${stat.size}|${stat.modified.millisecondsSinceEpoch}';
    if (_registeredRadioFonts.contains(key)) return true;
    final bytes = await fontFile.readAsBytes();
    if (bytes.isEmpty) return false;
    final loader = FontLoader(name)
      ..addFont(Future.value(ByteData.sublistView(bytes)));
    await loader.load();
    _registeredRadioFonts.add(key);
    return true;
  } catch (_) {
    return false;
  }
}

/// 字体 family 名 = 文件名去扩展名（与音乐导入字体同一约定）。
String radioFontFamilyOf(String fileName) =>
    path.basenameWithoutExtension(fileName);

// ------------------------------------------------------------ 作用域

/// 电台外观作用域：主题（亮度/主色/字体）+ 字号缩放 + 背景壁纸层。
/// 电台主页与外观子页共用（子页是独立路由，不在主页 Theme 之下，
/// 自带作用域才能实时预览）；只包电台自己的页面，不影响其他子软件。
class RadioAppearanceScope extends StatelessWidget {
  const RadioAppearanceScope({
    super.key,
    required this.store,
    required this.child,
  });

  final RadioStore store;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final appearance = store.appearance;
        final parent = Theme.of(context);
        final brightness = switch (appearance.themeMode) {
          'light' => Brightness.light,
          'dark' => Brightness.dark,
          _ => MediaQuery.platformBrightnessOf(context),
        };
        // 电台默认配色：奶油底 + 深青主色 + 橙色点缀（照参考截图风格）；
        // 选了预设主色才覆盖种子色。
        final scheme = ColorScheme.fromSeed(
          seedColor: appearance.seedColor == 0
              ? const Color(0xFF14524F)
              : Color(appearance.seedColor),
          brightness: brightness,
        ).copyWith(
          secondary: const Color(0xFFF26B3A),
          surface: brightness == Brightness.dark
              ? const Color(0xFF10201F)
              : const Color(0xFFFAF5EC),
        );
        File? bgFile;
        if (appearance.bgType != 'none' && appearance.bgFile.isNotEmpty) {
          final file = File(
            path.join(store.backgroundsDir.path, appearance.bgFile),
          );
          // 文件被删/损坏时降级无背景。
          if (file.existsSync()) bgFile = file;
        }
        final fontName = appearance.fontName;
        final theme = glassTheme(
          parent.copyWith(
            colorScheme: scheme,
            brightness: brightness,
            scaffoldBackgroundColor:
                bgFile != null ? Colors.transparent : scheme.surface,
            textTheme: fontName.isEmpty
                ? parent.textTheme
                : parent.textTheme.apply(fontFamily: fontName),
            primaryTextTheme: fontName.isEmpty
                ? parent.primaryTextTheme
                : parent.primaryTextTheme.apply(fontFamily: fontName),
          ),
        );
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(appearance.fontScale),
          ),
          child: Theme(
            data: theme,
            child: bgFile == null
                ? child
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      Positioned.fill(
                        child: _RadioBackgroundLayer(
                          file: bgFile,
                          isVideo: appearance.bgType == 'video',
                          blur: appearance.bgBlur,
                          scheme: scheme,
                        ),
                      ),
                      child,
                    ],
                  ),
          ),
        );
      },
    );
  }
}

/// 全屏背景层：图片/视频 cover 铺满 + 模糊 + 半透明 scrim 保文字可读。
class _RadioBackgroundLayer extends StatelessWidget {
  const _RadioBackgroundLayer({
    required this.file,
    required this.isVideo,
    required this.blur,
    required this.scheme,
  });

  final File file;
  final bool isVideo;
  final double blur;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    // 同名覆盖后靠大小/修改时间换 key，图片缓存与视频控制器都刷新。
    var stamp = '';
    try {
      final stat = file.statSync();
      stamp = '${stat.size}|${stat.modified.millisecondsSinceEpoch}';
    } catch (_) {}
    final media = isVideo
        ? _RadioBackgroundVideo(
            key: ValueKey('bg-video|${file.path}|$stamp'),
            file: file,
            fallbackColor: scheme.surface,
          )
        : Image.file(
            file,
            key: ValueKey('bg-image|${file.path}|$stamp'),
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => ColoredBox(color: scheme.surface),
          );
    final scrim = ColoredBox(
      color: scheme.surface.withValues(
        alpha: scheme.brightness == Brightness.dark ? 0.55 : 0.58,
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        media,
        if (blur > 0)
          ClipRect(
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
              child: scrim,
            ),
          )
        else
          scrim,
      ],
    );
  }
}

/// 视频壁纸：静音循环 cover；换文件（key 变化）/退出电台时 dispose，
/// 页面被盖住（进外观子页）或切后台时暂停，只在电台页内播。
class _RadioBackgroundVideo extends StatefulWidget {
  const _RadioBackgroundVideo({
    super.key,
    required this.file,
    required this.fallbackColor,
  });

  final File file;
  final Color fallbackColor;

  @override
  State<_RadioBackgroundVideo> createState() => _RadioBackgroundVideoState();
}

class _RadioBackgroundVideoState extends State<_RadioBackgroundVideo>
    with WidgetsBindingObserver {
  VideoPlayerController? _controller;
  var _ready = false;
  var _failed = false;
  var _routeActive = true;
  var _appActive = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _init() async {
    final controller = VideoPlayerController.file(widget.file);
    _controller = controller;
    try {
      await controller.initialize();
      await controller.setLooping(true);
      await controller.setVolume(0);
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() => _ready = true);
      _syncPlayback();
    } catch (_) {
      // 视频损坏/不支持的编码：降级纯色背景，不崩。
      if (mounted) setState(() => _failed = true);
    }
  }

  void _syncPlayback() {
    final controller = _controller;
    if (controller == null || !_ready || _failed) return;
    if (_routeActive && _appActive) {
      unawaited(controller.play());
    } else {
      unawaited(controller.pause());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    _syncPlayback();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 依赖当前路由状态：被新页面盖住时暂停，回来再播。
    final active = ModalRoute.of(context)?.isCurrent ?? true;
    if (active != _routeActive) {
      _routeActive = active;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncPlayback();
      });
    }
    final controller = _controller;
    if (_failed || !_ready || controller == null) {
      return ColoredBox(color: widget.fallbackColor);
    }
    final size = controller.value.size;
    if (size.width <= 0 || size.height <= 0) {
      return ColoredBox(color: widget.fallbackColor);
    }
    return FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(
        width: size.width,
        height: size.height,
        child: VideoPlayer(controller),
      ),
    );
  }
}

// ------------------------------------------------------------ 共用小件

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(zh(message))));
}

Widget _sectionLabel(BuildContext context, String text) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
    child: Text(
      zh(text),
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

/// 把选中的文件复制进目标目录（同名覆盖），超限/失败抛带文案的异常。
Future<File> _copyPickedFile(
  PlatformFile picked,
  Directory dir, {
  required int maxBytes,
  required String limitLabel,
}) async {
  final size = await picked.length() ?? 0;
  if (size > maxBytes) {
    throw StateError('文件超过 $limitLabel 上限，换一个小一点的');
  }
  await dir.create(recursive: true);
  final name = path.basename(picked.name.replaceAll('\\', '/'));
  if (name.isEmpty) throw StateError('文件名无效');
  final dest = File(path.join(dir.path, name));
  final sourcePath = picked.path;
  if (sourcePath != null && sourcePath.isNotEmpty) {
    if (path.equals(sourcePath, dest.path)) return dest;
    await File(sourcePath).copy(dest.path);
  } else {
    await dest.writeAsBytes(await picked.readAsBytes(), flush: true);
  }
  return dest;
}

// ------------------------------------------------------------ 主题定制

class RadioThemePage extends StatelessWidget {
  const RadioThemePage({super.key, required this.store});

  final RadioStore store;

  static const _presets = <(String, int)>[
    ('粉红', 0xFFFB7299),
    ('红色', 0xFFE53935),
    ('橙色', 0xFFFF7A1A),
    ('琥珀', 0xFFFFB300),
    ('绿色', 0xFF2EAB66),
    ('青色', 0xFF00A8A8),
    ('蓝色', 0xFF2F7DE1),
    ('靛蓝', 0xFF5B5BD6),
    ('紫色', 0xFF8E44AD),
    ('棕色', 0xFF8D6E63),
  ];

  @override
  Widget build(BuildContext context) {
    return RadioAppearanceScope(
      store: store,
      child: Scaffold(
        appBar: AppBar(title: Text(zh('主题定制'))),
        body: ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final appearance = store.appearance;
            final scheme = Theme.of(context).colorScheme;
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
              children: [
                _sectionLabel(context, '夜间模式'),
                GlassCard(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (value, label, icon) in const [
                          ('system', '跟随系统', Icons.brightness_auto_outlined),
                          ('light', '浅色', Icons.light_mode_outlined),
                          ('dark', '深色', Icons.dark_mode_outlined),
                        ])
                          ChoiceChip(
                            avatar: Icon(icon, size: 17),
                            label: Text(zh(label)),
                            selected: appearance.themeMode == value,
                            onSelected: (_) => store.updateAppearance(
                              (a) => a.themeMode = value,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                _sectionLabel(context, '主色调'),
                GlassCard(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 16, 14, 12),
                    child: Wrap(
                      spacing: 14,
                      runSpacing: 14,
                      children: [
                        _colorDot(
                          context,
                          label: '默认',
                          color: scheme.surfaceContainerHighest,
                          selected: appearance.seedColor == 0,
                          checkColor: scheme.onSurfaceVariant,
                          onTap: () => store.updateAppearance(
                            (a) => a.seedColor = 0,
                          ),
                        ),
                        for (final (label, argb) in _presets)
                          _colorDot(
                            context,
                            label: label,
                            color: Color(argb),
                            selected: appearance.seedColor == argb,
                            checkColor: Colors.white,
                            onTap: () => store.updateAppearance(
                              (a) => a.seedColor = argb,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                _sectionLabel(context, '预览'),
                GlassCard(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 10,
                      children: [
                        Row(
                          spacing: 10,
                          children: [
                            CircleAvatar(
                              radius: 20,
                              backgroundColor: scheme.primaryContainer,
                              child: Icon(
                                Icons.radio_rounded,
                                color: scheme.onPrimaryContainer,
                              ),
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    zh('仓鼠电台'),
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  Text(
                                    zh('主题只作用于电台，其他子软件不受影响'),
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(
                                          color: scheme.onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        Row(
                          spacing: 8,
                          children: [
                            FilledButton(
                              onPressed: () => store.updateAppearance((a) {
                                a.themeMode = 'system';
                                a.seedColor = 0;
                              }),
                              child: Text(zh('恢复默认主题')),
                            ),
                            FilledButton.tonal(
                              onPressed: () => store.updateAppearance(
                                (a) => a.themeMode =
                                    scheme.brightness == Brightness.dark
                                    ? 'light'
                                    : 'dark',
                              ),
                              child: Text(zh('切换深浅')),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _colorDot(
    BuildContext context, {
    required String label,
    required Color color,
    required bool selected,
    required Color checkColor,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: zh(label),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 5,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? scheme.primary : glassBorderColor(context),
                  width: selected ? 3 : 1,
                ),
              ),
              child: selected
                  ? Icon(Icons.check_rounded, size: 22, color: checkColor)
                  : null,
            ),
            Text(
              zh(label),
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected
                    ? scheme.onSurface
                    : scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------ 背景设置

class RadioBackgroundPage extends StatefulWidget {
  const RadioBackgroundPage({super.key, required this.store});

  final RadioStore store;

  @override
  State<RadioBackgroundPage> createState() => _RadioBackgroundPageState();
}

class _RadioBackgroundPageState extends State<RadioBackgroundPage> {
  var _busy = false;

  RadioStore get store => widget.store;

  Future<void> _pick({required bool video}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: video
            ? ['mp4', 'mov', 'webm']
            : ['jpg', 'jpeg', 'png', 'webp'],
      );
      if (files.isEmpty) return;
      final dest = await _copyPickedFile(
        files.first,
        store.backgroundsDir,
        maxBytes: video ? 200 * 1024 * 1024 : 32 * 1024 * 1024,
        limitLabel: video ? '200MB' : '32MB',
      );
      await store.updateAppearance((a) {
        a.bgType = video ? 'video' : 'image';
        a.bgFile = path.basename(dest.path);
      });
      // 清理旧背景文件，只留当前这一张/一段。
      try {
        await for (final entity in store.backgroundsDir.list()) {
          // 播放器背景图也在这个目录，别误删。
          if (entity is File &&
              !path.equals(entity.path, dest.path) &&
              path.basename(entity.path) != store.appearance.playerBgFile) {
            await entity.delete();
          }
        }
      } catch (_) {}
      if (mounted) {
        _snack(context, video ? '视频壁纸已设置，静音循环播放' : '图片壁纸已设置');
      }
    } on StateError catch (e) {
      if (mounted) _snack(context, e.message);
    } catch (e) {
      if (mounted) _snack(context, '设置背景失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    final name = store.appearance.bgFile;
    await store.updateAppearance((a) {
      a.bgType = 'none';
      a.bgFile = '';
    });
    if (name.isNotEmpty) {
      try {
        await File(path.join(store.backgroundsDir.path, name)).delete();
      } catch (_) {}
    }
    if (mounted) _snack(context, '背景已清除');
  }

  @override
  Widget build(BuildContext context) {
    return RadioAppearanceScope(
      store: store,
      child: Scaffold(
        appBar: AppBar(title: Text(zh('背景设置'))),
        body: ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final appearance = store.appearance;
            final scheme = Theme.of(context).colorScheme;
            final hasBg = appearance.bgType != 'none';
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
              children: [
                _sectionLabel(context, '当前背景'),
                ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: SizedBox(
                    height: 180,
                    width: double.infinity,
                    child: _preview(context, appearance, scheme),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  zh(
                    !hasBg
                        ? '未设置背景，使用主题底色'
                        : appearance.bgType == 'video'
                        ? '视频壁纸：${appearance.bgFile}（静音循环）'
                        : '图片壁纸：${appearance.bgFile}',
                  ),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                _sectionLabel(context, '更换背景'),
                GlassCard(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.image_outlined),
                        title: Text(zh('选择图片')),
                        subtitle: Text(zh('jpg / png / webp，最大 32MB')),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: _busy ? null : () => _pick(video: false),
                      ),
                      const Divider(height: 1, indent: 56),
                      ListTile(
                        leading: const Icon(Icons.videocam_outlined),
                        title: Text(zh('选择视频')),
                        subtitle: Text(zh('mp4 / mov / webm，最大 200MB，静音循环')),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: _busy ? null : () => _pick(video: true),
                      ),
                      const Divider(height: 1, indent: 56),
                      ListTile(
                        leading: Icon(
                          Icons.delete_outline_rounded,
                          color: hasBg ? scheme.error : null,
                        ),
                        title: Text(
                          zh('清除背景'),
                          style: hasBg
                              ? TextStyle(color: scheme.error)
                              : null,
                        ),
                        subtitle: Text(zh('恢复主题底色，并删除壁纸文件')),
                        onTap: hasBg && !_busy ? _clear : null,
                      ),
                    ],
                  ),
                ),
                _sectionLabel(context, '模糊强度'),
                GlassCard(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(child: Text(zh('背景模糊'))),
                            Text(
                              appearance.bgBlur.round().toString(),
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                        Slider(
                          value: appearance.bgBlur.clamp(0, 30).toDouble(),
                          min: 0,
                          max: 30,
                          divisions: 30,
                          label: appearance.bgBlur.round().toString(),
                          onChanged: (value) => store.updateAppearance(
                            (a) => a.bgBlur = value,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            zh('模糊越高壁纸越柔和、文字越清晰，0 为不模糊'),
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _preview(
    BuildContext context,
    RadioAppearance appearance,
    ColorScheme scheme,
  ) {
    if (appearance.bgType == 'image' && appearance.bgFile.isNotEmpty) {
      final file = File(path.join(store.backgroundsDir.path, appearance.bgFile));
      if (file.existsSync()) {
        var stamp = '';
        try {
          final stat = file.statSync();
          stamp = '${stat.size}|${stat.modified.millisecondsSinceEpoch}';
        } catch (_) {}
        final image = Image.file(
          file,
          key: ValueKey('bg-preview|${file.path}|$stamp'),
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => _previewPlaceholder(context, scheme),
        );
        // 预览里同步模糊+scrim，所见即主页效果。
        return Stack(
          fit: StackFit.expand,
          children: [
            if (appearance.bgBlur > 0)
              ImageFiltered(
                imageFilter: ui.ImageFilter.blur(
                  sigmaX: appearance.bgBlur,
                  sigmaY: appearance.bgBlur,
                ),
                child: image,
              )
            else
              image,
            ColoredBox(
              color: scheme.surface.withValues(
                alpha: scheme.brightness == Brightness.dark ? 0.55 : 0.58,
              ),
            ),
          ],
        );
      }
    }
    if (appearance.bgType == 'video' && appearance.bgFile.isNotEmpty) {
      // 视频壁纸正在本页背景层静音循环，这里只标明状态。
      return ColoredBox(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 8,
          children: [
            Icon(
              Icons.videocam_rounded,
              size: 36,
              color: scheme.onSurfaceVariant,
            ),
            Text(
              zh('视频壁纸播放中'),
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            Text(
              appearance.bgFile,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    return _previewPlaceholder(context, scheme);
  }

  Widget _previewPlaceholder(BuildContext context, ColorScheme scheme) {
    return ColoredBox(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 8,
        children: [
          Icon(
            Icons.image_outlined,
            size: 36,
            color: scheme.onSurfaceVariant,
          ),
          Text(
            zh('未设置背景'),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------ 字体与字号

class RadioFontPage extends StatefulWidget {
  const RadioFontPage({super.key, required this.store});

  final RadioStore store;

  @override
  State<RadioFontPage> createState() => _RadioFontPageState();
}

class _RadioFontPageState extends State<RadioFontPage> {
  List<File> _fonts = const [];
  var _busy = false;

  RadioStore get store => widget.store;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final fonts = <File>[];
    try {
      if (await store.fontsDir.exists()) {
        await for (final entity in store.fontsDir.list()) {
          if (entity is File) {
            final ext = path.extension(entity.path).toLowerCase();
            if (ext == '.ttf' || ext == '.otf') fonts.add(entity);
          }
        }
      }
    } catch (_) {}
    fonts.sort(
      (a, b) => path
          .basename(a.path)
          .toLowerCase()
          .compareTo(path.basename(b.path).toLowerCase()),
    );
    // 全部注册后列表里能用各自字体预览；损坏的注册失败也不阻断列表。
    for (final font in fonts) {
      final name = path.basename(font.path);
      await registerRadioFont(store, radioFontFamilyOf(name), name);
    }
    if (mounted) setState(() => _fonts = fonts);
  }

  Future<void> _import() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['ttf', 'otf'],
      );
      if (files.isEmpty) return;
      File? last;
      for (final picked in files) {
        last = await _copyPickedFile(
          picked,
          store.fontsDir,
          maxBytes: 128 * 1024 * 1024,
          limitLabel: '128MB',
        );
      }
      if (last != null) {
        final name = path.basename(last.path);
        final family = radioFontFamilyOf(name);
        if (await registerRadioFont(store, family, name)) {
          await store.updateAppearance((a) {
            a.fontName = family;
            a.fontFile = name;
          });
          if (mounted) _snack(context, '已导入 ${files.length} 个字体并启用 $family');
        } else if (mounted) {
          _snack(context, '字体已导入，但注册失败，文件可能已损坏');
        }
      }
    } on StateError catch (e) {
      if (mounted) _snack(context, e.message);
    } catch (e) {
      if (mounted) _snack(context, '导入字体失败：$e');
    } finally {
      // 部分成功（多选里某个超限）也要刷新列表。
      await _refresh();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _select(File font) async {
    final name = path.basename(font.path);
    final family = radioFontFamilyOf(name);
    if (!await registerRadioFont(store, family, name)) {
      if (mounted) _snack(context, '字体注册失败，文件可能已损坏');
      return;
    }
    await store.updateAppearance((a) {
      a.fontName = family;
      a.fontFile = name;
    });
  }

  Future<void> _delete(File font) async {
    final name = path.basename(font.path);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh('删除字体？')),
        content: Text(zh('将删除 $name，正在使用时会恢复默认字体。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(zh('删除')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (store.appearance.fontFile == name) {
      await store.updateAppearance((a) {
        a.fontName = '';
        a.fontFile = '';
      });
    }
    try {
      await font.delete();
    } catch (_) {}
    await _refresh();
    if (mounted) _snack(context, '字体已删除');
  }

  @override
  Widget build(BuildContext context) {
    return RadioAppearanceScope(
      store: store,
      child: Scaffold(
        appBar: AppBar(title: Text(zh('字体与字号'))),
        body: ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final appearance = store.appearance;
            final scheme = Theme.of(context).colorScheme;
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
              children: [
                _sectionLabel(context, '字体'),
                GlassCard(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.text_fields),
                        title: Text(zh('默认字体')),
                        subtitle: Text(zh('跟随应用默认字体')),
                        trailing: appearance.fontName.isEmpty
                            ? Icon(
                                Icons.check_circle_rounded,
                                color: scheme.primary,
                              )
                            : null,
                        onTap: () => store.updateAppearance((a) {
                          a.fontName = '';
                          a.fontFile = '';
                        }),
                      ),
                      for (final font in _fonts) ...[
                        const Divider(height: 1, indent: 56),
                        ListTile(
                          leading: const Icon(Icons.font_download_outlined),
                          title: Text(
                            radioFontFamilyOf(path.basename(font.path)),
                            style: TextStyle(
                              fontFamily: radioFontFamilyOf(
                                path.basename(font.path),
                              ),
                            ),
                          ),
                          subtitle: Text(
                            '${zh('仓鼠电台 · AaBbCc 123')}'
                            '（${path.basename(font.path)}）',
                            style: TextStyle(
                              fontFamily: radioFontFamilyOf(
                                path.basename(font.path),
                              ),
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (appearance.fontFile ==
                                  path.basename(font.path))
                                Icon(
                                  Icons.check_circle_rounded,
                                  color: scheme.primary,
                                ),
                              IconButton(
                                tooltip: zh('删除字体'),
                                icon: const Icon(Icons.delete_outline_rounded),
                                onPressed: _busy ? null : () => _delete(font),
                              ),
                            ],
                          ),
                          onTap: _busy ? null : () => _select(font),
                        ),
                      ],
                      const Divider(height: 1, indent: 56),
                      ListTile(
                        leading: const Icon(Icons.file_upload_outlined),
                        title: Text(zh('导入字体')),
                        subtitle: Text(zh('ttf / otf，导入后立即启用')),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: _busy ? null : _import,
                      ),
                    ],
                  ),
                ),
                _sectionLabel(context, '字号缩放'),
                GlassCard(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(child: Text(zh('文字大小'))),
                            Text(
                              '${(appearance.fontScale * 100).round()}%',
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                        Slider(
                          value: appearance.fontScale
                              .clamp(0.85, 1.3)
                              .toDouble(),
                          min: 0.85,
                          max: 1.3,
                          divisions: 45,
                          label: '${(appearance.fontScale * 100).round()}%',
                          onChanged: (value) => store.updateAppearance(
                            (a) => a.fontScale = value,
                          ),
                        ),
                        Text(
                          zh('仓鼠电台，推荐房间实时更新。AaBbCc 1234567890'),
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          zh('字号只作用于直播页面，85%–130% 实时生效'),
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

// ------------------------------------------------------------ 外观与主题入口

/// 我的 > 外观与主题：主题定制 / 背景设置 / 播放器背景 / 字体与字号。
class RadioAppearancePage extends StatelessWidget {
  const RadioAppearancePage({super.key, required this.store});

  final RadioStore store;

  @override
  Widget build(BuildContext context) {
    return RadioAppearanceScope(
      store: store,
      child: Scaffold(
        appBar: AppBar(title: Text(zh('外观与主题'))),
        body: ListenableBuilder(
          listenable: store,
          builder: (context, _) => ListView(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
            children: [
              _sectionLabel(context, '外观与主题'),
              GlassCard(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.palette_outlined),
                      title: Text(zh('主题定制')),
                      subtitle: Text(zh('自定义应用皮肤、夜间模式与主色调')),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => RadioThemePage(store: store),
                        ),
                      ),
                    ),
                    const Divider(height: 1, indent: 56),
                    ListTile(
                      leading: const Icon(Icons.wallpaper_outlined),
                      title: Text(zh('背景设置')),
                      subtitle: Text(zh('图片/视频壁纸与模糊强度')),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => RadioBackgroundPage(store: store),
                        ),
                      ),
                    ),
                    const Divider(height: 1, indent: 56),
                    ListTile(
                      leading: const Icon(Icons.image_outlined),
                      title: Text(zh('播放器背景')),
                      subtitle: Text(
                        zh(
                          store.appearance.playerBgFile.isEmpty
                              ? '当前为内置仓鼠山景图，可换成自己的图片'
                              : '当前为自定义图片：${store.appearance.playerBgFile}',
                        ),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => RadioPlayerBgPage(store: store),
                        ),
                      ),
                    ),
                    const Divider(height: 1, indent: 56),
                    ListTile(
                      leading: const Icon(Icons.text_fields_rounded),
                      title: Text(zh('字体与字号')),
                      subtitle: Text(zh('全局字体样式与文字大小')),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => RadioFontPage(store: store),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------ 播放器背景

/// 播放器大卡背景替换：选图存 radio/backgrounds/，恢复默认用内置
/// assets/radio/player-bg.webp（仓鼠山景电波塔）。
class RadioPlayerBgPage extends StatefulWidget {
  const RadioPlayerBgPage({super.key, required this.store});

  final RadioStore store;

  @override
  State<RadioPlayerBgPage> createState() => _RadioPlayerBgPageState();
}

class _RadioPlayerBgPageState extends State<RadioPlayerBgPage> {
  var _busy = false;

  RadioStore get store => widget.store;

  Future<void> _pick() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
      );
      if (files.isEmpty) return;
      final old = store.appearance.playerBgFile;
      final dest = await _copyPickedFile(
        files.first,
        store.backgroundsDir,
        maxBytes: 32 * 1024 * 1024,
        limitLabel: '32MB',
      );
      await store.updateAppearance(
        (a) => a.playerBgFile = path.basename(dest.path),
      );
      if (old.isNotEmpty && old != path.basename(dest.path)) {
        try {
          await File(path.join(store.backgroundsDir.path, old)).delete();
        } catch (_) {}
      }
      if (mounted) _snack(context, '播放器背景已更换');
    } on StateError catch (e) {
      if (mounted) _snack(context, e.message);
    } catch (e) {
      if (mounted) _snack(context, '更换失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreDefault() async {
    final old = store.appearance.playerBgFile;
    await store.updateAppearance((a) => a.playerBgFile = '');
    if (old.isNotEmpty) {
      try {
        await File(path.join(store.backgroundsDir.path, old)).delete();
      } catch (_) {}
    }
    if (mounted) _snack(context, '已恢复默认播放器背景');
  }

  @override
  Widget build(BuildContext context) {
    return RadioAppearanceScope(
      store: store,
      child: Scaffold(
        appBar: AppBar(title: Text(zh('播放器背景'))),
        body: ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final custom = store.playerBgImage;
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
              children: [
                _sectionLabel(context, '当前背景'),
                ClipRRect(
                  borderRadius: BorderRadius.circular(22),
                  child: AspectRatio(
                    aspectRatio: 16 / 8,
                    child: custom != null
                        ? Image.file(
                            custom,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => Image.asset(
                              'assets/radio/player-bg.webp',
                              fit: BoxFit.cover,
                            ),
                          )
                        : Image.asset(
                            'assets/radio/player-bg.webp',
                            fit: BoxFit.cover,
                          ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  zh(
                    custom == null
                        ? '内置仓鼠山景图'
                        : '自定义图片：${store.appearance.playerBgFile}',
                  ),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                _sectionLabel(context, '更换'),
                GlassCard(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.image_outlined),
                        title: Text(zh('选择图片')),
                        subtitle: Text(zh('jpg / png / webp，最大 32MB，横图效果最好')),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: _busy ? null : _pick,
                      ),
                      const Divider(height: 1, indent: 56),
                      ListTile(
                        leading: const Icon(Icons.restart_alt_rounded),
                        title: Text(zh('恢复默认背景')),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: _busy || custom == null ? null : _restoreDefault,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

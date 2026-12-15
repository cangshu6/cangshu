import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_build.dart';
import '../../local_store.dart';
import '../../picture_in_picture.dart';
import '../../zh_script.dart';
import '../player/window_fullscreen.dart';
import '../widgets/glass.dart';

class WindowTitleBar extends StatefulWidget {
  const WindowTitleBar({super.key, this.store});

  final LocalStore? store;

  static bool get supported => Platform.isWindows;

  @override
  State<WindowTitleBar> createState() => _WindowTitleBarState();
}

class _WindowTitleBarState extends State<WindowTitleBar> with WindowListener {
  var _maximized = false;
  var _fullScreen = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    PictureInPicture.instance.addListener(_onPipChanged);
    windowFullScreen.addListener(_onFullScreenChanged);
    unawaited(_syncState());
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    PictureInPicture.instance.removeListener(_onPipChanged);
    windowFullScreen.removeListener(_onFullScreenChanged);
    super.dispose();
  }

  void _onPipChanged() {
    if (mounted) setState(() {});
  }

  void _onFullScreenChanged() {
    if (mounted) setState(() => _fullScreen = windowFullScreen.value);
  }

  Future<void> _syncState() async {
    try {
      final maximized = await windowManager.isMaximized();
      final fullScreen = await windowManager.isFullScreen();
      if (mounted) {
        setState(() {
          _maximized = maximized;
          _fullScreen = fullScreen;
        });
      }
    } catch (_) {}
  }

  @override
  void onWindowMaximize() => setState(() => _maximized = true);

  @override
  void onWindowUnmaximize() => setState(() => _maximized = false);

  @override
  void onWindowEnterFullScreen() => setState(() => _fullScreen = true);

  @override
  void onWindowLeaveFullScreen() => setState(() => _fullScreen = false);

  Future<void> _toggleMaximize() async {
    try {
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      } else {
        await windowManager.maximize();
      }
    } catch (_) {}
  }

  void _toggleTheme() {
    final store = widget.store;
    if (store == null) return;
    final next = switch (store.themeMode) {
      'light' => 'dark',
      'dark' => 'light',
      _ => Theme.of(context).brightness == Brightness.dark ? 'light' : 'dark',
    };
    unawaited(store.setThemeMode(next));
  }

  @override
  Widget build(BuildContext context) {
    if (_fullScreen ||
        windowFullScreen.value ||
        PictureInPicture.instance.window) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final store = widget.store;
    return ColoredBox(
      color: theme.scaffoldBackgroundColor,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: glassGradientOf(context),
          border: Border(
            bottom: BorderSide(color: glassBorderColor(context), width: 0.8),
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: SizedBox(
            width: double.infinity,
            height: 36,
            child: Row(
              children: [
                const SizedBox(width: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: Image.asset(
                    'assets/app_icon.png',
                    width: 18,
                    height: 18,
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  appName,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Expanded(
                  child: GestureDetector(
                    onDoubleTap: () => unawaited(_toggleMaximize()),
                    child: const DragToMoveArea(child: SizedBox.expand()),
                  ),
                ),
                if (store != null)
                  _TitleBarButton(
                    icon: switch (store.themeMode) {
                      'light' => Icons.light_mode_outlined,
                      'dark' => Icons.dark_mode_outlined,
                      _ =>
                        theme.brightness == Brightness.dark
                            ? Icons.dark_mode_outlined
                            : Icons.light_mode_outlined,
                    },
                    tooltip: zh('主题'),
                    onPressed: _toggleTheme,
                  ),
                _TitleBarButton(
                  icon: Icons.remove,
                  tooltip: '最小化',
                  onPressed: () => unawaited(windowManager.minimize()),
                ),
                _TitleBarButton(
                  icon: _maximized
                      ? Icons.filter_none_outlined
                      : Icons.crop_square_outlined,
                  tooltip: _maximized ? zh('恢复') : '最大化',
                  onPressed: () => unawaited(_toggleMaximize()),
                ),
                _TitleBarButton(
                  icon: Icons.close,
                  tooltip: zh('关闭'),
                  danger: true,
                  onPressed: () => unawaited(windowManager.close()),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TitleBarButton extends StatelessWidget {
  const _TitleBarButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.danger = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final button = SizedBox(
      width: 42,
      height: 36,
      child: TextButton(
        onPressed: onPressed,
        style: ButtonStyle(
          padding: const WidgetStatePropertyAll(EdgeInsets.zero),
          shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => danger && states.contains(WidgetState.hovered)
                ? Colors.white
                : scheme.onSurface,
          ),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (!states.contains(WidgetState.hovered)) {
              return Colors.transparent;
            }
            return danger
                ? const Color(0xFFE81123)
                : scheme.onSurface.withValues(alpha: 0.08);
          }),
        ),
        child: Icon(icon, size: 15),
      ),
    );
    if (Overlay.maybeOf(context) == null) {
      return Semantics(label: tooltip, button: true, child: button);
    }
    return Tooltip(message: tooltip, child: button);
  }
}

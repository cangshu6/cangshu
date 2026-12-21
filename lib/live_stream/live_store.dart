import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'live_models.dart';

/// 直播外观设置（只作用直播子软件）：主题模式 / 主色 / 背景壁纸 /
/// 字体与字号，存 store.json 的 'appearance' 键；背景与字体文件
/// 分别物理存 live/backgrounds/ 与 live/fonts/。
class LiveAppearance {
  /// 'system' / 'light' / 'dark'。
  String themeMode = 'system';

  /// 主色 ARGB，0 = 默认（跟随全局主题主色）。
  int seedColor = 0;

  /// 'none' / 'image' / 'video'。
  String bgType = 'none';

  /// 背景文件名（live/backgrounds/ 下，仅文件名不带路径）。
  String bgFile = '';

  /// 背景模糊强度 0..30。
  double bgBlur = 0;

  /// 已启用字体 family 名（空 = 默认字体）与文件名（live/fonts/ 下）。
  String fontName = '';
  String fontFile = '';

  /// 字号缩放 0.85..1.3。
  double fontScale = 1.0;

  static String _baseName(Object? value) =>
      '${value ?? ''}'.replaceAll('\\', '/').split('/').last.trim();

  /// 校验/钳制各字段，旧数据或手改坏值降级为默认值不崩。
  void normalize() {
    if (themeMode != 'light' && themeMode != 'dark') themeMode = 'system';
    if (bgType != 'image' && bgType != 'video') bgType = 'none';
    bgFile = _baseName(bgFile);
    fontFile = _baseName(fontFile);
    fontName = fontName.trim();
    if (bgType == 'none') bgFile = '';
    if (bgFile.isEmpty) bgType = 'none';
    if (fontFile.isEmpty) fontName = '';
    if (!bgBlur.isFinite) bgBlur = 0;
    bgBlur = bgBlur.clamp(0, 30).toDouble();
    if (!fontScale.isFinite) fontScale = 1.0;
    fontScale = fontScale.clamp(0.85, 1.3).toDouble();
  }

  static LiveAppearance fromJson(Object? raw) {
    final a = LiveAppearance();
    if (raw is Map) {
      a.themeMode = '${raw['themeMode'] ?? 'system'}';
      a.seedColor = (raw['seedColor'] as num?)?.toInt() ?? 0;
      a.bgType = '${raw['bgType'] ?? 'none'}';
      a.bgFile = '${raw['bgFile'] ?? ''}';
      a.bgBlur = (raw['bgBlur'] as num?)?.toDouble() ?? 0;
      a.fontName = '${raw['fontName'] ?? ''}';
      a.fontFile = '${raw['fontFile'] ?? ''}';
      a.fontScale = (raw['fontScale'] as num?)?.toDouble() ?? 1.0;
    }
    a.normalize();
    return a;
  }

  Map<String, dynamic> toJson() => {
    'themeMode': themeMode,
    'seedColor': seedColor,
    'bgType': bgType,
    'bgFile': bgFile,
    'bgBlur': bgBlur,
    'fontName': fontName,
    'fontFile': fontFile,
    'fontScale': fontScale,
  };
}

/// 遮挡块 1/2/3 状态：归一化坐标（相对视频区 0..1）。
/// hao 定案：只在当前播放页会话内有效——退出直播间返回列表即
/// 全部关闭、位置大小还原默认，再进同一个房间也是初始状态。
/// 不持久化、不按房间记，状态只活在播放页 State 里。
class LiveMask {
  LiveMask({
    this.enabled = false,
    required this.x,
    required this.y,
    this.w = defaultW,
    this.h = defaultH,
  });

  /// 默认尺寸：宽 40% / 高 22%，偏方形（照 Focus Live 实录：
  /// 竖屏全屏时约占屏宽四成、屏高两成多，三块纵向错开叠在中部）。
  static const defaultW = 0.40;
  static const defaultH = 0.22;

  bool enabled;
  double x;
  double y;
  double w;
  double h;

  static List<LiveMask> defaults() => [
    LiveMask(x: 0.30, y: 0.10),
    LiveMask(x: 0.30, y: 0.39),
    LiveMask(x: 0.30, y: 0.68),
  ];
}

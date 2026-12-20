import 'dart:async';

import 'package:flutter/services.dart';

import '../zh_script.dart';

/// 听书不可用（原生未注册 / TTS 引擎初始化失败）时抛出的可读错误，
/// UI 直接把 [message] 显示给用户即可。
class NovelTtsException implements Exception {
  NovelTtsException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 把一章正文切成适合逐句朗读的句子。
///
/// 先按 。！？；… 和换行切分（标点保留在句尾），再把相邻短句合并到
/// 约 120 字以内，避免 TTS 一句一停太碎；单句过长时再按 ，、： 二次
/// 切分，仍过长的硬切。空白段落丢弃。
List<String> splitSentences(String text) {
  final raw = <String>[];
  final buffer = StringBuffer();
  final chars = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  const enders = '。！？；…!?;';
  for (var i = 0; i < chars.length; i++) {
    final ch = chars[i];
    if (ch == '\n') {
      final piece = buffer.toString().trim();
      if (piece.isNotEmpty) raw.add(piece);
      buffer.clear();
      continue;
    }
    buffer.write(ch);
    if (enders.contains(ch)) {
      // 连续标点（如 ……、？！）跟上一句走，不单独成句。
      var j = i + 1;
      while (j < chars.length && enders.contains(chars[j])) {
        buffer.write(chars[j]);
        j++;
      }
      i = j - 1;
      final piece = buffer.toString().trim();
      if (piece.isNotEmpty) raw.add(piece);
      buffer.clear();
    }
  }
  final tail = buffer.toString().trim();
  if (tail.isNotEmpty) raw.add(tail);

  // 过长单句二次切分。
  final pieces = <String>[];
  for (final sentence in raw) {
    if (sentence.length <= 180) {
      pieces.add(sentence);
      continue;
    }
    var rest = sentence;
    while (rest.length > 180) {
      var cut = -1;
      for (var i = 120; i >= 40; i--) {
        if ('，、：,'.contains(rest[i])) {
          cut = i + 1;
          break;
        }
      }
      if (cut < 0) cut = 120;
      pieces.add(rest.substring(0, cut).trim());
      rest = rest.substring(cut).trim();
    }
    if (rest.isNotEmpty) pieces.add(rest);
  }

  // 合并短句到约 120 字。
  final merged = <String>[];
  var current = '';
  for (final piece in pieces) {
    if (current.isEmpty) {
      current = piece;
    } else if (current.length + piece.length <= 120) {
      current = '$current$piece';
    } else {
      merged.add(current);
      current = piece;
    }
  }
  if (current.isNotEmpty) merged.add(current);
  return merged;
}

/// 仓鼠小说听书：原生 TextToSpeech 的 Dart 侧单例。
///
/// 通道：MethodChannel `cangshu/novel_tts` +
/// EventChannel `cangshu/novel_tts_events`（原生实现见 NovelTts.kt）。
///
/// 事件流 [events] 每条是 Map：
/// - `{type: 'done', index: int}` 一句朗读完毕（index 与 speak 时一致）
/// - `{type: 'error', index: int, message: String}` 朗读出错
/// - `{type: 'progress', index: int, start: int, end: int}` 句内进度
/// - `{type: 'stopped', index: int}` 被 pause/stop 打断（不要当 done）
/// - `{type: 'action', action: 'pause'|'resume'|'stop'}` 通知栏按钮
///
/// 原生 TTS 没有真正的 pause：[pause] 是停掉当前句，[resume] 靠重读
/// 当前句实现，所以恢复时会从句首重新读这一句。
class NovelTts {
  NovelTts._();

  static final NovelTts instance = NovelTts._();

  static const MethodChannel _channel = MethodChannel('cangshu/novel_tts');
  static const EventChannel _eventChannel =
      EventChannel('cangshu/novel_tts_events');

  Stream<Map<String, dynamic>>? _events;

  int _nextIndex = 0;
  String _lastText = '';
  double _lastRate = 1.0;
  double _lastPitch = 1.0;
  String _lastTitle = '';
  int _lastIndex = -1;
  bool _paused = false;

  bool get isPaused => _paused;

  /// 原生事件流（广播，可多处订阅）。
  Stream<Map<String, dynamic>> get events {
    _events ??= _eventChannel.receiveBroadcastStream().map((event) {
      if (event is Map) {
        return event.map(
          (key, value) => MapEntry('$key', value),
        );
      }
      return <String, dynamic>{'type': 'error', 'message': '$event'};
    });
    return _events!;
  }

  static List<String> splitSentences(String text) =>
      // 与顶层函数同名，显式走顶层实现。
      _splitSentencesTop(text);

  /// 朗读一句。返回这句的 index，done/error 事件里带同样的 index。
  /// [rate]/[pitch] 不传则沿用上次的值；[title] 显示在通知栏。
  Future<int> speak(
    String text, {
    double? rate,
    double? pitch,
    String? title,
  }) async {
    final index = _nextIndex++;
    _lastText = text;
    if (rate != null) _lastRate = rate;
    if (pitch != null) _lastPitch = pitch;
    if (title != null) _lastTitle = title;
    _lastIndex = index;
    _paused = false;
    await _invoke('speak', <String, dynamic>{
      'text': text,
      'rate': _lastRate,
      'pitch': _lastPitch,
      'title': _lastTitle,
      'index': index,
    });
    return index;
  }

  /// 暂停：原生 stop 当前句，记住位置供 [resume] 重读。
  Future<void> pause() async {
    _paused = true;
    await _invoke('pause');
  }

  /// 继续：重读暂停时那一句（原生无 pause，只能从句首重读）。
  Future<void> resume() async {
    if (_lastText.isEmpty) return;
    _paused = false;
    await _invoke('speak', <String, dynamic>{
      'text': _lastText,
      'rate': _lastRate,
      'pitch': _lastPitch,
      'title': _lastTitle,
      'index': _lastIndex,
    });
  }

  /// 停止朗读并撤掉前台服务/通知。
  Future<void> stop() async {
    _paused = false;
    _lastText = '';
    await _invoke('stop');
  }

  /// 调语速（0.5~2.0 左右），下一句生效；正在读的这句不变。
  Future<void> setRate(double rate) async {
    _lastRate = rate;
    await _invoke('setRate', <String, dynamic>{'rate': rate});
  }

  /// 调音调（0.5~2.0 左右），下一句生效。
  Future<void> setPitch(double pitch) async {
    _lastPitch = pitch;
    await _invoke('setPitch', <String, dynamic>{'pitch': pitch});
  }

  Future<void> _invoke(String method, [Map<String, dynamic>? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      throw NovelTtsException(zh('听书服务未就绪'));
    } on PlatformException catch (e) {
      final message = (e.message ?? '').trim();
      throw NovelTtsException(
        message.isEmpty ? zh('听书服务未就绪') : message,
      );
    }
  }
}

// 顶层 splitSentences 的转发目标，避免类内同名静态方法递归调用自己。
List<String> _splitSentencesTop(String text) => splitSentences(text);

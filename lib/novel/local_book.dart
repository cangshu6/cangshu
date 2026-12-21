import 'dart:convert';

import 'package:fast_gbk/fast_gbk.dart';

import '../ui/novel/epub_book.dart';
import 'novel_models.dart';

/// 本地书解析：TXT（编码识别 + 分章）、EPUB（复用现有 EpubBook）。
/// GBK/GB18030 解码用 fast_gbk（纯 Dart）：覆盖 GBK 常用字，
/// GB18030 四字节生僻字可能解不出，以 � 占位，不整本失败。

/// 解码 TXT 字节：BOM 优先（UTF-8/UTF-16LE/UTF-16BE），
/// 无 BOM 先严格 UTF-8，失败退 GBK，再失败 latin1 兜底。
String decodeTxtBytes(List<int> bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return utf8.decode(bytes.sublist(3), allowMalformed: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return _decodeUtf16(bytes.sublist(2), littleEndian: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return _decodeUtf16(bytes.sublist(2), littleEndian: false);
  }
  try {
    return utf8.decode(bytes);
  } catch (_) {}
  try {
    // 容错 GBK：坏字节只丢一字，不整本降级 latin1 乱码。
    return GbkCodec(allowMalformed: true).decode(bytes);
  } catch (_) {
    return latin1.decode(bytes, allowInvalid: true);
  }
}

String _decodeUtf16(List<int> bytes, {required bool littleEndian}) {
  final units = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    units.add(littleEndian
        ? bytes[i] | (bytes[i + 1] << 8)
        : (bytes[i] << 8) | bytes[i + 1]);
  }
  return String.fromCharCodes(units);
}

/// 章节标题行：第x章/节/回/卷/部/篇、Chapter n、序章/楔子/番外等。
final RegExp _chapterTitle = RegExp(
  r'^\s{0,4}('
  r'第[0-9零一二三四五六七八九十百千万两]+[章节回卷部篇集]'
  r'|chapter\s+\d+'
  r'|序章|序言|楔子|引子|前言|后记|尾声|番外|终章|大结局|完本感言'
  r')([^\n]{0,60})$',
  caseSensitive: false,
);

/// 本地书体积上限：超限直接报可读错误，避免整本读入+多次拷贝 OOM 闪退。
const int maxTxtBytes = 48 * 1024 * 1024;
const int maxEpubBytes = 128 * 1024 * 1024;

/// 单章正文上限（字）：超长章再切分，免得阅读器整章建控件/排版爆内存。
const int _maxChapterChars = 60000;

/// 解析 TXT 为章节列表。识别不到章节标题时按长度切分（约每 8000 字一章）。
List<NovelLocalChapter> parseTxt(List<int> bytes) {
  if (bytes.length > maxTxtBytes) {
    throw const FormatException('TXT 文件过大（超过 48MB），无法打开');
  }
  var text = decodeTxtBytes(bytes);
  if (text.contains('\r')) {
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  }
  final lines = text.split('\n');
  final chapters = <NovelLocalChapter>[];
  var title = '';
  var buffer = StringBuffer();

  void flush() {
    final content = buffer.toString().trim();
    if (title.isEmpty && content.isEmpty) return;
    chapters.add(NovelLocalChapter(
      title: title.isEmpty ? '正文' : title,
      content: content,
    ));
    buffer = StringBuffer();
  }

  for (final line in lines) {
    final trimmed = line.trim();
    // 标题行不能太长，避免把正文里提到「第一章」的句子误判为标题。
    if (trimmed.length <= 60 && _chapterTitle.hasMatch(trimmed)) {
      flush();
      title = trimmed;
    } else {
      buffer.writeln(line);
    }
  }
  flush();

  final meaningful =
      chapters.where((chapter) => chapter.content.isNotEmpty).toList();
  if (meaningful.length >= 2) return _splitOversized(meaningful);

  // 无章节结构：按段落累积长度切分。
  final whole = text.trim();
  if (whole.isEmpty) {
    return const [NovelLocalChapter(title: '正文', content: '')];
  }
  const chunkSize = 8000;
  if (whole.length <= chunkSize) {
    return [NovelLocalChapter(title: '正文', content: whole)];
  }
  final chunks = <NovelLocalChapter>[];
  var start = 0;
  var index = 1;
  while (start < whole.length) {
    var end = start + chunkSize;
    if (end >= whole.length) {
      end = whole.length;
    } else {
      // 尽量在段落边界断开。
      final boundary = whole.lastIndexOf('\n', end);
      if (boundary > start + chunkSize ~/ 2) end = boundary;
    }
    chunks.add(NovelLocalChapter(
      title: '第 $index 节',
      content: whole.substring(start, end).trim(),
    ));
    start = end;
    index++;
  }
  return chunks;
}

/// 解析 EPUB：复用现有 EpubBook.parse，段落拼成正文。
/// 返回 (书名, 章节列表)。
(String, List<NovelLocalChapter>) parseEpub(List<int> bytes) {
  if (bytes.length > maxEpubBytes) {
    throw const FormatException('EPUB 文件过大（超过 128MB），无法打开');
  }
  final book = EpubBook.parse(bytes);
  final chapters = [
    for (final chapter in book.chapters)
      NovelLocalChapter(
        title: chapter.title,
        content: chapter.paragraphs.join('\n\n'),
      ),
  ];
  return (book.title, chapters);
}

/// 把超长章节按段落边界切成多章（标题加「（续N）」），
/// 避免单章几十万字让阅读器整章排版/听书分句爆内存。
List<NovelLocalChapter> _splitOversized(List<NovelLocalChapter> chapters) {
  if (chapters.every((c) => c.content.length <= _maxChapterChars)) {
    return chapters;
  }
  final result = <NovelLocalChapter>[];
  for (final chapter in chapters) {
    final content = chapter.content;
    if (content.length <= _maxChapterChars) {
      result.add(chapter);
      continue;
    }
    var start = 0;
    var part = 1;
    while (start < content.length) {
      var end = start + _maxChapterChars;
      if (end >= content.length) {
        end = content.length;
      } else {
        final boundary = content.lastIndexOf('\n', end);
        if (boundary > start + _maxChapterChars ~/ 2) end = boundary;
      }
      result.add(NovelLocalChapter(
        title: part == 1 ? chapter.title : '${chapter.title}（续$part）',
        content: content.substring(start, end).trim(),
      ));
      start = end;
      part++;
    }
  }
  return result;
}

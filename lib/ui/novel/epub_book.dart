import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../../models.dart';

/// EPUB 解析器（純 Dart）：解壓 ZIP，經 META-INF/container.xml 搵
/// OPF，再按 manifest＋spine 順序抽每章嘅段落。唔做 PDF。
/// 每章文字上限約 512KB（同 Go 小說章節規則一致），超咗截斷。
class EpubBook {
  const EpubBook({
    required this.title,
    required this.chapters,
  });

  final String title;
  final List<NovelChapter> chapters;

  /// 章節文字上限（字節計，截斷時保留完整 UTF-8 字元）。
  static const int maxChapterBytes = 512 * 1024;

  /// 单个文本条目上限：超限条目跳过，免得解压炸弹/巨型章节 OOM。
  static const int _maxEntryBytes = 8 * 1024 * 1024;

  /// 全部文本条目合计上限（图片/字体等非文本条目根本不解压）。
  static const int _maxTotalTextBytes = 96 * 1024 * 1024;

  static EpubBook parse(List<int> bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('EPUB 文件损坏，无法打开');
    }
    if (archive.files.length > 20000) {
      throw const FormatException('EPUB 文件条目过多，无法打开');
    }
    final files = <String, List<int>>{};
    var totalTextBytes = 0;
    for (final file in archive.files) {
      if (!file.isFile) continue;
      final name = _normalizePath(file.name.replaceAll('\\', '/'));
      // 只解压文本条目：封面图/插图/字体占 EPUB 体积大头，
      // 全部解压进内存是本地书 OOM 闪退主因。
      if (!_isTextEntry(name)) continue;
      if (file.size > _maxEntryBytes) continue;
      totalTextBytes += file.size;
      if (totalTextBytes > _maxTotalTextBytes) {
        throw const FormatException('EPUB 文本内容过大，无法打开');
      }
      final content = file.content;
      if (content is List<int>) {
        files[name] = content;
      }
    }
    if (files.isEmpty) {
      throw const FormatException('EPUB 文件为空');
    }
    final opfPath = _findOpfPath(files);
    final opfDir = _dirOf(opfPath);
    final opfText = utf8.decode(files[opfPath]!, allowMalformed: true);
    final XmlDocument opf;
    try {
      opf = XmlDocument.parse(opfText);
    } catch (_) {
      throw const FormatException('EPUB 描述文件损坏，无法打开');
    }
    final title = _bookTitle(opf);
    final manifest = <String, String>{};
    for (final item in opf.findAllElements('item')) {
      final id = item.getAttribute('id');
      final href = item.getAttribute('href');
      if (id != null && href != null && href.isNotEmpty) {
        manifest[id] = _normalizePath(_resolveHref(opfDir, href));
      }
    }
    final chapters = <NovelChapter>[];
    final spine = opf.findAllElements('spine').firstOrNull;
    if (spine != null) {
      var index = 0;
      for (final ref in spine.findAllElements('itemref')) {
        final idref = ref.getAttribute('idref');
        final href = idref == null ? null : manifest[idref];
        if (href == null || !files.containsKey(href)) {
          continue;
        }
        index++;
        chapters.add(
          _parseChapter(
            files[href]!,
            index: index,
            nextId: '',
            prevId: '',
          ),
        );
      }
    }
    // 無 spine 時退化：按檔名排序，全部 XHTML 當章節。
    if (chapters.isEmpty) {
      final hrefs = manifest.values
          .where((href) => files.containsKey(href) && _isXhtml(href))
          .toList()
        ..sort();
      var index = 0;
      for (final href in hrefs) {
        index++;
        chapters.add(
          _parseChapter(
            files[href]!,
            index: index,
            nextId: '',
            prevId: '',
          ),
        );
      }
    }
    if (chapters.isEmpty) {
      throw const FormatException('EPUB 中没有可阅读的章节');
    }
    // 補前後章 id：小說閱讀器用 nextId/prevId 做章節切換。
    for (var i = 0; i < chapters.length; i++) {
      chapters[i] = NovelChapter(
        title: chapters[i].title,
        paragraphs: chapters[i].paragraphs,
        nextId: i + 1 < chapters.length ? 'epub:${i + 2}' : '',
        prevId: i > 0 ? 'epub:$i' : '',
      );
    }
    return EpubBook(title: title, chapters: chapters);
  }

  static String _normalizePath(String path) {
    final parts = <String>[];
    for (final part in path.split('/')) {
      if (part.isEmpty || part == '.') {
        continue;
      }
      if (part == '..') {
        if (parts.isNotEmpty) {
          parts.removeLast();
        }
        continue;
      }
      parts.add(part);
    }
    return parts.join('/');
  }

  static String _dirOf(String path) {
    final index = path.lastIndexOf('/');
    return index < 0 ? '' : path.substring(0, index);
  }

  static bool _isTextEntry(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.xml') ||
        lower.endsWith('.opf') ||
        lower.endsWith('.xhtml') ||
        lower.endsWith('.html') ||
        lower.endsWith('.htm') ||
        lower.endsWith('.txt') ||
        lower.endsWith('.ncx');
  }

  static String _resolveHref(String dir, String href) {
    var clean = href.split('#').first.split('?').first;
    // manifest 里的 href 常做百分号编码，zip 内文件名是原样。
    try {
      clean = Uri.decodeComponent(clean);
    } catch (_) {}
    if (clean.startsWith('/')) {
      return clean.substring(1);
    }
    if (dir.isEmpty) {
      return clean;
    }
    return '$dir/$clean';
  }

  static bool _isXhtml(String href) {
    final lower = href.toLowerCase();
    return lower.endsWith('.xhtml') || lower.endsWith('.html') || lower.endsWith('.htm');
  }

  static String _findOpfPath(Map<String, List<int>> files) {
    final container = files['META-INF/container.xml'];
    if (container != null) {
      try {
        final doc =
            XmlDocument.parse(utf8.decode(container, allowMalformed: true));
        for (final rootfile in doc.findAllElements('rootfile')) {
          final fullPath = rootfile.getAttribute('full-path');
          if (fullPath != null && fullPath.isNotEmpty) {
            var decoded = fullPath;
            try {
              decoded = Uri.decodeComponent(fullPath);
            } catch (_) {}
            final normalized =
                _normalizePath(decoded.replaceAll('\\', '/'));
            if (files.containsKey(normalized)) {
              return normalized;
            }
          }
        }
      } catch (_) {
        // container.xml 壞咗就跌去下面掃描。
      }
    }
    // 退化：搵第一個 .opf。
    final opfs = files.keys.where((name) => name.toLowerCase().endsWith('.opf')).toList()
      ..sort();
    if (opfs.isNotEmpty) {
      return opfs.first;
    }
    throw const FormatException('EPUB 中找不到 OPF 描述文件');
  }

  static String _bookTitle(XmlDocument opf) {
    for (final element in opf.findAllElements('title')) {
      final text = element.innerText.trim();
      if (text.isNotEmpty) {
        return text;
      }
    }
    return '';
  }

  static NovelChapter _parseChapter(
    List<int> bytes, {
    required int index,
    required String nextId,
    required String prevId,
  }) {
    // 单章编码坏字节不整本失败：容错解码，坏字以 � 占位。
    final raw = utf8.decode(bytes, allowMalformed: true);
    String title = '';
    final paragraphs = <String>[];
    try {
      final document = XmlDocument.parse(raw);
      for (final element in document.findAllElements('title')) {
        final text = _cleanText(element.innerText);
        if (text.isNotEmpty) {
          title = text;
          break;
        }
      }
      if (title.isEmpty) {
        for (final name in ['h1', 'h2', 'h3']) {
          final heading = document.findAllElements(name).firstOrNull;
          if (heading != null) {
            final text = _cleanText(heading.innerText);
            if (text.isNotEmpty) {
              title = text;
              break;
            }
          }
        }
      }
      for (final p in document.findAllElements('p')) {
        final text = _cleanText(p.innerText);
        if (text.isNotEmpty) {
          paragraphs.add(text);
        }
      }
      if (paragraphs.isEmpty) {
        // 無 <p> 時退化：成段 body 文字按空行切。
        final body = document.findAllElements('body').firstOrNull;
        if (body != null) {
          for (final chunk in body.innerText.split(RegExp(r'\n\s*\n'))) {
            final text = _cleanText(chunk);
            if (text.isNotEmpty) {
              paragraphs.add(text);
            }
          }
        }
      }
    } catch (_) {
      // XHTML 有 XML 未定義嘅實體（例如 &nbsp;）時解析失敗，
      // 退化用正則抽標題同 <p> 段落。任何解析异常都走这里，
      // 不让一章坏数据拖垮整本。
      final capped =
          raw.length > 2 * 1024 * 1024 ? raw.substring(0, 2 * 1024 * 1024) : raw;
      title = _regexFirstTag(capped, ['title', 'h1', 'h2', 'h3']);
      paragraphs.addAll(_regexParagraphs(capped));
    }
    if (paragraphs.isEmpty) {
      // 呢章無文字（例如純圖頁）：留空章，閱讀器照顯示標題。
      paragraphs.add('');
    }
    if (title.isEmpty) {
      title = '第 $index 章';
    }
    return NovelChapter(
      title: _truncateText(title, index: index),
      paragraphs: _truncateParagraphs(paragraphs),
      nextId: nextId,
      prevId: prevId,
    );
  }

  static String _regexFirstTag(String raw, List<String> names) {
    for (final name in names) {
      final match = RegExp(
        '<$name[^>]*>(.*?)</$name>',
        caseSensitive: false,
        dotAll: true,
      ).firstMatch(raw);
      if (match != null) {
        final text = _cleanText(_stripTags(_decodeEntities(match.group(1)!)));
        if (text.isNotEmpty) {
          return text;
        }
      }
    }
    return '';
  }

  static List<String> _regexParagraphs(String raw) {
    final paragraphs = <String>[];
    for (final match in RegExp(
      r'<p[^>]*>(.*?)</p>',
      caseSensitive: false,
      dotAll: true,
    ).allMatches(raw)) {
      final text = _cleanText(_stripTags(_decodeEntities(match.group(1)!)));
      if (text.isNotEmpty) {
        paragraphs.add(text);
      }
    }
    return paragraphs;
  }

  static String _stripTags(String text) =>
      text.replaceAll(RegExp(r'<[^>]*>'), '');

  static String _decodeEntities(String text) {
    var decoded = text
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&copy;', '©')
        .replaceAll('&reg;', '®')
        .replaceAll('&mdash;', '—')
        .replaceAll('&ndash;', '–')
        .replaceAll('&hellip;', '…')
        .replaceAll('&lsquo;', '‘')
        .replaceAll('&rsquo;', '’')
        .replaceAll('&ldquo;', '“')
        .replaceAll('&rdquo;', '”');
    // 数字实体做范围校验：&#999999999; 之类坏数据不能让
    // int.parse/String.fromCharCode 抛错拖垮整章。
    String entity(String digits, int radix) {
      final code = int.tryParse(digits, radix: radix);
      if (code == null ||
          code < 0 ||
          code > 0x10FFFF ||
          (code >= 0xD800 && code <= 0xDFFF)) {
        return '';
      }
      return String.fromCharCode(code);
    }

    decoded = decoded.replaceAllMapped(
      RegExp(r'&#(\d+);'),
      (match) => entity(match.group(1)!, 10),
    );
    decoded = decoded.replaceAllMapped(
      RegExp(r'&#x([0-9a-fA-F]+);'),
      (match) => entity(match.group(1)!, 16),
    );
    return decoded;
  }

  static String _cleanText(String text) =>
      text.replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _truncateText(String text, {required int index}) {
    if (utf8.encode(text).length <= maxChapterBytes) {
      return text;
    }
    return '第 $index 章';
  }

  static List<String> _truncateParagraphs(List<String> paragraphs) {
    var bytes = 0;
    final kept = <String>[];
    for (final paragraph in paragraphs) {
      // 单段也限长：整章挤在一个 <p> 里时不能原样保留几 MB，
      // 阅读器单个 Text 排版会爆内存。
      final capped = paragraph.length > maxChapterBytes ~/ 2
          ? paragraph.substring(0, maxChapterBytes ~/ 2)
          : paragraph;
      final size = utf8.encode(capped).length;
      if (kept.isNotEmpty && bytes + size > maxChapterBytes) {
        break;
      }
      kept.add(capped);
      bytes += size;
    }
    return kept.isEmpty ? paragraphs.take(1).toList() : kept;
  }
}

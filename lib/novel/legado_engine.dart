import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../app_http.dart';
import 'novel_models.dart';
import 'novel_store.dart';

/// Legado（阅读）书源引擎 v1：HTTP + 规则引擎（CSS/JSONPath/XPath/
/// 正则/简单 JS）+ 发现/搜索/详情/目录/正文。
/// 不支持：webView 规则、Packages/Java 互操作、登录表单自动化
/// （loginUrl 仅保存，Cookie 可由 JS source.put('__cookie') 或
/// 响应 set-cookie 写入）。复杂 JS 里 java.ajax/md5Encode/
/// getString 通过「记录需求 -> Dart 侧 fulfilling -> 重跑」实现。

const String _defaultUa =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

class _Fetched {
  const _Fetched(this.text, this.finalUrl, this.status);
  final String text;
  final String finalUrl;
  final int status;
}

/// JS 同步执行时缺 Dart 侧数据（ajax/md5/getString）抛出的内部信号，
/// 异步入口捕获后 fulfilling 并重跑整条规则。
class _JsNeed implements Exception {
  const _JsNeed(this.kind, this.payload);
  final String kind; // AJAX / POST / MD5 / GETSTRING
  final String payload;
  @override
  String toString() => 'JS 规则需要异步数据：$kind';
}

class _Ctx {
  _Ctx({
    required this.source,
    this.baseUrl = '',
    this.key = '',
    this.page = 1,
    Map<String, String>? vars,
    this.bookMap = const {},
    this.chapterMap = const {},
    this.title = '',
  }) : vars = vars ?? <String, String>{};

  final BookSource source;
  String baseUrl;
  final String key;
  final int page;

  /// @put/@get 变量（与书源持久变量分开）。
  final Map<String, String> vars;
  final Map<String, dynamic> bookMap;
  final Map<String, dynamic> chapterMap;
  final String title;

  final Map<String, String> ajaxCache = {};
  final Map<String, String> md5Cache = {};
  final Map<String, String> getStringCache = {};

  /// JS source.put 收集，规则成功后回写 store。
  final Map<String, String> pendingPuts = {};

  /// java.getString 的求值对象（当前内容）。
  dynamic currentContent;

  _Ctx fork({String? baseUrl, Map<String, String>? vars}) {
    final next = _Ctx(
      source: source,
      baseUrl: baseUrl ?? this.baseUrl,
      key: key,
      page: page,
      vars: vars ?? Map<String, String>.from(this.vars),
      bookMap: bookMap,
      chapterMap: chapterMap,
      title: title,
    );
    next.ajaxCache.addAll(ajaxCache);
    next.md5Cache.addAll(md5Cache);
    next.getStringCache.addAll(getStringCache);
    next.pendingPuts.addAll(pendingPuts);
    next.currentContent = currentContent;
    return next;
  }

}

class LegadoEngine {
  LegadoEngine(this.store);

  final NovelStore store;

  HttpClient? _client;
  final Map<String, Map<String, String>> _headerCache = {};

  HttpClient get _http {
    final existing = _client;
    if (existing != null) return existing;
    final client = HttpClient(context: appSecurityContext);
    client.connectionTimeout = const Duration(seconds: 20);
    client.autoUncompress = true;
    client.userAgent = _defaultUa;
    return _client = client;
  }

  // ================= HTTP =================

  /// 抓取一个 URL 规格（可带 ,{method,body,headers,charset} 选项、
  /// {{key}}/{{page}} 模板、@js: 生成）。
  Future<_Fetched> _fetchSpec(
    BookSource source,
    String spec, {
    String key = '',
    int page = 1,
    String baseUrl = '',
  }) async {
    var text = spec.trim();
    if (text.isEmpty) throw const FormatException('URL 为空');
    if (text.startsWith('@js:') || text.startsWith('<js>')) {
      final ctx = _Ctx(
        source: source,
        baseUrl: baseUrl.isEmpty ? _sourceBaseUrl(source) : baseUrl,
        key: key,
        page: page,
      );
      final code = text.startsWith('@js:')
          ? text.substring(4)
          : text.replaceFirst('<js>', '').replaceFirst('</js>', '');
      final produced = await _runJsAsync(code, '', ctx);
      text = produced.trim();
      if (text.isEmpty) throw const FormatException('JS 生成的 URL 为空');
    }
    final parsed = _parseUrlSpec(text);
    final charset = '${parsed.options['charset'] ?? ''}'.trim().toLowerCase();
    final url = _applyTemplate(parsed.url, key, page, charset: charset);
    final resolved =
        _resolveUrl(baseUrl.isEmpty ? _sourceBaseUrl(source) : baseUrl, url);
    final method =
        '${parsed.options['method'] ?? 'GET'}'.trim().toUpperCase();
    var body = '';
    final rawBody = parsed.options['body'];
    if (rawBody is Map || rawBody is List) {
      body = jsonEncode(rawBody);
    } else if (rawBody != null) {
      body = _applyTemplate('$rawBody', key, page, forUrl: false);
    }
    final headers = <String, String>{};
    final rawHeaders = parsed.options['headers'];
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) {
        headers['$k'] = _applyTemplate('$v', key, page, forUrl: false);
      });
    }
    if (parsed.options['webView'] == true) {
      throw const FormatException('该书源需要 webView 抓取，暂不支持');
    }
    return _fetchRaw(
      source,
      resolved,
      method: method,
      body: body,
      headers: headers,
      charset: charset,
    );
  }

  Future<_Fetched> _fetchRaw(
    BookSource source,
    String url, {
    String method = 'GET',
    String body = '',
    Map<String, String> headers = const {},
    String charset = '',
  }) async {
    final uri = _safeUri(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw FormatException('URL 不合法：$url');
    }
    final merged = <String, String>{
      'User-Agent': _defaultUa,
      'Accept':
          'text/html,application/xhtml+xml,application/json,text/plain,*/*',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    };
    merged.addAll(await _sourceHeaders(source));
    merged.addAll(headers);
    // Cookie：store 里存的 + 显式 header 里的合并（显式优先）。
    final cookie = _mergeCookies(
      store.getCookie(source.id),
      _headerValue(merged, 'cookie'),
    );
    _removeHeader(merged, 'cookie');
    if (cookie.isNotEmpty) merged['Cookie'] = cookie;

    final request = method == 'POST'
        ? await _http.postUrl(uri).timeout(const Duration(seconds: 20))
        : await _http.getUrl(uri).timeout(const Duration(seconds: 20));
    request.followRedirects = true;
    request.maxRedirects = 5;
    merged.forEach((name, value) {
      try {
        request.headers.set(name, value);
      } catch (_) {}
    });
    if (method == 'POST') {
      final isJson = body.trimLeft().startsWith('{') ||
          body.trimLeft().startsWith('[');
      if (_headerValue(merged, 'content-type') == null) {
        request.headers.set(
          HttpHeaders.contentTypeHeader,
          isJson
              ? 'application/json; charset=utf-8'
              : 'application/x-www-form-urlencoded'
                  '${charset.isEmpty ? '' : '; charset=$charset'}',
        );
      }
      final List<int> bytes;
      if (isJson) {
        bytes = utf8.encode(body);
      } else {
        bytes = ascii.encode(_encodeFormBody(body, charset));
      }
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    final response = await request.close().timeout(
          const Duration(seconds: 20),
        );
    final chunks = <int>[];
    await for (final chunk in response.timeout(
      const Duration(seconds: 20),
    )) {
      chunks.addAll(chunk);
      if (chunks.length > 20 * 1024 * 1024) break;
    }
    _saveResponseCookies(source, response);
    var finalUrl = url;
    if (response.redirects.isNotEmpty) {
      finalUrl = _resolveUrl(url, response.redirects.last.location.toString());
    }
    if (response.statusCode >= 400) {
      throw HttpException('HTTP ${response.statusCode}：$finalUrl');
    }
    final headerCharset = response.headers.contentType?.charset ?? '';
    final text = _decodeBytes(
      chunks,
      optionCharset: charset,
      headerCharset: headerCharset,
    );
    return _Fetched(text, finalUrl, response.statusCode);
  }

  Future<Map<String, String>> _sourceHeaders(BookSource source) async {
    final header = source.header.trim();
    if (header.isEmpty) return const {};
    final cacheKey = '${source.id}|${source.updatedAt}';
    final cached = _headerCache[cacheKey];
    if (cached != null) return cached;
    var text = header;
    if (text.startsWith('@js:') || text.startsWith('<js>')) {
      final ctx = _Ctx(source: source, baseUrl: _sourceBaseUrl(source));
      final code = text.startsWith('@js:')
          ? text.substring(4)
          : text.replaceFirst('<js>', '').replaceFirst('</js>', '');
      text = await _runJsAsync(code, '', ctx);
    }
    final parsed = _looseJson(text);
    final out = <String, String>{};
    if (parsed is Map) {
      parsed.forEach((k, v) => out['$k'] = '$v');
    }
    _headerCache[cacheKey] = out;
    return out;
  }

  void _saveResponseCookies(BookSource source, HttpClientResponse response) {
    try {
      if (response.cookies.isEmpty) return;
      final jar = _parseCookieString(store.getCookie(source.id));
      var changed = false;
      for (final cookie in response.cookies) {
        final expired = cookie.expires != null &&
            cookie.expires!.isBefore(DateTime.now());
        if (expired || cookie.value.isEmpty) {
          if (jar.remove(cookie.name) != null) changed = true;
        } else if (jar[cookie.name] != cookie.value) {
          jar[cookie.name] = cookie.value;
          changed = true;
        }
      }
      if (changed) {
        store.setCookie(
          source.id,
          jar.entries.map((e) => '${e.key}=${e.value}').join('; '),
        );
      }
    } catch (_) {}
  }

  static Map<String, String> _parseCookieString(String text) {
    final out = <String, String>{};
    for (final part in text.split(';')) {
      final index = part.indexOf('=');
      if (index <= 0) continue;
      out[part.substring(0, index).trim()] =
          part.substring(index + 1).trim();
    }
    return out;
  }

  static String _mergeCookies(String stored, String? explicit) {
    final jar = _parseCookieString(stored);
    if (explicit != null) jar.addAll(_parseCookieString(explicit));
    return jar.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  static String? _headerValue(Map<String, String> headers, String name) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == name) return entry.value;
    }
    return null;
  }

  static void _removeHeader(Map<String, String> headers, String name) {
    headers.removeWhere((key, _) => key.toLowerCase() == name);
  }

  /// 响应字节解码：选项 charset > 响应头 > meta > UTF-8 严格 > GBK。
  /// GBK/GB2312/GB18030 用 fast_gbk 容错解码：单个坏字节只丢一个字，
  /// 绝不整页抛错后降级 UTF-8 乱码（顶点小说发现页乱码根源）。
  /// 声明与实际不符时用严格 UTF-8 成功与否纠偏。
  static String _decodeBytes(
    List<int> bytes, {
    String optionCharset = '',
    String headerCharset = '',
  }) {
    if (bytes.isEmpty) return '';
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }
    if (bytes.length >= 2 &&
        ((bytes[0] == 0xFF && bytes[1] == 0xFE) ||
            (bytes[0] == 0xFE && bytes[1] == 0xFF))) {
      return _decodeUtf16(bytes, little: bytes[0] == 0xFF);
    }
    var charset = optionCharset.trim().toLowerCase();
    if (charset.isEmpty) charset = headerCharset.trim().toLowerCase();
    if (charset.isEmpty && bytes.length > 16) {
      charset = _metaCharset(bytes);
    }
    charset = charset.replaceAll('"', '').replaceAll("'", '').trim();
    final gbkCodec = GbkCodec(allowMalformed: true);
    if (charset.contains('gb') || charset == 'x-gbk') {
      final decoded = gbkCodec.decode(bytes);
      if (_replacementRatio(decoded) > 0.02) {
        try {
          return utf8.decode(bytes);
        } catch (_) {}
      }
      return decoded;
    }
    if (charset.startsWith('utf-16') || charset == 'utf16') {
      return _decodeUtf16(bytes, little: !charset.contains('be'));
    }
    // utf-8 / latin 声明或无声明：严格 UTF-8，失败说明实际是
    // GBK（中文站点误标 charset 常见），按 GBK 容错解。
    try {
      return utf8.decode(bytes);
    } catch (_) {}
    return gbkCodec.decode(bytes);
  }

  static double _replacementRatio(String text) {
    if (text.isEmpty) return 0;
    var count = 0;
    for (final unit in text.codeUnits) {
      if (unit == 0xFFFD) count++;
    }
    return count / text.length;
  }

  /// 只在 <meta ...> 标签里找 charset，避免误匹配脚本里的字样。
  static String _metaCharset(List<int> bytes) {
    final head = latin1.decode(
      bytes.sublist(0, bytes.length > 8192 ? 8192 : bytes.length),
    );
    for (final meta in RegExp(
      r'<meta[^>]*>',
      caseSensitive: false,
    ).allMatches(head)) {
      final match = RegExp(
        "charset\\s*=\\s*[\"']?\\s*([\\w-]+)",
        caseSensitive: false,
      ).firstMatch(meta.group(0)!);
      if (match != null) return match.group(1)!.toLowerCase();
    }
    return '';
  }

  static String _decodeUtf16(List<int> bytes, {required bool little}) {
    final units = <int>[];
    var start = 0;
    if (bytes.length >= 2 &&
        ((bytes[0] == 0xFF && bytes[1] == 0xFE) ||
            (bytes[0] == 0xFE && bytes[1] == 0xFF))) {
      start = 2;
    }
    for (var i = start; i + 1 < bytes.length; i += 2) {
      units.add(little
          ? bytes[i] | (bytes[i + 1] << 8)
          : (bytes[i] << 8) | bytes[i + 1]);
    }
    return String.fromCharCodes(units);
  }

  /// 表单 body 编码：保留 = & 与已有 %XX，其余按 charset 字节百分号编码。
  static String _encodeFormBody(String body, String charset) {
    final useGbk = charset.contains('gb');
    final buffer = StringBuffer();
    for (var i = 0; i < body.length; i++) {
      final char = body[i];
      final code = char.codeUnitAt(0);
      final unreserved = (code >= 0x41 && code <= 0x5A) ||
          (code >= 0x61 && code <= 0x7A) ||
          (code >= 0x30 && code <= 0x39) ||
          char == '-' ||
          char == '_' ||
          char == '.' ||
          char == '~' ||
          char == '=' ||
          char == '&';
      if (unreserved) {
        buffer.write(char);
      } else if (char == '%' &&
          i + 2 < body.length &&
          RegExp(r'^[0-9A-Fa-f]{2}$').hasMatch(body.substring(i + 1, i + 3))) {
        buffer.write(body.substring(i, i + 3));
        i += 2;
      } else if (char == ' ') {
        buffer.write('+');
      } else if (char == '+') {
        buffer.write('%2B');
      } else {
        List<int> bytes;
        try {
          bytes = useGbk ? gbk.encode(char) : utf8.encode(char);
        } catch (_) {
          bytes = utf8.encode(char);
        }
        for (final byte in bytes) {
          buffer.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
        }
      }
    }
    return buffer.toString();
  }

  // ================= URL 规格 / 模板 =================

  /// 拆 url,{options}：options 是 JSON 或单引号宽松写法。
  /// 也认已被百分号编码的尾巴 ,%7B...%7D（旧版把选项拼进路径
  /// 存下的章节链接，如 ...html,%7B%22charset%22:%22gbk%22%7D），
  /// 解码后按选项处理，不再当路径请求出 404。
  static ({String url, Map<String, dynamic> options}) _parseUrlSpec(
    String spec,
  ) {
    const knownKeys = {
      'charset',
      'method',
      'body',
      'headers',
      'retry',
      'type',
      'webView',
      'webJs',
      'js',
    };
    final candidates = <int>[];
    for (final marker in const [',', ', ']) {
      var index = spec.indexOf('$marker{');
      while (index >= 0) {
        candidates.add(index);
        index = spec.indexOf('$marker{', index + 1);
      }
    }
    final lower = spec.toLowerCase();
    var encoded = lower.indexOf(',%7b');
    while (encoded >= 0) {
      candidates.add(encoded);
      encoded = lower.indexOf(',%7b', encoded + 1);
    }
    candidates.sort();
    // 从最后一个候选往前试，options 在末尾的概率最高。
    for (final candidate in candidates.reversed) {
      var tail = spec.substring(candidate + 1).trim();
      if (tail.toLowerCase().startsWith('%7b')) {
        try {
          tail = Uri.decodeComponent(tail).trim();
        } catch (_) {
          continue;
        }
      }
      if (!tail.startsWith('{') || !tail.endsWith('}')) continue;
      final parsed = _looseJson(tail);
      if (parsed is Map &&
          parsed.keys.any((key) => knownKeys.contains('$key'))) {
        return (
          url: spec.substring(0, candidate).trim(),
          options: parsed.cast<String, dynamic>(),
        );
      }
    }
    return (url: spec.trim(), options: const <String, dynamic>{});
  }

  /// {{key}} / {{page}} / {{page-1}} / {{(page-1)*20}} 模板，
  /// 以及 Legado 的 <1,2,3> 按页选值写法。
  static String _applyTemplate(
    String text,
    String key,
    int page, {
    bool forUrl = true,
    String charset = '',
  }) {
    var result = text.replaceAllMapped(
      RegExp(r'<([^<>]+,[^<>]+)>'),
      (match) {
        final parts = match.group(1)!.split(',');
        final index = page - 1;
        if (index < 0) return parts.first.trim();
        return parts[index >= parts.length ? parts.length - 1 : index]
            .trim();
      },
    );
    result = result.replaceAllMapped(
      RegExp(r'\{\{(.*?)\}\}', dotAll: true),
      (match) {
        final expr = match.group(1)!.trim();
        if (expr == 'key') {
          if (!forUrl) return key;
          if (charset.contains('gb')) {
            try {
              return gbk
                  .encode(key)
                  .map((b) =>
                      '%${b.toRadixString(16).toUpperCase().padLeft(2, '0')}')
                  .join();
            } catch (_) {}
          }
          return Uri.encodeComponent(key);
        }
        if (expr == 'page') return '$page';
        final arithmetic = _evalPageExpr(expr, page);
        if (arithmetic != null) return '$arithmetic';
        return '';
      },
    );
    return result;
  }

  /// 简单整数四则表达式（只含 page 与数字、+-*/()），调度场算法。
  static int? _evalPageExpr(String expr, int page) {
    final substituted = expr.replaceAll('page', '$page');
    if (!RegExp(r'^[\d\s+\-*/()]+$').hasMatch(substituted)) return null;
    // 分词：一元负号转成 0-x。
    final tokens = <String>[];
    var i = 0;
    var expectOperand = true;
    while (i < substituted.length) {
      final char = substituted[i];
      if (char == ' ') {
        i++;
        continue;
      }
      if (char.codeUnitAt(0) >= 0x30 && char.codeUnitAt(0) <= 0x39) {
        final start = i;
        while (i < substituted.length &&
            substituted[i].codeUnitAt(0) >= 0x30 &&
            substituted[i].codeUnitAt(0) <= 0x39) {
          i++;
        }
        tokens.add(substituted.substring(start, i));
        expectOperand = false;
        continue;
      }
      if (char == '-' && expectOperand) {
        tokens.add('0');
        tokens.add('-');
        i++;
        continue;
      }
      tokens.add(char);
      expectOperand = char != ')';
      i++;
    }
    int precedence(String op) => (op == '*' || op == '/') ? 2 : 1;
    final output = <String>[];
    final operators = <String>[];
    for (final token in tokens) {
      if (RegExp(r'^\d+$').hasMatch(token)) {
        output.add(token);
      } else if (token == '(') {
        operators.add(token);
      } else if (token == ')') {
        while (operators.isNotEmpty && operators.last != '(') {
          output.add(operators.removeLast());
        }
        if (operators.isEmpty) return null;
        operators.removeLast();
      } else {
        while (operators.isNotEmpty &&
            operators.last != '(' &&
            precedence(operators.last) >= precedence(token)) {
          output.add(operators.removeLast());
        }
        operators.add(token);
      }
    }
    while (operators.isNotEmpty) {
      final op = operators.removeLast();
      if (op == '(') return null;
      output.add(op);
    }
    final stack = <int>[];
    for (final token in output) {
      final number = int.tryParse(token);
      if (number != null) {
        stack.add(number);
        continue;
      }
      if (stack.length < 2) return null;
      final b = stack.removeLast();
      final a = stack.removeLast();
      switch (token) {
        case '+':
          stack.add(a + b);
        case '-':
          stack.add(a - b);
        case '*':
          stack.add(a * b);
        case '/':
          if (b == 0) return null;
          stack.add(a ~/ b);
        default:
          return null;
      }
    }
    return stack.length == 1 ? stack.first : null;
  }

  static Uri? _safeUri(String url) {
    try {
      return Uri.parse(url);
    } catch (_) {}
    try {
      return Uri.parse(Uri.encodeFull(url));
    } catch (_) {
      return null;
    }
  }

  /// 相对链接按 base 补全。
  static String resolveUrl(String base, String url) => _resolveUrl(base, url);

  /// 相对链接按 base 补全。尾部 ,{options}（charset/method 等）先拆下，
  /// 只补全 URL 部分再原样拼回——直接 Uri 解析会把选项编码进路径
  /// （,%7B%22charset%22...%7D）导致正文 404。stripOptions 用于封面/
  /// 正文图片这类直接加载的链接，选项对图片组件无用、留着反而打不开。
  static String _resolveUrl(
    String base,
    String url, {
    bool stripOptions = false,
  }) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('data:') || trimmed.startsWith('javascript:')) {
      return trimmed;
    }
    final parsed = _parseUrlSpec(trimmed);
    final baseUri = _safeUri(_parseUrlSpec(base.trim()).url);
    if (baseUri == null) {
      return stripOptions && parsed.options.isNotEmpty
          ? parsed.url
          : trimmed;
    }
    var target = parsed.url;
    if (target.startsWith('//')) {
      target = '${baseUri.scheme}:$target';
    }
    final targetUri = _safeUri(target);
    if (targetUri == null) {
      return stripOptions && parsed.options.isNotEmpty
          ? parsed.url
          : trimmed;
    }
    try {
      final resolved = baseUri.resolveUri(targetUri).toString();
      if (parsed.options.isEmpty || stripOptions) return resolved;
      return '$resolved,${jsonEncode(parsed.options)}';
    } catch (_) {
      return stripOptions && parsed.options.isNotEmpty
          ? parsed.url
          : trimmed;
    }
  }

  /// 宽松 JSON：容忍单引号字符串、无引号键、尾逗号。
  static Object? _looseJson(String text) {
    var trimmed = text.trim();
    if (trimmed.startsWith('\uFEFF')) trimmed = trimmed.substring(1).trim();
    if (trimmed.isEmpty) return null;
    // JSONP 包裹：callback({...}); / callback([...])，目录/搜索 API 常见。
    final jsonp = RegExp(r'^[\w$.]+\s*\(([\s\S]*)\)\s*;?$')
        .firstMatch(trimmed);
    if (jsonp != null &&
        (trimmed.contains('{') || trimmed.contains('['))) {
      trimmed = jsonp.group(1)!.trim();
    }
    try {
      return jsonDecode(trimmed);
    } catch (_) {}
    try {
      return jsonDecode(_loosenJson(trimmed));
    } catch (_) {
      return null;
    }
  }

  static String _loosenJson(String text) {
    final buffer = StringBuffer();
    var i = 0;
    while (i < text.length) {
      final char = text[i];
      if (char == "'") {
        // 单引号字符串 -> 双引号，内部双引号转义。
        buffer.write('"');
        i++;
        while (i < text.length && text[i] != "'") {
          if (text[i] == r'\' && i + 1 < text.length) {
            final next = text[i + 1];
            if (next == "'") {
              buffer.write("'");
            } else {
              buffer.write(r'\');
              buffer.write(next);
            }
            i += 2;
          } else if (text[i] == '"') {
            buffer.write(r'\"');
            i++;
          } else if (text[i] == '\n') {
            buffer.write(r'\n');
            i++;
          } else {
            buffer.write(text[i]);
            i++;
          }
        }
        buffer.write('"');
        i++; // 跳过收尾单引号（若已到末尾则越界无害）
      } else if (char == '"') {
        // 双引号字符串原样复制。
        buffer.write(char);
        i++;
        while (i < text.length && text[i] != '"') {
          if (text[i] == r'\' && i + 1 < text.length) {
            buffer.write(text[i]);
            buffer.write(text[i + 1]);
            i += 2;
          } else {
            buffer.write(text[i]);
            i++;
          }
        }
        if (i < text.length) {
          buffer.write('"');
          i++;
        }
      } else if (RegExp(r'[A-Za-z_$]').hasMatch(char)) {
        final start = i;
        while (i < text.length && RegExp(r'[\w$]').hasMatch(text[i])) {
          i++;
        }
        final word = text.substring(start, i);
        var j = i;
        while (j < text.length && text[j] == ' ') {
          j++;
        }
        if (j < text.length &&
            text[j] == ':' &&
            word != 'true' &&
            word != 'false' &&
            word != 'null') {
          buffer.write('"$word"');
        } else {
          buffer.write(word);
        }
      } else if (char == ',') {
        var j = i + 1;
        while (j < text.length && ' \n\r\t'.contains(text[j])) {
          j++;
        }
        if (j < text.length && (text[j] == '}' || text[j] == ']')) {
          i++; // 尾逗号丢弃
        } else {
          buffer.write(char);
          i++;
        }
      } else {
        buffer.write(char);
        i++;
      }
    }
    return buffer.toString();
  }

  // ================= 规则引擎（公开入口） =================

  /// 同步求值一条规则，返回字符串列表。
  /// JS 规则若需要 java.ajax 等异步数据会抛可读错误，请用 [evalRuleAsync]。
  List<String> evalRule(
    String rule,
    dynamic content, {
    String baseUrl = '',
    BookSource? source,
    Map<String, String>? vars,
    String key = '',
    int page = 1,
  }) {
    final ctx = _Ctx(
      source: source ??
          const BookSource(id: '', name: '', url: ''),
      baseUrl: baseUrl,
      key: key,
      page: page,
      vars: vars ?? <String, String>{},
    );
    try {
      final items = _evalItems(rule, content, ctx);
      _applyPuts(ctx);
      return [for (final item in items) _itemToString(item, ctx)];
    } on _JsNeed catch (need) {
      throw Exception(
        '该规则的 JS 需要异步数据（${need.kind}），同步求值不支持',
      );
    }
  }

  String evalRuleFirst(
    String rule,
    dynamic content, {
    String baseUrl = '',
    BookSource? source,
    Map<String, String>? vars,
    String key = '',
    int page = 1,
  }) {
    final values = evalRule(
      rule,
      content,
      baseUrl: baseUrl,
      source: source,
      vars: vars,
      key: key,
      page: page,
    );
    return values.isEmpty ? '' : values.first;
  }

  /// 异步求值：JS 里 java.ajax/post/md5Encode/getString
  /// 由 Dart 侧 fulfilling 后重跑，最多 10 轮。
  Future<List<String>> evalRuleAsync(
    String rule,
    dynamic content, {
    String baseUrl = '',
    BookSource? source,
    Map<String, String>? vars,
    String key = '',
    int page = 1,
  }) async {
    final ctx = _Ctx(
      source: source ?? const BookSource(id: '', name: '', url: ''),
      baseUrl: baseUrl,
      key: key,
      page: page,
      vars: vars ?? <String, String>{},
    );
    final items = await _evalItemsAsync(rule, content, ctx);
    return [for (final item in items) _itemToString(item, ctx)];
  }

  Future<List<dynamic>> _evalItemsAsync(
    String rule,
    dynamic content,
    _Ctx ctx,
  ) async {
    for (var round = 0; round < 10; round++) {
      try {
        final items = _evalItems(rule, content, ctx);
        _applyPuts(ctx);
        return items;
      } on _JsNeed catch (need) {
        await _fulfill(need, ctx);
      }
    }
    throw const FormatException('JS 规则异步数据轮次过多（java.ajax 循环？）');
  }

  Future<String> _evalFirstAsync(
    String rule,
    dynamic content,
    _Ctx ctx,
  ) async {
    if (rule.trim().isEmpty) return '';
    final items = await _evalItemsAsync(rule, content, ctx);
    if (items.isEmpty) return '';
    return _itemToString(items.first, ctx);
  }

  /// 列表规则结果展开：Legado 里 chapterList/bookList 用 JSONPath
  /// （$.data.chapters，没写 [*]）时结果是整个 JSONArray，逐元素
  /// 才是章节/书籍；@js: 返回 JSON 数组字符串同理。嵌套数组递归展开。
  static List<dynamic> _flattenListItems(List<dynamic> items) {
    final out = <dynamic>[];
    void add(dynamic item, int depth) {
      if (depth > 4) {
        out.add(item);
        return;
      }
      if (item is List) {
        for (final element in item) {
          add(element, depth + 1);
        }
        return;
      }
      if (item is String) {
        final trimmed = item.trim();
        if (trimmed.startsWith('[')) {
          final parsed = _looseJson(trimmed);
          if (parsed is List) {
            for (final element in parsed) {
              add(element, depth + 1);
            }
            return;
          }
        }
      }
      out.add(item);
    }

    for (final item in items) {
      add(item, 0);
    }
    return out;
  }

  /// 正则模式（chapterList 以 : 开头）下，字段规则里的 $1/$2 组引用
  /// 先替换再求值：chapterUrl 常见写法是模板 https://…/$2.html 或
  /// @js:'https://…'+'$2'，不替换 JS 里 $2 是未定义变量。
  /// 只替换 ## 之前的部分（## 后是替换串，$n 是反向引用语义）。
  static String _substituteRegexGroups(String rule, dynamic item) {
    if (item is! Map) return rule;
    if (!item.keys.any((key) => RegExp(r'^\$\d+$').hasMatch('$key'))) {
      return rule;
    }
    final hashIndex = rule.indexOf('##');
    final head = hashIndex < 0 ? rule : rule.substring(0, hashIndex);
    final tail = hashIndex < 0 ? '' : rule.substring(hashIndex);
    final replaced = head.replaceAllMapped(
      RegExp(r'\$(\d+)'),
      (match) {
        final value = item['\$${match.group(1)}'];
        return value == null ? match.group(0)! : '$value';
      },
    );
    return replaced + tail;
  }

  Future<void> _fulfill(_JsNeed need, _Ctx ctx) async {
    switch (need.kind) {
      case 'AJAX':
        final fetched = await _fetchSpec(
          ctx.source,
          need.payload,
          key: ctx.key,
          page: ctx.page,
          baseUrl: ctx.baseUrl,
        );
        ctx.ajaxCache[need.payload] = fetched.text;
      case 'POST':
        final decoded = _looseJson(need.payload);
        var url = '';
        var body = '';
        if (decoded is Map) {
          url = '${decoded['url'] ?? ''}';
          body = '${decoded['body'] ?? ''}';
        }
        // url 也可能带 ,{charset,headers} 选项，拆出来用，别编码进路径。
        final parsedPost = _parseUrlSpec(url);
        final postHeaders = <String, String>{};
        final rawPostHeaders = parsedPost.options['headers'];
        if (rawPostHeaders is Map) {
          rawPostHeaders.forEach((k, v) => postHeaders['$k'] = '$v');
        }
        final fetched = await _fetchRaw(
          ctx.source,
          _resolveUrl(
            ctx.baseUrl.isEmpty ? _sourceBaseUrl(ctx.source) : ctx.baseUrl,
            parsedPost.url,
          ),
          method: 'POST',
          body: body.isNotEmpty
              ? body
              : '${parsedPost.options['body'] ?? ''}',
          headers: postHeaders,
          charset: '${parsedPost.options['charset'] ?? ''}'
              .trim()
              .toLowerCase(),
        );
        ctx.ajaxCache['POST:$url\n$body'] = fetched.text;
      case 'MD5':
        ctx.md5Cache[need.payload] =
            md5.convert(utf8.encode(need.payload)).toString();
      case 'DIGEST':
        // java.digestHex / HMacHex 等：payload 为 JSON
        // {algo, data, key?}，结果按 payload 缓存后重跑。
        final spec = _looseJson(need.payload);
        var digestText = '';
        if (spec is Map) {
          final algo = '${spec['algo'] ?? 'SHA-256'}'.toUpperCase();
          final data = utf8.encode('${spec['data'] ?? ''}');
          final hash = algo.contains('SHA-1') || algo == 'SHA1'
              ? sha1
              : algo.contains('MD5')
                  ? md5
                  : sha256;
          final key = '${spec['key'] ?? ''}';
          digestText = key.isEmpty
              ? hash.convert(data).toString()
              : Hmac(hash, utf8.encode(key)).convert(data).toString();
        }
        ctx.md5Cache['DIGEST:${need.payload}'] = digestText;
      case 'GETSTRING':
        final value = await _evalFirstAsync(
          need.payload,
          ctx.currentContent,
          ctx.fork(),
        );
        ctx.getStringCache[need.payload] = value;
      default:
        throw FormatException('不支持的 JS 能力：${need.kind}');
    }
  }

  void _applyPuts(_Ctx ctx) {
    if (ctx.pendingPuts.isEmpty || ctx.source.id.isEmpty) return;
    ctx.pendingPuts.forEach((key, value) {
      if (key == '__cookie') {
        store.setCookie(
          ctx.source.id,
          _mergeCookies(store.getCookie(ctx.source.id), value),
        );
      } else {
        store.setSourceVar(ctx.source.id, key, value);
      }
    });
    ctx.pendingPuts.clear();
  }

  String _itemToString(dynamic item, _Ctx ctx) {
    if (item == null) return '';
    if (item is String) return item;
    if (item is dom.Element) {
      // 未指定 @text/@html 时：有子元素给 outerHtml（正文保段落），
      // 纯文本元素给 text。字段层再做标签清理。
      if (item.children.isNotEmpty) return item.outerHtml;
      return item.text;
    }
    if (item is dom.Document) return item.documentElement?.outerHtml ?? '';
    if (item is Map || item is List) return jsonEncode(item);
    return '$item';
  }

  // ================= 规则引擎（同步核心） =================

  List<dynamic> _evalItems(String rule, dynamic content, _Ctx ctx) {
    var text = rule.trim();
    if (text.isEmpty) return const [];
    ctx.currentContent = content;

    // @put:{...} 提取（可出现在规则任意位置，通常在末尾）。
    text = _extractPut(text, content, ctx);
    // @get:{key} 替换。
    text = text.replaceAllMapped(
      RegExp(r'@get:\{([^}]*)\}'),
      (match) => ctx.vars[match.group(1)!.trim()] ?? '',
    );
    if (text.trim().isEmpty) return const [];

    // || 或（取第一个非空）> && 与（拼接）> %% 交错。
    final orParts = _splitTop(text, '||');
    if (orParts.length > 1) {
      for (final part in orParts) {
        final values = _evalItems(part, content, ctx);
        if (values.any((v) => _itemToString(v, ctx).trim().isNotEmpty)) {
          return values;
        }
      }
      return const [];
    }
    final andParts = _splitTop(text, '&&');
    if (andParts.length > 1) {
      return [
        for (final part in andParts) ..._evalItems(part, content, ctx),
      ];
    }
    final interleaveParts = _splitTop(text, '%%');
    if (interleaveParts.length > 1) {
      final lists = [
        for (final part in interleaveParts) _evalItems(part, content, ctx),
      ];
      final out = <dynamic>[];
      var index = 0;
      var added = true;
      while (added) {
        added = false;
        for (final list in lists) {
          if (index < list.length) {
            out.add(list[index]);
            added = true;
          }
        }
        index++;
      }
      return out;
    }
    return _evalSingle(text, content, ctx);
  }

  String _extractPut(String rule, dynamic content, _Ctx ctx) {
    var text = rule;
    while (true) {
      final start = text.indexOf('@put:');
      if (start < 0) return text;
      final braceStart = text.indexOf('{', start);
      if (braceStart < 0) return text;
      var depth = 0;
      var end = -1;
      for (var i = braceStart; i < text.length; i++) {
        if (text[i] == '{') depth++;
        if (text[i] == '}') {
          depth--;
          if (depth == 0) {
            end = i;
            break;
          }
        }
      }
      if (end < 0) return text;
      final parsed = _looseJson(text.substring(braceStart, end + 1));
      if (parsed is Map) {
        parsed.forEach((key, value) {
          var stored = '$value';
          // 值本身是规则时先求值（如 {"id": ".a@href"}）。
          if (stored.startsWith('.') ||
              stored.startsWith('@') ||
              stored.startsWith(r'$') ||
              stored.contains('@')) {
            try {
              final values = _evalItems(stored, content, ctx);
              if (values.isNotEmpty) {
                stored = _itemToString(values.first, ctx);
              }
            } catch (_) {}
          }
          ctx.vars['$key'] = stored;
        });
      }
      text = (text.substring(0, start) + text.substring(end + 1)).trim();
    }
  }

  /// 按分隔符切分，跳过引号/括号/<js>...</js>/@js: 之后的内容。
  static List<String> _splitTop(String text, String separator) {
    final parts = <String>[];
    var depth = 0;
    String? quote;
    var start = 0;
    var i = 0;
    while (i < text.length) {
      if (text.startsWith('<js>', i)) {
        final end = text.indexOf('</js>', i);
        i = end < 0 ? text.length : end + 5;
        continue;
      }
      if (text.startsWith('@js:', i)) break;
      final char = text[i];
      if (quote != null) {
        if (char == r'\') {
          i += 2;
          continue;
        }
        if (char == quote) quote = null;
        i++;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '[' || char == '(' || char == '{') {
        depth++;
      } else if (char == ']' || char == ')' || char == '}') {
        if (depth > 0) depth--;
      } else if (depth == 0 && text.startsWith(separator, i)) {
        parts.add(text.substring(start, i).trim());
        i += separator.length;
        start = i;
        continue;
      }
      i++;
    }
    parts.add(text.substring(start).trim());
    return parts.where((part) => part.isNotEmpty).toList();
  }

  List<dynamic> _evalSingle(String rule, dynamic content, _Ctx ctx) {
    var text = rule.trim();

    // 前缀类型标记。
    var forced = '';
    for (final prefix in ['@css:', '@json:', '@xpath:', '@regex:']) {
      if (text.startsWith(prefix)) {
        forced = prefix;
        text = text.substring(prefix.length).trim();
        break;
      }
    }

    // <js>...</js> / @js:... 段：前段规则求值后喂给 JS，
    // JS 之后若还有 ##正则##替换 继续处理。
    final jsSegment = _findJsSegment(text);
    if (jsSegment != null) {
      final before = text.substring(0, jsSegment.$1).trim();
      final after = text.substring(jsSegment.$2).trim();
      final dynamic input;
      if (before.isEmpty) {
        input = _jsInput(content, ctx);
      } else {
        final values = _evalItems(before, content, ctx);
        input = values.isEmpty
            ? ''
            : values.length == 1
                ? _jsInput(values.first, ctx)
                : [for (final v in values) _itemToString(v, ctx)];
      }
      final output = _runJs(jsSegment.$3, input, ctx);
      if (after.isEmpty) {
        return output is List ? output : [output];
      }
      final base = output is List
          ? [for (final v in output) '$v']
          : ['$output'];
      return _applyRuleSuffix(after, base, content, ctx);
    }

    // {{JS表达式}}（规则语境，非 URL 模板）。表达式里可含对象
    // 字面量/嵌套花括号，按配对扫描切分，不用非贪婪正则截断。
    if (text.contains('{{') && text.contains('}}')) {
      final input = _jsInput(content, ctx);
      final replaced = _replaceJsTemplates(text, input, ctx);
      if (replaced.trim() == text.trim()) return [replaced];
      // 替换后若整体是新规则再求值一次；纯文本直接返回。
      if (RegExp(r'^[\w.#\[@$/:]').hasMatch(replaced.trim()) &&
          (replaced.contains('@') || replaced.startsWith(r'$'))) {
        return _evalItems(replaced, content, ctx);
      }
      return [replaced];
    }

    // ##正则##替换## 后缀。
    final hashIndex = _indexOfTopHash(text);
    if (hashIndex > 0) {
      final baseRule = text.substring(0, hashIndex).trim();
      final suffix = text.substring(hashIndex);
      final values = _evalItems(baseRule, content, ctx);
      return _applyRuleSuffix(
        suffix,
        [for (final v in values) _itemToString(v, ctx)],
        content,
        ctx,
      );
    }
    if (hashIndex == 0) {
      // 以 ## 开头：对内容本身做正则替换。
      return _applyRuleSuffix(
        text,
        [_itemToString(content, ctx)],
        content,
        ctx,
      );
    }

    // :正则 规则（捕获组）。
    if (forced == '@regex:' || text.startsWith(':')) {
      final pattern = text.startsWith(':') ? text.substring(1) : text;
      return _evalRegexRule(pattern, content, ctx);
    }

    // $1/$2 正则组引用（内容是正则匹配 Map 时）。
    if (RegExp(r'^\$\d+$').hasMatch(text) && content is Map) {
      final value = content[text];
      return value == null ? const [] : [value];
    }

    // JSONPath。
    if (forced == '@json:' ||
        text.startsWith(r'$.') ||
        text.startsWith(r'$[') ||
        text.startsWith(r'$..') ||
        text == r'$') {
      return _evalJsonPath(text, content);
    }
    if ((content is Map || content is List) &&
        !text.contains('@') &&
        !text.contains(' ') &&
        !text.startsWith('.') &&
        !text.startsWith('#')) {
      // JSON 内容上的裸字段路径，如 data.list / name。
      final values = _evalJsonPath('\$.$text', content);
      if (values.isNotEmpty) return values;
    }

    // XPath。
    if (forced == '@xpath:' || text.startsWith('/')) {
      return _evalXPath(text, content, ctx);
    }

    // 默认 CSS/JSoup 链式规则。
    return _evalCssChain(text, content, ctx);
  }

  /// 替换规则里的 {{JS}} 模板：扫描配对花括号（跳过字符串内
  /// 的花括号），JS 按语句脚本执行（见 [_runJs]）。
  String _replaceJsTemplates(String text, dynamic input, _Ctx ctx) {
    final buffer = StringBuffer();
    var i = 0;
    while (i < text.length) {
      final start = text.indexOf('{{', i);
      if (start < 0) {
        buffer.write(text.substring(i));
        break;
      }
      buffer.write(text.substring(i, start));
      var depth = 0;
      String? quote;
      var end = -1;
      for (var j = start; j < text.length; j++) {
        final char = text[j];
        if (quote != null) {
          if (char == r'\') {
            j++;
          } else if (char == quote) {
            quote = null;
          }
          continue;
        }
        if (char == '"' || char == "'" || char == '`') {
          quote = char;
        } else if (char == '{') {
          depth++;
        } else if (char == '}') {
          depth--;
          if (depth == 0) {
            end = j + 1;
            break;
          }
        }
      }
      if (end < 0) {
        buffer.write(text.substring(start));
        break;
      }
      final code = text.substring(start + 2, end - 2).trim();
      buffer.write('${_runJs(code, input, ctx) ?? ''}');
      i = end;
    }
    return buffer.toString();
  }

  /// 找 <js>...</js> 或 @js: 段，返回 (段起始, 段结束, JS代码)。
  static (int, int, String)? _findJsSegment(String text) {
    final jsStart = text.indexOf('<js>');
    if (jsStart >= 0) {
      final jsEnd = text.indexOf('</js>', jsStart);
      if (jsEnd >= 0) {
        return (jsStart, jsEnd + 5, text.substring(jsStart + 4, jsEnd));
      }
    }
    final atJs = text.indexOf('@js:');
    if (atJs >= 0) {
      // @js:脚本##正则##替换## 写法：顶层 ##（字符串/括号外）
      // 之后是替换后缀，不是 JS（## 在 JS 里本就是非法记号）。
      final code = text.substring(atJs + 4);
      final hashIndex = _indexOfTopHash(code);
      if (hashIndex > 0 && code.indexOf('##', hashIndex + 2) >= 0) {
        return (
          atJs,
          atJs + 4 + hashIndex,
          code.substring(0, hashIndex),
        );
      }
      return (atJs, text.length, code);
    }
    return null;
  }

  static int _indexOfTopHash(String text) {
    var depth = 0;
    String? quote;
    for (var i = 0; i + 1 < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        if (char == quote) quote = null;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '[' || char == '(') {
        depth++;
      } else if (char == ']' || char == ')') {
        if (depth > 0) depth--;
      } else if (depth == 0 && char == '#' && text[i + 1] == '#') {
        return i;
      }
    }
    return -1;
  }

  /// ##pattern##replacement[##] 后缀（末尾 ## 表示只替换第一个），
  /// 可连写多组。suffix 也可能是 @js:/<js> 之外的残余规则。
  List<dynamic> _applyRuleSuffix(
    String suffix,
    List<String> values,
    dynamic content,
    _Ctx ctx,
  ) {
    var text = suffix.trim();
    if (text.startsWith('@')) {
      // 如 JS 之后跟 @text 之类，按规则对字符串内容再求值。
      return [
        for (final value in values) ..._evalItems(text, value, ctx),
      ];
    }
    if (!text.startsWith('##')) {
      return values;
    }
    text = text.substring(2);
    final replaceFirstOnly = text.endsWith('##') && !text.endsWith('###');
    // 切分 pattern/replacement 对（pattern 里不应含 ##）。
    final parts = text.split('##');
    var result = values;
    for (var i = 0; i + 1 < parts.length; i += 2) {
      final pattern = parts[i];
      final replacement = parts[i + 1];
      if (pattern.isEmpty) continue;
      RegExp regex;
      try {
        regex = RegExp(pattern, multiLine: true, dotAll: true);
      } catch (_) {
        continue;
      }
      final isLastPair = i + 3 >= parts.length;
      result = [
        for (final value in result)
          if (replaceFirstOnly && isLastPair)
            value.replaceFirstMapped(
              regex,
              (match) => _expandReplacement(replacement, match),
            )
          else
            value.replaceAllMapped(
              regex,
              (match) => _expandReplacement(replacement, match),
            ),
      ];
    }
    return result;
  }

  static String _expandReplacement(String replacement, Match match) {
    final buffer = StringBuffer();
    for (var i = 0; i < replacement.length; i++) {
      final char = replacement[i];
      if (char == r'$' && i + 1 < replacement.length) {
        final next = replacement[i + 1];
        if (next == r'$') {
          buffer.write(r'$');
          i++;
          continue;
        }
        final group = int.tryParse(next);
        if (group != null && group <= match.groupCount) {
          buffer.write(match.group(group) ?? '');
          i++;
          continue;
        }
      }
      buffer.write(char);
    }
    return buffer.toString();
  }

  /// :正则 规则：每个匹配返回 {'$0':整段,'$1':组1,...}，
  /// 字段规则用 $1/$2 取组；单组时也可直接当字符串列表用。
  List<dynamic> _evalRegexRule(String pattern, dynamic content, _Ctx ctx) {
    final text = _itemToString(content, ctx);
    RegExp regex;
    try {
      regex = RegExp(pattern, multiLine: true, dotAll: true);
    } catch (e) {
      throw FormatException('正则规则不合法：$e');
    }
    final out = <dynamic>[];
    for (final match in regex.allMatches(text)) {
      final groups = <String, String>{r'$0': match.group(0) ?? ''};
      for (var i = 1; i <= match.groupCount; i++) {
        groups['\$$i'] = match.group(i) ?? '';
      }
      out.add(groups);
      if (out.length >= 500) break;
    }
    return out;
  }

  dynamic _jsInput(dynamic content, _Ctx ctx) {
    if (content == null) return '';
    if (content is String || content is num || content is bool) {
      return content;
    }
    if (content is Map || content is List) return content;
    return _itemToString(content, ctx);
  }

  // ================= CSS / JSoup 链式规则 =================

  /// 链式：.class@tag.a@text / class.item.0@href / id.content@html。
  /// 按 @ 分段（跳过括号/引号内），前段选元素，后段取属性或继续选。
  List<dynamic> _evalCssChain(String rule, dynamic content, _Ctx ctx) {
    final segments = _splitSegments(rule);
    if (segments.isEmpty) return const [];
    var current = <dynamic>[content];
    for (final segment in segments) {
      final next = <dynamic>[];
      for (final item in current) {
        next.addAll(_applySegment(segment, item, ctx));
      }
      current = next;
      if (current.isEmpty) break;
    }
    return current;
  }

  static List<String> _splitSegments(String rule) {
    final parts = <String>[];
    var depth = 0;
    String? quote;
    var start = 0;
    for (var i = 0; i < rule.length; i++) {
      final char = rule[i];
      if (quote != null) {
        if (char == quote) quote = null;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '[' || char == '(') {
        depth++;
      } else if (char == ']' || char == ')') {
        if (depth > 0) depth--;
      } else if (char == '@' && depth == 0) {
        parts.add(rule.substring(start, i).trim());
        start = i + 1;
      }
    }
    parts.add(rule.substring(start).trim());
    return parts.where((part) => part.isNotEmpty).toList();
  }

  List<dynamic> _applySegment(String segment, dynamic item, _Ctx ctx) {
    // 取值段。
    switch (segment) {
      case 'text':
        return [_elementText(item)];
      case 'ownText':
        return [_ownText(item)];
      case 'html':
        return [_innerHtml(item)];
      case 'outerHtml':
      case 'all':
        return [_itemToString(item, ctx)];
      case 'children':
        final element = _asElement(item);
        return element == null ? const [] : element.children;
    }
    // 索引后缀 [0] [!0] [0:3] [-1] [0,2]（可连写）。
    var selector = segment;
    final indexSpecs = <String>[];
    while (selector.endsWith(']')) {
      final open = selector.lastIndexOf('[');
      if (open < 0) break;
      final inner = selector.substring(open + 1, selector.length - 1);
      if (!RegExp(r'^!?-?\d+(:-?\d*)?(,-?\d+)*$').hasMatch(inner.trim())) {
        break;
      }
      indexSpecs.insert(0, inner.trim());
      selector = selector.substring(0, open).trim();
    }
    List<dynamic> results;
    if (selector.isEmpty) {
      results = [item];
    } else if (_isAttrSegment(selector, item)) {
      return [_attrValue(item, selector, ctx)];
    } else {
      results = _querySelector(item, selector);
    }
    for (final spec in indexSpecs) {
      results = _applyIndexSpec(results, spec);
    }
    return results;
  }

  /// 裸属性名段：href/src/data-src 等（元素上确有该属性，
  /// 或 href/src 即使缺失也按属性处理，避免误当标签名）。
  bool _isAttrSegment(String selector, dynamic item) {
    if (!RegExp(r'^[a-zA-Z][\w-]*$').hasMatch(selector)) return false;
    if (selector == 'href' || selector == 'src') return true;
    final element = _asElement(item);
    if (element == null) return false;
    return element.attributes.containsKey(selector);
  }

  String _attrValue(dynamic item, String attr, _Ctx ctx) {
    final element = _asElement(item);
    if (element == null) return '';
    final value = element.attributes[attr] ?? '';
    if ((attr == 'href' || attr == 'src') && value.isNotEmpty) {
      return _resolveUrl(ctx.baseUrl, value);
    }
    return value;
  }

  static List<dynamic> _applyIndexSpec(List<dynamic> list, String spec) {
    if (list.isEmpty) return list;
    int normalize(int index) => index < 0 ? list.length + index : index;
    if (spec.startsWith('!')) {
      final excluded = <int>{};
      for (final part in spec.substring(1).split(',')) {
        final value = int.tryParse(part.trim());
        if (value != null) excluded.add(normalize(value));
      }
      return [
        for (var i = 0; i < list.length; i++)
          if (!excluded.contains(i)) list[i],
      ];
    }
    if (spec.contains(':')) {
      final bounds = spec.split(':');
      var start = int.tryParse(bounds[0].trim()) ?? 0;
      var end = bounds.length > 1 && bounds[1].trim().isNotEmpty
          ? int.tryParse(bounds[1].trim()) ?? list.length
          : list.length;
      start = normalize(start).clamp(0, list.length);
      end = normalize(end).clamp(0, list.length);
      if (end <= start) return const [];
      return list.sublist(start, end);
    }
    final out = <dynamic>[];
    for (final part in spec.split(',')) {
      final value = int.tryParse(part.trim());
      if (value == null) continue;
      final index = normalize(value);
      if (index >= 0 && index < list.length) out.add(list[index]);
    }
    return out;
  }

  /// 选择器翻译并查询：class.x / id.x / tag.x / text.x / 纯 CSS，
  /// 尾部 .数字 为下标（class.item.0）。
  List<dynamic> _querySelector(dynamic item, String rawSelector) {
    var selector = rawSelector.trim();
    int? trailingIndex;
    final indexMatch = RegExp(r'\.(-?\d+)$').firstMatch(selector);
    if (indexMatch != null &&
        (selector.startsWith('class.') ||
            selector.startsWith('tag.') ||
            selector.startsWith('.') ||
            selector.startsWith('#'))) {
      trailingIndex = int.parse(indexMatch.group(1)!);
      selector = selector.substring(0, indexMatch.start);
    }

    List<dom.Element> found;
    if (selector.startsWith('text.')) {
      final needle = selector.substring(5);
      found = _allElements(item)
          .where((element) => _ownText(element).contains(needle))
          .toList();
      // 只留最深层匹配，避免祖先元素一并命中。
      found = found
          .where((element) => !found.any(
                (other) =>
                    !identical(other, element) &&
                    _isDescendant(other, element),
              ))
          .toList();
    } else {
      final css = _toCss(selector);
      found = _queryCss(item, css, rawSelector);
    }
    if (trailingIndex != null) {
      return _applyIndexSpec(found, '$trailingIndex');
    }
    return found;
  }

  static String _toCss(String selector) {
    if (selector.startsWith('class.')) {
      final rest = selector.substring(6);
      return rest
          .split('.')
          .where((part) => part.isNotEmpty)
          .map((part) => '.$part')
          .join();
    }
    if (selector.startsWith('id.')) {
      return '#${selector.substring(3)}';
    }
    if (selector.startsWith('tag.')) {
      return selector.substring(4);
    }
    return selector;
  }

  List<dom.Element> _queryCss(dynamic item, String css, String raw) {
    final root = _asNode(item);
    if (root == null) return const [];
    try {
      return _queryCssInner(root, css.trim());
    } catch (e) {
      if (e is FormatException) rethrow;
      throw FormatException('选择器不支持：$raw');
    }
  }

  /// html 包不支持 JSoup 的 :has/:not/:contains 等伪类，手动拆解：
  /// 先用去掉伪类的基础选择器查，再按伪类条件过滤。
  /// 支持 .book_last dd:has(a[href^="/"]) 这类写法（可连写多个伪类）。
  List<dom.Element> _queryCssInner(dom.Node root, String css) {
    final pseudos = <(String, String)>[];
    var base = css;
    while (true) {
      final match = RegExp(r':(has|not|containsOwn|contains|matches)\(')
          .firstMatch(base);
      if (match == null) break;
      final open = match.end - 1;
      final close = _matchingParen(base, open);
      if (close < 0) throw FormatException('选择器不支持：$css');
      pseudos.add((match.group(1)!, base.substring(open + 1, close).trim()));
      base = (base.substring(0, match.start) + base.substring(close + 1))
          .trim();
    }
    // 逗号分组：每组分别查后合并去重（伪类已在组内处理时 base 含逗号
    // 的复杂情况少见，这里按组拆分再递归更稳）。
    if (pseudos.isEmpty && _topLevelComma(css) >= 0) {
      final seen = <dom.Element>{};
      final out = <dom.Element>[];
      for (final part in _splitSelectorGroups(css)) {
        for (final element in _queryCssInner(root, part)) {
          if (seen.add(element)) out.add(element);
        }
      }
      return out;
    }
    final effectiveBase = base.isEmpty ? '*' : base;
    var results = <dom.Element>[
      if (root is dom.Element && _selfMatches(root, effectiveBase)) root,
      ..._queryAll(root, effectiveBase),
    ];
    for (final (name, arg) in pseudos) {
      results = results
          .where((element) => _matchesPseudo(element, name, arg))
          .toList();
    }
    return results;
  }

  static int _matchingParen(String text, int open) {
    var depth = 0;
    String? quote;
    for (var i = open; i < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        if (char == quote) quote = null;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '(') {
        depth++;
      } else if (char == ')') {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  static int _topLevelComma(String text) {
    var depth = 0;
    String? quote;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        if (char == quote) quote = null;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '[' || char == '(') {
        depth++;
      } else if (char == ']' || char == ')') {
        if (depth > 0) depth--;
      } else if (char == ',' && depth == 0) {
        return i;
      }
    }
    return -1;
  }

  static List<String> _splitSelectorGroups(String text) {
    final parts = <String>[];
    var depth = 0;
    String? quote;
    var start = 0;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        if (char == quote) quote = null;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '[' || char == '(') {
        depth++;
      } else if (char == ']' || char == ')') {
        if (depth > 0) depth--;
      } else if (char == ',' && depth == 0) {
        parts.add(text.substring(start, i).trim());
        start = i + 1;
      }
    }
    parts.add(text.substring(start).trim());
    return parts.where((part) => part.isNotEmpty).toList();
  }

  bool _matchesPseudo(dom.Element element, String name, String arg) {
    switch (name) {
      case 'has':
        return _hasDescendant(element, arg);
      case 'not':
        // :not(简单选择器)：自身不匹配；含组合符时按后代不存在处理。
        if (RegExp(r'[\s>+~]').hasMatch(arg.trim())) {
          return !_hasDescendant(element, arg);
        }
        return !_selfMatches(element, arg.trim()) &&
            _queryCssInner(element, arg.trim())
                .where((found) => identical(found, element))
                .isEmpty;
      case 'contains':
        return element.text.contains(_unquote(arg));
      case 'containsOwn':
        return _ownText(element).contains(_unquote(arg));
      case 'matches':
        try {
          return RegExp(_unquote(arg)).hasMatch(element.text);
        } catch (_) {
          return false;
        }
      default:
        return true;
    }
  }

  /// :has(相对选择器)：> 子元素 / + 相邻兄弟 / ~ 后续兄弟 / 默认后代。
  bool _hasDescendant(dom.Element element, String arg) {
    var selector = arg.trim();
    if (selector.isEmpty) return false;
    if (selector.startsWith('>')) {
      selector = selector.substring(1).trim();
      return element.children.any(
        (child) =>
            _selfMatches(child, selector) ||
            _queryCssInner(child, selector)
                .any((found) => identical(found, child)),
      );
    }
    if (selector.startsWith('+') || selector.startsWith('~')) {
      final adjacent = selector.startsWith('+');
      selector = selector.substring(1).trim();
      final parent = element.parent;
      if (parent == null) return false;
      final siblings = parent.children;
      final index = siblings.indexOf(element);
      if (index < 0) return false;
      final candidates = adjacent
          ? siblings.skip(index + 1).take(1)
          : siblings.skip(index + 1);
      return candidates.any((sibling) => _selfMatches(sibling, selector));
    }
    return _queryCssInner(element, selector)
        .any((found) => !identical(found, element));
  }

  static String _unquote(String text) {
    final trimmed = text.trim();
    if (trimmed.length >= 2 &&
        ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
            (trimmed.startsWith("'") && trimmed.endsWith("'")))) {
      return trimmed.substring(1, trimmed.length - 1);
    }
    return trimmed;
  }

  static bool _selfMatches(dom.Element element, String css) {
    final selector = css.trim();
    if (selector.isEmpty || selector == '*') return selector == '*';
    // 复合简单选择器：tag.cls#id[attr][attr^="v"]...（无组合符）
    if (RegExp(r'[\s>+~]').hasMatch(selector)) return false;
    var rest = selector;
    final tagMatch = RegExp(r'^[a-zA-Z][\w-]*').firstMatch(rest);
    if (tagMatch != null) {
      if ((element.localName ?? '').toLowerCase() !=
          tagMatch.group(0)!.toLowerCase()) {
        return false;
      }
      rest = rest.substring(tagMatch.end);
    }
    while (rest.isNotEmpty) {
      if (rest.startsWith('.')) {
        final match = RegExp(r'^\.([\w-]+)').firstMatch(rest);
        if (match == null) return false;
        if (!element.classes.contains(match.group(1))) return false;
        rest = rest.substring(match.end);
      } else if (rest.startsWith('#')) {
        final match = RegExp(r'^#([\w-]+)').firstMatch(rest);
        if (match == null) return false;
        if (element.id != match.group(1)) return false;
        rest = rest.substring(match.end);
      } else if (rest.startsWith('[')) {
        final close = rest.indexOf(']');
        if (close < 0) return false;
        if (!_attrMatches(element, rest.substring(1, close).trim())) {
          return false;
        }
        rest = rest.substring(close + 1);
      } else if (rest.startsWith(':')) {
        // 伪类已在 _queryCssInner 拆解，这里遇到说明无法自判。
        return false;
      } else {
        return false;
      }
    }
    return true;
  }

  static bool _attrMatches(dom.Element element, String spec) {
    final match = RegExp(
      r'''^([\w-]+)\s*(?:([~|^$*]?=)\s*(?:"([^"]*)"|'([^']*)'|([^\]]+)))?$''',
    ).firstMatch(spec);
    if (match == null) return false;
    final actual = element.attributes[match.group(1)];
    if (actual == null) return false;
    final op = match.group(2);
    if (op == null) return true;
    final expected =
        (match.group(3) ?? match.group(4) ?? match.group(5) ?? '').trim();
    return switch (op) {
      '=' => actual == expected,
      '^=' => actual.startsWith(expected),
      r'$=' => actual.endsWith(expected),
      '*=' => actual.contains(expected),
      '~=' => actual.split(RegExp(r'\s+')).contains(expected),
      '|=' => actual == expected || actual.startsWith('$expected-'),
      _ => false,
    };
  }

  static bool _isDescendant(dom.Element node, dom.Element ancestor) {
    var current = node.parent;
    while (current != null) {
      if (identical(current, ancestor)) return true;
      current = current.parent;
    }
    return false;
  }

  List<dom.Element> _allElements(dynamic item) {
    final root = _asNode(item);
    if (root == null) return const [];
    return _queryAll(root, '*');
  }

  static List<dom.Element> _queryAll(dom.Node root, String css) {
    if (root is dom.Element) return root.querySelectorAll(css);
    if (root is dom.Document) return root.querySelectorAll(css);
    return const [];
  }

  /// 内容归一为 DOM 节点：Element/Document 原样，
  /// 字符串按 HTML 解析（JSON 字符串不走这里）。
  dom.Node? _asNode(dynamic item) {
    if (item is dom.Document) return item;
    if (item is dom.Element) return item;
    if (item is String) {
      if (item.trim().isEmpty) return null;
      return html_parser.parse(item);
    }
    return null;
  }

  dom.Element? _asElement(dynamic item) {
    if (item is dom.Element) return item;
    if (item is dom.Document) return item.body ?? item.documentElement;
    if (item is String && item.contains('<')) {
      final doc = html_parser.parse(item);
      return doc.body;
    }
    return null;
  }

  String _elementText(dynamic item) {
    if (item is String) return htmlToText(item);
    final element = _asElement(item);
    if (element == null) return _itemToString(item, _dummyCtx);
    return element.text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  String _ownText(dynamic item) {
    final element = _asElement(item);
    if (element == null) return '';
    final buffer = StringBuffer();
    for (final node in element.nodes) {
      if (node is dom.Text) buffer.write(node.data);
    }
    return buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  String _innerHtml(dynamic item) {
    final element = _asElement(item);
    if (element == null) return item is String ? item : '';
    return element.innerHtml;
  }

  static final _Ctx _dummyCtx = _Ctx(
    source: const BookSource(id: '', name: '', url: ''),
  );

  // ================= JSONPath =================

  /// $.a.b[0].c / $..name / [*] / ['key'] / [-1] /
  /// [?(@.x=='y')] 简单过滤。
  List<dynamic> _evalJsonPath(String path, dynamic content) {
    dynamic root = content;
    if (root is String) {
      root = _looseJson(root);
      if (root == null) return const [];
    }
    var text = path.trim();
    if (text == r'$') return [root];
    if (!text.startsWith(r'$')) text = '\$.$text';
    var current = <dynamic>[root];
    var i = 1;
    while (i < text.length) {
      if (current.isEmpty) break;
      if (text.startsWith('..', i)) {
        i += 2;
        if (i < text.length && text[i] == '*') {
          i++;
          current = [
            for (final node in current) ..._descendantValues(node),
          ];
          continue;
        }
        final name = _readPathName(text, i);
        i += name.length;
        current = [
          for (final node in current) ..._recursiveFind(node, name),
        ];
      } else if (text[i] == '.') {
        i++;
        if (i < text.length && text[i] == '*') {
          i++;
          current = [
            for (final node in current) ..._childValues(node),
          ];
          continue;
        }
        final name = _readPathName(text, i);
        if (name.isEmpty) break;
        i += name.length;
        // Jayway 不定路径语义：当前节点是数组时逐元素取字段
        // （$.data.chapters.name 这类写法）。
        current = [
          for (final node in current)
            if (node is Map && node[name] != null)
              node[name]
            else if (node is List)
              for (final element in node)
                if (element is Map && element[name] != null) element[name],
        ];
      } else if (text[i] == '[') {
        final close = _matchingBracket(text, i);
        if (close < 0) break;
        final inner = text.substring(i + 1, close).trim();
        i = close + 1;
        current = _applyJsonBracket(current, inner);
      } else {
        break;
      }
    }
    return current;
  }

  static String _readPathName(String text, int start) {
    var i = start;
    while (i < text.length && RegExp(r'[\w$-]').hasMatch(text[i])) {
      i++;
    }
    return text.substring(start, i);
  }

  static int _matchingBracket(String text, int open) {
    var depth = 0;
    String? quote;
    for (var i = open; i < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        if (char == quote) quote = null;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '[') {
        depth++;
      } else if (char == ']') {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  List<dynamic> _applyJsonBracket(List<dynamic> current, String inner) {
    if (inner == '*') {
      return [for (final node in current) ..._childValues(node)];
    }
    final quoted = RegExp(r'''^["'](.*)["']$''').firstMatch(inner);
    if (quoted != null) {
      final name = quoted.group(1)!;
      return [
        for (final node in current)
          if (node is Map && node[name] != null)
            node[name]
          else if (node is List)
            for (final element in node)
              if (element is Map && element[name] != null) element[name],
      ];
    }
    if (inner.startsWith('?(') && inner.endsWith(')')) {
      final condition = inner.substring(2, inner.length - 1).trim();
      final match = RegExp(
        r'''^@\.([\w$-]+)\s*(==|!=|contains)\s*["']?([^"']*)["']?$''',
      ).firstMatch(condition);
      if (match == null) return const [];
      final field = match.group(1)!;
      final op = match.group(2)!;
      final expected = match.group(3)!;
      final out = <dynamic>[];
      for (final node in current) {
        final candidates = node is List ? node : [node];
        for (final candidate in candidates) {
          if (candidate is! Map) continue;
          final actual = '${candidate[field] ?? ''}';
          final ok = switch (op) {
            '==' => actual == expected,
            '!=' => actual != expected,
            _ => actual.contains(expected),
          };
          if (ok) out.add(candidate);
        }
      }
      return out;
    }
    // 下标/切片/多选。
    final out = <dynamic>[];
    for (final node in current) {
      if (node is List) {
        out.addAll(_applyIndexSpec(node, inner));
      } else if (inner == '0') {
        out.add(node);
      }
    }
    return out;
  }

  static List<dynamic> _childValues(dynamic node) {
    if (node is Map) return node.values.toList();
    if (node is List) return List<dynamic>.from(node);
    return const [];
  }

  static List<dynamic> _descendantValues(dynamic node) {
    final out = <dynamic>[];
    void walk(dynamic value) {
      for (final child in _childValues(value)) {
        out.add(child);
        walk(child);
      }
    }

    walk(node);
    return out;
  }

  static List<dynamic> _recursiveFind(dynamic node, String name) {
    final out = <dynamic>[];
    void walk(dynamic value) {
      if (value is Map) {
        if (value[name] != null) out.add(value[name]);
        for (final child in value.values) {
          walk(child);
        }
      } else if (value is List) {
        for (final child in value) {
          walk(child);
        }
      }
    }

    walk(node);
    return out;
  }

  // ================= XPath（基础子集） =================

  /// //tag[@attr='v']/text()、//tag[contains(@class,'x')]、
  /// /html/body/div[1]/a/@href、.//tag、//tag[contains(text(),'x')]。
  List<dynamic> _evalXPath(String path, dynamic content, _Ctx ctx) {
    final root = _asNode(content);
    if (root == null) return const [];
    var text = path.trim();
    var descendantFirst = false;
    if (text.startsWith('.//')) {
      descendantFirst = true;
      text = text.substring(3);
    } else if (text.startsWith('//')) {
      descendantFirst = true;
      text = text.substring(2);
    } else if (text.startsWith('/')) {
      text = text.substring(1);
    } else if (text.startsWith('./')) {
      text = text.substring(2);
    }
    final steps = _splitXPathSteps(text);
    var current = <dom.Element>[
      if (root is dom.Element) root,
      if (root is dom.Document && root.documentElement != null)
        root.documentElement!,
    ];
    var descendant = descendantFirst;
    for (var s = 0; s < steps.length; s++) {
      final step = steps[s];
      if (step.isEmpty) {
        descendant = true;
        continue;
      }
      final isLast = s == steps.length - 1;
      if (isLast && (step == 'text()' || step == 'node()')) {
        return [for (final element in current) _elementText(element)];
      }
      if (isLast && step.startsWith('@')) {
        final attr = step.substring(1);
        return [for (final element in current) _attrValue(element, attr, ctx)];
      }
      // tag[predicate][predicate]
      final bracket = step.indexOf('[');
      final tag = (bracket < 0 ? step : step.substring(0, bracket)).trim();
      final predicates = <String>[];
      var rest = bracket < 0 ? '' : step.substring(bracket);
      while (rest.startsWith('[')) {
        final close = _matchingBracket(rest, 0);
        if (close < 0) break;
        predicates.add(rest.substring(1, close).trim());
        rest = rest.substring(close + 1);
      }
      var matched = <dom.Element>[];
      for (final element in current) {
        final pool = descendant
            ? element.querySelectorAll('*')
            : element.children;
        for (final candidate in pool) {
          if (tag == '*' ||
              (candidate.localName ?? '').toLowerCase() ==
                  tag.toLowerCase()) {
            matched.add(candidate);
          }
        }
        // 后代模式下自身也可能匹配（//div 从根 div 开始时）。
        if (descendant &&
            (tag == '*' ||
                (element.localName ?? '').toLowerCase() ==
                    tag.toLowerCase())) {
          if (!matched.contains(element)) matched.insert(0, element);
        }
      }
      for (final predicate in predicates) {
        matched = _applyXPathPredicate(matched, predicate);
      }
      current = matched;
      descendant = false;
      if (current.isEmpty) break;
    }
    return current;
  }

  static List<String> _splitXPathSteps(String text) {
    final steps = <String>[];
    var depth = 0;
    String? quote;
    var start = 0;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        if (char == quote) quote = null;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '[') {
        depth++;
      } else if (char == ']') {
        if (depth > 0) depth--;
      } else if (char == '/' && depth == 0) {
        steps.add(text.substring(start, i));
        start = i + 1;
      }
    }
    steps.add(text.substring(start));
    return steps;
  }

  List<dom.Element> _applyXPathPredicate(
    List<dom.Element> elements,
    String predicate,
  ) {
    final attrEquals = RegExp(
      r'''^@([\w-]+)\s*=\s*["']([^"']*)["']$''',
    ).firstMatch(predicate);
    if (attrEquals != null) {
      return elements
          .where((e) => e.attributes[attrEquals.group(1)] ==
              attrEquals.group(2))
          .toList();
    }
    final contains = RegExp(
      r'''^contains\(\s*@([\w-]+)\s*,\s*["']([^"']*)["']\s*\)$''',
    ).firstMatch(predicate);
    if (contains != null) {
      return elements
          .where((e) => (e.attributes[contains.group(1)] ?? '')
              .contains(contains.group(2)!))
          .toList();
    }
    final containsText = RegExp(
      r'''^contains\(\s*(?:text\(\)|\.)\s*,\s*["']([^"']*)["']\s*\)$''',
    ).firstMatch(predicate);
    if (containsText != null) {
      return elements
          .where((e) => e.text.contains(containsText.group(1)!))
          .toList();
    }
    if (predicate == 'last()') {
      return elements.isEmpty ? elements : [elements.last];
    }
    final position = int.tryParse(predicate);
    if (position != null) {
      // 简化：按当前结果集位置取（非严格的同父第 n 个）。
      final index = position < 0 ? elements.length + position : position - 1;
      return index >= 0 && index < elements.length
          ? [elements[index]]
          : const [];
    }
    final attrExists = RegExp(r'^@([\w-]+)$').firstMatch(predicate);
    if (attrExists != null) {
      return elements
          .where((e) => e.attributes.containsKey(attrExists.group(1)))
          .toList();
    }
    return elements;
  }

  // ================= JS 执行 =================

  Future<String> _runJsAsync(String code, dynamic input, _Ctx ctx) async {
    for (var round = 0; round < 10; round++) {
      try {
        final output = _runJs(code, input, ctx);
        _applyPuts(ctx);
        return output is List
            ? output.map((v) => '$v').join('\n')
            : '${output ?? ''}';
      } on _JsNeed catch (need) {
        await _fulfill(need, ctx);
      }
    }
    throw const FormatException('JS 异步数据轮次过多');
  }

  /// 同步执行一段 JS（jsLib 先行）。缺异步数据时抛 [_JsNeed]。
  ///
  /// Legado 语义（AnalyzeRule + Rhino eval）：规则 JS 是**语句脚本**，
  /// 不是表达式——`var x = ...; result = x;`、`if (...) {...}`、
  /// 多语句、函数声明都合法；脚本完成值（最后一条表达式的值）非
  /// undefined 时用它，否则用 result 变量（入参即 result，脚本可
  /// 改写）。顶层 `return` 是少数源的写法，eval 不接受，退到
  /// 函数体形式。两种形式都失败时报与脚本形态相符的那个错误，
  /// 不拿表达式形式的 'var' 语法错掩盖真实错误。
  dynamic _runJs(String code, dynamic input, _Ctx ctx) {
    var trimmed = code.trim();
    if (trimmed.startsWith('\uFEFF')) trimmed = trimmed.substring(1).trim();
    if (trimmed.isEmpty) return input;
    if (trimmed.contains('Packages.') ||
        trimmed.contains('JavaImporter') ||
        trimmed.contains('importPackage') ||
        trimmed.contains('importClass') ||
        trimmed.contains('Java.type')) {
      throw const FormatException(
        '该书源 JS 使用了 Packages/Java 互操作，暂不支持',
      );
    }
    final hasTopReturn = RegExp(
      r'(^|[;\n}])\s*return\b',
    ).hasMatch(trimmed);
    final forms = hasTopReturn
        ? const ['function', 'eval']
        : const ['eval', 'function'];
    Object? firstError;
    for (final form in forms) {
      try {
        return _runJsOnce(trimmed, input, ctx, form);
      } on _JsNeed {
        rethrow;
      } catch (e) {
        firstError ??= e;
      }
    }
    final firstLine = trimmed.split('\n').first.trim();
    final hint = firstLine.length > 60
        ? '${firstLine.substring(0, 60)}…'
        : firstLine;
    throw FormatException('JS 执行失败：$firstError（脚本首行：$hint）');
  }

  dynamic _runJsOnce(String code, dynamic input, _Ctx ctx, String form) {
    final runtime = getJavascriptRuntime();
    try {
      // shim + jsLib + 规则脚本同一脚本执行：jsLib 里 let/const/
      // function 声明与规则同作用域（分开 evaluate 时词法声明
      // 不跨脚本，规则引用 jsLib 函数会 ReferenceError）。
      final jsLib = ctx.source.jsLib.trim();
      final wrapped = form == 'eval'
          ? 'var __completion = eval(${jsonEncode(code)});\n'
              'var __out = __completion === undefined ? result : __completion;\n'
          : 'var __out = (function(){\n$code\n})();\n'
              'if (__out === undefined) __out = result;\n';
      final script = '${_jsShim(input, ctx)}\n;\n'
          '${jsLib.isEmpty ? '' : '$jsLib\n;\n'}'
          '$wrapped'
          'JSON.stringify({out: __out === undefined ? null : __out, '
          'puts: __puts, need: __needInfo});';
      final result = runtime.evaluate(script);
      _pumpJs(runtime);
      if (result.isError) {
        final need = _readJsNeed(runtime);
        if (need != null) throw need;
        throw FormatException('${result.stringResult}');
      }
      final decoded = _looseJson(result.stringResult);
      if (decoded is! Map) return result.stringResult;
      final need = decoded['need'];
      if (need is Map) {
        throw _JsNeed('${need['kind']}', '${need['payload']}');
      }
      final puts = decoded['puts'];
      if (puts is Map) {
        puts.forEach((key, value) {
          ctx.pendingPuts['$key'] = '${value ?? ''}';
        });
      }
      return decoded['out'];
    } finally {
      try {
        runtime.dispose();
      } catch (_) {}
    }
  }

  _JsNeed? _readJsNeed(JavascriptRuntime runtime) {
    try {
      final result = runtime.evaluate('JSON.stringify(__needInfo)');
      final decoded = _looseJson(result.stringResult);
      if (decoded is Map) {
        return _JsNeed('${decoded['kind']}', '${decoded['payload']}');
      }
    } catch (_) {}
    return null;
  }

  static void _pumpJs(JavascriptRuntime runtime) {
    try {
      for (var i = 0; i < 100; i++) {
        if (runtime.executePendingJob() <= 0) break;
      }
    } catch (_) {}
  }

  String _jsShim(dynamic input, _Ctx ctx) {
    final vars = <String, String>{
      ...store.sourceVarsOf(ctx.source.id),
      ...ctx.vars,
    };
    String json(Object? value) => jsonEncode(value);
    return _jsShimTemplate
        .replaceAll('__VARS_JSON__', json(vars))
        .replaceAll('__AJAX_JSON__', json(ctx.ajaxCache))
        .replaceAll('__MD5_JSON__', json(ctx.md5Cache))
        .replaceAll('__GETSTRING_JSON__', json(ctx.getStringCache))
        .replaceAll('__RESULT_JSON__', json(input))
        .replaceAll('__BASEURL_JSON__', json(ctx.baseUrl))
        .replaceAll('__KEY_JSON__', json(ctx.key))
        .replaceAll('__PAGE__', '${ctx.page}')
        .replaceAll('__BOOK_JSON__', json(ctx.bookMap))
        .replaceAll('__CHAPTER_JSON__', json(ctx.chapterMap))
        .replaceAll('__TITLE_JSON__', json(ctx.title))
        .replaceAll('__SRCNAME_JSON__', json(ctx.source.name))
        .replaceAll('__SRCURL_JSON__', json(ctx.source.url))
        .replaceAll(
          '__COOKIE_JSON__',
          json(store.getCookie(ctx.source.id)),
        );
  }

  static const String _jsShimTemplate = r'''
var __puts = {};
var __needInfo = null;
var __vars = __VARS_JSON__;
var __ajaxCache = __AJAX_JSON__;
var __md5Cache = __MD5_JSON__;
var __getStringCache = __GETSTRING_JSON__;
var result = __RESULT_JSON__;
var baseUrl = __BASEURL_JSON__;
var key = __KEY_JSON__;
var page = __PAGE__;
var book = __BOOK_JSON__;
var chapter = __CHAPTER_JSON__;
var title = __TITLE_JSON__;
function __need(kind, payload) {
  if (!__needInfo) __needInfo = {kind: kind, payload: String(payload)};
  return '';
}
var source = {
  name: __SRCNAME_JSON__,
  bookSourceName: __SRCNAME_JSON__,
  bookSourceUrl: __SRCURL_JSON__,
  key: __SRCURL_JSON__,
  getVariable: function() {
    return __puts['variable'] != null ? __puts['variable']
      : (__vars['variable'] || '');
  },
  putVariable: function(v) {
    __puts['variable'] = String(v == null ? '' : v);
    return v;
  },
  get: function(k) {
    k = String(k);
    if (__puts[k] != null) return __puts[k];
    var v = __vars[k];
    return v == null ? '' : v;
  },
  put: function(k, v) {
    __puts[String(k)] = String(v == null ? '' : v);
    return v;
  },
  getKey: function() { return __SRCURL_JSON__; },
  getTag: function() { return __SRCNAME_JSON__; },
  getLoginInfo: function() {
    return __puts['__loginInfo'] != null ? __puts['__loginInfo']
      : (__vars['__loginInfo'] || '');
  },
  putLoginInfo: function(v) {
    __puts['__loginInfo'] = String(v == null ? '' : v);
    return true;
  },
  removeLoginInfo: function() { __puts['__loginInfo'] = ''; },
  getLoginHeaderMap: function() {
    try { return JSON.parse(__vars['__loginHeader'] || '{}'); }
    catch (e) { return {}; }
  },
  putLoginHeader: function(v) {
    __puts['__loginHeader'] =
      typeof v === 'string' ? v : JSON.stringify(v || {});
  },
  removeLoginHeader: function() { __puts['__loginHeader'] = ''; },
  login: function() { throw new Error('不支持登录表单自动化（loginUrl）'); }
};
var cookie = {
  getCookie: function(url) { return __COOKIE_JSON__; },
  setCookie: function(url, c) { __puts['__cookie'] = String(c || ''); },
  removeCookie: function(url) { __puts['__cookie'] = ''; }
};
var __B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function __utf8Bytes(s) {
  var e = encodeURIComponent(String(s));
  var out = [];
  for (var i = 0; i < e.length; i++) {
    if (e[i] === '%') {
      out.push(parseInt(e.substr(i + 1, 2), 16));
      i += 2;
    } else {
      out.push(e.charCodeAt(i));
    }
  }
  return out;
}
function __b64enc(s) {
  var b = __utf8Bytes(s);
  var out = '';
  for (var i = 0; i < b.length; i += 3) {
    var n = b.length - i;
    var v = (b[i] << 16) | ((n > 1 ? b[i + 1] : 0) << 8) | (n > 2 ? b[i + 2] : 0);
    out += __B64[(v >> 18) & 63] + __B64[(v >> 12) & 63] +
      (n > 1 ? __B64[(v >> 6) & 63] : '=') +
      (n > 2 ? __B64[v & 63] : '=');
  }
  return out;
}
function __b64dec(s) {
  s = String(s).replace(/[^A-Za-z0-9+/=]/g, '');
  var bytes = [];
  for (var i = 0; i < s.length; i += 4) {
    var v = 0;
    var pad = 0;
    for (var j = 0; j < 4; j++) {
      var c = s[i + j];
      if (c === '=' || c == null) { pad++; v = v << 6; }
      else { v = (v << 6) | __B64.indexOf(c); }
    }
    bytes.push((v >> 16) & 255);
    if (pad < 2) bytes.push((v >> 8) & 255);
    if (pad < 1) bytes.push(v & 255);
  }
  var e = '';
  for (var k = 0; k < bytes.length; k++) {
    var h = bytes[k].toString(16);
    e += '%' + (h.length < 2 ? '0' : '') + h;
  }
  try { return decodeURIComponent(e); } catch (err) { return e; }
}
var java = {
  ajax: function(url) {
    url = String(url);
    if (Object.prototype.hasOwnProperty.call(__ajaxCache, url)) {
      return __ajaxCache[url];
    }
    return __need('AJAX', url);
  },
  get: function(url, headers) {
    var body = java.ajax(String(url));
    return {
      body: function() { return body; },
      headers: function() { return {}; },
      code: function() { return 200; },
      message: function() { return 'OK'; }
    };
  },
  post: function(url, body, headers) {
    url = String(url);
    body = String(body == null ? '' : body);
    var cacheKey = 'POST:' + url + '\n' + body;
    if (Object.prototype.hasOwnProperty.call(__ajaxCache, cacheKey)) {
      var text = __ajaxCache[cacheKey];
      return {
        body: function() { return text; },
        headers: function() { return {}; },
        code: function() { return 200; },
        message: function() { return 'OK'; }
      };
    }
    __need('POST', JSON.stringify({url: url, body: body}));
    return {
      body: function() { return ''; },
      headers: function() { return {}; },
      code: function() { return 0; },
      message: function() { return ''; }
    };
  },
  getCookie: function(url) { return __COOKIE_JSON__; },
  md5Encode: function(s) {
    s = String(s);
    if (Object.prototype.hasOwnProperty.call(__md5Cache, s)) {
      return __md5Cache[s];
    }
    return __need('MD5', s);
  },
  base64Encode: function(s) { return __b64enc(s); },
  base64Decode: function(s) { return __b64dec(s); },
  hexEncode: function(s) {
    var b = __utf8Bytes(s);
    var out = '';
    for (var i = 0; i < b.length; i++) {
      var h = b[i].toString(16);
      out += (h.length < 2 ? '0' : '') + h;
    }
    return out;
  },
  getString: function(rule) {
    rule = String(rule);
    if (Object.prototype.hasOwnProperty.call(__getStringCache, rule)) {
      return __getStringCache[rule];
    }
    return __need('GETSTRING', rule);
  },
  toast: function() {},
  longToast: function() {},
  log: function() {},
  randomUUID: function() {
    return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, function(c) {
      var r = Math.random() * 16 | 0;
      var v = c === 'x' ? r : (r & 0x3 | 0x8);
      return v.toString(16);
    });
  },
  timeFormat: function(t) { return String(t); },
  encodeURI: function(s) { return encodeURIComponent(String(s)); },
  webView: function() { throw new Error('不支持 webView 规则'); },
  webViewGetSource: function() { throw new Error('不支持 webView 规则'); },
  webViewGetOverrideUrl: function() {
    throw new Error('不支持 webView 规则');
  },
  startBrowser: function() { throw new Error('不支持 startBrowser'); },
  startBrowserAwait: function() {
    throw new Error('不支持 startBrowserAwait');
  },
  openUrl: function() {},
  sleep: function() {},
  getStringList: function(rule) {
    var v = java.getString(rule);
    return v ? [v] : [];
  },
  getElements: function(rule) { return []; },
  setContent: function(content) { result = content; },
  refreshTocUrl: function() {},
  reGetBook: function() {},
  refreshBookInfo: function() {},
  md5Encode16: function(s) {
    var h = java.md5Encode(s);
    return h ? h.substring(8, 24) : h;
  },
  digestHex: function(data, algo) {
    var payload = JSON.stringify({algo: String(algo || 'SHA-256'),
      data: String(data == null ? '' : data)});
    var cacheKey = 'DIGEST:' + payload;
    if (Object.prototype.hasOwnProperty.call(__md5Cache, cacheKey)) {
      return __md5Cache[cacheKey];
    }
    return __need('DIGEST', payload);
  },
  HMacHex: function(data, key, algo) {
    var payload = JSON.stringify({algo: String(algo || 'HmacSHA256'),
      data: String(data == null ? '' : data),
      key: String(key == null ? '' : key)});
    var cacheKey = 'DIGEST:' + payload;
    if (Object.prototype.hasOwnProperty.call(__md5Cache, cacheKey)) {
      return __md5Cache[cacheKey];
    }
    return __need('DIGEST', payload);
  },
  HMacBase64: function(data, key, algo) {
    var hex = java.HMacHex(data, key, algo);
    return hex ? __bytesToB64(__hexToBytes(hex)) : hex;
  },
  aesBase64DecodeToString: function(data, key, transformation, iv) {
    return __symCrypto(transformation, key, iv).decryptStr(data);
  },
  aesDecodeToString: function(data, key, transformation, iv) {
    var bytes = Array.isArray(data) ? __toBytes(data) : __hexToBytes(data);
    return __bytesToStr(__aesCrypt(bytes, __toBytes(key),
      iv == null ? null : __toBytes(iv), transformation, true));
  },
  createSymmetricCrypto: function(transformation, key, iv) {
    return __symCrypto(transformation, key, iv);
  },
  hexDecodeToString: function(s) { return __bytesToStr(__hexToBytes(s)); },
  strToBytes: function(s) { return __utf8Bytes(s); },
  bytesToStr: function(bytes) { return __bytesToStr(__toBytes(bytes)); },
  base64EncodeToString: function(s) { return __b64enc(s); },
  timeFormatUTC: function(t) { return String(t); },
  htmlFormat: function(s) {
    return String(s == null ? '' : s)
      .replace(/<br\s*\/?>/gi, '\n')
      .replace(/<[^>]+>/g, '');
  },
  toNumChapter: function(s) {
    var m = String(s == null ? '' : s).match(/\d+/);
    return m ? parseInt(m[0], 10) : 0;
  },
  getWebViewUA: function() {
    return 'Mozilla/5.0 (Linux; Android 13; Pixel 7) ' +
      'AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/120.0.0.0 Mobile Safari/537.36';
  },
  androidId: function() { return 'cangshu'; },
  deviceID: function() { return 'cangshu'; },
  getCookie: function(url) { return __COOKIE_JSON__; },
  removeCookie: function(url) { __puts['__cookie'] = ''; }
};
// AES (FIPS-197) 纯 JS 实现：Legado java.aes* / createSymmetricCrypto 用。
var __aesSbox = null, __aesInvSbox = null;
function __aesInit() {
  if (__aesSbox) return;
  var p = 1, q = 1, sbox = new Array(256), inv = new Array(256);
  do {
    p = p ^ ((p << 1) & 255) ^ ((p & 128) ? 27 : 0);
    q ^= (q << 1) & 255; q ^= (q << 2) & 255; q ^= (q << 4) & 255;
    q &= 255;
    if (q & 128) q ^= 9;
    q &= 255;
    var x = q, s = q;
    for (var i = 0; i < 4; i++) { x = ((x << 1) | (x >> 7)) & 255; s ^= x; }
    s = (s ^ 99) & 255;
    sbox[p] = s; inv[s] = p;
  } while (p !== 1);
  sbox[0] = 99; inv[99] = 0;
  __aesSbox = sbox; __aesInvSbox = inv;
}
function __aesKeyExpand(key) {
  __aesInit();
  var Nk = key.length / 4, Nr = Nk + 6, w = key.slice(), rcon = 1;
  for (var i = Nk; i < 4 * (Nr + 1); i++) {
    var t = w.slice((i - 1) * 4, i * 4);
    if (i % Nk === 0) {
      t = [__aesSbox[t[1]] ^ rcon, __aesSbox[t[2]], __aesSbox[t[3]], __aesSbox[t[0]]];
      rcon = ((rcon << 1) ^ ((rcon & 128) ? 27 : 0)) & 255;
    } else if (Nk > 6 && i % Nk === 4) {
      t = [__aesSbox[t[0]], __aesSbox[t[1]], __aesSbox[t[2]], __aesSbox[t[3]]];
    }
    for (var j = 0; j < 4; j++) w.push(w[(i - Nk) * 4 + j] ^ t[j]);
  }
  return { w: w, Nr: Nr };
}
function __xtime(a) { return ((a << 1) ^ ((a & 128) ? 27 : 0)) & 255; }
function __gmul(a, b) {
  var r = 0;
  while (b) { if (b & 1) r ^= a; a = __xtime(a); b >>= 1; }
  return r;
}
function __aesBlock(block, expanded, decrypt) {
  var w = expanded.w, Nr = expanded.Nr, s = block.slice(), round, i, r, c, t;
  function addKey(rd) { for (i = 0; i < 16; i++) s[i] ^= w[rd * 16 + i]; }
  function sub(inv) {
    var box = inv ? __aesInvSbox : __aesSbox;
    for (i = 0; i < 16; i++) s[i] = box[s[i]];
  }
  function shift(inv) {
    var o = s.slice();
    for (r = 1; r < 4; r++) for (c = 0; c < 4; c++) {
      var src = inv ? (c - r + 4) % 4 : (c + r) % 4;
      s[c * 4 + r] = o[src * 4 + r];
    }
  }
  function mix(inv) {
    for (c = 0; c < 4; c++) {
      var a = s.slice(c * 4, c * 4 + 4);
      if (!inv) {
        s[c*4]   = __gmul(a[0],2) ^ __gmul(a[1],3) ^ a[2] ^ a[3];
        s[c*4+1] = a[0] ^ __gmul(a[1],2) ^ __gmul(a[2],3) ^ a[3];
        s[c*4+2] = a[0] ^ a[1] ^ __gmul(a[2],2) ^ __gmul(a[3],3);
        s[c*4+3] = __gmul(a[0],3) ^ a[1] ^ a[2] ^ __gmul(a[3],2);
      } else {
        s[c*4]   = __gmul(a[0],14) ^ __gmul(a[1],11) ^ __gmul(a[2],13) ^ __gmul(a[3],9);
        s[c*4+1] = __gmul(a[0],9) ^ __gmul(a[1],14) ^ __gmul(a[2],11) ^ __gmul(a[3],13);
        s[c*4+2] = __gmul(a[0],13) ^ __gmul(a[1],9) ^ __gmul(a[2],14) ^ __gmul(a[3],11);
        s[c*4+3] = __gmul(a[0],11) ^ __gmul(a[1],13) ^ __gmul(a[2],9) ^ __gmul(a[3],14);
      }
    }
  }
  if (!decrypt) {
    addKey(0);
    for (round = 1; round < Nr; round++) { sub(false); shift(false); mix(false); addKey(round); }
    sub(false); shift(false); addKey(Nr);
  } else {
    addKey(Nr);
    for (round = Nr - 1; round >= 1; round--) { sub(true); shift(true); addKey(round); mix(true); }
    sub(true); shift(true); addKey(0);
  }
  return s;
}
function __toBytes(v) {
  if (v == null) return [];
  if (Array.isArray(v)) return v.map(function (x) { return x & 255; });
  return __utf8Bytes(String(v));
}
function __bytesToStr(bytes) {
  var e = '';
  for (var i = 0; i < bytes.length; i++) {
    var h = (bytes[i] & 255).toString(16);
    e += '%' + (h.length < 2 ? '0' : '') + h;
  }
  try { return decodeURIComponent(e); } catch (err) { return e; }
}
function __b64ToBytes(s) {
  s = String(s).replace(/[^A-Za-z0-9+/=]/g, '');
  var out = [];
  for (var i = 0; i < s.length; i += 4) {
    var v = 0, pad = 0;
    for (var j = 0; j < 4; j++) {
      var ch = s[i + j];
      if (ch === '=' || ch == null) { pad++; v <<= 6; }
      else v = (v << 6) | __B64.indexOf(ch);
    }
    out.push((v >> 16) & 255);
    if (pad < 2) out.push((v >> 8) & 255);
    if (pad < 1) out.push(v & 255);
  }
  return out;
}
function __bytesToB64(bytes) {
  var out = '';
  for (var i = 0; i < bytes.length; i += 3) {
    var n = bytes.length - i;
    var v = (bytes[i] << 16) | ((n > 1 ? bytes[i + 1] : 0) << 8) | (n > 2 ? bytes[i + 2] : 0);
    out += __B64[(v >> 18) & 63] + __B64[(v >> 12) & 63] +
      (n > 1 ? __B64[(v >> 6) & 63] : '=') + (n > 2 ? __B64[v & 63] : '=');
  }
  return out;
}
function __hexToBytes(s) {
  s = String(s).replace(/[^0-9a-fA-F]/g, '');
  var out = [];
  for (var i = 0; i + 1 < s.length; i += 2) out.push(parseInt(s.substr(i, 2), 16));
  return out;
}
function __bytesToHex(bytes) {
  var out = '';
  for (var i = 0; i < bytes.length; i++) {
    var h = (bytes[i] & 255).toString(16);
    out += (h.length < 2 ? '0' : '') + h;
  }
  return out;
}
// transformation 形如 AES/CBC/PKCS5Padding、AES/ECB/NoPadding；
// 缺省 CBC（有 iv）/ ECB（无 iv），PKCS7 去填充。
function __aesCrypt(dataBytes, keyBytes, ivBytes, transformation, decrypt) {
  var tr = String(transformation || '').toUpperCase();
  var ecb = tr.indexOf('ECB') >= 0 || (!ivBytes || ivBytes.length === 0);
  var noPad = tr.indexOf('NOPADDING') >= 0;
  if ([16, 24, 32].indexOf(keyBytes.length) < 0) {
    throw new Error('AES 密钥长度应为 16/24/32 字节，实际 ' + keyBytes.length);
  }
  var expanded = __aesKeyExpand(keyBytes);
  var data = dataBytes.slice();
  if (!decrypt && !noPad) {
    var pad = 16 - (data.length % 16);
    for (var p = 0; p < pad; p++) data.push(pad);
  }
  var out = [], prev = ecb ? null : (ivBytes || []).slice(0, 16);
  while (prev && prev.length < 16) prev.push(0);
  for (var off = 0; off + 16 <= data.length; off += 16) {
    var block = data.slice(off, off + 16), i;
    if (!decrypt) {
      if (prev) for (i = 0; i < 16; i++) block[i] ^= prev[i];
      block = __aesBlock(block, expanded, false);
      prev = block;
    } else {
      var cipher = block.slice();
      block = __aesBlock(block, expanded, true);
      if (prev) for (i = 0; i < 16; i++) block[i] ^= prev[i];
      prev = cipher;
    }
    out = out.concat(block);
  }
  if (decrypt && !noPad && out.length > 0) {
    var last = out[out.length - 1];
    if (last >= 1 && last <= 16 && last <= out.length) {
      var ok = true;
      for (var k = 1; k <= last; k++) if (out[out.length - k] !== last) ok = false;
      if (ok) out = out.slice(0, out.length - last);
    }
  }
  return out;
}
function __symCrypto(transformation, key, iv) {
  var keyBytes = __toBytes(key), ivBytes = iv == null ? null : __toBytes(iv);
  return {
    encrypt: function (data) {
      return __aesCrypt(__toBytes(data), keyBytes, ivBytes, transformation, false);
    },
    decrypt: function (data) {
      var bytes = Array.isArray(data) ? __toBytes(data) : __b64ToBytes(data);
      return __aesCrypt(bytes, keyBytes, ivBytes, transformation, true);
    },
    encryptBase64: function (data) {
      return __bytesToB64(__aesCrypt(__toBytes(data), keyBytes, ivBytes, transformation, false));
    },
    encryptHex: function (data) {
      return __bytesToHex(__aesCrypt(__toBytes(data), keyBytes, ivBytes, transformation, false));
    },
    decryptStr: function (data) {
      var bytes = Array.isArray(data) ? __toBytes(data) : __b64ToBytes(data);
      return __bytesToStr(__aesCrypt(bytes, keyBytes, ivBytes, transformation, true));
    },
    decryptHexStr: function (data) {
      return __bytesToStr(__aesCrypt(__hexToBytes(data), keyBytes, ivBytes, transformation, true));
    }
  };
}

var src = source;
var cache = {
  get: function(k) { return source.get(k); },
  put: function(k, v) { source.put(k, v); },
  delete: function(k) { source.put(k, ''); },
  getFromMemory: function(k) { return source.get(k); },
  putMemory: function(k, v) { source.put(k, v); },
  deleteMemory: function(k) { source.put(k, ''); }
};
''';

  // ================= 发现 / 搜索 =================

  /// 解析 exploreUrl 分类。Legado 写法：
  /// 「分类名::URL&&分类名::URL...」（七猫等源就是这种，整串当
  /// 一个 URL 请求必然 404）、换行分隔的 name::url、JSON 数组
  /// [{title,url}]、单个 URL。@js: 生成的分类走
  /// [exploreCategoriesAsync] 执行后同样解析。
  List<(String, String)> exploreCategories(BookSource source) {
    final text = source.exploreUrl.trim();
    if (text.isEmpty) return const [];
    if (text.startsWith('@js:') || text.startsWith('<js>')) return const [];
    return _parseExploreCategories(text);
  }

  /// exploreUrl 是 @js: 时执行 JS 拿到分类串再解析（结果可为
  /// name::url&&... 串或 JSON 数组串）；普通写法直接同步解析。
  Future<List<(String, String)>> exploreCategoriesAsync(
    BookSource source,
  ) async {
    final text = source.exploreUrl.trim();
    if (text.isEmpty) return const [];
    if (!text.startsWith('@js:') && !text.startsWith('<js>')) {
      return _parseExploreCategories(text);
    }
    final ctx = _Ctx(source: source, baseUrl: _sourceBaseUrl(source));
    final code = text.startsWith('@js:')
        ? text.substring(4)
        : text.replaceFirst('<js>', '').replaceFirst('</js>', '');
    final produced = (await _runJsAsync(code, '', ctx)).trim();
    if (produced.isEmpty) return const [];
    return _parseExploreCategories(produced);
  }

  static List<(String, String)> _parseExploreCategories(String text) {
    final trimmedText = text.trim();
    if (trimmedText.startsWith('[')) {
      final parsed = _looseJson(trimmedText);
      if (parsed is List) {
        return [
          for (final item in parsed)
            if (item is Map && '${item['url'] ?? ''}'.isNotEmpty)
              (
                '${item['title'] ?? item['name'] ?? '发现'}',
                '${item['url']}',
              ),
        ];
      }
    }
    // 分类分隔：换行，或 && 后面紧跟「名称::」的写法。URL 选项
    // ,{"body":"a=1&&b=2"} 里的 && 后面没有 名称::，不会被误切。
    final segments = trimmedText.split(
      RegExp(r'\r?\n|&&(?=[^&\s]{1,40}::)'),
    );
    final categories = <(String, String)>[];
    for (final segment in segments) {
      final trimmed = segment.trim();
      if (trimmed.isEmpty) continue;
      final separator = trimmed.indexOf('::');
      // 名称段不能含 / 和 :（否则是 URL 本身，如 https://...）。
      final name =
          separator > 0 ? trimmed.substring(0, separator).trim() : '';
      if (separator > 0 &&
          name.isNotEmpty &&
          !name.contains('/') &&
          !name.contains(':')) {
        final url = trimmed.substring(separator + 2).trim();
        if (url.isNotEmpty) categories.add((name, url));
      } else {
        categories.add(('发现', trimmed));
      }
    }
    return categories;
  }

  /// bookSourceUrl 基准地址：Legado 允许尾部 #备注 区分同站多源，
  /// 请求/补全相对链接前剥掉 # 后面部分。
  static String _sourceBaseUrl(BookSource source) {
    final url = source.url.trim();
    final hash = url.indexOf('#');
    return hash >= 0 ? url.substring(0, hash) : url;
  }

  Future<List<NovelBook>> explore(
    BookSource source,
    String url,
    int page,
  ) async {
    final fetched = await _fetchSpec(source, url, page: page);
    final rule =
        source.ruleExplore.isEmpty ? source.ruleSearch : source.ruleExplore;
    return _extractBooks(source, rule, fetched, key: '', page: page);
  }

  Future<List<NovelBook>> search(
    BookSource source,
    String key,
    int page,
  ) async {
    if (source.searchUrl.trim().isEmpty) {
      throw const FormatException('该书源没有搜索地址');
    }
    final fetched = await _fetchSpec(source, source.searchUrl, key: key, page: page);
    final books = await _extractBooks(
      source,
      source.ruleSearch,
      fetched,
      key: key,
      page: page,
    );
    if (books.isNotEmpty) return books;
    // 搜索直接跳到详情页的情况：按详情规则提取单本。
    if (source.ruleBookInfo.isNotEmpty) {
      final probe = NovelBook.online(
        source: source,
        name: '',
        bookUrl: fetched.finalUrl,
      );
      try {
        final detailed = await _bookInfoFromPage(source, probe, fetched);
        if (detailed.name.isNotEmpty) return [detailed];
      } catch (_) {}
    }
    return books;
  }

  /// 全部已启用文本源并行搜索：单源超时 15 秒、失败跳过，
  /// 按书名+作者去重（权重高者优先保留）。
  Future<List<NovelBook>> searchAll(String key) async {
    final candidates = store.sources
        .where((source) =>
            source.enabled &&
            source.isText &&
            source.searchUrl.trim().isNotEmpty)
        .toList()
      ..sort((a, b) => b.weight.compareTo(a.weight));
    final perSource = List<List<NovelBook>>.filled(
      candidates.length,
      const [],
    );
    const batchSize = 10;
    for (var start = 0; start < candidates.length; start += batchSize) {
      final end = start + batchSize > candidates.length
          ? candidates.length
          : start + batchSize;
      await Future.wait([
        for (var i = start; i < end; i++)
          _searchOne(candidates[i], key).then((books) {
            perSource[i] = books;
          }),
      ]);
    }
    final seen = <String>{};
    final merged = <NovelBook>[];
    for (final books in perSource) {
      for (final book in books) {
        final dedupeKey =
            '${book.name.replaceAll(RegExp(r'\s+'), '')}|'
            '${book.author.replaceAll(RegExp(r'\s+'), '')}';
        if (seen.add(dedupeKey)) merged.add(book);
      }
    }
    return merged;
  }

  Future<List<NovelBook>> _searchOne(BookSource source, String key) async {
    try {
      return await search(source, key, 1)
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      return const [];
    }
  }

  Future<List<NovelBook>> _extractBooks(
    BookSource source,
    Map<String, String> rule,
    _Fetched fetched, {
    required String key,
    required int page,
  }) async {
    var bookList = rule['bookList'] ?? rule['_raw'] ?? '';
    if (bookList.trim().isEmpty) {
      throw const FormatException('书源缺少 bookList 规则');
    }
    var reverse = false;
    if (bookList.trimLeft().startsWith('-')) {
      reverse = true;
      bookList = bookList.trimLeft().substring(1);
    }
    final ctx = _Ctx(
      source: source,
      baseUrl: fetched.finalUrl,
      key: key,
      page: page,
    );
    var items = _flattenListItems(
      await _evalItemsAsync(bookList, fetched.text, ctx),
    );
    if (reverse) items = items.reversed.toList();
    final books = <NovelBook>[];
    for (final item in items.take(200)) {
      final itemCtx = ctx.fork();
      Future<String> field(String name) async {
        final fieldRule = rule[name] ?? '';
        if (fieldRule.trim().isEmpty) return '';
        try {
          return await _evalFirstAsync(
            _substituteRegexGroups(fieldRule, item),
            item,
            itemCtx,
          );
        } catch (_) {
          return '';
        }
      }

      final name = _cleanField(await field('name'));
      final bookUrl = _resolveUrl(
        fetched.finalUrl,
        (await field('bookUrl')).trim(),
      );
      if (name.isEmpty || bookUrl.isEmpty) continue;
      books.add(NovelBook.online(
        source: source,
        name: name,
        author: _stripLabel(_cleanField(await field('author'))),
        cover: _resolveUrl(
          fetched.finalUrl,
          (await field('coverUrl')).trim(),
          stripOptions: true,
        ),
        intro: _cleanIntro(await field('intro')),
        kind: _stripLabel(_cleanField(await field('kind'))),
        lastChapter: _cleanField(await field('lastChapter')),
        wordCount: _cleanField(await field('wordCount')),
        bookUrl: bookUrl,
        tocUrl: _resolveUrl(
          fetched.finalUrl,
          (await field('tocUrl')).trim(),
        ),
      ));
    }
    return books;
  }

  // ================= 详情 / 目录 / 正文 =================

  BookSource _requireSource(NovelBook book) {
    final source = store.sourceById(book.sourceId);
    if (source == null) {
      throw const FormatException('书源不存在（可能已被删除）');
    }
    return source;
  }

  Future<NovelBook> bookInfo(NovelBook book) async {
    final source = _requireSource(book);
    if (source.ruleBookInfo.isEmpty) return book;
    final fetched = await _fetchSpec(
      source,
      book.bookUrl,
      baseUrl: _sourceBaseUrl(source),
    );
    return _bookInfoFromPage(source, book, fetched);
  }

  Future<NovelBook> _bookInfoFromPage(
    BookSource source,
    NovelBook book,
    _Fetched fetched,
  ) async {
    final rule = source.ruleBookInfo;
    final ctx = _Ctx(
      source: source,
      baseUrl: fetched.finalUrl,
      bookMap: book.toJson(),
    );
    // Legado 语义：init 选出的元素是后续字段规则的作用域根，
    // 不生效时 author/kind 这类相对选择器会串到整页其他位置。
    dynamic scope = fetched.text;
    final init = rule['init'] ?? '';
    if (init.trim().isNotEmpty) {
      try {
        final scoped = await _evalItemsAsync(init, fetched.text, ctx);
        if (scoped.isNotEmpty) scope = scoped.first;
      } catch (_) {}
    }
    Future<String> field(String name) async {
      final fieldRule = rule[name] ?? '';
      if (fieldRule.trim().isEmpty) return '';
      try {
        final value =
            await _evalFirstAsync(fieldRule, scope, ctx.fork());
        if (value.trim().isNotEmpty) return value;
        // 作用域内没取到时回退整页（部分源 init 只是预处理）。
        if (!identical(scope, fetched.text)) {
          return await _evalFirstAsync(fieldRule, fetched.text, ctx.fork());
        }
        return value;
      } catch (_) {
        return '';
      }
    }

    String pick(String value, String fallback) =>
        value.trim().isEmpty ? fallback : value;
    final tocUrl = _resolveUrl(
      fetched.finalUrl,
      (await field('tocUrl')).trim(),
    );
    return book.copyWith(
      name: pick(_cleanField(await field('name')), book.name),
      author: pick(_stripLabel(_cleanField(await field('author'))), book.author),
      intro: pick(_cleanIntro(await field('intro')), book.intro),
      cover: pick(
        _resolveUrl(
          fetched.finalUrl,
          (await field('coverUrl')).trim(),
          stripOptions: true,
        ),
        book.cover,
      ),
      kind: pick(_stripLabel(_cleanField(await field('kind'))), book.kind),
      lastChapter:
          pick(_cleanField(await field('lastChapter')), book.lastChapter),
      wordCount: pick(_cleanField(await field('wordCount')), book.wordCount),
      tocUrl: tocUrl.isEmpty ? book.tocUrl : tocUrl,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  Future<List<NovelChapterRef>> toc(NovelBook book) async {
    final source = _requireSource(book);
    final rule = source.ruleToc;
    var chapterList = rule['chapterList'] ?? rule['_raw'] ?? '';
    if (chapterList.trim().isEmpty) {
      throw const FormatException('书源缺少 chapterList 规则');
    }
    var reverse = false;
    if (chapterList.trimLeft().startsWith('-')) {
      reverse = true;
      chapterList = chapterList.trimLeft().substring(1);
    }
    var effectiveBook = book;
    // tocUrl 常只写在 ruleBookInfo 里（@js: 拼 API 地址等），
    // 调用方没先拉详情时这里补拉，别拿详情页当目录页硬解析。
    if (effectiveBook.tocUrl.isEmpty &&
        (source.ruleBookInfo['tocUrl'] ?? '').trim().isNotEmpty) {
      try {
        final info = await bookInfo(effectiveBook);
        if (info.tocUrl.isNotEmpty) effectiveBook = info;
      } catch (_) {}
    }
    var pageUrl = effectiveBook.tocUrl.isNotEmpty
        ? effectiveBook.tocUrl
        : effectiveBook.bookUrl;
    final chapters = <NovelChapterRef>[];
    final seenUrls = <String>{};
    final visitedPages = <String>{};
    var matchedItems = 0;
    var firstPageUrl = pageUrl;
    for (var page = 0; page < 20; page++) {
      if (pageUrl.isEmpty || !visitedPages.add(pageUrl)) break;
      if (page == 0) firstPageUrl = pageUrl;
      final _Fetched fetched;
      try {
        fetched = await _fetchSpec(
          source,
          pageUrl,
          baseUrl: _sourceBaseUrl(source),
        );
      } catch (_) {
        // 后续目录页抓取失败保留已抓章节，不整表报错。
        if (chapters.isNotEmpty) break;
        rethrow;
      }
      final ctx = _Ctx(
        source: source,
        baseUrl: fetched.finalUrl,
        bookMap: effectiveBook.toJson(),
      );
      final preUpdateJs = rule['preUpdateJs'] ?? '';
      if (preUpdateJs.trim().isNotEmpty) {
        try {
          await _evalItemsAsync(preUpdateJs, fetched.text, ctx);
        } catch (_) {}
      }
      List<dynamic> items;
      try {
        items = _flattenListItems(
          await _evalItemsAsync(chapterList, fetched.text, ctx),
        );
      } catch (_) {
        if (chapters.isNotEmpty) break;
        rethrow;
      }
      matchedItems += items.length;
      if (reverse) items = items.reversed.toList();
      for (final item in items) {
        final itemCtx = ctx.fork();
        var title = '';
        var url = '';
        try {
          title = _cleanField(
            await _evalFirstAsync(
              _substituteRegexGroups(rule['chapterName'] ?? '', item),
              item,
              itemCtx,
            ),
          );
        } catch (_) {}
        try {
          url = _resolveUrl(
            fetched.finalUrl,
            (await _evalFirstAsync(
              _substituteRegexGroups(rule['chapterUrl'] ?? '', item),
              item,
              itemCtx,
            ))
                .trim(),
          );
        } catch (_) {}
        // 字段规则缺失/没取到时的通用兜底：元素取文本与链接，
        // JSON 对象取常见键名。分卷标题常只有名字没有链接。
        if (title.isEmpty) title = _fallbackChapterTitle(item);
        if (url.isEmpty) {
          url = _resolveUrl(fetched.finalUrl, _fallbackChapterUrl(item));
        }
        if (title.isEmpty) continue;
        if (url.isEmpty) url = fetched.finalUrl;
        if (seenUrls.add('$url|$title')) {
          chapters.add(NovelChapterRef(title: title, url: url));
        }
      }
      final nextRule = rule['nextTocUrl'] ?? '';
      if (nextRule.trim().isEmpty) break;
      var nextUrl = '';
      try {
        final candidates = _flattenListItems(
          await _evalItemsAsync(nextRule, fetched.text, ctx.fork()),
        );
        for (final candidate in candidates) {
          final resolved = _resolveUrl(
            fetched.finalUrl,
            _itemToString(candidate, ctx).trim(),
          );
          if (resolved.isNotEmpty && !visitedPages.contains(resolved)) {
            nextUrl = resolved;
            break;
          }
        }
      } catch (_) {}
      if (nextUrl.isEmpty || visitedPages.contains(nextUrl)) break;
      pageUrl = nextUrl;
    }
    lastTocDebug = '目录页 $firstPageUrl，匹配 $matchedItems 项，'
        '章节 ${chapters.length}';
    if (chapters.isEmpty) {
      throw FormatException(
        '目录为空（规则未匹配到章节，$lastTocDebug）',
      );
    }
    // 在书架上则顺带更新已知章节数/更新标记。
    final shelved = store.bookById(book.id);
    if (shelved != null) {
      store.updateBook(shelved.copyWith(
        knownChapterCount: chapters.length,
        hasUpdate: shelved.knownChapterCount > 0 &&
            chapters.length > shelved.knownChapterCount,
        lastChapter: chapters.last.title,
      ));
    }
    return chapters;
  }

  /// 最近一次目录抓取的诊断（目录页地址/匹配项数/章节数），
  /// 调试台与目录为空的错误信息里显示，排查目录规则用。
  String lastTocDebug = '';

  /// chapterName 没取到时的兜底：元素文本 / JSON 常见键名。
  String _fallbackChapterTitle(dynamic item) {
    if (item is dom.Element) return _cleanField(_elementText(item));
    if (item is Map) {
      for (final key in const [
        'chapterName',
        'chapter_name',
        'title',
        'name',
        'chapterTitle',
      ]) {
        final value = item[key];
        if (value != null && '$value'.trim().isNotEmpty) {
          return _cleanField('$value');
        }
      }
    }
    return '';
  }

  /// chapterUrl 没取到时的兜底：元素自身/后代 a 的 href，
  /// JSON 常见键名。
  String _fallbackChapterUrl(dynamic item) {
    if (item is dom.Element) {
      final own = item.attributes['href'] ?? '';
      if (own.trim().isNotEmpty) return own.trim();
      for (final anchor in item.querySelectorAll('a')) {
        final href = anchor.attributes['href'] ?? '';
        if (href.trim().isNotEmpty) return href.trim();
      }
      return '';
    }
    if (item is Map) {
      for (final key in const [
        'chapterUrl',
        'chapter_url',
        'url',
        'href',
        'link',
      ]) {
        final value = item[key];
        if (value != null && '$value'.trim().isNotEmpty) {
          return '$value'.trim();
        }
      }
    }
    return '';
  }

  /// 最近一次正文抓取跟了几页子页、每页挑了哪个下一页链接
  /// （调试台显示，排查正文截断用）。
  String lastContentDebug = '';
  int lastContentPages = 0;

  Future<String> content(
    NovelBook book,
    NovelChapterRef chapter, {
    bool applyPurifyRules = true,
    bool useCache = true,
    String nextChapterUrl = '',
    String prevChapterUrl = '',
  }) async {
    if (useCache) {
      final cached = await store.getCachedChapter(book.id, chapter.url);
      if (cached != null) return cached;
    }
    final source = _requireSource(book);
    final rule = source.ruleContent;
    final contentRule = rule['content'] ?? rule['_raw'] ?? '';
    if (contentRule.trim().isEmpty) {
      throw const FormatException('书源缺少 content 规则');
    }
    var pageUrl = chapter.url;
    // 章节链接可能带 ,{"charset":"gbk"} 选项，子页链接通常不带；
    // 选项要带到每个子页，否则子页按错编码解。visited 按归一地址
    // （剥选项/锚点、www/m 子域等价）比对，避免同一页两种写法
    // 认不出、或误判已访而停在第一页。
    final chapterOptions = _parseUrlSpec(chapter.url).options;
    final excludeKeys = <String>{
      if (nextChapterUrl.isNotEmpty) _pageKey(nextChapterUrl),
      if (prevChapterUrl.isNotEmpty) _pageKey(prevChapterUrl),
      if (book.tocUrl.isNotEmpty) _pageKey(book.tocUrl),
      if (book.bookUrl.isNotEmpty) _pageKey(book.bookUrl),
    };
    final visited = <String>{};
    final paragraphs = <String>[];
    final debugLines = <String>[];
    var incomplete = false;
    // 页面明说「本章未完」却找不到下一页链接时，按常见子页写法
    // 合成候选逐个试（_2/-2//2.html/?page=2），抓不到就换下一个，
    // 全部失败才停——宁可多试，不能截在半句上。
    var synthQueue = <String>[];
    var currentIsSynth = false;
    for (var page = 0; page < 30; page++) {
      if (pageUrl.isEmpty || !visited.add(_pageKey(pageUrl))) break;
      _Fetched fetched;
      try {
        fetched = await _fetchSpec(
          source,
          pageUrl,
          baseUrl: _sourceBaseUrl(source),
        );
      } catch (e) {
        if (paragraphs.isEmpty && synthQueue.isEmpty) rethrow;
        debugLines.add('子页抓取失败 $pageUrl：$e');
        if (synthQueue.isNotEmpty) {
          pageUrl = synthQueue.removeAt(0);
          currentIsSynth = true;
          continue;
        }
        incomplete = true;
        break;
      }
      final ctx = _Ctx(
        source: source,
        baseUrl: fetched.finalUrl,
        bookMap: book.toJson(),
        chapterMap: chapter.toJson(),
        title: chapter.title,
      );
      final raw = await _evalFirstAsync(contentRule, fetched.text, ctx);
      var text = htmlToText(raw, baseUrl: fetched.finalUrl);
      final replaceRegex = rule['replaceRegex'] ?? '';
      if (replaceRegex.contains('##')) {
        final applied = _applyRuleSuffix(
          replaceRegex.startsWith('##') ? replaceRegex : '##$replaceRegex',
          [text],
          fetched.text,
          ctx,
        );
        if (applied.isNotEmpty) text = '${applied.first}';
      }
      if (text.trim().isEmpty && currentIsSynth && synthQueue.isNotEmpty) {
        debugLines.add('合成子页无正文 $pageUrl，换下一个写法');
        pageUrl = synthQueue.removeAt(0);
        continue;
      }
      currentIsSynth = false;
      synthQueue = <String>[];
      if (text.trim().isNotEmpty) paragraphs.add(text.trim());
      incomplete = _looksIncomplete(fetched.text);
      // 正文分页：站点常把一章拆成多页（第(1/3)页、本章未完请翻页），
      // 必须跟完所有子页，只取第一页正文就截在半句上。
      // 1) 书源 nextContentUrl 规则的全部候选（规则可能返回上一章/
      //    目录/下一章/下一页一排链接，只取第一个会误判已访而停）；
      // 2) 页面里文字为「下一页」类的链接（标签语义明确，不再要求
      //    路径长得像子页——/123/2.html、目录式章节等写法太多）；
      // 3) 页面明说未完却无链接时合成子页地址逐个试。
      final candidates = <String>[];
      void addCandidate(String value) {
        final trimmed = value.trim();
        if (trimmed.isEmpty) return;
        if (trimmed.contains('<')) {
          // 规则返回的是 <a> 元素 HTML 而不是 href 时抠出链接。
          final fragment = html_parser.parseFragment(trimmed);
          var found = false;
          for (final anchor in fragment.querySelectorAll('a[href]')) {
            final href = (anchor.attributes['href'] ?? '').trim();
            if (href.isNotEmpty) {
              candidates.add(href);
              found = true;
            }
          }
          if (found) return;
          return;
        }
        if (trimmed.startsWith('[')) {
          final parsed = _looseJson(trimmed);
          if (parsed is List) {
            for (final item in parsed) {
              addCandidate('$item');
            }
            return;
          }
        }
        if (trimmed.contains(',{')) {
          candidates.add(trimmed);
          return;
        }
        for (final part in trimmed.split(RegExp(r'\s+'))) {
          if (part.isNotEmpty) candidates.add(part);
        }
      }

      final nextRule = rule['nextContentUrl'] ?? '';
      if (nextRule.trim().isNotEmpty) {
        try {
          final items =
              await _evalItemsAsync(nextRule, fetched.text, ctx.fork());
          for (final item in items) {
            if (item is dom.Element) {
              final href = item.localName == 'a'
                  ? (item.attributes['href'] ?? '')
                  : (item.querySelector('a[href]')?.attributes['href'] ??
                      '');
              if (href.trim().isNotEmpty) {
                candidates.add(href.trim());
                continue;
              }
            }
            addCandidate(_itemToString(item, ctx));
          }
        } catch (e) {
          debugLines.add('nextContentUrl 规则求值失败：$e');
        }
      }
      String? pickNext(List<String> pool) {
        final valid = <String>[];
        for (final candidate in pool) {
          final trimmed = candidate.trim();
          if (trimmed.isEmpty ||
              trimmed.startsWith('#') ||
              trimmed.toLowerCase().startsWith('javascript:')) {
            continue;
          }
          var resolved = _resolveUrl(fetched.finalUrl, trimmed);
          if (resolved.isEmpty) continue;
          if (chapterOptions.isNotEmpty &&
              _parseUrlSpec(resolved).options.isEmpty) {
            resolved = '$resolved,${jsonEncode(chapterOptions)}';
          }
          final key = _pageKey(resolved);
          if (visited.contains(key) || excludeKeys.contains(key)) continue;
          final uri = _safeUri(_parseUrlSpec(resolved).url);
          if (uri == null || uri.path.isEmpty || uri.path == '/') continue;
          if (!valid.contains(resolved)) valid.add(resolved);
        }
        if (valid.isEmpty) return null;
        final currentUri = _safeUri(_parseUrlSpec(fetched.finalUrl).url);
        if (currentUri != null) {
          // 优先同章子页形状（_2/-2//2.html/?page= 等）。
          for (final resolved in valid) {
            final uri = _safeUri(_parseUrlSpec(resolved).url);
            if (uri != null &&
                _sameHost(uri.host, currentUri.host) &&
                _sameChapterPage(currentUri, uri)) {
              return resolved;
            }
          }
          // 其次页码递增的候选（123_1 -> 123_2、?page=1 -> 2）。
          final incremented = _incrementPageUrl(currentUri);
          if (incremented.isNotEmpty) {
            for (final resolved in valid) {
              if (_pageKey(resolved) == _pageKey(incremented)) {
                return resolved;
              }
            }
          }
          if (valid.length == 1) return valid.first;
          // 规则给了一排链接又挑不出形状时，取与当前页路径公共
          // 前缀最长的（上一章/目录/下一章已被过滤，剩下最像
          // 子页的就是它），不再直接放弃跟页。
          var best = valid.first;
          var bestScore = -1;
          for (final resolved in valid) {
            final uri = _safeUri(_parseUrlSpec(resolved).url);
            if (uri == null) continue;
            var score = 0;
            final a = currentUri.path;
            final b = uri.path;
            while (score < a.length &&
                score < b.length &&
                a[score] == b[score]) {
              score++;
            }
            if (_sameHost(uri.host, currentUri.host)) score += 1000;
            if (score > bestScore) {
              bestScore = score;
              best = resolved;
            }
          }
          return best;
        }
        return valid.first;
      }

      var nextUrl = pickNext(candidates) ?? '';
      if (nextUrl.isEmpty) {
        final auto = _autoNextPageUrl(
          fetched.text,
          fetched.finalUrl,
          excludeKeys: {...visited, ...excludeKeys},
        );
        if (auto.isNotEmpty) nextUrl = pickNext([auto]) ?? '';
      }
      debugLines.add(
        '第${page + 1}页 ${fetched.finalUrl} 候选${candidates.length}个'
        '${incomplete ? '（页面标注未完）' : ''}'
        ' -> ${nextUrl.isEmpty ? '无下一页' : nextUrl}',
      );
      if (nextUrl.isEmpty && incomplete) {
        synthQueue = _synthSubPageUrls(fetched.finalUrl)
            .where((url) =>
                !visited.contains(_pageKey(url)) &&
                !excludeKeys.contains(_pageKey(url)))
            .map((url) => chapterOptions.isEmpty
                ? url
                : '$url,${jsonEncode(chapterOptions)}')
            .toList();
        if (synthQueue.isNotEmpty) {
          debugLines.add('合成子页候选：${synthQueue.join(' / ')}');
          nextUrl = synthQueue.removeAt(0);
          currentIsSynth = true;
        }
      }
      if (nextUrl.isEmpty) break;
      pageUrl = nextUrl;
    }
    lastContentPages = paragraphs.length;
    lastContentDebug = debugLines.join('\n');
    var result = cleanChapterText(
      paragraphs.join('\n\n'),
      bookName: book.name,
      chapterTitle: chapter.title,
      sourceName: source.name,
    );
    if (result.isEmpty) {
      throw const FormatException('正文为空（规则未匹配到内容）');
    }
    if (applyPurifyRules) {
      result = store.applyPurify(result, book);
      // 残章不进缓存：下次打开重新抓，避免截断版被钉死。
      if (!incomplete) {
        await store.cacheChapter(book.id, chapter.url, result);
      }
    }
    return result;
  }

  /// 页面是否明说本章还没完（本章未完/请点击下一页/第(1/3)页）。
  static bool _looksIncomplete(String html) {
    if (html.contains('本章未完') ||
        html.contains('请点击下一页') ||
        html.contains('点击下一页继续') ||
        html.contains('下一页继续阅读')) {
      return true;
    }
    final match =
        RegExp(r'第\s*[（(]\s*(\d+)\s*/\s*(\d+)\s*[）)]\s*页').firstMatch(html);
    if (match != null) {
      final current = int.tryParse(match.group(1)!) ?? 0;
      final total = int.tryParse(match.group(2)!) ?? 0;
      if (total > 1 && current < total) return true;
    }
    return false;
  }

  /// 当前页地址的页码 +1 写法（123_1.html -> 123_2.html、
  /// /123/1.html -> /123/2.html、?page=1 -> ?page=2），无页码返回空。
  static String _incrementPageUrl(Uri uri) {
    final path = uri.path;
    final suffix = RegExp(r'([_\-])(\d+)(\.[a-zA-Z0-9]+)?$').firstMatch(path);
    if (suffix != null) {
      final next = (int.tryParse(suffix.group(2)!) ?? 1) + 1;
      final newPath = path.replaceRange(
        suffix.start,
        path.length,
        '${suffix.group(1)}$next${suffix.group(3) ?? ''}',
      );
      return uri.replace(path: newPath).toString();
    }
    final dirPage = RegExp(r'/(\d+)(\.[a-zA-Z0-9]+)?$').firstMatch(path);
    if (dirPage != null) {
      final segments = path.split('/').where((s) => s.isNotEmpty).toList();
      // /书id/章id/1.html 这类：倒数第二段也是数字才是子页页码，
      // /书id/123.html 的 123 是章 id，+1 就串到下一章，不能动。
      final pageValue = int.tryParse(dirPage.group(1)!) ?? 0;
      if (segments.length >= 2 &&
          pageValue <= 30 &&
          RegExp(r'^\d+$').hasMatch(segments[segments.length - 2])) {
        final next = (int.tryParse(dirPage.group(1)!) ?? 1) + 1;
        final newPath = path.replaceRange(
          dirPage.start,
          path.length,
          '/$next${dirPage.group(2) ?? ''}',
        );
        return uri.replace(path: newPath).toString();
      }
    }
    for (final param in const ['page', 'p', 'index']) {
      final value = uri.queryParameters[param];
      final number = value == null ? null : int.tryParse(value);
      if (number != null) {
        final params = Map<String, String>.from(uri.queryParameters);
        params[param] = '${number + 1}';
        return uri.replace(queryParameters: params).toString();
      }
    }
    return '';
  }

  /// 无下一页链接时合成的子页候选（按常见程度排序，逐个试）。
  static List<String> _synthSubPageUrls(String finalUrl) {
    final uri = _safeUri(_parseUrlSpec(finalUrl).url);
    if (uri == null) return const [];
    final incremented = _incrementPageUrl(uri);
    if (incremented.isNotEmpty) return [incremented];
    final path = uri.path;
    final out = <String>[];
    void add(String newPath, [Map<String, String>? query]) {
      final candidate = uri
          .replace(path: newPath, queryParameters: query)
          .toString();
      if (!out.contains(candidate)) out.add(candidate);
    }

    if (path.endsWith('/')) {
      // /书id/章id/ -> /书id/章id/2.html、/书id/章id_2.html 等。
      add('${path}2.html');
      add('${path.substring(0, path.length - 1)}_2.html');
      add('${path}index_2.html');
      add(path, {...uri.queryParameters, 'page': '2'});
    } else {
      final ext = RegExp(r'(\.[a-zA-Z0-9]+)$').firstMatch(path);
      final stem =
          ext == null ? path : path.substring(0, path.length - ext.group(1)!.length);
      final suffix = ext?.group(1) ?? '';
      add('${stem}_2$suffix');
      add('$stem-2$suffix');
      add('$stem/2$suffix');
      add(path, {...uri.queryParameters, 'page': '2'});
    }
    return out;
  }

  /// 页面地址归一键：剥 ,{options}/#锚点，www/m 子域等价，
  /// 尾斜杠等价，用于分页去重与上一章/下一章/目录比对。
  static String _pageKey(String url) {
    var value = _parseUrlSpec(url.trim()).url.trim();
    final hash = value.indexOf('#');
    if (hash >= 0) value = value.substring(0, hash);
    final uri = _safeUri(value);
    if (uri == null || uri.host.isEmpty) return value;
    var path = uri.path;
    if (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    final query = uri.hasQuery ? '?${uri.query}' : '';
    return '${_normHost(uri.host)}$path$query';
  }

  static String _normHost(String host) {
    var value = host.toLowerCase();
    for (final prefix in const ['www.', 'm.', 'wap.']) {
      if (value.startsWith(prefix)) {
        value = value.substring(prefix.length);
        break;
      }
    }
    return value;
  }

  static bool _sameHost(String a, String b) => _normHost(a) == _normHost(b);

  /// 自动找正文子页的「下一页」链接。标签语义明确（含下一页/
  /// 继续阅读/本章未完且不是下一章）就跟，不再要求路径形状像
  /// 子页；只拦跨站、已访、上一章/下一章/目录/书页。
  static String _autoNextPageUrl(
    String html,
    String baseUrl, {
    Set<String> excludeKeys = const {},
  }) {
    if (!html.contains('<')) return '';
    final document = html_parser.parse(html);
    final baseUri = _safeUri(_parseUrlSpec(baseUrl).url);
    if (baseUri == null) return '';
    for (final anchor in document.querySelectorAll('a[href]')) {
      final label = _normLine(
        '${anchor.text} ${anchor.attributes['title'] ?? ''}',
      );
      final isNextPage = (label.contains('下一页') ||
              label.contains('下页') ||
              label.contains('继续阅读') ||
              label.contains('本章未完') ||
              label.contains('点击翻页')) &&
          !label.contains('下一章') &&
          !label.contains('下章') &&
          !label.contains('下一节');
      if (!isNextPage) continue;
      final href = (anchor.attributes['href'] ?? '').trim();
      if (href.isEmpty ||
          href.startsWith('#') ||
          href.toLowerCase().startsWith('javascript:')) {
        continue;
      }
      final resolved = _resolveUrl(baseUrl, href);
      final uri = _safeUri(_parseUrlSpec(resolved).url);
      if (uri == null || !_sameHost(uri.host, baseUri.host)) continue;
      if (uri.path.isEmpty || uri.path == '/') continue;
      final key = _pageKey(resolved);
      if (key == _pageKey(baseUrl) || excludeKeys.contains(key)) continue;
      return resolved;
    }
    return '';
  }

  /// 两个地址是不是同一章的子页：路径相同仅 query 不同，或
  /// 文件名仅差子页后缀（_2/-2/.2），或目录式章节的子页
  /// （/123/ -> /123/2.html、/123.html -> /123/2.html、
  /// /123/1.html -> /123/2.html）。
  static bool _sameChapterPage(Uri a, Uri b) {
    String normPath(String path) =>
        path.length > 1 && path.endsWith('/')
            ? path.substring(0, path.length - 1)
            : path;
    final aPath = normPath(a.path);
    final bPath = normPath(b.path);
    if (aPath == bPath) return true;
    String stem(String path) {
      final slash = path.lastIndexOf('/');
      final dir = slash >= 0 ? path.substring(0, slash + 1) : '';
      var name = slash >= 0 ? path.substring(slash + 1) : path;
      name = name.replaceFirst(RegExp(r'\.[a-zA-Z0-9]+$'), '');
      name = name.replaceFirst(RegExp(r'[_\-.]\d+$'), '');
      return '$dir$name';
    }

    if (stem(aPath) == stem(bPath)) return true;
    if (stem(bPath) == aPath || stem(aPath) == bPath) return true;
    // /123 -> /123/2(.html) 子页写法。
    bool isSubPageOf(String base, String sub) => RegExp(
          '^${RegExp.escape(base)}/\\d+(\\.[a-zA-Z0-9]+)?\$',
        ).hasMatch(sub);
    if (isSubPageOf(aPath, bPath) ||
        isSubPageOf(bPath, aPath) ||
        isSubPageOf(stem(aPath), bPath) ||
        isSubPageOf(stem(bPath), aPath)) {
      return true;
    }
    // /章id/1.html -> /章id/2.html：同目录、文件名纯数字、
    // 目录末段也是数字（章 id 目录）。
    final aSlash = aPath.lastIndexOf('/');
    final bSlash = bPath.lastIndexOf('/');
    if (aSlash > 0 && bSlash > 0) {
      final aDir = aPath.substring(0, aSlash);
      final bDir = bPath.substring(0, bSlash);
      final aName = aPath.substring(aSlash + 1);
      final bName = bPath.substring(bSlash + 1);
      final dirTail = aDir.split('/').last;
      // 页码数值小（<=30）；章 id 文件名通常远大于此，避免把
      // /书id/123.html -> /书id/124.html 下一章误认成子页。
      int? pageNumber(String name) {
        final match = RegExp(r'^(\d+)(\.[a-zA-Z0-9]+)?$').firstMatch(name);
        return match == null ? null : int.tryParse(match.group(1)!);
      }

      final aPage = pageNumber(aName);
      final bPage = pageNumber(bName);
      if (aDir == bDir &&
          aPage != null &&
          bPage != null &&
          aPage <= 30 &&
          bPage <= 30 &&
          RegExp(r'^\d+$').hasMatch(dirTail)) {
        return true;
      }
    }
    return false;
  }

  // ================= 测试 / 测速 =================

  /// 四步测试：搜索/详情/目录/正文，值是成功信息或错误字符串；
  /// 另含「原始正文」「净化后正文」快照（调试台预览用）。
  /// onStep(step, status, detail)：status = running/ok/fail。
  Future<Map<String, String>> testSource(
    BookSource source,
    String key, {
    void Function(String step, String status, String detail)? onStep,
  }) async {
    final result = <String, String>{
      '搜索': '未执行',
      '详情': '未执行',
      '目录': '未执行',
      '正文': '未执行',
    };
    final keyword = key.trim().isEmpty ? '斗破' : key.trim();
    NovelBook book;
    onStep?.call('搜索', 'running', '');
    try {
      final books = await search(source, keyword, 1);
      if (books.isEmpty) {
        result['搜索'] = '失败：没有搜到书（规则未匹配或站点无结果）';
        onStep?.call('搜索', 'fail', result['搜索']!);
        return result;
      }
      book = books.first;
      result['搜索'] = '成功：${books.length} 本，首本《${book.name}》';
      onStep?.call('搜索', 'ok', result['搜索']!);
    } catch (e) {
      result['搜索'] = '失败：$e';
      onStep?.call('搜索', 'fail', result['搜索']!);
      return result;
    }
    onStep?.call('详情', 'running', '');
    try {
      book = await bookInfo(book);
      result['详情'] =
          '成功：《${book.name}》${book.author.isEmpty ? '' : ' / ${book.author}'}'
          '${book.intro.isEmpty ? '（无简介）' : ''}';
      onStep?.call('详情', 'ok', result['详情']!);
    } catch (e) {
      result['详情'] = '失败：$e';
      onStep?.call('详情', 'fail', result['详情']!);
    }
    List<NovelChapterRef> chapters;
    onStep?.call('目录', 'running', '');
    try {
      chapters = await toc(book);
      result['目录'] =
          '成功：${chapters.length} 章，首章「${chapters.first.title}」（$lastTocDebug）';
      onStep?.call('目录', 'ok', result['目录']!);
    } catch (e) {
      result['目录'] = '失败：$e';
      onStep?.call('目录', 'fail', result['目录']!);
      return result;
    }
    onStep?.call('正文', 'running', '');
    try {
      final rawText = await content(
        book,
        chapters.first,
        applyPurifyRules: false,
        useCache: false,
      );
      final purified = store.applyPurify(rawText, book);
      String snapshot(String text) =>
          text.length > 3000 ? '${text.substring(0, 3000)}…' : text;
      result['原始正文'] = snapshot(rawText);
      result['净化后正文'] = snapshot(purified);
      final preview = purified.replaceAll(RegExp(r'\s+'), ' ');
      result['正文'] =
          '成功：${purified.length} 字，跟页 $lastContentPages 页，'
          '${preview.length > 40 ? preview.substring(0, 40) : preview}…'
          '\n$lastContentDebug';
      onStep?.call('正文', 'ok', result['正文']!);
    } catch (e) {
      result['正文'] = '失败：$e';
      onStep?.call('正文', 'fail', result['正文']!);
    }
    return result;
  }

  /// 请求书源首页测速，返回毫秒，失败 -1。
  Future<int> ping(BookSource source) async {
    final stopwatch = Stopwatch()..start();
    try {
      await _fetchSpec(source, _sourceBaseUrl(source))
          .timeout(const Duration(seconds: 15));
      return stopwatch.elapsedMilliseconds;
    } catch (_) {
      return -1;
    } finally {
      stopwatch.stop();
    }
  }


  // ================= 正文净化（照 PureRead 同源效果） =================

  /// 站点导航/工具行词表（整行命中即丢弃）。
  static const Set<String> _navWords = {
    '上一章', '下一章', '上章', '下章', '上一页', '下一页', '目录', '章节目录',
    '返回目录', '返回顶部', '回顶部', '顶部', '加入书签', '加入书架', '我的书架',
    '书架', '首页', '返回首页', '返回书页', '书页', '护眼', '关灯', '开灯',
    '夜间模式', '日间模式', '阅读设置', '字体设置', '背景颜色', '纯净版',
    '收藏本站', '请收藏本站', '推荐阅读', '投推荐票', '章节错误', '点此举报',
    '报错', '举报', '分享', '上一节', '下一节', '回书目', '书目',
  };

  static String _normLine(String line) => line.replaceAll(
        RegExp(r'[\s　【】\[\]（）()《》<>|｜·・\-—_~～:：,，.。!！?？↑↓←→↗↖↘↙▲▼△▽»«›‹]'),
        '',
      );

  /// 整行是不是导航/工具文字（含多词拼一行，如「上一章 目录 下一章」）。
  static bool _isNavText(String line) {
    final text = line.trim();
    if (text.isEmpty) return true;
    if (_navWords.contains(_normLine(text))) return true;
    final tokens = text
        .split(RegExp(r'[\s　|｜/·・\-—↑↓←→]+'))
        .map(_normLine)
        .where((token) => token.isNotEmpty)
        .toList();
    return tokens.isNotEmpty &&
        tokens.length <= 8 &&
        tokens.every(_navWords.contains);
  }

  /// 正文净化：去站点导航/广告行、重复章名、页码与工具行，
  /// 只留干净段落（同源同章对齐 PureRead 的效果）。
  static String cleanChapterText(
    String text, {
    String bookName = '',
    String chapterTitle = '',
    String sourceName = '',
  }) {
    final titleNorm = _normLine(chapterTitle);
    final bookNorm = _normLine(bookName);
    final sourceNorm = _normLine(sourceName);
    final out = <String>[];
    var seenBody = false;
    for (final rawLine in text.replaceAll('\r\n', '\n').split('\n')) {
      var line = rawLine.replaceAll('　', ' ').trim();
      line = line.replaceAll(RegExp(r'[ \t]+'), ' ');
      if (line.isEmpty) continue;
      final norm = _normLine(line);
      if (norm.isEmpty) continue;
      // 重复章名/书名行（含「章名_书名」「书名 章名」拼法）。
      if (titleNorm.isNotEmpty &&
          (norm == titleNorm ||
              norm == '$titleNorm$bookNorm' ||
              norm == '$bookNorm$titleNorm' ||
              (norm.startsWith(titleNorm) &&
                  norm.length - titleNorm.length <= 6))) {
        continue;
      }
      if (bookNorm.isNotEmpty && norm == bookNorm) continue;
      if (sourceNorm.isNotEmpty && norm == sourceNorm) continue;
      if (_isNavText(line)) continue;
      // 工具/页码行：字：大中小、第(1/3)页、背景：护眼 等。
      if (RegExp(r'^(字|字体|字号|背景|主题)\s*[:：]').hasMatch(line)) continue;
      if (RegExp(r'^第\s*[（(]?\d+\s*/\s*\d+\s*[)）]?\s*页$').hasMatch(line)) {
        continue;
      }
      // 站点广告/引流短行。
      if (line.length <= 60 &&
          RegExp(
            r'(请记住本站|记住本站域名|记手机网址|手机阅读|加入书签|方便阅读|'
            r'天才一秒记住|一秒记住|最新网址|请收藏|收藏本站|章节错误|点此举报|'
            r'本章未完|点击下一页|继续阅读|求推荐票|投推荐票|笔趣阁|'
            r'www\.|https?://|\.cc\b|\.com\b|\.net\b)',
          ).hasMatch(line) &&
          !RegExp(r'^[pP][sS]\s*[:：]').hasMatch(line)) {
        continue;
      }
      // 正文开始前的短信息行（作者/字数/更新/最新章节等页眉）。
      if (!seenBody &&
          line.length <= 40 &&
          RegExp(r'^(作者|字数|更新|最新章节|分类|类别|状态|来源|发布|点击|收藏)\s*[:：]')
              .hasMatch(line)) {
        continue;
      }
      if (line.length >= 30) seenBody = true;
      // （本章完…）之后只留 ps 类作者话，其余尾巴丢弃。
      if (RegExp(r'^[（(]?\s*本章完').hasMatch(line)) continue;
      if (out.isNotEmpty && out.last == line) continue;
      out.add(line);
    }
    return out.join('\n').trim();
  }

  // ================= 文本清理 =================

  /// 去掉字段值开头的「作者：/分类：/类别：」等标签前缀。
  static String _stripLabel(String value) {
    return value
        .replaceFirst(
          RegExp(r'^(作者|分类|类别|类型|状态|字数|更新|最新章节)\s*[:：]\s*'),
          '',
        )
        .trim();
  }

  static String _cleanField(String value) {
    var text = value;
    if (text.contains('<')) text = htmlToText(text);
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _cleanIntro(String value) {
    var text = value;
    if (text.contains('<')) text = htmlToText(text);
    return text
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  /// HTML 转纯文本段落：br/p/div 换行、去标签、实体解码、
  /// 图片转 [图片：url]。纯文本输入只做实体解码与空白规整。
  static String htmlToText(String input, {String baseUrl = ''}) {
    if (!input.contains('<')) {
      return _decodeEntities(input)
          .replaceAll(RegExp(r'\r\n?'), '\n')
          .trim();
    }
    final document = html_parser.parse(input);
    final root = document.body ?? document.documentElement;
    if (root == null) return '';
    final buffer = StringBuffer();
    void walk(dom.Node node) {
      if (node is dom.Text) {
        buffer.write(node.data);
        return;
      }
      if (node is! dom.Element) return;
      final tag = (node.localName ?? '').toLowerCase();
      if (tag == 'script' || tag == 'style' || tag == 'noscript') return;
      if (tag == 'a' && _isNavText(node.text.trim())) return;
      if (tag == 'br') {
        buffer.write('\n');
        return;
      }
      if (tag == 'img') {
        final src = node.attributes['src'] ??
            node.attributes['data-src'] ??
            '';
        if (src.isNotEmpty) {
          buffer.write(
            '\n[图片：${_resolveUrl(baseUrl, src, stripOptions: true)}]\n',
          );
        }
        return;
      }
      final block = const {
        'p', 'div', 'li', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
        'tr', 'blockquote', 'section', 'article', 'pre',
      }.contains(tag);
      if (block) buffer.write('\n');
      for (final child in node.nodes) {
        walk(child);
      }
      if (block) buffer.write('\n');
    }

    walk(root);
    final lines = buffer
        .toString()
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t ]+'), ' ').trim())
        .toList();
    final out = <String>[];
    var blank = true;
    for (final line in lines) {
      if (line.isEmpty) {
        if (!blank) out.add('');
        blank = true;
      } else {
        out.add(line);
        blank = false;
      }
    }
    while (out.isNotEmpty && out.last.isEmpty) {
      out.removeLast();
    }
    return out.join('\n').trim();
  }

  static String _decodeEntities(String text) {
    var decoded = text
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&amp;', '&');
    decoded = decoded.replaceAllMapped(
      RegExp(r'&#(\d+);'),
      (match) => String.fromCharCode(int.parse(match.group(1)!)),
    );
    decoded = decoded.replaceAllMapped(
      RegExp(r'&#x([0-9a-fA-F]+);'),
      (match) => String.fromCharCode(int.parse(match.group(1)!, radix: 16)),
    );
    return decoded;
  }
}

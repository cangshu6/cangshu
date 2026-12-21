import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
/// 不支持：webView 规则、登录表单自动化；Packages/Java 互操作
/// 常用子集（org.jsoup、java.lang/util/net、javax.crypto 等）
/// 由 shim 纯 JS 实现，见 [_jsPackagesShimTemplate]。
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

  /// 规则求值递归深度：{{模板}} 替换结果再求值、##后缀 @规则、
  /// @put 值规则等都会递归进 _evalItems，恶意/损坏规则可让
  /// 结果自引用无限递归爆栈，深度封顶后抛可读错误。
  int evalDepth = 0;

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
    next.evalDepth = evalDepth;
    return next;
  }

}

class LegadoEngine {
  LegadoEngine(this.store);

  final NovelStore store;

  HttpClient? _client;
  final Map<String, Map<String, String>> _headerCache = {};

  /// 最近一次详情页抓取结果。Legado 语义：tocUrl 为空或等于
  /// bookUrl 时目录就在详情页 body 里解析（不少 API 源详情 JSON
  /// 直接带全量章节），缓存下来避免 toc() 再抓一遍详情页，
  /// 也避免 POST 详情/一次性链接二次请求失效。
  ({String bookUrl, _Fetched fetched, int at})? _lastDetail;

  HttpClient get _http {
    final existing = _client;
    if (existing != null) return existing;
    final client = HttpClient(context: appSecurityContext);
    client.connectionTimeout = const Duration(seconds: 20);
    client.idleTimeout = const Duration(seconds: 30);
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
    if (text.length > 4 * 1024 * 1024) {
      throw const FormatException('URL 规格过长');
    }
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

    if (body.length > 16 * 1024 * 1024) {
      throw const FormatException('请求体过大');
    }
    final request = method == 'POST'
        ? await _http.postUrl(uri).timeout(const Duration(seconds: 20))
        : await _http.getUrl(uri).timeout(const Duration(seconds: 20));
    request.followRedirects = true;
    request.maxRedirects = 5;
    merged.forEach((name, value) {
      if (name.length > 256 || value.length > 16384) return;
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
    final HttpClientResponse response;
    try {
      response = await request.close().timeout(
            const Duration(seconds: 20),
          );
    } catch (_) {
      // 超时/失败后 abort，释放连接而不是留着占连接池。
      try {
        request.abort();
      } catch (_) {}
      rethrow;
    }
    // 声明长度就远超上限的响应（误抓视频/压缩包）直接拒，
    // 不把 20MB 读满再截断解析。
    if (response.contentLength > 64 * 1024 * 1024) {
      try {
        request.abort();
      } catch (_) {}
      throw const FormatException('响应过大（超过 64MB）');
    }
    // BytesBuilder 存字节：旧写法 List<int>.addAll 存 20MB
    // 响应约占 160MB 内存，是大目录/大正文页 OOM 闪退主因。
    final builder = BytesBuilder(copy: false);
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    await for (final chunk in response.timeout(
      const Duration(seconds: 20),
    )) {
      builder.add(chunk);
      if (builder.length > 20 * 1024 * 1024) {
        try {
          request.abort();
        } catch (_) {}
        break;
      }
      // 慢滴漏防护：每块都在 20s 内到达但永不结束时，
      // 总时长到顶即截断用已读部分，不无限挂住。
      if (DateTime.now().isAfter(deadline)) {
        try {
          request.abort();
        } catch (_) {}
        break;
      }
    }
    final chunks = builder.takeBytes();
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
    if (header.isEmpty || header.length > 256 * 1024) return const {};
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
    if (_headerCache.length >= 128) _headerCache.clear();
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
    // 从最后一个候选往前试，options 在末尾的概率最高；
    // 最多试 16 个，避免恶意 spec 里塞大量 ,{ 造成 O(n^2) 解析。
    final tried = candidates.length > 16
        ? candidates.sublist(candidates.length - 16)
        : candidates;
    for (final candidate in tried.reversed) {
      var tail = spec.substring(candidate + 1).trim();
      if (tail.toLowerCase().startsWith('%7b')) {
        try {
          tail = Uri.decodeComponent(tail).trim();
        } catch (_) {
          continue;
        }
      }
      if (tail.length > 256 * 1024) continue;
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
    if (text.length > 2 * 1024 * 1024) return text;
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
    if (expr.length > 200) return null;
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

  /// 校验一条规则求值结果能不能当 URL 规格用，能则返回补全后的
  /// 规格，不能返回空。tocUrl/chapterUrl/bookUrl 的规则结果并不
  /// 总是 URL：@js: 返回 result 对象、JSONPath 取到整个对象时
  /// 结果是整段 JSON，init 作用域不对时也可能回整页内容——
  /// 这些在 Legado 里等价于「没有独立目录地址」，绝不能当 URL
  /// 请求（真机报过 URL 不合法：{"data":{...}} 整段详情 JSON）。
  /// 相对路径、?query、//host、带 ,{options} 的规格都放行。
  static String _validUrlSpec(String base, String candidate) {
    var trimmed = candidate.trim();
    // JS 返回带包裹引号的 URL（"'https://…'"）剥掉再校验。
    if (trimmed.length >= 2 &&
        ((trimmed.startsWith("'") && trimmed.endsWith("'")) ||
            (trimmed.startsWith('"') && trimmed.endsWith('"')))) {
      trimmed = trimmed.substring(1, trimmed.length - 1).trim();
    }
    if (trimmed.length > 262144) return '';
    // 多行结果（模板字符串带换行等）逐行试，取首个合法行。
    if (trimmed.contains('\n')) {
      for (final line in trimmed.split('\n')) {
        final valid = _validUrlSpec(base, line);
        if (valid.isNotEmpty) return valid;
      }
      return '';
    }
    if (trimmed.isEmpty || trimmed.length > 4096) return '';
    // JSON / HTML / 未替换模板，一眼不是 URL。
    if (trimmed.startsWith('{') ||
        trimmed.startsWith('[') ||
        trimmed.startsWith('<')) {
      return '';
    }
    final parsed = _parseUrlSpec(trimmed);
    var url = parsed.url.trim();
    if (url.isEmpty) return '';
    if (RegExp(r'''["'<>\\^`{|}]''').hasMatch(url)) return '';
    // 空格只放行长得像 URL 的（路径含空格会被编码），
    // 纯文本标题之类带空格的直接拒。
    final urlish = url.startsWith('http://') ||
        url.startsWith('https://') ||
        url.startsWith('//') ||
        url.startsWith('/') ||
        url.startsWith('./') ||
        url.startsWith('../') ||
        url.startsWith('?');
    if (url.contains(RegExp(r'\s')) && !urlish) return '';
    // 没写协议头的域名写法 www.x.com/toc 补 https://，
    // toc.html 这类相对文件名不在域名后缀表里，不误伤。
    if (!urlish &&
        RegExp(
          r'^[\w-]+(\.[\w-]+)*\.(com|cn|net|org|io|cc|top|xyz|vip|me|info|site|online|fun|club|shop|tv|mobi|asia|wang|ren|link|live|pro|biz)(/.*)?$',
          caseSensitive: false,
        ).hasMatch(url)) {
      url = 'https://$url';
    }
    final resolved = _resolveUrl(
      base,
      parsed.options.isEmpty
          ? url
          : '$url,${jsonEncode(parsed.options)}',
    );
    final uri = _safeUri(_parseUrlSpec(resolved).url);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return '';
    }
    return resolved;
  }

  /// 两条 URL 规格是否指向同一页（选项不同视为不同页：
  /// 同地址 POST 不同 body 是两个请求，不能合并）。
  static bool _sameUrlSpec(String a, String b) {
    if (a.trim().isEmpty || b.trim().isEmpty) return false;
    if (_pageKey(a) != _pageKey(b)) return false;
    return jsonEncode(_parseUrlSpec(a.trim()).options) ==
        jsonEncode(_parseUrlSpec(b.trim()).options);
  }

  /// 宽松 JSON：容忍单引号字符串、无引号键、尾逗号。
  static Object? _looseJson(String text) {
    // 体量/嵌套深度封顶：jsonDecode 深嵌套递归爆栈、超大文本
    // 整段解析 OOM，都按非 JSON 处理而不是闪退。
    if (text.length > 24 * 1024 * 1024) return null;
    if (NovelStore.jsonNestingTooDeep(text)) return null;
    var trimmed = text.trim();
    if (trimmed.startsWith('\uFEFF')) trimmed = trimmed.substring(1).trim();
    if (trimmed.isEmpty) return null;
    // JSONP 包裹：callback({...}); / callback([...])，目录/搜索 API 常见。
    // 只在开头 128 字内出现 '(' 时才跑贪婪正则，避免大文本回溯。
    final parenAt = trimmed.indexOf('(');
    final jsonp = parenAt > 0 && parenAt < 128
        ? RegExp(r'^[\w$.]+\s*\(([\s\S]*)\)\s*;?$')
            .firstMatch(trimmed)
        : null;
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

  static final RegExp _identStartRe = RegExp(r'[A-Za-z_$]');
  static final RegExp _identCharRe = RegExp(r'[\w$]');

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
      } else if (_identStartRe.hasMatch(char)) {
        final start = i;
        while (i < text.length && _identCharRe.hasMatch(text[i])) {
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
      // 广度封顶：目录/书单结果异常巨大时逐项跑字段规则会卡死，
      // 5 万项已远超真实章节数。
      if (out.length >= 50000) return;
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
    if (need.payload.length > 1024 * 1024) {
      throw const FormatException('JS 异步数据请求过大');
    }
    // 缓存条数封顶：每轮重跑 JS 都把全部缓存注入 shim，
    // 无上限增长会让脚本体积与内存一起爆。
    if (ctx.ajaxCache.length > 64) ctx.ajaxCache.clear();
    if (ctx.getStringCache.length > 256) ctx.getStringCache.clear();
    if (ctx.md5Cache.length > 256) ctx.md5Cache.clear();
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
        final (rule, content) = _needRuleContent(need.payload, ctx);
        final value = await _evalFirstAsync(rule, content, ctx.fork());
        ctx.getStringCache[need.payload] = value;
      case 'GETSTRINGLIST':
        final (rule, content) = _needRuleContent(need.payload, ctx);
        final items = await _evalItemsAsync(rule, content, ctx.fork());
        ctx.getStringCache['LIST:${need.payload}'] = jsonEncode(
          [for (final item in items) _itemToString(item, ctx)],
        );
      case 'GETELEMENTS':
        final (rule, content) = _needRuleContent(need.payload, ctx);
        final items = _flattenListItems(
          await _evalItemsAsync(rule, content, ctx.fork()),
        );
        ctx.getStringCache['ELEMENTS:${need.payload}'] = jsonEncode([
          for (final item in items)
            if (item is Map || item is List || item is num || item is bool)
              item
            else
              _itemToString(item, ctx),
        ]);
      default:
        throw FormatException('不支持的 JS 能力：${need.kind}');
    }
  }

  /// java.getString/getElements 的 need payload：普通规则原文，
  /// 或  + JSON{rule, content}（脚本先 java.setContent
  /// 或传了第二参内容时，规则要在那份内容上求值，Legado 语义）。
  (String, dynamic) _needRuleContent(String payload, _Ctx ctx) {
    if (payload.startsWith('\u0001')) {
      final decoded = _looseJson(payload.substring(1));
      if (decoded is Map && decoded['rule'] != null) {
        return ('${decoded['rule']}', decoded['content']);
      }
    }
    return (payload, ctx.currentContent);
  }

  /// init 规则（ruleBookInfo.init / ruleToc.init，Legado 语义）：
  /// 先在页面内容上求值，结果替换为后续字段/chapterList 的
  /// 作用域。@js: 里 java.ajax 拉目录接口、JSONPath 取
  /// $.data、CSS 选容器都走这里；不执行 init 时 chapterList
  /// 在详情 JSON 上匹配 0 项。单结果取该项，多结果保留整表
  /// （JSONPath [*] / CSS 多元素时 chapterList 再在其上选）；
  /// init 无结果时回退原内容（部分源 init 只是预处理）。
  /// 与 chapterList 共用 ctx，@put 变量、ajax 缓存、source.put
  /// 都能传下去。
  Future<dynamic> _applyInitRule(
    String init,
    dynamic content,
    _Ctx ctx,
  ) async {
    if (init.trim().isEmpty) return content;
    final scoped = await _evalItemsAsync(init, content, ctx);
    if (scoped.isEmpty) return content;
    return scoped.length == 1 ? scoped.first : scoped;
  }

  /// JS 里 book 对象的 Legado 字段名（origin/coverUrl/
  /// latestChapterTitle 等），toc init/chapterList 的 @js:
  /// 常拿 book.bookUrl/book.origin 拼目录接口。
  static Map<String, dynamic> _bookJsMap(BookSource source, NovelBook book) {
    return {
      ...book.toJson(),
      'origin': _sourceBaseUrl(source),
      'originName': book.sourceName,
      'coverUrl': book.cover,
      'latestChapterTitle': book.lastChapter,
      'totalChapterNum': book.knownChapterCount,
    };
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
    if (item is Map || item is List) {
      try {
        return jsonEncode(item);
      } catch (_) {
        return '';
      }
    }
    return '$item';
  }

  // ================= 规则引擎（同步核心） =================

  List<dynamic> _evalItems(String rule, dynamic content, _Ctx ctx) {
    if (rule.length > 2 * 1024 * 1024) {
      throw const FormatException('规则过长');
    }
    if (ctx.evalDepth >= 48) {
      throw const FormatException('规则嵌套过深（模板/后缀自引用？）');
    }
    ctx.evalDepth++;
    try {
      final items = _evalItemsInner(rule, content, ctx);
      return items.length > 50000 ? items.sublist(0, 50000) : items;
    } finally {
      ctx.evalDepth--;
    }
  }

  List<dynamic> _evalItemsInner(String rule, dynamic content, _Ctx ctx) {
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
    var guard = 0;
    while (true) {
      if (++guard > 64) return text;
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
                : [for (final v in values.take(10000)) _itemToString(v, ctx)];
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

    // 单花括号模板 {$.path} / {@@规则}：替换后是纯文本/URL
    // 直接返回（与 {{}} 模板同理），不拿去当 CSS 选择器。
    if ((text.contains(r'{$.') || text.contains('{@@')) &&
        !text.contains('{{')) {
      final replaced =
          _replaceSingleBraceTemplates(text, _jsInput(content, ctx), ctx);
      if (replaced.trim() != text.trim()) return [replaced];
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
    if (!text.contains('@') &&
        !text.contains(' ') &&
        !text.startsWith('.') &&
        !text.startsWith('#') &&
        !RegExp(r'^(class|tag|id|text)\.').hasMatch(text) &&
        RegExp(r'^[\w$-]+(\.[\w$-]+)*(\[.*\])?$').hasMatch(text)) {
      // JSON 内容上的裸字段路径，如 data.chapters[*] / name。
      // 内容是 JSON 字符串（详情/目录接口原文）时同样适用，
      // 不然会误走 CSS 选择器匹配 0 项。
      var isJsonContent = content is Map || content is List;
      if (!isJsonContent && content is String) {
        final head = content.trimLeft();
        if (head.startsWith('{') || head.startsWith('[')) {
          final parsed = _looseJson(content);
          isJsonContent = parsed is Map || parsed is List;
        }
      }
      if (isJsonContent) {
        final values = _evalJsonPath('\$.$text', content);
        if (values.isNotEmpty) return values;
      }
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
    var templates = 0;
    while (i < text.length) {
      if (++templates > 200) {
        buffer.write(text.substring(i));
        break;
      }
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
      buffer.write(_evalTemplateExpr(code, input, ctx));
      i = end;
    }
    return buffer.toString();
  }

  /// {{...}} 模板表达式求值。Legado/PureRead 语义
  /// （legado_mustache_resolver.dart evaluateMustacheExpression）：
  /// {{$.data.id}} / {{@json:...}} / {{@css:...}} / {{@@规则}}
  /// 是**规则**不是 JS，在当前内容上按 JSONPath/CSS 求值，
  /// 无匹配返回空串；其余才是 JS 表达式。当 JS 跑 $.data.id
  /// 会因 $ 未定义抛错，整条 tocUrl/bookUrl 模板随之失效。
  String _evalTemplateExpr(String code, dynamic input, _Ctx ctx) {
    final lower = code.toLowerCase();
    String? rule;
    if (code.startsWith(r'$.') ||
        code.startsWith(r'$[') ||
        lower.startsWith('@json:') ||
        lower.startsWith('@css:') ||
        lower.startsWith('@xpath:')) {
      rule = code;
    } else if (code.startsWith('@@')) {
      rule = code.substring(2).trim();
    } else if (code.startsWith('@') && !lower.startsWith('@js:')) {
      rule = code.substring(1).trim();
    }
    if (rule != null) {
      try {
        final values = _evalItems(rule, input, ctx.fork());
        return values.isEmpty ? '' : _itemToString(values.first, ctx);
      } on _JsNeed {
        rethrow;
      } catch (_) {
        return '';
      }
    }
    final jsCode =
        lower.startsWith('@js:') ? code.substring(4).trim() : code;
    return '${_runJs(jsCode, input, ctx) ?? ''}';
  }

  /// 单花括号模板 {$.path} / {@@规则}（PureRead
  /// resolveSingleBraceTemplates）：URL/字段模板里嵌 JSONPath，
  /// 无匹配替换为空串。{{...}} 双花括号不在此处理。
  String _replaceSingleBraceTemplates(
    String text,
    dynamic input,
    _Ctx ctx,
  ) {
    return text.replaceAllMapped(
      RegExp(r'\{(\$\.[^{}]*|@@[^{}]*)\}'),
      (match) => _evalTemplateExpr(match.group(1)!.trim(), input, ctx),
    );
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
    if (values.length > 50000) values = values.sublist(0, 50000);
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
      // 灾难性回溯/超长模式跳过该组替换，不让一条规则卡死整章。
      if (pattern.length > 4000 || NovelStore.isRiskyRegex(pattern)) {
        continue;
      }
      RegExp regex;
      try {
        regex = RegExp(pattern, multiLine: true, dotAll: true);
      } catch (_) {
        continue;
      }
      final isLastPair = i + 3 >= parts.length;
      result = [
        for (final value in result.take(50000))
          if (value.length > 8 * 1024 * 1024)
            value
          else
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
    if (pattern.length > 4000 || NovelStore.isRiskyRegex(pattern)) {
      throw const FormatException('正则规则过于复杂，已拒绝执行');
    }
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
    if (content is Map || content is List) {
      return _jsSafeValue(content, ctx, 0);
    }
    return _itemToString(content, ctx);
  }

  /// JS 入参净化：元素转 HTML 字符串、Map 键转字符串，
  /// 深度/广度封顶。init 选出元素表、JSONPath 结果混排时
  /// 直接 jsonEncode 会抛 JsonUnsupportedObjectError。
  dynamic _jsSafeValue(dynamic value, _Ctx ctx, int depth) {
    if (value == null || value is String || value is bool) return value;
    if (value is num) return value.isFinite ? value : 0;
    if (depth > 32) return '';
    if (value is List) {
      return [
        for (final item in value.take(10000))
          _jsSafeValue(item, ctx, depth + 1),
      ];
    }
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final entry in value.entries.take(10000)) {
        out['${entry.key}'] = _jsSafeValue(entry.value, ctx, depth + 1);
      }
      return out;
    }
    return _itemToString(value, ctx);
  }

  // ================= CSS / JSoup 链式规则 =================

  /// 链式：.class@tag.a@text / class.item.0@href / id.content@html。
  /// 按 @ 分段（跳过括号/引号内），前段选元素，后段取属性或继续选。
  List<dynamic> _evalCssChain(String rule, dynamic content, _Ctx ctx) {
    final segments = _splitSegments(rule);
    if (segments.isEmpty) return const [];
    // init 选出多个元素时作用域是元素表，链式规则逐个容器选。
    var current = <dynamic>[
      if (content is List &&
          content.isNotEmpty &&
          content.every((e) => e is dom.Element || e is dom.Document))
        ...content
      else
        content,
    ];
    for (final segment in segments.take(64)) {
      final next = <dynamic>[];
      for (final item in current) {
        next.addAll(_applySegment(segment, item, ctx));
        if (next.length >= 50000) break;
      }
      current = next.length > 50000 ? next.sublist(0, 50000) : next;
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
    while (selector.endsWith(']') && indexSpecs.length < 16) {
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
      for (final part in spec.substring(1).split(',').take(1000)) {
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
      final step =
          bounds.length > 2 ? int.tryParse(bounds[2].trim()) ?? 1 : 1;
      start = normalize(start).clamp(0, list.length);
      end = normalize(end).clamp(0, list.length);
      if (step == 0) return const [];
      if (step > 0) {
        return [
          for (var i = start; i < end; i += step) list[i],
        ];
      }
      var from = bounds[0].trim().isEmpty ? list.length - 1 : start;
      if (from > list.length - 1) from = list.length - 1;
      return [
        for (var i = from; i >= end && i >= 0; i += step) list[i],
      ];
    }
    final out = <dynamic>[];
    for (final part in spec.split(',').take(1000)) {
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
      trailingIndex = int.tryParse(indexMatch.group(1)!);
      if (trailingIndex != null) {
        selector = selector.substring(0, indexMatch.start);
      }
    }

    List<dom.Element> found;
    if (selector.startsWith('text.')) {
      final needle = selector.substring(5);
      found = _allElements(item)
          .where((element) => _ownText(element).contains(needle))
          .toList();
      // 只留最深层匹配，避免祖先元素一并命中。
      // 旧写法两两比对是 O(n^2)：大页面 text. 命中上万元素时
      // 直接卡死。改为标记所有命中元素的祖先，O(n*depth)。
      final foundSet = found.toSet();
      final hasMatchedDescendant = <dom.Element>{};
      for (final element in found) {
        var parent = element.parent;
        while (parent != null) {
          if (foundSet.contains(parent)) {
            hasMatchedDescendant.add(parent);
          }
          parent = parent.parent;
        }
      }
      found = found
          .where((element) => !hasMatchedDescendant.contains(element))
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
  List<dom.Element> _queryCssInner(dom.Node root, String css,
      [int depth = 0]) {
    if (depth > 16 || css.length > 4000) {
      throw FormatException('选择器不支持：$css');
    }
    final pseudos = <(String, String)>[];
    var base = css;
    while (pseudos.length < 32) {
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
      for (final part in _splitSelectorGroups(css).take(64)) {
        for (final element in _queryCssInner(root, part, depth + 1)) {
          if (seen.add(element)) out.add(element);
          if (out.length >= 50000) return out;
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
          .where((element) => _matchesPseudo(element, name, arg, depth))
          .toList();
    }
    return results.length > 50000 ? results.sublist(0, 50000) : results;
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

  bool _matchesPseudo(dom.Element element, String name, String arg,
      [int depth = 0]) {
    switch (name) {
      case 'has':
        return _hasDescendant(element, arg, depth);
      case 'not':
        // :not(简单选择器)：自身不匹配；含组合符时按后代不存在处理。
        if (RegExp(r'[\s>+~]').hasMatch(arg.trim())) {
          return !_hasDescendant(element, arg, depth);
        }
        return !_selfMatches(element, arg.trim()) &&
            _queryCssInner(element, arg.trim(), depth + 1)
                .where((found) => identical(found, element))
                .isEmpty;
      case 'contains':
        return element.text.contains(_unquote(arg));
      case 'containsOwn':
        return _ownText(element).contains(_unquote(arg));
      case 'matches':
        final pattern = _unquote(arg);
        if (pattern.length > 4000 || NovelStore.isRiskyRegex(pattern)) {
          return false;
        }
        try {
          final text = element.text;
          return RegExp(pattern)
              .hasMatch(text.length > 262144 ? text.substring(0, 262144) : text);
        } catch (_) {
          return false;
        }
      default:
        return true;
    }
  }

  /// :has(相对选择器)：> 子元素 / + 相邻兄弟 / ~ 后续兄弟 / 默认后代。
  bool _hasDescendant(dom.Element element, String arg, [int depth = 0]) {
    var selector = arg.trim();
    if (selector.isEmpty) return false;
    if (selector.startsWith('>')) {
      selector = selector.substring(1).trim();
      return element.children.any(
        (child) =>
            _selfMatches(child, selector) ||
            _queryCssInner(child, selector, depth + 1)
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
    return _queryCssInner(element, selector, depth + 1)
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

  List<dom.Element> _allElements(dynamic item) {
    final root = _asNode(item);
    if (root == null) return const [];
    return _queryAll(root, '*');
  }

  static List<dom.Element> _queryAll(dom.Node root, String css) {
    final List<dom.Element> all;
    if (root is dom.Element) {
      all = root.querySelectorAll(css);
    } else if (root is dom.Document) {
      all = root.querySelectorAll(css);
    } else {
      return const [];
    }
    return all.length > 50000 ? all.sublist(0, 50000) : all;
  }

  /// HTML 标签嵌套深度粗估（跳过注释/脚本样式粗略处理）：
  /// 数万层嵌套 div 的页面，html 包的 text/outerHtml 递归
  /// 序列化会爆栈；深度异常直接按无内容处理而不是闪退。
  static bool _htmlTooDeep(String html) {
    const voidTags = {
      'area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input',
      'link', 'meta', 'param', 'source', 'track', 'wbr',
    };
    // HTML 隐含关闭：<p>段1<p>段2、<li>项1<li>项2 不写闭合标签
    // 是小说站常态，只数开标签会把长章节误判成深嵌套。
    // 用标签栈模拟自动关闭再量深度。
    const autoClose = <String, Set<String>>{
      'li': {'li', 'p'},
      'dt': {'dt', 'dd', 'p'},
      'dd': {'dt', 'dd', 'p'},
      'tr': {'tr', 'td', 'th'},
      'td': {'td', 'th'},
      'th': {'td', 'th'},
      'option': {'option'},
      'p': {'p'},
    };
    const blockTags = {
      'address', 'article', 'aside', 'blockquote', 'div', 'dl',
      'fieldset', 'figure', 'footer', 'form', 'h1', 'h2', 'h3',
      'h4', 'h5', 'h6', 'header', 'hr', 'main', 'nav', 'ol',
      'pre', 'section', 'table', 'ul',
    };
    final stack = <String>[];
    var i = 0;
    while (i < html.length) {
      final lt = html.indexOf('<', i);
      if (lt < 0) break;
      final gt = html.indexOf('>', lt + 1);
      if (gt < 0) break;
      // 单个标签超长（巨型属性）跳过计数，避免把文本里的 < 当标签。
      if (gt - lt > 8192) {
        i = lt + 1;
        continue;
      }
      final inside = html.substring(lt + 1, gt).trim();
      i = gt + 1;
      if (inside.isEmpty || inside.startsWith('!') || inside.startsWith('?')) {
        continue;
      }
      if (inside.startsWith('/')) {
        final name =
            inside.substring(1).trim().split(RegExp(r'\s')).first.toLowerCase();
        // 只在栈顶附近找闭合对应，避免深栈下逐标签 O(depth) 扫描。
        var at = -1;
        final floor = stack.length > 128 ? stack.length - 128 : 0;
        for (var k = stack.length - 1; k >= floor; k--) {
          if (stack[k] == name) {
            at = k;
            break;
          }
        }
        if (at >= 0) stack.length = at;
        continue;
      }
      if (inside.endsWith('/')) continue;
      final name = inside.split(RegExp(r'\s')).first.toLowerCase();
      if (voidTags.contains(name)) continue;
      final closes = autoClose[name] ??
          (blockTags.contains(name) ? const {'p'} : const <String>{});
      while (stack.isNotEmpty && closes.contains(stack.last)) {
        stack.removeLast();
      }
      stack.add(name);
      if (stack.length > 3000) return true;
    }
    return false;
  }

  /// 内容归一为 DOM 节点：Element/Document 原样，
  /// 字符串按 HTML 解析（JSON 字符串不走这里）。
  dom.Node? _asNode(dynamic item) {
    if (item is dom.Document) return item;
    if (item is dom.Element) return item;
    if (item is String) {
      if (item.trim().isEmpty || item.length > 24 * 1024 * 1024) {
        return null;
      }
      if (_htmlTooDeep(item)) return null;
      return html_parser.parse(item);
    }
    return null;
  }

  dom.Element? _asElement(dynamic item) {
    if (item is dom.Element) return item;
    if (item is dom.Document) return item.body ?? item.documentElement;
    if (item is String && item.contains('<')) {
      if (item.length > 24 * 1024 * 1024 || _htmlTooDeep(item)) {
        return null;
      }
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

  /// 最近一次 JSONPath 逐段节点概况（目录为空时拼进诊断，
  /// 一眼看出卡在哪一段：中间段 0 项还是过滤段 0 项）。
  String _lastJsonPathDebug = '';

  static String _jsonNodeSummary(List<dynamic> nodes) {
    if (nodes.isEmpty) return '0项';
    String one(dynamic node) {
      if (node is Map) return '对象${node.length}键';
      if (node is List) return '数组${node.length}';
      if (node is String) return '文本${node.length}字';
      return '$node';
    }
    if (nodes.length == 1) return one(nodes.first);
    final head = nodes.take(3).map(one).join('/');
    return '${nodes.length}项($head${nodes.length > 3 ? '…' : ''})';
  }

  /// 字段取值（Jayway 不定路径）：节点是数组时逐元素取字段，
  /// 嵌套数组递归映射（$.data.data 中间段是数组/数组套数组
  /// 都能穿过去）；length 对数组/字符串取长度。值是
  /// false/0/空数组也保留，只有缺失/null 才算没取到。
  static List<dynamic> _jsonFieldValues(dynamic node, String name) {
    // 显式栈迭代代替递归：JSON 嵌套数组深度由站点数据决定，
    // 递归版在深嵌套时爆栈。保持深度优先的原有顺序。
    final out = <dynamic>[];
    final stack = <dynamic>[node];
    var visited = 0;
    while (stack.isNotEmpty) {
      if (out.length >= 50000 || ++visited > 200000) break;
      final current = stack.removeLast();
      if (name == 'length' && current is List) {
        out.add(current.length);
      } else if (name == 'length' && current is String) {
        out.add(current.length);
      } else if (current is Map) {
        final value = current[name];
        if (value != null) out.add(value);
      } else if (current is List) {
        for (var i = current.length - 1; i >= 0; i--) {
          stack.add(current[i]);
        }
      }
    }
    return out;
  }

  /// $.a.b[0].c / $..name / [*] / ['key'] / [-1] /
  /// [?(@.x=='y')] 简单过滤。
  List<dynamic> _evalJsonPath(String path, dynamic content) {
    dynamic root = content;
    if (root is String) {
      root = _looseJson(root);
      if (root == null) {
        _lastJsonPathDebug = '根→非JSON';
        return const [];
      }
    }
    var text = path.trim();
    if (text == r'$') {
      _lastJsonPathDebug = '根→${_jsonNodeSummary([root])}';
      return [root];
    }
    if (!text.startsWith(r'$')) text = '\$.$text';
    var current = <dynamic>[root];
    final segments = <String>['根→${_jsonNodeSummary(current)}'];
    void note(String label) =>
        segments.add('$label→${_jsonNodeSummary(current)}');
    var i = 1;
    var steps = 0;
    while (i < text.length) {
      if (current.isEmpty || ++steps > 256) break;
      if (current.length > 50000) current = current.sublist(0, 50000);
      if (text.startsWith('..', i)) {
        i += 2;
        if (i < text.length && text[i] == '*') {
          i++;
          current = [
            for (final node in current) ..._descendantValues(node),
          ];
          note('..*');
          continue;
        }
        if (i < text.length && text[i] == '[') {
          // $..['name'] / $..[0] / $..[?(...)]：自有+后代节点
          // 逐个套括号段（Jayway 递归语义）。
          final close = _matchingBracket(text, i);
          if (close < 0) break;
          final inner = text.substring(i + 1, close).trim();
          i = close + 1;
          final pool = <dynamic>[
            for (final node in current) node,
            for (final node in current) ..._descendantValues(node),
          ];
          current = _applyJsonBracket(pool, inner);
          note('..[$inner]');
          continue;
        }
        final name = _readPathName(text, i);
        if (name.isEmpty) break;
        i += name.length;
        current = [
          for (final node in current) ..._recursiveFind(node, name),
        ];
        note('..$name');
      } else if (text[i] == '.') {
        i++;
        if (i < text.length && text[i] == '*') {
          i++;
          current = [
            for (final node in current) ..._childValues(node),
          ];
          note('.*');
          continue;
        }
        final name = _readPathName(text, i);
        if (name.isEmpty) break;
        i += name.length;
        // Jayway 不定路径语义：中间段是数组时逐元素取字段，
        // 嵌套数组递归（见 _jsonFieldValues）。
        current = [
          for (final node in current) ..._jsonFieldValues(node, name),
        ];
        note('.$name');
      } else if (text[i] == '[') {
        final close = _matchingBracket(text, i);
        if (close < 0) break;
        final inner = text.substring(i + 1, close).trim();
        i = close + 1;
        current = _applyJsonBracket(current, inner);
        note('[$inner]');
      } else {
        break;
      }
    }
    _lastJsonPathDebug = segments.join(' › ');
    return current;
  }

  static String _readPathName(String text, int start) {
    // 字段名可含中文等非 ASCII（$.章节列表），读到 . 或 [ 为止。
    var i = start;
    while (i < text.length &&
        text[i] != '.' &&
        text[i] != '[' &&
        text[i] != ']' &&
        text[i].trim().isNotEmpty) {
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
    // 并集键 $['a','b']。
    if (inner.startsWith("'") || inner.startsWith('"')) {
      final names = [
        for (final match
            in RegExp(r'''["']([^"']*)["']''').allMatches(inner).take(64))
          match.group(1)!,
      ];
      return [
        for (final node in current)
          for (final name in names) ..._jsonFieldValues(node, name),
      ];
    }
    // 脚本下标 [(@.length-1)] / [(@.length)]。
    final script = RegExp(r'^\(\s*@\.length\s*([+-]\s*\d+)?\s*\)$')
        .firstMatch(inner);
    if (script != null) {
      final delta =
          int.tryParse((script.group(1) ?? '0').replaceAll(' ', '')) ?? 0;
      return [
        for (final node in current)
          if (node is List &&
              node.length + delta >= 0 &&
              node.length + delta < node.length)
            node[node.length + delta],
      ];
    }
    if (inner.startsWith('?(') && inner.endsWith(')')) {
      final condition = inner.substring(2, inner.length - 1).trim();
      final out = <dynamic>[];
      for (final node in current) {
        // 标准语义：数组逐元素过滤，单对象对自身过滤。
        final direct = node is List ? node : [node];
        final matched = [
          for (final candidate in direct)
            if (_jsonFilterMatches(condition, candidate)) candidate,
        ];
        if (matched.isNotEmpty) {
          out.addAll(matched);
          continue;
        }
        // 直接过滤 0 项时展开再试：不少 API 源 $.data.data
        // 是对象（按卷/按 id 分组）或数组套数组，章节对象
        // 在值集合/内层数组里，PureRead/Legado 能出目录靠的
        // 就是这层展开。递归收集子节点（中间层对象/数组
        // 本身也参与，谓词对不上自然落选），深度封顶防爆。
        final expanded = <dynamic>[];
        final seen = <dynamic>{};
        // 迭代收集（深度<=4 与原语义一致），广度封顶防整表展开 OOM。
        final stack = <(dynamic, int)>[(node, 0)];
        while (stack.isNotEmpty && expanded.length < 50000) {
          final (value, depth) = stack.removeLast();
          if (depth > 4) continue;
          final children = value is Map
              ? value.values.toList()
              : value is List
                  ? value
                  : const <dynamic>[];
          for (var i = children.length - 1; i >= 0; i--) {
            final child = children[i];
            if (seen.add(child)) expanded.add(child);
            stack.add((child, depth + 1));
          }
        }
        out.addAll([
          for (final candidate in expanded)
            if (_jsonFilterMatches(condition, candidate)) candidate,
        ]);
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

  /// JSONPath 过滤 [?(...)]：&& / || 组合，@.a.b / @['a'] /
  /// @ 本身，== != > >= < <= =~ !~ contains in nin，
  /// 字面量可为引号串/数字/true/false/null/[列表]，裸
  /// @.field 表示存在且非空。Jayway 常用子集。
  static bool _jsonFilterMatches(String condition, dynamic candidate,
      [int depth = 0]) {
    if (depth > 32 || condition.length > 4000) return false;
    for (final orPart in _splitFilterTop(condition, '||').take(64)) {
      var ok = true;
      for (final term in _splitFilterTop(orPart, '&&').take(64)) {
        if (!_jsonFilterTerm(term.trim(), candidate, depth)) {
          ok = false;
          break;
        }
      }
      if (ok) return true;
    }
    return false;
  }

  static List<String> _splitFilterTop(String text, String separator) {
    final parts = <String>[];
    var depth = 0;
    String? quote;
    var start = 0;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        if (char == r'\') i++;
        if (i < text.length && text[i] == quote) quote = null;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '[' || char == '(') {
        depth++;
      } else if (char == ']' || char == ')') {
        if (depth > 0) depth--;
      } else if (depth == 0 && text.startsWith(separator, i)) {
        parts.add(text.substring(start, i));
        i += separator.length - 1;
        start = i + 1;
      }
    }
    parts.add(text.substring(start));
    return parts;
  }

  static bool _jsonFilterTerm(String term, dynamic candidate,
      [int depth = 0]) {
    var text = term.trim();
    if (text.startsWith('(') && text.endsWith(')')) {
      return _jsonFilterMatches(
        text.substring(1, text.length - 1),
        candidate,
        depth + 1,
      );
    }
    var negate = false;
    if (text.startsWith('!') && !text.startsWith('!=')) {
      negate = true;
      text = text.substring(1).trim();
    }
    final match = RegExp(
      r'^@((?:\.[^\s=!<>~]+|\[[^\]]*\])*)\s*'
      r'(==|!=|>=|<=|=~|!~|>|<|contains|in|nin)?\s*(.*)$',
      dotAll: true,
    ).firstMatch(text);
    if (match == null) return false;
    final pathPart = match.group(1) ?? '';
    final op = match.group(2);
    final rawLiteral = (match.group(3) ?? '').trim();
    dynamic actual = candidate;
    var exists = true;
    for (final segment in RegExp(r'\.([^\.\[]+)|\[([^\]]*)\]')
        .allMatches(pathPart)) {
      final key = (segment.group(1) ??
              (segment.group(2) ?? '').replaceAll(RegExp(r'''^["']|["']$'''), ''))
          .trim();
      if (actual is Map && actual.containsKey(key)) {
        actual = actual[key];
      } else if (actual is List && key == 'length') {
        actual = actual.length;
      } else if (actual is String && key == 'length') {
        actual = actual.length;
      } else if (actual is List && int.tryParse(key) != null) {
        final index = int.parse(key);
        if (index < 0 || index >= actual.length) {
          exists = false;
          break;
        }
        actual = actual[index];
      } else if (actual is List) {
        // @.a.b 中 a 是数组：逐元素取 b（不定路径映射），
        // 单值拆包、多值保留表供 == 任一匹配。
        final values = _jsonFieldValues(actual, key);
        if (values.isEmpty) {
          exists = false;
          break;
        }
        actual = values.length == 1 ? values.first : values;
      } else {
        exists = false;
        break;
      }
    }
    bool result;
    if (op == null) {
      result = exists && actual != null && '$actual'.isNotEmpty;
    } else if (!exists) {
      result = op == '!=' || op == 'nin';
    } else {
      final literal = _jsonLiteral(rawLiteral);
      result = switch (op) {
        '==' => actual is List && literal is! List
            ? actual.any((e) => _jsonLooseEquals(e, literal))
            : _jsonLooseEquals(actual, literal),
        '!=' => actual is List && literal is! List
            ? !actual.any((e) => _jsonLooseEquals(e, literal))
            : !_jsonLooseEquals(actual, literal),
        '>' => _jsonCompare(actual, literal) > 0,
        '>=' => _jsonCompare(actual, literal) >= 0,
        '<' => _jsonCompare(actual, literal) < 0,
        '<=' => _jsonCompare(actual, literal) <= 0,
        '=~' => _jsonRegexMatch(actual, rawLiteral),
        '!~' => !_jsonRegexMatch(actual, rawLiteral),
        'contains' => actual is List
            ? actual.any((e) => _jsonLooseEquals(e, literal))
            : '$actual'.contains('$literal'),
        'in' => literal is List &&
            literal.any((e) => _jsonLooseEquals(actual, e)),
        'nin' => !(literal is List &&
            literal.any((e) => _jsonLooseEquals(actual, e))),
        _ => false,
      };
    }
    return negate ? !result : result;
  }

  static dynamic _jsonLiteral(String raw) {
    final text = raw.trim();
    if (text.length >= 2 &&
        ((text.startsWith("'") && text.endsWith("'")) ||
            (text.startsWith('"') && text.endsWith('"')))) {
      return text.substring(1, text.length - 1);
    }
    final lower = text.toLowerCase();
    if (lower == 'true') return true;
    if (lower == 'false') return false;
    if (lower == 'null') return null;
    final number = num.tryParse(text);
    if (number != null) return number;
    if (text.startsWith('[')) {
      final parsed = _looseJson(text.replaceAll("'", '"'));
      if (parsed is List) return parsed;
    }
    return text;
  }

  /// 布尔形态归一：true/false、1/0、"true"/"false"/"1"/"0"
  /// 都认。API 源 volume 字段常是 0/1 或字符串，规则却写
  /// [?(@.volume==false)]，严格比较会整表 0 项。
  static bool? _boolLike(dynamic value) {
    if (value is bool) return value;
    if (value is num) {
      if (value == 0) return false;
      if (value == 1) return true;
      return null;
    }
    if (value is String) {
      switch (value.trim().toLowerCase()) {
        case 'true':
        case '1':
          return true;
        case 'false':
        case '0':
          return false;
      }
    }
    return null;
  }

  static bool _isBoolForm(dynamic value) =>
      value is bool ||
      (value is String &&
          const {'true', 'false'}.contains(value.trim().toLowerCase()));

  static bool _jsonLooseEquals(dynamic a, dynamic b) {
    if (a == null || b == null) return a == null && b == null;
    // 任一侧是布尔形态（bool 或 "true"/"false"）时按布尔比：
    // false==0=="false"、true==1=="true" 互通。两侧纯数字/
    // 纯数字串不走这里，避免 1 与普通字段误等。
    if (_isBoolForm(a) || _isBoolForm(b)) {
      final ba = _boolLike(a);
      final bb = _boolLike(b);
      if (ba != null && bb != null) return ba == bb;
    }
    final na = a is num ? a : num.tryParse('$a');
    final nb = b is num ? b : num.tryParse('$b');
    if (na != null && nb != null) return na == nb;
    return '$a'.trim() == '$b'.trim();
  }

  static int _jsonCompare(dynamic a, dynamic b) {
    num? asNum(dynamic value) {
      if (value is bool) return value ? 1 : 0;
      final boolLike = _boolLike(value);
      if (boolLike != null && _isBoolForm(value)) {
        return boolLike ? 1 : 0;
      }
      return value is num ? value : num.tryParse('$value');
    }

    final na = asNum(a);
    final nb = asNum(b);
    if (na != null && nb != null) return na.compareTo(nb);
    return '$a'.compareTo('$b');
  }

  static bool _jsonRegexMatch(dynamic actual, String rawLiteral) {
    var pattern = rawLiteral.trim();
    if (pattern.startsWith('/')) {
      final lastSlash = pattern.lastIndexOf('/');
      if (lastSlash > 0) pattern = pattern.substring(1, lastSlash);
    } else {
      pattern = '${_jsonLiteral(pattern)}';
    }
    if (pattern.length > 4000 || NovelStore.isRiskyRegex(pattern)) {
      return false;
    }
    try {
      final text = '$actual';
      return RegExp(pattern)
          .hasMatch(text.length > 262144 ? text.substring(0, 262144) : text);
    } catch (_) {
      return false;
    }
  }

  static List<dynamic> _childValues(dynamic node) {
    if (node is Map) return node.values.take(50000).toList();
    if (node is List) {
      return node.length > 50000 ? node.sublist(0, 50000) : List.of(node);
    }
    return const [];
  }

  /// 后代节点迭代展开（递归版深嵌套 JSON 爆栈），保持原顺序。
  static List<dynamic> _descendantValues(dynamic node) {
    final out = <dynamic>[];
    final stack = <dynamic>[
      for (final child in _childValues(node).reversed) child,
    ];
    var visited = 0;
    while (stack.isNotEmpty) {
      if (out.length >= 50000 || ++visited > 200000) break;
      final current = stack.removeLast();
      out.add(current);
      final children = _childValues(current);
      for (var i = children.length - 1; i >= 0; i--) {
        stack.add(children[i]);
      }
    }
    return out;
  }

  /// 递归查找字段迭代版，保持深度优先原顺序。
  static List<dynamic> _recursiveFind(dynamic node, String name) {
    final out = <dynamic>[];
    final stack = <dynamic>[node];
    var visited = 0;
    while (stack.isNotEmpty) {
      if (out.length >= 50000 || ++visited > 200000) break;
      final current = stack.removeLast();
      if (current is Map) {
        if (current[name] != null) out.add(current[name]);
        final values = current.values.toList();
        for (var i = values.length - 1; i >= 0; i--) {
          stack.add(values[i]);
        }
      } else if (current is List) {
        for (var i = current.length - 1; i >= 0; i--) {
          stack.add(current[i]);
        }
      }
    }
    return out;
  }

  // ================= XPath（基础子集） =================

  /// //tag[@attr='v']/text()、//tag[contains(@class,'x')]、
  /// /html/body/div[1]/a/@href、.//tag、//tag[contains(text(),'x')]。
  List<dynamic> _evalXPath(String path, dynamic content, _Ctx ctx) {
    if (path.length > 4000) return const [];
    if (content is List) {
      // 迭代展开嵌套列表（递归版深嵌套爆栈），结果封顶。
      final out = <dynamic>[];
      final stack = <dynamic>[...content.reversed];
      var visited = 0;
      while (stack.isNotEmpty && out.length < 50000) {
        if (++visited > 100000) break;
        final item = stack.removeLast();
        if (item is List) {
          stack.addAll(item.reversed);
        } else {
          out.addAll(_evalXPath(path, item, ctx));
        }
      }
      return out.length > 50000 ? out.sublist(0, 50000) : out;
    }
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
    for (var s = 0; s < steps.length && s < 64; s++) {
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
      for (final predicate in predicates.take(16)) {
        matched = _applyXPathPredicate(matched, predicate);
      }
      current = matched.length > 50000 ? matched.sublist(0, 50000) : matched;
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
    if (predicate.length > 2000) return elements;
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
    // 脚本体量封顶：超大脚本 QuickJS 解析即 OOM/卡死。
    // flutter_js 无中断/超时 API，同步 evaluate 死循环无法
    // 从 Dart 侧打断，只能靠体积封顶 + 明显死循环静态拦截
    // 缩小爆炸面（彻底解法是换带 interrupt 的 JS 引擎或
    // 把 JS 放 isolate 超时杀，见审计报告）。
    if (code.length > 2 * 1024 * 1024) {
      throw const FormatException('JS 脚本过大');
    }
    if (_hasObviousInfiniteLoop(code)) {
      throw const FormatException('JS 脚本含明显死循环，已拒绝执行');
    }
    var trimmed = code.trim();
    if (trimmed.startsWith('\uFEFF')) trimmed = trimmed.substring(1).trim();
    if (trimmed.isEmpty) return input;
    // 顶层 return 判定必须分清嵌套函数：IIFE
    // `(function(){ ...; return x; })()` 里的 return 在函数内，
    // 脚本完成值就是 IIFE 的返回值（Legado AnalyzeRule.evalJS
    // 直接 script.eval 取完成值，rimvoid/legado AnalyzeRule.kt:829）。
    // 旧正则把 `; return` 一律当顶层 return，先走函数体形式，
    // IIFE 的返回值被外层函数丢弃、完成值 undefined 回退成
    // 入参 result——来看小说 tocUrl 的 <js>(function(){...})()</js>
    // 因此原样返回整段详情 JSON，目录接口永远拼不出来。
    final forms = _hasTopLevelReturn(trimmed)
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

  /// 明显死循环静态拦截：`while(true){}` / `while(1);` /
  /// `for(;;){}` 这类条件恒真、循环体里没有 break/return/
  /// throw、也没有函数调用（调用可能抛错退出）的写法，
  /// 执行必然永不返回。保守判定：循环体含调用或跳转一律放行，
  /// 只拦确定性死循环。扫描跳过字符串/注释。
  static bool _hasObviousInfiniteLoop(String code) {
    final stripped = _stripJsStringsAndComments(code);
    final loopRe = RegExp(r'\b(?:while\s*\(\s*(?:true|1)\s*\)|for\s*\(\s*;\s*;\s*\))');
    for (final match in loopRe.allMatches(stripped)) {
      var i = match.end;
      while (i < stripped.length && stripped[i].trim().isEmpty) {
        i++;
      }
      if (i >= stripped.length) continue;
      String body;
      if (stripped[i] == ';') {
        return true; // while(true); 空循环体
      } else if (stripped[i] == '{') {
        var depth = 0;
        var end = -1;
        for (var j = i; j < stripped.length; j++) {
          if (stripped[j] == '{') depth++;
          if (stripped[j] == '}') {
            depth--;
            if (depth == 0) {
              end = j;
              break;
            }
          }
        }
        if (end < 0) continue;
        body = stripped.substring(i + 1, end);
      } else {
        // 无花括号单语句循环体：取到分号为止。
        final semi = stripped.indexOf(';', i);
        if (semi < 0) continue;
        body = stripped.substring(i, semi);
      }
      final hasExit = RegExp(r'\b(?:break|return|throw)\b').hasMatch(body);
      final hasCall = body.contains('(');
      if (!hasExit && !hasCall) return true;
    }
    return false;
  }

  /// 把 JS 字符串/模板串/注释内容抹成空格（保留长度与结构），
  /// 供静态扫描用，避免字符串里的 while(true) 误判。
  static String _stripJsStringsAndComments(String code) {
    final buffer = StringBuffer();
    var i = 0;
    while (i < code.length) {
      final char = code[i];
      if (char == '/' && i + 1 < code.length && code[i + 1] == '/') {
        while (i < code.length && code[i] != '\n') {
          buffer.write(' ');
          i++;
        }
        continue;
      }
      if (char == '/' && i + 1 < code.length && code[i + 1] == '*') {
        buffer.write('  ');
        i += 2;
        while (i < code.length &&
            !(code[i] == '*' && i + 1 < code.length && code[i + 1] == '/')) {
          buffer.write(code[i] == '\n' ? '\n' : ' ');
          i++;
        }
        if (i < code.length) {
          buffer.write('  ');
          i += 2;
        }
        continue;
      }
      if (char == "'" || char == '"' || char == '`') {
        buffer.write(' ');
        i++;
        while (i < code.length && code[i] != char) {
          if (code[i] == r'\' && i + 1 < code.length) {
            buffer.write('  ');
            i += 2;
            continue;
          }
          buffer.write(code[i] == '\n' ? '\n' : ' ');
          i++;
        }
        if (i < code.length) {
          buffer.write(' ');
          i++;
        }
        continue;
      }
      buffer.write(char);
      i++;
    }
    return buffer.toString();
  }

  /// 脚本里是否有**顶层** return（不在任何嵌套函数体内）。
  /// 扫描时跳过字符串/模板串/注释/正则字面量，维护花括号栈
  /// 并标记函数体括号（function 声明、箭头函数、方法简写）；
  /// return 出现时栈里没有函数体括号才算顶层（if/for 块里的
  /// return 仍是顶层，eval 不接受、要走函数体形式）。
  static bool _hasTopLevelReturn(String code) {
    final braceStack = <bool>[]; // true = 函数体括号
    final parenWords = <String>[]; // 每个 '(' 前的标识符
    var pendingFunctionBrace = false;
    var lastWord = '';
    var lastChar = '';
    var i = 0;
    bool isIdentStart(String c) =>
        RegExp(r'[A-Za-z_$]').hasMatch(c) || c.codeUnitAt(0) > 127;
    bool isIdentChar(String c) =>
        RegExp(r'[A-Za-z0-9_$]').hasMatch(c) || c.codeUnitAt(0) > 127;
    while (i < code.length) {
      final char = code[i];
      // 注释。
      if (char == '/' && i + 1 < code.length && code[i + 1] == '/') {
        final end = code.indexOf('\n', i);
        i = end < 0 ? code.length : end;
        continue;
      }
      if (char == '/' && i + 1 < code.length && code[i + 1] == '*') {
        final end = code.indexOf('*/', i + 2);
        i = end < 0 ? code.length : end + 2;
        continue;
      }
      // 字符串/模板串（模板串 ${} 内是代码，简化为整段跳过：
      // 里面出现 return 只会是嵌套函数，不影响顶层判定方向——
      // 漏判嵌套 return 无害，误判顶层才有害）。
      if (char == "'" || char == '"' || char == '`') {
        i++;
        while (i < code.length && code[i] != char) {
          if (code[i] == r'\') i++;
          i++;
        }
        i++;
        lastWord = '';
        lastChar = char;
        continue;
      }
      // 正则字面量：/ 出现在运算符/关键字之后才是正则，
      // 否则是除号。正则里可能有 } 或 return 字样，必须跳过。
      if (char == '/') {
        const regexPrevChars = '=(:,!&|?{};+-*%<>^~[';
        const regexPrevWords = {
          'return', 'typeof', 'case', 'in', 'of', 'new',
          'delete', 'void', 'instanceof', 'do', 'else',
        };
        if (lastChar.isEmpty ||
            regexPrevChars.contains(lastChar) ||
            regexPrevWords.contains(lastWord)) {
          i++;
          var inClass = false;
          while (i < code.length) {
            final c = code[i];
            if (c == r'\') {
              i += 2;
              continue;
            }
            if (c == '[') inClass = true;
            if (c == ']') inClass = false;
            if (c == '/' && !inClass) break;
            if (c == '\n') break;
            i++;
          }
          i++;
          lastWord = '';
          lastChar = '/';
          continue;
        }
      }
      if (isIdentStart(char)) {
        final start = i;
        while (i < code.length && isIdentChar(code[i])) {
          i++;
        }
        final word = code.substring(start, i);
        if (word == 'return' && !braceStack.contains(true)) {
          return true;
        }
        if (word == 'function') pendingFunctionBrace = true;
        lastWord = word;
        lastChar = 'a';
        continue;
      }
      if (char == '=' && i + 1 < code.length && code[i + 1] == '>') {
        // 箭头函数：紧跟的 { 是函数体（表达式体无 return）。
        var j = i + 2;
        while (j < code.length && code[j].trim().isEmpty) {
          j++;
        }
        if (j < code.length && code[j] == '{') {
          pendingFunctionBrace = true;
        }
        i += 2;
        lastWord = '';
        lastChar = '>';
        continue;
      }
      if (char == '(') {
        parenWords.add(lastWord);
        lastWord = '';
        lastChar = char;
        i++;
        continue;
      }
      if (char == ')') {
        final word = parenWords.isEmpty ? '' : parenWords.removeLast();
        // 方法简写 {f(){...}} / 类方法：')' 后跟 '{' 且 '(' 前
        // 不是控制流关键字时，这个 { 是函数体。
        const controlWords = {'if', 'for', 'while', 'switch', 'catch', 'with'};
        if (word.isNotEmpty && !controlWords.contains(word)) {
          var j = i + 1;
          while (j < code.length && code[j].trim().isEmpty) {
            j++;
          }
          if (j < code.length && code[j] == '{') {
            pendingFunctionBrace = true;
          }
        }
        lastWord = '';
        lastChar = char;
        i++;
        continue;
      }
      if (char == '{') {
        // 函数体括号只出现在 ')' 或 '=>' 之后；参数默认值里的
        // 对象字面量 { 不算，别把 pending 误消费掉。
        final isFunctionBody =
            pendingFunctionBrace && (lastChar == ')' || lastChar == '>');
        braceStack.add(isFunctionBody);
        if (isFunctionBody) pendingFunctionBrace = false;
        lastWord = '';
        lastChar = char;
        i++;
        continue;
      }
      if (char == '}') {
        if (braceStack.isNotEmpty) braceStack.removeLast();
        lastWord = '';
        lastChar = char;
        i++;
        continue;
      }
      if (char.trim().isNotEmpty) {
        lastWord = '';
        lastChar = char;
      }
      i++;
    }
    return false;
  }

  dynamic _runJsOnce(String code, dynamic input, _Ctx ctx, String form) {
    final runtime = getJavascriptRuntime();
    try {
      // shim + jsLib + 规则脚本同一脚本执行：jsLib 里 let/const/
      // function 声明与规则同作用域（分开 evaluate 时词法声明
      // 不跨脚本，规则引用 jsLib 函数会 ReferenceError）。
      final jsLib = ctx.source.jsLib.trim();
      if (jsLib.length > 4 * 1024 * 1024) {
        throw const FormatException('书源 jsLib 过大');
      }
      final wrapped = form == 'eval'
          ? 'var __completion = eval(${jsonEncode(code)});\n'
              'var __out = __completion === undefined ? result : __completion;\n'
          : 'var __out = (function(){\n$code\n})();\n'
              'if (__out === undefined) __out = result;\n';
      final includePackages = _packagesPattern.hasMatch('$code\n$jsLib');
      final script = '${_jsShim(input, ctx, includePackages: includePackages)}\n;\n'
          '${jsLib.isEmpty ? '' : '$jsLib\n;\n'}'
          '$wrapped'
          'JSON.stringify({out: __out === undefined ? null : __out, '
          'puts: __puts, need: __needInfo});';
      if (script.length > 24 * 1024 * 1024) {
        throw const FormatException('JS 执行上下文过大');
      }
      final result = runtime.evaluate(script);
      _pumpJs(runtime);
      if (result.isError) {
        final need = _readJsNeed(runtime);
        if (need != null) throw need;
        throw FormatException('${result.stringResult}');
      }
      if (result.stringResult.length > 16 * 1024 * 1024) {
        throw const FormatException('JS 返回结果过大');
      }
      final decoded = _looseJson(result.stringResult);
      if (decoded is! Map) return result.stringResult;
      final puts = decoded['puts'];
      if (puts is Map) {
        var putCount = 0;
        puts.forEach((key, value) {
          if (++putCount > 256) return;
          if ('${value ?? ''}'.length > 1024 * 1024) return;
          if (key == '__setContent') {
            // java.setContent：改后续规则的作用域，不落盘。
            final text = '${value ?? ''}';
            final parsed = _looseJson(text);
            ctx.currentContent =
                (parsed is Map || parsed is List) ? parsed : text;
          } else {
            ctx.pendingPuts['$key'] = '${value ?? ''}';
          }
        });
      }
      final need = decoded['need'];
      if (need is Map) {
        throw _JsNeed('${need['kind']}', '${need['payload']}');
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
      if (result.stringResult.length > 1024 * 1024) return null;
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

  String _jsShim(dynamic input, _Ctx ctx, {bool includePackages = false}) {
    final vars = <String, String>{
      ...store.sourceVarsOf(ctx.source.id),
      ...ctx.vars,
    };
    String json(Object? value) => jsonEncode(value);
    final template = includePackages
        ? '$_jsShimTemplate\n$_jsPackagesShimTemplate'
        : _jsShimTemplate;
    return template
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
var __contentOverride = null;
function __rulePayload(rule, content) {
  var effective = content !== undefined && content !== null
    ? content : __contentOverride;
  if (effective === null || effective === undefined) return String(rule);
  return '\u0001' + JSON.stringify({rule: String(rule), content: effective});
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
  getString: function(rule, content) {
    var payload = __rulePayload(rule, content);
    if (Object.prototype.hasOwnProperty.call(__getStringCache, payload)) {
      return __getStringCache[payload];
    }
    return __need('GETSTRING', payload);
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
  getStringList: function(rule, content) {
    var payload = __rulePayload(rule, content);
    var cacheKey = 'LIST:' + payload;
    if (Object.prototype.hasOwnProperty.call(__getStringCache, cacheKey)) {
      try { return JSON.parse(__getStringCache[cacheKey]); }
      catch (e) { return []; }
    }
    __need('GETSTRINGLIST', payload);
    return [];
  },
  getElements: function(rule, content) {
    var payload = __rulePayload(rule, content);
    var cacheKey = 'ELEMENTS:' + payload;
    if (Object.prototype.hasOwnProperty.call(__getStringCache, cacheKey)) {
      try { return JSON.parse(__getStringCache[cacheKey]); }
      catch (e) { return []; }
    }
    __need('GETELEMENTS', payload);
    return [];
  },
  setContent: function(content) {
    result = content;
    __contentOverride = content;
    __puts['__setContent'] =
      typeof content === 'string' ? content : JSON.stringify(content);
  },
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
  HMacHex: function(data, algo, key) {
    var payload = JSON.stringify({algo: String(algo || 'HmacSHA256'),
      data: String(data == null ? '' : data),
      key: String(key == null ? '' : key)});
    var cacheKey = 'DIGEST:' + payload;
    if (Object.prototype.hasOwnProperty.call(__md5Cache, cacheKey)) {
      return __md5Cache[cacheKey];
    }
    return __need('DIGEST', payload);
  },
  HMacBase64: function(data, algo, key) {
    var hex = java.HMacHex(data, algo, key);
    return hex ? __bytesToB64(__hexToBytes(hex)) : hex;
  },
  aesBase64DecodeToString: function(data, key, transformation, iv, keyEncode) {
    return __symCrypto(transformation, __keyBytes(key, keyEncode), iv)
      .decryptStr(data);
  },
  aesDecodeToString: function(data, key, transformation, iv, keyEncode) {
    var bytes = Array.isArray(data) ? __toBytes(data) : __hexToBytes(data);
    return __bytesToStr(__aesCrypt(bytes, __keyBytes(key, keyEncode),
      iv == null ? null : __toBytes(iv), transformation, true));
  },
  aesDecodeToByteArray: function(data, key, transformation, iv) {
    return __symCrypto(transformation, key, iv).decrypt(data);
  },
  aesBase64DecodeToByteArray: function(data, key, transformation, iv) {
    return __symCrypto(transformation, key, iv).decrypt(data);
  },
  aesEncodeToByteArray: function(data, key, transformation, iv) {
    return __symCrypto(transformation, key, iv).encrypt(data);
  },
  aesEncodeToString: function(data, key, transformation, iv) {
    return __symCrypto(transformation, key, iv).encryptBase64(data);
  },
  aesEncodeToBase64String: function(data, key, transformation, iv) {
    return __symCrypto(transformation, key, iv).encryptBase64(data);
  },
  aesEncodeToBase64ByteArray: function(data, key, transformation, iv) {
    return __utf8Bytes(__symCrypto(transformation, key, iv)
      .encryptBase64(data));
  },
  aesDecodeArgsBase64Str: function(data, key, mode, padding, iv) {
    return __symCrypto('AES/' + mode + '/' + padding,
      __b64ToBytes(key), __b64ToBytes(iv)).decryptStr(data);
  },
  aesEncodeArgsBase64Str: function(data, key, mode, padding, iv) {
    return __symCrypto('AES/' + mode + '/' + padding,
      __b64ToBytes(key), __b64ToBytes(iv)).encryptBase64(data);
  },
  digestBase64Str: function(data, algo) {
    var hex = java.digestHex(data, algo);
    return hex ? __bytesToB64(__hexToBytes(hex)) : hex;
  },
  createSymmetricCrypto: function(transformation, key, iv) {
    return __symCrypto(transformation, key, iv);
  },
  hexDecodeToString: function(s) { return __bytesToStr(__hexToBytes(s)); },
  hexDecodeToByteArray: function(s) { return __hexToBytes(s); },
  hexEncodeToString: function(s) {
    return __bytesToHex(Array.isArray(s) ? __toBytes(s) : __utf8Bytes(s));
  },
  base64DecodeToByteArray: function(s) { return __b64ToBytes(s); },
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
function __keyBytes(key, keyEncode) {
  if (Array.isArray(key)) return __toBytes(key);
  var enc = String(keyEncode || '').toLowerCase();
  if (enc === 'hex') return __hexToBytes(key);
  if (enc === 'base64') return __b64ToBytes(key);
  return __toBytes(key);
}
function __bytesToStr(bytes) {
  var e = '';
  for (var i = 0; i < bytes.length; i++) {
    var h = (bytes[i] & 255).toString(16);
    e += '%' + (h.length < 2 ? '0' : '') + h;
  }
  try { return decodeURIComponent(e); } catch (err) {
    // Java String(bytes, UTF-8)：非法序列替换为 U+FFFD，不回退百分号串
    var out = '', i2 = 0;
    while (i2 < bytes.length) {
      var b0 = bytes[i2] & 255, need = 0, cp = 0;
      if (b0 < 128) { out += String.fromCharCode(b0); i2++; continue; }
      if ((b0 & 224) === 192) { need = 1; cp = b0 & 31; }
      else if ((b0 & 240) === 224) { need = 2; cp = b0 & 15; }
      else if ((b0 & 248) === 240) { need = 3; cp = b0 & 7; }
      else { out += '\uFFFD'; i2++; continue; }
      var ok = i2 + need < bytes.length;
      for (var j = 1; ok && j <= need; j++) {
        var bj = bytes[i2 + j] & 255;
        if ((bj & 192) !== 128) ok = false;
        else cp = (cp << 6) | (bj & 63);
      }
      if (!ok) { out += '\uFFFD'; i2++; continue; }
      i2 += need + 1;
      if (cp > 65535) {
        cp -= 65536;
        out += String.fromCharCode(55296 + (cp >> 10), 56320 + (cp & 1023));
      } else out += String.fromCharCode(cp);
    }
    return out;
  }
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

  /// 脚本/jsLib 引用 Java 类时才拼 Packages 兼容层（约 110KB，
  /// 普通规则不付解析成本）。jsLib 里 importPackage 后规则裸用
  /// Jsoup 的情况由 jsLib 命中触发。
  static final RegExp _packagesPattern = RegExp(
    r'\b(org|javax|android|Packages|importPackage|importClass|JavaImporter|Jsoup)\b'
    r'|\bJava\s*\.\s*type\b'
    r'|\bjava\s*\.\s*(lang|util|net|io|text|security|math|nio)\b'
    r'|\b(com|cn)\s*\.\s*(google|alibaba|hutool)\b',
  );

  /// Packages/Java 互操作兼容层：org.jsoup.Jsoup（纯 JS HTML 解析 +
  /// CSS 选择器 + Elements/Element 方法）、java.lang/util/net/io/
  /// text/security/math、javax.crypto、org.json、fastjson、gson、
  /// android.util.Base64、cn.hutool、org.apache.commons 常用子集，
  /// 以及 Packages/importPackage/importClass/JavaImporter/Java.type。
  static const String _jsPackagesShimTemplate = r'''

// ===== Packages / Java 互操作兼容层 =====
// Legado 书源 JS 跑在 Rhino 上，大量脚本直接用 Java 类：
// org.jsoup.Jsoup.parse(html).select(...), Packages.java.lang.String,
// importPackage(org.jsoup), java.util.ArrayList, javax.crypto.Mac 等。
// QuickJS 没有这些，这里用纯 JS 实现常用子集，语义尽量贴近 Java/Jsoup。
var __JSString = String;
var __JSNumber = Number;
function __classNameOf(fn, name) { fn.__className = name; fn.__isClass = true; return fn; }
function __unsupported(what) {
  return function () { throw new Error('不支持的 Java 互操作：' + what); };
}

// ---------- HTML 解析（Jsoup 兼容） ----------
var __hVoidTags = { area:1, base:1, br:1, col:1, embed:1, hr:1, img:1,
  input:1, link:1, meta:1, param:1, source:1, track:1, wbr:1 };
var __hRawTags = { script:1, style:1 };
var __hBlockTags = { address:1, article:1, aside:1, blockquote:1, dd:1,
  div:1, dl:1, dt:1, fieldset:1, figcaption:1, figure:1, footer:1,
  form:1, h1:1, h2:1, h3:1, h4:1, h5:1, h6:1, header:1, hr:1, li:1,
  main:1, nav:1, ol:1, p:1, pre:1, section:1, table:1, td:1, th:1,
  tr:1, ul:1 };
var __hEntities = { nbsp:'\u00a0', amp:'&', lt:'<', gt:'>', quot:'"',
  apos:"'", copy:'\u00a9', reg:'\u00ae', trade:'\u2122', hellip:'\u2026',
  mdash:'\u2014', ndash:'\u2013', lsquo:'\u2018', rsquo:'\u2019',
  ldquo:'\u201c', rdquo:'\u201d', laquo:'\u00ab', raquo:'\u00bb',
  middot:'\u00b7', bull:'\u2022', deg:'\u00b0', plusmn:'\u00b1',
  times:'\u00d7', divide:'\u00f7', cent:'\u00a2', pound:'\u00a3',
  yen:'\u00a5', euro:'\u20ac', sect:'\u00a7', para:'\u00b6',
  dagger:'\u2020', permil:'\u2030', prime:'\u2032', Prime:'\u2033',
  larr:'\u2190', uarr:'\u2191', rarr:'\u2192', darr:'\u2193',
  harr:'\u2194', alpha:'\u03b1', beta:'\u03b2', gamma:'\u03b3',
  delta:'\u03b4', pi:'\u03c0', omega:'\u03c9', infin:'\u221e',
  ne:'\u2260', le:'\u2264', ge:'\u2265', approx:'\u2248',
  minus:'\u2212', lowast:'\u2217', radic:'\u221a', prop:'\u221d',
  part:'\u2202', int:'\u222b', sum:'\u2211', prod:'\u220f',
  ensp:'\u2002', emsp:'\u2003', thinsp:'\u2009', zwnj:'\u200c',
  zwj:'\u200d', lrm:'\u200e', rlm:'\u200f', shy:'\u00ad',
  iexcl:'\u00a1', iquest:'\u00bf', szlig:'\u00df', agrave:'\u00e0',
  aacute:'\u00e1', acirc:'\u00e2', atilde:'\u00e3', auml:'\u00e4',
  aring:'\u00e5', aelig:'\u00e6', ccedil:'\u00e7', egrave:'\u00e8',
  eacute:'\u00e9', ecirc:'\u00ea', euml:'\u00eb', igrave:'\u00ec',
  iacute:'\u00ed', icirc:'\u00ee', iuml:'\u00ef', ntilde:'\u00f1',
  ograve:'\u00f2', oacute:'\u00f3', ocirc:'\u00f4', otilde:'\u00f5',
  ouml:'\u00f6', oslash:'\u00f8', ugrave:'\u00f9', uacute:'\u00fa',
  ucirc:'\u00fb', uuml:'\u00fc', yacute:'\u00fd', yuml:'\u00ff' };
function __hDecodeEntities(s) {
  return String(s).replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]+);?/g,
    function (m, body) {
      if (body.charAt(0) === '#') {
        var code = (body.charAt(1) === 'x' || body.charAt(1) === 'X')
          ? parseInt(body.substring(2), 16)
          : parseInt(body.substring(1), 10);
        if (!isNaN(code) && code > 0 && code < 0x110000) {
          return String.fromCodePoint ? String.fromCodePoint(code)
            : String.fromCharCode(code);
        }
        return m;
      }
      var v = __hEntities[body];
      return v === undefined ? m : v;
    });
}
function __hNode(tag, attrs, parent) {
  return { tag: tag, attrs: attrs || {}, children: [], parent: parent || null,
    data: null, _wrap: null };
}
function __hAppend(parent, child) {
  child.parent = parent;
  parent.children.push(child);
  return child;
}
function __hTextNode(text, parent) {
  var n = __hNode('#text', null, parent);
  n.data = text;
  return n;
}
// 开始标签自动关闭的开放标签（HTML 隐含结束规则的常用子集）。
function __hAutoClose(stack, tag) {
  var closes = {
    li: { li:1, p:1 }, dt: { dt:1, dd:1, p:1 }, dd: { dt:1, dd:1, p:1 },
    tr: { tr:1, td:1, th:1 }, td: { td:1, th:1 }, th: { td:1, th:1 },
    thead: { thead:1, tbody:1, tfoot:1, tr:1, td:1, th:1 },
    tbody: { thead:1, tbody:1, tfoot:1, tr:1, td:1, th:1 },
    tfoot: { thead:1, tbody:1, tfoot:1, tr:1, td:1, th:1 },
    option: { option:1 }, optgroup: { option:1, optgroup:1 },
    body: { head:1, p:1 }, a: { a:1 }, button: { button:1 }
  };
  var set = closes[tag];
  if (!set && __hBlockTags[tag]) set = { p:1 };
  if (!set) return;
  while (stack.length > 1 && set[stack[stack.length - 1].tag]) stack.pop();
}
function __hParseFragment(html) {
  var root = __hNode('#root');
  var stack = [root];
  var s = String(html == null ? '' : html);
  var i = 0, n = s.length;
  function top() { return stack[stack.length - 1]; }
  function addText(text, raw) {
    if (!text) return;
    __hAppend(top(), __hTextNode(raw ? text : __hDecodeEntities(text)));
  }
  while (i < n) {
    var lt = s.indexOf('<', i);
    if (lt < 0) { addText(s.substring(i)); break; }
    if (lt > i) addText(s.substring(i, lt));
    if (s.substr(lt, 4) === '<!--') {
      var cEnd = s.indexOf('-->', lt + 4);
      var comment = __hNode('#comment');
      comment.data = cEnd < 0 ? s.substring(lt + 4) : s.substring(lt + 4, cEnd);
      __hAppend(top(), comment);
      i = cEnd < 0 ? n : cEnd + 3;
      continue;
    }
    if (s.substr(lt, 9) === '<![CDATA[') {
      var cdEnd = s.indexOf(']]>', lt + 9);
      addText(cdEnd < 0 ? s.substring(lt + 9) : s.substring(lt + 9, cdEnd), true);
      i = cdEnd < 0 ? n : cdEnd + 3;
      continue;
    }
    var gt = -1, quote = null;
    // 标签扫描窗口封顶：文本里大量 '<' 又无 '>' 时逐个扫到尾是 O(n^2)。
    var gtLimit = Math.min(n, lt + 8192);
    for (var j = lt + 1; j < gtLimit; j++) {
      var ch = s.charAt(j);
      if (quote) { if (ch === quote) quote = null; }
      else if (ch === '"' || ch === "'") quote = ch;
      else if (ch === '>') { gt = j; break; }
    }
    if (gt < 0) { addText(s.substring(lt)); break; }
    var inside = s.substring(lt + 1, gt);
    i = gt + 1;
    if (inside.charAt(0) === '!' || inside.charAt(0) === '?') continue;
    if (inside.charAt(0) === '/') {
      var endTag = inside.substring(1).trim().split(/\s+/)[0].toLowerCase();
      var kFloor = Math.max(1, stack.length - 128);
      for (var k = stack.length - 1; k >= kFloor; k--) {
        if (stack[k].tag === endTag) { stack.length = k; break; }
      }
      continue;
    }
    var selfClose = /\/\s*$/.test(inside);
    if (selfClose) inside = inside.replace(/\/\s*$/, '');
    var nameMatch = inside.match(/^([a-zA-Z][^\s/>]*)/);
    if (!nameMatch) { addText('<' + inside + '>'); continue; }
    var tag = nameMatch[1].toLowerCase();
    var attrText = inside.substring(nameMatch[0].length);
    var attrs = {};
    var attrRe = /([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]*)))?/g;
    var am;
    while ((am = attrRe.exec(attrText)) !== null) {
      var aName = am[1].toLowerCase();
      if (!(aName in attrs)) {
        var aVal = am[2] !== undefined ? am[2]
          : (am[3] !== undefined ? am[3] : (am[4] !== undefined ? am[4] : ''));
        attrs[aName] = __hDecodeEntities(aVal);
      }
    }
    __hAutoClose(stack, tag);
    var el = __hAppend(top(), __hNode(tag, attrs));
    if (selfClose || __hVoidTags[tag]) continue;
    if (__hRawTags[tag] || tag === 'textarea' || tag === 'title') {
      var closeRe = new RegExp('</' + tag + '\\s*>', 'i');
      var rest = s.substring(i);
      var cm = rest.match(closeRe);
      var rawText = cm ? rest.substring(0, cm.index) : rest;
      if (rawText) {
        __hAppend(el, __hTextNode(
          __hRawTags[tag] ? rawText : __hDecodeEntities(rawText)));
      }
      i = cm ? i + cm.index + cm[0].length : n;
      continue;
    }
    if (stack.length < 1000) stack.push(el);
  }
  return root.children;
}
function __hFindChild(node, tag) {
  for (var i = 0; i < node.children.length; i++) {
    if (node.children[i].tag === tag) return node.children[i];
  }
  return null;
}
// Jsoup.parse 语义：补齐 html/head/body 结构。
function __hParseDocument(html, baseUri) {
  var topNodes = __hParseFragment(html);
  var doc = __hNode('#document');
  doc.baseUri = baseUri || baseUrl || '';
  var htmlEl = null, headEl = null, bodyEl = null, i, node;
  for (i = 0; i < topNodes.length; i++) {
    if (topNodes[i].tag === 'html') { htmlEl = topNodes[i]; break; }
  }
  if (!htmlEl) htmlEl = __hNode('html');
  __hAppend(doc, htmlEl);
  headEl = __hFindChild(htmlEl, 'head');
  bodyEl = __hFindChild(htmlEl, 'body');
  var stray = [];
  for (i = 0; i < topNodes.length; i++) {
    node = topNodes[i];
    if (node === htmlEl) continue;
    if (node.tag === 'head' && !headEl) headEl = node;
    else if (node.tag === 'body' && !bodyEl) bodyEl = node;
    else stray.push(node);
  }
  if (!headEl) headEl = __hNode('head');
  if (!bodyEl) bodyEl = __hNode('body');
  var htmlStray = [];
  htmlEl.children = htmlEl.children.filter(function (c) {
    if (c === headEl || c === bodyEl) return false;
    htmlStray.push(c);
    return false;
  });
  __hAppend(htmlEl, headEl);
  __hAppend(htmlEl, bodyEl);
  var headTags = { title:1, meta:1, link:1, base:1 };
  stray.concat(htmlStray).forEach(function (c) {
    __hAppend(headTags[c.tag] ? headEl : bodyEl, c);
  });
  return doc;
}
function __hEscapeText(s) {
  return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;')
    .replace(/>/g, '&gt;').replace(/\u00a0/g, '&nbsp;');
}
function __hEscapeAttr(s) {
  return String(s).replace(/&/g, '&amp;').replace(/"/g, '&quot;');
}
function __hOuterHtml(node) {
  if (node.tag === '#text') {
    return node.parent && __hRawTags[node.parent.tag]
      ? node.data : __hEscapeText(node.data);
  }
  if (node.tag === '#comment') return '<!--' + node.data + '-->';
  if (node.tag === '#document' || node.tag === '#root') {
    return node.children.map(__hOuterHtml).join('');
  }
  var out = '<' + node.tag;
  Object.keys(node.attrs).forEach(function (k) {
    out += ' ' + k + '="' + __hEscapeAttr(node.attrs[k]) + '"';
  });
  out += '>';
  if (__hVoidTags[node.tag]) return out;
  out += node.children.map(__hOuterHtml).join('');
  return out + '</' + node.tag + '>';
}
function __hInnerHtml(node) {
  return node.children.map(__hOuterHtml).join('');
}
function __hCollectText(node, parts, whole) {
  if (node.tag === '#text') { parts.push(node.data); return; }
  if (node.tag === '#comment') return;
  if (!whole && __hRawTags[node.tag]) return;
  var block = __hBlockTags[node.tag] || node.tag === 'br';
  if (block) parts.push(whole ? '\n' : ' ');
  node.children.forEach(function (c) { __hCollectText(c, parts, whole); });
  if (block) parts.push(whole ? '\n' : ' ');
}
function __hNormalizeText(s) {
  return String(s).replace(/[\s\u00a0]+/g, ' ').trim();
}
function __hText(node) {
  var parts = [];
  __hCollectText(node, parts, false);
  return __hNormalizeText(parts.join(''));
}
function __hOwnText(node) {
  var parts = [];
  node.children.forEach(function (c) {
    if (c.tag === '#text') parts.push(c.data);
    else if (c.tag === 'br') parts.push(' ');
  });
  return __hNormalizeText(parts.join(''));
}
function __hWholeText(node) {
  var parts = [];
  __hCollectText(node, parts, true);
  return parts.join('');
}
function __hDescendants(node, includeSelf, out) {
  out = out || [];
  if (includeSelf && node.tag.charAt(0) !== '#') out.push(node);
  node.children.forEach(function (c) {
    if (c.tag.charAt(0) !== '#') out.push(c);
    __hDescendants(c, false, out);
  });
  return out;
}
function __hResolveUrl(base, rel) {
  rel = String(rel == null ? '' : rel).trim();
  if (!rel) return '';
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(rel)) return rel;
  base = String(base || baseUrl || '');
  if (!base) return rel;
  if (rel.substr(0, 2) === '//') {
    var scheme = base.match(/^([a-zA-Z][a-zA-Z0-9+.-]*):/);
    return (scheme ? scheme[1] : 'https') + ':' + rel;
  }
  var m = base.match(/^([a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^/?#]+)([^?#]*)/);
  if (!m) return rel;
  if (rel.charAt(0) === '/') return m[1] + rel;
  if (rel.charAt(0) === '#' || rel.charAt(0) === '?') {
    return m[1] + (m[2] || '/') + rel;
  }
  var dir = (m[2] || '/').replace(/[^/]*$/, '');
  var joined = dir + rel;
  var parts = [], segs = joined.split('/');
  segs.forEach(function (seg) {
    if (seg === '..') parts.pop();
    else if (seg !== '.') parts.push(seg);
  });
  return m[1] + parts.join('/');
}
// ----- CSS 选择器（Jsoup 语义子集） -----
function __hSplitTop(s, sep) {
  var out = [], depth = 0, quote = null, cur = '';
  for (var i = 0; i < s.length; i++) {
    var ch = s.charAt(i);
    if (quote) { cur += ch; if (ch === quote) quote = null; continue; }
    if (ch === '"' || ch === "'") { quote = ch; cur += ch; continue; }
    if (ch === '(' || ch === '[') depth++;
    if (ch === ')' || ch === ']') depth--;
    if (ch === sep && depth === 0) { out.push(cur); cur = ''; continue; }
    cur += ch;
  }
  out.push(cur);
  return out;
}
function __hParseCompound(s) {
  var compound = { tag: null, id: null, classes: [], attrs: [], pseudos: [] };
  var i = 0;
  var tagMatch = s.match(/^(\*|[a-zA-Z][\w-]*)/);
  if (tagMatch) {
    compound.tag = tagMatch[1] === '*' ? '*' : tagMatch[1].toLowerCase();
    i = tagMatch[0].length;
  }
  while (i < s.length) {
    var ch = s.charAt(i);
    if (ch === '#' || ch === '.') {
      var m = s.substring(i + 1).match(/^[\w-]+/);
      if (!m) break;
      if (ch === '#') compound.id = m[0]; else compound.classes.push(m[0]);
      i += 1 + m[0].length;
    } else if (ch === '[') {
      var end = i + 1, quote = null;
      while (end < s.length) {
        var c = s.charAt(end);
        if (quote) { if (c === quote) quote = null; }
        else if (c === '"' || c === "'") quote = c;
        else if (c === ']') break;
        end++;
      }
      var inside = s.substring(i + 1, end);
      var am = inside.match(/^\s*([^\s~|^$*!=\]]+)\s*(?:(~=|\|=|\^=|\$=|\*=|!=|=)\s*(?:"([^"]*)"|'([^']*)'|([^\]]*?))\s*([is])?)?\s*$/);
      if (am) {
        compound.attrs.push({
          name: am[1].toLowerCase(), op: am[2] || null,
          value: am[3] !== undefined ? am[3]
            : (am[4] !== undefined ? am[4] : (am[5] || '').trim()),
          insensitive: am[6] === 'i'
        });
      }
      i = end + 1;
    } else if (ch === ':') {
      var pm = s.substring(i + 1).match(/^([a-zA-Z-]+)/);
      if (!pm) break;
      var pseudo = { name: pm[1].toLowerCase(), arg: null };
      i += 1 + pm[0].length;
      if (s.charAt(i) === '(') {
        var depth = 0, start = i;
        quote = null;
        while (i < s.length) {
          var pc = s.charAt(i);
          if (quote) { if (pc === quote) quote = null; }
          else if (pc === '"' || pc === "'") quote = pc;
          else if (pc === '(') depth++;
          else if (pc === ')') { depth--; if (depth === 0) { i++; break; } }
          i++;
        }
        pseudo.arg = s.substring(start + 1, i - 1).trim();
      }
      compound.pseudos.push(pseudo);
    } else {
      i++;
    }
  }
  return compound;
}
function __hParseSelectorGroup(s) {
  // 返回 [{compound, combinator}]，combinator 是与前一段的关系。
  var seq = [], cur = '', combinator = ' ', depth = 0, quote = null;
  var pendingSpace = false;
  function flush() {
    var text = cur.trim();
    if (text) seq.push({ compound: __hParseCompound(text), combinator: combinator });
    cur = '';
  }
  for (var i = 0; i < s.length; i++) {
    var ch = s.charAt(i);
    if (quote) { cur += ch; if (ch === quote) quote = null; continue; }
    if (ch === '"' || ch === "'") { quote = ch; cur += ch; continue; }
    if (ch === '(' || ch === '[') depth++;
    if (ch === ')' || ch === ']') depth--;
    if (depth === 0 && (ch === '>' || ch === '+' || ch === '~')) {
      flush();
      combinator = ch;
      pendingSpace = false;
      continue;
    }
    if (depth === 0 && /\s/.test(ch)) {
      if (cur.trim()) pendingSpace = true;
      continue;
    }
    if (pendingSpace) {
      flush();
      combinator = ' ';
      pendingSpace = false;
    }
    cur += ch;
  }
  flush();
  if (seq.length) seq[0].combinator = null;
  return seq;
}
function __hElementSiblings(node) {
  if (!node.parent) return [node];
  return node.parent.children.filter(function (c) { return c.tag.charAt(0) !== '#'; });
}
function __hPrevElementSibling(node) {
  var sibs = __hElementSiblings(node);
  var idx = sibs.indexOf(node);
  return idx > 0 ? sibs[idx - 1] : null;
}
function __hNthMatch(arg, index1) {
  arg = String(arg || '').replace(/\s+/g, '').toLowerCase();
  if (arg === 'odd') return index1 % 2 === 1;
  if (arg === 'even') return index1 % 2 === 0;
  var m = arg.match(/^([+-]?\d*)n([+-]\d+)?$/);
  if (m) {
    var a = m[1] === '' || m[1] === '+' ? 1 : (m[1] === '-' ? -1 : parseInt(m[1], 10));
    var b = m[2] ? parseInt(m[2], 10) : 0;
    if (a === 0) return index1 === b;
    var diff = index1 - b;
    return diff % a === 0 && diff / a >= 0;
  }
  return index1 === parseInt(arg, 10);
}
var __hPositional = { eq:1, lt:1, gt:1, first:1, last:1, even:1, odd:1 };
function __hMatchPseudo(node, pseudo) {
  var name = pseudo.name, arg = pseudo.arg;
  var sibs, idx;
  switch (name) {
    case 'has': return __hHas(node, arg);
    case 'not':
      return !__hSplitTop(arg, ',').some(function (g) {
        return __hMatchComplex(node, __hParseSelectorGroup(g.trim()));
      });
    case 'is': case 'matches-selector':
      return __hSplitTop(arg, ',').some(function (g) {
        return __hMatchComplex(node, __hParseSelectorGroup(g.trim()));
      });
    case 'contains':
      return __hText(node).toLowerCase().indexOf(String(arg).toLowerCase()) >= 0;
    case 'containsown':
      return __hOwnText(node).toLowerCase().indexOf(String(arg).toLowerCase()) >= 0;
    case 'containswholetext':
      return __hWholeText(node).toLowerCase().indexOf(String(arg).toLowerCase()) >= 0;
    case 'matches':
      try { return new RegExp(arg, 'i').test(__hText(node)); } catch (e) { return false; }
    case 'matchesown':
      try { return new RegExp(arg, 'i').test(__hOwnText(node)); } catch (e) { return false; }
    case 'empty':
      return __hDescendants(node, false).length === 0 && __hText(node) === '';
    case 'root': return node.tag === 'html';
    case 'link': return node.tag === 'a' && 'href' in node.attrs;
    case 'input':
      return ['input','select','textarea','button'].indexOf(node.tag) >= 0;
    case 'checked': case 'selected': case 'disabled':
      return name in node.attrs;
    case 'enabled': return !('disabled' in node.attrs);
    case 'first-child':
      return __hElementSiblings(node)[0] === node;
    case 'last-child':
      sibs = __hElementSiblings(node); return sibs[sibs.length - 1] === node;
    case 'only-child': return __hElementSiblings(node).length === 1;
    case 'nth-child':
      return __hNthMatch(arg, __hElementSiblings(node).indexOf(node) + 1);
    case 'nth-last-child':
      sibs = __hElementSiblings(node);
      return __hNthMatch(arg, sibs.length - sibs.indexOf(node));
    case 'first-of-type': case 'last-of-type': case 'only-of-type':
    case 'nth-of-type': case 'nth-last-of-type':
      sibs = __hElementSiblings(node).filter(function (c) { return c.tag === node.tag; });
      idx = sibs.indexOf(node);
      if (name === 'first-of-type') return idx === 0;
      if (name === 'last-of-type') return idx === sibs.length - 1;
      if (name === 'only-of-type') return sibs.length === 1;
      if (name === 'nth-of-type') return __hNthMatch(arg, idx + 1);
      return __hNthMatch(arg, sibs.length - idx);
    default:
      return true;
  }
}
function __hMatchCompound(node, compound) {
  if (node.tag.charAt(0) === '#') return false;
  if (compound.tag && compound.tag !== '*' && node.tag !== compound.tag) return false;
  if (compound.id !== null && node.attrs.id !== compound.id) return false;
  if (compound.classes.length) {
    var have = String(node.attrs['class'] || '').split(/\s+/);
    for (var i = 0; i < compound.classes.length; i++) {
      if (have.indexOf(compound.classes[i]) < 0) return false;
    }
  }
  for (var a = 0; a < compound.attrs.length; a++) {
    var cond = compound.attrs[a];
    var val = node.attrs[cond.name];
    if (!cond.op) { if (val === undefined) return false; continue; }
    if (val === undefined) {
      if (cond.op === '!=') continue;
      return false;
    }
    var v = cond.insensitive ? val.toLowerCase() : val;
    var want = cond.insensitive ? cond.value.toLowerCase() : cond.value;
    var ok = true;
    switch (cond.op) {
      case '=': ok = v === want; break;
      case '!=': ok = v !== want; break;
      case '^=': ok = v.indexOf(want) === 0; break;
      case '$=': ok = v.length >= want.length &&
        v.substring(v.length - want.length) === want; break;
      case '*=': ok = v.indexOf(want) >= 0; break;
      case '|=': ok = v === want || v.indexOf(want + '-') === 0; break;
      case '~=':
        // Jsoup 语义：[attr~=regex]。
        try { ok = new RegExp(cond.value, 'i').test(val); }
        catch (e) { ok = v.split(/\s+/).indexOf(want) >= 0; }
        break;
    }
    if (!ok) return false;
  }
  for (var p = 0; p < compound.pseudos.length; p++) {
    var pseudo = compound.pseudos[p];
    if (__hPositional[pseudo.name]) continue;
    if (!__hMatchPseudo(node, pseudo)) return false;
  }
  return true;
}
function __hMatchComplex(node, seq) {
  function matchAt(idx, current) {
    if (!current || !__hMatchCompound(current, seq[idx].compound)) return false;
    if (idx === 0) return true;
    var comb = seq[idx].combinator;
    if (comb === '>') return matchAt(idx - 1, current.parent);
    if (comb === '+') return matchAt(idx - 1, __hPrevElementSibling(current));
    if (comb === '~') {
      var sib = __hPrevElementSibling(current);
      while (sib) {
        if (matchAt(idx - 1, sib)) return true;
        sib = __hPrevElementSibling(sib);
      }
      return false;
    }
    var anc = current.parent;
    while (anc) {
      if (matchAt(idx - 1, anc)) return true;
      anc = anc.parent;
    }
    return false;
  }
  return seq.length > 0 && matchAt(seq.length - 1, node);
}
function __hHas(node, selector) {
  selector = String(selector || '').trim();
  var leading = null;
  if (/^[>+~]/.test(selector)) {
    leading = selector.charAt(0);
    selector = selector.substring(1).trim();
  }
  var groups = __hSplitTop(selector, ',').map(function (g) {
    return __hParseSelectorGroup(g.trim());
  });
  var candidates;
  if (leading === '+') {
    var sibs = __hElementSiblings(node);
    var next = sibs[sibs.indexOf(node) + 1];
    candidates = next ? [next] : [];
  } else if (leading === '~') {
    sibs = __hElementSiblings(node);
    candidates = sibs.slice(sibs.indexOf(node) + 1);
  } else {
    candidates = __hDescendants(node, false);
    if (leading === '>') {
      candidates = candidates.filter(function (c) { return c.parent === node; });
    }
  }
  return candidates.some(function (c) {
    return groups.some(function (seq) { return __hMatchComplex(c, seq); });
  });
}
function __hSelectNodes(root, selector) {
  selector = String(selector == null ? '' : selector).trim();
  if (!selector) return [];
  var candidates = __hDescendants(root, true);
  var matched = [];
  var matchedSet = new Set();
  __hSplitTop(selector, ',').forEach(function (groupText) {
    var seq = __hParseSelectorGroup(groupText.trim());
    if (!seq.length || seq.length > 32) return;
    var last = seq[seq.length - 1].compound;
    var positionals = last.pseudos.filter(function (p) {
      return __hPositional[p.name];
    });
    var groupMatched = candidates.filter(function (node) {
      return __hMatchComplex(node, seq);
    });
    positionals.forEach(function (p) {
      var arg = parseInt(p.arg, 10);
      groupMatched = groupMatched.filter(function (_, idx) {
        switch (p.name) {
          case 'eq': return idx === (arg < 0 ? groupMatched.length + arg : arg);
          case 'lt': return idx < arg;
          case 'gt': return idx > arg;
          case 'first': return idx === 0;
          case 'last': return idx === groupMatched.length - 1;
          case 'even': return idx % 2 === 0;
          case 'odd': return idx % 2 === 1;
        }
        return true;
      });
    });
    groupMatched.forEach(function (node) {
      if (!matchedSet.has(node)) { matchedSet.add(node); matched.push(node); }
    });
  });
  // 按文档顺序输出（Set 判定，避免大 DOM 上 indexOf 的 O(n^2)）。
  return candidates.filter(function (node) { return matchedSet.has(node); });
}
function __hBaseUriOf(node) {
  var cur = node;
  while (cur) {
    if (cur.baseUri) return cur.baseUri;
    cur = cur.parent;
  }
  return baseUrl || '';
}
function __hWrap(node) {
  if (!node) return null;
  if (node._wrap) return node._wrap;
  var el = { _node: node, __isJsoupElement: true };
  node._wrap = el;
  function isDoc() { return node.tag === '#document'; }
  el.tagName = function () { return isDoc() ? '#document' : node.tag; };
  el.nodeName = el.tagName;
  el.id = function () { return node.attrs.id || ''; };
  el.className = function () { return node.attrs['class'] || ''; };
  el.classNames = function () {
    var arr = String(node.attrs['class'] || '').split(/\s+/).filter(Boolean);
    arr.contains = function (c) { return arr.indexOf(c) >= 0; };
    arr.size = function () { return arr.length; };
    return arr;
  };
  el.hasClass = function (c) {
    return String(node.attrs['class'] || '').split(/\s+/).indexOf(c) >= 0;
  };
  el.addClass = function (c) {
    if (!el.hasClass(c)) {
      node.attrs['class'] = (el.className() + ' ' + c).trim();
    }
    return el;
  };
  el.removeClass = function (c) {
    node.attrs['class'] = String(node.attrs['class'] || '').split(/\s+/)
      .filter(function (x) { return x && x !== c; }).join(' ');
    return el;
  };
  el.toggleClass = function (c) {
    return el.hasClass(c) ? el.removeClass(c) : el.addClass(c);
  };
  el.attr = function (name, value) {
    name = String(name);
    if (value !== undefined) {
      node.attrs[name.toLowerCase()] = String(value);
      return el;
    }
    if (name.indexOf('abs:') === 0) {
      var raw = node.attrs[name.substring(4).toLowerCase()] || '';
      return raw ? __hResolveUrl(__hBaseUriOf(node), raw) : '';
    }
    var v = node.attrs[name.toLowerCase()];
    return v === undefined ? '' : v;
  };
  el.absUrl = function (name) { return el.attr('abs:' + name); };
  el.hasAttr = function (name) {
    return String(name).toLowerCase() in node.attrs;
  };
  el.removeAttr = function (name) {
    delete node.attrs[String(name).toLowerCase()];
    return el;
  };
  el.attributes = function () {
    var list = Object.keys(node.attrs).map(function (k) {
      return { getKey: function () { return k; },
        getValue: function () { return node.attrs[k]; },
        key: k, value: node.attrs[k] };
    });
    list.size = function () { return list.length; };
    list.get = function (k) { return node.attrs[String(k).toLowerCase()] || ''; };
    list.hasKey = function (k) { return String(k).toLowerCase() in node.attrs; };
    list.html = function () {
      return Object.keys(node.attrs).map(function (k) {
        return k + '="' + __hEscapeAttr(node.attrs[k]) + '"';
      }).join(' ');
    };
    return list;
  };
  el.text = function (value) {
    if (value !== undefined) {
      node.children = [];
      __hAppend(node, __hTextNode(String(value)));
      return el;
    }
    if (node.tag === '#text') return __hNormalizeText(node.data);
    return __hText(node);
  };
  el.ownText = function () { return __hOwnText(node); };
  el.wholeText = function () {
    return node.tag === '#text' ? node.data : __hWholeText(node);
  };
  el.html = function (value) {
    if (value !== undefined) {
      node.children = [];
      __hParseFragment(value).forEach(function (c) { __hAppend(node, c); });
      return el;
    }
    return __hInnerHtml(node);
  };
  el.outerHtml = function () { return __hOuterHtml(node); };
  el.data = function () {
    return node.children.map(function (c) {
      return c.tag === '#text' ? c.data : '';
    }).join('');
  };
  el.val = function (value) {
    if (value !== undefined) {
      if (node.tag === 'textarea') el.text(value);
      else node.attrs.value = String(value);
      return el;
    }
    if (node.tag === 'textarea') return __hWholeText(node).trim();
    if (node.tag === 'select') {
      var opts = __hDescendants(node, false).filter(function (c) {
        return c.tag === 'option';
      });
      var chosen = opts.filter(function (o) { return 'selected' in o.attrs; })[0] || opts[0];
      return chosen ? (chosen.attrs.value !== undefined
        ? chosen.attrs.value : __hText(chosen)) : '';
    }
    return node.attrs.value || '';
  };
  el.select = function (selector) {
    return __hElements(__hSelectNodes(node, selector));
  };
  el.selectFirst = function (selector) {
    var found = __hSelectNodes(node, selector);
    return found.length ? __hWrap(found[0]) : null;
  };
  el.is = function (selector) {
    return __hSplitTop(String(selector), ',').some(function (g) {
      return __hMatchComplex(node, __hParseSelectorGroup(g.trim()));
    });
  };
  el.closest = function (selector) {
    var cur = node;
    while (cur && cur.tag.charAt(0) !== '#') {
      if (__hWrap(cur).is(selector)) return __hWrap(cur);
      cur = cur.parent;
    }
    return null;
  };
  el.getElementById = function (id) {
    var found = __hDescendants(node, true).filter(function (c) {
      return c.attrs.id === id;
    })[0];
    return found ? __hWrap(found) : null;
  };
  el.getElementsByTag = function (tag) {
    tag = String(tag).toLowerCase();
    return __hElements(__hDescendants(node, true).filter(function (c) {
      return tag === '*' || c.tag === tag;
    }));
  };
  el.getElementsByClass = function (cls) {
    return __hElements(__hDescendants(node, true).filter(function (c) {
      return String(c.attrs['class'] || '').split(/\s+/).indexOf(cls) >= 0;
    }));
  };
  el.getElementsByAttribute = function (name) {
    name = String(name).toLowerCase();
    return __hElements(__hDescendants(node, true).filter(function (c) {
      return name in c.attrs;
    }));
  };
  el.getElementsByAttributeValue = function (name, value) {
    name = String(name).toLowerCase();
    return __hElements(__hDescendants(node, true).filter(function (c) {
      return c.attrs[name] === String(value);
    }));
  };
  el.getElementsByAttributeValueContaining = function (name, value) {
    name = String(name).toLowerCase();
    return __hElements(__hDescendants(node, true).filter(function (c) {
      return String(c.attrs[name] || '').indexOf(String(value)) >= 0;
    }));
  };
  el.getElementsContainingText = function (text) {
    text = String(text).toLowerCase();
    return __hElements(__hDescendants(node, false).filter(function (c) {
      return __hOwnText(c).toLowerCase().indexOf(text) >= 0;
    }));
  };
  el.getElementsContainingOwnText = el.getElementsContainingText;
  el.children = function () {
    return __hElements(node.children.filter(function (c) {
      return c.tag.charAt(0) !== '#';
    }));
  };
  el.child = function (i) {
    var kids = el.children();
    return kids[i] || null;
  };
  el.childNodeSize = function () { return node.children.length; };
  el.childNode = function (i) {
    return node.children[i] ? __hWrap(node.children[i]) : null;
  };
  el.childNodes = function () { return node.children.map(__hWrap); };
  el.parent = function () {
    return node.parent && node.parent.tag !== '#root'
      ? __hWrap(node.parent) : null;
  };
  el.parents = function () {
    var out = [], cur = node.parent;
    while (cur && cur.tag.charAt(0) !== '#') { out.push(cur); cur = cur.parent; }
    return __hElements(out);
  };
  el.nextElementSibling = function () {
    var sibs = __hElementSiblings(node);
    var next = sibs[sibs.indexOf(node) + 1];
    return next ? __hWrap(next) : null;
  };
  el.previousElementSibling = function () {
    var prev = __hPrevElementSibling(node);
    return prev ? __hWrap(prev) : null;
  };
  el.firstElementChild = function () { return el.child(0); };
  el.lastElementChild = function () {
    var kids = el.children();
    return kids.length ? kids[kids.length - 1] : null;
  };
  el.siblingElements = function () {
    return __hElements(__hElementSiblings(node).filter(function (c) {
      return c !== node;
    }));
  };
  el.elementSiblingIndex = function () {
    return __hElementSiblings(node).indexOf(node);
  };
  el.ownerDocument = function () {
    var cur = node;
    while (cur.parent) cur = cur.parent;
    return cur.tag === '#document' ? __hWrap(cur) : null;
  };
  el.baseUri = function () { return __hBaseUriOf(node); };
  el.remove = function () {
    if (node.parent) {
      var idx = node.parent.children.indexOf(node);
      if (idx >= 0) node.parent.children.splice(idx, 1);
      node.parent = null;
    }
    return el;
  };
  el.empty = function () { node.children = []; return el; };
  function insertNodes(html, where) {
    var nodes = __hParseFragment(html);
    if (where === 'append') nodes.forEach(function (c) { __hAppend(node, c); });
    else if (where === 'prepend') {
      nodes.reverse().forEach(function (c) {
        c.parent = node; node.children.unshift(c);
      });
    } else if (node.parent) {
      var idx = node.parent.children.indexOf(node);
      var at = where === 'before' ? idx : idx + 1;
      nodes.forEach(function (c, off) {
        c.parent = node.parent;
        node.parent.children.splice(at + off, 0, c);
      });
    }
    return el;
  }
  el.append = function (html) { return insertNodes(html, 'append'); };
  el.prepend = function (html) { return insertNodes(html, 'prepend'); };
  el.before = function (html) { return insertNodes(html, 'before'); };
  el.after = function (html) { return insertNodes(html, 'after'); };
  el.appendText = function (text) {
    __hAppend(node, __hTextNode(String(text)));
    return el;
  };
  el.prependText = function (text) {
    var t = __hTextNode(String(text));
    t.parent = node;
    node.children.unshift(t);
    return el;
  };
  el.appendElement = function (tag) {
    return __hWrap(__hAppend(node, __hNode(String(tag).toLowerCase())));
  };
  el.prependElement = function (tag) {
    var child = __hNode(String(tag).toLowerCase());
    child.parent = node;
    node.children.unshift(child);
    return __hWrap(child);
  };
  el.wrap = function (html) {
    var wrapperNodes = __hParseFragment(html);
    var wrapper = wrapperNodes.filter(function (c) {
      return c.tag.charAt(0) !== '#';
    })[0];
    if (!wrapper || !node.parent) return el;
    var idx = node.parent.children.indexOf(node);
    wrapper.parent = node.parent;
    node.parent.children[idx] = wrapper;
    var deepest = wrapper;
    while (true) {
      var kids = deepest.children.filter(function (c) {
        return c.tag.charAt(0) !== '#';
      });
      if (!kids.length) break;
      deepest = kids[0];
    }
    __hAppend(deepest, node);
    return el;
  };
  el.unwrap = function () {
    if (!node.parent) return null;
    var parent = node.parent;
    var idx = parent.children.indexOf(node);
    node.children.forEach(function (c, off) {
      c.parent = parent;
      parent.children.splice(idx + off, 0, c);
    });
    parent.children.splice(idx + node.children.length, 1);
    node.children = [];
    node.parent = null;
    return __hWrap(parent);
  };
  el.clone = function () {
    function copy(n) {
      var attrs = {};
      Object.keys(n.attrs).forEach(function (k) { attrs[k] = n.attrs[k]; });
      var c = __hNode(n.tag, attrs);
      c.data = n.data;
      n.children.forEach(function (child) { __hAppend(c, copy(child)); });
      return c;
    }
    return __hWrap(copy(node));
  };
  el.hasText = function () { return __hText(node) !== ''; };
  el.toString = function () { return __hOuterHtml(node); };
  el.toJSON = function () { return __hOuterHtml(node); };
  // Document 专有
  el.title = function (value) {
    var titleEl = __hDescendants(node, true).filter(function (c) {
      return c.tag === 'title';
    })[0];
    if (value !== undefined) {
      if (!titleEl) {
        var head = el.head();
        if (head) titleEl = head.appendElement('title')._node;
      }
      if (titleEl) __hWrap(titleEl).text(value);
      return el;
    }
    return titleEl ? __hText(titleEl) : '';
  };
  el.body = function () {
    var found = __hDescendants(node, true).filter(function (c) {
      return c.tag === 'body';
    })[0];
    return found ? __hWrap(found) : null;
  };
  el.head = function () {
    var found = __hDescendants(node, true).filter(function (c) {
      return c.tag === 'head';
    })[0];
    return found ? __hWrap(found) : null;
  };
  el.location = function () { return __hBaseUriOf(node); };
  el.createElement = function (tag) {
    return __hWrap(__hNode(String(tag).toLowerCase()));
  };
  el.charset = function () { return 'UTF-8'; };
  return el;
}
function __hElements(nodes) {
  var seen = [], wraps = [];
  (nodes || []).forEach(function (node) {
    var n = node && node.__isJsoupElement ? node._node : node;
    if (n && seen.indexOf(n) < 0) { seen.push(n); wraps.push(__hWrap(n)); }
  });
  var list = wraps.slice();
  list.size = function () { return list.length; };
  list.isEmpty = function () { return list.length === 0; };
  list.get = function (i) { return list[i] || null; };
  list.first = function () { return list[0] || null; };
  list.last = function () { return list[list.length - 1] || null; };
  list.eq = function (i) {
    var el = list[i < 0 ? list.length + i : i];
    return __hElements(el ? [el._node] : []);
  };
  list.text = function (value) {
    if (value !== undefined) {
      list.forEach(function (el) { el.text(value); });
      return list;
    }
    return list.map(function (el) { return el.text(); })
      .filter(Boolean).join(' ');
  };
  list.html = function (value) {
    if (value !== undefined) {
      list.forEach(function (el) { el.html(value); });
      return list;
    }
    return list.map(function (el) { return el.html(); }).join('\n');
  };
  list.outerHtml = function () {
    return list.map(function (el) { return el.outerHtml(); }).join('\n');
  };
  list.attr = function (name, value) {
    if (value !== undefined) {
      list.forEach(function (el) { el.attr(name, value); });
      return list;
    }
    for (var i = 0; i < list.length; i++) {
      if (list[i].hasAttr(name) || String(name).indexOf('abs:') === 0) {
        return list[i].attr(name);
      }
    }
    return '';
  };
  list.hasAttr = function (name) {
    return list.some(function (el) { return el.hasAttr(name); });
  };
  list.removeAttr = function (name) {
    list.forEach(function (el) { el.removeAttr(name); });
    return list;
  };
  list.addClass = function (c) {
    list.forEach(function (el) { el.addClass(c); }); return list;
  };
  list.removeClass = function (c) {
    list.forEach(function (el) { el.removeClass(c); }); return list;
  };
  list.toggleClass = function (c) {
    list.forEach(function (el) { el.toggleClass(c); }); return list;
  };
  list.hasClass = function (c) {
    return list.some(function (el) { return el.hasClass(c); });
  };
  list.val = function (value) {
    if (value !== undefined) {
      list.forEach(function (el) { el.val(value); });
      return list;
    }
    return list.length ? list[0].val() : '';
  };
  list.select = function (selector) {
    var out = [];
    list.forEach(function (el) {
      __hSelectNodes(el._node, selector).forEach(function (n) { out.push(n); });
    });
    return __hElements(out);
  };
  list.not = function (selector) {
    return __hElements(list.filter(function (el) {
      return !el.is(selector);
    }).map(function (el) { return el._node; }));
  };
  list.remove = function () {
    list.forEach(function (el) { el.remove(); });
    return list;
  };
  list.empty = function () {
    list.forEach(function (el) { el.empty(); });
    return list;
  };
  list.append = function (html) {
    list.forEach(function (el) { el.append(html); }); return list;
  };
  list.prepend = function (html) {
    list.forEach(function (el) { el.prepend(html); }); return list;
  };
  list.each = function (fn) {
    list.forEach(function (el, i) { fn.call(el, i, el); });
    return list;
  };
  list.toArray = function () { return list.slice(); };
  list.contains = function (el) { return list.indexOf(el) >= 0; };
  list.indexOf = function (el) { return Array.prototype.indexOf.call(list, el); };
  list.clone = function () {
    return __hElements(list.map(function (el) { return el.clone()._node; }));
  };
  list.toString = function () { return list.outerHtml(); };
  return list;
}
function __hConnection(url) {
  var conn = { _url: String(url), _data: {}, _method: 'GET', _body: null };
  conn.header = function () { return conn; };
  conn.headers = function () { return conn; };
  conn.cookie = function () { return conn; };
  conn.cookies = function () { return conn; };
  conn.userAgent = function () { return conn; };
  conn.referrer = function () { return conn; };
  conn.timeout = function () { return conn; };
  conn.ignoreContentType = function () { return conn; };
  conn.ignoreHttpErrors = function () { return conn; };
  conn.followRedirects = function () { return conn; };
  conn.maxBodySize = function () { return conn; };
  conn.proxy = function () { return conn; };
  conn.data = function (k, v) {
    if (k && typeof k === 'object') {
      Object.keys(k).forEach(function (key) { conn._data[key] = k[key]; });
    } else if (k !== undefined) conn._data[String(k)] = v;
    return conn;
  };
  conn.requestBody = function (body) { conn._body = String(body); return conn; };
  conn.method = function (m) {
    conn._method = String(m && m.name ? m.name() : m).toUpperCase();
    return conn;
  };
  conn.url = function (u) {
    if (u !== undefined) { conn._url = String(u); return conn; }
    return conn._url;
  };
  function formEncode() {
    return Object.keys(conn._data).map(function (k) {
      return encodeURIComponent(k) + '=' +
        encodeURIComponent(String(conn._data[k]));
    }).join('&');
  }
  function fetchBody() {
    if (conn._method === 'POST' || conn._body !== null) {
      return java.post(conn._url,
        conn._body !== null ? conn._body : formEncode()).body();
    }
    var u = conn._url;
    var query = formEncode();
    if (query) u += (u.indexOf('?') >= 0 ? '&' : '?') + query;
    return java.ajax(u);
  }
  conn.get = function () {
    return __hWrap(__hParseDocument(fetchBody(), conn._url));
  };
  conn.post = function () {
    conn._method = 'POST';
    return conn.get();
  };
  conn.execute = function () {
    var body = fetchBody();
    return {
      body: function () { return body; },
      bodyAsBytes: function () { return __utf8Bytes(body); },
      statusCode: function () { return 200; },
      statusMessage: function () { return 'OK'; },
      contentType: function () { return 'text/html'; },
      header: function () { return null; },
      headers: function () { return {}; },
      parse: function () {
        return __hWrap(__hParseDocument(body, conn._url));
      },
      url: function () { return conn._url; }
    };
  };
  return conn;
}
var __Jsoup = {
  parse: function (html, baseUri) {
    if (html && html.__isJsoupElement) return html;
    return __hWrap(__hParseDocument(html, baseUri));
  },
  parseBodyFragment: function (html, baseUri) {
    return __hWrap(__hParseDocument(html, baseUri));
  },
  connect: function (url) { return __hConnection(url); },
  clean: function (html) {
    var doc = __hWrap(__hParseDocument(html));
    doc.select('script,style,iframe,object,embed,form').remove();
    doc.select('*').each(function (_, el) {
      Object.keys(el._node.attrs).forEach(function (k) {
        if (/^on/i.test(k) || /^\s*javascript:/i.test(el._node.attrs[k])) {
          el.removeAttr(k);
        }
      });
    });
    var body = doc.body();
    return body ? body.html() : '';
  },
  isValid: function () { return true; }
};
__classNameOf(__Jsoup.parse, 'org.jsoup.Jsoup');
// Jsoup 本身是类对象：脚本可能 var Jsoup = org.jsoup.Jsoup; Jsoup.parse(...)
var __JsoupClass = __Jsoup;
__JsoupClass.__className = 'org.jsoup.Jsoup';
__JsoupClass.__isClass = true;
function __JElementsClass(init) {
  return __hElements(init || []);
}
__classNameOf(__JElementsClass, 'org.jsoup.select.Elements');
function __JDocumentClass(baseUri) {
  return __hWrap(__hParseDocument('', baseUri));
}
__classNameOf(__JDocumentClass, 'org.jsoup.nodes.Document');
function __JElementClass(tag) {
  return __hWrap(__hNode(String(tag || 'div').toLowerCase()));
}
__classNameOf(__JElementClass, 'org.jsoup.nodes.Element');
var org = {
  jsoup: {
    Jsoup: __JsoupClass,
    nodes: {
      Document: __JDocumentClass,
      Element: __JElementClass,
      TextNode: function (text) { return __hWrap(__hTextNode(String(text))); },
      Node: __JElementClass,
      Entities: {
        escape: function (s) { return __hEscapeText(s); },
        unescape: function (s) { return __hDecodeEntities(s); }
      },
      Attribute: function (k, v) {
        return { getKey: function () { return k; },
          getValue: function () { return v; } };
      },
      Attributes: function () { return __hWrap(__hNode('div')).attributes(); }
    },
    select: {
      Elements: __JElementsClass,
      Selector: {
        select: function (selector, root) {
          var node = root && root.__isJsoupElement ? root._node
            : __hParseDocument(String(root || ''));
          return __hElements(__hSelectNodes(node, selector));
        }
      },
      QueryParser: { parse: function (q) { return q; } },
      Collector: {}
    },
    safety: {
      Whitelist: { none: function () { return {}; },
        basic: function () { return {}; },
        relaxed: function () { return {}; },
        simpleText: function () { return {}; } },
      Safelist: { none: function () { return {}; },
        basic: function () { return {}; },
        relaxed: function () { return {}; } },
      Cleaner: function () {
        return { clean: function (doc) { return doc; },
          isValid: function () { return true; } };
      }
    },
    parser: {
      Parser: {
        htmlParser: function () {
          return { parseInput: function (html, baseUri) {
            return __hWrap(__hParseDocument(html, baseUri));
          } };
        },
        xmlParser: function () {
          return { parseInput: function (html, baseUri) {
            return __hWrap(__hParseDocument(html, baseUri));
          } };
        },
        unescapeEntities: function (s) { return __hDecodeEntities(s); }
      }
    },
    helper: { Validate: { notNull: function () {}, isTrue: function () {} } }
  }
};

// ---------- java.lang ----------
function __jStrValue(v) {
  if (v == null) return 'null';
  if (Array.isArray(v)) return __bytesToStr(__toBytes(v));
  if (v instanceof __JString) return v._s;
  return __JSString(v);
}
function __JString(v) {
  if (!(this instanceof __JString)) {
    return v == null ? 'null' : __JSString(__jStrValue(v));
  }
  this._s = v == null ? '' : __jStrValue(v);
  for (var i = 0; i < this._s.length; i++) this[i] = this._s.charAt(i);
}
__JString.prototype.length = function () { return this._s.length; };
__JString.prototype.charAt = function (i) { return this._s.charAt(i); };
__JString.prototype.codePointAt = function (i) {
  return this._s.codePointAt ? this._s.codePointAt(i) : this._s.charCodeAt(i);
};
__JString.prototype.substring = function (a, b) {
  return b === undefined ? this._s.substring(a) : this._s.substring(a, b);
};
__JString.prototype.subSequence = __JString.prototype.substring;
__JString.prototype.indexOf = function (s, from) {
  return this._s.indexOf(__jStrValue(s), from || 0);
};
__JString.prototype.lastIndexOf = function (s, from) {
  return from === undefined
    ? this._s.lastIndexOf(__jStrValue(s))
    : this._s.lastIndexOf(__jStrValue(s), from);
};
__JString.prototype.contains = function (s) {
  return this._s.indexOf(__jStrValue(s)) >= 0;
};
__JString.prototype.startsWith = function (s, from) {
  return this._s.indexOf(__jStrValue(s), from || 0) === (from || 0);
};
__JString.prototype.endsWith = function (s) {
  s = __jStrValue(s);
  return this._s.substring(this._s.length - s.length) === s;
};
__JString.prototype.equals = function (o) {
  return o != null && this._s === __jStrValue(o);
};
__JString.prototype.equalsIgnoreCase = function (o) {
  return o != null && this._s.toLowerCase() === __jStrValue(o).toLowerCase();
};
__JString.prototype.compareTo = function (o) {
  var s = __jStrValue(o);
  return this._s < s ? -1 : (this._s > s ? 1 : 0);
};
__JString.prototype.trim = function () { return this._s.trim(); };
__JString.prototype.strip = __JString.prototype.trim;
__JString.prototype.toLowerCase = function () { return this._s.toLowerCase(); };
__JString.prototype.toUpperCase = function () { return this._s.toUpperCase(); };
__JString.prototype.replace = function (a, b) {
  return this._s.split(__jStrValue(a)).join(__jStrValue(b));
};
__JString.prototype.replaceAll = function (regex, repl) {
  return this._s.replace(new RegExp(String(regex), 'g'), String(repl));
};
__JString.prototype.replaceFirst = function (regex, repl) {
  return this._s.replace(new RegExp(String(regex)), String(repl));
};
__JString.prototype.split = function (regex, limit) {
  var parts = this._s.split(new RegExp(String(regex)));
  return limit > 0 ? parts.slice(0, limit) : parts;
};
__JString.prototype.matches = function (regex) {
  return new RegExp('^(?:' + String(regex) + ')$').test(this._s);
};
__JString.prototype.getBytes = function () { return __utf8Bytes(this._s); };
__JString.prototype.hashCode = function () {
  var h = 0;
  for (var i = 0; i < this._s.length; i++) {
    h = ((h << 5) - h + this._s.charCodeAt(i)) | 0;
  }
  return h;
};
__JString.prototype.isEmpty = function () { return this._s.length === 0; };
__JString.prototype.isBlank = function () { return this._s.trim() === ''; };
__JString.prototype.concat = function (s) { return this._s + __jStrValue(s); };
__JString.prototype.repeat = function (n) {
  if (!this._s || !(n > 0)) return '';
  if (this._s.length * n > 16777216) throw new Error('repeat 结果过大');
  var out = '';
  for (var i = 0; i < n; i++) out += this._s;
  return out;
};
__JString.prototype.toCharArray = function () { return this._s.split(''); };
__JString.prototype.toString = function () { return this._s; };
__JString.prototype.valueOf = function () { return this._s; };
__JString.prototype.toJSON = function () { return this._s; };
__JString.valueOf = function (v) { return __jStrValue(v); };
__JString.format = function (fmt) {
  var args = Array.prototype.slice.call(arguments, 1), ai = 0;
  return String(fmt).replace(/%(\d+\$)?([.0-9]*)([sdfxX%n%])/g,
    function (m, pos, prec, conv) {
      if (conv === '%') return '%';
      if (conv === 'n') return '\n';
      var v = pos ? args[parseInt(pos, 10) - 1] : args[ai++];
      if (conv === 's') return __jStrValue(v);
      if (conv === 'd') return __JSString(Math.trunc(Number(v)));
      if (conv === 'x' || conv === 'X') {
        var hex = Math.trunc(Number(v)).toString(16);
        return conv === 'X' ? hex.toUpperCase() : hex;
      }
      if (conv === 'f') {
        var digits = prec && prec.charAt(0) === '.'
          ? parseInt(prec.substring(1), 10) : 6;
        return Number(v).toFixed(isNaN(digits) ? 6 : digits);
      }
      return m;
    });
};
__JString.join = function (delim) {
  var rest = Array.prototype.slice.call(arguments, 1);
  var items = rest.length === 1 && Array.isArray(rest[0]) ? rest[0] : rest;
  return items.map(__jStrValue).join(String(delim));
};
__classNameOf(__JString, 'java.lang.String');
function __JStringBuilder(init) {
  if (!(this instanceof __JStringBuilder)) return new __JStringBuilder(init);
  this._s = init == null ? '' : __jStrValue(init);
}
__JStringBuilder.prototype.append = function (v) {
  this._s += v == null ? 'null' : __jStrValue(v);
  return this;
};
__JStringBuilder.prototype.insert = function (offset, v) {
  this._s = this._s.substring(0, offset) + __jStrValue(v) +
    this._s.substring(offset);
  return this;
};
__JStringBuilder.prototype.delete = function (a, b) {
  this._s = this._s.substring(0, a) + this._s.substring(b);
  return this;
};
__JStringBuilder.prototype.deleteCharAt = function (i) {
  return this.delete(i, i + 1);
};
__JStringBuilder.prototype.replace = function (a, b, s) {
  this._s = this._s.substring(0, a) + __jStrValue(s) + this._s.substring(b);
  return this;
};
__JStringBuilder.prototype.reverse = function () {
  this._s = this._s.split('').reverse().join('');
  return this;
};
__JStringBuilder.prototype.length = function () { return this._s.length; };
__JStringBuilder.prototype.setLength = function (n) {
  if (!(n >= 0) || n > 16777216) throw new Error('setLength 过大');
  this._s = n <= this._s.length ? this._s.substring(0, n)
    : this._s + new Array(n - this._s.length + 1).join('\0');
};
__JStringBuilder.prototype.charAt = function (i) { return this._s.charAt(i); };
__JStringBuilder.prototype.substring = function (a, b) {
  return b === undefined ? this._s.substring(a) : this._s.substring(a, b);
};
__JStringBuilder.prototype.indexOf = function (s) {
  return this._s.indexOf(__jStrValue(s));
};
__JStringBuilder.prototype.toString = function () { return this._s; };
__JStringBuilder.prototype.valueOf = function () { return this._s; };
__JStringBuilder.prototype.toJSON = function () { return this._s; };
__classNameOf(__JStringBuilder, 'java.lang.StringBuilder');
function __jNumberClass(name, parse) {
  function Cls(v) {
    if (!(this instanceof Cls)) return parse(v);
    this._v = parse(v);
  }
  Cls.prototype.intValue = function () { return Math.trunc(this._v); };
  Cls.prototype.longValue = Cls.prototype.intValue;
  Cls.prototype.doubleValue = function () { return this._v; };
  Cls.prototype.floatValue = Cls.prototype.doubleValue;
  Cls.prototype.byteValue = function () { return Math.trunc(this._v) & 255; };
  Cls.prototype.shortValue = Cls.prototype.intValue;
  Cls.prototype.toString = function (radix) {
    return radix ? Math.trunc(this._v).toString(radix) : __JSString(this._v);
  };
  Cls.prototype.valueOf = function () { return this._v; };
  Cls.prototype.toJSON = function () { return this._v; };
  Cls.prototype.equals = function (o) {
    return o != null && this._v === Number(o.valueOf ? o.valueOf() : o);
  };
  Cls.prototype.compareTo = function (o) {
    var v = Number(o && o.valueOf ? o.valueOf() : o);
    return this._v < v ? -1 : (this._v > v ? 1 : 0);
  };
  Cls.valueOf = function (v, radix) { return parse(v, radix); };
  Cls.toString = function (v, radix) {
    return radix ? Math.trunc(Number(v)).toString(radix) : __JSString(v);
  };
  return __classNameOf(Cls, name);
}
var __JInteger = __jNumberClass('java.lang.Integer', function (v, radix) {
  return typeof v === 'string' ? parseInt(v, radix || 10) : Math.trunc(Number(v));
});
__JInteger.parseInt = function (s, radix) { return parseInt(String(s), radix || 10); };
__JInteger.parseUnsignedInt = __JInteger.parseInt;
__JInteger.toHexString = function (v) {
  return (Math.trunc(Number(v)) >>> 0).toString(16);
};
__JInteger.toBinaryString = function (v) {
  return (Math.trunc(Number(v)) >>> 0).toString(2);
};
__JInteger.toOctalString = function (v) {
  return (Math.trunc(Number(v)) >>> 0).toString(8);
};
__JInteger.MAX_VALUE = 2147483647;
__JInteger.MIN_VALUE = -2147483648;
var __JLong = __jNumberClass('java.lang.Long', function (v, radix) {
  return typeof v === 'string' ? parseInt(v, radix || 10) : Math.trunc(Number(v));
});
__JLong.parseLong = function (s, radix) { return parseInt(String(s), radix || 10); };
__JLong.toHexString = __JInteger.toHexString;
__JLong.MAX_VALUE = 9223372036854775807;
__JLong.MIN_VALUE = -9223372036854775808;
var __JDouble = __jNumberClass('java.lang.Double', function (v) {
  return Number(v);
});
__JDouble.parseDouble = function (s) { return parseFloat(String(s)); };
__JDouble.isNaN = function (v) { return isNaN(Number(v)); };
__JDouble.isInfinite = function (v) { return !isFinite(Number(v)); };
__JDouble.POSITIVE_INFINITY = Infinity;
__JDouble.NEGATIVE_INFINITY = -Infinity;
__JDouble.NaN = NaN;
var __JFloat = __jNumberClass('java.lang.Float', function (v) {
  return Number(v);
});
__JFloat.parseFloat = __JDouble.parseDouble;
var __JBoolean = {
  parseBoolean: function (s) { return String(s).toLowerCase() === 'true'; },
  valueOf: function (v) {
    return typeof v === 'boolean' ? v : __JBoolean.parseBoolean(v);
  },
  TRUE: true, FALSE: false
};
__JBoolean.__className = 'java.lang.Boolean';
__JBoolean.__isClass = true;
var __JCharacter = {
  isDigit: function (c) { return /[0-9]/.test(__JSString(c)); },
  isLetter: function (c) { return /[a-zA-Z\u00c0-\uffff]/.test(__JSString(c)); },
  isWhitespace: function (c) { return /\s/.test(__JSString(c)); },
  isUpperCase: function (c) { return __JSString(c) === __JSString(c).toUpperCase(); },
  isLowerCase: function (c) { return __JSString(c) === __JSString(c).toLowerCase(); },
  toLowerCase: function (c) { return __JSString(c).toLowerCase(); },
  toUpperCase: function (c) { return __JSString(c).toUpperCase(); },
  getNumericValue: function (c) {
    var n = parseInt(__JSString(c), 36);
    return isNaN(n) ? -1 : n;
  }
};
__JCharacter.__className = 'java.lang.Character';
__JCharacter.__isClass = true;
var __JSystem = {
  currentTimeMillis: function () { return Date.now(); },
  nanoTime: function () { return Date.now() * 1000000; },
  getProperty: function (k, def) {
    var props = { 'os.name': 'Android', 'java.version': '17',
      'file.separator': '/', 'line.separator': '\n',
      'user.home': '/data', 'java.io.tmpdir': '/data/cache' };
    return props[k] !== undefined ? props[k] : (def || null);
  },
  setProperty: function () { return null; },
  getenv: function () { return null; },
  exit: __unsupported('System.exit'),
  gc: function () {},
  out: { println: function () {}, print: function () {} },
  err: { println: function () {}, print: function () {} }
};
__JSystem.__className = 'java.lang.System';
__JSystem.__isClass = true;
var __JThread = {
  sleep: function () {},
  currentThread: function () {
    return { getName: function () { return 'main'; },
      getId: function () { return 1; }, isAlive: function () { return true; } };
  },
  yield: function () {}
};
__JThread.__className = 'java.lang.Thread';
__JThread.__isClass = true;
function __JObject() {}
__classNameOf(__JObject, 'java.lang.Object');
var __JClass = {
  forName: function (name) { return __lookupClass(String(name)); }
};
__JClass.__className = 'java.lang.Class';
__JClass.__isClass = true;
var __JRuntime = {
  getRuntime: function () {
    return { exec: __unsupported('Runtime.exec'),
      availableProcessors: function () { return 4; },
      maxMemory: function () { return 512 * 1024 * 1024; } };
  }
};
__JRuntime.__className = 'java.lang.Runtime';
__JRuntime.__isClass = true;

// ---------- java.util ----------
function __syncList(list) {
  Object.keys(list).forEach(function (k) {
    if (/^\d+$/.test(k)) delete list[k];
  });
  list._a.forEach(function (v, i) { list[i] = v; });
  list.length = list._a.length;
}
function __JArrayList(init) {
  if (!(this instanceof __JArrayList)) return new __JArrayList(init);
  this._a = Array.isArray(init) ? init.slice()
    : (init && init._a ? init._a.slice() : []);
  __syncList(this);
}
__JArrayList.prototype.add = function (a, b) {
  if (b !== undefined) this._a.splice(a, 0, b);
  else this._a.push(a);
  __syncList(this);
  return true;
};
__JArrayList.prototype.addAll = function (items) {
  var arr = Array.isArray(items) ? items : (items && items._a) || [];
  this._a = this._a.concat(arr);
  __syncList(this);
  return arr.length > 0;
};
__JArrayList.prototype.get = function (i) { return this._a[i]; };
__JArrayList.prototype.set = function (i, v) {
  var old = this._a[i];
  this._a[i] = v;
  __syncList(this);
  return old;
};
__JArrayList.prototype.remove = function (a) {
  var idx = typeof a === 'number' && a >= 0 && a < this._a.length
    ? a : this._a.indexOf(a);
  if (idx < 0) return typeof a === 'number' ? null : false;
  var removed = this._a.splice(idx, 1)[0];
  __syncList(this);
  return typeof a === 'number' ? removed : true;
};
__JArrayList.prototype.clear = function () { this._a = []; __syncList(this); };
__JArrayList.prototype.size = function () { return this._a.length; };
__JArrayList.prototype.isEmpty = function () { return this._a.length === 0; };
__JArrayList.prototype.contains = function (v) {
  return this._a.indexOf(v) >= 0;
};
__JArrayList.prototype.indexOf = function (v) { return this._a.indexOf(v); };
__JArrayList.prototype.lastIndexOf = function (v) {
  return this._a.lastIndexOf(v);
};
__JArrayList.prototype.toArray = function () { return this._a.slice(); };
__JArrayList.prototype.iterator = function () {
  var arr = this._a, i = 0;
  return { hasNext: function () { return i < arr.length; },
    next: function () { return arr[i++]; } };
};
__JArrayList.prototype.forEach = function (fn) { this._a.forEach(fn); };
__JArrayList.prototype.sort = function (cmp) {
  this._a.sort(cmp || function (a, b) {
    return __JSString(a) < __JSString(b) ? -1 : 1;
  });
  __syncList(this);
};
__JArrayList.prototype.subList = function (a, b) {
  return new __JArrayList(this._a.slice(a, b));
};
__JArrayList.prototype.push = function (v) { return this.add(v); };
__JArrayList.prototype.pop = function () {
  var v = this._a.pop(); __syncList(this); return v;
};
__JArrayList.prototype.peek = function () { return this._a[this._a.length - 1]; };
__JArrayList.prototype.toString = function () {
  return '[' + this._a.map(function (v) { return __JSString(v); }).join(', ') + ']';
};
__JArrayList.prototype.valueOf = function () { return this._a; };
__JArrayList.prototype.toJSON = function () { return this._a; };
__classNameOf(__JArrayList, 'java.util.ArrayList');
function __JHashMap(init) {
  if (!(this instanceof __JHashMap)) return new __JHashMap(init);
  this._m = {};
  this._keys = [];
  if (init && typeof init === 'object') {
    var src = init._m || init;
    var self = this;
    Object.keys(src).forEach(function (k) { self.put(k, src[k]); });
  }
}
__JHashMap.prototype.put = function (k, v) {
  k = __JSString(k);
  var old = this._m[k];
  if (!(k in this._m)) this._keys.push(k);
  this._m[k] = v;
  return old === undefined ? null : old;
};
__JHashMap.prototype.get = function (k) {
  var v = this._m[__JSString(k)];
  return v === undefined ? null : v;
};
__JHashMap.prototype.getOrDefault = function (k, def) {
  var v = this.get(k);
  return v === null ? def : v;
};
__JHashMap.prototype.containsKey = function (k) {
  return __JSString(k) in this._m;
};
__JHashMap.prototype.containsValue = function (v) {
  var self = this;
  return this._keys.some(function (k) { return self._m[k] === v; });
};
__JHashMap.prototype.remove = function (k) {
  k = __JSString(k);
  var old = this._m[k];
  delete this._m[k];
  this._keys = this._keys.filter(function (x) { return x !== k; });
  return old === undefined ? null : old;
};
__JHashMap.prototype.clear = function () { this._m = {}; this._keys = []; };
__JHashMap.prototype.size = function () { return this._keys.length; };
__JHashMap.prototype.isEmpty = function () { return this._keys.length === 0; };
__JHashMap.prototype.keySet = function () {
  return new __JArrayList(this._keys.slice());
};
__JHashMap.prototype.values = function () {
  var self = this;
  return new __JArrayList(this._keys.map(function (k) { return self._m[k]; }));
};
__JHashMap.prototype.entrySet = function () {
  var self = this;
  return new __JArrayList(this._keys.map(function (k) {
    return { getKey: function () { return k; },
      getValue: function () { return self._m[k]; },
      key: k, value: self._m[k] };
  }));
};
__JHashMap.prototype.putAll = function (other) {
  var src = other && other._m ? other._m : other;
  var self = this;
  Object.keys(src || {}).forEach(function (k) { self.put(k, src[k]); });
};
__JHashMap.prototype.forEach = function (fn) {
  var self = this;
  this._keys.forEach(function (k) { fn(k, self._m[k]); });
};
__JHashMap.prototype.toString = function () {
  var self = this;
  return '{' + this._keys.map(function (k) {
    return k + '=' + __JSString(self._m[k]);
  }).join(', ') + '}';
};
__JHashMap.prototype.toJSON = function () { return this._m; };
__classNameOf(__JHashMap, 'java.util.HashMap');
function __JHashSet(init) {
  if (!(this instanceof __JHashSet)) return new __JHashSet(init);
  this._a = [];
  var self = this;
  (Array.isArray(init) ? init : []).forEach(function (v) { self.add(v); });
}
__JHashSet.prototype.add = function (v) {
  if (this._a.indexOf(v) >= 0) return false;
  this._a.push(v);
  return true;
};
__JHashSet.prototype.addAll = function (items) {
  var self = this, changed = false;
  (Array.isArray(items) ? items : (items && items._a) || [])
    .forEach(function (v) { if (self.add(v)) changed = true; });
  return changed;
};
__JHashSet.prototype.contains = function (v) { return this._a.indexOf(v) >= 0; };
__JHashSet.prototype.remove = function (v) {
  var idx = this._a.indexOf(v);
  if (idx < 0) return false;
  this._a.splice(idx, 1);
  return true;
};
__JHashSet.prototype.size = function () { return this._a.length; };
__JHashSet.prototype.isEmpty = function () { return this._a.length === 0; };
__JHashSet.prototype.clear = function () { this._a = []; };
__JHashSet.prototype.iterator = function () {
  return new __JArrayList(this._a).iterator();
};
__JHashSet.prototype.toArray = function () { return this._a.slice(); };
__JHashSet.prototype.forEach = function (fn) { this._a.forEach(fn); };
__JHashSet.prototype.toString = function () {
  return '[' + this._a.join(', ') + ']';
};
__JHashSet.prototype.toJSON = function () { return this._a; };
__classNameOf(__JHashSet, 'java.util.HashSet');
var __JArrays = {
  asList: function () {
    var args = Array.prototype.slice.call(arguments);
    return new __JArrayList(args.length === 1 && Array.isArray(args[0])
      ? args[0] : args);
  },
  toString: function (arr) {
    var a = Array.isArray(arr) ? arr : (arr && arr._a) || [];
    return '[' + a.join(', ') + ']';
  },
  sort: function (arr, cmp) {
    var a = Array.isArray(arr) ? arr : arr._a;
    a.sort(cmp || function (x, y) {
      return __JSString(x) < __JSString(y) ? -1 : 1;
    });
  },
  copyOf: function (arr, len) {
    if (!(len >= 0) || len > 16777216) throw new Error('copyOf 长度过大');
    var a = (Array.isArray(arr) ? arr : arr._a).slice(0, len);
    while (a.length < len) a.push(0);
    return a;
  },
  equals: function (a, b) {
    return JSON.stringify(a) === JSON.stringify(b);
  },
  fill: function (arr, v) {
    var a = Array.isArray(arr) ? arr : arr._a;
    for (var i = 0; i < a.length; i++) a[i] = v;
  }
};
__JArrays.__className = 'java.util.Arrays';
__JArrays.__isClass = true;
var __JCollections = {
  sort: function (list, cmp) {
    var a = Array.isArray(list) ? list : list._a;
    a.sort(cmp || function (x, y) {
      return __JSString(x) < __JSString(y) ? -1 : 1;
    });
    if (list._a) __syncList(list);
  },
  reverse: function (list) {
    var a = Array.isArray(list) ? list : list._a;
    a.reverse();
    if (list._a) __syncList(list);
  },
  shuffle: function (list) {
    var a = Array.isArray(list) ? list : list._a;
    for (var i = a.length - 1; i > 0; i--) {
      var j = Math.floor(Math.random() * (i + 1));
      var t = a[i]; a[i] = a[j]; a[j] = t;
    }
    if (list._a) __syncList(list);
  },
  emptyList: function () { return new __JArrayList(); },
  emptyMap: function () { return new __JHashMap(); },
  emptySet: function () { return new __JHashSet(); },
  singletonList: function (v) { return new __JArrayList([v]); },
  unmodifiableList: function (l) { return l; },
  unmodifiableMap: function (m) { return m; }
};
__JCollections.__className = 'java.util.Collections';
__JCollections.__isClass = true;
var __JUUID = {
  randomUUID: function () {
    var id = java.randomUUID();
    return { toString: function () { return id; },
      valueOf: function () { return id; },
      toJSON: function () { return id; } };
  },
  fromString: function (s) {
    return { toString: function () { return String(s); },
      valueOf: function () { return String(s); } };
  }
};
__JUUID.__className = 'java.util.UUID';
__JUUID.__isClass = true;
function __JDate(ms) {
  if (!(this instanceof __JDate)) return new Date().toString();
  return new Date(ms === undefined ? Date.now() : ms);
}
__JDate.parse = function (s) { return Date.parse(String(s)); };
__classNameOf(__JDate, 'java.util.Date');
function __JRandom(seed) {
  if (!(this instanceof __JRandom)) return new __JRandom(seed);
}
__JRandom.prototype.nextInt = function (bound) {
  return bound ? Math.floor(Math.random() * bound)
    : Math.floor(Math.random() * 2147483647);
};
__JRandom.prototype.nextDouble = function () { return Math.random(); };
__JRandom.prototype.nextFloat = __JRandom.prototype.nextDouble;
__JRandom.prototype.nextLong = function () {
  return Math.floor(Math.random() * 9007199254740991);
};
__JRandom.prototype.nextBoolean = function () { return Math.random() < 0.5; };
__classNameOf(__JRandom, 'java.util.Random');
var __JBase64Util = {
  getEncoder: function () {
    return {
      encode: function (bytes) { return __utf8Bytes(__bytesToB64(__toBytes(bytes))); },
      encodeToString: function (bytes) { return __bytesToB64(__toBytes(bytes)); },
      withoutPadding: function () { return __JBase64Util.getEncoder(); }
    };
  },
  getDecoder: function () {
    return {
      decode: function (s) {
        return Array.isArray(s) ? __b64ToBytes(__bytesToStr(__toBytes(s)))
          : __b64ToBytes(s);
      }
    };
  },
  getMimeEncoder: function () { return __JBase64Util.getEncoder(); },
  getMimeDecoder: function () { return __JBase64Util.getDecoder(); },
  getUrlEncoder: function () { return __JBase64Util.getEncoder(); },
  getUrlDecoder: function () { return __JBase64Util.getDecoder(); }
};
__JBase64Util.__className = 'java.util.Base64';
__JBase64Util.__isClass = true;
function __JPattern(p, flags) {
  if (!(this instanceof __JPattern)) return new __JPattern(p, flags);
  this._p = String(p);
  this._flags = flags || 0;
}
__JPattern.prototype.pattern = function () { return this._p; };
__JPattern.prototype.matcher = function (s) {
  return new __JMatcher(this._p, String(s), this._flags);
};
__JPattern.prototype.split = function (s) {
  return String(s).split(new RegExp(this._p));
};
__JPattern.compile = function (p, flags) { return new __JPattern(p, flags); };
__JPattern.quote = function (s) {
  return String(s).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
};
__JPattern.CASE_INSENSITIVE = 2;
__JPattern.DOTALL = 32;
__JPattern.MULTILINE = 8;
__classNameOf(__JPattern, 'java.util.regex.Pattern');
function __JMatcher(p, s, flags) {
  this._p = p;
  this._s = s;
  var f = 'g';
  if (flags & 2) f += 'i';
  if (flags & 32) f += 's';
  if (flags & 8) f += 'm';
  this._re = new RegExp(p, f);
  this._m = null;
}
__JMatcher.prototype.find = function () {
  this._m = this._re.exec(this._s);
  if (this._m && this._m[0] === '') this._re.lastIndex++;
  return this._m !== null;
};
__JMatcher.prototype.group = function (i) {
  if (!this._m) return null;
  var v = this._m[i || 0];
  return v === undefined ? null : v;
};
__JMatcher.prototype.groupCount = function () {
  return this._m ? this._m.length - 1 : 0;
};
__JMatcher.prototype.start = function () {
  return this._m ? this._m.index : -1;
};
__JMatcher.prototype.end = function () {
  return this._m ? this._m.index + this._m[0].length : -1;
};
__JMatcher.prototype.replaceAll = function (repl) {
  return this._s.replace(new RegExp(this._p, 'g'), String(repl));
};
__JMatcher.prototype.replaceFirst = function (repl) {
  return this._s.replace(new RegExp(this._p), String(repl));
};
__JMatcher.prototype.matches = function () {
  return new RegExp('^(?:' + this._p + ')$').test(this._s);
};
__JMatcher.prototype.lookingAt = function () {
  return new RegExp('^(?:' + this._p + ')').test(this._s);
};
__JMatcher.prototype.reset = function (s) {
  if (s !== undefined) this._s = String(s);
  this._re.lastIndex = 0;
  this._m = null;
  return this;
};
__classNameOf(__JMatcher, 'java.util.regex.Matcher');
var __JLocale = {
  CHINA: 'zh_CN', CHINESE: 'zh', US: 'en_US', ENGLISH: 'en',
  getDefault: function () { return 'zh_CN'; }
};
__JLocale.__className = 'java.util.Locale';
__JLocale.__isClass = true;
function __JScanner(input) {
  if (!(this instanceof __JScanner)) return new __JScanner(input);
  this._lines = String(input == null ? '' : input).split(/\r?\n/);
  this._i = 0;
}
__JScanner.prototype.hasNextLine = function () {
  return this._i < this._lines.length;
};
__JScanner.prototype.nextLine = function () { return this._lines[this._i++]; };
__JScanner.prototype.hasNext = __JScanner.prototype.hasNextLine;
__JScanner.prototype.next = __JScanner.prototype.nextLine;
__JScanner.prototype.useDelimiter = function () { return this; };
__JScanner.prototype.close = function () {};
__classNameOf(__JScanner, 'java.util.Scanner');
function __JProperties() {
  if (!(this instanceof __JProperties)) return new __JProperties();
  __JHashMap.call(this);
}
__JProperties.prototype = Object.create(__JHashMap.prototype);
__JProperties.prototype.getProperty = function (k, def) {
  var v = this.get(k);
  return v === null ? (def || null) : v;
};
__JProperties.prototype.setProperty = function (k, v) { return this.put(k, v); };
__JProperties.prototype.load = __unsupported('Properties.load');
__classNameOf(__JProperties, 'java.util.Properties');

// ---------- java.net / io / text / security / math ----------
var __JURLEncoder = {
  encode: function (s) {
    return encodeURIComponent(String(s)).replace(/%20/g, '+')
      .replace(/[!'()*]/g, function (c) {
        return '%' + c.charCodeAt(0).toString(16).toUpperCase();
      });
  }
};
__JURLEncoder.__className = 'java.net.URLEncoder';
__JURLEncoder.__isClass = true;
var __JURLDecoder = {
  decode: function (s) {
    try { return decodeURIComponent(String(s).replace(/\+/g, ' ')); }
    catch (e) { return String(s); }
  }
};
__JURLDecoder.__className = 'java.net.URLDecoder';
__JURLDecoder.__isClass = true;
function __parseUrlParts(u) {
  var m = String(u).match(/^([a-zA-Z][a-zA-Z0-9+.-]*):\/\/([^/?#:]+)(?::(\d+))?([^?#]*)(\?[^#]*)?(#.*)?$/);
  if (!m) return { protocol: '', host: '', port: -1, path: String(u),
    query: null, ref: null, file: String(u) };
  return { protocol: m[1], host: m[2], port: m[3] ? parseInt(m[3], 10) : -1,
    path: m[4] || '/', query: m[5] ? m[5].substring(1) : null,
    ref: m[6] ? m[6].substring(1) : null,
    file: (m[4] || '/') + (m[5] || '') };
}
function __JURL(u) {
  if (!(this instanceof __JURL)) return new __JURL(u);
  this._u = String(u);
  this._p = __parseUrlParts(this._u);
}
__JURL.prototype.getProtocol = function () { return this._p.protocol; };
__JURL.prototype.getHost = function () { return this._p.host; };
__JURL.prototype.getPort = function () { return this._p.port; };
__JURL.prototype.getDefaultPort = function () {
  return this._p.protocol === 'https' ? 443 : 80;
};
__JURL.prototype.getPath = function () { return this._p.path; };
__JURL.prototype.getQuery = function () { return this._p.query; };
__JURL.prototype.getRef = function () { return this._p.ref; };
__JURL.prototype.getFile = function () { return this._p.file; };
__JURL.prototype.getAuthority = function () { return this._p.host; };
__JURL.prototype.toString = function () { return this._u; };
__JURL.prototype.toURI = function () { return new __JURI(this._u); };
__JURL.prototype.openConnection = function () {
  var u = this._u;
  return {
    connect: function () {},
    getInputStream: function () { return new __JByteArrayInputStream(java.ajax(u)); },
    getContentLength: function () { return -1; },
    setRequestProperty: function () {},
    addRequestProperty: function () {},
    setConnectTimeout: function () {},
    setReadTimeout: function () {},
    getResponseCode: function () { return 200; },
    getHeaderField: function () { return null; }
  };
};
__JURL.prototype.openStream = function () {
  return new __JByteArrayInputStream(java.ajax(this._u));
};
__classNameOf(__JURL, 'java.net.URL');
function __JURI(u) {
  if (!(this instanceof __JURI)) return new __JURI(u);
  this._u = String(u);
  this._p = __parseUrlParts(this._u);
}
__JURI.create = function (u) { return new __JURI(u); };
__JURI.prototype.getScheme = function () { return this._p.protocol; };
__JURI.prototype.getHost = function () { return this._p.host; };
__JURI.prototype.getPath = function () { return this._p.path; };
__JURI.prototype.getQuery = function () { return this._p.query; };
__JURI.prototype.getFragment = function () { return this._p.ref; };
__JURI.prototype.toString = function () { return this._u; };
__JURI.prototype.toURL = function () { return new __JURL(this._u); };
__JURI.prototype.resolve = function (rel) {
  return new __JURI(__hResolveUrl(this._u, String(rel)));
};
__classNameOf(__JURI, 'java.net.URI');
function __JByteArrayOutputStream() {
  if (!(this instanceof __JByteArrayOutputStream)) {
    return new __JByteArrayOutputStream();
  }
  this._bytes = [];
}
__JByteArrayOutputStream.prototype.write = function (v, off, len) {
  if (typeof v === 'number') this._bytes.push(v & 255);
  else {
    var bytes = __toBytes(v);
    if (off !== undefined) bytes = bytes.slice(off, off + (len || bytes.length));
    this._bytes = this._bytes.concat(bytes);
  }
};
__JByteArrayOutputStream.prototype.toByteArray = function () {
  return this._bytes.slice();
};
__JByteArrayOutputStream.prototype.toString = function () {
  return __bytesToStr(this._bytes);
};
__JByteArrayOutputStream.prototype.size = function () { return this._bytes.length; };
__JByteArrayOutputStream.prototype.reset = function () { this._bytes = []; };
__JByteArrayOutputStream.prototype.flush = function () {};
__JByteArrayOutputStream.prototype.close = function () {};
__classNameOf(__JByteArrayOutputStream, 'java.io.ByteArrayOutputStream');
function __JByteArrayInputStream(input) {
  if (!(this instanceof __JByteArrayInputStream)) {
    return new __JByteArrayInputStream(input);
  }
  this._bytes = Array.isArray(input) ? __toBytes(input)
    : __utf8Bytes(String(input == null ? '' : input));
  this._i = 0;
}
__JByteArrayInputStream.prototype.read = function (buf, off, len) {
  if (buf === undefined) {
    return this._i < this._bytes.length ? this._bytes[this._i++] : -1;
  }
  var count = Math.min(len || buf.length, this._bytes.length - this._i);
  for (var i = 0; i < count; i++) buf[(off || 0) + i] = this._bytes[this._i++];
  return count === 0 ? -1 : count;
};
__JByteArrayInputStream.prototype.readAllBytes = function () {
  var out = this._bytes.slice(this._i);
  this._i = this._bytes.length;
  return out;
};
__JByteArrayInputStream.prototype.available = function () {
  return this._bytes.length - this._i;
};
__JByteArrayInputStream.prototype.close = function () {};
__classNameOf(__JByteArrayInputStream, 'java.io.ByteArrayInputStream');
function __JBufferedReader(reader) {
  if (!(this instanceof __JBufferedReader)) return new __JBufferedReader(reader);
  var text = reader && reader._bytes
    ? __bytesToStr(reader.readAllBytes())
    : String(reader && reader._s !== undefined ? reader._s : (reader || ''));
  this._lines = text.split(/\r?\n/);
  this._i = 0;
}
__JBufferedReader.prototype.readLine = function () {
  return this._i < this._lines.length ? this._lines[this._i++] : null;
};
__JBufferedReader.prototype.read = function () {
  var line = this.readLine();
  return line === null ? -1 : line.charCodeAt(0);
};
__JBufferedReader.prototype.close = function () {};
__classNameOf(__JBufferedReader, 'java.io.BufferedReader');
function __JStringReader(s) {
  if (!(this instanceof __JStringReader)) return new __JStringReader(s);
  this._s = String(s == null ? '' : s);
}
__classNameOf(__JStringReader, 'java.io.StringReader');
function __JInputStreamReader(input) {
  if (!(this instanceof __JInputStreamReader)) return new __JInputStreamReader(input);
  this._s = input && input._bytes
    ? __bytesToStr(input.readAllBytes()) : String(input || '');
}
__classNameOf(__JInputStreamReader, 'java.io.InputStreamReader');
function __JFile(path) {
  if (!(this instanceof __JFile)) return new __JFile(path);
  this._path = String(path);
}
__JFile.prototype.getPath = function () { return this._path; };
__JFile.prototype.getName = function () {
  return this._path.split('/').pop();
};
__JFile.prototype.getAbsolutePath = function () { return this._path; };
__JFile.prototype.exists = function () { return false; };
__JFile.prototype.isFile = function () { return false; };
__JFile.prototype.isDirectory = function () { return false; };
__JFile.prototype.length = function () { return 0; };
__JFile.prototype.delete = function () { return false; };
__JFile.prototype.mkdirs = function () { return false; };
__JFile.prototype.toString = function () { return this._path; };
__JFile.separator = '/';
__classNameOf(__JFile, 'java.io.File');
function __JSimpleDateFormat(pattern) {
  if (!(this instanceof __JSimpleDateFormat)) {
    return new __JSimpleDateFormat(pattern);
  }
  this._pattern = String(pattern || 'yyyy-MM-dd HH:mm:ss');
}
__JSimpleDateFormat.prototype.format = function (date) {
  var d = date instanceof Date ? date : new Date(Number(date));
  function pad(v, len) {
    var s = __JSString(v);
    while (s.length < (len || 2)) s = '0' + s;
    return s;
  }
  return this._pattern
    .replace(/yyyy/g, pad(d.getFullYear(), 4))
    .replace(/yy/g, pad(d.getFullYear() % 100))
    .replace(/MM/g, pad(d.getMonth() + 1))
    .replace(/dd/g, pad(d.getDate()))
    .replace(/HH/g, pad(d.getHours()))
    .replace(/hh/g, pad(d.getHours() % 12 || 12))
    .replace(/mm/g, pad(d.getMinutes()))
    .replace(/ss/g, pad(d.getSeconds()))
    .replace(/SSS/g, pad(d.getMilliseconds(), 3));
};
__JSimpleDateFormat.prototype.parse = function (s) {
  var t = Date.parse(String(s).replace(/-/g, '/'));
  return new Date(isNaN(t) ? 0 : t);
};
__classNameOf(__JSimpleDateFormat, 'java.text.SimpleDateFormat');
function __JDecimalFormat(pattern) {
  if (!(this instanceof __JDecimalFormat)) return new __JDecimalFormat(pattern);
  this._pattern = String(pattern || '#.##');
}
__JDecimalFormat.prototype.format = function (v) {
  var dot = this._pattern.indexOf('.');
  var digits = dot < 0 ? 0 : this._pattern.length - dot - 1;
  return Number(v).toFixed(digits);
};
__JDecimalFormat.prototype.parse = function (s) { return parseFloat(String(s)); };
__classNameOf(__JDecimalFormat, 'java.text.DecimalFormat');
var __JMessageDigest = {
  getInstance: function (algo) {
    var buffer = [];
    return {
      update: function (data) { buffer = buffer.concat(__toBytes(data)); },
      digest: function (data) {
        var bytes = data === undefined ? buffer
          : buffer.concat(__toBytes(data));
        var hex = java.digestHex(__bytesToStr(bytes), String(algo));
        return hex ? __hexToBytes(hex) : [];
      },
      reset: function () { buffer = []; },
      getAlgorithm: function () { return String(algo); }
    };
  }
};
__JMessageDigest.__className = 'java.security.MessageDigest';
__JMessageDigest.__isClass = true;
function __JBigInteger(v, radix) {
  if (!(this instanceof __JBigInteger)) return new __JBigInteger(v, radix);
  if (typeof BigInt !== 'undefined') {
    try {
      this._v = Array.isArray(v)
        ? BigInt('0x' + (__bytesToHex(__toBytes(v)) || '0'))
        : BigInt(radix === 16 ? '0x' + String(v) : String(Math.trunc(Number(v)) === Number(v) && !/^-?\d+$/.test(String(v)) ? Math.trunc(Number(v)) : v));
    } catch (e) { this._v = BigInt(0); }
  } else {
    this._v = Number(v);
  }
}
function __bigOf(v) {
  return v instanceof __JBigInteger ? v._v
    : (typeof BigInt !== 'undefined' ? BigInt(Math.trunc(Number(v))) : Number(v));
}
__JBigInteger.prototype.add = function (o) {
  var r = new __JBigInteger(0); r._v = this._v + __bigOf(o); return r;
};
__JBigInteger.prototype.subtract = function (o) {
  var r = new __JBigInteger(0); r._v = this._v - __bigOf(o); return r;
};
__JBigInteger.prototype.multiply = function (o) {
  var r = new __JBigInteger(0); r._v = this._v * __bigOf(o); return r;
};
__JBigInteger.prototype.divide = function (o) {
  var r = new __JBigInteger(0); r._v = this._v / __bigOf(o); return r;
};
__JBigInteger.prototype.mod = function (o) {
  var r = new __JBigInteger(0); r._v = this._v % __bigOf(o); return r;
};
__JBigInteger.prototype.pow = function (n) {
  var r = new __JBigInteger(0);
  r._v = typeof BigInt !== 'undefined'
    ? this._v ** BigInt(n) : Math.pow(this._v, n);
  return r;
};
__JBigInteger.prototype.negate = function () {
  var r = new __JBigInteger(0); r._v = -this._v; return r;
};
__JBigInteger.prototype.abs = function () {
  var r = new __JBigInteger(0);
  r._v = this._v < 0 ? -this._v : this._v;
  return r;
};
__JBigInteger.prototype.compareTo = function (o) {
  var v = __bigOf(o);
  return this._v < v ? -1 : (this._v > v ? 1 : 0);
};
__JBigInteger.prototype.equals = function (o) {
  return o instanceof __JBigInteger && this._v === o._v;
};
__JBigInteger.prototype.intValue = function () { return Number(this._v); };
__JBigInteger.prototype.longValue = __JBigInteger.prototype.intValue;
__JBigInteger.prototype.toString = function (radix) {
  return this._v.toString(radix || 10);
};
__JBigInteger.prototype.toByteArray = function () {
  var hex = this._v.toString(16);
  if (hex.length % 2) hex = '0' + hex;
  return __hexToBytes(hex);
};
__JBigInteger.prototype.valueOf = function () { return Number(this._v); };
__JBigInteger.prototype.toJSON = function () { return this._v.toString(); };
__JBigInteger.valueOf = function (v) { return new __JBigInteger(v); };
__JBigInteger.ZERO = new __JBigInteger(0);
__JBigInteger.ONE = new __JBigInteger(1);
__JBigInteger.TEN = new __JBigInteger(10);
__classNameOf(__JBigInteger, 'java.math.BigInteger');
function __JBigDecimal(v) {
  if (!(this instanceof __JBigDecimal)) return new __JBigDecimal(v);
  this._v = Number(v && v._v !== undefined ? v._v : v);
}
__JBigDecimal.prototype.add = function (o) {
  return new __JBigDecimal(this._v + Number(o._v !== undefined ? o._v : o));
};
__JBigDecimal.prototype.subtract = function (o) {
  return new __JBigDecimal(this._v - Number(o._v !== undefined ? o._v : o));
};
__JBigDecimal.prototype.multiply = function (o) {
  return new __JBigDecimal(this._v * Number(o._v !== undefined ? o._v : o));
};
__JBigDecimal.prototype.divide = function (o) {
  return new __JBigDecimal(this._v / Number(o._v !== undefined ? o._v : o));
};
__JBigDecimal.prototype.setScale = function (scale) {
  var r = new __JBigDecimal(Number(this._v.toFixed(scale)));
  r._scale = scale;
  return r;
};
__JBigDecimal.prototype.doubleValue = function () { return this._v; };
__JBigDecimal.prototype.intValue = function () { return Math.trunc(this._v); };
__JBigDecimal.prototype.longValue = __JBigDecimal.prototype.intValue;
__JBigDecimal.prototype.toPlainString = function () {
  return this._scale !== undefined
    ? this._v.toFixed(this._scale) : __JSString(this._v);
};
__JBigDecimal.prototype.toString = __JBigDecimal.prototype.toPlainString;
__JBigDecimal.prototype.valueOf = function () { return this._v; };
__JBigDecimal.prototype.toJSON = function () { return this._v; };
__JBigDecimal.valueOf = function (v) { return new __JBigDecimal(v); };
__JBigDecimal.ZERO = new __JBigDecimal(0);
__JBigDecimal.ONE = new __JBigDecimal(1);
__JBigDecimal.TEN = new __JBigDecimal(10);
__classNameOf(__JBigDecimal, 'java.math.BigDecimal');

// ---------- javax.crypto ----------
function __JSecretKeySpec(key, algo) {
  if (!(this instanceof __JSecretKeySpec)) return new __JSecretKeySpec(key, algo);
  this._key = __toBytes(key);
  this._algo = String(algo || 'AES');
}
__JSecretKeySpec.prototype.getEncoded = function () { return this._key.slice(); };
__JSecretKeySpec.prototype.getAlgorithm = function () { return this._algo; };
__classNameOf(__JSecretKeySpec, 'javax.crypto.spec.SecretKeySpec');
function __JIvParameterSpec(iv) {
  if (!(this instanceof __JIvParameterSpec)) return new __JIvParameterSpec(iv);
  this._iv = __toBytes(iv);
}
__JIvParameterSpec.prototype.getIV = function () { return this._iv.slice(); };
__classNameOf(__JIvParameterSpec, 'javax.crypto.spec.IvParameterSpec');
var __JCipher = {
  ENCRYPT_MODE: 1, DECRYPT_MODE: 2, WRAP_MODE: 3, UNWRAP_MODE: 4,
  getInstance: function (transformation) {
    var mode = 1, key = null, iv = null, buffer = [];
    return {
      init: function (m, keySpec, ivSpec) {
        mode = m;
        key = keySpec && keySpec._key ? keySpec._key : __toBytes(keySpec);
        iv = ivSpec && ivSpec._iv ? ivSpec._iv
          : (ivSpec ? __toBytes(ivSpec) : null);
      },
      update: function (data) {
        buffer = buffer.concat(__toBytes(data));
        return [];
      },
      doFinal: function (data) {
        var bytes = data === undefined ? buffer
          : buffer.concat(__toBytes(data));
        buffer = [];
        return __aesCrypt(bytes, key, iv, String(transformation), mode === 2);
      },
      getAlgorithm: function () { return String(transformation); },
      getBlockSize: function () { return 16; }
    };
  }
};
__JCipher.__className = 'javax.crypto.Cipher';
__JCipher.__isClass = true;
var __JMac = {
  getInstance: function (algo) {
    var key = [], buffer = [];
    return {
      init: function (keySpec) {
        key = keySpec && keySpec._key ? keySpec._key : __toBytes(keySpec);
      },
      update: function (data) { buffer = buffer.concat(__toBytes(data)); },
      doFinal: function (data) {
        var bytes = data === undefined ? buffer
          : buffer.concat(__toBytes(data));
        buffer = [];
        var hex = java.HMacHex(__bytesToStr(bytes),
          String(algo), __bytesToStr(key));
        return hex ? __hexToBytes(hex) : [];
      },
      reset: function () { buffer = []; },
      getAlgorithm: function () { return String(algo); }
    };
  }
};
__JMac.__className = 'javax.crypto.Mac';
__JMac.__isClass = true;
var javax = {
  crypto: {
    Cipher: __JCipher,
    Mac: __JMac,
    spec: { SecretKeySpec: __JSecretKeySpec, IvParameterSpec: __JIvParameterSpec },
    KeyGenerator: { getInstance: __unsupported('KeyGenerator') }
  },
  script: { ScriptEngineManager: __unsupported('ScriptEngineManager') }
};

// ---------- org.json / fastjson / gson ----------
function __wrapJsonValue(v) {
  if (Array.isArray(v)) return new __JJSONArray(v);
  if (v && typeof v === 'object') return new __JJSONObject(v);
  return v;
}
function __unwrapJsonValue(v) {
  if (v instanceof __JJSONObject) return v._data;
  if (v instanceof __JJSONArray) return v._data;
  return v;
}
function __JJSONObject(input) {
  if (!(this instanceof __JJSONObject)) return new __JJSONObject(input);
  if (typeof input === 'string') {
    try { this._data = JSON.parse(input); }
    catch (e) { this._data = {}; }
  } else {
    this._data = input && typeof input === 'object' ? input : {};
  }
  var self = this;
  Object.keys(this._data).forEach(function (k) {
    if (!(k in self)) self[k] = __wrapJsonValue(self._data[k]);
  });
}
__JJSONObject.prototype.get = function (k) {
  return __wrapJsonValue(this._data[k]);
};
__JJSONObject.prototype.opt = function (k, def) {
  var v = this._data[k];
  return v === undefined || v === null ? (def || null) : __wrapJsonValue(v);
};
__JJSONObject.prototype.getString = function (k) {
  var v = this._data[k];
  return v === undefined || v === null ? '' : __JSString(v);
};
__JJSONObject.prototype.optString = function (k, def) {
  var v = this._data[k];
  return v === undefined || v === null ? (def || '') : __JSString(v);
};
__JJSONObject.prototype.getInt = function (k) {
  return Math.trunc(Number(this._data[k]) || 0);
};
__JJSONObject.prototype.optInt = function (k, def) {
  var v = Number(this._data[k]);
  return isNaN(v) ? (def || 0) : Math.trunc(v);
};
__JJSONObject.prototype.getLong = __JJSONObject.prototype.getInt;
__JJSONObject.prototype.optLong = __JJSONObject.prototype.optInt;
__JJSONObject.prototype.getDouble = function (k) {
  return Number(this._data[k]) || 0;
};
__JJSONObject.prototype.optDouble = function (k, def) {
  var v = Number(this._data[k]);
  return isNaN(v) ? (def || 0) : v;
};
__JJSONObject.prototype.getBoolean = function (k) {
  return this._data[k] === true || this._data[k] === 'true';
};
__JJSONObject.prototype.optBoolean = __JJSONObject.prototype.getBoolean;
__JJSONObject.prototype.getJSONObject = function (k) {
  return new __JJSONObject(this._data[k] || {});
};
__JJSONObject.prototype.optJSONObject = function (k) {
  return this._data[k] ? new __JJSONObject(this._data[k]) : null;
};
__JJSONObject.prototype.getJSONArray = function (k) {
  return new __JJSONArray(this._data[k] || []);
};
__JJSONObject.prototype.optJSONArray = function (k) {
  return this._data[k] ? new __JJSONArray(this._data[k]) : null;
};
__JJSONObject.prototype.put = function (k, v) {
  this._data[k] = __unwrapJsonValue(v);
  if (!(k in this)) this[k] = __wrapJsonValue(this._data[k]);
  return this;
};
__JJSONObject.prototype.has = function (k) { return k in this._data; };
__JJSONObject.prototype.isNull = function (k) {
  return this._data[k] === null || this._data[k] === undefined;
};
__JJSONObject.prototype.remove = function (k) {
  var old = this._data[k];
  delete this._data[k];
  return old;
};
__JJSONObject.prototype.length = function () {
  return Object.keys(this._data).length;
};
__JJSONObject.prototype.size = __JJSONObject.prototype.length;
__JJSONObject.prototype.keys = function () {
  var keys = Object.keys(this._data), i = 0;
  return { hasNext: function () { return i < keys.length; },
    next: function () { return keys[i++]; } };
};
__JJSONObject.prototype.keySet = function () {
  return new __JArrayList(Object.keys(this._data));
};
__JJSONObject.prototype.names = function () {
  return new __JJSONArray(Object.keys(this._data));
};
__JJSONObject.prototype.toString = function () {
  return JSON.stringify(this._data);
};
__JJSONObject.prototype.toJSON = function () { return this._data; };
__JJSONObject.prototype.toJSONString = __JJSONObject.prototype.toString;
__classNameOf(__JJSONObject, 'org.json.JSONObject');
function __JJSONArray(input) {
  if (!(this instanceof __JJSONArray)) return new __JJSONArray(input);
  if (typeof input === 'string') {
    try { this._data = JSON.parse(input); }
    catch (e) { this._data = []; }
  } else {
    this._data = Array.isArray(input) ? input : [];
  }
  var self = this;
  this._data.forEach(function (v, i) { self[i] = __wrapJsonValue(v); });
}
__JJSONArray.prototype.length = function () { return this._data.length; };
__JJSONArray.prototype.size = __JJSONArray.prototype.length;
__JJSONArray.prototype.get = function (i) {
  return __wrapJsonValue(this._data[i]);
};
__JJSONArray.prototype.opt = function (i, def) {
  var v = this._data[i];
  return v === undefined || v === null ? (def || null) : __wrapJsonValue(v);
};
__JJSONArray.prototype.getString = function (i) {
  var v = this._data[i];
  return v === undefined || v === null ? '' : __JSString(v);
};
__JJSONArray.prototype.optString = function (i, def) {
  var v = this._data[i];
  return v === undefined || v === null ? (def || '') : __JSString(v);
};
__JJSONArray.prototype.getInt = function (i) {
  return Math.trunc(Number(this._data[i]) || 0);
};
__JJSONArray.prototype.optInt = function (i, def) {
  var v = Number(this._data[i]);
  return isNaN(v) ? (def || 0) : Math.trunc(v);
};
__JJSONArray.prototype.getJSONObject = function (i) {
  return new __JJSONObject(this._data[i] || {});
};
__JJSONArray.prototype.optJSONObject = function (i) {
  return this._data[i] ? new __JJSONObject(this._data[i]) : null;
};
__JJSONArray.prototype.getJSONArray = function (i) {
  return new __JJSONArray(this._data[i] || []);
};
__JJSONArray.prototype.optJSONArray = function (i) {
  return this._data[i] ? new __JJSONArray(this._data[i]) : null;
};
__JJSONArray.prototype.put = function (a, b) {
  if (b === undefined) this._data.push(__unwrapJsonValue(a));
  else this._data[a] = __unwrapJsonValue(b);
  var self = this;
  this._data.forEach(function (v, i) { self[i] = __wrapJsonValue(v); });
  return this;
};
__JJSONArray.prototype.add = __JJSONArray.prototype.put;
__JJSONArray.prototype.isNull = function (i) {
  return this._data[i] === null || this._data[i] === undefined;
};
__JJSONArray.prototype.toString = function () {
  return JSON.stringify(this._data);
};
__JJSONArray.prototype.toJSON = function () { return this._data; };
__JJSONArray.prototype.toJSONString = __JJSONArray.prototype.toString;
__classNameOf(__JJSONArray, 'org.json.JSONArray');
org.json = {
  JSONObject: __JJSONObject,
  JSONArray: __JJSONArray,
  JSONTokener: function (s) {
    return { nextValue: function () {
      try { return __wrapJsonValue(JSON.parse(String(s))); }
      catch (e) { return null; }
    } };
  }
};
org.apache = {
  commons: {
    lang3: {
      StringUtils: {
        isBlank: function (s) { return s == null || String(s).trim() === ''; },
        isEmpty: function (s) { return s == null || String(s) === ''; },
        isNotBlank: function (s) { return s != null && String(s).trim() !== ''; },
        isNotEmpty: function (s) { return s != null && String(s) !== ''; },
        defaultString: function (s, def) {
          return s == null ? (def || '') : String(s);
        },
        join: function (arr, sep) {
          var a = Array.isArray(arr) ? arr : (arr && arr._a) || [];
          return a.join(sep === undefined ? '' : String(sep));
        },
        replace: function (s, a, b) {
          return String(s).split(String(a)).join(String(b));
        },
        substringBetween: function (s, open, close) {
          s = String(s);
          var a = s.indexOf(String(open));
          if (a < 0) return null;
          a += String(open).length;
          var b = s.indexOf(String(close), a);
          return b < 0 ? null : s.substring(a, b);
        },
        substringAfter: function (s, sep) {
          s = String(s);
          var i = s.indexOf(String(sep));
          return i < 0 ? '' : s.substring(i + String(sep).length);
        },
        substringBefore: function (s, sep) {
          s = String(s);
          var i = s.indexOf(String(sep));
          return i < 0 ? s : s.substring(0, i);
        },
        strip: function (s) { return String(s == null ? '' : s).trim(); },
        trim: function (s) { return s == null ? null : String(s).trim(); },
        leftPad: function (s, size, pad) {
          s = String(s); pad = String(pad === undefined ? ' ' : pad);
          if (!pad || !(size > s.length)) return s;
          if (size > 1048576) throw new Error('pad 结果过大');
          while (s.length < size) s = pad + s;
          return s;
        },
        rightPad: function (s, size, pad) {
          s = String(s); pad = String(pad === undefined ? ' ' : pad);
          if (!pad || !(size > s.length)) return s;
          if (size > 1048576) throw new Error('pad 结果过大');
          while (s.length < size) s += pad;
          return s;
        },
        repeat: function (s, n) {
          s = String(s);
          if (!s || !(n > 0)) return '';
          if (s.length * n > 16777216) throw new Error('repeat 结果过大');
          var out = '';
          for (var i = 0; i < n; i++) out += s;
          return out;
        },
        contains: function (s, sub) {
          return s != null && String(s).indexOf(String(sub)) >= 0;
        },
        startsWith: function (s, prefix) {
          return s != null && String(s).indexOf(String(prefix)) === 0;
        },
        endsWith: function (s, suffix) {
          s = String(s); suffix = String(suffix);
          return s.substring(s.length - suffix.length) === suffix;
        },
        split: function (s, sep) {
          return String(s).split(sep === undefined ? /\s+/ : String(sep));
        }
      }
    },
    codec: {
      binary: {
        Base64: {
          encodeBase64String: function (bytes) {
            return __bytesToB64(__toBytes(bytes));
          },
          encodeBase64: function (bytes) {
            return __utf8Bytes(__bytesToB64(__toBytes(bytes)));
          },
          decodeBase64: function (s) {
            return __b64ToBytes(Array.isArray(s)
              ? __bytesToStr(__toBytes(s)) : s);
          }
        }
      },
      digest: {
        DigestUtils: {
          md5Hex: function (s) { return java.md5Encode(__jStrValue(s)); },
          sha1Hex: function (s) { return java.digestHex(__jStrValue(s), 'SHA-1'); },
          sha256Hex: function (s) {
            return java.digestHex(__jStrValue(s), 'SHA-256');
          }
        }
      }
    }
  }
};
var com = {
  google: {
    gson: {
      Gson: function () {
        return {
          toJson: function (v) { return JSON.stringify(__unwrapJsonValue(v)); },
          fromJson: function (s) {
            try { return __wrapJsonValue(JSON.parse(String(s))); }
            catch (e) { return null; }
          }
        };
      },
      JsonParser: {
        parseString: function (s) {
          try { return __wrapJsonValue(JSON.parse(String(s))); }
          catch (e) { return null; }
        }
      }
    }
  },
  alibaba: {
    fastjson: {
      JSON: {
        parseObject: function (s) { return new __JJSONObject(String(s)); },
        parseArray: function (s) { return new __JJSONArray(String(s)); },
        parse: function (s) {
          try { return __wrapJsonValue(JSON.parse(String(s))); }
          catch (e) { return null; }
        },
        toJSONString: function (v) {
          return JSON.stringify(__unwrapJsonValue(v));
        }
      },
      JSONObject: __JJSONObject,
      JSONArray: __JJSONArray
    },
    fastjson2: {
      JSON: {
        parseObject: function (s) { return new __JJSONObject(String(s)); },
        parseArray: function (s) { return new __JJSONArray(String(s)); },
        toJSONString: function (v) {
          return JSON.stringify(__unwrapJsonValue(v));
        }
      },
      JSONObject: __JJSONObject,
      JSONArray: __JJSONArray
    }
  }
};
var cn = {
  hutool: {
    core: {
      util: {
        StrUtil: {
          isBlank: function (s) { return s == null || String(s).trim() === ''; },
          isEmpty: function (s) { return s == null || String(s) === ''; },
          isNotBlank: function (s) {
            return s != null && String(s).trim() !== '';
          },
          format: function (tpl) {
            var args = Array.prototype.slice.call(arguments, 1), i = 0;
            return String(tpl).replace(/\{\}/g, function () {
              return __jStrValue(args[i++]);
            });
          },
          subBetween: function (s, open, close) {
            return org.apache.commons.lang3.StringUtils
              .substringBetween(s, open, close);
          }
        },
        ReUtil: {
          get: function (regex, s, group) {
            var m = String(s).match(new RegExp(String(regex)));
            return m ? (m[group || 0] || '') : '';
          },
          findAll: function (regex, s, group) {
            var re = new RegExp(String(regex), 'g'), out = [], m;
            while ((m = re.exec(String(s))) !== null) {
              out.push(m[group || 0]);
              if (m.index === re.lastIndex) re.lastIndex++;
            }
            return new __JArrayList(out);
          },
          replaceAll: function (s, regex, repl) {
            return String(s).replace(new RegExp(String(regex), 'g'),
              String(repl));
          },
          isMatch: function (regex, s) {
            return new RegExp(String(regex)).test(String(s));
          }
        },
        HexUtil: {
          encodeHexStr: function (s) { return java.hexEncode(__jStrValue(s)); },
          decodeHexStr: function (s) { return java.hexDecodeToString(s); }
        },
        URLUtil: {
          encode: function (s) { return __JURLEncoder.encode(s); },
          decode: function (s) { return __JURLDecoder.decode(s); }
        },
        RandomUtil: {
          randomString: function (len) {
            var chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
            var out = '';
            for (var i = 0; i < len; i++) {
              out += chars.charAt(Math.floor(Math.random() * chars.length));
            }
            return out;
          },
          randomInt: function (min, max) {
            if (max === undefined) { max = min; min = 0; }
            return min + Math.floor(Math.random() * (max - min));
          }
        }
      },
      codec: {
        Base64: {
          encode: function (s) { return __b64enc(__jStrValue(s)); },
          decodeStr: function (s) { return __b64dec(s); },
          decode: function (s) { return __b64ToBytes(s); }
        }
      }
    },
    crypto: {
      SecureUtil: {
        md5: function (s) { return java.md5Encode(__jStrValue(s)); },
        sha1: function (s) { return java.digestHex(__jStrValue(s), 'SHA-1'); },
        sha256: function (s) {
          return java.digestHex(__jStrValue(s), 'SHA-256');
        }
      }
    }
  }
};
var android = {
  util: {
    Base64: {
      DEFAULT: 0, NO_PADDING: 1, NO_WRAP: 2, CRLF: 4, URL_SAFE: 8,
      encodeToString: function (bytes) {
        return __bytesToB64(__toBytes(bytes));
      },
      encode: function (bytes) {
        return __utf8Bytes(__bytesToB64(__toBytes(bytes)));
      },
      decode: function (s) {
        return __b64ToBytes(Array.isArray(s)
          ? __bytesToStr(__toBytes(s)) : s);
      }
    },
    Log: {
      d: function () { return 0; }, i: function () { return 0; },
      e: function () { return 0; }, w: function () { return 0; },
      v: function () { return 0; }
    }
  },
  text: {
    TextUtils: {
      isEmpty: function (s) { return s == null || String(s) === ''; },
      equals: function (a, b) { return __JSString(a) === __JSString(b); },
      join: function (delim, arr) {
        var a = Array.isArray(arr) ? arr : (arr && arr._a) || [];
        return a.join(String(delim));
      },
      htmlEncode: function (s) { return __hEscapeText(s); }
    }
  },
  net: {
    Uri: {
      parse: function (u) { return new __JURI(u); },
      encode: function (s) { return encodeURIComponent(String(s)); },
      decode: function (s) { return __JURLDecoder.decode(s); }
    }
  },
  os: {
    Build: { MODEL: 'Pixel 7', BRAND: 'google', MANUFACTURER: 'Google',
      VERSION: { SDK_INT: 33, RELEASE: '13' } }
  }
};

// ---------- Packages 根与 import 语义 ----------
var __javaLang = {
  String: __JString,
  StringBuilder: __JStringBuilder,
  StringBuffer: __JStringBuilder,
  Integer: __JInteger,
  Long: __JLong,
  Double: __JDouble,
  Float: __JFloat,
  Boolean: __JBoolean,
  Character: __JCharacter,
  Byte: __jNumberClass('java.lang.Byte', function (v) {
    return Math.trunc(Number(v)) & 255;
  }),
  Short: __jNumberClass('java.lang.Short', function (v) {
    return Math.trunc(Number(v));
  }),
  Math: Math,
  System: __JSystem,
  Thread: __JThread,
  Object: __JObject,
  Class: __JClass,
  Runtime: __JRuntime,
  ProcessBuilder: __unsupported('ProcessBuilder'),
  StringCoding: {},
  reflect: { Array: {
    newInstance: function (cls, len) { return new Array(len); },
    getLength: function (arr) { return arr.length; },
    get: function (arr, i) { return arr[i]; },
    set: function (arr, i, v) { arr[i] = v; }
  } }
};
var __javaUtil = {
  ArrayList: __JArrayList,
  LinkedList: __JArrayList,
  Vector: __JArrayList,
  Stack: __JArrayList,
  HashMap: __JHashMap,
  LinkedHashMap: __JHashMap,
  TreeMap: __JHashMap,
  Hashtable: __JHashMap,
  HashSet: __JHashSet,
  LinkedHashSet: __JHashSet,
  TreeSet: __JHashSet,
  Arrays: __JArrays,
  Collections: __JCollections,
  UUID: __JUUID,
  Date: __JDate,
  Random: __JRandom,
  Base64: __JBase64Util,
  Locale: __JLocale,
  Scanner: __JScanner,
  Properties: __JProperties,
  regex: { Pattern: __JPattern, Matcher: __JMatcher },
  concurrent: {},
  stream: { Collectors: {}, Stream: {} },
  function: {}
};
var __javaPkg = {
  lang: __javaLang,
  util: __javaUtil,
  net: { URLEncoder: __JURLEncoder, URLDecoder: __JURLDecoder,
    URL: __JURL, URI: __JURI,
    InetAddress: { getByName: __unsupported('InetAddress.getByName') } },
  io: { ByteArrayOutputStream: __JByteArrayOutputStream,
    ByteArrayInputStream: __JByteArrayInputStream,
    BufferedReader: __JBufferedReader,
    StringReader: __JStringReader,
    InputStreamReader: __JInputStreamReader,
    File: __JFile,
    IOException: Error },
  text: { SimpleDateFormat: __JSimpleDateFormat,
    DecimalFormat: __JDecimalFormat,
    NumberFormat: { getInstance: function () {
      return new __JDecimalFormat('#,##0.##');
    } } },
  security: { MessageDigest: __JMessageDigest,
    SecureRandom: __JRandom },
  math: { BigInteger: __JBigInteger, BigDecimal: __JBigDecimal,
    RoundingMode: { HALF_UP: 'HALF_UP', HALF_DOWN: 'HALF_DOWN',
      UP: 'UP', DOWN: 'DOWN', CEILING: 'CEILING', FLOOR: 'FLOOR' } },
  nio: { charset: { StandardCharsets: { UTF_8: 'UTF-8', GBK: 'GBK',
    ISO_8859_1: 'ISO-8859-1', US_ASCII: 'US-ASCII' },
    Charset: { forName: function (n) { return String(n); } } },
    file: { Files: __unsupported('java.nio.file.Files'),
      Paths: { get: function (p) { return String(p); } } } },
  sql: {},
  awt: {}
};
// 全局 java 是 Legado 宿主对象，同时挂上包路径，
// 使 java.lang.String / java.util.ArrayList 这类写法也能用。
java.lang = __javaLang;
java.util = __javaUtil;
java.net = __javaPkg.net;
java.io = __javaPkg.io;
java.text = __javaPkg.text;
java.security = __javaPkg.security;
java.math = __javaPkg.math;
java.nio = __javaPkg.nio;
var Packages = {
  org: org, java: __javaPkg, javax: javax, android: android,
  com: com, cn: cn, net: {}, io: {}, edu: {}
};
function __lookupClass(name) {
  var parts = String(name).split('.');
  var cur = Packages;
  for (var i = 0; i < parts.length; i++) {
    if (cur == null) break;
    cur = cur[parts[i]];
  }
  if (cur === undefined) {
    throw new Error('不支持的 Java 类：' + name);
  }
  return cur;
}
var __builtinNames = { String:1, Number:1, Boolean:1, Math:1, Date:1,
  Object:1, Array:1, Error:1, RegExp:1, JSON:1, Promise:1, Symbol:1,
  Map:1, Set:1, WeakMap:1, WeakSet:1, parseInt:1, parseFloat:1,
  isNaN:1, isFinite:1, encodeURIComponent:1, decodeURIComponent:1 };
function __importIntoScope(pkg, explicit) {
  if (!pkg || typeof pkg !== 'object' && typeof pkg !== 'function') return;
  if (pkg.__isClass && pkg.__className) {
    var className = pkg.__className.split('.').pop();
    // importClass(java.lang.String) 明确要求时才覆盖 JS 内置；
    // __JString/__JDate 平调用返回原始值，不会弄坏 shim 内部调用。
    if (explicit || !__builtinNames[className]) {
      globalThis[className] = pkg;
    }
    return;
  }
  Object.keys(pkg).forEach(function (k) {
    var v = pkg[k];
    if (v && (v.__isClass || typeof v === 'function')) {
      if (!__builtinNames[k]) globalThis[k] = v;
    }
  });
}
function importPackage(pkg) { __importIntoScope(pkg, false); }
function importClass(cls) { __importIntoScope(cls, true); }
function JavaImporter() {
  for (var i = 0; i < arguments.length; i++) {
    __importIntoScope(arguments[i], false);
  }
  return {};
}
var Java = {
  type: function (name) { return __lookupClass(name); },
  from: function (v) { return Array.isArray(v) ? v.slice() : v; },
  to: function (v) { return v; },
  isJavaObject: function () { return false; },
  typeName: function (v) {
    return v && v.__className ? v.__className : typeof v;
  }
};
// 裸 Jsoup 写法兜底（部分源省了 importPackage）。
var Jsoup = __JsoupClass;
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
          for (final item in parsed.take(500))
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
    for (final segment in segments.take(500)) {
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
      final bookUrl = _validUrlSpec(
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
        // tocUrl 求值结果不是 URL（整段 JSON 等）时存空，
        // 目录回退到详情页 body 解析，见 toc()。
        tocUrl: _validUrlSpec(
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
      bookMap: _bookJsMap(source, book),
    );
    // Legado 语义：init 选出的元素是后续字段规则的作用域根，
    // 不生效时 author/kind 这类相对选择器会串到整页其他位置。
    dynamic scope = fetched.text;
    try {
      scope = await _applyInitRule(rule['init'] ?? '', fetched.text, ctx);
    } catch (_) {}
    Future<String> field(String name) async {
      final fieldRule = rule[name] ?? '';
      if (fieldRule.trim().isEmpty) return '';
      try {
        final value =
            await _evalFirstAsync(fieldRule, scope, ctx.fork());
        if (value.trim().isNotEmpty) return value;
      } catch (_) {
        // 作用域求值抛错（如 tocUrl @js: 对 init 选出的对象做
        // JSON.parse(result)）不等于规则失效，整页再试一次。
      }
      // 作用域内没取到/抛错时回退整页（部分源 init 只是预处理，
      // tocUrl 脚本常按整页原文写）。
      if (!identical(scope, fetched.text)) {
        try {
          return await _evalFirstAsync(fieldRule, fetched.text, ctx.fork());
        } catch (_) {}
      }
      return '';
    }

    String pick(String value, String fallback) =>
        value.trim().isEmpty ? fallback : value;
    // 缓存详情页 body：tocUrl 为空/不合法/等于详情页时，
    // toc() 直接在这份内容上解析目录（Legado 语义）。
    if (fetched.text.length <= 8 * 1024 * 1024) {
      _lastDetail = (
        bookUrl: book.bookUrl,
        fetched: fetched,
        at: DateTime.now().millisecondsSinceEpoch,
      );
    }
    // tocUrl 规则结果校验：@js: 返回 result、JSONPath 取到对象
    // 时结果是整段详情 JSON，不是 URL，按「无独立目录地址」
    // 处理；等于详情页地址同理。旧书架里已存的坏 tocUrl
    // 也在这里清掉，不再回退保留。
    var tocUrl = '';
    final tocRule = rule['tocUrl'] ?? '';
    if (tocRule.trim().isEmpty) {
      lastTocUrlDebug = 'tocUrl规则无';
    } else {
      final raws = <String>[];
      final contents = <dynamic>[
        scope,
        if (!identical(scope, fetched.text)) fetched.text,
      ];
      for (final content in contents) {
        String raw;
        try {
          final items =
              await _evalItemsAsync(tocRule, content, ctx.fork());
          raw = items.isEmpty
              ? ''
              : _tocUrlRawFromItem(items.first, ctx);
        } catch (error) {
          raw = '求值抛错：$error';
        }
        raws.add(raw.trim());
        final candidate = _validUrlSpec(fetched.finalUrl, raw.trim());
        if (candidate.isNotEmpty &&
            !_sameUrlSpec(candidate, fetched.finalUrl) &&
            !_sameUrlSpec(candidate, book.bookUrl)) {
          tocUrl = candidate;
          break;
        }
      }
      final hint = raws.join(' | ').replaceAll(RegExp(r'\s+'), ' ');
      lastTocUrlDebug = 'tocUrl规则有，原始结果 '
          '${hint.length > 140 ? '${hint.substring(0, 140)}…' : hint}';
    }
    if (tocUrl.isEmpty) {
      final kept = _validUrlSpec(fetched.finalUrl, book.tocUrl);
      if (kept.isNotEmpty &&
          !_sameUrlSpec(kept, fetched.finalUrl) &&
          !_sameUrlSpec(kept, book.bookUrl)) {
        tocUrl = kept;
      }
    }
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
      tocUrl: tocUrl,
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
    // 已存的 tocUrl 先消毒：旧版可能把整段详情 JSON 存成了
    // tocUrl（规则结果不是 URL），这种一律清掉走详情页解析。
    final storedToc = _validUrlSpec(
      _sourceBaseUrl(source),
      effectiveBook.tocUrl,
    );
    if (storedToc != effectiveBook.tocUrl) {
      effectiveBook = effectiveBook.copyWith(tocUrl: storedToc);
    }
    // tocUrl 常只写在 ruleBookInfo 里（@js: 拼 API 地址等），
    // 调用方没先拉详情时这里补拉。补拉后 tocUrl 仍为空，
    // 说明目录就在详情页 body 里（Legado 语义），下面直接
    // 用缓存的详情内容解析，不再请求。
    if (effectiveBook.tocUrl.isEmpty &&
        (source.ruleBookInfo['tocUrl'] ?? '').trim().isNotEmpty) {
      try {
        effectiveBook = await bookInfo(effectiveBook);
      } catch (_) {}
    }
    // 独立目录页优先；没有（空/不合法/等于详情页）就解析
    // 详情页 body。独立目录页抓取失败或匹配 0 章时，
    // 再回退详情页 body 试一次——不少源详情 JSON 直接带
    // 全量章节，tocUrl 只是摆设或已失效。
    final detailUrl = effectiveBook.bookUrl;
    final primaryUrl = effectiveBook.tocUrl.isNotEmpty &&
            !_sameUrlSpec(effectiveBook.tocUrl, detailUrl)
        ? effectiveBook.tocUrl
        : detailUrl;
    ({
      List<NovelChapterRef> chapters,
      int matched,
      String firstPage,
      String debug,
    }) result;
    Object? primaryError;
    try {
      result = await _tocPages(
        source,
        effectiveBook,
        rule,
        chapterList,
        reverse,
        primaryUrl,
        firstFetched:
            primaryUrl == detailUrl ? _cachedDetail(detailUrl) : null,
      );
    } catch (error) {
      if (primaryUrl == detailUrl) rethrow;
      primaryError = error;
      result = (
        chapters: const [],
        matched: 0,
        firstPage: primaryUrl,
        debug: '',
      );
    }
    var usedDetailBody = primaryUrl == detailUrl;
    if (result.chapters.isEmpty && primaryUrl != detailUrl) {
      try {
        final fallback = await _tocPages(
          source,
          effectiveBook,
          rule,
          chapterList,
          reverse,
          detailUrl,
          firstFetched: _cachedDetail(detailUrl),
        );
        if (fallback.chapters.isNotEmpty) {
          result = fallback;
          usedDetailBody = true;
          primaryError = null;
        }
      } catch (_) {}
    }
    // 详情 body 解析 0 章、但源写了 tocUrl 规则：多半 tocUrl
    // 求值丢了（作用域/缓存问题），强制重拉详情再试目录接口。
    if (result.chapters.isEmpty &&
        usedDetailBody &&
        (source.ruleBookInfo['tocUrl'] ?? '').trim().isNotEmpty) {
      try {
        final refreshed = await bookInfo(effectiveBook);
        if (refreshed.tocUrl.isNotEmpty &&
            !_sameUrlSpec(refreshed.tocUrl, detailUrl)) {
          final retry = await _tocPages(
            source,
            refreshed,
            rule,
            chapterList,
            reverse,
            refreshed.tocUrl,
          );
          if (retry.chapters.isNotEmpty) {
            result = retry;
            usedDetailBody = false;
            primaryError = null;
          }
        }
      } catch (_) {}
    }
    final chapters = result.chapters;
    lastTocDebug = '目录页 ${result.firstPage}'
        '${usedDetailBody ? '（详情页内容）' : ''}，'
        '匹配 ${result.matched} 项，章节 ${chapters.length}'
        '${result.debug.isEmpty ? '' : '，${result.debug}'}'
        '${chapters.isEmpty && lastTocUrlDebug.isNotEmpty ? '，$lastTocUrlDebug' : ''}';
    if (chapters.isEmpty) {
      if (primaryError != null) throw primaryError;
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

  /// 缓存的详情页 body（15 分钟内、同一 bookUrl 才用）。
  _Fetched? _cachedDetail(String bookUrl) {
    final cached = _lastDetail;
    if (cached == null) return null;
    if (DateTime.now().millisecondsSinceEpoch - cached.at >
        15 * 60 * 1000) {
      return null;
    }
    if (cached.bookUrl != bookUrl &&
        !_sameUrlSpec(cached.bookUrl, bookUrl)) {
      return null;
    }
    return cached.fetched;
  }

  /// 从 [firstUrl] 起逐页解析目录（nextTocUrl 跟页，上限 20 页）。
  /// [firstFetched] 非空时第一页直接用这份内容（详情页 body），
  /// 不发请求。匹配 0 章不抛错、返回空表，由调用方决定回退；
  /// 第一页抓取/解析抛错则上抛，后续页失败保留已抓章节。
  Future<
      ({
        List<NovelChapterRef> chapters,
        int matched,
        String firstPage,
        String debug,
      })> _tocPages(
    BookSource source,
    NovelBook effectiveBook,
    Map<String, String> rule,
    String chapterList,
    bool reverse,
    String firstUrl, {
    _Fetched? firstFetched,
  }) async {
    var pageUrl = firstUrl;
    final chapters = <NovelChapterRef>[];
    final seenUrls = <String>{};
    final visitedPages = <String>{};
    var matchedItems = 0;
    var firstPageUrl = pageUrl;
    var firstDebug = '';
    for (var page = 0; page < 20; page++) {
      if (pageUrl.isEmpty || !visitedPages.add(pageUrl)) break;
      if (page == 0) firstPageUrl = pageUrl;
      final _Fetched fetched;
      if (page == 0 && firstFetched != null) {
        fetched = firstFetched;
      } else {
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
      }
      final ctx = _Ctx(
        source: source,
        baseUrl: fetched.finalUrl,
        bookMap: _bookJsMap(source, effectiveBook),
      );
      final preUpdateJs = rule['preUpdateJs'] ?? '';
      if (preUpdateJs.trim().isNotEmpty) {
        try {
          await _evalItemsAsync(preUpdateJs, fetched.text, ctx);
        } catch (_) {}
      }
      // ruleToc.init（Legado 语义）：先求值替换作用域再跑
      // chapterList。不少 API 源 init 里 java.ajax 拉目录
      // 接口或 $.data 取嵌套层，跳过 init 时 chapterList
      // 在详情 JSON 上匹配 0 项。init 失败不吞：与
      // chapterList 同等报错，方便定位。
      final initRule = rule['init'] ?? '';
      final dynamic tocScope;
      try {
        tocScope = await _applyInitRule(initRule, fetched.text, ctx);
      } catch (_) {
        if (chapters.isNotEmpty) break;
        rethrow;
      }
      if (page == 0) {
        final trimmed = fetched.text.trimLeft();
        final kind = trimmed.startsWith('{') || trimmed.startsWith('[')
            ? 'JSON'
            : 'HTML/文本';
        final ruleHint = chapterList.replaceAll(RegExp(r'\s+'), ' ');
        firstDebug = 'init ${initRule.trim().isEmpty ? '无' : '有'}，'
            '规则 ${ruleHint.length > 60 ? '${ruleHint.substring(0, 60)}…' : ruleHint}，'
            '内容 $kind ${fetched.text.length} 字';
      }
      List<dynamic> items;
      try {
        items = _flattenListItems(
          await _evalItemsAsync(chapterList, tocScope, ctx),
        );
      } catch (_) {
        if (chapters.isNotEmpty) break;
        rethrow;
      }
      if (page == 0 && items.isEmpty && _lastJsonPathDebug.isNotEmpty) {
        firstDebug = '$firstDebug，路径 $_lastJsonPathDebug';
      }
      matchedItems += items.length;
      if (reverse) items = items.reversed.toList();
      for (final item in items.take(30000)) {
        if (chapters.length >= 30000) break;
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
          url = _validUrlSpec(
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
          url = _validUrlSpec(fetched.finalUrl, _fallbackChapterUrl(item));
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
          final resolved = _validUrlSpec(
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
    return (
      chapters: chapters,
      matched: matchedItems,
      firstPage: firstPageUrl,
      debug: firstDebug,
    );
  }

  /// 最近一次目录抓取的诊断（目录页地址/匹配项数/章节数），
  /// 调试台与目录为空的错误信息里显示，排查目录规则用。
  String lastTocDebug = '';

  /// 最近一次 ruleBookInfo.tocUrl 求值诊断（规则有无/原始结果），
  /// 目录为空的错误信息里带上，截图即可定位 tocUrl 卡在哪层。
  String lastTocUrlDebug = '';

  /// tocUrl 规则结果转原始字符串：JS 返回 {url, method, headers}
  /// 对象时拼回 URL 规格；其余走通用转字符串。
  String _tocUrlRawFromItem(dynamic item, _Ctx ctx) {
    if (item is Map) {
      final url = '${item['url'] ?? item['href'] ?? item['tocUrl'] ?? ''}'
          .trim();
      if (url.isNotEmpty) {
        final options = <String, dynamic>{
          for (final entry in item.entries)
            if (!['url', 'href', 'tocUrl'].contains('${entry.key}'))
              '${entry.key}': entry.value,
        };
        return options.isEmpty ? url : '$url,${jsonEncode(options)}';
      }
    }
    return _itemToString(item, ctx);
  }

  /// chapterName 没取到时的兜底：元素文本 / JSON 常见键名。
  String _fallbackChapterTitle(dynamic item) {
    if (item is dom.Element) return _cleanField(_elementText(item));
    if (item is String) {
      // chapterList @js: 直接返回标题字符串表时用它本身；
      // JSON/HTML 串不冒充标题。
      final text = item.trim();
      if (text.isNotEmpty &&
          text.length <= 200 &&
          !text.startsWith('{') &&
          !text.startsWith('[') &&
          !text.contains('<')) {
        return _cleanField(text);
      }
      return '';
    }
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
        bookMap: _bookJsMap(source, book),
        chapterMap: {
          ...chapter.toJson(),
          'bookUrl': book.bookUrl,
        },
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
      if (text.trim().isNotEmpty) {
        paragraphs.add(text.trim());
        final totalChars =
            paragraphs.fold<int>(0, (sum, part) => sum + part.length);
        if (totalChars > 6 * 1024 * 1024) {
          debugLines.add('正文累计超过 6MB，停止跟页');
          break;
        }
      }
      incomplete = _looksIncomplete(fetched.text);
      // 正文分页：站点常把一章拆成多页（第(1/3)页、本章未完请翻页），
      // 必须跟完所有子页，只取第一页正文就截在半句上。
      // 1) 书源 nextContentUrl 规则的全部候选（规则可能返回上一章/
      //    目录/下一章/下一页一排链接，只取第一个会误判已访而停）；
      // 2) 页面里文字为「下一页」类的链接（标签语义明确，不再要求
      //    路径长得像子页——/123/2.html、目录式章节等写法太多）；
      // 3) 页面明说未完却无链接时合成子页地址逐个试。
      final candidates = <String>[];
      void addCandidate(String value, [int depth = 0]) {
        if (depth > 8 || candidates.length >= 500) return;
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
            for (final item in parsed.take(500)) {
              addCandidate('$item', depth + 1);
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
    if (!html.contains('<') || html.length > 8 * 1024 * 1024) return '';
    if (_htmlTooDeep(html)) return '';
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
      // 超长行必是正文：跳过导航/广告/标题的逐行正则扫描
      // （整章无换行时对 MB 级单行反复 replaceAll 会卡死）。
      if (line.length > 2000) {
        seenBody = true;
        if (out.isEmpty || out.last != line) out.add(line);
        continue;
      }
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
    var text = value.length > 262144 ? value.substring(0, 262144) : value;
    if (text.contains('<')) text = htmlToText(text);
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _cleanIntro(String value) {
    var text = value.length > 262144 ? value.substring(0, 262144) : value;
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
    if (input.length > 24 * 1024 * 1024 || _htmlTooDeep(input)) {
      return _decodeEntities(
        input.replaceAll(RegExp(r'<[^>]*>'), '\n'),
      ).trim();
    }
    final document = html_parser.parse(input);
    final root = document.body ?? document.documentElement;
    if (root == null) return '';
    final buffer = StringBuffer();
    // 显式栈迭代代替递归 walk：深嵌套 DOM 递归爆栈。
    // 栈元素 (节点, 是否为块级收尾标记, 深度)。
    final stack = <(dom.Node?, bool, int)>[(root, false, 0)];
    var visited = 0;
    while (stack.isNotEmpty) {
      if (++visited > 500000) break;
      final (node, isClose, depth) = stack.removeLast();
      if (isClose) {
        buffer.write('\n');
        continue;
      }
      if (node == null || depth > 3000) continue;
      if (node is dom.Text) {
        buffer.write(node.data);
        continue;
      }
      if (node is! dom.Element) continue;
      final tag = (node.localName ?? '').toLowerCase();
      if (tag == 'script' || tag == 'style' || tag == 'noscript') {
        continue;
      }
      if (tag == 'a' && _isNavText(node.text.trim())) continue;
      if (tag == 'br') {
        buffer.write('\n');
        continue;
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
        continue;
      }
      final block = const {
        'p', 'div', 'li', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
        'tr', 'blockquote', 'section', 'article', 'pre',
      }.contains(tag);
      if (block) buffer.write('\n');
      if (block) stack.add((null, true, depth));
      final children = node.nodes;
      for (var i = children.length - 1; i >= 0; i--) {
        stack.add((children[i], false, depth + 1));
      }
    }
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
    // &#99999999999999999999; 之类实体 int.parse 直接抛错、
    // 超 0x10FFFF 的 fromCharCode 抛 RangeError，都是正文里
    // 一个坏实体整章崩溃。解析失败/越界保留原文。
    String entityChar(String digits, int radix, String raw) {
      final code = int.tryParse(digits, radix: radix);
      if (code == null || code <= 0 || code > 0x10FFFF) return raw;
      return String.fromCharCode(code);
    }

    decoded = decoded.replaceAllMapped(
      RegExp(r'&#(\d+);'),
      (match) => entityChar(match.group(1)!, 10, match.group(0)!),
    );
    decoded = decoded.replaceAllMapped(
      RegExp(r'&#x([0-9a-fA-F]+);'),
      (match) => entityChar(match.group(1)!, 16, match.group(0)!),
    );
    return decoded;
  }
}

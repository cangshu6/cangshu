import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 直播接口 HTTP 封装：dart:io HttpClient，无新依赖。
/// 每平台一份 cookie 罐（内存 + 由 LiveStore 持久化注入/回收）。
class LiveHttp {
  LiveHttp({Map<String, String>? cookies}) : cookies = cookies ?? {};

  final Map<String, String> cookies;
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  String get cookieHeader =>
      cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');

  void absorbSetCookie(List<String> values) {
    for (final v in values) {
      final first = v.split(';').first;
      final i = first.indexOf('=');
      if (i > 0) cookies[first.substring(0, i).trim()] = first.substring(i + 1).trim();
    }
  }

  Future<({int status, String body, Uri uri})> request(
    String url, {
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
    bool followRedirects = true,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..userAgent = _ua;
    try {
      final req = await client.openUrl(method, Uri.parse(url));
      req.followRedirects = followRedirects;
      req.headers.set(HttpHeaders.acceptHeader, '*/*');
      if (cookies.isNotEmpty) {
        req.headers.set(HttpHeaders.cookieHeader, cookieHeader);
      }
      headers.forEach(req.headers.set);
      if (body != null) req.write(body);
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final setCookies = resp.headers[HttpHeaders.setCookieHeader];
      if (setCookies != null) absorbSetCookie(setCookies);
      final bytes = <int>[];
      await for (final chunk in resp.timeout(const Duration(seconds: 20))) {
        bytes.addAll(chunk);
        if (bytes.length > 16 * 1024 * 1024) break;
      }
      var text = utf8.decode(bytes, allowMalformed: true);
      // gzip 由 HttpClient 自动解；个别站点返回 deflate 残留时原样交上层。
      return (status: resp.statusCode, body: text, uri: resp.redirects.isEmpty ? Uri.parse(url) : resp.redirects.last.location);
    } finally {
      client.close(force: true);
    }
  }

  Future<dynamic> getJson(String url, {Map<String, String> headers = const {}}) async {
    final r = await request(url, headers: headers);
    if (r.status >= 400) throw HttpException('HTTP ${r.status}', uri: Uri.parse(url));
    return jsonDecode(r.body);
  }

  Future<String> getText(String url, {Map<String, String> headers = const {}}) async {
    final r = await request(url, headers: headers);
    if (r.status >= 400) throw HttpException('HTTP ${r.status}', uri: Uri.parse(url));
    return r.body;
  }

  Future<dynamic> postFormJson(String url, Map<String, String> form,
      {Map<String, String> headers = const {}}) async {
    final body = form.entries
        .map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    final r = await request(url,
        method: 'POST',
        body: body,
        headers: {
          HttpHeaders.contentTypeHeader: 'application/x-www-form-urlencoded',
          ...headers,
        });
    if (r.status >= 400) throw HttpException('HTTP ${r.status}', uri: Uri.parse(url));
    return jsonDecode(r.body);
  }
}

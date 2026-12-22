import 'dart:async';
import 'dart:io';

/// 仓鼠电视联网拉取（直播源订阅 / EPG）：dart:io HttpClient，
/// 与电台目录同一套路（无 http 包依赖）。失败抛带中文说明的异常，
/// UI 直接把 message 摆给用户。
class TvFetchException implements Exception {
  const TvFetchException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 浏览器 UA（默认）与 okhttp UA：不少 .php 直播源接口只认
/// okhttp（TVBox 同款），浏览器 UA 会返回主机商 HTML 页，
/// 导入解析不到频道时换 okhttp 重试（见 tv_store）。
const tvBrowserUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const tvOkhttpUserAgent = 'okhttp/3.15';

Future<List<int>> tvFetchBytes(
  String url, {
  int maxBytes = 32 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 60),
  String userAgent = tvBrowserUserAgent,
}) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    throw const TvFetchException('地址不正确，需以 http:// 或 https:// 开头');
  }
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    // 部分订阅站按 UA 拦默认 dart UA，伪装成常见浏览器。
    ..userAgent = userAgent;
  try {
    final request = await client.getUrl(uri);
    request.headers.set(HttpHeaders.acceptHeader, '*/*');
    final response = await request.close().timeout(timeout);
    if (response.statusCode != 200) {
      throw TvFetchException('服务器返回 HTTP ${response.statusCode}');
    }
    final chunks = <int>[];
    await for (final chunk in response.timeout(timeout)) {
      chunks.addAll(chunk);
      if (chunks.length > maxBytes) {
        throw const TvFetchException('文件过大，已停止下载');
      }
    }
    return chunks;
  } on TvFetchException {
    rethrow;
  } on TimeoutException {
    throw const TvFetchException('连接超时，检查网络或换个地址');
  } on SocketException {
    throw const TvFetchException('网络连接失败，检查网络或地址是否正确');
  } on HandshakeException {
    throw const TvFetchException('HTTPS 证书校验失败');
  } finally {
    client.close(force: true);
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:encrypt/encrypt.dart' as encrypt_lib;
import 'package:flutter_js/flutter_js.dart';
import 'package:pointycastle/asymmetric/api.dart' as pointycastle;

import '../app_http.dart';
import 'lx_shim.dart';
import 'music_models.dart';
import 'music_store.dart';

/// LX 音源宿主：每个已启用脚本一个 QuickJS 运行时，注入 lx_shim
/// 后运行脚本，收 inited 声明；播放时调 handler 取 musicUrl，
/// 失败换下一个源 / 降档重试。
class LxHost {
  LxHost._();
  static final LxHost instance = LxHost._();

  final _runtimes = <String, _SourceRuntime>{};

  Future<_SourceRuntime> _runtimeFor(
    MusicStore store,
    MusicSourceScript source,
  ) async {
    final existing = _runtimes[source.id];
    if (existing != null) return existing;
    final script = await store.readSourceScript(source);
    final runtime = _SourceRuntime(source, script);
    _runtimes[source.id] = runtime;
    try {
      await runtime.init();
    } catch (_) {
      // 初始化失败不缓存坏运行时，下次重试重新加载。
      _runtimes.remove(source.id);
      runtime.dispose();
      rethrow;
    }
    // 把脚本声明的平台/音质回写索引，音源管理页展示。
    if (runtime.platforms.isNotEmpty &&
        (source.platforms.isEmpty || source.qualities.isEmpty)) {
      store.updateSource(
        source.copyWith(
          platforms: runtime.platforms,
          qualities: runtime.qualities,
        ),
      );
    }
    return runtime;
  }

  void invalidate(String sourceId) {
    _runtimes.remove(sourceId)?.dispose();
  }

  /// 取播放链接。无已启用音源时抛错提示导入。
  Future<String> resolveMusicUrl(
    MusicStore store,
    MusicSong song,
    String quality,
  ) async {
    final enabled = store.sources.where((source) => source.enabled).toList();
    if (enabled.isEmpty) {
      throw Exception('还没有导入音源：到「我的 → 音源管理」导入 LX 音源脚本');
    }
    // 音质降档链：用户档 → 更低档。
    final start = musicQualities.indexOf(quality);
    final qualities = start < 0
        ? [quality]
        : musicQualities.sublist(0, start + 1).reversed.toList();
    Object? lastError;
    for (final tryQuality in qualities) {
      for (final source in enabled) {
        try {
          final runtime = await _runtimeFor(store, source);
          if (runtime.platforms.isNotEmpty &&
              !runtime.platforms.contains(song.source)) {
            continue;
          }
          var url = (await runtime.callMusicUrl(song, tryQuality)).trim();
          if (url.startsWith('//')) url = 'https:$url';
          if (url.startsWith('http')) return url;
          lastError = Exception('${source.name} 返回的链接无效');
        } catch (error) {
          lastError = error;
        }
      }
    }
    throw Exception('取播放链接失败：$lastError');
  }

  /// 导入后试运行一次，拿平台/音质声明（失败抛错给 UI）。
  Future<(List<String>, List<String>)> probe(
    MusicStore store,
    MusicSourceScript source,
  ) async {
    final runtime = await _runtimeFor(store, source);
    return (runtime.platforms, runtime.qualities);
  }
}

class _SourceRuntime {
  _SourceRuntime(this.source, this.script);

  final MusicSourceScript source;
  final String script;
  late final JavascriptRuntime _runtime;
  final _pendingCalls = <int, Completer<String>>{};
  var _nextCallId = 1;
  List<String> platforms = [];
  List<String> qualities = [];
  String? updateAlert;
  final _inited = Completer<void>();

  Future<void> init() async {
    _runtime = getJavascriptRuntime();
    _runtime.onMessage('lxSend', _onSend);
    _runtime.onMessage('lxRequest', _onRequest);
    _runtime.onMessage('lxTimer', _onTimer);
    _runtime.onMessage('lxResult', _onResult);
    _runtime.onMessage('lxCrypto', _onCrypto);
    _evaluate(lxShimJs);
    _evaluate(
      'globalThis.__lxSetScriptInfo(${jsonEncode({'name': source.name, 'version': source.version, 'author': source.author, 'description': source.description, 'rawScript': script})})',
    );
    _evaluate(script);
    // 脚本可能异步 inited（先发请求校验），等最多 8 秒。
    await _inited.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () {},
    );
  }

  void _evaluate(String code) {
    final result = _runtime.evaluate(code);
    _pumpJobs();
    if (result.isError) {
      throw Exception('音源脚本运行出错：${result.stringResult}');
    }
  }

  /// QuickJS 的 Promise 微任务不会自动跑：evaluate 后、请求/定时器
  /// 回调送达后都必须泵 executePendingJob，否则脚本 async handler
  /// 永远停在 await，取链超时（真机无法播放的断点之一）。
  void _pumpJobs() {
    try {
      for (var i = 0; i < 1000; i++) {
        if (_runtime.executePendingJob() <= 0) break;
      }
    } catch (_) {}
  }

  Map<String, dynamic> _decode(Object? args) {
    if (args is Map) return args.cast<String, dynamic>();
    if (args is String) {
      final decoded = jsonDecode(args);
      if (decoded is Map) return decoded.cast<String, dynamic>();
    }
    return const {};
  }

  void _onSend(Object? args) {
    final payload = _decode(args);
    final event = '${payload['event'] ?? ''}';
    final data = payload['data'];
    if (event == 'inited' && data is Map) {
      final sources = data['sources'];
      if (sources is Map) {
        platforms = [for (final key in sources.keys) '$key'];
        final allQualities = <String>{};
        for (final value in sources.values) {
          if (value is Map && value['qualitys'] is List) {
            allQualities.addAll(
              (value['qualitys'] as List).map((item) => '$item'),
            );
          }
        }
        qualities = allQualities.toList();
      }
      if (!_inited.isCompleted) _inited.complete();
    } else if (event == 'updateAlert' && data is Map) {
      updateAlert = '${data['log'] ?? data['message'] ?? ''}';
    }
  }

  Future<void> _onRequest(Object? args) async {
    final payload = _decode(args);
    final id = (payload['id'] as num?)?.toInt() ?? 0;
    final url = '${payload['url'] ?? ''}';
    final method = '${payload['method'] ?? 'GET'}';
    final headers = payload['headers'];
    final body = payload['body'];
    final timeoutMs = (payload['timeout'] as num?)?.toInt() ?? 20000;
    final client = HttpClient(context: appSecurityContext)
      ..connectionTimeout = const Duration(seconds: 12)
      // 脚本没给 UA 时用浏览器 UA，Dart 默认 UA 会被部分后端拦。
      ..userAgent =
          'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';
    try {
      final request = await client.openUrl(method, Uri.parse(url));
      request.headers.set(HttpHeaders.acceptHeader, '*/*');
      if (headers is Map) {
        headers.forEach((key, value) {
          try {
            request.headers.set('$key', '$value');
          } catch (_) {}
        });
      }
      if (body is String && body.isNotEmpty) {
        // 必须带 content-length：chunked POST 会被不少后端拒收。
        final bytes = utf8.encode(body);
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close().timeout(
        Duration(milliseconds: timeoutMs),
      );
      final text = await response
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final responseHeaders = <String, String>{};
      response.headers.forEach((name, values) {
        responseHeaders[name] = values.join(', ');
      });
      _deliver(
        id,
        null,
        jsonEncode({
          'statusCode': response.statusCode,
          'headers': responseHeaders,
          'body': text,
        }),
      );
    } catch (error) {
      _deliver(id, jsonEncode('$error'), 'null');
    } finally {
      client.close(force: true);
    }
  }

  void _deliver(int id, String? errorJson, String respJson) {
    try {
      _runtime.evaluate(
        'globalThis.__lxDeliverRequest($id, ${errorJson ?? 'null'}, $respJson)',
      );
      _pumpJobs();
    } catch (_) {}
  }

  void _onTimer(Object? args) {
    final payload = _decode(args);
    final id = (payload['id'] as num?)?.toInt() ?? 0;
    final delay = (payload['delay'] as num?)?.toInt() ?? 0;
    Timer(Duration(milliseconds: delay), () {
      try {
        _runtime.evaluate('globalThis.__lxFireTimer($id)');
        _pumpJobs();
      } catch (_) {}
    });
  }

  void _onResult(Object? args) {
    final payload = _decode(args);
    final id = (payload['id'] as num?)?.toInt() ?? 0;
    final completer = _pendingCalls.remove(id);
    if (completer == null || completer.isCompleted) return;
    if (payload['ok'] == true) {
      completer.complete('${payload['value'] ?? ''}');
    } else {
      completer.completeError(Exception('${payload['error'] ?? '音源报错'}'));
    }
  }

  /// rsaEncrypt 同步桥：返回 base64 字符串（flutter_js sendMessage
  /// 同步回传）。key 可能是 PEM 或裸 base64 公钥。
  String _onCrypto(Object? args) {
    final payload = _decode(args);
    if (payload['op'] != 'rsaEncrypt') return '';
    var key = '${payload['key'] ?? ''}'.trim();
    if (!key.contains('BEGIN')) {
      key = '-----BEGIN PUBLIC KEY-----\n$key\n-----END PUBLIC KEY-----';
    }
    final publicKey = encrypt_lib.RSAKeyParser().parse(key);
    final encrypter = encrypt_lib.Encrypter(
      encrypt_lib.RSA(
        publicKey: publicKey as pointycastle.RSAPublicKey,
        encoding: encrypt_lib.RSAEncoding.PKCS1,
      ),
    );
    final data = base64Decode('${payload['data'] ?? ''}');
    return encrypter.encryptBytes(data).base64;
  }

  Future<String> callMusicUrl(MusicSong song, String quality) {
    final callId = _nextCallId++;
    final completer = Completer<String>();
    _pendingCalls[callId] = completer;
    final payload = jsonEncode({
      'source': song.source,
      'action': 'musicUrl',
      'info': {'musicInfo': song.toMusicInfo(), 'type': quality},
    });
    _evaluate('globalThis.__lxCallHandler($callId, $payload)');
    // 兜底泵微任务：脚本内部 setTimeout/Promise 链任何一步排队
    // 都能继续跑，不只靠回调送达时泵。
    final pump = Timer.periodic(
      const Duration(milliseconds: 100),
      (_) => _pumpJobs(),
    );
    return completer.future
        .timeout(
          const Duration(seconds: 30),
          onTimeout: () {
            _pendingCalls.remove(callId);
            throw Exception('${source.name} 取链超时');
          },
        )
        .whenComplete(pump.cancel);
  }

  void dispose() {
    try {
      _runtime.dispose();
    } catch (_) {}
  }
}

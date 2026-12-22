import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'live_models.dart';

/// 重新签名取一批新地址（斗鱼 FLV 地址约 5 分钟过期）。
typedef LiveUrlResigner = Future<List<LiveStreamUrl>> Function();

/// 斗鱼 FLV 本地中继：思路借鉴 Focus Live 的「本地 HTTP 中继 +
/// 过期前预签新地址无缝接流」，实现为仓鼠自有代码（不复制 AGPL 代码）。
///
/// 播放器只连 `http://127.0.0.1:<port>/live.flv` 一条连续流；
/// 中继在后台拉上游 FLV 并按 tag 转发。地址签发满 4 分钟先预签
/// 下一批，满 4 分 45 秒主动切到新地址：跳过新流的 FLV 头、
/// 丢弃到关键帧为止的 tag、时间戳重基到上一段末尾之后，
/// 播放器看到的是同一条不断的流，避开斗鱼约 5 分钟踢线。
/// 上游中途断开/报错时先在同批线路里逐条换，整批失败用预签
/// 地址（没有就现签）再来一轮；连续失败到上限才断开本地连接，
/// 让播放器走页面层的换线/重签/报错逻辑，不假装还在播。
class LiveFlvRelay {
  LiveFlvRelay({required this.resign});

  final LiveUrlResigner resign;

  /// 签发满此时长开始预签下一批（Focus Live 同为连接 4 分钟预签）。
  static const _preSignAfter = Duration(minutes: 4);

  /// 签发满此时长主动轮换到预签地址（地址约 5 分钟失效，留余量）。
  static const _rotateAfter = Duration(minutes: 4, seconds: 45);

  /// 预签地址超过此时长视为不新鲜，轮换前重新签。
  static const _pendingMaxAge = Duration(minutes: 3);

  /// 连续上游失败上限（期间有成功出流会清零），到限断开本地连接。
  static const _maxConsecutiveFailures = 10;

  HttpServer? _server;
  HttpClient _client = _newClient();

  static HttpClient _newClient() => HttpClient()
    ..autoUncompress = false
    ..connectionTimeout = const Duration(seconds: 10);

  var _stopped = false;
  var _session = 0;

  List<LiveStreamUrl> _urls = const [];
  var _index = 0;
  DateTime _signedAt = DateTime.now();

  List<LiveStreamUrl>? _pendingUrls;
  DateTime? _pendingSignedAt;
  var _preSigning = false;
  DateTime? _lastPreSignAttempt;

  HttpResponse? _response;
  HttpClientRequest? _upstreamRequest;
  StreamSubscription<List<int>>? _upstreamSub;
  Timer? _timer;
  var _failures = 0;
  var _rotating = false;
  var _failing = false;

  /// 上游代次：每次取消/新连递增，失败处理跨 await 后靠它发现
  /// 已被轮换/新会话接管，避免两条上游同时喂流。
  var _upstreamGen = 0;

  // ---- FLV 解析/拼接状态（每段上游重置解析部分）----
  final List<int> _buf = [];
  var _bufPos = 0;
  var _segmentHeaderDone = false;
  var _segmentInvalid = false;
  DateTime _segmentStartedAt = DateTime.now();
  var _segmentBytesWritten = 0;

  /// 当前段是否还要等关键帧才能出流（第一段不等，轮换段等）。
  var _awaitKeyframe = false;

  /// 当前段的时间戳偏移（null = 还没定，由第一个出流的普通 tag 定）。
  int? _tsOffset;
  var _lastOutTs = 0;
  var _lastVideoTs = 0;
  var _lastAudioTs = 0;
  var _wroteAnyTag = false;
  var _wroteHeader = false;
  var _bytesSinceFlush = 0;

  bool get isRunning => _server != null && !_stopped;

  /// 设定当前线路并返回给播放器打开的本地地址；起不来返回 null，
  /// 调用方回退直连原地址。每次调用都是新会话，旧连接直接断开。
  Future<Uri?> start(
    List<LiveStreamUrl> urls,
    int index,
    DateTime signedAt,
  ) async {
    if (urls.isEmpty) return null;
    if (_stopped) _client = _newClient(); // stop 关过 client，重建。
    _stopped = false;
    _session++;
    _urls = urls;
    _index = index.clamp(0, urls.length - 1);
    _signedAt = signedAt;
    _pendingUrls = null;
    _pendingSignedAt = null;
    _failures = 0;
    _failing = false;
    _closeClient();
    _cancelUpstream();
    if (_server == null) {
      try {
        _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      } catch (_) {
        return null;
      }
      // HttpServer 只能 listen 一次，后续 start 复用同一服务器。
      _server!.listen(_handleClient, onError: (_) {});
    }
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _tick());
    return Uri.parse(
      'http://127.0.0.1:${_server!.port}/live.flv?s=$_session',
    );
  }

  Future<void> stop() async {
    _stopped = true;
    _session++;
    _timer?.cancel();
    _timer = null;
    _closeClient();
    _cancelUpstream();
    final server = _server;
    _server = null;
    try {
      await server?.close(force: true);
    } catch (_) {}
    _client.close(force: true);
  }

  // ------------------------------------------------------------ 本地客户端

  void _handleClient(HttpRequest request) {
    if (_stopped) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      unawaited(request.response.close().catchError((_) {}));
      return;
    }
    // 只服务一个播放器连接，新连接顶掉旧连接。
    _closeClient();
    _cancelUpstream();
    final response = request.response;
    _response = response;
    response.statusCode = HttpStatus.ok;
    response.headers.set(HttpHeaders.contentTypeHeader, 'video/x-flv');
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    response.bufferOutput = false;
    // 输出状态从头来：新连接看到一条全新 FLV。
    _wroteAnyTag = false;
    _wroteHeader = false;
    _lastOutTs = 0;
    _lastVideoTs = 0;
    _lastAudioTs = 0;
    _bytesSinceFlush = 0;
    _failures = 0;
    final session = _session;
    unawaited(response.done.then((_) {
      if (_response == response) {
        // 播放器断开（切线/退出）：停上游省流量，服务器留着等重连。
        _response = null;
        _cancelUpstream();
      }
    }, onError: (_) {}));
    unawaited(_beginSegment(session, awaitKeyframe: false));
  }

  void _closeClient() {
    final response = _response;
    _response = null;
    if (response != null) {
      unawaited(response.close().catchError((_) {}));
    }
  }

  // ------------------------------------------------------------ 上游连接

  /// 开始一段上游：地址已过轮换线时先换上预签/现签的新批再连。
  Future<void> _beginSegment(
    int session, {
    required bool awaitKeyframe,
  }) async {
    if (DateTime.now().difference(_signedAt) >= _rotateAfter) {
      final fresh = await _takeFreshUrls();
      if (session != _session || _stopped || _response == null) return;
      if (fresh != null) {
        _adopt(fresh, keepIndex: true);
      }
    }
    await _connectUpstream(session, awaitKeyframe: awaitKeyframe);
  }

  Future<void> _connectUpstream(
    int session, {
    required bool awaitKeyframe,
  }) async {
    if (session != _session || _stopped || _response == null) return;
    if (_urls.isEmpty) return;
    final stream = _urls[_index.clamp(0, _urls.length - 1)];
    _resetSegment(awaitKeyframe: awaitKeyframe);
    HttpClientRequest request;
    try {
      request = await _client.getUrl(Uri.parse(stream.url));
    } catch (_) {
      unawaited(_segmentFailed(session));
      return;
    }
    if (session != _session || _stopped || _response == null) {
      request.abort();
      return;
    }
    _upstreamRequest = request;
    request.followRedirects = true;
    var hasAcceptEncoding = false;
    for (final entry in stream.headers.entries) {
      if (entry.key.toLowerCase() == 'accept-encoding') {
        hasAcceptEncoding = true;
      }
      try {
        request.headers.set(entry.key, entry.value);
      } catch (_) {}
    }
    if (!hasAcceptEncoding) {
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    }
    HttpClientResponse upstream;
    try {
      upstream = await request.close().timeout(const Duration(seconds: 15));
    } catch (_) {
      request.abort();
      unawaited(_segmentFailed(session));
      return;
    }
    if (session != _session || _stopped || _response == null) {
      request.abort();
      return;
    }
    if (upstream.statusCode != HttpStatus.ok) {
      request.abort();
      unawaited(_segmentFailed(session));
      return;
    }
    _upstreamSub = upstream.listen(
      (chunk) => _onChunk(session, chunk),
      onError: (_) => unawaited(_segmentFailed(session)),
      onDone: () => unawaited(_segmentFailed(session)),
      cancelOnError: true,
    );
  }

  void _resetSegment({required bool awaitKeyframe}) {
    _failing = false;
    _buf.clear();
    _bufPos = 0;
    _segmentHeaderDone = false;
    _segmentInvalid = false;
    _segmentStartedAt = DateTime.now();
    _segmentBytesWritten = 0;
    _awaitKeyframe = awaitKeyframe && _wroteAnyTag;
    _tsOffset = null;
  }

  void _cancelUpstream() {
    _upstreamGen++;
    final sub = _upstreamSub;
    _upstreamSub = null;
    if (sub != null) unawaited(sub.cancel());
    _upstreamRequest?.abort();
    _upstreamRequest = null;
  }

  /// 上游断开/报错/非 FLV：同批逐条换线，整批失败换预签或现签
  /// 再来一轮；连续失败到上限断开本地连接交给播放器处理。
  Future<void> _segmentFailed(int session) async {
    if (session != _session || _stopped || _response == null) return;
    if (_failing) return; // 同一段失败只处理一次，防双上游。
    _failing = true;
    _cancelUpstream();
    final gen = _upstreamGen;
    _failures++;
    if (_failures > _maxConsecutiveFailures) {
      _closeClient();
      return;
    }
    // 轻微退避，避免坏地址连环猛打接口。
    await Future<void>.delayed(
      Duration(milliseconds: 300 * _failures.clamp(1, 6)),
    );
    if (session != _session ||
        _stopped ||
        _response == null ||
        gen != _upstreamGen) {
      return;
    }
    if (_index + 1 < _urls.length) {
      _index++;
      await _connectUpstream(session, awaitKeyframe: true);
      return;
    }
    final fresh = await _takeFreshUrls();
    if (session != _session ||
        _stopped ||
        _response == null ||
        gen != _upstreamGen) {
      return;
    }
    if (fresh == null) {
      _closeClient();
      return;
    }
    _adopt(fresh, keepIndex: false);
    await _connectUpstream(session, awaitKeyframe: true);
  }

  // ------------------------------------------------------------ 预签/轮换

  void _tick() {
    if (_stopped || _response == null || _rotating) return;
    final age = DateTime.now().difference(_signedAt);
    if (age >= _preSignAfter) _maybePreSign();
    if (age >= _rotateAfter && _pendingUrls != null) {
      unawaited(_rotate());
    }
  }

  void _maybePreSign() {
    if (_preSigning || _pendingUrls != null) return;
    final last = _lastPreSignAttempt;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 30)) {
      return;
    }
    _preSigning = true;
    _lastPreSignAttempt = DateTime.now();
    unawaited(() async {
      try {
        final urls = await resign().timeout(const Duration(seconds: 20));
        if (!_stopped && urls.isNotEmpty) {
          _pendingUrls = urls;
          _pendingSignedAt = DateTime.now();
        }
      } catch (_) {
        // 预签失败不打扰当前流，30 秒后重试；真断了走失败换线路径。
      } finally {
        _preSigning = false;
      }
    }());
  }

  /// 到轮换线且预签就绪：切上游到新批同序号线路，拼接逻辑负责
  /// 关键帧对齐与时间戳重基，播放器连接不断。
  Future<void> _rotate() async {
    if (_rotating || _failing || _response == null) return;
    final pending = _pendingUrls;
    final pendingAt = _pendingSignedAt;
    if (pending == null || pendingAt == null) return;
    if (DateTime.now().difference(pendingAt) > _pendingMaxAge) {
      _pendingUrls = null;
      _pendingSignedAt = null;
      _maybePreSign();
      return;
    }
    _rotating = true;
    final session = _session;
    try {
      _pendingUrls = null;
      _pendingSignedAt = null;
      _adopt((urls: pending, signedAt: pendingAt), keepIndex: true);
      _cancelUpstream();
      await _connectUpstream(session, awaitKeyframe: true);
    } finally {
      _rotating = false;
    }
  }

  /// 取一批新地址：优先新鲜的预签批，没有就现签；都失败返回 null。
  Future<({List<LiveStreamUrl> urls, DateTime signedAt})?>
      _takeFreshUrls() async {
    final pending = _pendingUrls;
    final pendingAt = _pendingSignedAt;
    _pendingUrls = null;
    _pendingSignedAt = null;
    if (pending != null &&
        pendingAt != null &&
        DateTime.now().difference(pendingAt) <= _pendingMaxAge) {
      return (urls: pending, signedAt: pendingAt);
    }
    try {
      final urls = await resign().timeout(const Duration(seconds: 20));
      if (urls.isEmpty) return null;
      return (urls: urls, signedAt: DateTime.now());
    } catch (_) {
      return null;
    }
  }

  void _adopt(
    ({List<LiveStreamUrl> urls, DateTime signedAt}) fresh, {
    required bool keepIndex,
  }) {
    _urls = fresh.urls;
    _signedAt = fresh.signedAt;
    _index = keepIndex ? _index.clamp(0, fresh.urls.length - 1) : 0;
  }

  // ------------------------------------------------------------ FLV 转发

  void _onChunk(int session, List<int> chunk) {
    if (session != _session || _stopped || _response == null) return;
    if (_segmentInvalid) return;
    _buf.addAll(chunk);
    _drainBuffer(session);
    if (_bufPos > 65536) {
      _buf.removeRange(0, _bufPos);
      _bufPos = 0;
    }
  }

  void _drainBuffer(int session) {
    while (true) {
      final available = _buf.length - _bufPos;
      if (!_segmentHeaderDone) {
        // FLV 头 9 字节 + PreviousTagSize0 4 字节，拼接时整段丢弃，
        // 只在第一段把头写给播放器。
        if (available < 13) return;
        final isFlv = _buf[_bufPos] == 0x46 && // F
            _buf[_bufPos + 1] == 0x4C && // L
            _buf[_bufPos + 2] == 0x56; // V
        if (!isFlv) {
          _segmentInvalid = true;
          unawaited(_segmentFailed(session));
          return;
        }
        if (!_wroteHeader) {
          _wroteHeader = true;
          _write(Uint8List.fromList(_buf.sublist(_bufPos, _bufPos + 13)));
        }
        _bufPos += 13;
        _segmentHeaderDone = true;
        continue;
      }
      if (available < 11) return;
      final p = _bufPos;
      final dataSize = (_buf[p + 1] << 16) | (_buf[p + 2] << 8) | _buf[p + 3];
      if (dataSize > 16 * 1024 * 1024) {
        _segmentInvalid = true;
        unawaited(_segmentFailed(session));
        return;
      }
      final tagLength = 11 + dataSize + 4;
      if (available < tagLength) return;
      final tag = Uint8List.fromList(_buf.sublist(p, p + tagLength));
      _bufPos += tagLength;
      _forwardTag(tag, dataSize);
      if (_response == null) return;
    }
  }

  void _forwardTag(Uint8List tag, int dataSize) {
    final type = tag[0];
    final ts = (tag[4] << 16) | (tag[5] << 8) | tag[6] | (tag[7] << 24);
    final isVideo = type == 9;
    final isAudio = type == 8;
    if (!isVideo && !isAudio) {
      // 脚本/metadata tag：第一段原样过，拼接段丢弃防播放器重置。
      if (_wroteAnyTag) return;
      _write(tag);
      return;
    }
    final firstByte = dataSize > 0 ? tag[11] : 0;
    final secondByte = dataSize > 1 ? tag[12] : 0;
    final isKeyframe = isVideo && (firstByte >> 4) == 1;
    final isSequenceHeader = dataSize >= 2 &&
        ((isVideo && (firstByte & 0x0F) == 7 && secondByte == 0) ||
            (isAudio && (firstByte >> 4) == 10 && secondByte == 0));

    if (_awaitKeyframe) {
      if (isSequenceHeader) {
        // 编解码参数先送到，时间戳贴在上一段末尾，不参与定偏移。
        _writeTag(tag, _lastOutTs);
        return;
      }
      if (isKeyframe) {
        _awaitKeyframe = false;
      } else if (DateTime.now().difference(_segmentStartedAt) >
          const Duration(seconds: 4)) {
        // 等不到关键帧（纯音频流/异常 GOP）：不再死等，直接接上。
        _awaitKeyframe = false;
      } else {
        return; // 关键帧前的 tag 丢弃，保证拼接点可解码。
      }
    }

    int outTs;
    if (isSequenceHeader) {
      // 配置 tag 不参与定偏移（其时间戳常为 0，会把偏移带偏）。
      outTs = _lastOutTs;
    } else {
      _tsOffset ??= (_lastOutTs + 40) - ts;
      outTs = ts + _tsOffset!;
      // 同类型时间戳单调不回退，防拼接点抖动让播放器重置。
      if (isVideo && outTs < _lastVideoTs) outTs = _lastVideoTs;
      if (isAudio && outTs < _lastAudioTs) outTs = _lastAudioTs;
      if (outTs < 0) outTs = 0;
    }
    if (isVideo && outTs > _lastVideoTs) _lastVideoTs = outTs;
    if (isAudio && outTs > _lastAudioTs) _lastAudioTs = outTs;
    if (outTs > _lastOutTs) _lastOutTs = outTs;
    _writeTag(tag, outTs);
    _segmentBytesWritten += tag.length;
    if (_segmentBytesWritten > 256 * 1024 &&
        DateTime.now().difference(_segmentStartedAt) >
            const Duration(seconds: 60)) {
      // 这段稳定出流超过一分钟，连续失败计数清零；
      // 出流几秒就断的段不算成功，防坏流在中继里无限重连。
      _failures = 0;
    }
  }

  void _writeTag(Uint8List tag, int outTs) {
    tag[4] = (outTs >> 16) & 0xFF;
    tag[5] = (outTs >> 8) & 0xFF;
    tag[6] = outTs & 0xFF;
    tag[7] = (outTs >> 24) & 0xFF;
    _write(tag);
    _wroteAnyTag = true;
  }

  void _write(Uint8List bytes) {
    final response = _response;
    if (response == null) return;
    try {
      response.add(bytes);
    } catch (_) {
      _closeClient();
      _cancelUpstream();
      return;
    }
    _bytesSinceFlush += bytes.length;
    if (_bytesSinceFlush > 1024 * 1024) {
      _bytesSinceFlush = 0;
      // 每约 1MB 刷一次并短暂暂停上游，给本地 socket 排水机会，
      // 避免播放器卡住时中继在内存里无限囤数据。
      final sub = _upstreamSub;
      sub?.pause();
      unawaited(response.flush().then((_) {
        if (identical(_upstreamSub, sub)) sub?.resume();
      }, onError: (_) {
        if (identical(_upstreamSub, sub)) sub?.resume();
      }));
    }
  }
}

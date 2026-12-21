import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 仓鼠直播 DLNA 投屏（自写，不走 Go core 的影视投屏）。
///
/// 流程：SSDP M-SEARCH 多播搜 MediaRenderer → HTTP GET 设备描述 XML
/// 解析 friendlyName 与 AVTransport controlURL → SOAP
/// SetAVTransportURI + Play；[stop] 发 SOAP Stop。
///
/// 真机未验证点：Android 上接收多播响应通常需要 WifiManager 的
/// MulticastLock，纯 Dart 拿不到这个锁。部分机型/ROM 不持锁也能收到
/// 单播响应（M-SEARCH 的响应是单播回源端口的），部分机型则搜不到
/// 设备——若真机搜不到，需要在原生层补 MulticastLock（本文件无法解决）。
class DlnaDevice {
  const DlnaDevice({
    required this.name,
    required this.location,
    required this.controlUrl,
  });

  /// 设备描述里的 friendlyName（如客厅电视名），缺失时用 host 兜底。
  final String name;

  /// 设备描述 XML 地址（SSDP LOCATION）。
  final String location;

  /// AVTransport 服务的 controlURL（已拼成绝对地址）。
  final Uri controlUrl;

  @override
  bool operator ==(Object other) =>
      other is DlnaDevice && other.controlUrl == controlUrl;

  @override
  int get hashCode => controlUrl.hashCode;
}

class DlnaException implements Exception {
  const DlnaException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract final class LiveDlna {
  static const _multicastHost = '239.255.255.250';
  static const _multicastPort = 1900;
  static const _avTransportType =
      'urn:schemas-upnp-org:service:AVTransport:1';

  /// SSDP 搜索局域网内的 MediaRenderer，约 [timeout] 后返回去重后的
  /// 设备列表（只含能解析出 AVTransport controlURL 的设备）。
  /// 搜不到/网络异常返回空列表，不抛错。
  static Future<List<DlnaDevice>> discover({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final locations = <String>{};
    RawDatagramSocket? socket;
    StreamSubscription<RawSocketEvent>? sub;
    Timer? resend;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      // 允许发出多播包（个别平台默认关闭）。
      try {
        socket.multicastHops = 2;
      } catch (_) {}
      final target = InternetAddress(_multicastHost);
      // 三种 ST 一起发：标准 MediaRenderer、AVTransport 服务、
      // ssdp:all 兜底（部分电视只回应后两者）。
      const searchTargets = [
        'urn:schemas-upnp-org:device:MediaRenderer:1',
        _avTransportType,
        'ssdp:all',
      ];
      void sendAll() {
        for (final st in searchTargets) {
          final message = 'M-SEARCH * HTTP/1.1\r\n'
              'HOST: $_multicastHost:$_multicastPort\r\n'
              'MAN: "ssdp:discover"\r\n'
              'MX: 2\r\n'
              'ST: $st\r\n'
              '\r\n';
          try {
            socket?.send(utf8.encode(message), target, _multicastPort);
          } catch (_) {}
        }
      }

      sub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        Datagram? datagram;
        while ((datagram = socket?.receive()) != null) {
          final text = utf8.decode(datagram!.data, allowMalformed: true);
          final location = _headerValue(text, 'location');
          if (location != null && location.isNotEmpty) {
            locations.add(location.trim());
          }
        }
      });
      sendAll();
      // UDP 可能丢包，800ms 后补发一轮。
      resend = Timer(const Duration(milliseconds: 800), sendAll);
      await Future<void>.delayed(timeout);
    } catch (_) {
      // 绑定/发送失败（无网络等）：按没搜到处理。
    } finally {
      resend?.cancel();
      await sub?.cancel();
      socket?.close();
    }
    if (locations.isEmpty) return const [];
    final devices = await Future.wait(locations.map(_describe));
    final seen = <Uri>{};
    return [
      for (final device in devices)
        if (device != null && seen.add(device.controlUrl)) device,
    ];
  }

  /// 把直播流投到 [device]：SetAVTransportURI 后 Play。
  /// 失败抛 [DlnaException]（含电视返回的 SOAP fault 文本）。
  static Future<void> cast(
    DlnaDevice device, {
    required String url,
    required String title,
  }) async {
    final metadata = _didlLite(url: url, title: title);
    await _soap(
      device,
      'SetAVTransportURI',
      '<InstanceID>0</InstanceID>'
      '<CurrentURI>${_xmlEscape(url)}</CurrentURI>'
      '<CurrentURIMetaData>${_xmlEscape(metadata)}</CurrentURIMetaData>',
    );
    await _soap(device, 'Play', '<InstanceID>0</InstanceID><Speed>1</Speed>');
  }

  /// 结束投屏（SOAP Stop）。失败抛 [DlnaException]。
  static Future<void> stop(DlnaDevice device) {
    return _soap(device, 'Stop', '<InstanceID>0</InstanceID>');
  }

  // ------------------------------------------------------------ 内部实现

  static String? _headerValue(String response, String name) {
    for (final line in response.split('\r\n')) {
      final colon = line.indexOf(':');
      if (colon <= 0) continue;
      if (line.substring(0, colon).trim().toLowerCase() == name) {
        return line.substring(colon + 1).trim();
      }
    }
    return null;
  }

  /// GET 设备描述 XML，解析 friendlyName + AVTransport controlURL。
  /// 相对 controlURL 以 URLBase（有则）或描述地址为基准拼绝对地址。
  static Future<DlnaDevice?> _describe(String location) async {
    final uri = Uri.tryParse(location);
    if (uri == null || !uri.hasScheme) return null;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 3);
    try {
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.userAgentHeader, 'Cangshu/1.0 UPnP/1.0');
      final response = await request.close().timeout(
        const Duration(seconds: 3),
      );
      if (response.statusCode != 200) {
        await response.drain<void>();
        return null;
      }
      final xml = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 3));
      // 找 AVTransport 服务块，再在块内取 controlURL，
      // 避免误取 ConnectionManager/RenderingControl 的地址。
      String? control;
      for (final match in RegExp(
        r'<service>(.*?)</service>',
        dotAll: true,
        caseSensitive: false,
      ).allMatches(xml)) {
        final block = match.group(1) ?? '';
        if (!block.toLowerCase().contains('avtransport')) continue;
        control = _xmlText(block, 'controlURL');
        if (control != null && control.isNotEmpty) break;
      }
      if (control == null || control.isEmpty) return null;
      final urlBase = _xmlText(xml, 'URLBase');
      final base = (urlBase != null && urlBase.isNotEmpty)
          ? Uri.tryParse(urlBase) ?? uri
          : uri;
      final controlUrl = base.resolve(control.trim());
      var name = _xmlText(xml, 'friendlyName')?.trim() ?? '';
      if (name.isEmpty) name = uri.host;
      return DlnaDevice(
        name: _xmlUnescape(name),
        location: location,
        controlUrl: controlUrl,
      );
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static String? _xmlText(String xml, String tag) {
    final match = RegExp(
      '<$tag>(.*?)</$tag>',
      dotAll: true,
      caseSensitive: false,
    ).firstMatch(xml);
    return match?.group(1)?.trim();
  }

  static Future<void> _soap(
    DlnaDevice device,
    String action,
    String arguments,
  ) async {
    final body = '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        '<s:Body>'
        '<u:$action xmlns:u="$_avTransportType">$arguments</u:$action>'
        '</s:Body></s:Envelope>';
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.postUrl(device.controlUrl);
      request.headers
        ..set(HttpHeaders.contentTypeHeader, 'text/xml; charset="utf-8"')
        ..set('SOAPACTION', '"$_avTransportType#$action"')
        ..set(HttpHeaders.userAgentHeader, 'Cangshu/1.0 UPnP/1.0');
      request.add(utf8.encode(body));
      final response = await request.close().timeout(
        const Duration(seconds: 8),
      );
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        final fault = _xmlText(text, 'faultstring') ??
            _xmlText(text, 'errorDescription');
        throw DlnaException(
          fault == null || fault.isEmpty
              ? '电视拒绝了投屏（HTTP ${response.statusCode}）'
              : '电视拒绝了投屏：${_xmlUnescape(fault)}',
        );
      }
    } on DlnaException {
      rethrow;
    } catch (e) {
      throw DlnaException('投屏请求失败：$e');
    } finally {
      client.close(force: true);
    }
  }

  /// DIDL-Lite 元数据：带标题与 protocolInfo，电视据此判断格式。
  static String _didlLite({required String url, required String title}) {
    final lower = url.toLowerCase();
    final mime = lower.contains('.m3u8')
        ? 'application/vnd.apple.mpegurl'
        : lower.contains('.flv')
        ? 'video/x-flv'
        : lower.contains('.mp4')
        ? 'video/mp4'
        : 'video/*';
    final safeTitle = title.trim().isEmpty ? '直播' : title.trim();
    return '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
        '<item id="0" parentID="-1" restricted="1">'
        '<dc:title>${_xmlEscape(safeTitle)}</dc:title>'
        '<upnp:class>object.item.videoItem</upnp:class>'
        '<res protocolInfo="http-get:*:$mime:*">${_xmlEscape(url)}</res>'
        '</item></DIDL-Lite>';
  }

  static String _xmlEscape(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static String _xmlUnescape(String value) => value
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}

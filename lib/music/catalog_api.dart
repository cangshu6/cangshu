import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../app_http.dart';
import 'music_models.dart';

/// 四平台 catalog（照慕夏思路）：酷狗 / 酷我 / QQ / 网易
/// （咪咕接口签名限制一直不可用，2026-12-20 hao 要求删除，UI 已去；
/// 下方 mg 分支为死代码保留，不再有入口）。
/// 公开接口直连，负责搜索、热门歌单、排行榜、歌单详情、歌词。
/// 播放链接不在这里取——由用户导入的 LX 音源脚本解析。
///
/// 云端实测（2026-12-20）：酷狗/酷我/网易搜索与歌单通，QQ 歌单广场
/// 通、搜索接口云出口返回空（真机网络可能正常）。
/// 失败时抛错，UI 显示并可切平台。
class MusicPlatform {
  const MusicPlatform(this.id, this.name);
  final String id;
  final String name;
}

const musicPlatforms = <MusicPlatform>[
  MusicPlatform('kg', '酷狗'),
  MusicPlatform('kw', '酷我'),
  MusicPlatform('tx', 'QQ'),
  MusicPlatform('wy', '网易'),
];

String platformName(String id) => musicPlatforms
    .firstWhere((p) => p.id == id, orElse: () => MusicPlatform(id, id))
    .name;

/// 搜索页平台胶囊短名（照慕夏：小狗/小易/小Q/小酷）。
String platformShortName(String id) => switch (id) {
  'kg' => '小狗',
  'wy' => '小易',
  'tx' => '小Q',
  'kw' => '小酷',
  'mg' => '咪咕',
  'qs' => '汽水',
  _ => platformName(id),
};

class CatalogApi {
  CatalogApi._();
  static final CatalogApi instance = CatalogApi._();

  static const _ua =
      'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';

  Future<Object?> _request(
    String url, {
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final client = HttpClient(context: appSecurityContext)
      ..connectionTimeout = const Duration(seconds: 12)
      ..userAgent = _ua;
    try {
      final request = await client.openUrl(method, Uri.parse(url));
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      headers.forEach(request.headers.set);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(body);
      }
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      final text = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        throw Exception('接口 HTTP ${response.statusCode}');
      }
      return _decodeJson(text);
    } finally {
      client.close(force: true);
    }
  }

  /// 容错解析接口 JSON：酷狗响应头尾带
  /// `<!--KG_TAG_RES_START-->` / `<!--KG_TAG_RES_END-->` 注释，
  /// QQ 等接口偶有 JSONP 包裹。按括号配平（跳过字符串内括号）
  /// 截出第一段完整 JSON 再解码，尾部垃圾一律忽略。
  Object? _decodeJson(String text) {
    var start = text.indexOf('{');
    final arrayStart = text.indexOf('[');
    if (arrayStart >= 0 && (start < 0 || arrayStart < start)) {
      start = arrayStart;
    }
    if (start < 0) throw Exception('接口返回异常');
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = start; i < text.length; i++) {
      final char = text[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (char == '\\') {
          escaped = true;
        } else if (char == '"') {
          inString = false;
        }
        continue;
      }
      if (char == '"') {
        inString = true;
      } else if (char == '{' || char == '[') {
        depth++;
      } else if (char == '}' || char == ']') {
        depth--;
        if (depth == 0) return jsonDecode(text.substring(start, i + 1));
      }
    }
    throw Exception('接口返回异常');
  }

  /// 第一个非空文本（接口字段常给空串，`??` 链会误取空串）。
  String _firstText(List<Object?> values) {
    for (final value in values) {
      final text = '${value ?? ''}'.trim();
      if (text.isNotEmpty && text != 'null') return text;
    }
    return '';
  }

  String _cover(Object? raw, {int size = 400}) {
    var url = '${raw ?? ''}'.trim();
    if (url.isEmpty || url == 'null') return '';
    url = url.replaceAll('{size}', '$size');
    if (url.startsWith('http://')) url = 'https://${url.substring(7)}';
    // 网易原图常 300KB+，弱网易超时出绿占位；加 param 缩到 400
    // （实测 298KB→40KB）。其余平台不动。
    if (url.contains('music.126.net') && !url.contains('?')) {
      url = '$url?param=${size}y$size';
    }
    return url;
  }

  int _int(Object? value) =>
      value is num ? value.toInt() : int.tryParse('$value') ?? 0;

  // ---------- 搜索 ----------

  Future<List<MusicSong>> search(
    String platform,
    String keyword, {
    int page = 1,
  }) => switch (platform) {
    'kw' => _searchKw(keyword, page),
    'tx' => _searchTx(keyword, page),
    'wy' => _searchWy(keyword, page),
    'mg' => _searchMg(keyword, page),
    _ => _searchKg(keyword, page),
  };

  Future<List<MusicSong>> _searchKg(String keyword, int page) async {
    final json = await _request(
      'http://mobilecdn.kugou.com/api/v3/search/song?format=json'
      '&keyword=${Uri.encodeQueryComponent(keyword)}'
      '&page=$page&pagesize=30&showtype=1',
    );
    return _kgSongs(json);
  }

  List<MusicSong> _kgSongs(Object? json) {
    final info = _infoList(json);
    return [
      for (final item in info)
        if (item is Map) _kgSong(item.cast<String, dynamic>()),
    ].where((song) => song.hash.isNotEmpty).toList();
  }

  List<dynamic> _infoList(Object? json) {
    if (json is Map) {
      final data = json['data'];
      if (data is Map && data['info'] is List) return data['info'] as List;
      if (json['info'] is List) return json['info'] as List;
    }
    return const [];
  }

  MusicSong _kgSong(Map<String, dynamic> item) {
    final hash = '${item['hash'] ?? ''}'.toLowerCase();
    final trans = item['trans_param'];
    final cover = _firstText([
      if (trans is Map) trans['union_cover'],
      item['imgurl'],
      item['img'],
      item['album_img'],
    ]);
    final filename = '${item['filename'] ?? ''}';
    var name = '${item['songname'] ?? ''}';
    var singer = '${item['singername'] ?? ''}';
    if (name.isEmpty && filename.contains(' - ')) {
      final parts = filename.split(' - ');
      singer = parts.first;
      name = parts.sublist(1).join(' - ');
    }
    if (singer.isEmpty && item['authors'] is List) {
      singer = [
        for (final author in item['authors'] as List)
          if (author is Map) '${author['author_name'] ?? ''}',
      ].where((s) => s.isNotEmpty).join('、');
    }
    return MusicSong(
      id: 'kg:$hash',
      name: name,
      singer: singer,
      albumName: '${item['album_name'] ?? ''}',
      albumId: '${item['album_id'] ?? ''}',
      durationSeconds: _int(item['duration']),
      coverUrl: _cover(cover),
      source: 'kg',
      hash: hash,
      hash320: '${item['320hash'] ?? ''}'.toLowerCase(),
      hashFlac: '${item['sqhash'] ?? ''}'.toLowerCase(),
      albumAudioId: '${item['album_audio_id'] ?? ''}',
      types: {
        if (_int(item['filesize']) > 0) '128k': _int(item['filesize']),
        if (_int(item['320filesize']) > 0) '320k': _int(item['320filesize']),
        if (_int(item['sqfilesize']) > 0) 'flac': _int(item['sqfilesize']),
      },
    );
  }

  Future<List<MusicSong>> _searchKw(String keyword, int page) async {
    final json = await _request(
      'http://search.kuwo.cn/r.s?client=kt'
      '&all=${Uri.encodeQueryComponent(keyword)}&pn=${page - 1}&rn=30'
      '&uid=794762570&ver=kwplayer_ar_9.2.2.1&vipver=1'
      '&show_copyright_off=1&newver=1&ft=music&cluster=0&strategy=2012'
      '&encoding=utf8&rformat=json&vermerge=1&mobi=1&issubtitle=1',
    );
    if (json is! Map || json['abslist'] is! List) return const [];
    return [
      for (final item in json['abslist'] as List)
        if (item is Map) _kwSong(item.cast<String, dynamic>()),
    ].where((song) => song.platformId.isNotEmpty).toList();
  }

  MusicSong _kwSong(Map<String, dynamic> item) {
    final rid = '${item['MUSICRID'] ?? item['DC_TARGETID'] ?? ''}'
        .replaceAll('MUSIC_', '');
    // MINFO: level:ff,bitrate:2000,format:flac,size:34.55Mb;...
    final types = <String, int>{};
    for (final part in '${item['MINFO'] ?? ''}'.split(';')) {
      final fields = {
        for (final kv in part.split(','))
          if (kv.contains(':')) kv.split(':').first: kv.split(':').last,
      };
      final sizeMb = double.tryParse(
        (fields['size'] ?? '').replaceAll('Mb', ''),
      );
      if (sizeMb == null) continue;
      final bytes = (sizeMb * 1024 * 1024).round();
      switch (fields['level']) {
        case 's':
          types['128k'] = bytes;
        case 'p':
          types['320k'] = bytes;
        case 'ff':
          types['flac'] = bytes;
      }
    }
    final albumId = '${item['ALBUMID'] ?? ''}';
    return MusicSong(
      id: 'kw:$rid',
      name: '${item['SONGNAME'] ?? item['NAME'] ?? ''}',
      singer: '${item['ARTIST'] ?? ''}',
      albumName: '${item['ALBUM'] ?? ''}',
      albumId: albumId,
      durationSeconds: _int(item['DURATION']),
      coverUrl: albumId.isEmpty
          ? ''
          : 'https://img4.kuwo.cn/star/albumcover/500/'
                '${item['web_albumpic_short'] ?? ''}',
      source: 'kw',
      platformId: rid,
      types: types,
    );
  }

  Future<List<MusicSong>> _searchTx(String keyword, int page) async {
    final json = await _request(
      'https://c.y.qq.com/soso/fcgi-bin/client_search_cp?ct=24'
      '&qqmusic_ver=1298&new_json=1&remoteplace=txt.yqq.song'
      '&t=0&aggr=1&cr=1&catZhida=1&lossless=0&flag_qc=0&p=$page&n=30'
      '&w=${Uri.encodeQueryComponent(keyword)}&g_tk=5381&loginUin=0'
      '&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0'
      '&platform=yqq.json&needNewCode=0',
      headers: const {'Referer': 'https://y.qq.com/'},
    );
    if (json is! Map) return const [];
    final data = json['data'];
    final song = data is Map ? data['song'] : null;
    final list = song is Map ? song['list'] : null;
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map) _txSong(item.cast<String, dynamic>()),
    ].where((song) => song.platformId.isNotEmpty).toList();
  }

  MusicSong _txSong(Map<String, dynamic> item) {
    // 兼容两种格式：搜索 new_json（mid/album{}/file{}）与
    // v8 专辑/歌手/榜单（songmid/albummid/strMediaMid/size128）。
    final mid = _firstText([item['mid'], item['songmid']]);
    final album = item['album'];
    final albumMid = _firstText([
      if (album is Map) album['mid'],
      item['albummid'],
      item['albumMid'],
    ]);
    final file = item['file'];
    int sizeOf(String key, [String? legacy]) =>
        file is Map && _int(file[key]) > 0
        ? _int(file[key])
        : _int(item[legacy ?? key]);
    return MusicSong(
      id: 'tx:$mid',
      name: _firstText([item['name'], item['songname']]),
      singer: item['singer'] is List
          ? [
              for (final singer in item['singer'] as List)
                if (singer is Map) '${singer['name'] ?? ''}',
            ].where((s) => s.isNotEmpty).join('、')
          : '${item['singer'] ?? ''}',
      albumName: _firstText([
        if (album is Map) album['name'],
        item['albumname'],
        item['albumName'],
      ]),
      albumId: albumMid,
      durationSeconds: _int(item['interval']),
      coverUrl: albumMid.isEmpty
          ? ''
          : 'https://y.gtimg.cn/music/photo_new/T002R300x300M000$albumMid.jpg',
      source: 'tx',
      platformId: mid,
      mediaMid: _firstText([
        if (file is Map) file['media_mid'],
        item['strMediaMid'],
      ]),
      types: {
        if (sizeOf('size_128mp3', 'size128') > 0)
          '128k': sizeOf('size_128mp3', 'size128'),
        if (sizeOf('size_320mp3', 'size320') > 0)
          '320k': sizeOf('size_320mp3', 'size320'),
        if (sizeOf('size_flac', 'sizeflac') > 0)
          'flac': sizeOf('size_flac', 'sizeflac'),
        if (sizeOf('size_hires') > 0) 'flac24bit': sizeOf('size_hires'),
      },
    );
  }

  Future<List<MusicSong>> _searchWy(String keyword, int page) async {
    final json = await _request(
      'https://music.163.com/api/cloudsearch/pc'
      '?s=${Uri.encodeQueryComponent(keyword)}&type=1'
      '&offset=${(page - 1) * 30}&limit=30',
      headers: const {'Referer': 'https://music.163.com/'},
    );
    if (json is! Map) return const [];
    final result = json['result'];
    final songs = result is Map ? result['songs'] : null;
    if (songs is! List) return const [];
    return [
      for (final item in songs)
        if (item is Map) _wySong(item.cast<String, dynamic>()),
    ].where((song) => song.platformId.isNotEmpty).toList();
  }

  MusicSong _wySong(Map<String, dynamic> item) {
    final id = '${item['id'] ?? ''}';
    final album = item['al'] ?? item['album'];
    // 各音质真实体积：新格式 l/h/sq/hr，旧格式 lMusic/hMusic/sqMusic/hrMusic。
    int sizeOf(List<String> keys) {
      for (final key in keys) {
        final value = item[key];
        if (value is Map && _int(value['size']) > 0) {
          return _int(value['size']);
        }
      }
      return 0;
    }

    final types = <String, int>{
      if (sizeOf(['l', 'lMusic']) > 0) '128k': sizeOf(['l', 'lMusic']),
      if (sizeOf(['h', 'hMusic']) > 0) '320k': sizeOf(['h', 'hMusic']),
      if (sizeOf(['sq', 'sqMusic']) > 0) 'flac': sizeOf(['sq', 'sqMusic']),
      if (sizeOf(['hr', 'hrMusic']) > 0)
        'flac24bit': sizeOf(['hr', 'hrMusic']),
    };
    if (types.isEmpty) {
      // 歌单详情等接口不给体积时按 privilege.maxbr 估算占位，
      // 脚本做假无损校验需要非空 size。
      final privilege = item['privilege'];
      final maxBr = privilege is Map ? _int(privilege['maxbr']) : 0;
      final seconds = (_int(item['dt'] ?? item['duration']) / 1000).round();
      int estimate(int br) => seconds > 0 ? br * seconds ~/ 8 : 0;
      if (maxBr >= 128000) types['128k'] = estimate(128000);
      if (maxBr >= 320000) types['320k'] = estimate(320000);
      if (maxBr >= 999000) types['flac'] = estimate(999000);
    }
    return MusicSong(
      id: 'wy:$id',
      name: '${item['name'] ?? ''}',
      singer: [
        for (final artist in (item['ar'] ?? item['artists'] ?? const [])
            as List)
          if (artist is Map) '${artist['name'] ?? ''}',
      ].where((s) => s.isNotEmpty).join('、'),
      albumName: album is Map ? '${album['name'] ?? ''}' : '',
      albumId: album is Map ? '${album['id'] ?? ''}' : '',
      durationSeconds: (_int(item['dt'] ?? item['duration']) / 1000).round(),
      coverUrl: album is Map
          ? _cover(album['picUrl'] ?? album['blurPicUrl'])
          : '',
      source: 'wy',
      platformId: id,
      types: types,
    );
  }

  Future<List<MusicSong>> _searchMg(String keyword, int page) async {
    // 咪咕接口需签名头，云端实测未通；按 LX 宿主常见头尽力请求，
    // 失败抛错由 UI 提示切平台。
    final json = await _request(
      'https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/search_all.do'
      '?isCopyright=1&isCorrect=1'
      '&searchSwitch=${Uri.encodeQueryComponent('{"song":1}')}'
      '&pageSize=30&text=${Uri.encodeQueryComponent(keyword)}'
      '&pageNo=$page&sort=0&sid=USS',
      headers: const {
        'channel': '0146921',
        'uid': '1234',
        'version': '7.0.0',
      },
    );
    if (json is! Map) return const [];
    final data = json['songResultData'];
    final list = data is Map ? data['resultList'] : null;
    if (list is! List) {
      throw Exception('咪咕搜索暂不可用（接口签名限制），请切其他平台');
    }
    final songs = <MusicSong>[];
    for (final group in list) {
      final items = group is List ? group : [group];
      for (final item in items) {
        if (item is! Map) continue;
        final copyrightId = '${item['copyrightId'] ?? ''}';
        if (copyrightId.isEmpty) continue;
        songs.add(
          MusicSong(
            id: 'mg:$copyrightId',
            name: '${item['name'] ?? item['songName'] ?? ''}',
            singer: [
              for (final singer in (item['singers'] as List? ?? const []))
                if (singer is Map) '${singer['name'] ?? ''}',
            ].where((s) => s.isNotEmpty).join('、'),
            albumName: '${item['album'] ?? ''}',
            durationSeconds: _int(item['duration']),
            coverUrl: _cover(
              (item['imgItems'] as List?)?.firstOrNull is Map
                  ? ((item['imgItems'] as List).first as Map)['img']
                  : null,
            ),
            source: 'mg',
            platformId: copyrightId,
          ),
        );
      }
    }
    return songs;
  }


  // ---------- 搜索：专辑 / 歌手 / 歌单 / MV / 歌词 ----------
  // 云端实测（2026-12-20）：酷狗 album/special/mv、网易 type
  // 10/100/1000/1004/1006、酷我 wapi 四类通；QQ t=8/9/12/7 与
  // 歌单接口结构在（云出口返回空，真机可能正常）；咪咕需签名。

  Future<List<MusicPlaylist>> searchAlbums(String platform, String keyword) =>
      switch (platform) {
        'kw' => _searchAlbumsKw(keyword),
        'tx' => _searchAlbumsTx(keyword),
        'wy' => _searchAlbumsWy(keyword),
        'mg' => _mgUnsupported(),
        _ => _searchAlbumsKg(keyword),
      };

  Future<List<MusicArtist>> searchArtists(String platform, String keyword) =>
      switch (platform) {
        'kw' => _searchArtistsKw(keyword),
        'tx' => _searchArtistsTx(keyword),
        'wy' => _searchArtistsWy(keyword),
        'mg' => _mgUnsupported(),
        _ => _searchArtistsKg(keyword),
      };

  Future<List<MusicPlaylist>> searchPlaylists(
    String platform,
    String keyword,
  ) => switch (platform) {
    'kw' => _searchPlaylistsKw(keyword),
    'tx' => _searchPlaylistsTx(keyword),
    'wy' => _searchPlaylistsWy(keyword),
    'mg' => _mgUnsupported(),
    _ => _searchPlaylistsKg(keyword),
  };

  Future<List<MusicMv>> searchMvs(String platform, String keyword) =>
      switch (platform) {
        'kw' => _searchMvsKw(keyword),
        'tx' => _searchMvsTx(keyword),
        'wy' => _searchMvsWy(keyword),
        'mg' => _mgUnsupported(),
        _ => _searchMvsKg(keyword),
      };

  /// 歌词搜索：返回带歌词片段的歌曲（点播）。仅网易/QQ 有接口。
  Future<List<MusicSong>> searchLyrics(String platform, String keyword) =>
      switch (platform) {
        'wy' => _searchLyricsWy(keyword),
        'tx' => _searchLyricsTx(keyword),
        _ => throw Exception('该平台暂不支持歌词搜索，请切小易/小Q'),
      };

  Future<T> _mgUnsupported<T>() =>
      throw Exception('咪咕搜索暂不可用（接口签名限制），请切其他平台');

  Future<Object?> _wyCloudSearch(String keyword, int type) => _request(
    'https://music.163.com/api/cloudsearch/pc'
    '?s=${Uri.encodeQueryComponent(keyword)}&type=$type&offset=0&limit=30',
    headers: const {'Referer': 'https://music.163.com/'},
  );

  List<dynamic> _wyResultList(Object? json, String key) {
    if (json is! Map) return const [];
    final result = json['result'];
    final list = result is Map ? result[key] : null;
    return list is List ? list : const [];
  }

  Future<List<MusicPlaylist>> _searchAlbumsKg(String keyword) async {
    final json = await _request(
      'http://mobilecdn.kugou.com/api/v3/search/album?format=json'
      '&keyword=${Uri.encodeQueryComponent(keyword)}&page=1&pagesize=30',
    );
    return [
      for (final item in _infoList(json))
        if (item is Map && '${item['albumid'] ?? ''}'.isNotEmpty)
          MusicPlaylist(
            id: '${item['albumid']}',
            name: '${item['albumname'] ?? ''}',
            coverUrl: _cover(item['imgurl']),
            songCount: _int(item['songcount']),
            intro: '${item['intro'] ?? ''}',
            platform: 'kg',
            creator: '${item['singername'] ?? ''}',
          ),
    ];
  }

  Future<List<MusicPlaylist>> _searchAlbumsWy(String keyword) async {
    final json = await _wyCloudSearch(keyword, 10);
    return [
      for (final item in _wyResultList(json, 'albums'))
        if (item is Map && '${item['id'] ?? ''}'.isNotEmpty)
          MusicPlaylist(
            id: '${item['id']}',
            name: '${item['name'] ?? ''}',
            coverUrl: _cover(item['picUrl'] ?? item['blurPicUrl']),
            songCount: _int(item['size']),
            platform: 'wy',
            creator: item['artist'] is Map
                ? '${(item['artist'] as Map)['name'] ?? ''}'
                : [
                    for (final a in (item['artists'] as List? ?? const []))
                      if (a is Map) '${a['name'] ?? ''}',
                  ].where((s) => s.isNotEmpty).join('、'),
          ),
    ];
  }

  Future<List<MusicPlaylist>> _searchAlbumsKw(String keyword) async {
    final json = await _request(
      'http://wapi.kuwo.cn/api/www/search/searchAlbumBykeyWord'
      '?key=${Uri.encodeQueryComponent(keyword)}&pn=1&rn=30&httpsStatus=1',
      headers: const {'Referer': 'http://www.kuwo.cn/'},
    );
    final data = json is Map ? json['data'] : null;
    final list = data is Map ? data['albumList'] : null;
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map && '${item['albumid'] ?? ''}'.isNotEmpty)
          MusicPlaylist(
            id: '${item['albumid']}',
            name: '${item['album'] ?? ''}',
            coverUrl: _cover(item['pic']),
            intro: '${item['releaseDate'] ?? ''}',
            platform: 'kw',
            creator: '${item['artist'] ?? ''}',
          ),
    ];
  }

  Future<Object?> _txSearch(String keyword, int t) => _request(
    'https://c.y.qq.com/soso/fcgi-bin/client_search_cp?ct=24'
    '&qqmusic_ver=1298&new_json=1&t=$t&aggr=1&cr=1&p=1&n=30'
    '&w=${Uri.encodeQueryComponent(keyword)}&format=json'
    '&platform=yqq.json&needNewCode=0',
    headers: const {'Referer': 'https://y.qq.com/'},
  );

  List<dynamic> _txSearchList(Object? json, String key) {
    if (json is! Map) return const [];
    final data = json['data'];
    final section = data is Map ? data[key] : null;
    final list = section is Map ? section['list'] : null;
    return list is List ? list : const [];
  }

  Future<List<MusicPlaylist>> _searchAlbumsTx(String keyword) async {
    final json = await _txSearch(keyword, 8);
    return [
      for (final item in _txSearchList(json, 'album'))
        if (item is Map)
          MusicPlaylist(
            id: _firstText([item['albumMID'], item['albumMid'], item['mid']]),
            name: '${item['albumName'] ?? item['name'] ?? ''}',
            coverUrl: _firstText([item['albumMID'], item['albumMid']]).isEmpty
                ? _cover(item['albumPic'] ?? item['pic'])
                : 'https://y.gtimg.cn/music/photo_new/T002R300x300M000'
                      '${_firstText([item['albumMID'], item['albumMid']])}.jpg',
            songCount: _int(item['song_count'] ?? item['songCount']),
            platform: 'tx',
            creator: '${item['singerName'] ?? item['singer_name'] ?? ''}',
          ),
    ].where((album) => album.id.isNotEmpty).toList();
  }

  Future<List<MusicArtist>> _searchArtistsKg(String keyword) async {
    // 酷狗歌手搜索 data 直接是数组，只有 id+名、无头像。
    final json = await _request(
      'http://mobilecdn.kugou.com/api/v3/search/singer?format=json'
      '&keyword=${Uri.encodeQueryComponent(keyword)}&page=1&pagesize=30',
    );
    final data = json is Map ? json['data'] : null;
    final list = data is List ? data : _infoList(json);
    return [
      for (final item in list)
        if (item is Map && '${item['singerid'] ?? ''}'.isNotEmpty)
          MusicArtist(
            id: '${item['singerid']}',
            name: '${item['singername'] ?? ''}',
            coverUrl: _cover(item['imgurl']),
            platform: 'kg',
          ),
    ];
  }

  Future<List<MusicArtist>> _searchArtistsWy(String keyword) async {
    final json = await _wyCloudSearch(keyword, 100);
    return [
      for (final item in _wyResultList(json, 'artists'))
        if (item is Map && '${item['id'] ?? ''}'.isNotEmpty)
          MusicArtist(
            id: '${item['id']}',
            name: '${item['name'] ?? ''}',
            coverUrl: _cover(item['img1v1Url'] ?? item['picUrl']),
            platform: 'wy',
          ),
    ];
  }

  Future<List<MusicArtist>> _searchArtistsKw(String keyword) async {
    final json = await _request(
      'http://wapi.kuwo.cn/api/www/search/searchArtistBykeyWord'
      '?key=${Uri.encodeQueryComponent(keyword)}&pn=1&rn=30&httpsStatus=1',
      headers: const {'Referer': 'http://www.kuwo.cn/'},
    );
    final data = json is Map ? json['data'] : null;
    final list = data is Map ? data['list'] : null;
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map && '${item['id'] ?? ''}'.isNotEmpty)
          MusicArtist(
            id: '${item['id']}',
            name: '${item['name'] ?? ''}',
            coverUrl: _cover(
              _firstText([item['pic300'], item['pic'], item['pic120']]),
            ),
            platform: 'kw',
            songCount: _int(item['musicNum']),
          ),
    ];
  }

  Future<List<MusicArtist>> _searchArtistsTx(String keyword) async {
    final json = await _txSearch(keyword, 9);
    return [
      for (final item in _txSearchList(json, 'singer'))
        if (item is Map)
          MusicArtist(
            id: _firstText([item['singerMID'], item['singerMid'], item['mid']]),
            name: '${item['singerName'] ?? item['name'] ?? ''}',
            coverUrl: _cover(
              _firstText([item['singerPic'], item['pic'], item['imgurl']]),
            ),
            platform: 'tx',
          ),
    ].where((artist) => artist.id.isNotEmpty).toList();
  }

  Future<List<MusicPlaylist>> _searchPlaylistsKg(String keyword) async {
    final json = await _request(
      'http://mobilecdn.kugou.com/api/v3/search/special?format=json'
      '&keyword=${Uri.encodeQueryComponent(keyword)}&page=1&pagesize=30',
    );
    return [
      for (final item in _infoList(json))
        if (item is Map && '${item['specialid'] ?? ''}'.isNotEmpty)
          MusicPlaylist(
            id: '${item['specialid']}',
            name: '${item['specialname'] ?? ''}',
            coverUrl: _cover(item['imgurl']),
            playCount: _int(item['playcount']),
            songCount: _int(item['songcount']),
            intro: '${item['intro'] ?? ''}',
            platform: 'kg',
          ),
    ];
  }

  Future<List<MusicPlaylist>> _searchPlaylistsWy(String keyword) async {
    final json = await _wyCloudSearch(keyword, 1000);
    return [
      for (final item in _wyResultList(json, 'playlists'))
        if (item is Map && '${item['id'] ?? ''}'.isNotEmpty)
          MusicPlaylist(
            id: '${item['id']}',
            name: '${item['name'] ?? ''}',
            coverUrl: _cover(item['coverImgUrl']),
            playCount: _int(item['playCount']),
            songCount: _int(item['trackCount']),
            platform: 'wy',
            creator: item['creator'] is Map
                ? '${(item['creator'] as Map)['nickname'] ?? ''}'
                : '',
          ),
    ];
  }

  Future<List<MusicPlaylist>> _searchPlaylistsKw(String keyword) async {
    final json = await _request(
      'http://wapi.kuwo.cn/api/www/search/searchPlayListBykeyWord'
      '?key=${Uri.encodeQueryComponent(keyword)}&pn=1&rn=30&httpsStatus=1',
      headers: const {'Referer': 'http://www.kuwo.cn/'},
    );
    final data = json is Map ? json['data'] : null;
    final list = data is Map ? data['list'] : null;
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map && '${item['id'] ?? ''}'.isNotEmpty)
          MusicPlaylist(
            id: '${item['id']}',
            name: '${item['name'] ?? ''}',
            coverUrl: _cover(item['img']),
            playCount: _int(item['listencnt']),
            songCount: _int(item['total']),
            platform: 'kw',
            creator: '${item['uname'] ?? ''}',
          ),
    ];
  }

  Future<List<MusicPlaylist>> _searchPlaylistsTx(String keyword) async {
    final json = await _request(
      'https://c.y.qq.com/soso/fcgi-bin/client_music_search_songlist'
      '?page_no=0&num_per_page=30&format=json'
      '&query=${Uri.encodeQueryComponent(keyword)}'
      '&remoteplace=txt.yqq.playlist&inCharset=utf8&outCharset=utf-8',
      headers: const {'Referer': 'https://y.qq.com/'},
    );
    final data = json is Map ? json['data'] : null;
    final list = data is Map ? data['list'] : null;
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map && '${item['dissid'] ?? ''}'.isNotEmpty)
          MusicPlaylist(
            id: '${item['dissid']}',
            name: '${item['dissname'] ?? ''}',
            coverUrl: _cover(item['imgurl']),
            playCount: _int(item['listennum']),
            songCount: _int(item['song_count'] ?? item['songnum']),
            intro: '${item['introduction'] ?? ''}',
            platform: 'tx',
            creator: item['creator'] is Map
                ? '${(item['creator'] as Map)['name'] ?? ''}'
                : '',
          ),
    ];
  }

  Future<List<MusicMv>> _searchMvsKg(String keyword) async {
    final json = await _request(
      'http://mobilecdn.kugou.com/api/v3/search/mv?format=json'
      '&keyword=${Uri.encodeQueryComponent(keyword)}&page=1&pagesize=30',
    );
    return [
      for (final item in _infoList(json))
        if (item is Map)
          MusicMv(
            id: '${item['hash'] ?? ''}',
            name: '${item['filename'] ?? item['mvname'] ?? ''}',
            singer: '${item['singername'] ?? ''}',
            coverUrl: _cover(item['imgurl']),
            durationSeconds: _int(item['duration']),
            platform: 'kg',
          ),
    ].where((mv) => mv.name.isNotEmpty).toList();
  }

  Future<List<MusicMv>> _searchMvsWy(String keyword) async {
    final json = await _wyCloudSearch(keyword, 1004);
    return [
      for (final item in _wyResultList(json, 'mvs'))
        if (item is Map)
          MusicMv(
            id: '${item['id'] ?? ''}',
            name: '${item['name'] ?? ''}',
            singer: '${item['artistName'] ?? ''}',
            coverUrl: _cover(item['cover']),
            durationSeconds: (_int(item['duration']) / 1000).round(),
            platform: 'wy',
          ),
    ].where((mv) => mv.name.isNotEmpty).toList();
  }

  Future<List<MusicMv>> _searchMvsKw(String keyword) async {
    final json = await _request(
      'http://wapi.kuwo.cn/api/www/search/searchMvBykeyWord'
      '?key=${Uri.encodeQueryComponent(keyword)}&pn=1&rn=30&httpsStatus=1',
      headers: const {'Referer': 'http://www.kuwo.cn/'},
    );
    final data = json is Map ? json['data'] : null;
    final list = data is Map ? data['mvlist'] : null;
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map)
          MusicMv(
            id: '${item['id'] ?? ''}',
            name: '${item['name'] ?? ''}',
            singer: '${item['artist'] ?? ''}',
            coverUrl: _cover(item['pic']),
            durationSeconds: _int(item['duration']),
            platform: 'kw',
          ),
    ].where((mv) => mv.name.isNotEmpty).toList();
  }

  Future<List<MusicMv>> _searchMvsTx(String keyword) async {
    final json = await _txSearch(keyword, 12);
    return [
      for (final item in _txSearchList(json, 'mv'))
        if (item is Map)
          MusicMv(
            id: '${item['mv_id'] ?? item['vid'] ?? ''}',
            name: '${item['mv_name'] ?? item['name'] ?? ''}',
            singer: '${item['singer_name'] ?? item['singerName'] ?? ''}',
            coverUrl: _cover(item['mv_pic_url'] ?? item['pic']),
            durationSeconds: _int(item['duration']),
            platform: 'tx',
          ),
    ].where((mv) => mv.name.isNotEmpty).toList();
  }

  Future<List<MusicSong>> _searchLyricsWy(String keyword) async {
    final json = await _wyCloudSearch(keyword, 1006);
    return [
      for (final item in _wyResultList(json, 'songs'))
        if (item is Map) _wySong(item.cast<String, dynamic>()),
    ].where((song) => song.platformId.isNotEmpty).toList();
  }

  Future<List<MusicSong>> _searchLyricsTx(String keyword) async {
    final json = await _txSearch(keyword, 7);
    return [
      for (final item in _txSearchList(json, 'lyric'))
        if (item is Map)
          MusicSong(
            id: 'tx:${item['songmid'] ?? ''}',
            name: '${item['songname'] ?? item['name'] ?? ''}',
            singer: '${item['singer'] ?? item['singername'] ?? ''}',
            albumName: '${item['content'] ?? ''}',
            source: 'tx',
            platformId: '${item['songmid'] ?? ''}',
          ),
    ].where((song) => song.platformId.isNotEmpty).toList();
  }

  // ---------- 热门歌单 ----------

  /// 热门歌单。[categoryId] 为广场分类 id（空 = 全部），含义随平台：
  /// kg special_tag_id / wy 分类名 / kw `id|digest` / tx categoryId。
  Future<List<MusicPlaylist>> hotPlaylists(
    String platform, {
    int page = 1,
    String categoryId = '',
  }) => switch (platform) {
    'kw' => _hotKw(page, categoryId),
    'tx' => _hotTx(page, categoryId),
    'wy' => _hotWy(page, categoryId),
    'mg' => _hotMg(page),
    _ => _hotKg(page, categoryId),
  };

  Future<List<MusicPlaylist>> _hotKg(int page, String categoryId) async {
    final json = await _request(
      'http://mobilecdn.kugou.com/api/v3/tag/specialList'
      '?tagid=${categoryId.isEmpty ? 0 : categoryId}&sort=3'
      '&page=$page&pagesize=30&showtype=10&version=9108&plat=0',
    );
    return [
      for (final item in _infoList(json))
        if (item is Map)
          MusicPlaylist(
            id: '${item['specialid'] ?? ''}',
            name: '${item['specialname'] ?? ''}',
            coverUrl: _cover(item['imgurl']),
            playCount: _int(item['playcount']),
            songCount: _int(item['songcount']),
            intro: '${item['intro'] ?? ''}',
            platform: 'kg',
            creator: '${item['username'] ?? ''}',
          ),
    ].where((playlist) => playlist.id.isNotEmpty).toList();
  }

  Future<List<MusicPlaylist>> _hotKw(int page, String categoryId) async {
    // 分类走 getTagPlayList（id+digest），全部走热门推荐。
    final parts = categoryId.split('|');
    final json = await _request(
      parts.length == 2
          ? 'http://wapi.kuwo.cn/api/pc/classify/playlist/getTagPlayList'
                '?loginUid=0&loginSid=0&appUid=76039576&pn=$page&rn=30'
                '&id=${parts[0]}&digest=${parts[1]}'
          : 'http://wapi.kuwo.cn/api/pc/classify/playlist/getRcmPlayList'
                '?loginUid=0&loginSid=0&appUid=76039576&pn=$page&rn=30'
                '&order=hot',
    );
    if (json is! Map) return const [];
    final data = json['data'];
    final list = data is Map ? data['data'] : null;
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map)
          MusicPlaylist(
            id: '${item['id'] ?? ''}',
            name: '${item['name'] ?? ''}',
            coverUrl: _cover(item['img']),
            playCount: _int(item['listencnt']),
            songCount: _int(item['total']),
            intro: '${item['desc'] ?? ''}',
            platform: 'kw',
            creator: '${item['uname'] ?? ''}',
          ),
    ].where((playlist) => playlist.id.isNotEmpty).toList();
  }

  Future<List<MusicPlaylist>> _hotTx(int page, String categoryId) async {
    final sin = (page - 1) * 30;
    final json = await _request(
      'https://c.y.qq.com/splcloud/fcgi-bin/fcg_get_diss_by_tag.fcg'
      '?picmid=1&rnd=0.1&g_tk=5381&loginUin=0&hostUin=0&format=json'
      '&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json'
      '&needNewCode=0&categoryId=${categoryId.isEmpty ? 10000000 : categoryId}'
      '&sortId=5&sin=$sin&ein=${sin + 29}',
      headers: const {'Referer': 'https://y.qq.com/'},
    );
    if (json is! Map) return const [];
    final data = json['data'];
    final list = data is Map ? data['list'] : null;
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map)
          MusicPlaylist(
            id: '${item['dissid'] ?? ''}',
            name: '${item['dissname'] ?? ''}',
            coverUrl: _cover(item['imgurl']),
            playCount: _int(item['listennum']),
            intro: '${item['introduction'] ?? ''}',
            platform: 'tx',
            creator: item['creator'] is Map
                ? '${(item['creator'] as Map)['name'] ?? ''}'
                : '',
            creatorAvatar: item['creator'] is Map
                ? _cover((item['creator'] as Map)['avatarUrl'])
                : '',
          ),
    ].where((playlist) => playlist.id.isNotEmpty).toList();
  }

  Future<List<MusicPlaylist>> _hotWy(int page, String categoryId) async {
    final json = await _request(
      'https://music.163.com/api/playlist/list'
      '?cat=${Uri.encodeQueryComponent(categoryId.isEmpty ? '全部' : categoryId)}'
      '&order=hot&limit=30&offset=${(page - 1) * 30}',
      headers: const {'Referer': 'https://music.163.com/'},
    );
    if (json is! Map || json['playlists'] is! List) return const [];
    return [
      for (final item in json['playlists'] as List)
        if (item is Map)
          MusicPlaylist(
            id: '${item['id'] ?? ''}',
            name: '${item['name'] ?? ''}',
            coverUrl: _cover(item['coverImgUrl']),
            playCount: _int(item['playCount']),
            songCount: _int(item['trackCount']),
            intro: '${item['description'] ?? ''}',
            platform: 'wy',
            creator: item['creator'] is Map
                ? '${(item['creator'] as Map)['nickname'] ?? ''}'
                : '',
            creatorAvatar: item['creator'] is Map
                ? _cover((item['creator'] as Map)['avatarUrl'])
                : '',
          ),
    ].where((playlist) => playlist.id.isNotEmpty).toList();
  }

  Future<List<MusicPlaylist>> _hotMg(int page) async =>
      throw Exception('咪咕歌单暂不可用（接口签名限制），请切其他平台');

  // ---------- 排行榜 ----------

  Future<List<MusicRank>> ranks(String platform) => switch (platform) {
    'kw' => _ranksKw(),
    'tx' => _ranksTx(),
    'wy' => _ranksWy(),
    'mg' => _ranksMg(),
    _ => _ranksKg(),
  };

  Future<List<MusicRank>> _ranksKg() async {
    final json = await _request(
      'http://mobilecdn.kugou.com/api/v3/rank/list?version=9108&plat=0'
      '&showtype=2&parentid=0&withsong=0&with_res_tag=1',
    );
    final ranks = <MusicRank>[];
    void collect(List<dynamic> items) {
      for (final item in items) {
        if (item is! Map) continue;
        // rankid 才是榜单歌曲接口要的 id，id 只是行号（TOP500 的
        // id=2、rankid=8888），取错会拉到别的榜。
        final id = _firstText([item['rankid'], item['id']]);
        final name = '${item['rankname'] ?? ''}';
        if (id.isNotEmpty && name.isNotEmpty) {
          ranks.add(
            MusicRank(
              id: id,
              name: name,
              // img_cover 常为空串，要逐个挑非空的，否则卡片没封面。
              coverUrl: _cover(
                _firstText([
                  item['img_cover'],
                  item['imgurl'],
                  item['banner_9'],
                ]),
              ),
              intro: '${item['intro'] ?? ''}',
              platform: 'kg',
              playCount: _int(item['play_times'] ?? item['playcount']),
              updateFrequency: _kgUpdateFrequency(item),
            ),
          );
        }
        if (item['children'] is List) collect(item['children'] as List);
      }
    }

    collect(_infoList(json));
    return ranks;
  }

  Future<List<MusicRank>> _ranksKw() async {
    try {
      final json = await _request(
        'http://wapi.kuwo.cn/api/www/bang/bang/bangMenu?httpsStatus=1',
        headers: const {'Referer': 'http://www.kuwo.cn/'},
      );
      if (json is Map && json['data'] is List) {
        final ranks = <MusicRank>[];
        for (final group in json['data'] as List) {
          if (group is! Map || group['list'] is! List) continue;
          for (final item in group['list'] as List) {
            if (item is! Map) continue;
            final id = '${item['sourceid'] ?? ''}';
            final name = '${item['name'] ?? ''}';
            if (id.isEmpty || name.isEmpty) continue;
            ranks.add(
              MusicRank(
                id: id,
                name: name,
                coverUrl: _cover(item['pic']),
                intro: '${item['intro'] ?? ''}',
                platform: 'kw',
                updateFrequency: '${item['pub'] ?? ''}',
              ),
            );
          }
        }
        if (ranks.isNotEmpty) return ranks;
      }
    } catch (_) {}
    // 固定常用榜 id 兜底。
    return const [
      MusicRank(id: '93', name: '酷我飙升榜', platform: 'kw'),
      MusicRank(id: '17', name: '酷我新歌榜', platform: 'kw'),
      MusicRank(id: '16', name: '酷我热歌榜', platform: 'kw'),
      MusicRank(id: '158', name: '抖音热歌榜', platform: 'kw'),
      MusicRank(id: '284', name: '酷我热评榜', platform: 'kw'),
    ];
  }

  String _kgUpdateFrequency(Map<dynamic, dynamic> item) {
    // update_frequency_type: 1 每天 / 2 工作日 / 3 每周（慕夏角标文案）。
    return switch (_int(item['update_frequency_type'])) {
      1 => '每天',
      2 => '工作日',
      3 => '每周更新',
      _ => '',
    };
  }

  Future<List<MusicRank>> _ranksTx() async {
    final json = await _request(
      'https://c.y.qq.com/v8/fcg-bin/fcg_myqq_toplist.fcg'
      '?g_tk=5381&uin=0&format=json&inCharset=utf-8&outCharset=utf-8'
      '&notice=0&platform=h5&needNewCode=1',
      headers: const {'Referer': 'https://y.qq.com/'},
    );
    if (json is! Map) return const [];
    final data = json['data'];
    final list = data is Map ? data['topList'] : null;
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map)
          MusicRank(
            id: '${item['id'] ?? ''}',
            name: '${item['topTitle'] ?? ''}',
            coverUrl: _cover(item['picUrl']),
            platform: 'tx',
            playCount: _int(item['listenCount']),
            topSongs: [
              for (final song in (item['songList'] as List? ?? const []))
                if (song is Map)
                  MusicSong(
                    id: 'tx-top:${song['songname'] ?? ''}',
                    name: '${song['songname'] ?? ''}',
                    singer: '${song['singername'] ?? ''}',
                    source: 'tx',
                  ),
            ],
          ),
    ].where((rank) => rank.id.isNotEmpty).toList();
  }

  Future<List<MusicRank>> _ranksWy() async {
    final json = await _request(
      'https://music.163.com/api/toplist',
      headers: const {'Referer': 'https://music.163.com/'},
    );
    if (json is! Map || json['list'] is! List) return const [];
    return [
      for (final item in json['list'] as List)
        if (item is Map)
          MusicRank(
            id: '${item['id'] ?? ''}',
            name: '${item['name'] ?? ''}',
            coverUrl: _cover(item['coverImgUrl']),
            intro: '${item['description'] ?? ''}',
            platform: 'wy',
            playCount: _int(item['playCount']),
            songCount: _int(item['trackCount']),
            updateFrequency: '${item['updateFrequency'] ?? ''}',
          ),
    ].where((rank) => rank.id.isNotEmpty).toList();
  }

  Future<List<MusicRank>> _ranksMg() async =>
      throw Exception('咪咕排行榜暂不可用（接口签名限制），请切其他平台');

  Future<List<MusicSong>> rankSongs(
    String platform,
    String rankId, {
    int page = 1,
  }) => switch (platform) {
    'kw' => _rankSongsKw(rankId, page),
    'tx' => _rankSongsTx(rankId, page),
    'wy' => playlistSongs('wy', rankId, page: page),
    'mg' => _ranksMg().then((_) => const <MusicSong>[]),
    _ => _rankSongsKg(rankId, page),
  };

  Future<List<MusicSong>> _rankSongsKg(String rankId, int page) async {
    final json = await _request(
      'http://mobilecdn.kugou.com/api/v3/rank/song?version=9108&ranktype=1'
      '&plat=0&pagesize=100&area_code=1&page=$page&rankid=$rankId'
      '&with_res_tag=1',
    );
    return _kgSongs(json);
  }

  /// 酷我榜单歌曲：musicList 的 rn 上限是 30，rn>=31 接口直接回
  /// code:-1 无 data（2026-12-21 云端实测 rn=30 通、31/50/100 全 -1，
  /// 之前 rn=100 所以榜单详情恒 0 首）。pn 从 1 起（pn=0 与 pn=1 同页）。
  /// 按 rn=30 分页拉完整个榜（num 多为 300，上限 10 页），并行取余页，
  /// 单页失败不丢已拉到的。page 参数保留兼容，实际一次拉全。
  Future<List<MusicSong>> _rankSongsKw(String rankId, int page) async {
    Future<(int, List<MusicSong>)> fetchPage(int pn) async {
      final json = await _request(
        'http://wapi.kuwo.cn/api/www/bang/bang/musicList'
        '?bangId=$rankId&pn=$pn&rn=30&httpsStatus=1',
        headers: const {'Referer': 'http://www.kuwo.cn/'},
      );
      if (json is! Map) return (0, const <MusicSong>[]);
      final data = json['data'];
      if (data is! Map) return (0, const <MusicSong>[]);
      final list = data['musicList'];
      if (list is! List) return (0, const <MusicSong>[]);
      return (
        _int(data['num']),
        [
          for (final item in list)
            if (item is Map)
              MusicSong(
                id: 'kw:${item['rid'] ?? ''}',
                name: '${item['name'] ?? ''}',
                singer: '${item['artist'] ?? ''}',
                albumName: '${item['album'] ?? ''}',
                albumId: '${item['albumid'] ?? ''}',
                durationSeconds: _int(item['duration']),
                coverUrl: _cover(item['pic'] ?? item['albumpic']),
                source: 'kw',
                platformId: '${item['rid'] ?? ''}',
              ),
        ].where((song) => song.platformId.isNotEmpty).toList(),
      );
    }

    final (total, first) = await fetchPage(1);
    if (first.isEmpty) return const [];
    final songs = [...first];
    final pages = total <= 0 ? 1 : (total + 29) ~/ 30;
    if (pages > 1) {
      final rest = await Future.wait([
        for (var pn = 2; pn <= pages && pn <= 10; pn++)
          fetchPage(pn).then(
            (result) => result.$2,
            onError: (_) => const <MusicSong>[],
          ),
      ]);
      final seen = {for (final song in songs) song.platformId};
      for (final batch in rest) {
        for (final song in batch) {
          if (seen.add(song.platformId)) songs.add(song);
        }
      }
    }
    return songs;
  }

  Future<List<MusicSong>> _rankSongsTx(String rankId, int page) async {
    final json = await _request(
      'https://c.y.qq.com/v8/fcg-bin/fcg_v8_toplist_cp.fcg'
      '?g_tk=5381&uin=0&format=json&inCharset=utf-8&outCharset=utf-8'
      '&notice=0&platform=h5&needNewCode=1&tpl=3&page=detail&type=top'
      '&topid=$rankId&song_begin=${(page - 1) * 100}&song_num=100',
      headers: const {'Referer': 'https://y.qq.com/'},
    );
    if (json is! Map || json['songlist'] is! List) return const [];
    return [
      for (final item in json['songlist'] as List)
        if (item is Map && item['data'] is Map)
          _txSong((item['data'] as Map).cast<String, dynamic>()),
    ].where((song) => song.platformId.isNotEmpty).toList();
  }

  // ---------- 歌单详情 ----------

  Future<List<MusicSong>> playlistSongs(
    String platform,
    String playlistId, {
    int page = 1,
  }) => switch (platform) {
    'kw' => _playlistSongsKw(playlistId, page),
    'tx' => _playlistSongsTx(playlistId, page),
    'wy' => _playlistSongsWy(playlistId, page),
    'mg' => _hotMg(page).then((_) => const <MusicSong>[]),
    _ => _playlistSongsKg(playlistId, page),
  };

  Future<List<MusicSong>> _playlistSongsKg(String id, int page) async {
    final json = await _request(
      'http://mobilecdn.kugou.com/api/v3/special/song?specialid=$id'
      '&page=$page&pagesize=100&plat=0&version=9108&area_code=1'
      '&with_res_tag=1',
    );
    return _kgSongs(json);
  }

  Future<List<MusicSong>> _playlistSongsKw(String id, int page) async {
    final json = await _request(
      'http://wapi.kuwo.cn/api/www/playlist/playListInfo'
      '?pid=$id&pn=$page&rn=100&httpsStatus=1',
      headers: const {'Referer': 'http://www.kuwo.cn/'},
    );
    if (json is! Map) return const [];
    final data = json['data'];
    final list = data is Map ? data['musicList'] : null;
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map)
          MusicSong(
            id: 'kw:${item['rid'] ?? ''}',
            name: '${item['name'] ?? ''}',
            singer: '${item['artist'] ?? ''}',
            albumName: '${item['album'] ?? ''}',
            albumId: '${item['albumid'] ?? ''}',
            durationSeconds: _int(item['duration']),
            coverUrl: _cover(item['pic'] ?? item['albumpic']),
            source: 'kw',
            platformId: '${item['rid'] ?? ''}',
          ),
    ].where((song) => song.platformId.isNotEmpty).toList();
  }

  Future<List<MusicSong>> _playlistSongsTx(String id, int page) async {
    final json = await _request(
      'https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg'
      '?type=1&json=1&utf8=1&onlysong=0&new_format=1&disstid=$id'
      '&g_tk=5381&loginUin=0&hostUin=0&format=json&inCharset=utf8'
      '&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0',
      headers: {
        'Referer': 'https://y.qq.com/n/yqq/playlist/$id.html',
      },
    );
    if (json is! Map || json['cdlist'] is! List) return const [];
    final cdlist = json['cdlist'] as List;
    if (cdlist.isEmpty || cdlist.first is! Map) return const [];
    final songlist = (cdlist.first as Map)['songlist'];
    if (songlist is! List) return const [];
    return [
      for (final item in songlist)
        if (item is Map) _txSong(item.cast<String, dynamic>()),
    ].where((song) => song.platformId.isNotEmpty).toList();
  }

  /// 网易歌单歌曲：v6/detail 未登录时 tracks 只回前 10 首，
  /// 全部歌曲 id 在 trackIds 里，必须再用 song/detail 分批拉全
  /// （含每首专辑封面）。2026-12-20 云端实测歌单 18610714444：
  /// tracks=10、trackIds=61，song/detail 一批 61 首全回、封面齐全。
  Future<List<MusicSong>> _playlistSongsWy(String id, int page) async {
    final json = await _request(
      'https://music.163.com/api/v6/playlist/detail?id=$id&n=1000',
      headers: const {'Referer': 'https://music.163.com/'},
    );
    if (json is! Map) return const [];
    final playlist = json['playlist'];
    if (playlist is! Map) return const [];
    final tracks = playlist['tracks'];
    final fallback = <String, MusicSong>{
      if (tracks is List)
        for (final item in tracks)
          if (item is Map)
            '${item['id'] ?? ''}': _wySong(item.cast<String, dynamic>()),
    };
    final trackIds = playlist['trackIds'];
    final ids = <String>[
      if (trackIds is List)
        for (final item in trackIds)
          if (item is Map && '${item['id'] ?? ''}'.isNotEmpty)
            '${item['id']}',
    ];
    if (ids.isEmpty) {
      return fallback.values
          .where((song) => song.platformId.isNotEmpty)
          .toList();
    }
    final byId = <String, MusicSong>{...fallback};
    // 分批拉详情（每批 200 首），单批失败不丢整单：
    // 缺失的先用 tracks 兜底（前 10 首），其余跳过。
    for (var start = 0; start < ids.length; start += 200) {
      final chunk = ids.sublist(
        start,
        start + 200 > ids.length ? ids.length : start + 200,
      );
      try {
        final c = jsonEncode([
          for (final songId in chunk) {'id': int.tryParse(songId) ?? songId},
        ]);
        final detail = await _request(
          'https://music.163.com/api/v3/song/detail'
          '?c=${Uri.encodeQueryComponent(c)}',
          headers: const {'Referer': 'https://music.163.com/'},
        );
        if (detail is! Map) continue;
        // privilege 与 songs 分开回，按 id 合并 maxbr 供音质体积估算。
        final privileges = <String, Map>{};
        final rawPrivileges = detail['privileges'];
        if (rawPrivileges is List) {
          for (final item in rawPrivileges) {
            if (item is Map) privileges['${item['id'] ?? ''}'] = item;
          }
        }
        final songs = detail['songs'];
        if (songs is List) {
          for (final item in songs) {
            if (item is! Map) continue;
            final map = item.cast<String, dynamic>();
            final privilege = privileges['${map['id'] ?? ''}'];
            if (privilege != null && map['privilege'] == null) {
              map['privilege'] = privilege;
            }
            final song = _wySong(map);
            if (song.platformId.isNotEmpty) byId[song.platformId] = song;
          }
        }
      } catch (_) {}
    }
    // 按歌单原顺序输出；同一首歌在歌单里重复出现也保留。
    return [
      for (final songId in ids)
        if (byId[songId] != null) byId[songId]!,
    ];
  }

  /// 导入歌单（链接/ID）：拉全详情 + 全部歌曲，返回可直接存本地的
  /// 歌单（真名/封面/创建者/简介/标签齐全，不再拼「平台歌单 id」）。
  /// 酷狗/酷我分页拉完（每页 100），QQ/网易一次拉全。
  Future<MusicPlaylist> importPlaylist(String platform, String id) async {
    final info = await playlistInfo(
      MusicPlaylist(id: id, name: '', platform: platform),
    );
    final songs = <MusicSong>[];
    if (platform == 'kg' || platform == 'kw') {
      for (var page = 1; page <= 50; page++) {
        final batch = await playlistSongs(platform, id, page: page);
        if (batch.isEmpty) break;
        songs.addAll(batch);
        if (batch.length < 100) break;
        if (info.songCount > 0 && songs.length >= info.songCount) break;
      }
    } else {
      songs.addAll(await playlistSongs(platform, id));
    }
    if (songs.isEmpty) throw Exception('歌单里没有歌曲或接口无数据');
    return MusicPlaylist(
      id: 'local-${DateTime.now().millisecondsSinceEpoch}',
      name: info.name.isNotEmpty
          ? info.name
          : '${platformName(platform)}歌单 $id',
      coverUrl: info.coverUrl.isNotEmpty
          ? info.coverUrl
          : songs.first.coverUrl,
      playCount: info.playCount,
      songCount: songs.length,
      intro: info.intro,
      songs: songs,
      local: true,
      platform: platform,
      creator: info.creator,
      creatorAvatar: info.creatorAvatar,
      tags: info.tags,
    );
  }

  // ---------- 歌手 / 专辑 ----------

  /// 歌手列表（首页歌手区 + 全部歌手页）。网易华语男/女/组合混合，
  /// 酷狗华语歌手。失败抛错。
  Future<List<MusicArtist>> artists(String platform, {int page = 1}) =>
      platform == 'kg' ? _artistsKg(page) : _artistsWy(page);

  Future<List<MusicArtist>> _artistsWy(int page) async {
    // type: 1男 2女 3组合；area 7 华语。每页三类各取一部分混合。
    final lists = await Future.wait([
      for (final type in [1, 2, 3])
        _request(
          'https://music.163.com/api/artist/list?type=$type&area=7'
          '&limit=30&offset=${(page - 1) * 30}',
          headers: const {'Referer': 'https://music.163.com/'},
        ).catchError((_) => null),
    ]);
    final artists = <MusicArtist>[];
    final seen = <String>{};
    for (final json in lists) {
      if (json is! Map || json['artists'] is! List) continue;
      for (final item in json['artists'] as List) {
        if (item is! Map) continue;
        final id = '${item['id'] ?? ''}';
        if (id.isEmpty || !seen.add(id)) continue;
        artists.add(
          MusicArtist(
            id: id,
            name: '${item['name'] ?? ''}',
            coverUrl: _cover(item['img1v1Url'] ?? item['picUrl']),
            platform: 'wy',
          ),
        );
      }
    }
    if (artists.isEmpty) throw Exception('歌手列表加载失败');
    return artists;
  }

  Future<List<MusicArtist>> _artistsKg(int page) async {
    final json = await _request(
      'http://mobilecdn.kugou.com/api/v3/singer/list?version=9108&plat=0'
      '&showtype=1&type=1&musician=0&page=$page&pagesize=60',
    );
    return [
      for (final item in _infoList(json))
        if (item is Map && '${item['singerid'] ?? ''}'.isNotEmpty)
          MusicArtist(
            id: '${item['singerid']}',
            name: '${item['singername'] ?? ''}',
            coverUrl: _cover(item['imgurl']),
            platform: 'kg',
          ),
    ];
  }

  MusicSong _kwWapiSong(Map<String, dynamic> item) => MusicSong(
    id: 'kw:${item['rid'] ?? ''}',
    name: '${item['name'] ?? ''}',
    singer: '${item['artist'] ?? ''}',
    albumName: '${item['album'] ?? ''}',
    albumId: '${item['albumid'] ?? ''}',
    durationSeconds: _int(item['duration']),
    coverUrl: _cover(_firstText([item['pic'], item['albumpic']])),
    source: 'kw',
    platformId: '${item['rid'] ?? ''}',
  );

  /// 歌手热门歌曲。
  Future<List<MusicSong>> artistSongs(MusicArtist artist) async {
    if (artist.platform == 'kw') {
      final json = await _request(
        'http://wapi.kuwo.cn/api/www/artist/artistMusic'
        '?artistid=${artist.id}&pn=1&rn=100&httpsStatus=1',
        headers: const {'Referer': 'http://www.kuwo.cn/'},
      );
      final data = json is Map ? json['data'] : null;
      final list = data is Map ? data['list'] : null;
      if (list is! List) return const [];
      return [
        for (final item in list)
          if (item is Map) _kwWapiSong(item.cast<String, dynamic>()),
      ].where((song) => song.platformId.isNotEmpty).toList();
    }
    if (artist.platform == 'tx') {
      final json = await _request(
        'https://c.y.qq.com/v8/fcg-bin/fcg_v8_singer_track_cp.fcg'
        '?g_tk=5381&uin=0&format=json&inCharset=utf-8&outCharset=utf-8'
        '&notice=0&platform=h5page&needNewCode=1&singermid=${artist.id}'
        '&order=listen&begin=0&num=100&songstatus=1',
        headers: const {'Referer': 'https://y.qq.com/'},
      );
      final data = json is Map ? json['data'] : null;
      final list = data is Map ? data['list'] : null;
      if (list is! List) return const [];
      return [
        for (final item in list)
          if (item is Map && item['musicData'] is Map)
            _txSong((item['musicData'] as Map).cast<String, dynamic>()),
      ].where((song) => song.platformId.isNotEmpty).toList();
    }
    if (artist.platform == 'kg') {
      final json = await _request(
        'http://mobilecdn.kugou.com/api/v3/singer/song?version=9108&plat=0'
        '&pagesize=100&page=1&singerid=${artist.id}&area_code=1'
        '&with_res_tag=1',
      );
      return _kgSongs(json);
    }
    final json = await _request(
      'https://music.163.com/api/artist/${artist.id}',
      headers: const {'Referer': 'https://music.163.com/'},
    );
    if (json is! Map || json['hotSongs'] is! List) return const [];
    return [
      for (final item in json['hotSongs'] as List)
        if (item is Map) _wySong(item.cast<String, dynamic>()),
    ].where((song) => song.platformId.isNotEmpty).toList();
  }

  /// 歌手专辑列表（复用歌单模型展示，platform 带歌手平台）。
  Future<List<MusicPlaylist>> artistAlbums(MusicArtist artist) async {
    if (artist.platform == 'kw') {
      final json = await _request(
        'http://wapi.kuwo.cn/api/www/artist/artistAlbum'
        '?artistid=${artist.id}&pn=1&rn=50&httpsStatus=1',
        headers: const {'Referer': 'http://www.kuwo.cn/'},
      );
      final data = json is Map ? json['data'] : null;
      final list = data is Map ? data['albumList'] : null;
      if (list is! List) return const [];
      return [
        for (final item in list)
          if (item is Map && '${item['albumid'] ?? ''}'.isNotEmpty)
            MusicPlaylist(
              id: '${item['albumid']}',
              name: '${item['album'] ?? ''}',
              coverUrl: _cover(item['pic']),
              intro: '${item['releaseDate'] ?? ''}',
              platform: 'kw',
              creator: '${item['artist'] ?? ''}',
            ),
      ];
    }
    if (artist.platform == 'tx') {
      final json = await _request(
        'https://c.y.qq.com/v8/fcg-bin/fcg_v8_singer_album_cp.fcg'
        '?g_tk=5381&uin=0&format=json&inCharset=utf-8&outCharset=utf-8'
        '&notice=0&platform=h5page&needNewCode=1&singermid=${artist.id}'
        '&order=time&begin=0&num=50&exstatus=1',
        headers: const {'Referer': 'https://y.qq.com/'},
      );
      final data = json is Map ? json['data'] : null;
      final list = data is Map ? data['list'] : null;
      if (list is! List) return const [];
      return [
        for (final item in list)
          if (item is Map)
            MusicPlaylist(
              id: _firstText([item['albumMID'], item['albumMid']]),
              name: '${item['albumName'] ?? item['name'] ?? ''}',
              coverUrl:
                  _firstText([item['albumMID'], item['albumMid']]).isEmpty
                  ? ''
                  : 'https://y.gtimg.cn/music/photo_new/T002R300x300M000'
                        '${_firstText([item['albumMID'], item['albumMid']])}.jpg',
              intro: '${item['publicTime'] ?? ''}',
              platform: 'tx',
            ),
      ].where((album) => album.id.isNotEmpty).toList();
    }
    if (artist.platform == 'kg') {
      final json = await _request(
        'http://mobilecdn.kugou.com/api/v3/singer/album?version=9108&plat=0'
        '&pagesize=50&page=1&singerid=${artist.id}&area_code=1',
      );
      return [
        for (final item in _infoList(json))
          if (item is Map && '${item['albumid'] ?? ''}'.isNotEmpty)
            MusicPlaylist(
              id: '${item['albumid']}',
              name: '${item['albumname'] ?? ''}',
              coverUrl: _cover(item['imgurl']),
              songCount: _int(item['songcount']),
              intro: '${item['publishtime'] ?? ''}',
              platform: 'kg',
            ),
      ];
    }
    final json = await _request(
      'https://music.163.com/api/artist/albums/${artist.id}'
      '?limit=50&offset=0',
      headers: const {'Referer': 'https://music.163.com/'},
    );
    if (json is! Map || json['hotAlbums'] is! List) return const [];
    return [
      for (final item in json['hotAlbums'] as List)
        if (item is Map)
          MusicPlaylist(
            id: '${item['id'] ?? ''}',
            name: '${item['name'] ?? ''}',
            coverUrl: _cover(item['picUrl'] ?? item['blurPicUrl']),
            songCount: _int(item['size']),
            platform: 'wy',
          ),
    ].where((album) => album.id.isNotEmpty).toList();
  }

  /// 专辑歌曲。
  Future<List<MusicSong>> albumSongs(String platform, String albumId) async {
    if (platform == 'kw') {
      final json = await _request(
        'http://wapi.kuwo.cn/api/www/album/albumInfo'
        '?albumId=$albumId&pn=1&rn=100&httpsStatus=1',
        headers: const {'Referer': 'http://www.kuwo.cn/'},
      );
      final data = json is Map ? json['data'] : null;
      final list = data is Map ? data['musicList'] : null;
      if (list is! List) return const [];
      return [
        for (final item in list)
          if (item is Map) _kwWapiSong(item.cast<String, dynamic>()),
      ].where((song) => song.platformId.isNotEmpty).toList();
    }
    if (platform == 'tx') {
      final json = await _request(
        'https://c.y.qq.com/v8/fcg-bin/fcg_v8_album_info_cp.fcg'
        '?g_tk=5381&uin=0&format=json&inCharset=utf-8&outCharset=utf-8'
        '&notice=0&platform=h5page&needNewCode=1&albummid=$albumId',
        headers: const {'Referer': 'https://y.qq.com/'},
      );
      final data = json is Map ? json['data'] : null;
      final list = data is Map ? data['list'] : null;
      if (list is! List) return const [];
      return [
        for (final item in list)
          if (item is Map) _txSong(item.cast<String, dynamic>()),
      ].where((song) => song.platformId.isNotEmpty).toList();
    }
    if (platform == 'kg') {
      final json = await _request(
        'http://mobilecdn.kugou.com/api/v3/album/song?version=9108&plat=0'
        '&pagesize=100&page=1&albumid=$albumId&area_code=1&with_res_tag=1',
      );
      return _kgSongs(json);
    }
    final json = await _request(
      'https://music.163.com/api/v1/album/$albumId',
      headers: const {'Referer': 'https://music.163.com/'},
    );
    if (json is! Map || json['songs'] is! List) return const [];
    return [
      for (final item in json['songs'] as List)
        if (item is Map) _wySong(item.cast<String, dynamic>()),
    ].where((song) => song.platformId.isNotEmpty).toList();
  }


  // ---------- 歌单广场分类（各平台自己的分类） ----------

  /// 广场分类列表，首项恒为「全部」。失败抛错，UI 可只留全部。
  Future<List<MusicPlaylistCategory>> playlistCategories(
    String platform,
  ) async {
    const all = MusicPlaylistCategory('', '全部');
    switch (platform) {
      case 'wy':
        final json = await _request(
          'https://music.163.com/api/playlist/catalogue',
          headers: const {'Referer': 'https://music.163.com/'},
        );
        final sub = json is Map ? json['sub'] : null;
        if (sub is! List) return const [all];
        final hot = <MusicPlaylistCategory>[];
        final rest = <MusicPlaylistCategory>[];
        for (final item in sub) {
          if (item is! Map) continue;
          final name = '${item['name'] ?? ''}';
          if (name.isEmpty) continue;
          (item['hot'] == true ? hot : rest).add(
            MusicPlaylistCategory(name, name),
          );
        }
        return [all, ...hot, ...rest];
      case 'kw':
        final json = await _request(
          'http://wapi.kuwo.cn/api/pc/classify/playlist/getTagList'
          '?loginUid=0&loginSid=0&appUid=76039576',
          headers: const {'Referer': 'http://www.kuwo.cn/'},
        );
        final data = json is Map ? json['data'] : null;
        if (data is! List) return const [all];
        final categories = <MusicPlaylistCategory>[all];
        final seen = <String>{};
        for (final group in data) {
          final items = group is Map ? group['data'] : null;
          if (items is! List) continue;
          for (final item in items) {
            if (item is! Map) continue;
            final name = '${item['name'] ?? ''}';
            final id = '${item['id'] ?? ''}';
            final digest = '${item['digest'] ?? ''}';
            if (name.isEmpty || id.isEmpty || digest.isEmpty) continue;
            if (seen.add('$id|$digest')) {
              categories.add(MusicPlaylistCategory('$id|$digest', name));
            }
          }
        }
        return categories;
      case 'tx':
        final json = await _request(
          'https://c.y.qq.com/splcloud/fcgi-bin/fcg_get_diss_tag_conf.fcg'
          '?picmid=1&rnd=0.1&g_tk=5381&loginUin=0&hostUin=0&format=json'
          '&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json'
          '&needNewCode=0',
          headers: const {'Referer': 'https://y.qq.com/'},
        );
        final data = json is Map ? json['data'] : null;
        final groups = data is Map ? data['categories'] : null;
        if (groups is! List) return const [all];
        final categories = <MusicPlaylistCategory>[all];
        final seen = <String>{};
        for (final group in groups) {
          final items = group is Map ? group['items'] : null;
          if (items is! List) continue;
          for (final item in items) {
            if (item is! Map) continue;
            final name = '${item['categoryName'] ?? ''}';
            final id = '${item['categoryId'] ?? ''}';
            if (name.isEmpty || id.isEmpty || id == '10000000') continue;
            if (seen.add(id)) {
              categories.add(MusicPlaylistCategory(id, name));
            }
          }
        }
        return categories;
      default: // kg：推荐标签 + 年龄组子分类（special_tag_id）
        final categories = <MusicPlaylistCategory>[all];
        final seen = <String>{};
        try {
          final json = await _request(
            'http://mobilecdn.kugou.com/api/v3/tag/recommend'
            '?showtype=3&apiver=2&plat=0',
          );
          for (final item in _infoList(json)) {
            if (item is! Map) continue;
            final name = '${item['name'] ?? ''}';
            final id = '${item['special_tag_id'] ?? ''}';
            if (name.isEmpty || id.isEmpty || id == '0') continue;
            if (seen.add(id)) {
              categories.add(MusicPlaylistCategory(id, name));
            }
          }
        } catch (_) {}
        try {
          final json = await _request(
            'http://mobilecdn.kugou.com/api/v3/tag/list'
            '?pid=0&apiver=2&plat=0',
          );
          for (final group in _infoList(json)) {
            final children = group is Map ? group['children'] : null;
            if (children is! List) continue;
            for (final item in children) {
              if (item is! Map) continue;
              final name = '${item['name'] ?? ''}';
              final id = '${item['special_tag_id'] ?? ''}';
              if (name.isEmpty || id.isEmpty || id == '0') continue;
              if (seen.add(id)) {
                categories.add(MusicPlaylistCategory(id, name));
              }
            }
          }
        } catch (_) {}
        return categories;
    }
  }

  // ---------- 歌手详情 / MV / 歌单信息 ----------

  /// 歌手详情补齐：简介、歌曲数、专辑数、头像。拿不到返回原对象。
  Future<MusicArtist> artistDetail(MusicArtist artist) async {
    try {
      if (artist.platform == 'kg') {
        final json = await _request(
          'http://mobilecdn.kugou.com/api/v3/singer/info'
          '?version=9108&plat=0&singerid=${artist.id}',
        );
        final data = json is Map ? json['data'] : null;
        if (data is! Map) return artist;
        return artist.copyWith(
          coverUrl: _firstText([_cover(data['imgurl']), artist.coverUrl]),
          intro: _firstText([data['profile'], data['intro']]),
          songCount: _int(data['songcount']),
          albumCount: _int(data['albumcount']),
        );
      }
      if (artist.platform == 'wy') {
        final json = await _request(
          'https://music.163.com/api/artist/${artist.id}',
          headers: const {'Referer': 'https://music.163.com/'},
        );
        final data = json is Map ? json['artist'] : null;
        if (data is! Map) return artist;
        return artist.copyWith(
          coverUrl: _firstText([
            _cover(data['img1v1Url'] ?? data['picUrl']),
            artist.coverUrl,
          ]),
          intro: '${data['briefDesc'] ?? ''}',
          songCount: _int(data['musicSize']),
          albumCount: _int(data['albumSize']),
        );
      }
    } catch (_) {}
    return artist;
  }

  /// MV 播放直链：酷狗 trackermv / 网易 brs / 酷我 wapi playUrl
  /// （www 域名要 Secret 签名且云出口 illegal，wapi 域名免签名直给
  /// mp4，2026-12-20 云端实测通）。QQ 暂无可用取链，抛错明确提示。
  Future<String> mvUrl(MusicMv mv) async {
    if (mv.platform == 'kg') {
      final hash = mv.id.toUpperCase();
      final key = md5.convert(utf8.encode('${hash}kugoumvcloud')).toString();
      final json = await _request(
        'http://trackermv.kugou.com/interface/index/cmd=100'
        '&hash=$hash&key=$key&ext=mp4',
      );
      final mvdata = json is Map ? json['mvdata'] : null;
      if (mvdata is Map) {
        for (final quality in ['sq', 'sd', 'rq', 'le', 'hd']) {
          final item = mvdata[quality];
          final url = item is Map ? '${item['downurl'] ?? ''}' : '';
          if (url.isNotEmpty) return url;
        }
      }
      throw Exception('这个 MV 暂时取不到播放链接');
    }
    if (mv.platform == 'wy') {
      final json = await _request(
        'https://music.163.com/api/mv/detail?id=${mv.id}&type=mp4',
        headers: const {'Referer': 'https://music.163.com/'},
      );
      final data = json is Map ? json['data'] : null;
      final brs = data is Map ? data['brs'] : null;
      if (brs is Map && brs.isNotEmpty) {
        final keys = brs.keys.map((k) => int.tryParse('$k') ?? 0).toList()
          ..sort();
        // 优先 720 及以下最高档，省流量又够清晰。
        final pick = keys.where((k) => k <= 720).lastOrNull ?? keys.last;
        final url = '${brs['$pick'] ?? ''}';
        if (url.isNotEmpty) return url;
      }
      throw Exception('这个 MV 暂时取不到播放链接');
    }
    if (mv.platform == 'kw') {
      final json = await _request(
        'http://wapi.kuwo.cn/api/v1/www/music/playUrl'
        '?mid=${mv.id}&type=mv&httpsStatus=1',
        headers: const {'Referer': 'http://www.kuwo.cn/'},
      );
      final data = json is Map ? json['data'] : null;
      final url = data is Map ? '${data['url'] ?? ''}' : '';
      if (url.isNotEmpty) return url;
      throw Exception('这个 MV 暂时取不到播放链接');
    }
    throw Exception(
      '${platformShortName(mv.platform)} MV 暂不支持播放，请切小狗/小易/小酷的 MV',
    );
  }

  /// 歌单详情信息补齐：创建者/头像/简介/封面/播放量。
  /// 拿不到返回原对象。
  Future<MusicPlaylist> playlistInfo(MusicPlaylist playlist) async {
    if (playlist.local) return playlist;
    try {
      if (playlist.platform == 'kg') {
        final json = await _request(
          'http://mobilecdn.kugou.com/api/v3/special/info'
          '?specialid=${playlist.id}&plat=0&version=9108',
        );
        final data = json is Map ? json['data'] : null;
        if (data is! Map) return playlist;
        return playlist.copyWith(
          name: _firstText([data['specialname'], data['name'], playlist.name]),
          coverUrl: _firstText([_cover(data['imgurl']), playlist.coverUrl]),
          intro: _firstText([data['intro'], playlist.intro]),
          creator: _firstText([data['nickname'], playlist.creator]),
          creatorAvatar: _cover(data['user_avatar']),
          playCount: _int(data['playcount']),
          songCount: _int(data['songcount']),
        );
      }
      if (playlist.platform == 'wy') {
        final json = await _request(
          'https://music.163.com/api/v6/playlist/detail'
          '?id=${playlist.id}&n=1',
          headers: const {'Referer': 'https://music.163.com/'},
        );
        final data = json is Map ? json['playlist'] : null;
        if (data is! Map) return playlist;
        final creator = data['creator'];
        return playlist.copyWith(
          name: _firstText([data['name'], playlist.name]),
          tags: [
            for (final tag in (data['tags'] as List? ?? const [])) '$tag',
          ].where((tag) => tag.isNotEmpty).toList(),
          coverUrl: _firstText([
            _cover(data['coverImgUrl']),
            playlist.coverUrl,
          ]),
          intro: _firstText([data['description'], playlist.intro]),
          creator: creator is Map
              ? _firstText([creator['nickname'], playlist.creator])
              : playlist.creator,
          creatorAvatar: creator is Map
              ? _cover(creator['avatarUrl'])
              : playlist.creatorAvatar,
          playCount: _int(data['playCount']),
          songCount: _int(data['trackCount']),
        );
      }
      if (playlist.platform == 'tx') {
        final json = await _request(
          'https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg'
          '?type=1&json=1&utf8=1&onlysong=0&new_format=1'
          '&disstid=${playlist.id}&g_tk=5381&loginUin=0&hostUin=0'
          '&format=json&inCharset=utf8&outCharset=utf-8&notice=0'
          '&platform=yqq.json&needNewCode=0',
          headers: {
            'Referer': 'https://y.qq.com/n/yqq/playlist/${playlist.id}.html',
          },
        );
        final cdlist = json is Map ? json['cdlist'] : null;
        final data = cdlist is List && cdlist.isNotEmpty
            ? cdlist.first
            : null;
        if (data is! Map) return playlist;
        return playlist.copyWith(
          name: _firstText([data['dissname'], playlist.name]),
          tags: [
            for (final tag in (data['tags'] as List? ?? const []))
              if (tag is Map) '${tag['name'] ?? ''}' else '$tag',
          ].where((tag) => tag.isNotEmpty).toList(),
          coverUrl: _firstText([_cover(data['logo']), playlist.coverUrl]),
          intro: _firstText([data['desc'], playlist.intro]),
          creator: _firstText([data['nickname'], playlist.creator]),
          creatorAvatar: _cover(data['headurl']),
          playCount: _int(data['visitnum']),
          songCount: _int(data['total_song_num'] ?? data['songnum']),
        );
      }
      if (playlist.platform == 'kw') {
        final json = await _request(
          'http://wapi.kuwo.cn/api/www/playlist/playListInfo'
          '?pid=${playlist.id}&pn=1&rn=1&httpsStatus=1',
          headers: const {'Referer': 'http://www.kuwo.cn/'},
        );
        final data = json is Map ? json['data'] : null;
        if (data is! Map) return playlist;
        return playlist.copyWith(
          name: _firstText([data['name'], playlist.name]),
          coverUrl: _firstText([_cover(data['pic']), playlist.coverUrl]),
          intro: _firstText([data['desc'], data['info'], playlist.intro]),
          creator: _firstText([data['uname'], playlist.creator]),
          playCount: _int(data['listencnt']),
          songCount: _int(data['total']),
        );
      }
    } catch (_) {}
    return playlist;
  }

  // ---------- 歌词 ----------

  /// 歌词：酷狗 lyrics 接口优先，lrclib 兜底。拿不到返回空串。
  Future<String> lyric(MusicSong song) async {
    final kg = await _lyricKg(song);
    if (kg.isNotEmpty) return kg;
    return _lyricLrclib(song);
  }

  Future<String> _lyricKg(MusicSong song) async {
    try {
      final keyword = Uri.encodeQueryComponent(
        '${song.singer} - ${song.name}',
      );
      final search = await _request(
        'http://lyrics.kugou.com/search?ver=1&man=yes&client=mobi'
        '&keyword=$keyword&duration=${song.durationSeconds * 1000}'
        '&hash=${song.hash}',
      );
      if (search is! Map) return '';
      final candidates = search['candidates'];
      if (candidates is! List || candidates.isEmpty) return '';
      final first = candidates.first;
      if (first is! Map) return '';
      final download = await _request(
        'http://lyrics.kugou.com/download?ver=1&client=pc'
        '&id=${first['id']}&accesskey=${first['accesskey']}'
        '&fmt=lrc&charset=utf8',
      );
      if (download is Map && download['content'] is String) {
        return utf8.decode(base64Decode(download['content'] as String));
      }
    } catch (_) {}
    return '';
  }

  Future<String> _lyricLrclib(MusicSong song) async {
    try {
      final json = await _request(
        'https://lrclib.net/api/get'
        '?track_name=${Uri.encodeQueryComponent(song.name)}'
        '&artist_name=${Uri.encodeQueryComponent(song.singer)}'
        '&duration=${song.durationSeconds}',
      );
      if (json is Map && json['syncedLyrics'] is String) {
        return json['syncedLyrics'] as String;
      }
    } catch (_) {}
    return '';
  }


  // ---------- 评论 ----------

  /// 歌曲评论（照慕夏评论区）：网易评论接口。网易歌曲直连 id；
  /// 酷狗/QQ/酷我等按「歌名 歌手」在网易匹配同曲再拉评论
  /// （酷狗评论接口需签名 code，云端未通，故统一走网易匹配）。
  /// [hot] true 热门（hotComments），false 最新（comments 按时间）。
  Future<MusicCommentPage> comments(
    MusicSong song, {
    bool hot = true,
    int page = 1,
  }) async {
    var wyId = song.source == 'wy' ? song.platformId : '';
    if (wyId.isEmpty) {
      final keyword = '${song.name} ${song.singer.split('、').first}'.trim();
      final results = await _searchWy(keyword, 1);
      MusicSong? best;
      for (final item in results) {
        if (item.name == song.name) {
          best = item;
          break;
        }
      }
      best ??= results.isEmpty ? null : results.first;
      wyId = best?.platformId ?? '';
    }
    if (wyId.isEmpty) throw Exception('未匹配到评论');
    const limit = 30;
    final json = await _request(
      'https://music.163.com/api/v1/resource/comments/R_SO_4_$wyId'
      '?limit=$limit&offset=${(page - 1) * limit}',
      headers: const {'Referer': 'https://music.163.com/'},
    );
    if (json is! Map) return const MusicCommentPage(total: 0, comments: []);
    final raw = (hot ? json['hotComments'] : json['comments']) as List? ??
        const [];
    // 热门只在第一页返回；翻页时退回最新列表，避免空页。
    final list = raw.isEmpty && hot && page > 1
        ? (json['comments'] as List? ?? const [])
        : raw;
    return MusicCommentPage(
      total: _int(json['total']),
      comments: [
        for (final item in list)
          if (item is Map)
            MusicComment(
              userName: item['user'] is Map
                  ? '${(item['user'] as Map)['nickname'] ?? ''}'
                  : '',
              avatarUrl: _cover(
                item['user'] is Map
                    ? (item['user'] as Map)['avatarUrl']
                    : '',
                size: 100,
              ),
              content: '${item['content'] ?? ''}',
              timeMillis: _int(item['time']),
              likedCount: _int(item['likedCount']),
              replyCount: _int(item['commentCount']),
            ),
      ],
    );
  }

  // ---------- 歌单导入识别 ----------

  /// 识别粘贴的歌单链接/ID，返回 (平台, 歌单id)；识别不了返回 null。
  /// 支持网易/QQ/酷狗/酷我链接与纯 ID（纯 ID 按 [fallbackPlatform]）。
  (String, String)? parsePlaylistImport(
    String input, {
    String fallbackPlatform = 'kg',
  }) {
    final text = input.trim();
    if (text.isEmpty) return null;
    String? pick(List<RegExp> patterns) {
      for (final pattern in patterns) {
        final match = pattern.firstMatch(text);
        if (match != null) return match.group(1);
      }
      return null;
    }

    if (text.contains('music.163.com') || text.contains('163cn')) {
      final id = pick([RegExp(r'playlist[/\?#&]id=(\d+)'), RegExp(r'playlist/(\d+)')]);
      if (id != null) return ('wy', id);
    }
    if (text.contains('y.qq.com') || text.contains('qq.com')) {
      final id = pick([
        RegExp(r'playlist/(\d+)'),
        RegExp(r'dissid=(\d+)'),
        RegExp(r'id=(\d+)'),
      ]);
      if (id != null) return ('tx', id);
    }
    if (text.contains('kuwo.cn')) {
      final id = pick([
        RegExp(r'playlist_detail/(\d+)'),
        RegExp(r'pid=(\d+)'),
        RegExp(r'id=(\d+)'),
      ]);
      if (id != null) return ('kw', id);
    }
    if (text.contains('kugou.com')) {
      final id = pick([
        RegExp(r'specialid[=/](\d+)'),
        RegExp(r'special/single/(\d+)'),
        RegExp(r'collection_3_\d+_(\d+)_\d+'),
        RegExp(r'[?&]id=(\d+)'),
        RegExp(r'songlist/(\d+)'),
      ]);
      if (id != null) return ('kg', id);
    }
    if (RegExp(r'^\d+$').hasMatch(text)) return (fallbackPlatform, text);
    return null;
  }

  bool looksLikeKugouCode(String input) =>
      RegExp(r'^[A-Za-z0-9]{6,12}$').hasMatch(input.trim()) &&
      !RegExp(r'^\d+$').hasMatch(input.trim());
}

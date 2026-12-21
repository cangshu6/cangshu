import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'radio_models.dart';

/// 电台目录：借鉴 WanderDial 在线目录更新机制（manifest → pack →
/// SHA-256 校验 → 切换），GitHub / jsDelivr 双线路，数据存 radio/
/// 目录物理分开。pack 为 gzip SQLite，解压后用 sqflite 只读查询。
class RadioCatalog {
  RadioCatalog();

  static const _roots = [
    'https://cdn.jsdelivr.net/gh/TheHandsomeCatWantsACuteFish/WanderDial@airdial-data/',
    'https://github.com/TheHandsomeCatWantsACuteFish/WanderDial/releases/download/catalog-v1/',
  ];

  Database? _db;
  Directory? _dir;
  int stationCount = 0;
  int revision = 0;

  bool get ready => _db != null;

  Future<Directory> radioDir() async {
    if (_dir != null) return _dir!;
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'radio'));
    await dir.create(recursive: true);
    return _dir = dir;
  }

  File _dbFile(Directory dir) => File(p.join(dir.path, 'stations.db'));
  File _metaFile(Directory dir) => File(p.join(dir.path, 'catalog.json'));

  /// 打开本机已有目录（没有返回 false，需先下载）。
  Future<bool> openLocal() async {
    if (_db != null) return true;
    final dir = await radioDir();
    final file = _dbFile(dir);
    if (!await file.exists() || await file.length() < 1024) return false;
    try {
      _db = await openDatabase(file.path, readOnly: true);
      final rows = await _db!.rawQuery('SELECT COUNT(*) AS n FROM stations');
      stationCount = (rows.first['n'] as num?)?.toInt() ?? 0;
      if (stationCount == 0) {
        await _db!.close();
        _db = null;
        return false;
      }
      try {
        final meta = jsonDecode(await _metaFile(dir).readAsString());
        if (meta is Map) revision = (meta['revision'] as num?)?.toInt() ?? 0;
      } catch (_) {}
      return true;
    } catch (_) {
      _db = null;
      return false;
    }
  }

  Future<List<int>> _fetch(String url, {int maxBytes = 32 * 1024 * 1024}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..userAgent = 'CangshuRadio/1.0';
    try {
      final request = await client.getUrl(Uri.parse(url));
      final response =
          await request.close().timeout(const Duration(seconds: 60));
      if (response.statusCode != 200) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      final chunks = <int>[];
      await for (final chunk in response) {
        chunks.addAll(chunk);
        if (chunks.length > maxBytes) throw const HttpException('文件过大');
      }
      return chunks;
    } finally {
      client.close(force: true);
    }
  }

  /// 检查并下载目录（首次或更新）。[onProgress] 回报阶段文案。
  /// 返回 true 表示目录可用（已是最新也算）。
  Future<bool> downloadOrUpdate({
    void Function(String stage)? onProgress,
    bool force = false,
  }) async {
    Object? lastError;
    for (final root in _roots) {
      try {
        onProgress?.call('正在检查目录…');
        final manifestBytes = await _fetch('${root}manifest.json');
        final manifest = jsonDecode(utf8.decode(manifestBytes));
        if (manifest is! Map) throw const FormatException('manifest 异常');
        final sha = '${manifest['sha256'] ?? ''}';
        final rev = (manifest['revision'] as num?)?.toInt() ?? 0;
        final bytes = (manifest['bytes'] as num?)?.toInt() ?? 0;
        if (sha.length != 64 || bytes <= 0) {
          throw const FormatException('manifest 字段异常');
        }
        if (!force && rev == revision && await openLocal()) return true;
        onProgress?.call('正在下载电台目录（约 ${(bytes / 1048576).toStringAsFixed(1)} MB）…');
        final pack = await _fetch('${root}stations-$sha.pack');
        if (pack.length != bytes) throw const FormatException('目录下载不完整');
        onProgress?.call('正在校验目录…');
        if (sha256.convert(pack).toString() != sha) {
          throw const FormatException('目录校验失败');
        }
        final dbBytes = gzip.decode(pack);
        final dir = await radioDir();
        final tmp = File(p.join(dir.path, 'stations.db.tmp'));
        await tmp.writeAsBytes(dbBytes, flush: true);
        // 先关旧库再替换，避免 Windows/Android 文件占用。
        await _db?.close();
        _db = null;
        final target = _dbFile(dir);
        if (await target.exists()) await target.delete();
        await tmp.rename(target.path);
        await _metaFile(dir).writeAsString(
          jsonEncode({
            'revision': rev,
            'sha256': sha,
            'stations': manifest['stations'],
            'streams': manifest['streams'],
            'updatedAt': DateTime.now().millisecondsSinceEpoch,
          }),
          flush: true,
        );
        revision = rev;
        if (!await openLocal()) throw const FormatException('目录打开失败');
        return true;
      } catch (e) {
        lastError = e;
      }
    }
    // 双线路都失败但本机有旧目录：继续用旧的。
    if (await openLocal()) return true;
    throw Exception('目录下载失败：$lastError');
  }

  Future<List<Map<String, Object?>>> _query(
    String sql, [
    List<Object?>? args,
  ]) async {
    final db = _db;
    if (db == null) return const [];
    return db.rawQuery(sql, args);
  }

  /// 国家列表（台数降序），中国置顶由 UI 处理。
  Future<List<(String, int)>> countries() async {
    final rows = await _query(
      'SELECT code, COUNT(*) AS n FROM stations WHERE code <> \'\' '
      'GROUP BY code ORDER BY n DESC',
    );
    return rows
        .map((r) => ('${r['code']}', (r['n'] as num?)?.toInt() ?? 0))
        .toList();
  }

  Future<List<(String, int)>> areas(String code) async {
    final rows = await _query(
      'SELECT area, COUNT(*) AS n FROM stations '
      'WHERE code = ? AND area <> \'\' GROUP BY area ORDER BY n DESC',
      [code],
    );
    return rows
        .map((r) => ('${r['area']}', (r['n'] as num?)?.toInt() ?? 0))
        .toList();
  }

  Future<List<(String, int)>> genres() async {
    final rows = await _query(
      'SELECT genre, COUNT(*) AS n FROM stations WHERE genre <> \'\' '
      'GROUP BY genre ORDER BY n DESC',
    );
    return rows
        .map((r) => ('${r['genre']}', (r['n'] as num?)?.toInt() ?? 0))
        .toList();
  }

  /// 按国家/地区/类型浏览（空串=不限），分页。
  Future<List<RadioStation>> browse({
    String code = '',
    String area = '',
    String genre = '',
    int limit = 60,
    int offset = 0,
  }) async {
    final where = <String>[];
    final args = <Object?>[];
    if (code.isNotEmpty) {
      where.add('code = ?');
      args.add(code);
    }
    if (area.isNotEmpty) {
      where.add('area = ?');
      args.add(area);
    }
    if (genre.isNotEmpty) {
      where.add('genre = ?');
      args.add(genre);
    }
    final rows = await _query(
      'SELECT name, code, area, genre, sources FROM stations '
      '${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'} '
      'ORDER BY name LIMIT ? OFFSET ?',
      [...args, limit, offset],
    );
    return rows.map(RadioStation.fromRow).where((s) => s.sources.isNotEmpty).toList();
  }

  /// 当前筛选下电台总数（发现页标题计数）。
  Future<int> count({String code = '', String area = '', String genre = ''}) async {
    final where = <String>[];
    final args = <Object?>[];
    if (code.isNotEmpty) { where.add('code = ?'); args.add(code); }
    if (area.isNotEmpty) { where.add('area = ?'); args.add(area); }
    if (genre.isNotEmpty) { where.add('genre = ?'); args.add(genre); }
    final rows = await _query(
      'SELECT COUNT(*) AS n FROM stations'
      '${where.isEmpty ? '' : ' WHERE ${where.join(' AND ')}'}',
      args,
    );
    return rows.isEmpty ? 0 : (rows.first['n'] as num?)?.toInt() ?? 0;
  }

  /// 随机一个台（随机听），可带国家/类型筛选。
  Future<RadioStation?> random({String code = '', String genre = ''}) async {
    final where = <String>[];
    final args = <Object?>[];
    if (code.isNotEmpty) { where.add('code = ?'); args.add(code); }
    if (genre.isNotEmpty) { where.add('genre = ?'); args.add(genre); }
    final rows = await _query(
      'SELECT name, code, area, genre, sources FROM stations'
      '${where.isEmpty ? '' : ' WHERE ${where.join(' AND ')}'}'
      ' ORDER BY RANDOM() LIMIT 1',
      args,
    );
    if (rows.isEmpty) return null;
    final station = RadioStation.fromRow(rows.first);
    return station.sources.isEmpty ? null : station;
  }

  /// 关键词搜索：空格分词，每词都要命中 keywords（台名/地区/类型/别名）。
  Future<List<RadioStation>> search(String query, {int limit = 80}) async {
    final tokens = query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .take(6)
        .toList();
    if (tokens.isEmpty) return const [];
    final where = tokens.map((_) => 'keywords LIKE ?').join(' AND ');
    final rows = await _query(
      'SELECT name, code, area, genre, sources FROM stations WHERE $where '
      'ORDER BY (code = \'CN\') DESC, name LIMIT ?',
      [...tokens.map((t) => '%$t%'), limit],
    );
    return rows.map(RadioStation.fromRow).where((s) => s.sources.isNotEmpty).toList();
  }
}

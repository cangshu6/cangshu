import 'dart:convert';

/// 仓鼠电台数据模型。目录借鉴 WanderDial 在线目录格式（数据为
/// Radio Browser public domain 衍生），代码干净重写。
class RadioSource {
  const RadioSource({required this.url, this.format = '', this.bitrate = 0});

  final String url;
  final String format;
  final int bitrate;

  Map<String, dynamic> toJson() => {'url': url, 'format': format, 'bitrate': bitrate};

  static RadioSource? fromJson(dynamic v) {
    if (v is List && v.isNotEmpty) {
      // 目录 sources 格式：[url, 格式, 码率kbps]
      final url = '${v[0]}'.trim();
      if (url.isEmpty) return null;
      return RadioSource(
        url: url,
        format: v.length > 1 ? '${v[1]}' : '',
        bitrate: v.length > 2 ? (v[2] as num?)?.toInt() ?? 0 : 0,
      );
    }
    if (v is Map) {
      final url = '${v['url'] ?? ''}'.trim();
      if (url.isEmpty) return null;
      return RadioSource(
        url: url,
        format: '${v['format'] ?? ''}',
        bitrate: (v['bitrate'] as num?)?.toInt() ?? 0,
      );
    }
    return null;
  }
}

class RadioStation {
  const RadioStation({
    required this.name,
    required this.code,
    required this.area,
    required this.genre,
    required this.sources,
    this.custom = false,
  });

  final String name;

  /// 国家码（CN/US…），自建台为空。
  final String code;
  final String area;
  final String genre;
  final List<RadioSource> sources;
  final bool custom;

  String get key => custom ? 'custom:$name' : '$code:$name';
  String get countryName => countryNames[code] ?? code;
  String get subtitle => [
        if (custom) '自建电台' else countryName,
        if (area.isNotEmpty) area,
        if (genre.isNotEmpty) genre,
        if (sources.length > 1) '${sources.length} 条线路',
      ].join(' · ');

  static RadioStation fromRow(Map<String, Object?> row) {
    var sources = <RadioSource>[];
    try {
      final decoded = jsonDecode('${row['sources'] ?? '[]'}');
      if (decoded is List) {
        sources = decoded
            .map(RadioSource.fromJson)
            .whereType<RadioSource>()
            .toList();
      }
    } catch (_) {}
    return RadioStation(
      name: '${row['name'] ?? ''}',
      code: '${row['code'] ?? ''}',
      area: '${row['area'] ?? ''}',
      genre: '${row['genre'] ?? ''}',
      sources: sources,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'code': code,
        'area': area,
        'genre': genre,
        'custom': custom,
        'sources': sources.map((s) => s.toJson()).toList(),
      };

  static RadioStation? fromJson(dynamic v) {
    if (v is! Map) return null;
    final name = '${v['name'] ?? ''}'.trim();
    if (name.isEmpty) return null;
    final raw = v['sources'];
    final sources = raw is List
        ? raw.map(RadioSource.fromJson).whereType<RadioSource>().toList()
        : <RadioSource>[];
    if (sources.isEmpty) return null;
    return RadioStation(
      name: name,
      code: '${v['code'] ?? ''}',
      area: '${v['area'] ?? ''}',
      genre: '${v['genre'] ?? ''}',
      sources: sources,
      custom: v['custom'] == true,
    );
  }
}

/// 常用国家码中文名（目录里台数多的优先），没收录的显示代码本身。
const countryNames = <String, String>{
  'CN': '中国', 'US': '美国', 'DE': '德国', 'BR': '巴西', 'FR': '法国',
  'RU': '俄罗斯', 'GR': '希腊', 'GB': '英国', 'MX': '墨西哥', 'ES': '西班牙',
  'IT': '意大利', 'AR': '阿根廷', 'PL': '波兰', 'NL': '荷兰', 'TR': '土耳其',
  'UA': '乌克兰', 'CA': '加拿大', 'AU': '澳大利亚', 'IN': '印度', 'ID': '印度尼西亚',
  'JP': '日本', 'KR': '韩国', 'TW': '台湾', 'HK': '香港', 'MO': '澳门',
  'SG': '新加坡', 'MY': '马来西亚', 'TH': '泰国', 'VN': '越南', 'PH': '菲律宾',
  'CH': '瑞士', 'AT': '奥地利', 'BE': '比利时', 'SE': '瑞典', 'NO': '挪威',
  'DK': '丹麦', 'FI': '芬兰', 'IE': '爱尔兰', 'PT': '葡萄牙', 'CZ': '捷克',
  'SK': '斯洛伐克', 'HU': '匈牙利', 'RO': '罗马尼亚', 'BG': '保加利亚',
  'HR': '克罗地亚', 'RS': '塞尔维亚', 'SI': '斯洛文尼亚', 'LT': '立陶宛',
  'LV': '拉脱维亚', 'EE': '爱沙尼亚', 'IS': '冰岛', 'NZ': '新西兰',
  'ZA': '南非', 'EG': '埃及', 'NG': '尼日利亚', 'KE': '肯尼亚', 'MA': '摩洛哥',
  'DZ': '阿尔及利亚', 'TN': '突尼斯', 'IL': '以色列', 'AE': '阿联酋',
  'SA': '沙特', 'QA': '卡塔尔', 'KW': '科威特', 'IR': '伊朗', 'IQ': '伊拉克',
  'PK': '巴基斯坦', 'BD': '孟加拉国', 'LK': '斯里兰卡', 'NP': '尼泊尔',
  'CL': '智利', 'CO': '哥伦比亚', 'PE': '秘鲁', 'VE': '委内瑞拉',
  'EC': '厄瓜多尔', 'BO': '玻利维亚', 'PY': '巴拉圭', 'UY': '乌拉圭',
  'CU': '古巴', 'DO': '多米尼加', 'GT': '危地马拉', 'CR': '哥斯达黎加',
  'PA': '巴拿马', 'JM': '牙买加', 'PR': '波多黎各', 'TT': '特立尼达和多巴哥',
};
